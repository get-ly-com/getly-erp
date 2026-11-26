-- 490: Supabase advisor fixes (security ERROR + WARN search_path)
-- public.roles/permissions/role_permissions/user_roles had RLS off and were readable/writable by anon.
-- Frontend (frontend/lib/db.ts currentCompanyId) reads user_roles with the user's JWT, so add policies.
-- Writes go through SECURITY DEFINER functions (setup.assign_user_role etc.), which bypass RLS.

ALTER TABLE public.roles            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permissions      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_roles       ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS roles_read_authenticated ON public.roles;
CREATE POLICY roles_read_authenticated ON public.roles FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS permissions_read_authenticated ON public.permissions;
CREATE POLICY permissions_read_authenticated ON public.permissions FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS role_permissions_read_authenticated ON public.role_permissions;
CREATE POLICY role_permissions_read_authenticated ON public.role_permissions FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS user_roles_read_own ON public.user_roles;
CREATE POLICY user_roles_read_own ON public.user_roles FOR SELECT TO authenticated USING (user_id = (select auth.uid()));

REVOKE ALL ON public.roles, public.permissions, public.role_permissions, public.user_roles FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.roles, public.permissions, public.role_permissions, public.user_roles FROM authenticated;

-- Pin search_path on the role functions flagged as mutable
ALTER FUNCTION setup.list_user_roles(bigint) SET search_path = setup, public, pg_temp;
ALTER FUNCTION setup.assign_user_role(uuid,bigint,text,bigint,text,timestamp without time zone) SET search_path = setup, public, pg_temp;
ALTER FUNCTION setup.revoke_user_role(bigint,bigint) SET search_path = setup, public, pg_temp;
ALTER FUNCTION setup.get_role_audit_log(bigint,integer) SET search_path = setup, public, pg_temp;
ALTER FUNCTION setup.approve_operation(uuid,bigint,text,bigint,text,numeric,jsonb) SET search_path = setup, public, pg_temp;
ALTER FUNCTION setup.can_user_perform(uuid,bigint,text,text) SET search_path = setup, public, pg_temp;
ALTER FUNCTION public.can_user_perform(uuid,bigint,text,text) SET search_path = public, setup, pg_temp;
ALTER FUNCTION public.list_user_roles(bigint) SET search_path = public, setup, pg_temp;
