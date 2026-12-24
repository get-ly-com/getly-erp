-- Undo 9500. It stops if a refund was sent or credit is left, because undoing would lose track of that money.
do $$ begin
  if exists (select 1 from sysadmin.plan_refunds where status <> 'failed') then raise exception '9500 undo: there are refunds. Keep 9500, or save them somewhere first.'; end if;
  if exists (select 1 from sysadmin.plan_credits group by tenant_id, currency having sum(amount_cents) > 0) then raise exception '9500 undo: companies still have credit. Take it back first.'; end if;
  if exists (select 1 from sysadmin.plan_charges where status in ('pending', 'failed') and credit_cents > 0) then raise exception '9500 undo: an open payment uses credit. Wait until it is paid or cancelled.'; end if;
end $$;
delete from sysadmin.server_key_functions where service = 'billing' and fn in ('integrations.plan_billing_prepare', 'integrations.plan_billing_void', 'integrations.plan_billing_to_void', 'integrations.plan_billing_unsure', 'integrations.plan_refunds_due', 'integrations.plan_refund_record');
delete from sysadmin.admin_actions where action in ('platform_plan_payments', 'platform_plan_codes', 'platform_plan_refund', 'platform_plan_credit', 'platform_plan_code_save', 'platform_plan_discount_end');
drop function public.platform_plan_payments(text), public.platform_plan_refund(text, int, text, boolean, uuid), public.platform_plan_credit(uuid, int, text, uuid), public.platform_plan_codes(),
  public.platform_plan_code_save(uuid, jsonb), public.platform_plan_discount_end(uuid), public.plan_code_use(uuid, text);
drop function integrations.plan_billing_prepare(uuid, text, text), integrations.plan_billing_void(uuid, text), integrations.plan_billing_to_void(), integrations.plan_billing_unsure(), integrations.plan_refunds_due(),
  integrations.plan_refund_record(uuid, text, text, text);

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
    end if;
  else
    raise exception 'Unknown charge status %', p_status;
  end if;
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object('status', s.status, 'paid_through', s.paid_through, 'plan', sysadmin.tenant_plan(p_tenant), 'last_invoice', s.last_invoice);
end;
$$;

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

drop function sysadmin.plan_reason(text), sysadmin.plan_tell_company(uuid, text, text, text), sysadmin.plan_open_invoice(uuid), sysadmin.plan_charge_lines(sysadmin.plan_charges),
  sysadmin.plan_next(uuid, text), sysadmin.plan_money(int, text), sysadmin.plan_credit_left(uuid, text, text), sysadmin.plan_min_charge(text);
drop table sysadmin.plan_refunds, sysadmin.plan_credits, sysadmin.plan_code_tries;
update sysadmin.plan_subscriptions s set last_invoice = null where exists (select 1 from sysadmin.plan_charges c where c.invoice = s.last_invoice and c.status = 'void');   -- may be gone at Stripe
delete from sysadmin.plan_charges where status = 'void';   -- never paid
alter table sysadmin.plan_charges drop constraint plan_charges_status_check;
alter table sysadmin.plan_charges add constraint plan_charges_status_check check (status in ('pending', 'paid', 'failed'));
drop index sysadmin.plan_charges_tenant;
alter table sysadmin.plan_charges drop column price_cents, drop column discount_cents, drop column credit_cents, drop column total_cents, drop column currency, drop column code_use,
  drop column created_at, drop column paid_at;
drop table sysadmin.plan_code_uses, sysadmin.plan_codes;
