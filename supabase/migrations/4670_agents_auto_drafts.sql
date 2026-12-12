-- 4670: six draft-making agents join the auto pilot, each with an exact undo.
--
-- 4640 let 23 agents that only add to-dos act on their own (Northwind only).
-- These six make internal drafts that nobody outside the company sees:
--   budget_draft_next_year  a draft budget for next year
--   campaign_draft          an email campaign saved as a draft (nothing scheduled or sent)
--   cycle_count             open stock count sheets (nothing adjusted)
--   onboarding_tasks        onboarding steps for new employees
--   quote_to_proforma       draft proformas from accepted quotes (nothing sent)
--   rfq_draft               requests for quotes (nothing sent to suppliers)
--
-- Undo deletes exactly the records the run made (their ids are in the proposal's
-- result) and keeps any that someone has since used: sent, scheduled, counted,
-- quoted, paid against, put in a board pack, or marked done.
--
-- Left on approval on purpose:
--   job_schedule (books a technician's day), mfg_reschedule (moves production dates),
--   holiday_import (changes leave days, and the run doesn't record what it added),
--   bank_rule_suggest (rules post bank lines to the books),
--   social_reply_draft (assigns inbox messages; the run doesn't record which).

-- 1. ---------------------------------------------------------------------------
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
    'cert_expiry', 'policy_review_draft',
    -- 4670: hooks that make internal drafts; undone by planning.undo_auto_drafts
    'budget_draft_next_year', 'campaign_draft', 'cycle_count', 'onboarding_tasks', 'quote_to_proforma', 'rfq_draft'
  ]::text[];
$function$;

-- 2. ---------------------------------------------------------------------------
-- Deletes the drafts one auto run made. Returns {"removed": n, "kept": [{"what", "why"}]}.
-- Every record is matched by the id the run stored and by created_at = executed_at
-- (both are now() of the run's transaction), so nothing else can be touched.
CREATE OR REPLACE FUNCTION planning.undo_auto_drafts(p_tenant uuid, p planning.agent_proposals)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_removed int := 0;
  v_kept jsonb := '[]'::jsonb;
  v_id uuid;
  v_n int;
  x jsonb;
BEGIN
  IF p.agent = 'budget_draft_next_year' THEN
    v_id := nullif(p.result->>'budget_id', '')::uuid;
    IF v_id IS NOT NULL AND coalesce((p.result->>'saved')::boolean, false) THEN
      IF EXISTS (SELECT 1 FROM accounting.board_packs b WHERE b.budget_id = v_id) THEN
        v_kept := v_kept || jsonb_build_object('what', 'Draft ' || (p.result->>'year') || ' budget', 'why', 'used in a board pack');
      ELSE
        DELETE FROM accounting.budgets b WHERE b.id = v_id AND b.tenant_id = p_tenant AND b.created_at = p.executed_at;
        GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
      END IF;
    END IF;

  ELSIF p.agent = 'campaign_draft' THEN
    FOR x IN SELECT e FROM jsonb_array_elements(coalesce(p.result->'campaigns', '[]'::jsonb)) e LOOP
      v_id := (x->>'campaign_id')::uuid;
      IF EXISTS (SELECT 1 FROM marketing.campaigns c WHERE c.id = v_id AND c.tenant_id = p_tenant
                   AND (c.status <> 'draft' OR c.scheduled_at IS NOT NULL OR c.sent_at IS NOT NULL))
         OR EXISTS (SELECT 1 FROM marketing.sends s WHERE s.campaign_id = v_id)
         OR EXISTS (SELECT 1 FROM marketing.sms_messages s WHERE s.campaign_id = v_id)
         OR EXISTS (SELECT 1 FROM marketing.wa_messages s WHERE s.campaign_id = v_id)
         OR EXISTS (SELECT 1 FROM marketing.touches s WHERE s.campaign_id = v_id)
         OR EXISTS (SELECT 1 FROM marketing.ab_tests s WHERE s.campaign_id = v_id) THEN
        v_kept := v_kept || jsonb_build_object('what', 'Campaign ' || coalesce(x->>'name', ''), 'why', 'scheduled, tested or sent');
        CONTINUE;
      END IF;
      DELETE FROM marketing.campaigns c WHERE c.id = v_id AND c.tenant_id = p_tenant AND c.created_at = p.executed_at;
      GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
    END LOOP;

  ELSIF p.agent = 'cycle_count' THEN
    FOR x IN SELECT e FROM jsonb_array_elements(coalesce(p.result->'counts', '[]'::jsonb)) e LOOP
      v_id := (x->>'count_id')::uuid;
      IF EXISTS (SELECT 1 FROM inventory.counts c WHERE c.id = v_id AND c.status <> 'open')
         OR EXISTS (SELECT 1 FROM inventory.count_lines l WHERE l.count_id = v_id AND l.counted IS NOT NULL)
         OR EXISTS (SELECT 1 FROM inventory.count_entries e WHERE e.count_id = v_id)
         OR EXISTS (SELECT 1 FROM inventory.movements m WHERE m.count_id = v_id)
         OR EXISTS (SELECT 1 FROM procure.count_links k WHERE k.count_id = v_id)
         OR EXISTS (SELECT 1 FROM field.ai_photo_checks f WHERE f.count_id = v_id) THEN
        v_kept := v_kept || jsonb_build_object('what', 'Count sheet ' || coalesce(x->>'number', ''), 'why', 'counting has started');
        CONTINUE;
      END IF;
      DELETE FROM inventory.counts c WHERE c.id = v_id AND c.tenant_id = p_tenant AND c.created_at = p.executed_at;
      GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
    END LOOP;

  ELSIF p.agent = 'onboarding_tasks' THEN
    DELETE FROM hr.employee_tasks t
     WHERE t.tenant_id = p_tenant AND t.kind = 'onboarding' AND t.done_at IS NULL
       AND t.created_at = p.executed_at AND t.created_by IS NOT DISTINCT FROM p.decided_by
       AND t.employee_id IN (SELECT (e->>'employee_id')::uuid FROM jsonb_array_elements(coalesce(p.result->'people', '[]'::jsonb)) e);
    GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
    SELECT count(*) INTO v_n FROM hr.employee_tasks t
     WHERE t.tenant_id = p_tenant AND t.kind = 'onboarding' AND t.done_at IS NOT NULL
       AND t.created_at = p.executed_at AND t.created_by IS NOT DISTINCT FROM p.decided_by;
    IF v_n > 0 THEN
      v_kept := v_kept || jsonb_build_object('what', v_n || ' onboarding step' || CASE WHEN v_n = 1 THEN '' ELSE 's' END, 'why', 'already marked done');
    END IF;

  ELSIF p.agent = 'quote_to_proforma' THEN
    FOR x IN SELECT e FROM jsonb_array_elements(coalesce(p.result->'proformas', '[]'::jsonb)) e LOOP
      v_id := (x->>'proforma_id')::uuid;
      IF EXISTS (SELECT 1 FROM accounting.proformas f WHERE f.id = v_id AND (f.status <> 'draft' OR f.sent_at IS NOT NULL))
         OR EXISTS (SELECT 1 FROM accounting.proforma_advances a WHERE a.proforma_id = v_id) THEN
        v_kept := v_kept || jsonb_build_object('what', 'Proforma ' || coalesce(x->>'number', ''), 'why', 'sent, accepted or paid against');
        CONTINUE;
      END IF;
      DELETE FROM accounting.proformas f WHERE f.id = v_id AND f.tenant_id = p_tenant AND f.created_at = p.executed_at;
      GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
    END LOOP;

  ELSIF p.agent = 'rfq_draft' THEN
    FOR x IN SELECT e FROM jsonb_array_elements(coalesce(p.result->'rfqs', '[]'::jsonb)) e LOOP
      v_id := (x->>'rfq_id')::uuid;
      IF EXISTS (SELECT 1 FROM procure.rfqs r WHERE r.id = v_id AND r.status <> 'open')
         OR EXISTS (SELECT 1 FROM procure.quotes q WHERE q.rfq_id = v_id)
         OR EXISTS (SELECT 1 FROM procure.rfq_vendors v WHERE v.rfq_id = v_id AND v.portal_token IS NOT NULL) THEN
        v_kept := v_kept || jsonb_build_object('what', 'Request for quotes ' || coalesce(x->>'number', ''), 'why', 'shared with a supplier or quoted');
        CONTINUE;
      END IF;
      DELETE FROM procure.rfqs r WHERE r.id = v_id AND r.tenant_id = p_tenant AND r.created_at = p.executed_at;
      GET DIAGNOSTICS v_n = ROW_COUNT; v_removed := v_removed + v_n;
    END LOOP;
  END IF;

  RETURN jsonb_build_object('removed', v_removed, 'kept', v_kept);
END;
$function$;
REVOKE ALL ON FUNCTION planning.undo_auto_drafts(uuid, planning.agent_proposals) FROM PUBLIC, anon, authenticated;

-- 3. ---------------------------------------------------------------------------
-- Same as 4640, plus the drafts.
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
  v_drafts jsonb;
  v_out jsonb;
  v_msg text;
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

  v_drafts := planning.undo_auto_drafts(p_tenant, p);

  v_out := jsonb_build_object('undone_at', now(), 'undone_by', auth.uid(), 'tasks_removed', v_removed, 'tasks_kept_done', v_kept,
    'drafts_removed', (v_drafts->>'removed')::int, 'drafts_kept', v_drafts->'kept');
  UPDATE planning.agent_proposals SET result = coalesce(result, '{}'::jsonb) || v_out WHERE id = p_proposal;
  PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'undone', v_out);

  IF (v_drafts->>'removed')::int > 0 OR jsonb_array_length(v_drafts->'kept') > 0 THEN
    v_msg := (v_drafts->>'removed') || CASE WHEN p.agent = 'onboarding_tasks' THEN ' onboarding step' ELSE ' draft' END
      || CASE WHEN (v_drafts->>'removed')::int = 1 THEN ' removed' ELSE 's removed' END
      || coalesce('; kept: ' || (SELECT string_agg((k->>'what') || ' (' || (k->>'why') || ')', ', ')
                                 FROM jsonb_array_elements(v_drafts->'kept') k), '')
      || CASE WHEN v_removed > 0 THEN '; ' || v_removed || CASE WHEN v_removed = 1 THEN ' to-do removed' ELSE ' to-dos removed' END ELSE '' END;
  ELSE
    v_msg := v_removed || CASE WHEN v_removed = 1 THEN ' to-do removed' ELSE ' to-dos removed' END
      || CASE WHEN v_kept > 0 THEN '; ' || v_kept || ' already marked done were kept' ELSE '' END;
  END IF;
  RETURN v_out || jsonb_build_object('message', v_msg || '.');
END;
$function$;
REVOKE ALL ON FUNCTION planning.undo_auto_proposal(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.undo_auto_proposal(uuid, uuid) TO authenticated;

-- 4. ---------------------------------------------------------------------------
-- Fix for 4640: the read rule called accounting.is_member_of, which signed-in
-- users can't run, so the Agents page got "permission denied". Check membership directly.
DROP POLICY IF EXISTS member_read ON planning.auto_act_tenants;
CREATE POLICY member_read ON planning.auto_act_tenants FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = auto_act_tenants.tenant_id AND m.user_id = (SELECT auth.uid())));

-- 5. ---------------------------------------------------------------------------
-- Northwind: put the six on auto, as the owner, through the normal setters.
DO $$
DECLARE
  v_tenant uuid := '57ac5e69-0b2e-45da-98b1-fb99e77f1d74';
  v_owner uuid;
  a text;
BEGIN
  SELECT m.user_id INTO v_owner FROM public.tenant_members m
   WHERE m.tenant_id = v_tenant AND m.role = 'owner' ORDER BY m.user_id LIMIT 1;
  IF v_owner IS NULL THEN RAISE EXCEPTION 'Northwind has no owner'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  FOREACH a IN ARRAY ARRAY['budget_draft_next_year', 'campaign_draft', 'cycle_count', 'onboarding_tasks', 'quote_to_proforma', 'rfq_draft'] LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM brain.agent_policies bp WHERE bp.tenant_id = v_tenant AND bp.agent = a);
    IF NOT EXISTS (SELECT 1 FROM brain.agent_profiles pr WHERE pr.tenant_id = v_tenant AND pr.agent = a AND pr.owner_user IS NOT NULL) THEN
      PERFORM brain.save_agent_profile(v_tenant, a, NULL, v_owner, NULL);
    END IF;
    -- drafts only: nothing is sent or posted; at most 20 drafts per agent a day
    PERFORM brain.save_agent_policy(v_tenant, a, 'auto', 1e9, 20, NULL, false);
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
END $$;
