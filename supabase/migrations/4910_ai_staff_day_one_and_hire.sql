-- 4910: Day-one run and "Hire AI staff".
--   planning.run_staff(p_tenant, p_staff)   runs every switched-on duty of one AI staff member now,
--       instead of waiting for the 06:15 run, and keeps what it found (planning.ai_staff_runs).
--       The page calls it once per staff member, so no single call runs 100 agents.
--   planning.ai_staff_runs_list(p_tenant)  the last check of each staff member.
--   planning.set_staff_hired(p_tenant, p_staff, p_hired)  switches all of a staff member's duties
--       on or off in one go (managers), keeping each duty's auto-run and limit. Logged in
--       planning.ai_staff_hires and the agent audit trail.
-- Nothing here approves or sends anything: findings become proposals waiting for a person,
-- exactly as the daily run makes them (auto-pilot rules unchanged).

CREATE TABLE IF NOT EXISTS planning.ai_staff_runs (
  tenant_id uuid NOT NULL,
  staff     text NOT NULL REFERENCES planning.ai_staff(key),
  run_at    timestamptz NOT NULL DEFAULT now(),
  run_by    uuid,
  found     int NOT NULL DEFAULT 0,
  findings  jsonb NOT NULL DEFAULT '[]'::jsonb,
  failed    jsonb NOT NULL DEFAULT '[]'::jsonb,
  PRIMARY KEY (tenant_id, staff)
);
ALTER TABLE planning.ai_staff_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.ai_staff_runs FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS planning.ai_staff_hires (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id  uuid NOT NULL,
  staff      text NOT NULL REFERENCES planning.ai_staff(key),
  hired      boolean NOT NULL,
  changed_by uuid,
  changed_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ai_staff_hires_tenant ON planning.ai_staff_hires (tenant_id, staff, changed_at DESC);
ALTER TABLE planning.ai_staff_hires ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.ai_staff_hires FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.run_staff(p_tenant uuid, p_staff text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  f planning.ai_staff;
  last planning.ai_staff_runs;
  a record; r json; n int;
  v_found int := 0;
  v_findings jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
  v_off int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO f FROM planning.ai_staff WHERE key = p_staff;
  IF NOT FOUND THEN RAISE EXCEPTION 'AI staff member not found'; END IF;

  -- One check every two minutes per staff member is plenty; a double click returns the last result.
  SELECT * INTO last FROM planning.ai_staff_runs WHERE tenant_id = p_tenant AND staff = p_staff;
  IF FOUND AND last.run_at > now() - interval '2 minutes' THEN
    RETURN jsonb_build_object('staff', p_staff, 'title', f.title, 'found', last.found, 'findings', last.findings,
      'failed', last.failed, 'run_at', last.run_at, 'recent', true);
  END IF;

  FOR a IN
    SELECT s.agent, coalesce(g.name, initcap(replace(s.agent, '_', ' '))) AS name
    FROM planning.agent_staff s LEFT JOIN planning.agent_registry g ON g.key = s.agent
    WHERE s.staff = p_staff AND s.agent = ANY (planning.agent_keys(false))
    ORDER BY s.agent
  LOOP
    IF NOT (planning.agent_setting(p_tenant, a.agent)).enabled THEN v_off := v_off + 1; CONTINUE; END IF;
    BEGIN
      r := planning.run_agent(p_tenant, a.agent);
      n := coalesce((r->>'found')::int, 0);
      IF n > 0 THEN
        v_found := v_found + n;
        v_findings := v_findings || jsonb_build_object('agent', a.agent, 'name', a.name, 'found', n,
          'proposal', r->>'proposal',
          'title', (SELECT p.title FROM planning.agent_proposals p WHERE p.id = nullif(r->>'proposal', '')::uuid),
          'status', (SELECT p.status FROM planning.agent_proposals p WHERE p.id = nullif(r->>'proposal', '')::uuid));
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed || jsonb_build_object('agent', a.agent, 'name', a.name, 'why', left(SQLERRM, 200));
    END;
  END LOOP;

  INSERT INTO planning.ai_staff_runs (tenant_id, staff, run_at, run_by, found, findings, failed)
  VALUES (p_tenant, p_staff, now(), auth.uid(), v_found, v_findings, v_failed)
  ON CONFLICT (tenant_id, staff) DO UPDATE SET run_at = excluded.run_at, run_by = excluded.run_by,
    found = excluded.found, findings = excluded.findings, failed = excluded.failed;

  RETURN jsonb_build_object('staff', p_staff, 'title', f.title, 'found', v_found, 'findings', v_findings,
    'failed', v_failed, 'off', v_off, 'run_at', now(), 'recent', false);
END $$;

CREATE OR REPLACE FUNCTION planning.ai_staff_runs_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('staff', r.staff, 'run_at', r.run_at, 'found', r.found,
      'findings', r.findings, 'failed', jsonb_array_length(r.failed)) ORDER BY r.run_at DESC)
    FROM planning.ai_staff_runs r WHERE r.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION planning.set_staff_hired(p_tenant uuid, p_staff text, p_hired boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE f planning.ai_staff; a record; n int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO f FROM planning.ai_staff WHERE key = p_staff;
  IF NOT FOUND THEN RAISE EXCEPTION 'AI staff member not found'; END IF;
  IF p_hired IS NULL THEN RAISE EXCEPTION 'Choose hire or let go'; END IF;
  FOR a IN SELECT s.agent FROM planning.agent_staff s WHERE s.staff = p_staff AND s.agent = ANY (planning.agent_keys(true)) LOOP
    INSERT INTO planning.agent_settings (tenant_id, agent, enabled, auto_run, spend_limit, updated_by)
    VALUES (p_tenant, a.agent, p_hired, false, NULL, auth.uid())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET enabled = excluded.enabled,
      auto_run = CASE WHEN p_hired THEN planning.agent_settings.auto_run ELSE false END,
      updated_by = excluded.updated_by, updated_at = now();
    PERFORM planning.audit(p_tenant, NULL, a.agent, 'settings', jsonb_build_object('enabled', p_hired, 'by_staff', p_staff));
    n := n + 1;
  END LOOP;
  INSERT INTO planning.ai_staff_hires (tenant_id, staff, hired, changed_by) VALUES (p_tenant, p_staff, p_hired, auth.uid());
  RETURN jsonb_build_object('staff', p_staff, 'title', f.title, 'hired', p_hired, 'duties', n,
    'message', CASE WHEN p_hired THEN f.title || ' hired: ' || planning.n_of(n, 'duty', 'duties') || ' switched on'
      ELSE f.title || ' let go: ' || planning.n_of(n, 'duty', 'duties') || ' switched off' END);
END $$;

REVOKE ALL ON FUNCTION planning.run_staff(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.ai_staff_runs_list(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.set_staff_hired(uuid, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.run_staff(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.ai_staff_runs_list(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.set_staff_hired(uuid, text, boolean) TO authenticated;
