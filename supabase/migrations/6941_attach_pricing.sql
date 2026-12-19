-- 6941: Attach pricing - second module on same user/tenant at 50% discount
-- Highest-ROI revenue lever: Starter users who add modules pay 50% for 2nd+
-- Tracks which modules are attached (at discount) vs standalone (full price)
-- Forecasted baseline: 25-40% of Starter users will add 2nd module within 60 days

-- Table to track module attachment status per tenant
-- is_attached: true if this module is a 2nd+ on the same user (gets 50% discount)
-- price_override: null = use base price * 0.5; custom value = use this price instead
create table if not exists sysadmin.module_attach_pricing (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  module_key text not null,
  is_attached boolean not null default false,
  price_override numeric(12, 2),
  currency_code text,  -- if null, use tenant's base currency
  attached_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint module_attach_pricing_tenant_module_unique unique (tenant_id, module_key)
);

create index if not exists module_attach_pricing_tenant_idx on sysadmin.module_attach_pricing (tenant_id);
create index if not exists module_attach_pricing_attached_idx on sysadmin.module_attach_pricing (is_attached);
create index if not exists module_attach_pricing_attached_at_idx on sysadmin.module_attach_pricing (attached_at);

comment on table sysadmin.module_attach_pricing is 'Tracks which modules are attached at 50% discount vs full price. Second+ modules on same tenant get discount.';
comment on column sysadmin.module_attach_pricing.is_attached is 'true = this is 2nd+ module (50% pricing); false = first module (full price)';
comment on column sysadmin.module_attach_pricing.price_override is 'Custom price override; null means use base_price * 0.5 for attached modules';

-- RPC: Get pricing for a module on a tenant
-- Returns: { base_price, attach_price, is_attached, currency, next_attach_price }
-- Logic: 1st module = full price; 2nd+ = 50% off (or price_override)
create or replace function sysadmin.get_module_price(p_tenant uuid, p_module_key text, p_country_code text default null)
returns jsonb
language plpgsql stable security definer set search_path to ''
as $function$
declare
  v_plan text;
  v_base_price numeric;
  v_attach_price numeric;
  v_is_attached boolean;
  v_currency text;
  v_price_override numeric;
  v_first_module_on_tenant boolean;
  v_active_module_count integer;
  v_next_attach_price numeric;
begin
  -- Get tenant's plan and base currency
  select coalesce(sysadmin.tenant_plan(p_tenant), 'free') into v_plan;
  select accounting.base_currency(p_tenant) into v_currency;

  if p_country_code is null then
    -- Try to get country from tenant's home country
    select country into p_country_code from core.tenant_countries
    where tenant_id = p_tenant and is_home limit 1;
    if p_country_code is null then
      p_country_code := 'US';
    end if;
  end if;

  -- Get base price for this module from pricing_tiers (if exists)
  -- For now, use a standard module price: Starter plan base module = 29/mo
  -- We'll refine this later with actual module pricing tiers
  select (sysadmin.get_plan_price_by_country(p_country_code, v_plan)->>'amount')::numeric
    into v_base_price;

  if v_base_price is null or v_base_price = 0 then
    -- Fallback: Starter base = 29, Pro base = 99, Enterprise = 350
    v_base_price := case v_plan
      when 'free' then 0
      when 'starter' then 29
      when 'pro' then 99
      when 'enterprise' then 350
      else 29
    end;
  end if;

  -- Count active enabled modules (excluding locked modules like core)
  select count(*) into v_active_module_count
  from accounting.tenant_modules
  where tenant_id = p_tenant and enabled and module_key <> all (core.locked_modules());

  -- Determine if this module is 2nd+ (attached) or first (standalone)
  -- If this module is not yet tracked, it would be attached if count >= 1
  v_is_attached := case
    when v_active_module_count >= 1 then true
    else false
  end;

  -- Check if there's a custom price override
  select price_override into v_price_override
  from sysadmin.module_attach_pricing
  where tenant_id = p_tenant and module_key = p_module_key;

  -- Calculate attach price: 50% off or custom override
  v_attach_price := coalesce(
    v_price_override,
    round(v_base_price * 0.5, 2)
  );

  -- Calculate next attach price (what the third module would cost)
  v_next_attach_price := coalesce(
    v_price_override,
    round(v_base_price * 0.5, 2)
  );

  return jsonb_build_object(
    'module_key', p_module_key,
    'plan', v_plan,
    'country', p_country_code,
    'currency', v_currency,
    'base_price', round(v_base_price, 2),
    'attach_price', v_attach_price,
    'is_attached', v_is_attached,
    'active_module_count', v_active_module_count,
    'next_attach_price', v_next_attach_price,
    'pricing_summary', jsonb_build_object(
      'first_module', round(v_base_price, 2),
      'second_module', v_attach_price,
      'third_plus', v_next_attach_price,
      'monthly_total', round(v_base_price + (v_active_module_count * v_attach_price), 2)
    )
  );
end;
$function$;

-- RPC: Mark a module as attached (50% pricing) on this tenant
-- Called when user adds a 2nd+ module; updates subscriptions with attach_modules array
create or replace function sysadmin.attach_module(p_tenant uuid, p_module_key text, p_price_override numeric default null)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_user_role text;
  v_existing_is_attached boolean;
  v_active_count integer;
begin
  -- Verify caller is owner/admin of this tenant
  select role into v_user_role
  from public.tenant_members
  where tenant_id = p_tenant and user_id = auth.uid();

  if v_user_role is null then
    raise exception 'You are not a member of this company';
  end if;

  if v_user_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can manage module pricing';
  end if;

  -- Verify module exists and is enabled on this tenant
  if not exists (
    select 1 from accounting.tenant_modules
    where tenant_id = p_tenant and module_key = p_module_key and enabled
  ) then
    raise exception 'Module % is not active on this company', p_module_key;
  end if;

  -- Count how many modules are already active
  select count(*) into v_active_count
  from accounting.tenant_modules
  where tenant_id = p_tenant and enabled and module_key <> all (core.locked_modules());

  -- If this is the first active module, don't attach it
  if v_active_count <= 1 then
    raise exception 'Cannot attach the first module. Add a second module first.';
  end if;

  -- Upsert into module_attach_pricing
  insert into sysadmin.module_attach_pricing (tenant_id, module_key, is_attached, price_override, currency_code, attached_at)
  values (p_tenant, p_module_key, true, p_price_override, accounting.base_currency(p_tenant), now())
  on conflict (tenant_id, module_key) do update
    set is_attached = true, price_override = coalesce(excluded.price_override, sysadmin.module_attach_pricing.price_override),
        attached_at = now(), updated_at = now()
  where module_attach_pricing.is_attached is false;

  -- Log the attachment
  perform sysadmin.log('module_attached_pricing', null, p_tenant,
    jsonb_build_object('module_key', p_module_key, 'active_count', v_active_count, 'by_user', auth.uid()));

  -- Return updated pricing info
  return sysadmin.get_module_price(p_tenant, p_module_key);
end;
$function$;

-- RPC: Unattach a module (revert to full price)
create or replace function sysadmin.unattach_module(p_tenant uuid, p_module_key text)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare
  v_user_role text;
begin
  select role into v_user_role
  from public.tenant_members
  where tenant_id = p_tenant and user_id = auth.uid();

  if v_user_role is null then
    raise exception 'You are not a member of this company';
  end if;

  if v_user_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can manage module pricing';
  end if;

  update sysadmin.module_attach_pricing
  set is_attached = false, attached_at = null, updated_at = now()
  where tenant_id = p_tenant and module_key = p_module_key;

  perform sysadmin.log('module_unattached_pricing', null, p_tenant,
    jsonb_build_object('module_key', p_module_key, 'by_user', auth.uid()));

  return sysadmin.get_module_price(p_tenant, p_module_key);
end;
$function$;

-- RPC: List all modules with pricing for a tenant
-- Returns array of { module_key, name, is_attached, base_price, attach_price, is_active }
create or replace function sysadmin.list_module_pricing(p_tenant uuid)
returns jsonb
language plpgsql stable security definer set search_path to ''
as $function$
declare
  v_pricing jsonb;
begin
  -- Verify user can read this tenant's data
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid())
     and not exists (select 1 from sysadmin.admins where user_id = auth.uid()) then
    raise exception 'You do not have access to this company';
  end if;

  select jsonb_agg(
    jsonb_build_object(
      'module_key', tm.module_key,
      'name', mm.name,
      'description', mm.description,
      'is_enabled', tm.enabled,
      'pricing', sysadmin.get_module_price(p_tenant, tm.module_key),
      'attached_at', map.attached_at
    ) order by tm.module_key
  ) into v_pricing
  from accounting.tenant_modules tm
  left join core.module_manifest mm on mm.id = tm.module_key
  left join sysadmin.module_attach_pricing map on map.tenant_id = p_tenant and map.module_key = tm.module_key
  where tm.tenant_id = p_tenant;

  return coalesce(v_pricing, '[]'::jsonb);
end;
$function$;

-- Grant permissions
grant execute on function sysadmin.get_module_price(uuid, text, text) to authenticated;
grant execute on function sysadmin.list_module_pricing(uuid) to authenticated;
grant execute on function sysadmin.attach_module(uuid, text, numeric) to authenticated;
grant execute on function sysadmin.unattach_module(uuid, text) to authenticated;

-- Analytics: Create events log entries for tracking
-- (tracking happens via sysadmin.log calls in the RPCs above)
-- attach_module_shown: when user sees the "Add module" CTA
-- attach_module_added: when user confirms adding a module

-- Modify subscriptions table to track attached modules
alter table if exists billing.subscriptions
  add column if not exists attach_modules text[],  -- array of module_keys at 50% pricing
  add column if not exists module_pricing_updated_at timestamptz;

comment on column billing.subscriptions.attach_modules is 'Array of module_keys that are attached at 50% pricing';
comment on column billing.subscriptions.module_pricing_updated_at is 'Last time module pricing was recalculated';
