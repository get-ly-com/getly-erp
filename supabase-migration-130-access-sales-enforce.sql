-- Run after supabase-migration-129. Sales side now obeys Access rules: CRM, Discovery, Marketing, Social,
-- Commerce (shop and point of sale) and Partners/marketplace.
--
-- Most of these functions already go through accounting.require_member / require_manager, which read
-- access.caller_key. They only needed their schema mapped to a permission module (below).
-- Social and Marketing have their own gate functions, which now call access.check like HR does.
-- Same rules as before: deny blocks (break-glass excepted); an allow from a custom role, exception, approved
-- request or delegation lifts someone the old rule refuses; people with no access rules keep the old behaviour.
-- Read helpers (social.can_edit, is_member, *.require_reader) are left alone: row-level security uses them.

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
    ELSE access.finance_module(p_schema)
  END;
$$;

-- In finance "post" means posting to the ledger (approve). On the sales side it means publishing a social post
-- or posting a message, which is ordinary editing, so the word is ignored when picking the action there.
CREATE OR REPLACE FUNCTION access.caller_key(p_ctx text, p_manager boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE m text[]; v_schema text; v_fn text; v_name text;
BEGIN
  FOR m IN SELECT regexp_matches(p_ctx, 'function ([a-z_0-9]+)\.([a-z_0-9]+)\(', 'g') LOOP
    IF m[1] = 'access' OR m[2] ~ '^require_' THEN CONTINUE; END IF;
    v_schema := m[1]; v_fn := m[2];
  END LOOP;
  IF v_schema IS NULL OR access.module_of(v_schema, v_fn) IS NULL THEN RETURN NULL; END IF;
  v_name := CASE WHEN v_schema IN ('crm', 'discovery', 'marketing', 'social', 'commerce', 'market')
                 THEN regexp_replace(v_fn, '(^|_)posts?(_|$)', '\1item\2', 'g') ELSE v_fn END;
  RETURN access.module_of(v_schema, v_fn) || '.' || access.action_of(v_name, p_manager);
END;
$$;

CREATE OR REPLACE FUNCTION social.require_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := social.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
  RETURN v_role;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.require_editor(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := marketing.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
  RETURN v_role;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.require_admin(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := marketing.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only an owner or admin can do that');
  RETURN v_role;
END;
$$;
