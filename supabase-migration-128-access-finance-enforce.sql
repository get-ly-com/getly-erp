-- Run after supabase-migration-127 (Access Brain).
-- Finance first: the Access rules now decide, not only the four base roles, in every finance function.
--
-- accounting.require_member and accounting.require_manager are the two checks used by ~270 functions in
-- accounting, plus treasury, revenue, billing, planning and einvoice. Both now:
--   1. Work out which permission the CALLING function needs, from its schema and name
--      (accounting.void_invoice -> accounting.delete, treasury.approve_payment -> banking.approve, ...).
--   2. Fast path: a person with no custom role, exception, approved request, delegation or break-glass,
--      in a company that is not frozen, gets exactly the old behaviour. Nothing changes for them.
--   3. Otherwise access.decide() rules: a deny blocks even owners and admins (break-glass excepted);
--      an allow from a custom role / exception / request / delegation lets a viewer write
--      (require_member) or a non-admin do manager-only work (require_manager).
-- Schemas outside the finance list keep the old behaviour; other modules follow in later migrations.

CREATE OR REPLACE FUNCTION access.finance_module(p_schema text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_schema
    WHEN 'accounting' THEN 'accounting'
    WHEN 'treasury' THEN 'banking'
    WHEN 'planning' THEN 'finance'
    WHEN 'revenue' THEN 'revenue'
    WHEN 'billing' THEN 'subscriptions'
    WHEN 'einvoice' THEN 'einvoice'
  END;
$$;

-- function name -> action
CREATE OR REPLACE FUNCTION access.action_of(p_name text, p_manager boolean) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_name ~ '(^|_)(approve|reject|post|unpost|lock|unlock|close|reopen|release|sign|finali[sz]e|submit_for|authori[sz]e)(_|$)' THEN 'approve'
    WHEN p_name ~ '(^|_)(delete|void|remove|archive|write_off|purge|reverse|cancel)(_|$)' THEN 'delete'
    WHEN p_name ~ '(^|_)(export|download|extract)(_|$)' THEN 'export'
    WHEN p_name ~ '(^|_)(settings?|config|configure|policy|connect|disconnect|setup)(_|$)' OR p_manager THEN 'manage'
    WHEN p_name ~ '^(create|add|new|record|import|insert|register|issue|raise|log|capture|upload)(_|$)' THEN 'create'
    ELSE 'edit'
  END;
$$;

-- does anything in the access layer apply to this person right now?
CREATE OR REPLACE FUNCTION access.has_layer(p_tenant uuid, p_user uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM access.member_roles WHERE tenant_id = p_tenant AND user_id = p_user AND (valid_until IS NULL OR valid_until > now()))
      OR EXISTS (SELECT 1 FROM access.overrides WHERE tenant_id = p_tenant AND user_id = p_user AND (expires_at IS NULL OR expires_at > now()))
      OR EXISTS (SELECT 1 FROM access.requests WHERE tenant_id = p_tenant AND user_id = p_user AND status = 'approved' AND expires_at > now())
      OR EXISTS (SELECT 1 FROM access.delegations WHERE tenant_id = p_tenant AND to_user = p_user AND NOT revoked AND now() BETWEEN starts_at AND ends_at)
      OR EXISTS (SELECT 1 FROM access.break_glass WHERE tenant_id = p_tenant AND user_id = p_user AND closed_at IS NULL AND ends_at > now())
      OR EXISTS (SELECT 1 FROM access.policy WHERE tenant_id = p_tenant AND frozen);
$$;

-- the permission the caller of require_member / require_manager needs, or null outside finance
CREATE OR REPLACE FUNCTION access.caller_key(p_ctx text, p_manager boolean) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  m text[];
  v_mod text;
BEGIN
  -- context lines, innermost first: this gate, require_*, then the real caller
  FOR m IN SELECT regexp_matches(p_ctx, 'function ([a-z_0-9]+)\.([a-z_0-9]+)\(', 'g') LOOP
    IF m[1] = 'access' OR m[2] IN ('require_member', 'require_manager') THEN CONTINUE; END IF;
    v_mod := access.finance_module(m[1]);
    IF v_mod IS NULL THEN RETURN NULL; END IF;
    RETURN v_mod || '.' || access.action_of(m[2], p_manager);
  END LOOP;
  RETURN NULL;
END;
$$;

-- returns: 'base' (use the old rule), 'allow' or 'deny'
CREATE OR REPLACE FUNCTION access.gate(p_tenant uuid, p_key text) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d jsonb;
  r jsonb;
  v_extra boolean := false;
BEGIN
  IF p_key IS NULL OR NOT access.has_layer(p_tenant, auth.uid()) THEN RETURN 'base'; END IF;
  d := access.decide(p_tenant, auth.uid(), p_key);
  IF NOT (d ->> 'allowed')::boolean THEN RETURN 'deny'; END IF;
  -- allowed: was it by something beyond the base role? (that is what may lift a viewer / non-admin)
  FOR r IN SELECT * FROM jsonb_array_elements(d -> 'rules') LOOP
    IF r ->> 'effect' = 'allow' AND r ->> 'source' NOT LIKE 'base role:%' THEN v_extra := true; END IF;
  END LOOP;
  RETURN CASE WHEN v_extra THEN 'allow' ELSE 'base' END;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.require_member(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  member_role TEXT;
  v_ctx TEXT;
  v_key TEXT;
  v_gate TEXT := 'base';
BEGIN
  SELECT role INTO member_role FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF member_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, false);
  IF v_key IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN
    RAISE EXCEPTION 'Your access does not include % (see Access)', v_key USING ERRCODE = '42501';
  END IF;
  IF member_role = 'viewer' AND v_gate <> 'allow' THEN
    RAISE EXCEPTION 'Your role can only view this company';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.require_manager(p_tenant UUID)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  member_role TEXT;
  v_ctx TEXT;
  v_key TEXT;
  v_gate TEXT := 'base';
BEGIN
  SELECT role INTO member_role FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF member_role IS NULL THEN
    RAISE EXCEPTION 'Only owners and admins can do that';
  END IF;
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, true);
  IF v_key IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN
    RAISE EXCEPTION 'Your access does not include % (see Access)', v_key USING ERRCODE = '42501';
  END IF;
  IF member_role NOT IN ('owner', 'admin') AND v_gate <> 'allow' THEN
    RAISE EXCEPTION 'Only owners and admins can do that';
  END IF;
  RETURN member_role;
END;
$$;

REVOKE ALL ON FUNCTION access.finance_module(text), access.action_of(text, boolean), access.has_layer(uuid, uuid),
  access.caller_key(text, boolean), access.gate(uuid, text) FROM PUBLIC, anon, authenticated;
