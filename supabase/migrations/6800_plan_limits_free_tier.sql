-- 6800: free-tier plan limits
-- A new signup starts on the 'free' plan: 1 user, 1 trade, 3 business modules, 1 country.
-- Every company that existed before this migration is grandfathered onto 'paid' (no caps),
-- so nothing already live is cut back -- only NEW growth past the free caps is blocked.
-- Limits live in sysadmin.plan_limits so a platform admin can change the free tier's numbers,
-- and public.platform_set_tenant_plan lets an admin move one company to 'paid' (or back).

create table if not exists sysadmin.plan_limits (
  plan text primary key,
  max_users integer,     -- null = unlimited
  max_trades integer,
  max_modules integer,
  max_countries integer
);

insert into sysadmin.plan_limits (plan, max_users, max_trades, max_modules, max_countries) values
  ('free', 1, 1, 3, 1),
  ('paid', null, null, null, null)
on conflict (plan) do nothing;

create table if not exists sysadmin.tenant_plans (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  plan text not null references sysadmin.plan_limits(plan),
  reason text,
  set_by uuid,
  set_at timestamptz not null default now()
);

-- grandfather every company that already exists: the free caps only ever apply to companies
-- created from here on (create_tenant inserts a 'free' row for those explicitly)
insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_at)
select t.id, 'paid', 'grandfathered: existed before the free-tier launch (6800)', now()
from public.tenants t
on conflict (tenant_id) do nothing;

create or replace function sysadmin.tenant_plan(p_tenant uuid)
returns text
language sql stable security definer set search_path to ''
as $function$
  select coalesce((select plan from sysadmin.tenant_plans where tenant_id = p_tenant), 'free');
$function$;

create or replace function sysadmin.plan_limit(p_tenant uuid, p_metric text)
returns integer
language sql stable security definer set search_path to ''
as $function$
  select case p_metric
    when 'users' then l.max_users
    when 'trades' then l.max_trades
    when 'modules' then l.max_modules
    when 'countries' then l.max_countries
  end
  from sysadmin.plan_limits l
  where l.plan = sysadmin.tenant_plan(p_tenant);
$function$;

create or replace function public.platform_set_tenant_plan(p_tenant uuid, p_plan text, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path to ''
as $function$
declare v_old text;
begin
  perform sysadmin.require_admin();
  if not exists (select 1 from public.tenants t where t.id = p_tenant) then
    raise exception 'Company not found';
  end if;
  if not exists (select 1 from sysadmin.plan_limits l where l.plan = p_plan) then
    raise exception 'Unknown plan: %', p_plan;
  end if;
  v_old := sysadmin.tenant_plan(p_tenant);
  insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
  values (p_tenant, p_plan, nullif(trim(coalesce(p_reason, '')), ''), auth.uid(), now())
  on conflict (tenant_id) do update
    set plan = excluded.plan, reason = excluded.reason, set_by = excluded.set_by, set_at = now();
  perform sysadmin.log('tenant_plan_set', null, p_tenant, jsonb_build_object('from', v_old, 'to', p_plan, 'reason', p_reason));
  return jsonb_build_object('tenant_id', p_tenant, 'plan', sysadmin.tenant_plan(p_tenant));
end;
$function$;

create or replace function public.tenant_plan_status(p_tenant uuid)
returns jsonb
language sql stable security definer set search_path to ''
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
      'used', (select count(*) from accounting.tenant_modules
               where tenant_id = p_tenant and enabled and module_key <> all (core.locked_modules())),
      'limit', sysadmin.plan_limit(p_tenant, 'modules')),
    'countries', jsonb_build_object(
      'used', (select count(*) from core.tenant_countries where tenant_id = p_tenant),
      'limit', sysadmin.plan_limit(p_tenant, 'countries'))
  )
  where exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid())
     or exists (select 1 from sysadmin.admins a where a.user_id = auth.uid());
$function$;

-- create_tenant: a brand new company starts on the free plan explicitly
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

-- invite_member: free plan caps total seats (members + live pending invites) at plan_limit('users')
create or replace function public.invite_member(p_tenant uuid, p_email text, p_role text)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE
  me_role TEXT := accounting.require_manager(p_tenant);
  address TEXT := lower(trim(coalesce(p_email, '')));
  new_id UUID;
  v_limit integer;
BEGIN
  IF address !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF p_role NOT IN ('admin', 'accountant', 'viewer') THEN
    RAISE EXCEPTION 'Choose a role';
  END IF;
  IF p_role = 'admin' AND me_role <> 'owner' THEN
    RAISE EXCEPTION 'Only the owner can invite an admin';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
    WHERE m.tenant_id = p_tenant AND lower(u.email) = address
  ) THEN
    RAISE EXCEPTION 'That person is already on the team';
  END IF;

  v_limit := sysadmin.plan_limit(p_tenant, 'users');
  IF v_limit IS NOT NULL THEN
    IF (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant)
       + (SELECT count(*) FROM public.tenant_invites
            WHERE tenant_id = p_tenant AND accepted_at IS NULL AND expires_at > now() AND email <> address)
       >= v_limit THEN
      RAISE EXCEPTION 'The free plan allows % user(s) per company. Upgrade to invite more.', v_limit;
    END IF;
  END IF;

  DELETE FROM public.tenant_invites WHERE tenant_id = p_tenant AND email = address AND accepted_at IS NULL;
  INSERT INTO public.tenant_invites (tenant_id, email, role, invited_by)
    VALUES (p_tenant, address, p_role, auth.uid())
    RETURNING id INTO new_id;
  RETURN new_id;
END;
$function$;

-- accept_invite: re-check the same cap at acceptance time (closes the race between two invites)
create or replace function public.accept_invite(p_invite uuid)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE
  invite public.tenant_invites;
  v_limit integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in required';
  END IF;

  SELECT i.* INTO invite
    FROM public.tenant_invites i
    JOIN auth.users u ON u.id = auth.uid()
    WHERE i.id = p_invite AND i.email = lower(u.email) AND u.email_confirmed_at IS NOT NULL
      AND i.accepted_at IS NULL AND i.expires_at > now()
    FOR UPDATE OF i;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invite not found';
  END IF;
  IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = invite.tenant_id AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are already in this company';
  END IF;

  v_limit := sysadmin.plan_limit(invite.tenant_id, 'users');
  IF v_limit IS NOT NULL AND (SELECT count(*) FROM public.tenant_members WHERE tenant_id = invite.tenant_id) >= v_limit THEN
    RAISE EXCEPTION 'This company has reached its free-plan user limit. Ask an owner to upgrade.';
  END IF;

  INSERT INTO public.tenant_members (tenant_id, user_id, role)
    VALUES (invite.tenant_id, auth.uid(), invite.role);
  UPDATE public.tenant_invites SET accepted_at = now() WHERE id = p_invite;
  RETURN invite.tenant_id;
END;
$function$;

-- set_classification: free plan caps distinct trades (primary + secondary) at plan_limit('trades')
create or replace function core.set_classification(p_tenant uuid, p_primary text, p_secondary text[] default '{}'::text[], p_specializations text[] default '{}'::text[], p_dims jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE bad TEXT; v_limit integer; v_count integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change the company''s industry';
  END IF;
  IF p_primary IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.industry_taxonomy WHERE code = p_primary) THEN
    RAISE EXCEPTION 'That industry isn''t in the list';
  END IF;
  SELECT x INTO bad FROM unnest(coalesce(p_secondary, '{}')) x WHERE NOT EXISTS (SELECT 1 FROM core.industry_taxonomy WHERE code = x) LIMIT 1;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'Unknown industry: %', bad; END IF;
  IF array_length(p_secondary, 1) > 20 OR array_length(p_specializations, 1) > 30 THEN
    RAISE EXCEPTION 'Pick up to 20 secondary industries and 30 specialisations';
  END IF;
  SELECT k INTO bad FROM jsonb_each(coalesce(p_dims, '{}')) e(k, v)
   WHERE NOT EXISTS (SELECT 1 FROM core.taxonomy_dimensions d WHERE d.dim = e.k)
      OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(e.v) = 'array' THEN e.v ELSE jsonb_build_array(e.v) END) val
                 WHERE NOT EXISTS (SELECT 1 FROM core.taxonomy_dimensions d WHERE d.dim = e.k AND d.code = val)) LIMIT 1;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'Unknown value for %', bad; END IF;

  v_limit := sysadmin.plan_limit(p_tenant, 'trades');
  IF v_limit IS NOT NULL THEN
    SELECT count(DISTINCT c) INTO v_count
    FROM unnest(array_cat(array[p_primary], coalesce(p_secondary, '{}'))) c
    WHERE c IS NOT NULL;
    IF v_count > v_limit THEN
      RAISE EXCEPTION 'The free plan allows % trade(s) per company. Upgrade to add more.', v_limit;
    END IF;
  END IF;

  INSERT INTO core.tenant_classification (tenant_id, primary_code, secondary, specializations, dims, updated_by, updated_at)
  VALUES (p_tenant, p_primary, coalesce(p_secondary, '{}'), coalesce(p_specializations, '{}'), coalesce(p_dims, '{}'), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET primary_code = EXCLUDED.primary_code, secondary = EXCLUDED.secondary,
    specializations = EXCLUDED.specializations, dims = EXCLUDED.dims, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN jsonb_build_object('pack', (SELECT pack FROM core.industry_taxonomy WHERE code = p_primary));
END;
$function$;

-- set_modules: free plan caps enabled non-locked business modules at plan_limit('modules')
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
    where core.module_alias(x) <> all (core.locked_modules());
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

-- set_country: free plan caps active countries at plan_limit('countries')
create or replace function core.set_country(p_tenant uuid, p_country text, p_active boolean, p_home boolean default false)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE v_limit integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change countries';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.country_packs WHERE code = p_country) THEN
    RAISE EXCEPTION 'We don’t have a pack for that country yet';
  END IF;
  IF NOT p_active THEN
    DELETE FROM core.tenant_countries WHERE tenant_id = p_tenant AND country = p_country;
    RETURN;
  END IF;

  v_limit := sysadmin.plan_limit(p_tenant, 'countries');
  IF v_limit IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM core.tenant_countries WHERE tenant_id = p_tenant AND country = p_country)
     AND (SELECT count(*) FROM core.tenant_countries WHERE tenant_id = p_tenant) >= v_limit THEN
    RAISE EXCEPTION 'The free plan covers % country. Upgrade to add more.', v_limit;
  END IF;

  IF p_home THEN
    UPDATE core.tenant_countries SET is_home = false WHERE tenant_id = p_tenant AND is_home AND country <> p_country;
  END IF;
  INSERT INTO core.tenant_countries (tenant_id, country, is_home, added_by)
  VALUES (p_tenant, p_country, p_home, auth.uid())
  ON CONFLICT (tenant_id, country) DO UPDATE SET is_home = EXCLUDED.is_home;
END;
$function$;
