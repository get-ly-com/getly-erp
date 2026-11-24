-- Run after supabase-migration-130. Every remaining module now obeys Access rules (the "one sprint" finish).
--
-- Mapped to permission modules: inventory, manufacturing (mfg), projects, field, iot, procure -> spend,
-- spend, grc -> governance, chat, discuss, docs, scheduler, analytics, brain, integrations.
-- Functions that go through accounting.require_member / require_manager (inventory, mfg, iot, grc, chat,
-- procure, integrations...) need only the mapping. Modules with their own gates now call access.check:
-- field.require_editor / require_manager, projects.require_editor, docs.require_editor / require_manager,
-- scheduler.require_manager / require_staff, spend.require_handler.
-- Same rules as before: deny blocks (break-glass excepted); an allow from a custom role, exception, approved
-- request or delegation lifts someone the old rule refuses; people with no access rules keep the old behaviour.
-- Read helpers (can_read_*, is_member, can_plan, can_bill, can_see_*, discuss channel rules) are left alone:
-- row-level security and per-record logic use them.

CREATE OR REPLACE FUNCTION access.module_of(p_schema text, p_fn text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_schema = 'hr' AND p_fn ~ '(pay_run|pay_line|payroll|payslip|payrun|pay_item|pay_rule|rule_pack)' THEN 'payroll'
    WHEN p_schema IN ('hr', 'learning', 'talent') THEN 'hr'
    WHEN p_schema = 'comp' THEN 'compensation'
    WHEN p_schema = 'workforce' THEN 'workforce'
    WHEN p_schema IN ('crm', 'discovery') THEN 'crm'
    WHEN p_schema = 'marketing' THEN 'marketing'
    WHEN p_schema = 'social' THEN 'social'
    WHEN p_schema = 'commerce' THEN 'commerce'
    WHEN p_schema = 'market' THEN 'partners'
    WHEN p_schema = 'inventory' THEN 'inventory'
    WHEN p_schema = 'mfg' THEN 'manufacturing'
    WHEN p_schema = 'projects' THEN 'projects'
    WHEN p_schema = 'field' THEN 'field'
    WHEN p_schema = 'iot' THEN 'iot'
    WHEN p_schema IN ('procure', 'spend') THEN 'spend'
    WHEN p_schema = 'grc' THEN 'governance'
    WHEN p_schema = 'chat' THEN 'chat'
    WHEN p_schema = 'discuss' THEN 'discuss'
    WHEN p_schema = 'docs' THEN 'docs'
    WHEN p_schema = 'scheduler' THEN 'scheduler'
    WHEN p_schema = 'analytics' THEN 'analytics'
    WHEN p_schema = 'brain' THEN 'brain'
    WHEN p_schema = 'integrations' THEN 'integrations'
    ELSE access.finance_module(p_schema)
  END;
$$;

-- "post" only means a ledger posting (approve) in finance; everywhere else it is ordinary editing
CREATE OR REPLACE FUNCTION access.caller_key(p_ctx text, p_manager boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE m text[]; v_schema text; v_fn text; v_name text;
BEGIN
  FOR m IN SELECT regexp_matches(p_ctx, 'function ([a-z_0-9]+)\.([a-z_0-9]+)\(', 'g') LOOP
    IF m[1] = 'access' OR m[2] ~ '^require_' THEN CONTINUE; END IF;
    v_schema := m[1]; v_fn := m[2];
  END LOOP;
  IF v_schema IS NULL OR access.module_of(v_schema, v_fn) IS NULL THEN RETURN NULL; END IF;
  v_name := CASE WHEN v_schema IN ('accounting', 'treasury', 'planning', 'revenue', 'billing', 'einvoice', 'hr', 'comp', 'learning', 'workforce')
                 THEN v_fn ELSE regexp_replace(v_fn, '(^|_)posts?(_|$)', '\1item\2', 'g') END;
  RETURN access.module_of(v_schema, v_fn) || '.' || access.action_of(v_name, p_manager);
END;
$$;

CREATE OR REPLACE FUNCTION field.require_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := field.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, r <> 'viewer', 'Your role can only view this company');
  RETURN r;
END;
$$;

CREATE OR REPLACE FUNCTION field.require_manager(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := field.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, true, r IN ('owner', 'admin'), 'Only owners and admins can do that');
  RETURN r;
END;
$$;

CREATE OR REPLACE FUNCTION projects.require_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE my_role TEXT := projects.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, my_role <> 'viewer', 'Your role can only view this company');
  RETURN my_role;
END;
$$;

CREATE OR REPLACE FUNCTION docs.require_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := docs.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, v_role IN ('owner', 'admin', 'accountant'),
    'Your role can view these but not change them. Ask an owner or admin for edit access.');
  RETURN v_role;
END;
$$;

CREATE OR REPLACE FUNCTION docs.require_manager(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := docs.require_member(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change this');
  RETURN v_role;
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.require_manager(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF scheduler.role_of(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, true, scheduler.is_manager(p_tenant), 'Only owners and admins can do that');
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.require_staff(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := scheduler.role_of(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, r <> 'viewer', 'Viewers can look but not make changes');
  RETURN r;
END;
$$;

CREATE OR REPLACE FUNCTION spend.require_handler(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.handles_expenses(p_tenant), 'Only owners, admins and accountants can manage company spend');
END;
$$;

-- Fix for the gate (128): a person who holds some custom role must not lose access just because none of their
-- rules mention an action. Only an explicit deny (or a frozen company / non-member) blocks. When no rule says
-- anything about the permission, the old role rule decides, exactly as before.
CREATE OR REPLACE FUNCTION access.gate(p_tenant uuid, p_key text) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d jsonb; r jsonb; v_extra boolean := false;
BEGIN
  IF p_key IS NULL OR NOT access.has_layer(p_tenant, auth.uid()) THEN RETURN 'base'; END IF;
  d := access.decide(p_tenant, auth.uid(), p_key);
  IF d ->> 'why' = 'No rule gives this permission' THEN RETURN 'base'; END IF;
  IF NOT (d ->> 'allowed')::boolean THEN RETURN 'deny'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(d -> 'rules') LOOP
    IF r ->> 'effect' = 'allow' AND r ->> 'source' NOT LIKE 'base role:%' THEN v_extra := true; END IF;
  END LOOP;
  RETURN CASE WHEN v_extra THEN 'allow' ELSE 'base' END;
END;
$$;
