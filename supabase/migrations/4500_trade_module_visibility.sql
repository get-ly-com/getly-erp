-- 4500: Which modules a company should see, from its trade.
-- Every one of the 1,350 trades already points at one of the 95 industry packs (core.industry_taxonomy.pack),
-- and every pack lists 4 to 9 modules. The installer (3050) writes those into accounting.tenant_modules, but
-- nothing reads them back, so every company sees all 43 modules. This adds the read side:
--   * core.trade_modules(trade)  what a trade gets: its pack's modules plus the workspace basics.
--   * core.my_modules(tenant)    what the sidebar should show a company, and what it should hide.
-- Seven module names used in packs are not modules of the app. They are read as the module that owns the
-- same tables (see scripts/platform/build-module-manifest.mjs). 'contracts' (clm schema) has no module yet
-- and is left out.
-- A company with no industry and no module rows keeps seeing everything (mode 'all').
-- Additive only: new functions, no table or data changes. Undo: supabase/rollback/4500_trade_module_visibility_down.sql

create or replace function core.module_alias(p_key text)
returns text language sql immutable security invoker set search_path to '' as $$
  select case p_key
    when 'procurement' then 'spend'
    when 'supply_chain' then 'spend'
    when 'pos' then 'shop'
    when 'ecommerce' then 'shop'
    when 'compliance' then 'governance'
    when 'tax' then 'accounting'
    else p_key
  end;
$$;

-- Shown to every company whatever its trade.
create or replace function core.base_modules()
returns text[] language sql immutable security invoker set search_path to '' as $$
  select array['access', 'analytics', 'assistant', 'countries', 'discuss', 'docs', 'import', 'industries',
    'integrations', 'mobile', 'morning', 'security', 'setup', 'team', 'templates', 'today'];
$$;

-- Modules of a pack, as app module ids, plus the basics. Unknown names are dropped.
create or replace function core.pack_modules(p_pack text)
returns text[] language sql stable security definer set search_path to '' as $$
  select coalesce(array_agg(distinct m order by m), '{}')
  from (
    select core.module_alias(x) m
    from accounting.industry_packs p, jsonb_array_elements_text(coalesce(p.pack->'modules', '[]')) x
    where p.code = lower(coalesce(p_pack, ''))
    union
    select unnest(core.base_modules())
  ) s
  where exists (select 1 from core.module_manifest mm where mm.id = s.m);
$$;

create or replace function core.trade_modules(p_trade text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_pack text; v_name text; v_unmatched text[];
begin
  select t.pack, t.name into v_pack, v_name from core.industry_taxonomy t where t.code = p_trade and t.level = 3;
  if v_pack is null then raise exception 'That trade was not found'; end if;
  select coalesce(array_agg(distinct x order by x), '{}') into v_unmatched
  from accounting.industry_packs p, jsonb_array_elements_text(coalesce(p.pack->'modules', '[]')) x
  where p.code = v_pack and not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x));
  return jsonb_build_object('trade', p_trade, 'name', v_name, 'pack', v_pack,
    'modules', to_jsonb(core.pack_modules(v_pack)), 'not_available', to_jsonb(v_unmatched));
end;
$$;

-- What the sidebar shows. Order of truth: the company's own module switches, then its industry, then everything.
create or replace function core.my_modules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_all text[]; v_mods text[]; v_mode text; v_source text; v_pack text; v_off text[];
begin
  perform accounting.require_member(p_tenant);
  select array_agg(id order by id) into v_all from core.module_manifest;

  if exists (select 1 from accounting.tenant_modules where tenant_id = p_tenant) then
    select coalesce(array_agg(distinct core.module_alias(module_key)), '{}') into v_off
    from accounting.tenant_modules where tenant_id = p_tenant and not enabled;
    select coalesce(array_agg(distinct m order by m), '{}') into v_mods
    from (
      select core.module_alias(module_key) m from accounting.tenant_modules where tenant_id = p_tenant and enabled
      union
      select b from unnest(core.base_modules()) b where not (b = any (v_off))
    ) s
    where s.m = any (v_all);
    v_mode := 'tailored'; v_source := 'company';
  else
    select code into v_pack from core.tenant_industry where tenant_id = p_tenant;
    if v_pack is not null then
      v_mods := core.pack_modules(v_pack); v_mode := 'tailored'; v_source := 'industry:' || v_pack;
    else
      v_mods := v_all; v_mode := 'all'; v_source := 'none';
    end if;
  end if;

  return jsonb_build_object('mode', v_mode, 'source', v_source, 'modules', to_jsonb(v_mods),
    'hidden', to_jsonb(coalesce((select array_agg(a order by a) from unnest(v_all) a where not (a = any (v_mods))), '{}')));
end;
$$;

revoke all on function core.module_alias(text), core.base_modules(), core.pack_modules(text),
  core.trade_modules(text), core.my_modules(uuid) from public, anon, authenticated;
grant execute on function core.trade_modules(text), core.my_modules(uuid) to authenticated;
