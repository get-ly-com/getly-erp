-- 1572 Sequences across channels: steps can be email, SMS (Twilio), WhatsApp (Waboom or Meta), task or wait,
-- and a sequence can start by itself when a customer event happens anywhere (a till sale, a booking, an invoice...).
-- SMS and WhatsApp steps go through the messaging hub outbox (1570), so they share consent checks, test mode and the log.

ALTER TABLE crm.sequence_steps DROP CONSTRAINT IF EXISTS sequence_steps_kind_check;
ALTER TABLE crm.sequence_steps ADD CONSTRAINT sequence_steps_kind_check CHECK (kind IN ('email', 'task', 'wait', 'sms', 'whatsapp'));
ALTER TABLE crm.sequence_steps ADD COLUMN IF NOT EXISTS wa_template_id UUID REFERENCES marketing.wa_templates(id) ON DELETE SET NULL;
ALTER TABLE crm.sequence_steps ADD COLUMN IF NOT EXISTS wa_params TEXT[] NOT NULL DEFAULT '{}';
ALTER TABLE crm.sequences ADD COLUMN IF NOT EXISTS trigger_event TEXT REFERENCES core.msg_events(key);

-- One SMS or WhatsApp message to a CRM contact, through the hub
CREATE OR REPLACE FUNCTION core.msg_to_contact(p_tenant UUID, p_channel TEXT, p_contact UUID, p_body TEXT,
  p_wa_template UUID, p_wa_params TEXT[], p_source_id TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c crm.contacts; v_params TEXT[];
BEGIN
  SELECT * INTO c FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT coalesce(array_agg(crm.sequence_fill(x, p_contact) ORDER BY o), '{}') INTO v_params FROM unnest(coalesce(p_wa_params, '{}')) WITH ORDINALITY u(x, o);
  -- Sequences are marketing: SMS steps carry the opt-out line
  RETURN core.msg_queue(p_tenant, NULL, 'crm.sequence', p_channel, c.phone, c.name, NULL,
    CASE WHEN p_channel = 'sms' AND coalesce(p_body, '') !~* '\mstop\M' THEN p_body || E'
Reply STOP to opt out' ELSE p_body END,
    p_wa_template, v_params, 0,
    'crm.sequence_enrollments', p_source_id, 'seq:' || p_source_id);
END $$;
REVOKE ALL ON FUNCTION core.msg_to_contact(UUID, TEXT, UUID, TEXT, UUID, TEXT[], TEXT) FROM PUBLIC, anon, authenticated;

-- run_sequence_steps: SMS and WhatsApp steps queue a message and move on
DO $$
DECLARE src TEXT := pg_get_functiondef('crm.run_sequence_steps(uuid)'::regprocedure);
  old_part TEXT := E'      ELSE\n        subj := left(crm.sequence_fill(st.subject, e.contact_id), 200);';
  new_part TEXT := E'      ELSIF st.kind IN (''sms'', ''whatsapp'') THEN\n'
    || E'        PERFORM core.msg_to_contact(e.tenant_id, st.kind, e.contact_id, left(crm.sequence_fill(coalesce(st.body, ''''), e.contact_id), 1600),\n'
    || E'          st.wa_template_id, st.wa_params, e.id::text || '':'' || st.id::text);\n'
    || E'        act_id := NULL;\n'
    || E'      ELSE\n        subj := left(crm.sequence_fill(st.subject, e.contact_id), 200);';
BEGIN
  IF position('core.msg_to_contact' IN src) > 0 THEN RETURN; END IF;
  IF position(old_part IN src) = 0 THEN RAISE EXCEPTION 'run_sequence_steps changed shape; patch by hand'; END IF;
  EXECUTE replace(src, old_part, new_part);
END $$;

DROP FUNCTION IF EXISTS crm.save_sequence(UUID, UUID, TEXT, TEXT, JSONB, BOOLEAN);
CREATE OR REPLACE FUNCTION crm.save_sequence(p_tenant UUID, p_sequence UUID, p_name TEXT, p_description TEXT, p_steps JSONB,
  p_active BOOLEAN DEFAULT true, p_trigger_event TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE seq_id UUID := p_sequence; step JSONB; i INT := 0; k TEXT; v_trigger TEXT := nullif(btrim(coalesce(p_trigger_event, '')), ''); v_params TEXT[];
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Name the sequence'; END IF;
  IF jsonb_typeof(p_steps) <> 'array' OR jsonb_array_length(p_steps) = 0 THEN RAISE EXCEPTION 'Add at least one step'; END IF;
  IF jsonb_array_length(p_steps) > 30 THEN RAISE EXCEPTION 'A sequence can have up to 30 steps'; END IF;
  IF v_trigger IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.msg_events WHERE key = v_trigger AND audience = 'customer') THEN
    RAISE EXCEPTION 'Pick a customer event to start this sequence';
  END IF;

  IF seq_id IS NULL THEN
    INSERT INTO crm.sequences (tenant_id, name, description, active, created_by, trigger_event)
      VALUES (p_tenant, btrim(p_name), nullif(btrim(coalesce(p_description, '')), ''), coalesce(p_active, true), auth.uid(), v_trigger)
      RETURNING id INTO seq_id;
  ELSE
    UPDATE crm.sequences SET name = btrim(p_name), description = nullif(btrim(coalesce(p_description, '')), ''),
      active = coalesce(p_active, active), trigger_event = v_trigger, updated_at = now()
      WHERE id = seq_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sequence not found'; END IF;
    DELETE FROM crm.sequence_steps WHERE sequence_id = seq_id;
  END IF;

  FOR step IN SELECT * FROM jsonb_array_elements(p_steps) LOOP
    k := step->>'kind';
    IF k IS NULL OR k NOT IN ('email', 'task', 'wait', 'sms', 'whatsapp') THEN RAISE EXCEPTION 'Step % needs a type', i + 1; END IF;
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
    IF k = 'sms' AND length(btrim(coalesce(step->>'body', ''))) = 0 THEN
      RAISE EXCEPTION 'Step %: write the text message', i + 1;
    END IF;
    IF k = 'sms' AND length(step->>'body') > 1600 THEN RAISE EXCEPTION 'Step %: keep the text under 1,600 characters', i + 1; END IF;
    IF k = 'whatsapp' AND NOT EXISTS (SELECT 1 FROM marketing.wa_templates WHERE id = nullif(step->>'wa_template_id', '')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Step %: pick an approved WhatsApp template', i + 1;
    END IF;
    SELECT coalesce(array_agg(left(x, 500) ORDER BY o), '{}') INTO v_params
      FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(step->'wa_params') = 'array' THEN step->'wa_params' ELSE '[]'::jsonb END) WITH ORDINALITY u(x, o);
    INSERT INTO crm.sequence_steps (tenant_id, sequence_id, position, kind, task_kind, template_id, subject, body, wait_days, wa_template_id, wa_params)
    VALUES (p_tenant, seq_id, i, k,
      CASE WHEN k = 'task' THEN coalesce(nullif(step->>'task_kind', ''), 'other') END,
      CASE WHEN k = 'email' THEN nullif(step->>'template_id', '')::uuid END,
      CASE WHEN k IN ('email', 'task') THEN nullif(left(btrim(coalesce(step->>'subject', '')), 200), '') END,
      CASE WHEN k <> 'wait' THEN nullif(left(coalesce(step->>'body', ''), 20000), '') END,
      CASE WHEN k = 'wait' THEN (step->>'wait_days')::int END,
      CASE WHEN k = 'whatsapp' THEN nullif(step->>'wa_template_id', '')::uuid END,
      CASE WHEN k = 'whatsapp' THEN v_params ELSE '{}' END);
    i := i + 1;
  END LOOP;
  RETURN json_build_object('id', seq_id, 'steps', i);
END $$;
REVOKE ALL ON FUNCTION crm.save_sequence(UUID, UUID, TEXT, TEXT, JSONB, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.save_sequence(UUID, UUID, TEXT, TEXT, JSONB, BOOLEAN, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION crm.list_sequences(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.name) FROM (
    SELECT s.id, s.name, s.description, s.active, s.created_at, s.trigger_event,
      (SELECT count(*) FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS step_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status <> 'removed') AS enrolled,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'active') AS active_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'finished') AS finished,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status IN ('replied', 'won', 'unsubscribed')) AS stopped,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'replied') AS replied_people,
      em.sent AS emails_sent, em.opened AS emails_opened, em.clicked AS emails_clicked, em.replied AS emails_replied,
      (SELECT count(*) FROM core.msg_outbox o WHERE o.tenant_id = s.tenant_id AND o.event_key = 'crm.sequence' AND o.status IN ('sent', 'delivered')
         AND o.source_id IN (SELECT e.id::text || ':' || st.id::text FROM crm.sequence_enrollments e JOIN crm.sequence_steps st ON st.sequence_id = e.sequence_id WHERE e.sequence_id = s.id)) AS texts_sent,
      (SELECT coalesce(json_agg(json_build_object('kind', st.kind, 'task_kind', st.task_kind, 'template_id', st.template_id,
          'subject', st.subject, 'body', st.body, 'wait_days', st.wait_days, 'wa_template_id', st.wa_template_id, 'wa_params', st.wa_params) ORDER BY st.position), '[]'::json)
        FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS steps
    FROM crm.sequences s
    LEFT JOIN LATERAL (
      SELECT count(*) FILTER (WHERE m.status = 'sent') AS sent,
        count(*) FILTER (WHERE m.opened_at IS NOT NULL) AS opened,
        count(*) FILTER (WHERE m.clicked_at IS NOT NULL) AS clicked,
        count(*) FILTER (WHERE m.replied_at IS NOT NULL) AS replied
      FROM crm.sequence_events ev JOIN crm.sequence_enrollments en ON en.id = ev.enrollment_id JOIN crm.emails m ON m.id = ev.email_id
      WHERE en.sequence_id = s.id) em ON true
    WHERE s.tenant_id = p_tenant) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION crm.enroll_in_sequence(p_tenant UUID, p_sequence UUID, p_contacts UUID[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE cid UUID; added INT := 0; skipped JSONB := '[]'; has_email BOOLEAN; has_text BOOLEAN; c RECORD; why TEXT;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND active) THEN RAISE EXCEPTION 'Turn this sequence on before adding people'; END IF;
  has_email := EXISTS (SELECT 1 FROM crm.sequence_steps WHERE sequence_id = p_sequence AND kind = 'email');
  has_text := EXISTS (SELECT 1 FROM crm.sequence_steps WHERE sequence_id = p_sequence AND kind IN ('sms', 'whatsapp'));

  FOREACH cid IN ARRAY coalesce(p_contacts, '{}') LOOP
    why := NULL;
    SELECT id, name, email, phone INTO c FROM crm.contacts WHERE id = cid AND tenant_id = p_tenant;
    IF NOT FOUND THEN why := 'not found';
    ELSIF EXISTS (SELECT 1 FROM crm.sequence_enrollments WHERE sequence_id = p_sequence AND contact_id = cid AND status IN ('active', 'paused')) THEN
      why := 'already in this sequence';
    ELSIF has_email AND crm.sequence_suppressed(p_tenant, cid) THEN why := 'unsubscribed from email';
    ELSIF has_email AND NOT has_text AND coalesce(btrim(c.email), '') = '' THEN why := 'no email address';
    ELSIF has_text AND NOT has_email AND coalesce(btrim(c.phone), '') = '' THEN why := 'no mobile number';
    ELSIF has_text AND has_email AND coalesce(btrim(c.phone), '') = '' AND coalesce(btrim(c.email), '') = '' THEN why := 'no email or mobile number';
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

-- Event-started sequences: find (or add) the CRM contact by email, then phone, and enrol them once
CREATE OR REPLACE FUNCTION core.msg_start_sequences(p_tenant UUID, p_event TEXT, p_data JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s crm.sequences;
  v_email TEXT := lower(nullif(btrim(coalesce(p_data->>'email', '')), ''));
  v_phone TEXT := nullif(btrim(coalesce(p_data->>'phone', '')), '');
  v_name TEXT := coalesce(nullif(btrim(coalesce(p_data->>'customer_name', '')), ''), 'Customer');
  v_contact UUID;
  n INT := 0;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE tenant_id = p_tenant AND trigger_event = p_event AND active) THEN RETURN 0; END IF;
  IF v_email IS NOT NULL AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN v_email := NULL; END IF;
  IF v_email IS NULL AND v_phone IS NULL THEN RETURN 0; END IF;
  IF v_name ILIKE 'walk-in%' AND v_email IS NULL THEN RETURN 0; END IF;

  SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = p_tenant AND v_email IS NOT NULL AND lower(email) = v_email ORDER BY created_at LIMIT 1;
  IF v_contact IS NULL AND v_phone IS NOT NULL THEN
    SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = p_tenant AND regexp_replace(coalesce(phone, ''), '[^0-9]', '', 'g') = regexp_replace(v_phone, '[^0-9]', '', 'g')
      AND length(regexp_replace(v_phone, '[^0-9]', '', 'g')) >= 7 ORDER BY created_at LIMIT 1;
  END IF;
  IF v_contact IS NULL THEN
    INSERT INTO crm.contacts (tenant_id, name, email, phone, source) VALUES (p_tenant, left(v_name, 200), v_email, left(v_phone, 40), 'event: ' || p_event)
      RETURNING id INTO v_contact;
  END IF;

  FOR s IN SELECT * FROM crm.sequences WHERE tenant_id = p_tenant AND trigger_event = p_event AND active LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM crm.sequence_enrollments WHERE sequence_id = s.id AND contact_id = v_contact AND status IN ('active', 'paused'));
    INSERT INTO crm.sequence_enrollments (tenant_id, sequence_id, contact_id, next_run_at, enrolled_by)
      VALUES (p_tenant, s.id, v_contact, now(), s.created_by);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION core.msg_start_sequences(UUID, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
