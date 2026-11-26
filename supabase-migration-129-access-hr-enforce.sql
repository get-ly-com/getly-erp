-- Run after supabase-migration-128. HR, payroll, compensation, workforce and learning now obey Access rules.
--
-- 1. caller_key now reads the OUTERMOST function in the call stack (the one the person actually called),
--    so hr.delete_pay_run -> hr.draft_run -> hr.require_payroll is checked as payroll.delete, not payroll.edit.
--    Module comes from that function's schema; hr functions about pay runs / payslips map to "payroll".
-- 2. access.check(tenant, manager, base_ok, message): the one gate every require_* function now calls.
--    deny -> blocks (break-glass excepted); allow from a custom role / exception / request / delegation ->
--    lifts someone the old rule would refuse; no access-layer rules -> exactly the old rule.
-- 3. The gatekeepers hr.require_payroll, hr.require_recruiter, comp.require_hr, comp.require_payroll,
--    learning.require_manager, workforce.require_manager and workforce.require_editor call access.check.
--    accounting.require_member / require_manager (used by some hr functions) pick HR up through caller_key.
-- Left alone on purpose: the yes/no helpers hr.is_manager, hr.can_run_payroll, workforce.can_manage and
-- can_see_*, because 35 row-level security policies use them to decide what people can READ.

CREATE OR REPLACE FUNCTION access.module_of(p_schema text, p_fn text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_schema = 'hr' AND p_fn ~ '(pay_run|pay_line|payroll|payslip|payrun|pay_item|pay_rule|rule_pack)' THEN 'payroll'
    WHEN p_schema IN ('hr', 'learning', 'talent') THEN 'hr'
    WHEN p_schema = 'comp' THEN 'compensation'
    WHEN p_schema = 'workforce' THEN 'workforce'
    ELSE access.finance_module(p_schema)
  END;
$$;

CREATE OR REPLACE FUNCTION access.caller_key(p_ctx text, p_manager boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE m text[]; v_schema text; v_fn text;
BEGIN
  FOR m IN SELECT regexp_matches(p_ctx, 'function ([a-z_0-9]+)\.([a-z_0-9]+)\(', 'g') LOOP
    IF m[1] = 'access' OR m[2] ~ '^require_' THEN CONTINUE; END IF;
    v_schema := m[1]; v_fn := m[2];   -- keep going: the last one is the outermost
  END LOOP;
  IF v_schema IS NULL OR access.module_of(v_schema, v_fn) IS NULL THEN RETURN NULL; END IF;
  RETURN access.module_of(v_schema, v_fn) || '.' || access.action_of(v_fn, p_manager);
END;
$$;

CREATE OR REPLACE FUNCTION access.check(p_tenant uuid, p_manager boolean, p_base_ok boolean, p_message text)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_ctx text; v_key text; v_gate text := 'base';
BEGIN
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, p_manager);
  IF v_key IS NOT NULL AND access.base_role(p_tenant, auth.uid()) IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN
    RAISE EXCEPTION 'Your access does not include % (see Access)', v_key USING ERRCODE = '42501';
  END IF;
  IF NOT coalesce(p_base_ok, false) AND v_gate <> 'allow' THEN
    RAISE EXCEPTION '%', p_message;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION hr.require_payroll(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant),
    CASE WHEN EXISTS (SELECT 1 FROM hr.settings WHERE tenant_id = p_tenant AND accountants_run_payroll)
         THEN 'Only owners, admins and accountants can do that' ELSE 'Only owners and admins can do that' END);
END;
$$;

CREATE OR REPLACE FUNCTION hr.require_recruiter(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.is_manager(p_tenant), 'Only owners and admins can do that');
END;
$$;

CREATE OR REPLACE FUNCTION comp.require_hr(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.is_manager(p_tenant), 'Only owners and admins can do that');
END;
$$;

CREATE OR REPLACE FUNCTION comp.require_payroll(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see compensation');
END;
$$;

CREATE OR REPLACE FUNCTION learning.require_manager(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.is_manager(p_tenant), 'Only owners and admins can do that');
END;
$$;

CREATE OR REPLACE FUNCTION workforce.require_manager(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, workforce.can_manage(p_tenant), 'Only owners and admins can do that');
END;
$$;

CREATE OR REPLACE FUNCTION workforce.require_editor(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE member_role text := workforce.member_role(p_tenant);
BEGIN
  IF member_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, member_role <> 'viewer', 'Your role can only view this company');
END;
$$;

REVOKE ALL ON FUNCTION access.module_of(text, text), access.caller_key(text, boolean),
  access.check(uuid, boolean, boolean, text) FROM PUBLIC, anon, authenticated;
