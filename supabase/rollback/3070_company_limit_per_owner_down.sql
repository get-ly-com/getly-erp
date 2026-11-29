-- Undo 3070: back to the fixed 10-company cap and the old platform_users output.
begin;
create or replace function public.create_tenant(company_name text)
returns public.tenants language plpgsql security definer set search_path to '' as $function$
DECLARE
  new_tenant public.tenants;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not signed in';
  END IF;
  IF length(trim(coalesce(company_name, ''))) = 0 THEN
    RAISE EXCEPTION 'Company name is required';
  END IF;
  IF (SELECT count(*) FROM public.tenant_members WHERE user_id = auth.uid() AND role = 'owner') >= 10 THEN
    RAISE EXCEPTION 'You can own up to 10 companies';
  END IF;
  INSERT INTO public.tenants (name) VALUES (trim(company_name)) RETURNING * INTO new_tenant;
  INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (new_tenant.id, auth.uid(), 'owner');
  RETURN new_tenant;
END;
$function$;
create or replace function public.platform_users(p_query text default null::text, p_limit integer default 50, p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
DECLARE v_q text := nullif(trim(coalesce(p_query, '')), '');
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'total', (SELECT count(*) FROM auth.users u WHERE v_q IS NULL OR u.email ILIKE '%' || v_q || '%'),
    'rows', coalesce((
      SELECT jsonb_agg(r ORDER BY r.created_at DESC) FROM (
        SELECT u.id, u.email, u.created_at, u.last_sign_in_at, (u.email_confirmed_at IS NOT NULL) AS confirmed,
          (u.banned_until IS NOT NULL AND u.banned_until > now()) AS suspended,
          EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = u.id AND f.status = 'verified') AS two_step,
          EXISTS (SELECT 1 FROM sysadmin.admins a WHERE a.user_id = u.id) AS platform_admin,
          (SELECT coalesce(jsonb_agg(jsonb_build_object('tenant_id', t.id, 'name', t.name, 'role', m.role, 'active', t.is_active IS NOT FALSE)), '[]'::jsonb)
             FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id WHERE m.user_id = u.id) AS companies
        FROM auth.users u WHERE v_q IS NULL OR u.email ILIKE '%' || v_q || '%'
        ORDER BY u.created_at DESC LIMIT least(greatest(coalesce(p_limit, 50), 1), 200) OFFSET greatest(coalesce(p_offset, 0), 0)) r), '[]'::jsonb));
END;
$function$;
drop function if exists public.platform_set_company_limit(uuid, integer, text);
drop function if exists sysadmin.company_limit(uuid);
drop table if exists sysadmin.company_limits;
delete from supabase_migrations.schema_migrations where version = '3070';
commit;
