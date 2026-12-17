-- 6810: surface the 6800 free-tier plan limits in the screens that hit them, so a free company
-- sees "1/1 used" and an upgrade note before it tries and fails, not just the RPC's error text.
-- Adds plan + limit fields to the loaders these 4 screens already call (no new round trip for
-- team/industries/modules; countries.tsx gets one extra tiny call since country_packs_for
-- returns a bare array its callers rely on, so its shape can't change).

create or replace function public.team_overview(p_tenant uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
DECLARE
  me_role TEXT;
BEGIN
  SELECT role INTO me_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF me_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  RETURN json_build_object(
    'role', me_role,
    'plan', sysadmin.tenant_plan(p_tenant),
    'users_limit', sysadmin.plan_limit(p_tenant, 'users'),
    'members', (
      SELECT json_agg(json_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
      WHERE m.tenant_id = p_tenant
    ),
    'invites', CASE WHEN me_role IN ('owner', 'admin') THEN coalesce((
      SELECT json_agg(json_build_object('id', i.id, 'email', i.email, 'role', i.role, 'expires_at', i.expires_at) ORDER BY i.created_at DESC)
      FROM public.tenant_invites i
      WHERE i.tenant_id = p_tenant AND i.accepted_at IS NULL AND i.expires_at > now()
    ), '[]'::json) ELSE '[]'::json END
  );
END;
$function$;

create or replace function core.industry_taxonomy_for(p_tenant uuid)
 returns jsonb
 language sql
 stable security definer
 set search_path to ''
as $function$
  SELECT jsonb_build_object(
    'nodes', (SELECT jsonb_agg(jsonb_build_object('c', t.code, 'p', t.parent, 'l', t.level, 'n', t.name, 'i', t.isic, 'k', t.pack, 'pn', ip.name, 'na', t.naics, 'ne', t.nace, 'is', t.isic4, 'x', t.code_exact) ORDER BY t.sort)
              FROM core.industry_taxonomy t LEFT JOIN accounting.industry_packs ip ON ip.code = t.pack),
    'dims', (SELECT jsonb_agg(jsonb_build_object('dim', d.dim, 'code', d.code, 'name', d.name, 'note', d.note, 'multi', d.multi) ORDER BY d.dim, d.sort) FROM core.taxonomy_dimensions d),
    'mine', (SELECT to_jsonb(c) - 'tenant_id' FROM core.tenant_classification c WHERE c.tenant_id = p_tenant
               AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())),
    'packs', (SELECT jsonb_agg(code) FROM accounting.industry_packs),
    'plan', sysadmin.tenant_plan(p_tenant),
    'trades_limit', sysadmin.plan_limit(p_tenant, 'trades'));
$function$;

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
    'modules_limit', sysadmin.plan_limit(p_tenant, 'modules'));
end;
$function$;

-- country_packs_for returns a bare jsonb array its callers index straight into (Pack[]), so its
-- shape stays untouched; this sibling gives the countries screen its plan + limit separately.
create or replace function core.country_plan_for(p_tenant uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not found';
  end if;
  return jsonb_build_object('plan', sysadmin.tenant_plan(p_tenant), 'countries_limit', sysadmin.plan_limit(p_tenant, 'countries'));
end;
$function$;
