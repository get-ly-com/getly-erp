-- 6830: Dynamic pricing by country using Purchasing Power Parity (PPP)
-- Same products, 3-10x pricing variance by region (Purchasing Power Parity).
-- Pricing tiers stored per country and plan, allowing flexible regional pricing.

-- Table to store pricing by country and plan
create table if not exists sysadmin.pricing_tiers (
  id uuid primary key default gen_random_uuid(),
  country_code text not null,  -- ISO 3166-1 alpha-2 (e.g., 'AE', 'US', 'IN')
  plan_key text not null,       -- 'free', 'starter', 'pro', 'enterprise'
  local_currency text not null, -- ISO 4217 (e.g., 'AED', 'USD', 'INR')
  local_price numeric(12, 2) not null,  -- price in local currency
  ppp_multiplier numeric(4, 2) not null default 1.0, -- relative to USD base
  region text,                   -- 'middle-east', 'us-eu', 'asia-pacific', 'africa' (for grouping)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint pricing_tiers_country_plan_unique unique (country_code, plan_key)
);

create index if not exists pricing_tiers_country_idx on sysadmin.pricing_tiers (country_code);
create index if not exists pricing_tiers_plan_idx on sysadmin.pricing_tiers (plan_key);

-- Base pricing (USD equivalent) - defines standard for 1.0 multiplier
-- These are the reference prices all other regions are calculated from
insert into sysadmin.pricing_tiers (country_code, plan_key, local_currency, local_price, ppp_multiplier, region)
values
  -- Middle East & Arabia (1.0x - reference pricing)
  ('AE', 'free', 'AED', 0, 1.0, 'middle-east'),
  ('AE', 'starter', 'AED', 99, 1.0, 'middle-east'),
  ('AE', 'pro', 'AED', 299, 1.0, 'middle-east'),
  ('AE', 'enterprise', 'AED', 999, 1.0, 'middle-east'),

  ('SA', 'free', 'SAR', 0, 1.0, 'middle-east'),
  ('SA', 'starter', 'SAR', 99, 1.0, 'middle-east'),
  ('SA', 'pro', 'SAR', 299, 1.0, 'middle-east'),
  ('SA', 'enterprise', 'SAR', 999, 1.0, 'middle-east'),

  -- United Kingdom & EU (1.0x)
  ('GB', 'free', 'GBP', 0, 1.0, 'us-eu'),
  ('GB', 'starter', 'GBP', 25, 1.0, 'us-eu'),
  ('GB', 'pro', 'GBP', 75, 1.0, 'us-eu'),
  ('GB', 'enterprise', 'GBP', 250, 1.0, 'us-eu'),

  ('US', 'free', 'USD', 0, 1.0, 'us-eu'),
  ('US', 'starter', 'USD', 29, 1.0, 'us-eu'),
  ('US', 'pro', 'USD', 99, 1.0, 'us-eu'),
  ('US', 'enterprise', 'USD', 350, 1.0, 'us-eu'),

  ('DE', 'free', 'EUR', 0, 1.0, 'us-eu'),
  ('DE', 'starter', 'EUR', 26, 1.0, 'us-eu'),
  ('DE', 'pro', 'EUR', 90, 1.0, 'us-eu'),
  ('DE', 'enterprise', 'EUR', 320, 1.0, 'us-eu'),

  ('FR', 'free', 'EUR', 0, 1.0, 'us-eu'),
  ('FR', 'starter', 'EUR', 26, 1.0, 'us-eu'),
  ('FR', 'pro', 'EUR', 90, 1.0, 'us-eu'),
  ('FR', 'enterprise', 'EUR', 320, 1.0, 'us-eu'),

  -- India & South Asia (0.1x - 10% of USD pricing)
  ('IN', 'free', 'INR', 0, 0.1, 'asia-pacific'),
  ('IN', 'starter', 'INR', 299, 0.1, 'asia-pacific'),
  ('IN', 'pro', 'INR', 999, 0.1, 'asia-pacific'),
  ('IN', 'enterprise', 'INR', 3500, 0.1, 'asia-pacific'),

  -- Southeast Asia (0.15x - 15% of USD pricing)
  ('PH', 'free', 'PHP', 0, 0.15, 'asia-pacific'),
  ('PH', 'starter', 'PHP', 1499, 0.15, 'asia-pacific'),
  ('PH', 'pro', 'PHP', 4999, 0.15, 'asia-pacific'),
  ('PH', 'enterprise', 'PHP', 17500, 0.15, 'asia-pacific'),

  ('TH', 'free', 'THB', 0, 0.15, 'asia-pacific'),
  ('TH', 'starter', 'THB', 1299, 0.15, 'asia-pacific'),
  ('TH', 'pro', 'THB', 3999, 0.15, 'asia-pacific'),
  ('TH', 'enterprise', 'THB', 14000, 0.15, 'asia-pacific'),

  ('VN', 'free', 'VND', 0, 0.15, 'asia-pacific'),
  ('VN', 'starter', 'VND', 749999, 0.15, 'asia-pacific'),
  ('VN', 'pro', 'VND', 2399999, 0.15, 'asia-pacific'),
  ('VN', 'enterprise', 'VND', 8400000, 0.15, 'asia-pacific'),

  -- Africa (0.15x - 15% of USD pricing)
  ('NG', 'free', 'NGN', 0, 0.15, 'africa'),
  ('NG', 'starter', 'NGN', 11999, 0.15, 'africa'),
  ('NG', 'pro', 'NGN', 39999, 0.15, 'africa'),
  ('NG', 'enterprise', 'NGN', 140000, 0.15, 'africa'),

  ('KE', 'free', 'KES', 0, 0.15, 'africa'),
  ('KE', 'starter', 'KES', 3499, 0.15, 'africa'),
  ('KE', 'pro', 'KES', 11999, 0.15, 'africa'),
  ('KE', 'enterprise', 'KES', 42000, 0.15, 'africa'),

  ('ZA', 'free', 'ZAR', 0, 0.15, 'africa'),
  ('ZA', 'starter', 'ZAR', 599, 0.15, 'africa'),
  ('ZA', 'pro', 'ZAR', 1999, 0.15, 'africa'),
  ('ZA', 'enterprise', 'ZAR', 7000, 0.15, 'africa')
on conflict (country_code, plan_key) do nothing;

-- RPC: Get pricing for a country and plan
-- Returns: { country_code, plan_key, currency, amount, ppp_multiplier, region, label }
create or replace function sysadmin.get_plan_price_by_country(p_country_code text, p_plan_key text)
returns jsonb
language sql stable security definer set search_path to ''
as $function$
  with pricing as (
    select * from sysadmin.pricing_tiers
    where country_code = upper(p_country_code) and plan_key = lower(p_plan_key)
  )
  select jsonb_build_object(
    'country_code', coalesce(pricing.country_code, 'US'),
    'plan_key', coalesce(pricing.plan_key, p_plan_key),
    'currency', coalesce(pricing.local_currency, 'USD'),
    'amount', coalesce(pricing.local_price::text, '0'),
    'ppp_multiplier', coalesce(pricing.ppp_multiplier::text, '1.0'),
    'region', coalesce(pricing.region, 'us-eu'),
    'label', case
      when lower(p_plan_key) = 'free' then 'Free'
      when lower(p_plan_key) = 'starter' then 'Starter'
      when lower(p_plan_key) = 'pro' then 'Professional'
      when lower(p_plan_key) = 'enterprise' then 'Enterprise'
      else upper(p_plan_key)
    end
  )
  from pricing
  union all
  select jsonb_build_object(
    'country_code', upper(coalesce(p_country_code, 'US')),
    'plan_key', lower(p_plan_key),
    'currency', 'USD',
    'amount', '0',
    'ppp_multiplier', '1.0',
    'region', 'us-eu',
    'label', case
      when lower(p_plan_key) = 'free' then 'Free'
      when lower(p_plan_key) = 'starter' then 'Starter'
      when lower(p_plan_key) = 'pro' then 'Professional'
      when lower(p_plan_key) = 'enterprise' then 'Enterprise'
      else upper(p_plan_key)
    end
  )
  where not exists (select 1 from pricing)
  limit 1;
$function$;

-- RPC: Get all pricing for a country
create or replace function sysadmin.get_all_pricing_by_country(p_country_code text)
returns jsonb
language sql stable security definer set search_path to ''
as $function$
  with country_pricing as (
    select * from sysadmin.pricing_tiers
    where country_code = upper(p_country_code)
  ),
  all_plans as (
    select jsonb_build_object(
      'country_code', coalesce(cp.country_code, 'US'),
      'plan_key', coalesce(cp.plan_key, 'starter'),
      'currency', coalesce(cp.local_currency, 'USD'),
      'amount', coalesce(cp.local_price::text, '0'),
      'ppp_multiplier', coalesce(cp.ppp_multiplier::text, '1.0'),
      'region', coalesce(cp.region, 'us-eu')
    ) as pricing
    from (
      select null as country_code, null as plan_key, null as local_currency,
             null as local_price, null as ppp_multiplier, null as region
      where not exists (select 1 from country_pricing)
    ) x
    left join country_pricing cp on true
  )
  select jsonb_agg(pricing) from all_plans;
$function$;

-- RPC: Update pricing tier (admin only)
create or replace function sysadmin.upsert_pricing_tier(
  p_country_code text,
  p_plan_key text,
  p_currency text,
  p_local_price numeric,
  p_ppp_multiplier numeric,
  p_region text default null
)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_id uuid;
begin
  perform sysadmin.require_admin();

  insert into sysadmin.pricing_tiers (
    country_code, plan_key, local_currency, local_price, ppp_multiplier, region
  ) values (
    upper(p_country_code), lower(p_plan_key), upper(p_currency),
    p_local_price, p_ppp_multiplier, coalesce(p_region, 'custom')
  )
  on conflict (country_code, plan_key) do update
  set
    local_currency = upper(p_currency),
    local_price = p_local_price,
    ppp_multiplier = p_ppp_multiplier,
    region = coalesce(p_region, excluded.region),
    updated_at = now()
  returning id into v_id;

  return jsonb_build_object(
    'id', v_id,
    'country_code', upper(p_country_code),
    'plan_key', lower(p_plan_key),
    'currency', upper(p_currency),
    'amount', p_local_price,
    'ppp_multiplier', p_ppp_multiplier
  );
end;
$function$;

-- Allow public to call the read-only pricing functions
grant execute on function sysadmin.get_plan_price_by_country(text, text) to anon, authenticated;
grant execute on function sysadmin.get_all_pricing_by_country(text) to anon, authenticated;

-- Only admins can update
revoke execute on function sysadmin.upsert_pricing_tier(text, text, text, numeric, numeric, text) from public, anon, authenticated;

-- Add currency column to subscriptions table if it doesn't exist
alter table if exists billing.subscriptions
  add column if not exists currency_code text;

comment on table sysadmin.pricing_tiers is 'Regional pricing with PPP adjustments. Each country+plan combination has local currency pricing.';
comment on column sysadmin.pricing_tiers.ppp_multiplier is 'Purchasing Power Parity multiplier relative to USD (1.0 = same as USD pricing)';
comment on function sysadmin.get_plan_price_by_country(text, text) is 'Get pricing for a country and plan. Returns fallback to US pricing if country not found.';
