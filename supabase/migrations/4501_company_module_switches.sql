-- 4501: Managers switch modules on and off for their company.
--   * core.my_modules now also counts the modules picked in the Setup Assistant (company_profiles.modules),
--     unless a manager switched them off, and returns the trade's recommendation and the locked modules.
--   * core.set_modules(tenant, on[]) saves exactly which modules are on. Setup, Team, Today, Access and
--     Security always stay on so nobody can lock themselves out of this screen.
--   * Every change to accounting.tenant_modules goes to the audit trail.
-- Additive: replaces core.my_modules (same signature), adds one function and one trigger.
-- Undo: supabase/rollback/4501_company_module_switches_down.sql

create or replace function core.locked_modules()
returns text[] language sql immutable security invoker set search_path to '' as $$
  select array['access', 'security', 'setup', 'team', 'today'];
$$;

-- What the sidebar shows. Order of truth: the company's own module switches, then its industry, then everything.
create or replace function core.my_modules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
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
    'locked', to_jsonb(core.locked_modules()));
end;
$$;

-- Saves which modules are on. p_on lists the modules to keep on; every other module is switched off.
create or replace function core.set_modules(p_tenant uuid, p_on text[])
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_on text[]; v_bad text;
begin
  perform accounting.require_manager(p_tenant);
  select x into v_bad from unnest(coalesce(p_on, '{}')) x
  where not exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(x)) limit 1;
  if v_bad is not null then raise exception 'There is no module called %', v_bad; end if;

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
$$;

drop trigger if exists tenant_modules_audit on accounting.tenant_modules;
create trigger tenant_modules_audit after insert or update or delete on accounting.tenant_modules
  for each row execute function accounting.audit_row('tenant_id,module_key');

revoke all on function core.locked_modules(), core.my_modules(uuid), core.set_modules(uuid, text[]) from public, anon, authenticated;
grant execute on function core.my_modules(uuid), core.set_modules(uuid, text[]) to authenticated;
