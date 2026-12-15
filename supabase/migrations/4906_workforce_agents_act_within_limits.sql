-- 4906: "Done, not reminded". Three of the 4905 agents finish the job themselves
-- when it is inside a limit the company's owner switched on. Anything outside the
-- limit, or that fails a check, still becomes a to-do for the person who must act.
--
--   timesheet_approve  approves submitted hours: not your own, project still inside
--                      its budget hours, group at most <below> hours (if set)
--   purchase_request   approves requests under <below> (base currency), not your own
--   travel_spend       approves trips under <below> in the base currency with no
--                      travel-policy flags, not your own; spend requests stay human
--                      (approving them can change live card limits)
--
-- Off for every company until an owner turns it on (planning.save_act_limit).
-- The other four 4905 agents (contracts, RFIs and change orders, leads, chats) stay
-- to-do only: they involve judgement, money or messages to outsiders.
-- Each action goes through the module's own decide function as the approver, so
-- every role, separation-of-duties and status rule of that module still applies.

CREATE TABLE IF NOT EXISTS planning.act_limits (
  tenant_id  uuid NOT NULL,
  agent      text NOT NULL CHECK (agent IN ('timesheet_approve', 'purchase_request', 'travel_spend')),
  enabled    boolean NOT NULL DEFAULT false,
  below      numeric CHECK (below IS NULL OR (below > 0 AND below < 1e9)),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, agent)
);
ALTER TABLE planning.act_limits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.act_limits FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.act_limit(p_tenant uuid, p_agent text)
RETURNS planning.act_limits LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce((SELECT l FROM planning.act_limits l WHERE l.tenant_id = p_tenant AND l.agent = p_agent),
                  ROW(p_tenant, p_agent, false, NULL, NULL, now())::planning.act_limits);
$$;

-- Owners switch it on or off; every change is audited.
CREATE OR REPLACE FUNCTION planning.save_act_limit(p_tenant uuid, p_agent text, p_enabled boolean, p_below numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF accounting.require_manager(p_tenant) <> 'owner' THEN
    RAISE EXCEPTION 'Only an owner can let an agent finish work on its own' USING errcode = '42501';
  END IF;
  IF p_agent NOT IN ('timesheet_approve', 'purchase_request', 'travel_spend') THEN
    RAISE EXCEPTION 'This agent can only prepare to-dos';
  END IF;
  IF p_below IS NOT NULL AND (p_below <= 0 OR p_below >= 1e9) THEN RAISE EXCEPTION 'Enter a limit above zero'; END IF;
  IF coalesce(p_enabled, false) AND p_below IS NULL AND p_agent <> 'timesheet_approve' THEN
    RAISE EXCEPTION 'Set the amount it may approve below';
  END IF;
  INSERT INTO planning.act_limits (tenant_id, agent, enabled, below, updated_by)
  VALUES (p_tenant, p_agent, coalesce(p_enabled, false), p_below, auth.uid())
  ON CONFLICT (tenant_id, agent) DO UPDATE SET enabled = excluded.enabled, below = excluded.below,
    updated_by = excluded.updated_by, updated_at = now();
  PERFORM planning.audit(p_tenant, NULL, p_agent, 'limits',
    jsonb_build_object('act_on_its_own', coalesce(p_enabled, false), 'below', p_below));
  RETURN jsonb_build_object('agent', p_agent, 'enabled', coalesce(p_enabled, false), 'below', p_below);
END $$;

CREATE OR REPLACE FUNCTION planning.act_limits_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT jsonb_agg(jsonb_build_object('agent', a, 'enabled', (planning.act_limit(p_tenant, a)).enabled,
            'below', (planning.act_limit(p_tenant, a)).below,
            'unit', CASE WHEN a = 'timesheet_approve' THEN 'hours' ELSE accounting.base_currency(p_tenant) END))
          FROM unnest(ARRAY['timesheet_approve', 'purchase_request', 'travel_spend']) a);
END $$;

-- To-dos for whatever is left: act_assigned gains a list of keys already done.
DROP FUNCTION IF EXISTS planning.act_assigned(uuid, uuid, text);
CREATE OR REPLACE FUNCTION planning.act_assigned(p_tenant uuid, p_proposal uuid, p_agent text, p_done text[] DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p planning.agent_proposals;
  it jsonb; subj text; who uuid;
  made int := 0; open_already int := 0; mine int := 0;
BEGIN
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant;
  IF NOT FOUND OR p.agent <> p_agent THEN RAISE EXCEPTION 'Proposal not found'; END IF;
  FOR it IN SELECT x FROM jsonb_array_elements(p.items) x
            WHERE NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}') || coalesce(p_done, '{}'))) LOOP
    subj := left(coalesce(nullif(btrim(it->>'task'), ''), it->>'title', 'Follow up'), 200);
    IF EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.kind = 'task'
                 AND a.done_at IS NULL AND a.subject = subj) THEN
      open_already := open_already + 1; CONTINUE;
    END IF;
    who := (SELECT m.user_id FROM public.tenant_members m
             WHERE m.tenant_id = p_tenant AND m.user_id = nullif(it->>'owner_id', '')::uuid);
    IF who IS NULL THEN who := auth.uid(); ELSE mine := mine + 1; END IF;
    INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, lead_id, owner_id, created_by)
    VALUES (p_tenant, 'task', subj,
      coalesce(it->>'why', '') || CASE WHEN it->>'link' IS NOT NULL THEN chr(10) || 'Open: ' || (it->>'link') ELSE '' END
        || chr(10) || 'From the ' || p_agent || ' agent.',   -- undo_auto_proposal matches this tail
      current_date + coalesce((it->>'due_in_days')::int, 0),
      (SELECT l.id FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.id = nullif(it->>'lead_id', '')::uuid),
      who, auth.uid());
    made := made + 1;
  END LOOP;
  RETURN jsonb_build_object('tasks', made, 'assigned_to_owner', mine, 'already_open', open_already,
    'message', planning.n_of(made, 'to-do', 'to-dos') || ' added'
      || CASE WHEN mine > 0 THEN ', ' || mine || ' given to the person who has to act' ELSE '' END
      || CASE WHEN open_already > 0 THEN '; ' || open_already || ' were already on a to-do list' ELSE '' END || '.');
END $$;

-- Timesheets: approve inside the project's budget hours --------------------------
CREATE OR REPLACE FUNCTION planning.act_timesheet_approve(p_tenant uuid, p_proposal uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  lim planning.act_limits := planning.act_limit(p_tenant, 'timesheet_approve');
  p planning.agent_proposals; it jsonb; ids uuid[]; hrs numeric; pr projects.projects; used numeric;
  done text[] := '{}'; did jsonb := '[]'::jsonb; held jsonb := '[]'::jsonb;
BEGIN
  IF NOT lim.enabled THEN RETURN jsonb_build_object('done', '[]'::jsonb, 'did', did, 'held', held); END IF;
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant;
  FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}'))) LOOP
    SELECT * INTO pr FROM projects.projects WHERE tenant_id = p_tenant AND id = split_part(it->>'key', ':', 2)::uuid;
    SELECT array_agg(t.id), sum(t.hours) INTO ids, hrs FROM projects.time_entries t
      WHERE t.tenant_id = p_tenant AND t.project_id = pr.id AND t.user_id = split_part(it->>'key', ':', 3)::uuid
        AND t.status = 'submitted';
    IF ids IS NULL THEN CONTINUE; END IF;
    IF split_part(it->>'key', ':', 3)::uuid = auth.uid() THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', 'your own time'); CONTINUE;
    END IF;
    IF lim.below IS NOT NULL AND hrs > lim.below THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', hrs || ' h is over your ' || lim.below || ' h limit'); CONTINUE;
    END IF;
    SELECT coalesce(sum(t.hours), 0) INTO used FROM projects.time_entries t
      WHERE t.tenant_id = p_tenant AND t.project_id = pr.id AND t.status = 'approved';
    IF pr.budget_hours IS NOT NULL AND used + hrs > pr.budget_hours THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', 'it would take ' || pr.name || ' over its ' || pr.budget_hours || ' budget hours'); CONTINUE;
    END IF;
    BEGIN
      PERFORM projects.decide_time(p_tenant, ids, 'approved', 'Approved by the timesheet agent inside your limits');
      done := done || (it->>'key');
      did := did || jsonb_build_object('key', it->>'key', 'what', 'Approved ' || hrs || ' h: ' || (it->>'title'));
    EXCEPTION WHEN OTHERS THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('done', to_jsonb(done), 'did', did, 'held', held);
END $$;

-- Purchase requests: approve under the limit ------------------------------------
CREATE OR REPLACE FUNCTION planning.act_purchase_request(p_tenant uuid, p_proposal uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  lim planning.act_limits := planning.act_limit(p_tenant, 'purchase_request');
  p planning.agent_proposals; it jsonb; r procure.requests;
  done text[] := '{}'; did jsonb := '[]'::jsonb; held jsonb := '[]'::jsonb;
BEGIN
  IF NOT lim.enabled OR lim.below IS NULL THEN RETURN jsonb_build_object('done', '[]'::jsonb, 'did', did, 'held', held); END IF;
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant;
  FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}'))) LOOP
    SELECT * INTO r FROM procure.requests WHERE tenant_id = p_tenant AND id = split_part(it->>'key', ':', 2)::uuid;
    IF NOT FOUND OR r.status <> 'pending' THEN CONTINUE; END IF;
    IF r.requested_by = auth.uid() THEN held := held || jsonb_build_object('key', it->>'key', 'why', 'your own request'); CONTINUE; END IF;
    IF r.po_id IS NOT NULL THEN held := held || jsonb_build_object('key', it->>'key', 'why', 'it already has a purchase order'); CONTINUE; END IF;
    IF coalesce(r.total, 0) <= 0 OR r.total >= lim.below THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', CASE WHEN coalesce(r.total, 0) <= 0 THEN 'no total on it'
        ELSE 'over your ' || lim.below || ' limit' END); CONTINUE;
    END IF;
    BEGIN
      PERFORM procure.decide_request(p_tenant, r.id, true, NULL);
      done := done || (it->>'key');
      did := did || jsonb_build_object('key', it->>'key', 'what', 'Approved PR-' || r.number || ' (' || r.total || ')');
    EXCEPTION WHEN OTHERS THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('done', to_jsonb(done), 'did', did, 'held', held);
END $$;

-- Trips: approve under the limit, in policy; spend requests always to a person ---
CREATE OR REPLACE FUNCTION planning.act_travel_spend(p_tenant uuid, p_proposal uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  lim planning.act_limits := planning.act_limit(p_tenant, 'travel_spend');
  base text := accounting.base_currency(p_tenant);
  p planning.agent_proposals; it jsonb; t revenue.trips;
  done text[] := '{}'; did jsonb := '[]'::jsonb; held jsonb := '[]'::jsonb;
BEGIN
  IF NOT lim.enabled OR lim.below IS NULL THEN RETURN jsonb_build_object('done', '[]'::jsonb, 'did', did, 'held', held); END IF;
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant;
  FOR it IN SELECT x FROM jsonb_array_elements(p.items) x
            WHERE (x->>'key') LIKE 'trip:%' AND NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}'))) LOOP
    SELECT * INTO t FROM revenue.trips WHERE tenant_id = p_tenant AND id = split_part(it->>'key', ':', 2)::uuid;
    IF NOT FOUND OR t.status <> 'submitted' THEN CONTINUE; END IF;
    IF EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = t.employee_id AND e.user_id = auth.uid()) THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', 'your own trip'); CONTINUE;
    END IF;
    IF jsonb_typeof(t.policy_flags) = 'array' AND jsonb_array_length(t.policy_flags) > 0 THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', 'outside the travel policy'); CONTINUE;
    END IF;
    IF coalesce(nullif(t.currency, ''), base) <> base OR coalesce(t.est_total, 0) <= 0 OR t.est_total >= lim.below THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', CASE WHEN coalesce(nullif(t.currency, ''), base) <> base
        THEN 'priced in ' || t.currency ELSE 'over your ' || lim.below || ' limit' END); CONTINUE;
    END IF;
    BEGIN
      PERFORM revenue.trip_action(p_tenant, t.id, 'approve', jsonb_build_object('note', 'Approved by the travel agent inside your limits'));
      done := done || (it->>'key');
      did := did || jsonb_build_object('key', it->>'key', 'what', 'Approved trip ' || t.number || ' (' || t.est_total || ' ' || base || ')');
    EXCEPTION WHEN OTHERS THEN
      held := held || jsonb_build_object('key', it->>'key', 'why', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('done', to_jsonb(done), 'did', did, 'held', held);
END $$;

-- Approve hooks for the three: act first, then to-dos for the rest ---------------
DO $do$
DECLARE k text;
BEGIN
  FOREACH k IN ARRAY ARRAY['timesheet_approve', 'purchase_request', 'travel_spend'] LOOP
    EXECUTE format($f$CREATE OR REPLACE FUNCTION planning.%I(p_tenant uuid, p_proposal uuid)
      RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $b$
      DECLARE a jsonb; t jsonb; n int;
      BEGIN
        a := planning.%I(p_tenant, p_proposal);
        t := planning.act_assigned(p_tenant, p_proposal, %L,
               ARRAY(SELECT jsonb_array_elements_text(a->'done')));
        n := jsonb_array_length(a->'done');
        RETURN t || jsonb_build_object('done_by_agent', n, 'did', a->'did', 'held', a->'held',
          'message', CASE WHEN n > 0 THEN planning.n_of(n, 'item', 'items') || ' finished by the agent inside your limits; ' ELSE '' END
            || (t->>'message'));
      END $b$$f$, 'approve_' || k, 'act_' || k, k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid, uuid) FROM PUBLIC, anon, authenticated', 'approve_' || k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid, uuid) FROM PUBLIC, anon, authenticated', 'act_' || k);
  END LOOP;
END $do$;

REVOKE ALL ON FUNCTION planning.act_assigned(uuid, uuid, text, text[]) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.act_limit(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.save_act_limit(uuid, text, boolean, numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.act_limits_list(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.save_act_limit(uuid, text, boolean, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.act_limits_list(uuid) TO authenticated;

-- Undo for auto-pilot: put back what an agent approved on its own, unless a person
-- has moved it on since (invoiced, ordered, booked or decided again).
CREATE OR REPLACE FUNCTION planning.undo_auto_acts(p_tenant uuid, p planning.agent_proposals, p_drafts jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; k text; n int; back int := 0; kept jsonb := '[]'::jsonb;
BEGIN
  IF p.agent NOT IN ('timesheet_approve', 'purchase_request', 'travel_spend') THEN RETURN p_drafts; END IF;
  FOR d IN SELECT x FROM jsonb_array_elements(coalesce(p.result->'did', '[]'::jsonb)) x LOOP
    k := d->>'key';
    IF k LIKE 'ts:%' THEN
      UPDATE projects.time_entries t SET status = 'submitted', decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
       WHERE t.tenant_id = p_tenant AND t.project_id = split_part(k, ':', 2)::uuid AND t.user_id = split_part(k, ':', 3)::uuid
         AND t.status = 'approved' AND t.invoice_id IS NULL AND t.decided_by IS NOT DISTINCT FROM p.decided_by
         AND t.decided_at::timestamptz = p.executed_at;
    ELSIF k LIKE 'pr:%' THEN
      UPDATE procure.requests r SET status = 'pending', decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
       WHERE r.tenant_id = p_tenant AND r.id = split_part(k, ':', 2)::uuid AND r.status = 'approved' AND r.po_id IS NULL
         AND r.decided_at = p.executed_at;
    ELSIF k LIKE 'trip:%' THEN
      UPDATE revenue.trips t SET status = 'submitted', decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
       WHERE t.tenant_id = p_tenant AND t.id = split_part(k, ':', 2)::uuid AND t.status = 'approved' AND t.decided_at = p.executed_at;
    ELSE CONTINUE;
    END IF;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n > 0 THEN back := back + 1;
    ELSE kept := kept || jsonb_build_object('what', d->>'what', 'why', 'moved on since');
    END IF;
  END LOOP;
  RETURN jsonb_build_object('removed', coalesce((p_drafts->>'removed')::int, 0) + back,
    'kept', coalesce(p_drafts->'kept', '[]'::jsonb) || kept, 'approvals_put_back', back);
END $$;
REVOKE ALL ON FUNCTION planning.undo_auto_acts(uuid, planning.agent_proposals, jsonb) FROM PUBLIC, anon, authenticated;

DO $do$
DECLARE def text := pg_get_functiondef('planning.undo_auto_proposal(uuid,uuid)'::regprocedure);
        anchor text := 'v_drafts := planning.undo_auto_drafts(p_tenant, p);';
BEGIN
  IF position('undo_auto_acts' IN def) > 0 THEN RETURN; END IF;
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION 'undo_auto_proposal anchor not found exactly once';
  END IF;
  EXECUTE replace(def, anchor, anchor || ' v_drafts := planning.undo_auto_acts(p_tenant, p, v_drafts);');
END $do$;

-- Undo message says "approvals" for these three, not "drafts".
DO $do$
DECLARE def text := pg_get_functiondef('planning.undo_auto_proposal(uuid,uuid)'::regprocedure);
        anchor text := $a$CASE WHEN p.agent = 'onboarding_tasks' THEN ' onboarding step' ELSE ' draft' END$a$;
BEGIN
  IF position('timesheet_approve' IN def) > 0 THEN RETURN; END IF;
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION 'undo_auto_proposal message anchor not found exactly once';
  END IF;
  EXECUTE replace(def, anchor, $a$CASE WHEN p.agent = 'onboarding_tasks' THEN ' onboarding step' WHEN p.agent IN ('timesheet_approve', 'purchase_request', 'travel_spend') THEN ' approval' ELSE ' draft' END$a$);
END $do$;
