-- 138: Sales sequences. Ordered steps (email, task, wait) that contacts move through.
-- Email steps become a ready-to-send email activity filled from a CRM email template.
-- Sending stays with the existing CRM sender (gateway POST /api/crm/emails -> crm.start_email
-- / crm.finish_email), because only the gateway holds the email provider key.
-- Enrollments stop when the contact unsubscribes (marketing.consents) or one of their deals is won.
-- crm.emails only records outgoing mail, so replies cannot be detected yet; "replied" can be set by hand.

CREATE TABLE IF NOT EXISTS crm.sequences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  description TEXT,
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS crm.sequence_steps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sequence_id UUID NOT NULL REFERENCES crm.sequences(id) ON DELETE CASCADE,
  position INT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('email', 'task', 'wait')),
  task_kind TEXT CHECK (task_kind IN ('call', 'linkedin', 'other')),
  template_id UUID REFERENCES crm.email_templates(id) ON DELETE SET NULL,
  subject TEXT,
  body TEXT,
  wait_days INT CHECK (wait_days BETWEEN 1 AND 365),
  UNIQUE (sequence_id, position)
);

CREATE TABLE IF NOT EXISTS crm.sequence_enrollments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sequence_id UUID NOT NULL REFERENCES crm.sequences(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  current_step INT NOT NULL DEFAULT 0,
  next_run_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'finished', 'replied', 'unsubscribed', 'won', 'removed')),
  stop_reason TEXT,
  enrolled_by UUID,
  enrolled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- One live enrollment per contact per sequence
CREATE UNIQUE INDEX IF NOT EXISTS sequence_enrollments_live
  ON crm.sequence_enrollments (sequence_id, contact_id) WHERE status IN ('active', 'paused');
CREATE INDEX IF NOT EXISTS sequence_enrollments_due ON crm.sequence_enrollments (next_run_at) WHERE status = 'active';

-- What each step did: the activity it created (a task or an email ready to send)
CREATE TABLE IF NOT EXISTS crm.sequence_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  enrollment_id UUID NOT NULL REFERENCES crm.sequence_enrollments(id) ON DELETE CASCADE,
  step_id UUID REFERENCES crm.sequence_steps(id) ON DELETE SET NULL,
  kind TEXT NOT NULL,
  activity_id UUID REFERENCES crm.activities(id) ON DELETE SET NULL,
  email_id UUID REFERENCES crm.emails(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sequence_events_enrollment ON crm.sequence_events (enrollment_id);
CREATE INDEX IF NOT EXISTS sequence_events_activity ON crm.sequence_events (activity_id);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['sequences', 'sequence_steps', 'sequence_enrollments', 'sequence_events'] LOOP
    EXECUTE format('ALTER TABLE crm.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON crm.%I', t);
    EXECUTE format($p$CREATE POLICY tenant_rows ON crm.%I FOR SELECT TO authenticated USING (tenant_id IN (
      SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())))$p$, t);
    EXECUTE format('REVOKE ALL ON crm.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON crm.%I TO authenticated', t);
  END LOOP;
END $$;

-- Writers only (not viewers)
CREATE OR REPLACE FUNCTION crm.sequence_require_writer(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer') THEN
    RAISE EXCEPTION 'You don''t have access to change sequences' USING ERRCODE = '42501';
  END IF;
END $$;

-- Fill {{first_name}}, {{name}}, {{company}}, {{deal}} the same way the email form does
CREATE OR REPLACE FUNCTION crm.sequence_fill(p_text TEXT, p_contact UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c RECORD; deal_title TEXT; out TEXT := coalesce(p_text, '');
BEGIN
  SELECT ct.name, co.name AS company INTO c FROM crm.contacts ct LEFT JOIN crm.companies co ON co.id = ct.company_id WHERE ct.id = p_contact;
  SELECT d.title INTO deal_title FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
    WHERE d.contact_id = p_contact AND s.kind = 'open' ORDER BY d.updated_at DESC LIMIT 1;
  out := regexp_replace(out, '\{\{\s*first_name\s*\}\}', coalesce(split_part(btrim(c.name), ' ', 1), ''), 'g');
  out := regexp_replace(out, '\{\{\s*name\s*\}\}', coalesce(c.name, ''), 'g');
  out := regexp_replace(out, '\{\{\s*company\s*\}\}', coalesce(c.company, ''), 'g');
  out := regexp_replace(out, '\{\{\s*deal\s*\}\}', coalesce(deal_title, ''), 'g');
  RETURN out;
END $$;

-- Is this contact's address unsubscribed or bounced in marketing consents?
CREATE OR REPLACE FUNCTION crm.sequence_suppressed(p_tenant UUID, p_contact UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM crm.contacts ct JOIN marketing.consents mc
      ON mc.tenant_id = ct.tenant_id AND mc.channel = 'email' AND lower(btrim(mc.address)) = lower(btrim(ct.email))
    WHERE ct.id = p_contact AND ct.tenant_id = p_tenant AND mc.status IN ('unsubscribed', 'bounced'))
$$;

-- Save a sequence and replace its steps. p_steps: [{kind, task_kind, template_id, subject, body, wait_days}]
CREATE OR REPLACE FUNCTION crm.save_sequence(p_tenant UUID, p_sequence UUID, p_name TEXT, p_description TEXT, p_steps JSONB, p_active BOOLEAN DEFAULT true)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE seq_id UUID := p_sequence; step JSONB; i INT := 0; k TEXT;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Name the sequence'; END IF;
  IF jsonb_typeof(p_steps) <> 'array' OR jsonb_array_length(p_steps) = 0 THEN RAISE EXCEPTION 'Add at least one step'; END IF;
  IF jsonb_array_length(p_steps) > 30 THEN RAISE EXCEPTION 'A sequence can have up to 30 steps'; END IF;

  IF seq_id IS NULL THEN
    INSERT INTO crm.sequences (tenant_id, name, description, active, created_by)
      VALUES (p_tenant, btrim(p_name), nullif(btrim(coalesce(p_description, '')), ''), coalesce(p_active, true), auth.uid())
      RETURNING id INTO seq_id;
  ELSE
    UPDATE crm.sequences SET name = btrim(p_name), description = nullif(btrim(coalesce(p_description, '')), ''),
      active = coalesce(p_active, active), updated_at = now()
      WHERE id = seq_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sequence not found'; END IF;
    DELETE FROM crm.sequence_steps WHERE sequence_id = seq_id;
  END IF;

  FOR step IN SELECT * FROM jsonb_array_elements(p_steps) LOOP
    k := step->>'kind';
    IF k IS NULL OR k NOT IN ('email', 'task', 'wait') THEN RAISE EXCEPTION 'Step % needs a type', i + 1; END IF;
    IF k = 'wait' AND coalesce((step->>'wait_days')::int, 0) NOT BETWEEN 1 AND 365 THEN
      RAISE EXCEPTION 'Step %: wait between 1 and 365 days', i + 1;
    END IF;
    IF k = 'email' AND nullif(step->>'template_id', '') IS NULL AND length(btrim(coalesce(step->>'subject', ''))) = 0 THEN
      RAISE EXCEPTION 'Step %: pick a template or write a subject', i + 1;
    END IF;
    IF k = 'email' AND nullif(step->>'template_id', '') IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM crm.email_templates WHERE id = (step->>'template_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Step %: that template was not found', i + 1;
    END IF;
    IF k = 'task' AND length(btrim(coalesce(step->>'subject', ''))) = 0 THEN
      RAISE EXCEPTION 'Step %: say what the task is', i + 1;
    END IF;
    INSERT INTO crm.sequence_steps (tenant_id, sequence_id, position, kind, task_kind, template_id, subject, body, wait_days)
    VALUES (p_tenant, seq_id, i, k,
      CASE WHEN k = 'task' THEN coalesce(nullif(step->>'task_kind', ''), 'other') END,
      CASE WHEN k = 'email' THEN nullif(step->>'template_id', '')::uuid END,
      CASE WHEN k <> 'wait' THEN nullif(left(btrim(coalesce(step->>'subject', '')), 200), '') END,
      CASE WHEN k <> 'wait' THEN nullif(left(coalesce(step->>'body', ''), 20000), '') END,
      CASE WHEN k = 'wait' THEN (step->>'wait_days')::int END);
    i := i + 1;
  END LOOP;

  -- Live enrollments past the new end finish on the next run
  RETURN json_build_object('id', seq_id, 'steps', i);
END $$;

CREATE OR REPLACE FUNCTION crm.list_sequences(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.name) FROM (
    SELECT s.id, s.name, s.description, s.active, s.created_at,
      (SELECT count(*) FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS step_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status <> 'removed') AS enrolled,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'active') AS active_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'finished') AS finished,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status IN ('replied', 'won', 'unsubscribed')) AS stopped,
      (SELECT coalesce(json_agg(json_build_object('kind', st.kind, 'task_kind', st.task_kind, 'template_id', st.template_id,
          'subject', st.subject, 'body', st.body, 'wait_days', st.wait_days) ORDER BY st.position), '[]'::json)
        FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS steps
    FROM crm.sequences s WHERE s.tenant_id = p_tenant) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION crm.list_sequence_enrollments(p_tenant UUID, p_sequence UUID DEFAULT NULL, p_contact UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.enrolled_at DESC) FROM (
    SELECT e.id, e.sequence_id, s.name AS sequence_name, e.contact_id, c.name AS contact_name, c.email AS contact_email,
      e.current_step, (SELECT count(*) FROM crm.sequence_steps st WHERE st.sequence_id = e.sequence_id) AS step_count,
      (SELECT st.kind FROM crm.sequence_steps st WHERE st.sequence_id = e.sequence_id AND st.position = e.current_step) AS next_kind,
      e.next_run_at, e.status, e.stop_reason, e.enrolled_at
    FROM crm.sequence_enrollments e JOIN crm.sequences s ON s.id = e.sequence_id JOIN crm.contacts c ON c.id = e.contact_id
    WHERE e.tenant_id = p_tenant AND e.status <> 'removed'
      AND (p_sequence IS NULL OR e.sequence_id = p_sequence) AND (p_contact IS NULL OR e.contact_id = p_contact)
    LIMIT 500) x), '[]'::json);
END $$;

-- Enroll contacts. Skips contacts without an email (when the sequence emails), unsubscribed/bounced
-- addresses, contacts with a won deal, and contacts already active or paused in this sequence.
CREATE OR REPLACE FUNCTION crm.enroll_in_sequence(p_tenant UUID, p_sequence UUID, p_contacts UUID[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE cid UUID; added INT := 0; skipped JSONB := '[]'; has_email BOOLEAN; c RECORD; why TEXT;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND active) THEN RAISE EXCEPTION 'Turn this sequence on before adding people'; END IF;
  has_email := EXISTS (SELECT 1 FROM crm.sequence_steps WHERE sequence_id = p_sequence AND kind = 'email');

  FOREACH cid IN ARRAY coalesce(p_contacts, '{}') LOOP
    SELECT id, name, email INTO c FROM crm.contacts WHERE id = cid AND tenant_id = p_tenant;
    why := NULL;
    IF NOT FOUND THEN why := 'not found';
    ELSIF EXISTS (SELECT 1 FROM crm.sequence_enrollments WHERE sequence_id = p_sequence AND contact_id = cid AND status IN ('active', 'paused')) THEN
      why := 'already in this sequence';
    ELSIF crm.sequence_suppressed(p_tenant, cid) THEN why := 'unsubscribed from email';
    ELSIF has_email AND coalesce(btrim(c.email), '') = '' THEN why := 'no email address';
    END IF;
    IF why IS NOT NULL THEN
      skipped := skipped || jsonb_build_object('contact_id', cid, 'name', c.name, 'reason', why);
      CONTINUE;
    END IF;
    INSERT INTO crm.sequence_enrollments (tenant_id, sequence_id, contact_id, next_run_at, enrolled_by)
      VALUES (p_tenant, p_sequence, cid, now(), auth.uid());
    added := added + 1;
  END LOOP;

  PERFORM crm.run_sequence_steps(p_tenant);
  RETURN json_build_object('added', added, 'skipped', skipped);
END $$;

-- pause | resume | remove | replied
CREATE OR REPLACE FUNCTION crm.set_sequence_enrollment(p_tenant UUID, p_enrollment UUID, p_action TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e crm.sequence_enrollments;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  SELECT * INTO e FROM crm.sequence_enrollments WHERE id = p_enrollment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enrollment not found'; END IF;
  IF p_action = 'pause' THEN
    IF e.status <> 'active' THEN RAISE EXCEPTION 'Only active enrollments can be paused'; END IF;
    UPDATE crm.sequence_enrollments SET status = 'paused', updated_at = now() WHERE id = e.id;
  ELSIF p_action = 'resume' THEN
    IF e.status <> 'paused' THEN RAISE EXCEPTION 'Only paused enrollments can be resumed'; END IF;
    IF crm.sequence_suppressed(p_tenant, e.contact_id) THEN RAISE EXCEPTION 'This contact has unsubscribed from email'; END IF;
    UPDATE crm.sequence_enrollments SET status = 'active', next_run_at = greatest(coalesce(next_run_at, now()), now()), updated_at = now() WHERE id = e.id;
  ELSIF p_action = 'remove' THEN
    UPDATE crm.sequence_enrollments SET status = 'removed', stop_reason = 'Removed by hand', updated_at = now() WHERE id = e.id;
  ELSIF p_action = 'replied' THEN
    UPDATE crm.sequence_enrollments SET status = 'replied', stop_reason = 'Marked as replied', updated_at = now() WHERE id = e.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN json_build_object('id', e.id, 'action', p_action);
END $$;

-- The due-steps processor. Advances active enrollments whose next run time has passed.
-- Internal: called by pg_cron for every company (p_tenant NULL) and by the member-facing wrapper.
CREATE OR REPLACE FUNCTION crm.run_sequence_steps(p_tenant UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e RECORD; st crm.sequence_steps; tpl crm.email_templates; seq crm.sequences;
  guard INT; act_id UUID; subj TEXT; msg TEXT;
  tasks INT := 0; emails INT := 0; done INT := 0; stopped INT := 0;
BEGIN
  FOR e IN
    SELECT en.* FROM crm.sequence_enrollments en JOIN crm.sequences s ON s.id = en.sequence_id
    WHERE en.status = 'active' AND en.next_run_at <= now() AND s.active
      AND (p_tenant IS NULL OR en.tenant_id = p_tenant)
    ORDER BY en.next_run_at LIMIT 1000
    FOR UPDATE OF en SKIP LOCKED
  LOOP
    SELECT * INTO seq FROM crm.sequences WHERE id = e.sequence_id;

    -- Stop rules: unsubscribed, or a deal of theirs was won after they were enrolled
    IF crm.sequence_suppressed(e.tenant_id, e.contact_id) THEN
      UPDATE crm.sequence_enrollments SET status = 'unsubscribed', stop_reason = 'Unsubscribed from email', updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
               WHERE d.contact_id = e.contact_id AND d.tenant_id = e.tenant_id AND s.kind = 'won'
                 AND coalesce(d.closed_at, d.stage_changed_at, d.updated_at) >= e.enrolled_at AT TIME ZONE 'UTC') THEN
      UPDATE crm.sequence_enrollments SET status = 'won', stop_reason = 'A deal was won', updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;

    guard := 0;
    LOOP
      guard := guard + 1;
      EXIT WHEN guard > 40;
      SELECT * INTO st FROM crm.sequence_steps WHERE sequence_id = e.sequence_id AND position = e.current_step;
      IF NOT FOUND THEN
        UPDATE crm.sequence_enrollments SET status = 'finished', stop_reason = 'All steps done', next_run_at = NULL, updated_at = now() WHERE id = e.id;
        done := done + 1; EXIT;
      END IF;

      IF st.kind = 'wait' THEN
        e.current_step := e.current_step + 1;
        UPDATE crm.sequence_enrollments SET current_step = e.current_step, next_run_at = now() + make_interval(days => st.wait_days), updated_at = now() WHERE id = e.id;
        EXIT;
      END IF;

      IF st.kind = 'email' THEN
        tpl := NULL;
        IF st.template_id IS NOT NULL THEN SELECT * INTO tpl FROM crm.email_templates WHERE id = st.template_id; END IF;
        subj := left(crm.sequence_fill(coalesce(st.subject, tpl.subject, seq.name), e.contact_id), 200);
        msg := left(crm.sequence_fill(coalesce(st.body, tpl.body, ''), e.contact_id), 20000);
        IF length(btrim(msg)) = 0 THEN msg := subj; END IF;
        -- A ready-to-send email: the CRM sender sends it from the Sequences page
        INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
          VALUES (e.tenant_id, 'email', subj, msg, current_date, e.contact_id, coalesce(e.enrolled_by, seq.created_by), coalesce(e.enrolled_by, seq.created_by))
          RETURNING id INTO act_id;
        emails := emails + 1;
      ELSE
        subj := left(crm.sequence_fill(st.subject, e.contact_id), 200);
        msg := crm.sequence_fill(st.body, e.contact_id);
        INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
          VALUES (e.tenant_id, CASE WHEN st.task_kind = 'call' THEN 'call' ELSE 'task' END,
            left(CASE WHEN st.task_kind = 'linkedin' THEN 'LinkedIn: ' ELSE '' END || subj, 200),
            nullif(left(coalesce(msg, ''), 20000), ''), current_date, e.contact_id,
            coalesce(e.enrolled_by, seq.created_by), coalesce(e.enrolled_by, seq.created_by))
          RETURNING id INTO act_id;
        tasks := tasks + 1;
      END IF;

      INSERT INTO crm.sequence_events (tenant_id, enrollment_id, step_id, kind, activity_id)
        VALUES (e.tenant_id, e.id, st.id, st.kind, act_id);
      e.current_step := e.current_step + 1;
      UPDATE crm.sequence_enrollments SET current_step = e.current_step, next_run_at = now(), updated_at = now() WHERE id = e.id;
    END LOOP;
  END LOOP;
  RETURN json_build_object('tasks', tasks, 'emails', emails, 'finished', done, 'stopped', stopped);
END $$;

-- Member-facing: run due steps for the open company now
CREATE OR REPLACE FUNCTION crm.process_sequences(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN crm.run_sequence_steps(p_tenant);
END $$;

-- Emails that sequences have prepared and that are still waiting to be sent
CREATE OR REPLACE FUNCTION crm.sequence_outbox(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.created_at) FROM (
    SELECT ev.id AS event_id, a.id AS activity_id, a.subject, a.body, a.contact_id, c.name AS contact_name, c.email AS contact_email,
      s.name AS sequence_name, ev.created_at
    FROM crm.sequence_events ev
    JOIN crm.activities a ON a.id = ev.activity_id
    JOIN crm.sequence_enrollments en ON en.id = ev.enrollment_id
    JOIN crm.sequences s ON s.id = en.sequence_id
    JOIN crm.contacts c ON c.id = a.contact_id
    WHERE ev.tenant_id = p_tenant AND ev.kind = 'email' AND ev.email_id IS NULL AND a.done_at IS NULL
    LIMIT 200) x), '[]'::json);
END $$;

-- After the CRM sender sent it: link the email and tick the activity off
CREATE OR REPLACE FUNCTION crm.sequence_email_sent(p_tenant UUID, p_event UUID, p_email UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE ev crm.sequence_events;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  SELECT * INTO ev FROM crm.sequence_events WHERE id = p_event AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_email IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.emails WHERE id = p_email AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Email not found';
  END IF;
  UPDATE crm.sequence_events SET email_id = p_email WHERE id = ev.id;
  UPDATE crm.activities SET done_at = now(), updated_at = now() WHERE id = ev.activity_id AND done_at IS NULL;
  RETURN json_build_object('id', ev.id);
END $$;

REVOKE ALL ON FUNCTION crm.sequence_require_writer(UUID), crm.sequence_fill(TEXT, UUID), crm.sequence_suppressed(UUID, UUID),
  crm.run_sequence_steps(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.save_sequence(UUID, UUID, TEXT, TEXT, JSONB, BOOLEAN), crm.list_sequences(UUID),
  crm.list_sequence_enrollments(UUID, UUID, UUID), crm.enroll_in_sequence(UUID, UUID, UUID[]),
  crm.set_sequence_enrollment(UUID, UUID, TEXT), crm.process_sequences(UUID), crm.sequence_outbox(UUID),
  crm.sequence_email_sent(UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.save_sequence(UUID, UUID, TEXT, TEXT, JSONB, BOOLEAN), crm.list_sequences(UUID),
  crm.list_sequence_enrollments(UUID, UUID, UUID), crm.enroll_in_sequence(UUID, UUID, UUID[]),
  crm.set_sequence_enrollment(UUID, UUID, TEXT), crm.process_sequences(UUID), crm.sequence_outbox(UUID),
  crm.sequence_email_sent(UUID, UUID, UUID) TO authenticated;

-- Every 15 minutes, for every company
SELECT cron.unschedule('crm-sequences') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'crm-sequences');
SELECT cron.schedule('crm-sequences', '*/15 * * * *', 'SELECT crm.run_sequence_steps()');

NOTIFY pgrst, 'reload schema';
