-- rollback for 6800_plan_limits_free_tier
-- Restores invite_member, accept_invite, set_classification, set_modules, set_country and
-- create_tenant to their pre-6800 bodies (no plan-limit checks), then drops the new objects.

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
  perform pg_advisory_xact_lock(hashtextextended('create_tenant:' || auth.uid()::text, 0));
  v_limit := sysadmin.company_limit(auth.uid());
  if v_limit is not null and (select count(*) from public.tenant_members where user_id = auth.uid() and role = 'owner') >= v_limit then
    raise exception 'You can own up to % companies. Ask ErpJoy support if you need more.', v_limit;
  end if;
  insert into public.tenants (name) values (trim(company_name)) returning * into new_tenant;
  insert into public.tenant_members (tenant_id, user_id, role) values (new_tenant.id, auth.uid(), 'owner');
  return new_tenant;
end;
$function$;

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

  DELETE FROM public.tenant_invites WHERE tenant_id = p_tenant AND email = address AND accepted_at IS NULL;
  INSERT INTO public.tenant_invites (tenant_id, email, role, invited_by)
    VALUES (p_tenant, address, p_role, auth.uid())
    RETURNING id INTO new_id;
  RETURN new_id;
END;
$function$;

create or replace function public.accept_invite(p_invite uuid)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE
  invite public.tenant_invites;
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

  INSERT INTO public.tenant_members (tenant_id, user_id, role)
    VALUES (invite.tenant_id, auth.uid(), invite.role);
  UPDATE public.tenant_invites SET accepted_at = now() WHERE id = p_invite;
  RETURN invite.tenant_id;
END;
$function$;

create or replace function core.set_classification(p_tenant uuid, p_primary text, p_secondary text[] default '{}'::text[], p_specializations text[] default '{}'::text[], p_dims jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE bad TEXT;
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
  INSERT INTO core.tenant_classification (tenant_id, primary_code, secondary, specializations, dims, updated_by, updated_at)
  VALUES (p_tenant, p_primary, coalesce(p_secondary, '{}'), coalesce(p_specializations, '{}'), coalesce(p_dims, '{}'), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET primary_code = EXCLUDED.primary_code, secondary = EXCLUDED.secondary,
    specializations = EXCLUDED.specializations, dims = EXCLUDED.dims, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN jsonb_build_object('pack', (SELECT pack FROM core.industry_taxonomy WHERE code = p_primary));
END;
$function$;

create or replace function core.set_modules(p_tenant uuid, p_on text[])
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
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

  update accounting.tenant_modules t
     set enabled = core.module_alias(t.module_key) = any (v_on), source = 'admin', updated_at = now()
   where t.tenant_id = p_tenant
     and not exists (select 1 from core.module_manifest mm where mm.id = t.module_key)
     and exists (select 1 from core.module_manifest mm where mm.id = core.module_alias(t.module_key))
     and t.enabled is distinct from (core.module_alias(t.module_key) = any (v_on));

  return core.my_modules(p_tenant);
end;
$function$;

create or replace function core.set_country(p_tenant uuid, p_country text, p_active boolean, p_home boolean default false)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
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
  IF p_home THEN
    UPDATE core.tenant_countries SET is_home = false WHERE tenant_id = p_tenant AND is_home AND country <> p_country;
  END IF;
  INSERT INTO core.tenant_countries (tenant_id, country, is_home, added_by)
  VALUES (p_tenant, p_country, p_home, auth.uid())
  ON CONFLICT (tenant_id, country) DO UPDATE SET is_home = EXCLUDED.is_home;
END;
$function$;

drop function if exists public.tenant_plan_status(uuid);
drop function if exists public.platform_set_tenant_plan(uuid, text, text);
drop function if exists sysadmin.plan_limit(uuid, text);
drop function if exists sysadmin.tenant_plan(uuid);
drop table if exists sysadmin.tenant_plans;
drop table if exists sysadmin.plan_limits;
