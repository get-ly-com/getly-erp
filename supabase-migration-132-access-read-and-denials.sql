-- Run after supabase-migration-131. Two things:
--
-- 1. READ access. A "deny" on <module>.view now hides that module's data.
--    a) Every row-level-security table with a tenant_id in the app's module schemas gets a RESTRICTIVE
--       SELECT policy "access_view": the signed-in user only sees rows of companies where the module's
--       .view permission is not denied. A restrictive policy can only narrow what the existing policies allow,
--       so people with no deny see exactly what they saw before. Tables with a public "true" read policy are
--       left alone. Payroll tables (hr pay_*, compensation) use payroll.view.
--    b) Read functions (get_, list_, overview...) map to <module>.view, so the shared gates enforce it.
--    c) The *.require_reader gates (commerce, market, iot, mfg, procure) go through access.check.
--    Re-run  SELECT access.apply_view_policies();  after adding new tables.
--    Frozen company: non-owners are denied reading as well as writing.
--    Only a deny narrows reads; an allow on .view does not lift a viewer (viewers already read most things).
-- 2. Blocked attempts are now logged. The database cannot log inside the transaction it is aborting, so the app
--    reports a blocked attempt with public.access_log_denied (at most one entry per person, permission and minute).

-- read-style function names are "view", not "edit"
CREATE OR REPLACE FUNCTION access.action_of(p_name text, p_manager boolean) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_name ~ '^(get|list|read|view|show|find|search|report|overview|summary|dashboard|lookup|fetch|my|load)(_|$)'
      OR p_name ~ '_(overview|summary|report|list|dashboard)$' THEN 'view'
    WHEN p_name ~ '(^|_)(approve|reject|post|unpost|lock|unlock|close|reopen|release|sign|finali[sz]e|submit_for|authori[sz]e)(_|$)' THEN 'approve'
    WHEN p_name ~ '(^|_)(delete|void|remove|archive|write_off|purge|reverse|cancel)(_|$)' THEN 'delete'
    WHEN p_name ~ '(^|_)(export|download|extract)(_|$)' THEN 'export'
    WHEN p_name ~ '(^|_)(settings?|config|configure|policy|connect|disconnect|setup)(_|$)' OR p_manager THEN 'manage'
    WHEN p_name ~ '^(create|add|new|record|import|insert|register|issue|raise|log|capture|upload)(_|$)' THEN 'create'
    ELSE 'edit'
  END;
$$;

-- companies where the signed-in user may read a module (evaluated once per query by Postgres)
CREATE OR REPLACE FUNCTION access.readable_tenants(p_key text) RETURNS SETOF uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.tenant_id FROM public.tenant_members m
  WHERE m.user_id = (SELECT auth.uid()) AND access.gate(m.tenant_id, p_key) <> 'deny';
$$;

CREATE OR REPLACE FUNCTION access.apply_view_policies() RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; v_mod text; n int := 0;
BEGIN
  FOR r IN
    SELECT t.schemaname AS s, t.tablename AS tbl FROM pg_tables t
    JOIN information_schema.columns c ON c.table_schema = t.schemaname AND c.table_name = t.tablename
      AND c.column_name = 'tenant_id' AND c.data_type = 'uuid'
    WHERE t.rowsecurity AND t.schemaname IN ('accounting','hr','comp','workforce','crm','marketing','social','commerce','market',
      'inventory','mfg','projects','field','iot','procure','spend','grc','chat','discuss','docs','scheduler','analytics',
      'brain','integrations','planning','treasury','revenue','billing','einvoice','learning','discovery')
      AND NOT EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = t.schemaname AND p.tablename = t.tablename
        AND p.cmd IN ('SELECT', 'ALL') AND p.permissive = 'PERMISSIVE' AND (p.qual = 'true' OR 'anon' = ANY (p.roles)))
  LOOP
    v_mod := CASE WHEN r.s IN ('hr', 'comp') AND r.tbl ~ '^(compensation|pay_|payslip|payroll)' THEN 'payroll'
                  ELSE access.module_of(r.s, r.tbl) END;
    CONTINUE WHEN v_mod IS NULL;
    EXECUTE format('DROP POLICY IF EXISTS access_view ON %I.%I', r.s, r.tbl);
    EXECUTE format('CREATE POLICY access_view ON %I.%I AS RESTRICTIVE FOR SELECT TO authenticated USING (tenant_id IN (SELECT access.readable_tenants(%L)))',
                   r.s, r.tbl, v_mod || '.view');
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- the reader gates
CREATE OR REPLACE FUNCTION commerce.require_reader(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, false, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), 'Not found');
END;
$$;
CREATE OR REPLACE FUNCTION market.require_reader(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, false, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), 'Not found');
END;
$$;
CREATE OR REPLACE FUNCTION iot.require_reader(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN PERFORM access.check(p_tenant, false, iot.is_member(p_tenant), 'Not found'); END;
$$;
CREATE OR REPLACE FUNCTION mfg.require_reader(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN PERFORM access.check(p_tenant, false, mfg.is_member(p_tenant), 'Not found'); END;
$$;
CREATE OR REPLACE FUNCTION procure.require_read(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := procure.my_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, r IS NOT NULL, 'Not found');
  RETURN r;
END;
$$;

-- blocked-attempt log, called by the app when a database call is refused with "Your access does not include X"
CREATE OR REPLACE FUNCTION public.access_log_denied(p_tenant uuid, p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF access.base_role(p_tenant, auth.uid()) IS NULL THEN RETURN; END IF;
  IF p_key IS NULL OR p_key !~ '^[a-z_]+\.[a-z_]+$' THEN RETURN; END IF;
  IF EXISTS (SELECT 1 FROM access.events WHERE tenant_id = p_tenant AND user_id = auth.uid() AND kind = 'denied'
             AND perm_key = p_key AND created_at > now() - interval '1 minute') THEN RETURN; END IF;
  PERFORM access.log(p_tenant, 'denied', p_key, NULL, '{"source":"app"}'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.access_log_denied(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.access_log_denied(uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION access.readable_tenants(text), access.apply_view_policies(), access.action_of(text, boolean)
  FROM PUBLIC, anon, authenticated;
-- the policies call readable_tenants as the signed-in user, which needs to see the schema (tables stay locked)
GRANT USAGE ON SCHEMA access TO authenticated;
GRANT EXECUTE ON FUNCTION access.readable_tenants(text) TO authenticated;

SELECT access.apply_view_policies();
