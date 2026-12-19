-- 6944: Admin RPCs for pricing management panel
-- Provides read access to pricing tiers and audit logs for the admin panel

-- RPC to read all pricing tiers (for admin panel)
create or replace function sysadmin.read_pricing_tiers()
returns table (
  id uuid,
  country_code text,
  plan_key text,
  local_currency text,
  local_price numeric,
  ppp_multiplier numeric,
  region text,
  apply_to_attach_modules boolean,
  apply_to_transaction_upgrades boolean,
  created_at timestamptz,
  updated_at timestamptz
)
language sql stable security definer set search_path to ''
as $function$
  select
    id,
    country_code,
    plan_key,
    local_currency,
    local_price,
    ppp_multiplier,
    region,
    apply_to_attach_modules,
    apply_to_transaction_upgrades,
    created_at,
    updated_at
  from sysadmin.pricing_tiers
  order by country_code, plan_key;
$function$;

grant execute on function sysadmin.read_pricing_tiers() to authenticated;

-- RPC to read pricing audit log (for admin panel)
create or replace function sysadmin.read_pricing_audit_log(
  p_limit int default 100,
  p_offset int default 0
)
returns table (
  id uuid,
  country_code text,
  plan_key text,
  old_price numeric,
  old_currency text,
  new_price numeric,
  new_currency text,
  old_ppp_multiplier numeric,
  new_ppp_multiplier numeric,
  changed_by uuid,
  change_reason text,
  impact_percent numeric,
  created_at timestamptz
)
language sql stable security definer set search_path to ''
as $function$
  select
    id,
    country_code,
    plan_key,
    old_price,
    old_currency,
    new_price,
    new_currency,
    old_ppp_multiplier,
    new_ppp_multiplier,
    changed_by,
    change_reason,
    impact_percent,
    created_at
  from sysadmin.pricing_changes_audit
  order by created_at desc
  limit p_limit
  offset p_offset;
$function$;

grant execute on function sysadmin.read_pricing_audit_log(int, int) to authenticated;
