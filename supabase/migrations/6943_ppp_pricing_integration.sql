-- 6943: PPP Pricing Integration - Extend regional pricing with audit log, lock-in, and addon support
-- Extends 6830 with:
-- 1. Audit trail for all pricing changes
-- 2. Country tier lock-in mechanism (prevent arbitrage)
-- 3. Apply flags for attach modules + transaction upgrades
-- 4. Admin analytics functions

-- Pricing audit log - track all changes with reason
create table if not exists sysadmin.pricing_changes_audit (
  id uuid primary key default gen_random_uuid(),
  country_code text not null,
  plan_key text,
  old_price numeric(12, 2),
  old_currency text,
  new_price numeric(12, 2) not null,
  new_currency text not null,
  old_ppp_multiplier numeric(4, 2),
  new_ppp_multiplier numeric(4, 2) not null,
  changed_by uuid not null,  -- admin user id
  change_reason text,         -- why was this changed?
  impact_percent numeric(5, 2), -- estimated conversion impact %
  created_at timestamptz not null default now()
);

create index if not exists pricing_changes_audit_country_idx on sysadmin.pricing_changes_audit (country_code);
create index if not exists pricing_changes_audit_created_idx on sysadmin.pricing_changes_audit (created_at desc);

comment on table sysadmin.pricing_changes_audit is 'Audit trail for all pricing tier changes with admin approval and impact estimates';

-- Extend pricing_tiers with addon flags
alter table if exists sysadmin.pricing_tiers
  add column if not exists apply_to_attach_modules boolean default false,
  add column if not exists apply_to_transaction_upgrades boolean default false;

comment on column sysadmin.pricing_tiers.apply_to_attach_modules is 'Whether PPP pricing applies when users add modules to their plan';
comment on column sysadmin.pricing_tiers.apply_to_transaction_upgrades is 'Whether PPP pricing applies to transaction count upgrades';

-- User country tier lock-in
-- Once a user picks a tier at first login, they cannot switch to get cheaper pricing
create table if not exists sysadmin.user_pricing_tier_lock (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  locked_country_code text not null,
  locked_region text not null,
  locked_ppp_multiplier numeric(4, 2) not null,
  locked_at timestamptz not null default now(),
  can_re_tier_at timestamptz,  -- NULL = never, or future date for annual re-tier
  ip_address_at_lock text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint user_pricing_tier_lock_user_id_key unique (user_id)
);

create index if not exists user_pricing_tier_lock_user_idx on sysadmin.user_pricing_tier_lock (user_id);
create index if not exists user_pricing_tier_lock_locked_country_idx on sysadmin.user_pricing_tier_lock (locked_country_code);

comment on table sysadmin.user_pricing_tier_lock is 'Locks user to their initial country pricing tier for 12 months to prevent arbitrage abuse';
comment on column sysadmin.user_pricing_tier_lock.can_re_tier_at is 'Date when user can change tiers (null = locked forever, default = 12 months)';

-- Function to lock user to country tier (called at first signup/login)
create or replace function sysadmin.lock_user_to_country_tier(
  p_user_id uuid,
  p_country_code text,
  p_ip_address text default null
)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_pricing record;
  v_lock_id uuid;
begin
  -- Get pricing tier for country
  select country_code, region, ppp_multiplier
  into v_pricing
  from sysadmin.pricing_tiers
  where country_code = upper(p_country_code) and plan_key = 'starter'
  limit 1;

  if not found then
    -- Fallback to US pricing
    select 'US'::text, 'us-eu'::text, 1.0::numeric into v_pricing;
  end if;

  -- Insert or ignore (in case called twice)
  insert into sysadmin.user_pricing_tier_lock (
    user_id,
    locked_country_code,
    locked_region,
    locked_ppp_multiplier,
    can_re_tier_at,
    ip_address_at_lock
  ) values (
    p_user_id,
    (v_pricing).country_code,
    (v_pricing).region,
    (v_pricing).ppp_multiplier,
    now() + interval '12 months',
    p_ip_address
  )
  on conflict (user_id) do nothing
  returning id into v_lock_id;

  return jsonb_build_object(
    'user_id', p_user_id,
    'locked_country_code', (v_pricing).country_code,
    'locked_region', (v_pricing).region,
    'locked_ppp_multiplier', (v_pricing).ppp_multiplier,
    'locked_id', coalesce(v_lock_id, 'already-locked')
  );
end;
$function$;

grant execute on function sysadmin.lock_user_to_country_tier(uuid, text, text) to authenticated;

-- Function to record pricing changes with audit trail
create or replace function sysadmin.record_pricing_change(
  p_country_code text,
  p_plan_key text,
  p_new_price numeric,
  p_new_currency text,
  p_new_ppp_multiplier numeric,
  p_change_reason text default null,
  p_impact_percent numeric default null
)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_audit_id uuid;
  v_old_price numeric;
  v_old_currency text;
  v_old_ppp numeric;
  v_user_id uuid;
begin
  perform sysadmin.require_admin();

  -- Get current admin user
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'No authenticated user';
  end if;

  -- Get old values
  select local_price, local_currency, ppp_multiplier
  into v_old_price, v_old_currency, v_old_ppp
  from sysadmin.pricing_tiers
  where country_code = upper(p_country_code) and plan_key = lower(p_plan_key);

  -- Record audit entry
  insert into sysadmin.pricing_changes_audit (
    country_code, plan_key, old_price, old_currency, old_ppp_multiplier,
    new_price, new_currency, new_ppp_multiplier,
    changed_by, change_reason, impact_percent
  ) values (
    upper(p_country_code),
    lower(p_plan_key),
    v_old_price,
    v_old_currency,
    v_old_ppp,
    p_new_price,
    upper(p_new_currency),
    p_new_ppp_multiplier,
    v_user_id,
    p_change_reason,
    p_impact_percent
  )
  returning id into v_audit_id;

  -- Update pricing tier
  perform sysadmin.upsert_pricing_tier(
    p_country_code,
    p_plan_key,
    p_new_currency,
    p_new_price,
    p_new_ppp_multiplier
  );

  return jsonb_build_object(
    'audit_id', v_audit_id,
    'country_code', upper(p_country_code),
    'plan_key', lower(p_plan_key),
    'change_reason', p_change_reason,
    'impact_percent', p_impact_percent,
    'recorded_at', now()
  );
end;
$function$;

grant execute on function sysadmin.record_pricing_change(text, text, numeric, text, numeric, text, numeric) to authenticated;

-- Get user's locked pricing tier
create or replace function sysadmin.get_user_locked_tier(p_user_id uuid)
returns jsonb
language sql stable security definer set search_path to ''
as $function$
  select jsonb_build_object(
    'user_id', u.user_id,
    'locked_country_code', u.locked_country_code,
    'locked_region', u.locked_region,
    'locked_ppp_multiplier', u.locked_ppp_multiplier,
    'locked_at', u.locked_at,
    'can_re_tier_at', u.can_re_tier_at,
    'is_locked', case when u.can_re_tier_at > now() then true else false end
  )
  from sysadmin.user_pricing_tier_lock u
  where u.user_id = p_user_id;
$function$;

grant execute on function sysadmin.get_user_locked_tier(uuid) to authenticated;

-- Analytics: Conversion by country tier
create or replace function sysadmin.get_conversion_by_tier()
returns table (
  region text,
  ppp_multiplier numeric,
  total_signups bigint,
  paid_subscribers bigint,
  conversion_rate numeric
)
language sql stable security definer set search_path to ''
as $function$
  with signups_by_tier as (
    select
      u.locked_region as region,
      u.locked_ppp_multiplier,
      count(*) as total_signups,
      count(distinct case when s.id is not null then u.user_id end) as paid_count
    from sysadmin.user_pricing_tier_lock u
    left join billing.subscriptions s on u.user_id = s.user_id and s.status in ('active', 'trialing')
    where u.locked_at >= now() - interval '90 days'
    group by u.locked_region, u.locked_ppp_multiplier
  )
  select
    region,
    ppp_multiplier,
    total_signups,
    paid_count as paid_subscribers,
    (paid_count::numeric / total_signups::numeric * 100)::numeric as conversion_rate
  from signups_by_tier
  order by ppp_multiplier desc;
$function$;

grant execute on function sysadmin.get_conversion_by_tier() to authenticated;

-- Analytics: LTV by country tier
create or replace function sysadmin.get_ltv_by_tier()
returns table (
  region text,
  ppp_multiplier numeric,
  total_subscribers bigint,
  avg_lifetime_value_usd numeric,
  avg_mrr_local_currency numeric,
  currency_code text
)
language sql stable security definer set search_path to ''
as $function$
  with subscriber_metrics as (
    select
      u.locked_region as region,
      u.locked_ppp_multiplier,
      u.locked_country_code,
      s.id,
      s.user_id,
      s.current_period_end,
      pt.local_price,
      pt.local_currency,
      (pt.local_price * u.locked_ppp_multiplier) as mrr_equivalent_usd
    from sysadmin.user_pricing_tier_lock u
    left join billing.subscriptions s on u.user_id = s.user_id and s.status in ('active', 'trialing')
    left join sysadmin.pricing_tiers pt on u.locked_country_code = pt.country_code
      and pt.plan_key = lower(coalesce(s.metadata->>'plan', 'starter'))
    where u.locked_at >= now() - interval '12 months'
  )
  select
    region,
    ppp_multiplier,
    count(distinct user_id)::bigint,
    (avg(mrr_equivalent_usd) * 12)::numeric as avg_lifetime_value_usd,
    avg(local_price)::numeric as avg_mrr_local_currency,
    max(local_currency)::text as currency_code
  from subscriber_metrics
  where mrr_equivalent_usd is not null
  group by region, ppp_multiplier
  order by avg_lifetime_value_usd desc;
$function$;

grant execute on function sysadmin.get_ltv_by_tier() to authenticated;

-- Analytics: Revenue by country tier
create or replace function sysadmin.get_revenue_by_tier()
returns table (
  region text,
  ppp_multiplier numeric,
  total_mrrlocal numeric,
  total_mrr_usd numeric,
  total_arr_usd numeric
)
language sql stable security definer set search_path to ''
as $function$
  with revenue_by_tier as (
    select
      u.locked_region as region,
      u.locked_ppp_multiplier,
      pt.local_price,
      pt.local_currency,
      (pt.local_price * u.locked_ppp_multiplier) as mrr_usd,
      count(distinct s.id) as subscriber_count
    from sysadmin.user_pricing_tier_lock u
    left join billing.subscriptions s on u.user_id = s.user_id and s.status in ('active', 'trialing')
    left join sysadmin.pricing_tiers pt on u.locked_country_code = pt.country_code
      and pt.plan_key = lower(coalesce(s.metadata->>'plan', 'starter'))
    where s.id is not null
    group by u.locked_region, u.locked_ppp_multiplier, pt.local_price, pt.local_currency
  )
  select
    region,
    ppp_multiplier,
    (sum(local_price) * count(*))::numeric as total_mrrlocal,
    sum(mrr_usd * subscriber_count)::numeric as total_mrr_usd,
    (sum(mrr_usd * subscriber_count) * 12)::numeric as total_arr_usd
  from revenue_by_tier
  group by region, ppp_multiplier
  order by total_arr_usd desc;
$function$;

grant execute on function sysadmin.get_revenue_by_tier() to authenticated;

-- RPC to get pricing WITH lock-in check
create or replace function sysadmin.get_plan_pricing_with_ppp(
  p_user_id uuid,
  p_country_code text,
  p_plan_key text
)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_pricing record;
  v_locked_country text;
begin
  -- Check if user has locked tier
  select locked_country_code into v_locked_country
  from sysadmin.user_pricing_tier_lock
  where user_id = p_user_id and can_re_tier_at > now();

  -- Use locked country if exists, otherwise use provided country
  p_country_code := coalesce(v_locked_country, p_country_code);

  -- Get pricing
  select * into v_pricing
  from sysadmin.pricing_tiers
  where country_code = upper(p_country_code) and plan_key = lower(p_plan_key)
  limit 1;

  if not found then
    -- Fallback to US pricing
    select * into v_pricing
    from sysadmin.pricing_tiers
    where country_code = 'US' and plan_key = lower(p_plan_key)
    limit 1;
  end if;

  return jsonb_build_object(
    'country_code', v_pricing.country_code,
    'plan_key', v_pricing.plan_key,
    'currency', v_pricing.local_currency,
    'amount', v_pricing.local_price::text,
    'ppp_multiplier', v_pricing.ppp_multiplier::text,
    'region', v_pricing.region,
    'label', case
      when lower(v_pricing.plan_key) = 'free' then 'Free'
      when lower(v_pricing.plan_key) = 'starter' then 'Starter'
      when lower(v_pricing.plan_key) = 'pro' then 'Professional'
      when lower(v_pricing.plan_key) = 'enterprise' then 'Enterprise'
      else upper(v_pricing.plan_key)
    end,
    'is_locked', v_locked_country is not null,
    'apply_to_attach_modules', v_pricing.apply_to_attach_modules,
    'apply_to_transaction_upgrades', v_pricing.apply_to_transaction_upgrades
  );
end;
$function$;

grant execute on function sysadmin.get_plan_pricing_with_ppp(uuid, text, text) to authenticated;

-- Update pricing_tiers to enable addon flags for all tiers (default: false to conservative adoption)
-- Admins can flip per region as they validate pricing acceptance
update sysadmin.pricing_tiers
set apply_to_attach_modules = false, apply_to_transaction_upgrades = false
where apply_to_attach_modules is null or apply_to_transaction_upgrades is null;
