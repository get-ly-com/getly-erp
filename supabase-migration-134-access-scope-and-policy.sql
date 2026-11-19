-- Run after supabase-migration-133. Makes three saved settings real:
--
-- 1. OWN-RECORDS scope. A custom role that grants <module>.view with scope "own" now limits that person's reads
--    to rows they own (owner_id, assigned_to or assignee_id equals them) on every table that has such a column.
--    It applies to people whose base role is not owner/admin, whose custom/override grants for that key are ALL
--    scope "own". Anyone with a wider grant (company, branch, team, group, break-glass) is unrestricted.
--    Rows with no owner are hidden from scope-own people. team/branch/group scopes are stored but not enforced
--    (the app has no team or branch structure yet).
-- 2. SECURITY POLICY, checked by the same gate as everything else (writes and reads):
--      - IP allow-list (exact address or CIDR): non-owners outside the list are blocked. Skipped when the request
--        carries no client address.
--      - Work hours in the policy time zone: non-owners outside the hours are blocked.
--      - Two-step sign-in: when "enforce" is on, a person whose tier is in mfa_tiers (or who holds a role marked
--        "require two-step") needs a two-step session (aal2). Owners who have not enrolled are exempt so nobody can
--        lock the company out; everyone else must enrol on the Security page first.
--    Owners are never blocked by IP or hours, so a wrong setting can always be fixed.
-- 3. Refusals from the policy say why ("outside work hours", "this address is not allowed", "two-step needed").

ALTER TABLE access.policy ADD COLUMN IF NOT EXISTS mfa_enforced boolean NOT NULL DEFAULT false;

-- ------------------------------------------------------------------ policy check
CREATE OR REPLACE FUNCTION access.policy_block(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pol access.policy;
  v_role text;
  v_ip text;
  v_hdr text;
  v_hit boolean;
  v_entry text;
  v_hour int;
  v_tier_needs boolean;
BEGIN
  SELECT * INTO pol FROM access.policy WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_role := access.base_role(p_tenant, (SELECT auth.uid()));
  IF v_role IS NULL THEN RETURN NULL; END IF;

  IF v_role <> 'owner' THEN
    IF cardinality(pol.ip_allow) > 0 THEN
      v_hdr := current_setting('request.headers', true);
      IF v_hdr IS NOT NULL AND v_hdr <> '' THEN
        BEGIN v_ip := trim(split_part(coalesce((v_hdr::json) ->> 'x-forwarded-for', ''), ',', 1)); EXCEPTION WHEN others THEN v_ip := NULL; END;
        IF v_ip IS NOT NULL AND v_ip <> '' THEN
          v_hit := false;
          FOREACH v_entry IN ARRAY pol.ip_allow LOOP
            BEGIN
              IF v_ip::inet <<= (CASE WHEN position('/' IN v_entry) > 0 THEN v_entry ELSE v_entry || '/' || (CASE WHEN family(v_entry::inet) = 4 THEN 32 ELSE 128 END) END)::inet THEN
                v_hit := true; EXIT;
              END IF;
            EXCEPTION WHEN others THEN NULL;
            END;
          END LOOP;
          IF NOT v_hit THEN RETURN 'ip'; END IF;
        END IF;
      END IF;
    END IF;

    IF pol.work_hours_from IS NOT NULL AND pol.work_hours_to IS NOT NULL THEN
      BEGIN v_hour := extract(hour FROM now() AT TIME ZONE pol.timezone)::int; EXCEPTION WHEN others THEN v_hour := NULL; END;
      IF v_hour IS NOT NULL AND pol.work_hours_to > pol.work_hours_from
         AND v_hour NOT BETWEEN pol.work_hours_from AND pol.work_hours_to - 1 THEN
        RETURN 'hours';
      END IF;
    END IF;
  END IF;

  IF pol.mfa_enforced THEN
    v_tier_needs := (v_role = 'owner' AND 'super_admin' = ANY (pol.mfa_tiers))
      OR (v_role = 'admin' AND 'admin' = ANY (pol.mfa_tiers))
      OR EXISTS (SELECT 1 FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id
                 WHERE mr.tenant_id = p_tenant AND mr.user_id = (SELECT auth.uid())
                   AND (mr.valid_until IS NULL OR mr.valid_until > now())
                   AND (r.mfa_required OR r.tier = ANY (pol.mfa_tiers)));
    IF v_tier_needs AND coalesce((SELECT auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' THEN
      IF v_role = 'owner' AND NOT EXISTS (SELECT 1 FROM auth.mfa_factors WHERE user_id = (SELECT auth.uid()) AND status = 'verified') THEN
        RETURN NULL;   -- an owner who never enrolled is exempt, so the company cannot be locked out
      END IF;
      RETURN 'mfa';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION access.deny_message(p_tenant uuid, p_key text) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_why text := access.policy_block(p_tenant);
BEGIN
  RETURN CASE v_why
    WHEN 'ip' THEN 'Your company only allows sign-ins from approved network addresses (see Access)'
    WHEN 'hours' THEN 'Your company only allows work during set hours (see Access)'
    WHEN 'mfa' THEN 'Two-step sign-in is required: set it up or verify your code on the Security page'
    ELSE format('Your access does not include %s (see Access)', p_key)
  END;
END;
$$;

-- the gate: policy first (blocks everyone it applies to), then the roles and rules
CREATE OR REPLACE FUNCTION access.gate(p_tenant uuid, p_key text) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d jsonb; r jsonb; v_extra boolean := false;
BEGIN
  IF p_key IS NULL THEN RETURN 'base'; END IF;
  IF access.policy_block(p_tenant) IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM access.break_glass WHERE tenant_id = p_tenant AND user_id = (SELECT auth.uid()) AND closed_at IS NULL AND ends_at > now()) THEN
    RETURN 'deny';
  END IF;
  IF NOT access.has_layer(p_tenant, (SELECT auth.uid())) THEN RETURN 'base'; END IF;
  d := access.decide(p_tenant, (SELECT auth.uid()), p_key);
  IF d ->> 'why' = 'No rule gives this permission' THEN RETURN 'base'; END IF;
  IF NOT (d ->> 'allowed')::boolean THEN RETURN 'deny'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(d -> 'rules') LOOP
    IF r ->> 'effect' = 'allow' AND r ->> 'source' NOT LIKE 'base role:%' THEN v_extra := true; END IF;
  END LOOP;
  RETURN CASE WHEN v_extra THEN 'allow' ELSE 'base' END;
END;
$$;

-- the gates that raise the refusal now say why
CREATE OR REPLACE FUNCTION access.check(p_tenant uuid, p_manager boolean, p_base_ok boolean, p_message text)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_ctx text; v_key text; v_gate text := 'base';
BEGIN
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, p_manager);
  IF v_key IS NOT NULL AND access.base_role(p_tenant, auth.uid()) IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, v_key) USING ERRCODE = '42501';
  END IF;
  IF NOT coalesce(p_base_ok, false) AND v_gate <> 'allow' THEN
    RAISE EXCEPTION '%', p_message;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.require_member(p_tenant UUID) RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE member_role TEXT; v_ctx TEXT; v_key TEXT; v_gate TEXT := 'base';
BEGIN
  SELECT role INTO member_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF member_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, false);
  IF v_key IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN RAISE EXCEPTION '%', access.deny_message(p_tenant, v_key) USING ERRCODE = '42501'; END IF;
  IF member_role = 'viewer' AND v_gate <> 'allow' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.require_manager(p_tenant UUID) RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE member_role TEXT; v_ctx TEXT; v_key TEXT; v_gate TEXT := 'base';
BEGIN
  SELECT role INTO member_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF member_role IS NULL THEN RAISE EXCEPTION 'Only owners and admins can do that'; END IF;
  GET DIAGNOSTICS v_ctx = PG_CONTEXT;
  v_key := access.caller_key(v_ctx, true);
  IF v_key IS NOT NULL THEN v_gate := access.gate(p_tenant, v_key); END IF;
  IF v_gate = 'deny' THEN RAISE EXCEPTION '%', access.deny_message(p_tenant, v_key) USING ERRCODE = '42501'; END IF;
  IF member_role NOT IN ('owner', 'admin') AND v_gate <> 'allow' THEN RAISE EXCEPTION 'Only owners and admins can do that'; END IF;
  RETURN member_role;
END;
$$;

-- save_policy learns the enforce switch
CREATE OR REPLACE FUNCTION public.access_save_policy(p_tenant uuid, p jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me text := access.require_manager(p_tenant);
BEGIN
  IF ((p ? 'frozen') OR (p ? 'mfa_enforced')) AND v_me <> 'owner' THEN RAISE EXCEPTION 'Only owners can freeze access or turn on two-step enforcement'; END IF;
  INSERT INTO access.policy (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE access.policy SET
    mfa_tiers = CASE WHEN p ? 'mfa_tiers' THEN ARRAY(SELECT jsonb_array_elements_text(p -> 'mfa_tiers')) ELSE mfa_tiers END,
    mfa_enforced = coalesce((p ->> 'mfa_enforced')::boolean, mfa_enforced),
    work_hours_from = CASE WHEN p ? 'work_hours_from' THEN nullif(p ->> 'work_hours_from', '')::smallint ELSE work_hours_from END,
    work_hours_to = CASE WHEN p ? 'work_hours_to' THEN nullif(p ->> 'work_hours_to', '')::smallint ELSE work_hours_to END,
    timezone = coalesce(p ->> 'timezone', timezone),
    ip_allow = CASE WHEN p ? 'ip_allow' THEN ARRAY(SELECT jsonb_array_elements_text(p -> 'ip_allow')) ELSE ip_allow END,
    session_minutes = coalesce((p ->> 'session_minutes')::int, session_minutes),
    export_alert_per_hour = coalesce((p ->> 'export_alert_per_hour')::int, export_alert_per_hour),
    frozen = coalesce((p ->> 'frozen')::boolean, frozen),
    updated_by = auth.uid(), updated_at = now()
  WHERE tenant_id = p_tenant;
  PERFORM access.log(p_tenant, CASE WHEN coalesce((p ->> 'frozen')::boolean, false) THEN 'frozen' ELSE 'policy_saved' END, NULL, NULL, p);
END;
$$;

-- ------------------------------------------------------------------ own-records scope
CREATE OR REPLACE FUNCTION access.owned_only_tenants(p_key text) RETURNS SETOF uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.tenant_id FROM public.tenant_members m
  WHERE m.user_id = (SELECT auth.uid()) AND m.role NOT IN ('owner', 'admin')
    AND EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key))
    AND NOT EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key) AND g.scope <> 'own');
$$;

CREATE OR REPLACE FUNCTION access.apply_own_policies() RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; v_mod text; v_cols text; n int := 0;
BEGIN
  FOR r IN
    SELECT t.schemaname AS s, t.tablename AS tbl,
      (SELECT string_agg(format('%I = (SELECT auth.uid())', c2.column_name), ' OR ' ORDER BY c2.column_name)
         FROM information_schema.columns c2 WHERE c2.table_schema = t.schemaname AND c2.table_name = t.tablename
          AND c2.column_name IN ('owner_id', 'assigned_to', 'assignee_id') AND c2.data_type = 'uuid') AS owner_test
    FROM pg_tables t
    WHERE t.rowsecurity AND EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = t.schemaname AND p.tablename = t.tablename AND p.policyname = 'access_view')
  LOOP
    CONTINUE WHEN r.owner_test IS NULL;
    v_mod := CASE WHEN r.s IN ('hr', 'comp') AND r.tbl ~ '^(compensation|pay_|payslip|payroll)' THEN 'payroll'
                  ELSE access.module_of(r.s, r.tbl) END;
    CONTINUE WHEN v_mod IS NULL;
    EXECUTE format('DROP POLICY IF EXISTS access_own ON %I.%I', r.s, r.tbl);
    EXECUTE format('CREATE POLICY access_own ON %I.%I AS RESTRICTIVE FOR SELECT TO authenticated USING (tenant_id NOT IN (SELECT access.owned_only_tenants(%L)) OR %s)',
                   r.s, r.tbl, v_mod || '.view', r.owner_test);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

REVOKE ALL ON FUNCTION access.policy_block(uuid), access.deny_message(uuid, text), access.owned_only_tenants(text),
  access.apply_own_policies() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION access.owned_only_tenants(text) TO authenticated;

SELECT access.apply_own_policies();
