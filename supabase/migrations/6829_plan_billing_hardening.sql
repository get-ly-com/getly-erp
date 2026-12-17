-- 6829: plan billing hardening after review of 6828.
--  * Each Stripe invoice is credited at most once (sysadmin.plan_charges), so a repeated or concurrent
--    "paid" never adds extra months, and a "failed" for an invoice already paid is ignored.
--  * 'pending' records the invoice before it is paid, so a crash between paying and recording is
--    settled from that invoice next time instead of a second invoice being made.
--  * Lapse runs on time (integrations.plan_billing_lapse), not only after a failed charge.
--  * Prices only in 2-decimal currencies (Stripe counts JPY in yen and KWD in fils).
-- Rollback: supabase/rollback/6829_plan_billing_hardening_down.sql

create table if not exists sysadmin.plan_charges (
  invoice text primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  status text not null check (status in ('pending', 'paid', 'failed')),
  error text,
  updated_at timestamptz not null default now()
);
alter table sysadmin.plan_charges enable row level security;
revoke all on sysadmin.plan_charges from anon, authenticated;

create or replace function integrations.plan_billing_info(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('tenant_id', t.id, 'name', t.name,
    'email', (select u.email from public.tenant_members m join auth.users u on u.id = m.user_id
              where m.tenant_id = t.id and m.role = 'owner' order by m.created_at limit 1),
    'customer', s.stripe_customer, 'status', s.status, 'amount_cents', s.amount_cents, 'currency', s.currency,
    'card_last4', s.card_last4, 'paid_through', s.paid_through, 'quoted_at', s.quoted_at,
    'last_invoice', s.last_invoice,
    'last_invoice_credited', exists (select 1 from sysadmin.plan_charges c where c.invoice = s.last_invoice and c.status = 'paid'))
  from public.tenants t left join sysadmin.plan_subscriptions s on s.tenant_id = t.id
  where t.id = p_tenant;
$$;

create or replace function integrations.plan_billing_record(p_tenant uuid, p_status text, p_invoice text, p_url text, p_error text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype; v_done text;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if not found then raise exception 'No subscription for this company'; end if;
  if p_invoice is not null then
    select status into v_done from sysadmin.plan_charges where invoice = p_invoice;
    if v_done is not null and exists (select 1 from sysadmin.plan_charges where invoice = p_invoice and tenant_id <> p_tenant) then
      raise exception 'That invoice belongs to another company';
    end if;
  end if;

  if p_status = 'pending' then
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    insert into sysadmin.plan_charges (invoice, tenant_id, status) values (p_invoice, p_tenant, 'pending')
    on conflict (invoice) do nothing;
    update sysadmin.plan_subscriptions set last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url), updated_at = now()
     where tenant_id = p_tenant;
  elsif p_status = 'paid' then
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    if v_done = 'paid' then
      null;  -- already credited: never a second month for one payment
    else
      insert into sysadmin.plan_charges (invoice, tenant_id, status) values (p_invoice, p_tenant, 'paid')
      on conflict (invoice) do update set status = 'paid', error = null, updated_at = now();
      update sysadmin.plan_subscriptions
         set status = 'active', failed_count = 0, last_error = null, last_charged_at = now(),
             last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url),
             paid_through = greatest(coalesce(paid_through, now()), now()) + interval '1 month', updated_at = now()
       where tenant_id = p_tenant;
      insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
      values (p_tenant, 'paid', 'card subscription', null, now())
      on conflict (tenant_id) do update set plan = 'paid', reason = 'card subscription', set_by = null, set_at = now();
      perform sysadmin.log('plan_charge_paid', null, p_tenant, jsonb_build_object('invoice', p_invoice));
    end if;
  elsif p_status = 'failed' then
    if v_done = 'paid' then
      null;  -- that invoice was paid after all
    else
      if p_invoice is not null then
        insert into sysadmin.plan_charges (invoice, tenant_id, status, error) values (p_invoice, p_tenant, 'failed', left(p_error, 300))
        on conflict (invoice) do update set status = 'failed', error = excluded.error, updated_at = now();
      end if;
      update sysadmin.plan_subscriptions
         set status = case when s.status in ('active', 'past_due') then 'past_due' else s.status end,
             failed_count = failed_count + 1, last_error = left(coalesce(p_error, 'The card was declined'), 300),
             last_charged_at = now(), last_invoice = coalesce(p_invoice, last_invoice), last_invoice_url = coalesce(p_url, last_invoice_url),
             updated_at = now()
       where tenant_id = p_tenant;
      perform sysadmin.log('plan_charge_failed', null, p_tenant, jsonb_build_object('invoice', p_invoice, 'error', p_error));
    end if;
  else
    raise exception 'Unknown charge status %', p_status;
  end if;
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object('status', s.status, 'paid_through', s.paid_through, 'plan', sysadmin.tenant_plan(p_tenant), 'last_invoice', s.last_invoice);
end;
$$;

-- Subscriptions unpaid 7 days past their paid-through date go back to the free plan (data kept).
-- Returns their open invoice so the service can void it and it can't be paid by mistake later.
create or replace function integrations.plan_billing_lapse()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_out jsonb;
begin
  with gone as (
    update sysadmin.plan_subscriptions s set status = 'cancelled', updated_at = now()
     where s.status in ('active', 'past_due') and s.paid_through is not null and s.paid_through < now() - interval '7 days'
     returning s.tenant_id, s.last_invoice
  ), down as (
    update sysadmin.tenant_plans p set plan = 'free', reason = 'card subscription unpaid', set_by = null, set_at = now()
      from gone where p.tenant_id = gone.tenant_id and p.reason = 'card subscription'
     returning p.tenant_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('tenant_id', g.tenant_id,
           'last_invoice', case when exists (select 1 from sysadmin.plan_charges c where c.invoice = g.last_invoice and c.status = 'paid') then null else g.last_invoice end)), '[]'::jsonb)
    into v_out from gone g;
  return v_out;
end;
$$;

-- Old 6828 lapse inside 'failed' is gone; plan_billing_lapse does it on time.
create or replace function public.platform_set_quote(p_tenant uuid, p_amount_cents integer, p_currency text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cur text := lower(trim(coalesce(p_currency, '')));
begin
  perform sysadmin.require_admin();
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  if p_amount_cents is null or p_amount_cents < 100 then raise exception 'Enter a monthly price of at least 1.00'; end if;
  if v_cur !~ '^[a-z]{3}$' then raise exception 'Enter a 3-letter currency code, such as USD or AED'; end if;
  if v_cur = any (array['bif','clp','djf','gnf','jpy','kmf','krw','mga','pyg','rwf','ugx','vnd','vuv','xaf','xof','xpf','isk','huf','twd',
                        'bhd','jod','kwd','omr','tnd']) then
    raise exception 'Use a currency with 2 decimals, such as USD, EUR, GBP, AED or SAR';
  end if;
  insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency, quoted_at, quoted_by, quote_note)
  values (p_tenant, 'quoted', p_amount_cents, v_cur, now(), auth.uid(), nullif(trim(coalesce(p_note, '')), ''))
  on conflict (tenant_id) do update
    set status = case when sysadmin.plan_subscriptions.status in ('active', 'past_due') then sysadmin.plan_subscriptions.status else 'quoted' end,
        amount_cents = excluded.amount_cents, currency = excluded.currency,
        quoted_at = now(), quoted_by = auth.uid(), quote_note = excluded.quote_note, updated_at = now();
  perform sysadmin.log('plan_quote_set', null, p_tenant, jsonb_build_object('amount_cents', p_amount_cents, 'currency', v_cur));
  return public.platform_upgrade_requests();
end;
$$;

revoke all on function integrations.plan_billing_info(uuid) from public, anon, authenticated;
revoke all on function integrations.plan_billing_record(uuid, text, text, text, text) from public, anon, authenticated;
revoke all on function integrations.plan_billing_lapse() from public, anon, authenticated;
grant execute on function integrations.plan_billing_info(uuid) to service_role;
grant execute on function integrations.plan_billing_record(uuid, text, text, text, text) to service_role;
grant execute on function integrations.plan_billing_lapse() to service_role;
