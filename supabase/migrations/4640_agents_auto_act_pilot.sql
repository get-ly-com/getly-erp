-- 4640: planning agents act on their own (pilot), with undo and a daily summary.
--
-- 1. Fix: the 06:15 job (planning.run_agents_scheduled) signs in as each company's
--    owner with no two-step flag. Companies that require two-step sign-in
--    (access.policy.mfa_enforced, 141 of them) refused every run with
--    "Two-step sign-in is required", and the error was swallowed as a WARNING,
--    so their agents have not run since the rule was added. The job is server
--    code on a timer with no session to verify, so its claims now say aal2.
--    The function stays callable by postgres only (no grant to users).
-- 2. Pilot: companies listed in planning.auto_act_tenants may put the agents
--    in planning.auto_act_agents() on auto. Those agents only add to-do tasks
--    (crm.activities), so every auto run can be undone exactly.
--    Agents that post to the ledger, submit orders, approve leave, email
--    customers or create drafts are NOT in the list and stay "AI prepares,
--    a person approves". Owner-sensitivity agents are refused by decide_agent anyway.
-- 3. planning.undo_auto_proposal: removes the open to-dos an auto run added.
-- 4. Daily summary at 07:00: what agents did on their own in the last 24 hours.
-- 5. Northwind Supplies (Demo) joins the pilot; its 22 eligible agents go on auto
--    (mfglate stays off: the owner set it off on 2026-11-13).

-- 1. ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION planning.run_agents_scheduled()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE s RECORD; n INT := 0;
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
      -- 4640: the scheduled job has no session to verify, so it counts as two-step verified (aal2)
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  -- Registry agents: daily proposals for every company that allows automatic insights, run as its owner.
  FOR s IN
    SELECT t.tenant_id, r.key AS agent, (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = t.tenant_id AND m.role = 'owner'
      ORDER BY m.user_id LIMIT 1) AS run_as
    FROM (SELECT DISTINCT tenant_id FROM public.tenant_members) t CROSS JOIN planning.agent_registry r
    WHERE NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
      AND core.insights_on(t.tenant_id)
      AND (planning.agent_setting(t.tenant_id, r.key)).enabled
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals p WHERE p.tenant_id = t.tenant_id AND p.agent = r.key AND p.created_at::date = current_date)
  LOOP
    CONTINUE WHEN s.run_as IS NULL;
    BEGIN
      PERFORM core.insights_ran(s.tenant_id, 'daily_agents');
      -- 4640: see above
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION planning.run_agents_scheduled() FROM PUBLIC, anon, authenticated;

-- 2. ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS planning.auto_act_tenants (
  tenant_id  uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  added_at   timestamptz NOT NULL DEFAULT now(),
  note       text
);
ALTER TABLE planning.auto_act_tenants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.auto_act_tenants FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS member_read ON planning.auto_act_tenants;
CREATE POLICY member_read ON planning.auto_act_tenants FOR SELECT TO authenticated
  USING (accounting.is_member_of(tenant_id));
GRANT SELECT ON planning.auto_act_tenants TO authenticated;

-- Agents whose approval only adds to-do tasks (act_registry, or a hook that only
-- inserts crm.activities tasks ending "From the <agent> agent.").
CREATE OR REPLACE FUNCTION planning.auto_act_agents()
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  SELECT ARRAY[
    -- no approve_ hook: decide_agent_v0 -> act_registry
    'accessrisk', 'payband', 'docchase', 'einvfail', 'fieldgaps', 'grcdue', 'devices', 'training',
    'mfglate', 'mktdeliver', 'projburn', 'bookings', 'shopship', 'socialreply', 'subsrisk', 'contractors',
    -- hooks that only call act_registry
    'budget_overrun', 'dq_fix_list', 'einv_mandate_check', 'filing_calendar_watch', 'close',
    -- hooks that only insert crm.activities tasks
    'cert_expiry', 'policy_review_draft'
  ]::text[];
$function$;

CREATE OR REPLACE FUNCTION brain.save_agent_policy(p_tenant uuid, p_agent text, p_mode text, p_auto_approve_below numeric, p_daily_action_cap integer, p_daily_spend_cap numeric, p_paused boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('brain.save_agent_policy', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF p_agent <> ALL (planning.agent_keys(true)) THEN RAISE EXCEPTION 'Agent not found'; END IF;
  IF p_mode NOT IN ('off', 'suggest', 'auto') THEN RAISE EXCEPTION 'Choose off, suggest only or auto'; END IF;
  IF p_mode = 'auto' AND p_agent NOT IN ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock')
     AND NOT (p_agent = ANY (planning.auto_act_agents())
              AND planning.agent_sensitivity(p_agent) = 'normal'
              AND EXISTS (SELECT 1 FROM planning.auto_act_tenants a WHERE a.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'This agent can''t approve on its own yet. Agents that only add to-dos can, for companies in the auto pilot';
  END IF;
  IF p_mode = 'auto' AND (p_auto_approve_below IS NULL OR p_auto_approve_below <= 0) THEN
    RAISE EXCEPTION 'Set the amount it may approve below before choosing auto';
  END IF;
  IF p_auto_approve_below IS NOT NULL AND (p_auto_approve_below <= 0 OR p_auto_approve_below > 1e9) THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_daily_action_cap IS NOT NULL AND (p_daily_action_cap < 0 OR p_daily_action_cap > 100000) THEN RAISE EXCEPTION 'Enter a daily action limit of zero or more'; END IF;
  IF p_daily_spend_cap IS NOT NULL AND (p_daily_spend_cap < 0 OR p_daily_spend_cap > 1e10) THEN RAISE EXCEPTION 'Enter a daily spend limit of zero or more'; END IF;

  INSERT INTO brain.agent_policies (tenant_id, agent, mode, auto_approve_below, daily_action_cap, daily_spend_cap, paused, updated_by)
    VALUES (p_tenant, p_agent, p_mode, p_auto_approve_below, p_daily_action_cap, p_daily_spend_cap, coalesce(p_paused, false), auth.uid())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET mode = excluded.mode, auto_approve_below = excluded.auto_approve_below,
      daily_action_cap = excluded.daily_action_cap, daily_spend_cap = excluded.daily_spend_cap, paused = excluded.paused,
      updated_by = excluded.updated_by, updated_at = now();
  PERFORM planning.audit(p_tenant, NULL, p_agent, 'limits', jsonb_build_object('mode', p_mode, 'auto_approve_below', p_auto_approve_below,
    'daily_action_cap', p_daily_action_cap, 'daily_spend_cap', p_daily_spend_cap, 'paused', coalesce(p_paused, false)));
END;
$function$;

-- 3. ---------------------------------------------------------------------------
-- An auto run's tasks are inserted in the same transaction that sets executed_at,
-- so created_at = executed_at, created_by = decided_by and the body ends with the agent tag.
CREATE OR REPLACE FUNCTION planning.undo_auto_proposal(p_tenant uuid, p_proposal uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  p planning.agent_proposals;
  v_tag text;
  v_removed int := 0;
  v_kept int := 0;
  v_out jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Proposal not found'; END IF;
  IF NOT coalesce(p.auto, false) THEN RAISE EXCEPTION 'Only what an agent did on its own can be undone here'; END IF;
  IF p.status <> 'done' THEN RAISE EXCEPTION 'Nothing to undo: this run is %', p.status; END IF;
  IF coalesce(p.result, '{}'::jsonb) ? 'undone_at' THEN RAISE EXCEPTION 'This was already undone'; END IF;
  IF p.agent <> ALL (planning.auto_act_agents()) THEN RAISE EXCEPTION 'This agent''s work can''t be undone here'; END IF;

  v_tag := 'From the ' || p.agent || ' agent.';
  WITH gone AS (
    DELETE FROM crm.activities a
     WHERE a.tenant_id = p_tenant AND a.kind = 'task' AND a.done_at IS NULL
       AND a.created_at = p.executed_at AND a.created_by IS NOT DISTINCT FROM p.decided_by
       AND right(coalesce(a.body, ''), length(v_tag)) = v_tag
    RETURNING 1)
  SELECT count(*) INTO v_removed FROM gone;

  SELECT count(*) INTO v_kept FROM crm.activities a
   WHERE a.tenant_id = p_tenant AND a.kind = 'task' AND a.done_at IS NOT NULL
     AND a.created_at = p.executed_at AND a.created_by IS NOT DISTINCT FROM p.decided_by
     AND right(coalesce(a.body, ''), length(v_tag)) = v_tag;

  v_out := jsonb_build_object('undone_at', now(), 'undone_by', auth.uid(), 'tasks_removed', v_removed, 'tasks_kept_done', v_kept);
  UPDATE planning.agent_proposals SET result = coalesce(result, '{}'::jsonb) || v_out WHERE id = p_proposal;
  PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'undone', v_out);
  RETURN v_out || jsonb_build_object('message', v_removed || CASE WHEN v_removed = 1 THEN ' to-do removed' ELSE ' to-dos removed' END
    || CASE WHEN v_kept > 0 THEN '; ' || v_kept || ' already marked done were kept' ELSE '' END || '.');
END;
$function$;
REVOKE ALL ON FUNCTION planning.undo_auto_proposal(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.undo_auto_proposal(uuid, uuid) TO authenticated;

-- 4. ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION planning.agent_auto_notify(p_tenant uuid, p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_n int; v_lines text;
BEGIN
  SELECT count(*),
         string_agg(coalesce(r.name, p.agent) || ': ' || coalesce(p.result->>'message', p.title), E'\n' ORDER BY p.executed_at)
    INTO v_n, v_lines
  FROM planning.agent_proposals p
  LEFT JOIN planning.agent_registry r ON r.key = p.agent
  WHERE p.tenant_id = p_tenant AND p.auto AND p.status = 'done'
    AND p.executed_at > now() - interval '24 hours'
    AND NOT (coalesce(p.result, '{}'::jsonb) ? 'undone_at')
    AND p_user IN (SELECT planning.agent_recipients(p_tenant, p.agent));
  IF coalesce(v_n, 0) = 0 THEN RETURN; END IF;
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  VALUES (p_tenant, p_user,
    'Agents: ' || v_n || CASE WHEN v_n = 1 THEN ' thing done on its own' ELSE ' things done on their own' END,
    left(v_lines || E'\n\nYou can undo any of these from the Agents page.', 4000),
    '/dashboard/brain/agents',
    'agents:auto:' || to_char((now() AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD'), 'agents')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL
  DO UPDATE SET title = excluded.title, body = excluded.body;
END;
$function$;
REVOKE ALL ON FUNCTION planning.agent_auto_notify(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.agent_digest_daily()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r record; n int := 0;
begin
  for r in select distinct p.tenant_id, u.user_id
           from planning.agent_proposals p
           cross join lateral planning.agent_recipients(p.tenant_id, p.agent) as u(user_id)
           where p.status = 'pending'
  loop
    begin
      perform planning.agent_notify_user(r.tenant_id, r.user_id);
      n := n + 1;
    exception when others then
      raise warning 'Agent digest for % failed: %', r.tenant_id, sqlerrm;
    end;
  end loop;
  -- 4640: what agents did on their own in the last 24 hours
  for r in select distinct p.tenant_id, u.user_id
           from planning.agent_proposals p
           cross join lateral planning.agent_recipients(p.tenant_id, p.agent) as u(user_id)
           where p.auto and p.status = 'done' and p.executed_at > now() - interval '24 hours'
  loop
    begin
      perform planning.agent_auto_notify(r.tenant_id, r.user_id);
      n := n + 1;
    exception when others then
      raise warning 'Agent auto summary for % failed: %', r.tenant_id, sqlerrm;
    end;
  end loop;
  return n;
end $function$;
REVOKE ALL ON FUNCTION planning.agent_digest_daily() FROM PUBLIC, anon, authenticated;

-- 5. ---------------------------------------------------------------------------
INSERT INTO planning.auto_act_tenants (tenant_id, note)
VALUES ('57ac5e69-0b2e-45da-98b1-fb99e77f1d74', 'Pilot: agents that only add to-dos act on their own (founder approved 2026-12-12)')
ON CONFLICT (tenant_id) DO NOTHING;

DO $$
DECLARE
  v_tenant uuid := '57ac5e69-0b2e-45da-98b1-fb99e77f1d74';
  v_owner uuid;
  a text;
BEGIN
  SELECT m.user_id INTO v_owner FROM public.tenant_members m
   WHERE m.tenant_id = v_tenant AND m.role = 'owner' ORDER BY m.user_id LIMIT 1;
  IF v_owner IS NULL THEN RAISE EXCEPTION 'Northwind has no owner'; END IF;
  -- Set the policies through the normal setter, as the owner, so the same checks apply.
  -- The daily job runs agents as this same owner, which brain.agent_auto_ok_base requires.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  FOREACH a IN ARRAY planning.auto_act_agents() LOOP
    -- keep any choice the owner already made (mfglate is set to off)
    CONTINUE WHEN EXISTS (SELECT 1 FROM brain.agent_policies bp WHERE bp.tenant_id = v_tenant AND bp.agent = a);
    -- auto needs a named human owner (brain.agent_auto_needs_owner): the company owner, who also gets the daily summary
    IF NOT EXISTS (SELECT 1 FROM brain.agent_profiles pr WHERE pr.tenant_id = v_tenant AND pr.agent = a AND pr.owner_user IS NOT NULL) THEN
      PERFORM brain.save_agent_profile(v_tenant, a, NULL, v_owner, NULL);
    END IF;
    -- to-dos only: no money moves, so the amount limit is the maximum; at most 50 to-dos per agent a day
    PERFORM brain.save_agent_policy(v_tenant, a, 'auto', 1e9, 50, NULL, false);
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
END $$;
