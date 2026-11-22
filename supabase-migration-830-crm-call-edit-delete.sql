-- 830: Edit and delete a logged CRM call (801), keeping its timeline entry and follow-up task in step.
-- Edit: updates the call and its 'call' activity (re-creating it if it was removed). The follow-up task is
-- moved/updated while still open, removed if the follow-up date is cleared, or added if a new date is set.
-- A follow-up that is already done is never changed. Delete: removes the call, its timeline entry and the
-- follow-up task only if still open. Same access as logging (viewers cannot). Additive only.

CREATE OR REPLACE FUNCTION crm.call_subject(p_dir TEXT, p_out TEXT, p_name TEXT, p_secs INT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (CASE p_dir WHEN 'incoming' THEN 'Call from ' ELSE 'Call to ' END) || coalesce(p_name, 'unknown') || ' – '
    || (CASE p_out WHEN 'connected' THEN 'talked' WHEN 'voicemail' THEN 'left a voicemail' WHEN 'no_answer' THEN 'no answer'
        WHEN 'busy' THEN 'line busy' ELSE 'wrong number' END)
    || (CASE WHEN p_secs > 0 THEN ' (' || greatest(1, round(p_secs / 60.0))::int || ' min)' ELSE '' END);
$$;

CREATE OR REPLACE FUNCTION crm.update_call(p_tenant UUID, p_id UUID, p_call JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c crm.calls; v_contact UUID := nullif(p_call ->> 'contact_id', '')::uuid; v_company UUID := nullif(p_call ->> 'company_id', '')::uuid;
  v_dir TEXT := coalesce(nullif(p_call ->> 'direction', ''), 'outgoing'); v_out TEXT := coalesce(nullif(p_call ->> 'outcome', ''), 'connected');
  v_secs INT := coalesce(nullif(p_call ->> 'duration_seconds', '')::int, 0);
  v_at TIMESTAMPTZ := coalesce(nullif(p_call ->> 'called_at', '')::timestamptz, now());
  v_follow DATE := nullif(p_call ->> 'follow_up_on', '')::date;
  v_notes TEXT := left(nullif(btrim(p_call ->> 'notes'), ''), 5000); v_phone TEXT := left(nullif(btrim(p_call ->> 'phone'), ''), 40);
  v_name TEXT; v_subject TEXT; v_act UUID; v_task UUID; v_task_done BOOLEAN;
BEGIN
  PERFORM crm.calls_require(p_tenant, true);
  SELECT * INTO c FROM crm.calls WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That call was not found'; END IF;
  IF v_contact IS NULL AND v_company IS NULL THEN RAISE EXCEPTION 'Choose who the call was with'; END IF;
  IF v_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
  IF v_company IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.companies WHERE id = v_company AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Company not found'; END IF;
  IF v_dir NOT IN ('outgoing', 'incoming') THEN RAISE EXCEPTION 'Choose incoming or outgoing'; END IF;
  IF v_out NOT IN ('connected', 'voicemail', 'no_answer', 'busy', 'wrong_number') THEN RAISE EXCEPTION 'Choose how the call went'; END IF;
  IF v_secs < 0 OR v_secs > 86400 THEN RAISE EXCEPTION 'Enter a call length under 24 hours'; END IF;
  IF v_at > now() + interval '1 day' THEN RAISE EXCEPTION 'The call time is in the future'; END IF;
  IF v_contact IS NOT NULL AND v_company IS NULL THEN SELECT company_id INTO v_company FROM crm.contacts WHERE id = v_contact; END IF;
  SELECT coalesce((SELECT name FROM crm.contacts WHERE id = v_contact), (SELECT name FROM crm.companies WHERE id = v_company)) INTO v_name;
  v_subject := crm.call_subject(v_dir, v_out, v_name, v_secs);

  -- Timeline entry
  v_act := c.activity_id;
  IF v_act IS NOT NULL THEN
    UPDATE crm.activities SET subject = v_subject, body = v_notes, done_at = v_at::timestamp, contact_id = v_contact, company_id = v_company
      WHERE id = v_act AND tenant_id = p_tenant;
    IF NOT FOUND THEN v_act := NULL; END IF;
  END IF;
  IF v_act IS NULL THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, contact_id, company_id, owner_id, created_by)
      VALUES (p_tenant, 'call', v_subject, v_notes, v_at::timestamp, v_contact, v_company, auth.uid(), auth.uid()) RETURNING id INTO v_act;
  END IF;

  -- Follow-up task: only an open one is changed or removed
  v_task := c.task_id;
  IF v_task IS NOT NULL THEN
    SELECT done_at IS NOT NULL INTO v_task_done FROM crm.activities WHERE id = v_task AND tenant_id = p_tenant;
    IF NOT FOUND THEN v_task := NULL; v_task_done := NULL; END IF;
  END IF;
  IF v_task IS NOT NULL AND NOT v_task_done THEN
    IF v_follow IS NULL THEN
      DELETE FROM crm.activities WHERE id = v_task AND tenant_id = p_tenant AND done_at IS NULL;
      v_task := NULL;
    ELSE
      UPDATE crm.activities SET subject = 'Follow up with ' || v_name, body = v_notes, due_on = v_follow, contact_id = v_contact, company_id = v_company
        WHERE id = v_task AND tenant_id = p_tenant;
    END IF;
  ELSIF v_follow IS NOT NULL AND (v_task IS NULL OR v_follow IS DISTINCT FROM c.follow_up_on) THEN
    -- No open task (none yet, removed, or already done): a new follow-up date adds a new task
    INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, company_id, owner_id, created_by)
      VALUES (p_tenant, 'task', 'Follow up with ' || v_name, v_notes, v_follow, v_contact, v_company, auth.uid(), auth.uid()) RETURNING id INTO v_task;
  END IF;

  UPDATE crm.calls SET contact_id = v_contact, company_id = v_company, direction = v_dir, outcome = v_out, phone = v_phone, called_at = v_at,
    duration_seconds = v_secs, notes = v_notes, follow_up_on = v_follow, activity_id = v_act, task_id = v_task
    WHERE id = c.id;
  RETURN c.id;
END $$;

-- Returns whether a finished follow-up task was kept
CREATE OR REPLACE FUNCTION crm.delete_call(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c crm.calls; v_kept BOOLEAN := false;
BEGIN
  PERFORM crm.calls_require(p_tenant, true);
  SELECT * INTO c FROM crm.calls WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That call was not found'; END IF;
  DELETE FROM crm.calls WHERE id = c.id;
  IF c.activity_id IS NOT NULL THEN DELETE FROM crm.activities WHERE id = c.activity_id AND tenant_id = p_tenant AND kind = 'call'; END IF;
  IF c.task_id IS NOT NULL THEN
    DELETE FROM crm.activities WHERE id = c.task_id AND tenant_id = p_tenant AND done_at IS NULL;
    v_kept := NOT FOUND AND EXISTS (SELECT 1 FROM crm.activities WHERE id = c.task_id);
  END IF;
  RETURN jsonb_build_object('deleted', true, 'kept_done_task', v_kept);
END $$;

REVOKE ALL ON FUNCTION crm.call_subject(TEXT, TEXT, TEXT, INT), crm.update_call(UUID, UUID, JSONB), crm.delete_call(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.update_call(UUID, UUID, JSONB), crm.delete_call(UUID, UUID) TO authenticated;
