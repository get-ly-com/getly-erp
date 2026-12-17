-- 6828: in-app upgrade, quote first, then card (founder's choice 2026-12-17; pricing stays a custom quote).
--   1. A free company asks to upgrade (public.request_upgrade).
--   2. A platform admin sets its monthly price (public.platform_set_quote).
--   3. The company saves a card on Stripe's own page and the first month is charged at once; the
--      integration-service asks Stripe itself (no webhook needed) and records the result here.
--   4. A paid charge switches the company to the 'paid' plan; the service charges again each month.
--      A failed charge marks it past due; after 7 days unpaid past its paid-through date it goes
--      back to the free plan (data kept, extra modules lock as after a trial).
-- Cards never touch ErpJoy: Stripe keeps them. Only the brand and last 4 digits are stored.
-- Rollback: supabase/rollback/6828_plan_billing_down.sql

create table if not exists sysadmin.plan_subscriptions (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  status text not null default 'requested'
    check (status in ('requested', 'quoted', 'active', 'past_due', 'cancelled')),
  note text,
  requested_at timestamptz,
  requested_by uuid,
  amount_cents integer check (amount_cents is null or amount_cents >= 100),
  currency text check (currency is null or currency ~ '^[a-z]{3}$'),
  quoted_at timestamptz,
  quoted_by uuid,
  quote_note text,
  stripe_customer text unique,
  card_brand text,
  card_last4 text,
  card_saved_at timestamptz,
  paid_through timestamptz,
  last_charged_at timestamptz,
  last_invoice text,
  last_invoice_url text,
  last_error text,
  failed_count integer not null default 0,
  updated_at timestamptz not null default now()
);
alter table sysadmin.plan_subscriptions enable row level security;
revoke all on sysadmin.plan_subscriptions from anon, authenticated;

-- What the company's owners and admins see on Plan & billing
create or replace function public.my_upgrade(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype;
begin
  perform accounting.require_manager(p_tenant);
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object(
    'plan', sysadmin.tenant_plan(p_tenant),
    'status', s.status,
    'note', s.note,
    'requested_at', s.requested_at,
    'amount_cents', s.amount_cents,
    'currency', s.currency,
    'quoted_at', s.quoted_at,
    'quote_note', s.quote_note,
    'card_brand', s.card_brand,
    'card_last4', s.card_last4,
    'paid_through', s.paid_through,
    'last_charged_at', s.last_charged_at,
    'last_invoice_url', s.last_invoice_url,
    'last_error', s.last_error);
end;
$$;
revoke all on function public.my_upgrade(uuid) from public, anon;
grant execute on function public.my_upgrade(uuid) to authenticated;

create or replace function public.request_upgrade(p_tenant uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_status text; v_note text := nullif(left(trim(coalesce(p_note, '')), 2000), '');
begin
  perform accounting.require_manager(p_tenant);
  select status into v_status from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  if v_status in ('active', 'past_due') or sysadmin.tenant_plan(p_tenant) = 'paid' then
    raise exception 'Your company is already on a paid plan.';
  end if;
  insert into sysadmin.plan_subscriptions (tenant_id, status, note, requested_at, requested_by)
  values (p_tenant, 'requested', v_note, now(), auth.uid())
  on conflict (tenant_id) do update
    set status = case when sysadmin.plan_subscriptions.status = 'quoted' then 'quoted' else 'requested' end,
        note = coalesce(excluded.note, sysadmin.plan_subscriptions.note),
        requested_at = now(), requested_by = auth.uid(), updated_at = now();
  perform sysadmin.log('plan_upgrade_requested', null, p_tenant, jsonb_build_object('note', v_note));
  return public.my_upgrade(p_tenant);
end;
$$;
revoke all on function public.request_upgrade(uuid, text) from public, anon;
grant execute on function public.request_upgrade(uuid, text) to authenticated;

-- Platform admin: every upgrade request and subscription, newest first
create or replace function public.platform_upgrade_requests()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'tenant_id', s.tenant_id, 'company', t.name, 'plan', sysadmin.tenant_plan(s.tenant_id),
      'status', s.status, 'note', s.note, 'requested_at', s.requested_at,
      'amount_cents', s.amount_cents, 'currency', s.currency, 'quoted_at', s.quoted_at, 'quote_note', s.quote_note,
      'card_last4', s.card_last4, 'paid_through', s.paid_through, 'last_error', s.last_error,
      'owner_email', (select u.email from public.tenant_members m join auth.users u on u.id = m.user_id
                      where m.tenant_id = s.tenant_id and m.role = 'owner' order by m.created_at limit 1))
      order by coalesce(s.requested_at, s.updated_at) desc)
    from sysadmin.plan_subscriptions s join public.tenants t on t.id = s.tenant_id), '[]'::jsonb);
end;
$$;
revoke all on function public.platform_upgrade_requests() from public, anon;
grant execute on function public.platform_upgrade_requests() to authenticated;

-- Platform admin: set (or change) a company's monthly price. A change to an active subscription
-- applies from the next monthly charge.
create or replace function public.platform_set_quote(p_tenant uuid, p_amount_cents integer, p_currency text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cur text := lower(trim(coalesce(p_currency, '')));
begin
  perform sysadmin.require_admin();
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  if p_amount_cents is null or p_amount_cents < 100 then raise exception 'Enter a monthly price of at least 1.00'; end if;
  if v_cur !~ '^[a-z]{3}$' then raise exception 'Enter a 3-letter currency code, such as USD or AED'; end if;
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
revoke all on function public.platform_set_quote(uuid, integer, text, text) from public, anon;
grant execute on function public.platform_set_quote(uuid, integer, text, text) to authenticated;

-- ---- For the integration-service only (service role) ----

create or replace function integrations.plan_billing_info(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('tenant_id', t.id, 'name', t.name,
    'email', (select u.email from public.tenant_members m join auth.users u on u.id = m.user_id
              where m.tenant_id = t.id and m.role = 'owner' order by m.created_at limit 1),
    'customer', s.stripe_customer, 'status', s.status, 'amount_cents', s.amount_cents, 'currency', s.currency,
    'card_last4', s.card_last4, 'paid_through', s.paid_through, 'last_invoice', s.last_invoice)
  from public.tenants t left join sysadmin.plan_subscriptions s on s.tenant_id = t.id
  where t.id = p_tenant;
$$;

create or replace function integrations.plan_billing_set_customer(p_tenant uuid, p_customer text)
returns void language sql security definer set search_path = '' as $$
  update sysadmin.plan_subscriptions set stripe_customer = p_customer, updated_at = now()
  where tenant_id = p_tenant and stripe_customer is null;
$$;

create or replace function integrations.plan_billing_set_card(p_tenant uuid, p_brand text, p_last4 text)
returns void language sql security definer set search_path = '' as $$
  update sysadmin.plan_subscriptions
     set card_brand = left(p_brand, 20), card_last4 = left(p_last4, 4), card_saved_at = now(), updated_at = now()
   where tenant_id = p_tenant;
$$;

-- Subscriptions to charge now: paid-through date reached (active), or a past-due one not retried today
create or replace function integrations.plan_billing_due()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('tenant_id', s.tenant_id, 'customer', s.stripe_customer,
    'amount_cents', s.amount_cents, 'currency', s.currency, 'paid_through', s.paid_through,
    'status', s.status, 'last_invoice', s.last_invoice)), '[]'::jsonb)
  from sysadmin.plan_subscriptions s
  where s.stripe_customer is not null and s.card_last4 is not null and s.amount_cents is not null
    and ((s.status = 'active' and s.paid_through <= now())
      or (s.status = 'past_due' and coalesce(s.last_charged_at, '-infinity') < now() - interval '1 day'));
$$;

-- The result of one charge. Paid: one more month and the paid plan. Failed: past due, and back to
-- free once 7 days have gone by unpaid after the paid-through date. A failed first charge keeps the quote.
create or replace function integrations.plan_billing_record(p_tenant uuid, p_status text, p_invoice text, p_url text, p_error text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if not found then raise exception 'No subscription for this company'; end if;
  if p_status = 'paid' then
    update sysadmin.plan_subscriptions
       set status = 'active', failed_count = 0, last_error = null, last_charged_at = now(),
           last_invoice = p_invoice, last_invoice_url = p_url,
           paid_through = greatest(coalesce(paid_through, now()), now()) + interval '1 month', updated_at = now()
     where tenant_id = p_tenant;
    insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
    values (p_tenant, 'paid', 'card subscription', null, now())
    on conflict (tenant_id) do update set plan = 'paid', reason = 'card subscription', set_by = null, set_at = now();
    perform sysadmin.log('plan_charge_paid', null, p_tenant, jsonb_build_object('invoice', p_invoice));
  elsif p_status = 'failed' then
    update sysadmin.plan_subscriptions
       set status = case when s.status in ('active', 'past_due') then 'past_due' else s.status end,
           failed_count = failed_count + 1, last_error = left(coalesce(p_error, 'The card was declined'), 300),
           last_charged_at = now(), last_invoice = coalesce(p_invoice, last_invoice), last_invoice_url = coalesce(p_url, last_invoice_url),
           updated_at = now()
     where tenant_id = p_tenant;
    if s.status in ('active', 'past_due') and s.paid_through is not null and s.paid_through < now() - interval '7 days' then
      update sysadmin.plan_subscriptions set status = 'cancelled', updated_at = now() where tenant_id = p_tenant;
      update sysadmin.tenant_plans set plan = 'free', reason = 'card subscription unpaid', set_by = null, set_at = now()
       where tenant_id = p_tenant and reason = 'card subscription';
    end if;
    perform sysadmin.log('plan_charge_failed', null, p_tenant, jsonb_build_object('invoice', p_invoice, 'error', p_error));
  else
    raise exception 'Unknown charge status %', p_status;
  end if;
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object('status', s.status, 'paid_through', s.paid_through, 'plan', sysadmin.tenant_plan(p_tenant));
end;
$$;

revoke all on function integrations.plan_billing_info(uuid) from public, anon, authenticated;
revoke all on function integrations.plan_billing_set_customer(uuid, text) from public, anon, authenticated;
revoke all on function integrations.plan_billing_set_card(uuid, text, text) from public, anon, authenticated;
revoke all on function integrations.plan_billing_due() from public, anon, authenticated;
revoke all on function integrations.plan_billing_record(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function integrations.plan_billing_info(uuid) to service_role;
grant execute on function integrations.plan_billing_set_customer(uuid, text) to service_role;
grant execute on function integrations.plan_billing_set_card(uuid, text, text) to service_role;
grant execute on function integrations.plan_billing_due() to service_role;
grant execute on function integrations.plan_billing_record(uuid, text, text, text, text) to service_role;
