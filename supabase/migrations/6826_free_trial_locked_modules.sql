-- 6826: Odoo-style free plan.
--  * The free plan's module cap itself is set in 6827 (1 business module, like Odoo's One App Free).
--  * One 15-day trial per company lifts the module cap.
--  * When the trial ends, business modules over the cap are locked: they leave core.my_modules
--    (listed in plan_locked) but their switches and data are kept, so upgrading brings them back.
--    The company can also keep a different module by choosing it in Setup (core.set_modules).
-- Rollback: supabase/rollback/6826_free_trial_locked_modules_down.sql

create table if not exists sysadmin.tenant_trials (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  started_at timestamptz not null default now(),
  ends_at timestamptz not null,
  started_by uuid,
  kept text[] not null default '{}'   -- business modules on before the trial: they stay after it
);
alter table sysadmin.tenant_trials enable row level security;
revoke all on sysadmin.tenant_trials from anon, authenticated;

create or replace function sysadmin.trial_active(p_tenant uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from sysadmin.tenant_trials t where t.tenant_id = p_tenant and t.ends_at > now());
$$;

-- A running trial lifts the module cap; every other cap stays
create or replace function sysadmin.plan_limit(p_tenant uuid, p_metric text)
returns integer language sql stable security definer set search_path = '' as $$
  select case p_metric
    when 'users' then l.max_users
    when 'trades' then l.max_trades
    when 'modules' then case when sysadmin.trial_active(p_tenant) then null else l.max_modules end
    when 'countries' then l.max_countries
  end
  from sysadmin.plan_limits l
  where l.plan = sysadmin.tenant_plan(p_tenant);
$$;

create or replace function public.start_trial(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_kept text[];
begin
  perform accounting.require_manager(p_tenant);
  if sysadmin.tenant_plan(p_tenant) <> 'free' then
    raise exception 'Your company is already on a paid plan.';
  end if;
  if exists (select 1 from sysadmin.tenant_trials where tenant_id = p_tenant) then
    raise exception 'Your company has already used its free trial. Upgrade to unlock more modules.';
  end if;
  select coalesce(array_agg(distinct core.module_alias(module_key)), '{}') into v_kept
  from accounting.tenant_modules
  where tenant_id = p_tenant and enabled and core.module_alias(module_key) <> all (core.base_modules());
  insert into sysadmin.tenant_trials (tenant_id, ends_at, started_by, kept)
  values (p_tenant, now() + interval '15 days', auth.uid(), v_kept);
  perform sysadmin.log('tenant_trial_started', null, p_tenant, jsonb_build_object('kept', v_kept));
  return core.my_modules(p_tenant);
end;
$$;
revoke all on function public.start_trial(uuid) from public, anon;
grant execute on function public.start_trial(uuid) to authenticated;

create or replace function core.my_modules(p_tenant uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_all text[]; v_mods text[]; v_mode text; v_source text; v_pack text; v_off text[]; v_on text[]; v_picked text[];
  v_limit integer; v_kept text[]; v_biz text[]; v_plan_locked text[] := '{}'; v_trial sysadmin.tenant_trials%rowtype;
begin
  perform accounting.require_member(p_tenant);
  select array_agg(id order by id) into v_all from core.module_manifest;
  select code into v_pack from core.tenant_industry where tenant_id = p_tenant;
  select coalesce(array_agg(distinct core.module_alias(m)), '{}') into v_picked
  from accounting.company_profiles p, unnest(coalesce(p.modules, '{}')) m where p.tenant_id = p_tenant;
  v_limit := sysadmin.plan_limit(p_tenant, 'modules');
  select * into v_trial from sysadmin.tenant_trials where tenant_id = p_tenant;

  if exists (select 1 from accounting.tenant_modules where tenant_id = p_tenant) then
    select coalesce(array_agg(distinct core.module_alias(module_key)) filter (where not enabled), '{}'),
           coalesce(array_agg(distinct core.module_alias(module_key)) filter (where enabled), '{}')
      into v_off, v_on
    from accounting.tenant_modules where tenant_id = p_tenant;
    v_mode := 'tailored'; v_source := 'company';
  elsif v_pack is not null then
    v_off := '{}'; v_on := core.pack_modules(v_pack);
    v_mode := 'tailored'; v_source := 'industry:' || v_pack;
  elsif v_limit is not null then
    -- a capped plan never falls back to "everything on"
    v_off := '{}'; v_on := '{}';
    v_mode := 'tailored'; v_source := 'plan';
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

    -- Over the plan's cap (a trial ended): keep the modules on before the trial, then the Setup
    -- picks, then by name; lock the rest without touching their switches or data
    if v_limit is not null then
      v_kept := coalesce(v_trial.kept, '{}');
      select array_agg(m order by (m = any (v_kept)) desc, (m = any (v_picked)) desc, m) into v_biz
      from unnest(v_mods) m where m <> all (core.base_modules()) and m <> all (core.locked_modules());
      if coalesce(array_length(v_biz, 1), 0) > v_limit then
        v_plan_locked := v_biz[v_limit + 1 :];
        v_mods := array(select m from unnest(v_mods) m where m <> all (v_plan_locked) order by m);
      end if;
    end if;
  end if;

  return jsonb_build_object('mode', v_mode, 'source', v_source, 'modules', to_jsonb(v_mods),
    'hidden', to_jsonb(coalesce((select array_agg(a order by a) from unnest(v_all) a where not (a = any (v_mods))), '{}')),
    'pack', v_pack,
    'recommended', case when v_pack is null then null else to_jsonb(core.pack_modules(v_pack)) end,
    'locked', to_jsonb(core.locked_modules()),
    'plan', sysadmin.tenant_plan(p_tenant),
    'modules_limit', v_limit,
    'plan_free', to_jsonb(core.base_modules()),
    'plan_locked', to_jsonb(v_plan_locked),
    'trial', case when v_trial.tenant_id is null then null else jsonb_build_object(
      'started_at', v_trial.started_at, 'ends_at', v_trial.ends_at,
      'active', v_trial.ends_at > now(),
      'days_left', greatest(0, ceil(extract(epoch from (v_trial.ends_at - now())) / 86400))::int) end);
end;
$function$;

-- Modules locked after a trial keep their switches on but aren't in use: count at most the cap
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
      'used', least((select count(distinct core.module_alias(module_key)) from accounting.tenant_modules
               where tenant_id = p_tenant and enabled and core.module_alias(module_key) <> all (core.base_modules())),
               coalesce(sysadmin.plan_limit(p_tenant, 'modules'), 2147483647)),
      'limit', sysadmin.plan_limit(p_tenant, 'modules')),
    'countries', jsonb_build_object(
      'used', (select count(*) from core.tenant_countries where tenant_id = p_tenant),
      'limit', sysadmin.plan_limit(p_tenant, 'countries'))
  )
  where exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid())
     or exists (select 1 from sysadmin.admins a where a.user_id = auth.uid());
$function$;
