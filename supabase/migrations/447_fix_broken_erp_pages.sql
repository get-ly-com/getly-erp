-- Fixes found by the 2026-11-17 browser crawl of every /saas page. Applied to production 2026-11-17.
--
-- 1. capital_report, ps_statements, ixbrl_facts clear a temp table with DELETE/UPDATE and no
--    WHERE. The database's safe-update guard refuses that ("DELETE requires a WHERE clause"), so
--    Bank risk, Public statements and iXBRL never loaded.
-- 2. total_rewards read fields of v_person when the signed-in user is not an employee
--    ("record v_person is not assigned yet"), so Total rewards crashed for owners without an
--    employee record.
-- 3. marketing.email_templates_list / custom_reports_list ran as the caller, who has no access to
--    those tables (no RLS, no grants), so Email builder and Custom reports always said "You don't
--    have access". They now run as owner and check membership of the company themselves.

DO $$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('accounting.capital_report(uuid, date)'::regprocedure);
  EXECUTE replace(d, 'DELETE FROM _cap_bal;', 'DELETE FROM _cap_bal WHERE true;');

  d := pg_get_functiondef('accounting.ps_statements(uuid, integer)'::regprocedure);
  EXECUTE replace(d, 'DELETE FROM _ps_acc;', 'DELETE FROM _ps_acc WHERE true;');

  d := pg_get_functiondef('accounting.ixbrl_facts(uuid, date, date)'::regprocedure);
  EXECUTE replace(d, 'SET d0 = i0 - i1, d1 = i1 - i2;', 'SET d0 = i0 - i1, d1 = i1 - i2 WHERE true;');

  d := pg_get_functiondef('comp.total_rewards(uuid, uuid)'::regprocedure);
  EXECUTE replace(d, 'SELECT share_price INTO v_price FROM comp.settings WHERE tenant_id = p_tenant;',
    'IF v_emp IS NULL THEN SELECT * INTO v_person FROM comp.people(p_tenant) p WHERE false; END IF; '
    || 'SELECT share_price INTO v_price FROM comp.settings WHERE tenant_id = p_tenant;');
END $$;

CREATE OR REPLACE FUNCTION marketing.email_templates_list(p_tenant uuid, p_search text DEFAULT ''::text)
 RETURNS TABLE(id uuid, name text, subject text, updated_at timestamp with time zone)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT t.id, t.name, t.subject, t.updated_at FROM marketing.email_templates t
     WHERE t.tenant = p_tenant
       AND (t.name ILIKE '%' || coalesce(p_search, '') || '%' OR t.subject ILIKE '%' || coalesce(p_search, '') || '%')
     ORDER BY t.updated_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.custom_reports_list(p_tenant uuid)
 RETURNS TABLE(id uuid, name text, dimensions jsonb, visualization_type text, updated_at timestamp with time zone)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT r.id, r.name, r.dimensions, r.visualization_type, r.updated_at FROM marketing.custom_reports r
     WHERE r.tenant = p_tenant
     ORDER BY r.updated_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION marketing.email_templates_list(uuid, text) FROM public, anon;
REVOKE ALL ON FUNCTION marketing.custom_reports_list(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.email_templates_list(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION marketing.custom_reports_list(uuid) TO authenticated;
