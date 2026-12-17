-- 6825: the free plan's "3 modules" means 3 business modules.
-- The platform basics in core.base_modules() (Today, Team, Analytics, Assistant, Docs, Import, Morning...)
-- are switched on for every new company by the /start wizard and must not count toward the cap.
-- 6800/6820 only exempted core.locked_modules(), so every free signup's set_modules call failed.
-- Change: core.locked_modules() -> core.base_modules() wherever the cap counts (base already includes locked).

create or replace function core.set_modules(p_tenant uuid, p_on text[])
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v_on text[]; v_bad text; v_limit integer; v_count integer;
begin
  perform accounting.require_manager(p_tenant);
  select x into v_bad from unnest(coalesce(p_on, '{}')) x
  where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;

  v_limit := sysadmin.plan_limit(p_tenant, 'modules');
  if v_limit is not null then
    select count(distinct core.module_alias(x)) into v_count
    from unnest(coalesce(p_on, '{}')) x
    where core.module_alias(x) <> all (core.base_modules());
    if v_count > v_limit then
      raise exception 'The free plan includes % business module(s). Upgrade to turn on more.', v_limit;
    end if;
  end if;

  select array_agg(distinct m) into v_on
  from (select core.module_alias(x) m from unnest(coalesce(p_on, '{}')) x union select unnest(core.locked_modules())) s;

  insert into accounting.tenant_modules (tenant_id, module_key, enabled, source)
  select p_tenant, mm.id, mm.id = any (v_on), 'admin' from core.module_manifest mm
  on conflict (tenant_id, module_key) do update
    set enabled = excluded.enabled,
        source = case when accounting.tenant_modules.enabled is distinct from excluded.enabled then 'admin' else accounting.tenant_modules.source end,
        updated_at = case when accounting.tenant_modules.enabled is distinct from excluded.enabled then now() else accounting.tenant_modules.updated_at end;

  -- older rows written under pack names (pos, procurement...) follow the module they stand for
  update accounting.tenant_modules t
     set enabled = core.module_alias(t.module_key) = any (v_on), source = 'admin', updated_at = now()
   where t.tenant_id = p_tenant
     and not exists (select 1 from core.module_manifest mm where mm.id = t.module_key)
     and exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(t.module_key))
     and t.enabled is distinct from (core.module_alias(t.module_key) = any (v_on));

  return core.my_modules(p_tenant);
end;
$function$;

create or replace function accounting.install_industry_pack(p_tenant uuid, p_code text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
DECLARE
  ip accounting.industry_packs;
  v_mod INTEGER := 0; v_acc INTEGER; v_items INTEGER;
  v_res JSONB;
  v_mod_limit INTEGER; v_already INTEGER; v_room INTEGER; v_skipped INTEGER := 0;
  m TEXT; v_free BOOLEAN; v_already_on BOOLEAN;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ip FROM accounting.industry_packs WHERE code = lower(coalesce(p_code, ''));
  IF ip.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;

  v_mod_limit := sysadmin.plan_limit(p_tenant, 'modules');
  IF v_mod_limit IS NOT NULL THEN
    SELECT count(*) INTO v_already FROM accounting.tenant_modules
     WHERE tenant_id = p_tenant AND enabled AND core.module_alias(module_key) <> ALL (core.base_modules());
    v_room := greatest(v_mod_limit - v_already, 0);
  END IF;

  FOR m IN SELECT DISTINCT x FROM jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) x LOOP
    v_free := core.module_alias(m) = ANY (core.base_modules());
    v_already_on := EXISTS (SELECT 1 FROM accounting.tenant_modules t WHERE t.tenant_id = p_tenant AND t.module_key = m AND t.enabled);
    IF NOT v_free AND NOT v_already_on AND v_room IS NOT NULL AND v_room <= 0 THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    INSERT INTO accounting.tenant_modules (tenant_id, module_key, enabled, source) VALUES (p_tenant, m, true, 'industry:' || ip.code)
    ON CONFLICT (tenant_id, module_key) DO NOTHING;
    IF FOUND THEN
      v_mod := v_mod + 1;
      IF NOT v_free AND NOT v_already_on AND v_room IS NOT NULL THEN v_room := v_room - 1; END IF;
    END IF;
  END LOOP;

  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a->>'code', a->>'name', a->>'type', false, false
  FROM jsonb_array_elements(coalesce(ip.pack->'accounts', '[]')) a
  WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(a->>'name'))
  ON CONFLICT (tenant_id, code) DO NOTHING;
  GET DIAGNOSTICS v_acc = ROW_COUNT;

  INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
  SELECT p_tenant, i->>'sku', i->>'name', coalesce(nullif(i->>'price', '')::numeric, 0), nullif(i->>'unit', '')
  FROM jsonb_array_elements(coalesce(ip.pack->'items', '[]')) i
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_items = ROW_COUNT;

  INSERT INTO core.tenant_industry (tenant_id, code, set_by) VALUES (p_tenant, ip.code, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET code = excluded.code, set_by = excluded.set_by, set_at = now(),
    done = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.done ELSE '{}' END,
    hidden = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.hidden ELSE false END;

  v_res := jsonb_build_object('modules_enabled', v_mod, 'accounts_added', v_acc, 'items_added', v_items, 'industry', ip.name,
    'modules_capped', v_skipped > 0, 'modules_skipped', v_skipped);
  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'industry', ip.code, ip.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;

create or replace function public.tenant_plan_status(p_tenant uuid)
returns jsonb
language sql
stable security definer
set search_path to ''
as $function$
  select jsonb_build_object(
    'plan', sysadmin.tenant_plan(p_tenant),
    'users', jsonb_build_object(
      'used', (select count(*) from public.tenant_members where tenant_id = p_tenant),
      'limit', sysadmin.plan_limit(p_tenant, 'users')),
    'trades', jsonb_build_object(
      'used', (select count(distinct c) from
                 unnest(array_cat(
                   array[(select primary_code from core.tenant_classification where tenant_id = p_tenant)],
                   coalesce((select secondary from core.tenant_classification where tenant_id = p_tenant), '{}'::text[])
                 )) c
               where c is not null),
      'limit', sysadmin.plan_limit(p_tenant, 'trades')),
    'modules', jsonb_build_object(
      'used', (select count(distinct core.module_alias(module_key)) from accounting.tenant_modules
               where tenant_id = p_tenant and enabled and core.module_alias(module_key) <> all (core.base_modules())),
      'limit', sysadmin.plan_limit(p_tenant, 'modules')),
    'countries', jsonb_build_object(
      'used', (select count(*) from core.tenant_countries where tenant_id = p_tenant),
      'limit', sysadmin.plan_limit(p_tenant, 'countries'))
  )
  where exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid())
     or exists (select 1 from sysadmin.admins a where a.user_id = auth.uid());
$function$;

-- core.my_modules also returns 'plan_free' (core.base_modules()) so the Modules screen counts the same way.
-- Body identical to 6810 apart from that one extra key; applied live as 6825b_my_modules_plan_free.
create or replace function core.my_modules(p_tenant uuid)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  v_all text[]; v_mods text[]; v_mode text; v_source text; v_pack text; v_off text[]; v_on text[]; v_picked text[];
begin
  perform accounting.require_member(p_tenant);
  select array_agg(id order by id) into v_all from core.module_manifest;
  select code into v_pack from core.tenant_industry where tenant_id = p_tenant;
  select coalesce(array_agg(distinct core.module_alias(m)), '{}') into v_picked
  from accounting.company_profiles p, unnest(coalesce(p.modules, '{}')) m where p.tenant_id = p_tenant;

  if exists (select 1 from accounting.tenant_modules where tenant_id = p_tenant) then
    select coalesce(array_agg(distinct core.module_alias(module_key)) filter (where not enabled), '{}'),
           coalesce(array_agg(distinct core.module_alias(module_key)) filter (where enabled), '{}')
      into v_off, v_on
    from accounting.tenant_modules where tenant_id = p_tenant;
    v_mode := 'tailored'; v_source := 'company';
  elsif v_pack is not null then
    v_off := '{}'; v_on := core.pack_modules(v_pack);
    v_mode := 'tailored'; v_source := 'industry:' || v_pack;
  else
    v_mode := 'all'; v_source := 'none';
  end if;

  if v_mode = 'all' then
    v_mods := v_all;
  else
    -- a module switched off loses even if the Setup Assistant picked it; locked ones are always on
    v_on := array(select x from unnest(v_on) x where not (x = any (v_off)));
    select coalesce(array_agg(distinct m order by m), '{}') into v_mods
    from (
      select unnest(v_on) m
      union select b from unnest(core.base_modules()) b where not (b = any (v_off))
      union select x from unnest(v_picked) x where not (x = any (v_off))
      union select unnest(core.locked_modules())
    ) s
    where s.m = any (v_all);
  end if;

  return jsonb_build_object('mode', v_mode, 'source', v_source, 'modules', to_jsonb(v_mods),
    'hidden', to_jsonb(coalesce((select array_agg(a order by a) from unnest(v_all) a where not (a = any (v_mods))), '{}')),
    'pack', v_pack,
    'recommended', case when v_pack is null then null else to_jsonb(core.pack_modules(v_pack)) end,
    'locked', to_jsonb(core.locked_modules()),
    'plan', sysadmin.tenant_plan(p_tenant),
    'modules_limit', sysadmin.plan_limit(p_tenant, 'modules'),
    'plan_free', to_jsonb(core.base_modules()));
end;
$function$;
