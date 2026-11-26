-- 541: Setup > Roles page calls public.assign_user_role / revoke_user_role / get_role_audit_log,
-- but those only existed in schema "setup", which PostgREST does not expose -> 404 on every
-- assign, revoke and audit-log load. Thin public wrappers (setup functions keep their own owner checks).
CREATE OR REPLACE FUNCTION public.assign_user_role(p_user_id uuid, p_company_id bigint, p_role_slug text,
  p_team_id bigint DEFAULT NULL, p_region_code text DEFAULT NULL, p_expires_at timestamp DEFAULT NULL)
RETURNS TABLE(success boolean, message text, user_role_id bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = public, setup, pg_temp AS $fn$
  SELECT * FROM setup.assign_user_role(p_user_id, p_company_id, p_role_slug, p_team_id, p_region_code, p_expires_at);
$fn$;

CREATE OR REPLACE FUNCTION public.revoke_user_role(p_user_role_id bigint, p_company_id bigint)
RETURNS TABLE(success boolean, message text)
LANGUAGE sql SECURITY DEFINER SET search_path = public, setup, pg_temp AS $fn$
  SELECT * FROM setup.revoke_user_role(p_user_role_id, p_company_id);
$fn$;

CREATE OR REPLACE FUNCTION public.get_role_audit_log(p_company_id bigint, p_limit integer DEFAULT 100)
RETURNS TABLE(id bigint, user_id uuid, company_id bigint, action text, resource_type text, resource_id bigint,
  approval_gate_amount numeric, device_info jsonb, ip_address inet, created_at timestamp)
LANGUAGE sql SECURITY DEFINER SET search_path = public, setup, pg_temp AS $fn$
  SELECT * FROM setup.get_role_audit_log(p_company_id, p_limit)
  WHERE EXISTS (SELECT 1 FROM public.user_roles me WHERE me.user_id = auth.uid() AND me.company_id = p_company_id AND me.is_active);
$fn$;

REVOKE ALL ON FUNCTION public.assign_user_role(uuid, bigint, text, bigint, text, timestamp) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_user_role(bigint, bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_role_audit_log(bigint, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_user_role(uuid, bigint, text, bigint, text, timestamp) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_user_role(bigint, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_role_audit_log(bigint, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_user_roles(bigint) TO authenticated;
