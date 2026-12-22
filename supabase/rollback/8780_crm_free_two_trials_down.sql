-- Rollback for 8780_crm_free_two_trials: 1 free module of any kind and a 15-day trial of every module (6825-6827),
-- any number of free companies per person. Drops who asked for which module; their leads stay in the CRM.
drop function if exists public.signup_check(), public.platform_give_trial(uuid, text[], integer), public.platform_module_requests(),
  public.request_modules(uuid, text[], text, text, text), public.start_trial(uuid, text[]);

create or replace function public.create_tenant(company_name text)
 returns tenants
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  new_tenant public.tenants;
  v_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;
  if length(trim(coalesce(company_name, ''))) = 0 then
    raise exception 'Company name is required';
  end if;
  -- One company at a time per person, so two quick clicks can't both slip under the limit
  perform pg_advisory_xact_lock(hashtextextended('create_tenant:' || auth.uid()::text, 0));
  v_limit := sysadmin.company_limit(auth.uid());
  if v_limit is not null and (select count(*) from public.tenant_members where user_id = auth.uid() and role = 'owner') >= v_limit then
    raise exception 'You can own up to % companies. Ask ErpJoy support if you need more.', v_limit;
  end if;
  insert into public.tenants (name) values (trim(company_name)) returning * into new_tenant;
  insert into public.tenant_members (tenant_id, user_id, role) values (new_tenant.id, auth.uid(), 'owner');
  insert into sysadmin.tenant_plans (tenant_id, plan) values (new_tenant.id, 'free') on conflict (tenant_id) do nothing;
  return new_tenant;
end;
$function$;

create or replace function sysadmin.trial_active(p_tenant uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from sysadmin.tenant_trials t where t.tenant_id = p_tenant and t.ends_at > now());
$$;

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

revoke all on function sysadmin.trial_active(uuid) from public, anon, authenticated;
revoke all on function public.start_trial(uuid) from public, anon;
grant execute on function public.start_trial(uuid) to authenticated;
drop function if exists sysadmin.signup_block(uuid), sysadmin.company_mail_domain(text), sysadmin.module_names(text[]),
  sysadmin.trial_picks_left(uuid), sysadmin.modules_allowed(uuid);
drop table if exists sysadmin.module_requests, sysadmin.trial_modules, sysadmin.shared_mail_domains;
alter table sysadmin.plan_limits drop column if exists free_modules, drop column if exists trial_picks;
notify pgrst, 'reload schema';
