-- Roles page: setup.list_user_roles reads auth.users, which signed-in users cannot read.
-- Run it as definer, callable only through public.list_user_roles, which checks the caller belongs to the company.
ALTER FUNCTION setup.list_user_roles(bigint) SECURITY DEFINER SET search_path = public, setup, pg_temp;
CREATE OR REPLACE FUNCTION public.list_user_roles(p_company_id bigint)
 RETURNS TABLE(id bigint, user_id uuid, user_email text, user_name text, company_id bigint, role_id bigint, assigned_by uuid, assigned_at timestamp without time zone, expires_at timestamp without time zone, team_id bigint, region_code text, is_active boolean, created_at timestamp without time zone, updated_at timestamp without time zone, role jsonb)
 LANGUAGE sql STABLE SET search_path TO 'public', 'setup', 'pg_temp'
AS $$
  SELECT * FROM setup.list_user_roles(p_company_id)
  WHERE EXISTS (SELECT 1 FROM public.user_roles me WHERE me.user_id = auth.uid() AND me.company_id = p_company_id AND me.is_active);
$$;
REVOKE EXECUTE ON FUNCTION setup.list_user_roles(bigint) FROM anon, authenticated, public;
ALTER FUNCTION public.list_user_roles(bigint) SECURITY DEFINER;
REVOKE EXECUTE ON FUNCTION public.list_user_roles(bigint) FROM anon, public;
GRANT EXECUTE ON FUNCTION public.list_user_roles(bigint) TO authenticated;
