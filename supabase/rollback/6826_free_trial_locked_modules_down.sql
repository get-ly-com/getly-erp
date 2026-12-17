-- Rollback for 6826_free_trial_locked_modules: no trials,
-- plan_limit and my_modules back to their 6825 bodies.

create or replace function sysadmin.plan_limit(p_tenant uuid, p_metric text)
returns integer language sql stable security definer set search_path = '' as $$
  select case p_metric
    when 'users' then l.max_users
    when 'trades' then l.max_trades
    when 'modules' then l.max_modules
    when 'countries' then l.max_countries
  end
  from sysadmin.plan_limits l
  where l.plan = sysadmin.tenant_plan(p_tenant);
$$;

drop function if exists public.start_trial(uuid);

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

-- tenant_plan_status back to its 6825 body
create or replace function public.tenant_plan_status(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $function$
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

drop function if exists sysadmin.trial_active(uuid);
drop table if exists sysadmin.tenant_trials;
