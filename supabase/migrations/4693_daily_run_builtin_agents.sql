-- 4693: the daily agent run now includes the 21 built-in agents.
--
-- Until now planning.run_agents_scheduled() ran, for every company with insights on, only the
-- agents in planning.agent_registry. The 21 built-in agents (payment reminders, reorders, bank
-- matching, ticket triage, supplier bills, expenses, payroll check, credit check, stock moves,
-- supplier chasing, contract renewals, cold quotes, seasonal buying, late shipments, win-back,
-- margin leaks, risky bills, payments at risk, markdowns, payroll readiness, cash shortfall) ran
-- only when someone pressed Run, or for 6 of them when set to auto. Their suggestions went stale:
-- Northwind still showed 14 from 28 November.
--
-- The second loop now walks planning.agent_keys(false) (registry plus built-in, without the
-- Finance-centre cash agent). Each run replaces that agent's older pending suggestion, so stale
-- ones are cleared. Nothing is approved here: built-in agents only approve themselves through
-- run_agent's own auto-run check, which is unchanged. Everything else is identical to 4660.

CREATE OR REPLACE FUNCTION planning.run_agents_scheduled()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE s RECORD; n INT := 0; v_failed INT := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR s IN
    SELECT DISTINCT ON (q.tenant_id, q.agent) q.tenant_id, q.agent, q.run_as FROM (
      SELECT st.tenant_id, st.agent, st.updated_by AS run_as, 2 AS pick
        FROM planning.agent_settings st
        WHERE st.enabled AND st.auto_run AND NOT EXISTS (SELECT 1 FROM brain.agent_policies bp WHERE bp.tenant_id = st.tenant_id AND bp.agent = st.agent)
      UNION ALL
      SELECT bp.tenant_id, bp.agent, bp.updated_by, 1
        FROM brain.agent_policies bp
        WHERE bp.mode = 'auto' AND NOT bp.paused
          AND (planning.agent_setting(bp.tenant_id, bp.agent)).enabled
    ) q
    WHERE q.agent IN ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock') AND q.run_as IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(q.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = q.tenant_id AND m.user_id = q.run_as AND m.role IN ('owner', 'admin'))
    ORDER BY q.tenant_id, q.agent, q.pick
  LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  FOR s IN
    SELECT t.tenant_id, r.key AS agent, (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = t.tenant_id AND m.role = 'owner'
      ORDER BY m.user_id LIMIT 1) AS run_as
    FROM (SELECT DISTINCT tenant_id FROM public.tenant_members) t
    CROSS JOIN (SELECT DISTINCT k AS key FROM unnest(planning.agent_keys(false)) k) r
    WHERE NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
      AND core.insights_on(t.tenant_id)
      AND (planning.agent_setting(t.tenant_id, r.key)).enabled
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals p WHERE p.tenant_id = t.tenant_id AND p.agent = r.key AND p.created_at::date = current_date)
  LOOP
    CONTINUE WHEN s.run_as IS NULL;
    BEGIN
      PERFORM core.insights_ran(s.tenant_id, 'daily_agents');
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM platform.note_job_run('planning-agents-daily', n, v_failed, v_errors);
  RETURN n;
END;
$function$;
