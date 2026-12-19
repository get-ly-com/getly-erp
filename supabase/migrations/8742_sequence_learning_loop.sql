-- 8742: Sequence learning loop.
-- An email step can have extra versions (subject + body). The step's own text is
-- "Version A". Each new email picks a version by Thompson sampling on real results
-- of SENT emails only: a reply counts 1, a click counts 0.25, opens count nothing
-- (Apple Mail opens everything). Versions that win get more of the next sends; the
-- others still get some, so a version that starts badly can recover.
-- Versions are keyed by (sequence, step position) because save_sequence recreates steps.

CREATE TABLE IF NOT EXISTS crm.sequence_step_variants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sequence_id UUID NOT NULL REFERENCES crm.sequences(id) ON DELETE CASCADE,
  position INT NOT NULL,
  label TEXT NOT NULL,
  subject TEXT NOT NULL,
  body TEXT NOT NULL,
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sequence_step_variants_seq ON crm.sequence_step_variants (sequence_id, position);
ALTER TABLE crm.sequence_step_variants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.sequence_step_variants FROM anon, authenticated;

ALTER TABLE crm.sequence_events ADD COLUMN IF NOT EXISTS variant_id UUID REFERENCES crm.sequence_step_variants(id) ON DELETE SET NULL;
ALTER TABLE crm.sequence_events ADD COLUMN IF NOT EXISTS step_position INT;
UPDATE crm.sequence_events ev SET step_position = st.position
  FROM crm.sequence_steps st WHERE st.id = ev.step_id AND ev.step_position IS NULL;

-- Results per version of one step: sent emails, replies, clicks.
CREATE OR REPLACE FUNCTION crm.step_variant_results(p_sequence UUID, p_position INT)
RETURNS TABLE (variant_id UUID, label TEXT, active BOOLEAN, sent INT, replied INT, clicked INT, opened INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH arms AS (
    SELECT NULL::uuid AS variant_id, 'Version A (the step''s own text)'::text AS label, true AS active, 0 AS ord, NULL::timestamptz AS created_at
    UNION ALL
    SELECT v.id, v.label, v.active, 1, v.created_at FROM crm.sequence_step_variants v
     WHERE v.sequence_id = p_sequence AND v.position = p_position
  ), ev AS (
    SELECT e.variant_id, m.replied_at, m.clicked_at, m.opened_at
      FROM crm.sequence_events e
      JOIN crm.sequence_enrollments en ON en.id = e.enrollment_id
      JOIN crm.emails m ON m.id = e.email_id AND m.status = 'sent'
     WHERE en.sequence_id = p_sequence AND e.step_position = p_position AND e.kind = 'email'
  )
  SELECT a.variant_id, a.label, a.active,
    (SELECT count(*) FROM ev WHERE ev.variant_id IS NOT DISTINCT FROM a.variant_id)::int,
    (SELECT count(*) FROM ev WHERE ev.variant_id IS NOT DISTINCT FROM a.variant_id AND ev.replied_at IS NOT NULL)::int,
    (SELECT count(*) FROM ev WHERE ev.variant_id IS NOT DISTINCT FROM a.variant_id AND ev.clicked_at IS NOT NULL)::int,
    (SELECT count(*) FROM ev WHERE ev.variant_id IS NOT DISTINCT FROM a.variant_id AND ev.opened_at IS NOT NULL)::int
  FROM arms a ORDER BY a.ord, a.created_at;
$$;
REVOKE ALL ON FUNCTION crm.step_variant_results(UUID, INT) FROM PUBLIC, anon, authenticated;

-- Thompson sampling with a normal approximation to Beta(1 + wins, 1 + losses).
CREATE OR REPLACE FUNCTION crm.pick_step_variant(p_sequence UUID, p_position INT)
RETURNS UUID LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r RECORD; a FLOAT8; b FLOAT8; m FLOAT8; sd FLOAT8; z FLOAT8; draw FLOAT8; best FLOAT8 := -1; pick UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM crm.sequence_step_variants WHERE sequence_id = p_sequence AND position = p_position AND active) THEN
    RETURN NULL;
  END IF;
  FOR r IN SELECT * FROM crm.step_variant_results(p_sequence, p_position) WHERE active LOOP
    a := 1 + r.replied + 0.25 * greatest(r.clicked - r.replied, 0);
    b := 1 + greatest(r.sent - (a - 1), 0);
    m := a / (a + b);
    sd := sqrt(a * b / ((a + b) ^ 2 * (a + b + 1)));
    z := sqrt(-2 * ln(greatest(random(), 1e-12))) * cos(2 * pi() * random());
    draw := m + sd * z;
    IF draw > best THEN best := draw; pick := r.variant_id; END IF;
  END LOOP;
  RETURN pick;
END $$;
REVOKE ALL ON FUNCTION crm.pick_step_variant(UUID, INT) FROM PUBLIC, anon, authenticated;

-- Same runner as before; email steps now pick a version and record which one.
CREATE OR REPLACE FUNCTION crm.run_sequence_steps(p_tenant uuid DEFAULT NULL::uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  e RECORD; st crm.sequence_steps; tpl crm.email_templates; seq crm.sequences; var crm.sequence_step_variants;
  guard INT; act_id UUID; subj TEXT; msg TEXT; v_var UUID;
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

    IF crm.sequence_suppressed(e.tenant_id, e.contact_id) THEN
      UPDATE crm.sequence_enrollments SET status = 'unsubscribed', stop_reason = 'Unsubscribed from email', updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM crm.emails m WHERE m.tenant_id = e.tenant_id AND m.contact_id = e.contact_id AND m.replied_at >= e.enrolled_at) THEN
      UPDATE crm.sequence_enrollments SET status = 'replied', stop_reason = 'Replied by email', next_run_at = NULL, updated_at = now() WHERE id = e.id;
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

      v_var := NULL;
      IF st.kind = 'email' THEN
        tpl := NULL;
        IF st.template_id IS NOT NULL THEN SELECT * INTO tpl FROM crm.email_templates WHERE id = st.template_id; END IF;
        v_var := crm.pick_step_variant(e.sequence_id, st.position);
        IF v_var IS NOT NULL THEN
          SELECT * INTO var FROM crm.sequence_step_variants WHERE id = v_var;
          subj := left(crm.sequence_fill(var.subject, e.contact_id), 200);
          msg := left(crm.sequence_fill(var.body, e.contact_id), 20000);
        ELSE
          subj := left(crm.sequence_fill(coalesce(st.subject, tpl.subject, seq.name), e.contact_id), 200);
          msg := left(crm.sequence_fill(coalesce(st.body, tpl.body, ''), e.contact_id), 20000);
        END IF;
        IF length(btrim(msg)) = 0 THEN msg := subj; END IF;
        INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
          VALUES (e.tenant_id, 'email', subj, msg, current_date, e.contact_id, coalesce(e.enrolled_by, seq.created_by), coalesce(e.enrolled_by, seq.created_by))
          RETURNING id INTO act_id;
        emails := emails + 1;
      ELSIF st.kind IN ('sms', 'whatsapp') THEN
        PERFORM core.msg_to_contact(e.tenant_id, st.kind, e.contact_id, left(crm.sequence_fill(coalesce(st.body, ''), e.contact_id), 1600),
          st.wa_template_id, st.wa_params, e.id::text || ':' || st.id::text);
        act_id := NULL;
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

      INSERT INTO crm.sequence_events (tenant_id, enrollment_id, step_id, kind, activity_id, variant_id, step_position)
        VALUES (e.tenant_id, e.id, st.id, st.kind, act_id, v_var, st.position);
      e.current_step := e.current_step + 1;
      UPDATE crm.sequence_enrollments SET current_step = e.current_step, next_run_at = now(), updated_at = now() WHERE id = e.id;
    END LOOP;
  END LOOP;
  RETURN json_build_object('tasks', tasks, 'emails', emails, 'finished', done, 'stopped', stopped);
END $function$;

-- Screen API: results for every email step of a sequence, plus each version's text.
CREATE OR REPLACE FUNCTION crm.sequence_learning(p_tenant UUID, p_sequence UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequences WHERE id = p_sequence AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sequence not found'; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object(
      'position', st.position, 'subject', st.subject,
      'versions', (SELECT json_agg(json_build_object(
          'id', r.variant_id, 'label', r.label, 'active', r.active, 'sent', r.sent, 'replied', r.replied, 'clicked', r.clicked, 'opened', r.opened,
          'subject', v.subject, 'body', v.body))
        FROM crm.step_variant_results(p_sequence, st.position) r
        LEFT JOIN crm.sequence_step_variants v ON v.id = r.variant_id)
    ) ORDER BY st.position)
    FROM crm.sequence_steps st WHERE st.sequence_id = p_sequence AND st.kind = 'email'), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION crm.add_step_variant(p_tenant UUID, p_sequence UUID, p_position INT, p_subject TEXT, p_body TEXT, p_label TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID; n INT;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.sequence_steps WHERE sequence_id = p_sequence AND tenant_id = p_tenant AND position = p_position AND kind = 'email') THEN
    RAISE EXCEPTION 'That email step was not found';
  END IF;
  IF length(btrim(coalesce(p_subject, ''))) = 0 THEN RAISE EXCEPTION 'Write a subject'; END IF;
  IF length(btrim(coalesce(p_body, ''))) = 0 THEN RAISE EXCEPTION 'Write the email'; END IF;
  SELECT count(*) INTO n FROM crm.sequence_step_variants WHERE sequence_id = p_sequence AND position = p_position;
  IF n >= 5 THEN RAISE EXCEPTION 'An email can have up to 6 versions'; END IF;
  INSERT INTO crm.sequence_step_variants (tenant_id, sequence_id, position, label, subject, body, created_by)
  VALUES (p_tenant, p_sequence, p_position,
          coalesce(nullif(left(btrim(coalesce(p_label, '')), 80), ''), 'Version ' || chr(66 + n)),
          left(btrim(p_subject), 200), left(p_body, 20000), auth.uid())
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION crm.set_step_variant_active(p_tenant UUID, p_variant UUID, p_active BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  UPDATE crm.sequence_step_variants SET active = coalesce(p_active, false) WHERE id = p_variant AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Version not found'; END IF;
  RETURN json_build_object('id', p_variant, 'active', coalesce(p_active, false));
END $$;

REVOKE ALL ON FUNCTION crm.sequence_learning(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION crm.add_step_variant(UUID, UUID, INT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION crm.set_step_variant_active(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.sequence_learning(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION crm.add_step_variant(UUID, UUID, INT, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION crm.set_step_variant_active(UUID, UUID, BOOLEAN) TO authenticated;
