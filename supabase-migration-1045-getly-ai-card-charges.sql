-- 1045: Get-ly AI usage is charged to the company's card each month (founder approved real charges, 2026-11-22).
-- Same card, Stripe customer and charger as Developer API billing (integrations.api_billing, integration-service
-- api-billing.js). Only Get-ly AI usage (core.ai_usage.mode = 'getly') from integrations.api_billing_config.live_since on
-- is billed; own-key usage is never billed by Get-ly. Which Stripe account is charged is decided by the
-- STRIPE_SECRET_KEY on integration-service: a test key charges nothing real.
--   * integrations.ai_charges: one row per company and finished month
--   * ai_charges_due / ai_charge_record / ai_charge_update: service role only, used by the charger and webhook
--   * core.ai_begin: Get-ly AI needs a saved card while billing is live, and stops after a failed AI bill
--   * core.ai_configure: switching to Get-ly AI needs a saved card while billing is live
--   * core.ai_billing(p_tenant): card and last bills for Settings → AI

create table if not exists integrations.ai_charges (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  month date not null,
  calls int not null default 0,
  amount_cents int not null,
  status text not null check (status in ('pending','paid','failed','waived')),
  stripe_invoice_id text,
  hosted_invoice_url text,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, month)
);
alter table integrations.ai_charges enable row level security;
revoke all on integrations.ai_charges from public, anon, authenticated;

create or replace function integrations.ai_charges_due() returns json
language sql stable security definer set search_path = '' as $$
  select coalesce(json_agg(x), '[]'::json) from (
    select u.tenant_id, date_trunc('month', u.created_at at time zone 'UTC')::date as month, count(*)::int as calls,
      round(sum(u.charge_usd) * 100)::int as amount_cents,
      b.stripe_customer_id as customer, b.card_last4
    from core.ai_usage u
    left join integrations.api_billing b on b.tenant_id = u.tenant_id
    where u.mode = 'getly'
      and u.created_at < date_trunc('month', now() at time zone 'UTC') at time zone 'UTC'
      and u.created_at >= (date_trunc('month', now() at time zone 'UTC') - interval '3 months') at time zone 'UTC'
      and u.created_at >= (select coalesce(c.live_since, 'infinity'::date) from integrations.api_billing_config c)::timestamp at time zone 'UTC'
    group by u.tenant_id, date_trunc('month', u.created_at at time zone 'UTC'), b.stripe_customer_id, b.card_last4
  ) x where x.amount_cents > 0
    and not exists (select 1 from integrations.ai_charges c where c.tenant_id = x.tenant_id and c.month = x.month);
$$;

create or replace function integrations.ai_charge_record(p_tenant uuid, p_month date, p_calls int, p_amount int,
  p_status text, p_invoice text, p_url text, p_error text) returns void
language sql security definer set search_path = '' as $$
  insert into integrations.ai_charges (tenant_id, month, calls, amount_cents, status, stripe_invoice_id, hosted_invoice_url, error)
    values (p_tenant, p_month, p_calls, p_amount, p_status, p_invoice, p_url, left(p_error, 300))
  on conflict (tenant_id, month) do update set status = excluded.status,
    stripe_invoice_id = coalesce(excluded.stripe_invoice_id, integrations.ai_charges.stripe_invoice_id),
    hosted_invoice_url = coalesce(excluded.hosted_invoice_url, integrations.ai_charges.hosted_invoice_url),
    error = excluded.error, updated_at = now()
  where integrations.ai_charges.status <> 'paid';
$$;

create or replace function integrations.ai_charge_update(p_invoice text, p_status text, p_url text, p_error text) returns void
language sql security definer set search_path = '' as $$
  update integrations.ai_charges set status = p_status, hosted_invoice_url = coalesce(p_url, hosted_invoice_url),
    error = case when p_status = 'paid' then null else left(p_error, 300) end, updated_at = now()
  where stripe_invoice_id = p_invoice and p_status in ('paid', 'failed') and (status <> 'paid' or p_status = 'paid');
$$;

revoke all on function integrations.ai_charges_due(), integrations.ai_charge_record(uuid, date, int, int, text, text, text, text),
  integrations.ai_charge_update(text, text, text, text) from public, anon, authenticated;
grant execute on function integrations.ai_charges_due(), integrations.ai_charge_record(uuid, date, int, int, text, text, text, text),
  integrations.ai_charge_update(text, text, text, text) to service_role;

-- What blocks Get-ly AI for billing reasons (null = nothing)
create or replace function core.ai_billing_block(p_tenant uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when not coalesce(c.billing_live, false) then null
    when exists (select 1 from integrations.ai_charges x where x.tenant_id = p_tenant and x.status = 'failed') then 'failed'
    when c.card_required and (select b.card_last4 from integrations.api_billing b where b.tenant_id = p_tenant) is null then 'card'
  end
  from (select 1) one left join integrations.api_billing_config c on true;
$$;
revoke all on function core.ai_billing_block(uuid) from public, anon, authenticated;

-- Card and bills for Settings → AI (members of the company only)
create or replace function core.ai_billing(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant); b integrations.api_billing; live boolean;
begin
  if v_role is null then raise exception 'You don''t have access to that company' using errcode = '42501'; end if;
  select * into b from integrations.api_billing where tenant_id = p_tenant;
  select coalesce(c.billing_live, false) into live from (select 1) one left join integrations.api_billing_config c on true;
  return jsonb_build_object(
    'live', live,
    'card', case when b.card_last4 is not null then jsonb_build_object('brand', b.card_brand, 'last4', b.card_last4, 'exp', b.card_exp) end,
    'block', core.ai_billing_block(p_tenant),
    'bills', coalesce((select jsonb_agg(jsonb_build_object('month', x.month, 'calls', x.calls, 'amount', x.amount_cents / 100.0,
        'status', x.status, 'url', x.hosted_invoice_url, 'error', x.error) order by x.month desc)
      from (select * from integrations.ai_charges where tenant_id = p_tenant order by month desc limit 12) x), '[]'::jsonb));
end $$;
revoke all on function core.ai_billing(uuid) from public, anon;
grant execute on function core.ai_billing(uuid) to authenticated;

do $do$
declare d text; before text;
begin
  d := pg_get_functiondef('core.ai_begin(uuid,text)'::regprocedure);
  before := d;
  d := replace(d, $r$  spent := (core.ai_month_spend(p_tenant)->>'counted')::numeric;$r$,
    $r$  if s.mode = 'getly' and core.ai_billing_block(p_tenant) is not null then
    return jsonb_build_object('allowed', false, 'reason', 'billing_' || core.ai_billing_block(p_tenant), 'can_manage', v_role in ('owner','admin'));
  end if;
  spent := (core.ai_month_spend(p_tenant)->>'counted')::numeric;$r$);
  if d = before then raise exception 'ai_begin patch did not match'; end if;
  execute d;

  d := pg_get_functiondef('core.ai_configure(uuid,text,numeric,boolean)'::regprocedure);
  before := d;
  d := replace(d, $r$  insert into core.ai_settings(tenant_id, mode, monthly_cap_usd,$r$,
    $r$  if p_mode = 'getly' and core.ai_billing_block(p_tenant) = 'card' then
    raise exception 'Add a card first: Developer API → Billing. Get-ly AI usage is charged to it each month.';
  end if;
  if p_mode = 'getly' and core.ai_billing_block(p_tenant) = 'failed' then
    raise exception 'Your last Get-ly AI bill could not be charged. Update the card in Developer API → Billing first.';
  end if;
  insert into core.ai_settings(tenant_id, mode, monthly_cap_usd,$r$);
  if d = before then raise exception 'ai_configure patch did not match'; end if;
  execute d;
end $do$;

-- Failed AI bills to retry when the card changes (the charger retries once per card)
create or replace function integrations.ai_charges_failed() returns json
language sql stable security definer set search_path = '' as $$
  select coalesce(json_agg(json_build_object('tenant_id', c.tenant_id, 'month', c.month, 'invoice', c.stripe_invoice_id, 'card_last4', b.card_last4)), '[]'::json)
  from integrations.ai_charges c join integrations.api_billing b on b.tenant_id = c.tenant_id
  where c.status = 'failed' and c.stripe_invoice_id is not null and b.card_last4 is not null;
$$;
revoke all on function integrations.ai_charges_failed() from public, anon, authenticated;
grant execute on function integrations.ai_charges_failed() to service_role;
