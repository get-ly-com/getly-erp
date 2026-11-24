-- 896: School, four additions built on the existing learning schema (school_* RPCs, parent link, bus texts).
--   1. Messages to parents
--      * Announcements to a class, a year (school_classes.year_label) or the whole school, by email and/or text.
--        They also show on the parent link (public.school_parent_portal).
--      * Same-day absence alert: when a student is marked absent for today, their guardians get one message.
--        A per-school setting, off until switched on. learning.school_absence_alerts keeps one row per student
--        per day, so a student gets at most one alert a day however often the register is saved.
--      Both go through the existing senders: marketing.sends (transactional email) and the SMS queue
--      (marketing.sms_campaigns / sms_messages) to guardians who agreed to texts, the same way bus texts work
--      (migration 436). Demo companies: email is blocked by demo.block_outbound, texts stay in test mode.
--   2. End-of-year promotion: map each class to its next class or to "graduate", mark exceptions (repeat the year,
--      leave, or a different class), preview, then confirm. Every run is recorded with each student's move
--      (learning.school_promotion_runs / school_promotion_moves) and the latest run can be undone.
--      Graduates and leavers are kept in learning.school_leavers.
--   3. Behaviour log: merits and incidents with category, points, details and the action taken; parents can be
--      told by email/text and see shared entries on the parent link. Term totals show on the report card
--      (school_card_json gains a 'behaviour' key).
--   4. Student health record: allergies, conditions, medication with dosing, emergency information and nurse visits.
--      Private: only owners, admins and members the school names as a nurse can read or change it. The student's
--      own guardians see it read-only on their parent link. The class list shows teachers "has allergy: see nurse"
--      with no detail unless the viewer has health access.
-- New tables are read only through these functions: RLS is on and no table is granted to anon or authenticated.
-- Every DELETE and UPDATE has a WHERE clause (pg_safeupdate on the live API).

-- Tables -------------------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS learning.school_message_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  absence_alerts boolean NOT NULL DEFAULT false,
  alert_email boolean NOT NULL DEFAULT true,
  alert_sms boolean NOT NULL DEFAULT true,
  absence_note text CHECK (absence_note IS NULL OR char_length(absence_note) <= 300),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS learning.school_announcements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 200),
  body text NOT NULL CHECK (char_length(btrim(body)) BETWEEN 1 AND 5000),
  audience text NOT NULL CHECK (audience IN ('school', 'year', 'class')),
  year_label text CHECK (year_label IS NULL OR char_length(year_label) <= 120),
  class_id uuid REFERENCES learning.school_classes(id) ON DELETE CASCADE,
  send_email boolean NOT NULL DEFAULT true,
  send_sms boolean NOT NULL DEFAULT false,
  in_portal boolean NOT NULL DEFAULT true,
  students int NOT NULL DEFAULT 0,
  emails int NOT NULL DEFAULT 0,
  texts int NOT NULL DEFAULT 0,
  sent_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (audience <> 'year' OR year_label IS NOT NULL),
  CHECK (audience <> 'class' OR class_id IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS school_announcements_tenant_idx ON learning.school_announcements (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS school_announcements_class_idx ON learning.school_announcements (class_id);

CREATE TABLE IF NOT EXISTS learning.school_absence_alerts (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  day date NOT NULL,
  sent_at timestamptz NOT NULL DEFAULT now(),
  emails int NOT NULL DEFAULT 0,
  texts int NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, contact_id, day)
);
CREATE INDEX IF NOT EXISTS school_absence_alerts_contact_idx ON learning.school_absence_alerts (contact_id);

CREATE TABLE IF NOT EXISTS learning.school_promotion_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  label text CHECK (label IS NULL OR char_length(label) <= 120),
  promoted int NOT NULL DEFAULT 0,
  repeated int NOT NULL DEFAULT 0,
  graduated int NOT NULL DEFAULT 0,
  left_school int NOT NULL DEFAULT 0,
  plan jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  undone_at timestamptz,
  undone_by uuid
);
CREATE INDEX IF NOT EXISTS school_promotion_runs_tenant_idx ON learning.school_promotion_runs (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS learning.school_promotion_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES learning.school_promotion_runs(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('promote', 'repeat', 'graduate', 'leave')),
  from_class_id uuid,
  from_class text,
  to_class_id uuid,
  to_class text,
  roll_no text,
  enrolled_on date,
  created boolean NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS school_promotion_moves_run_idx ON learning.school_promotion_moves (run_id);
CREATE INDEX IF NOT EXISTS school_promotion_moves_contact_idx ON learning.school_promotion_moves (contact_id);

CREATE TABLE IF NOT EXISTS learning.school_leavers (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (reason IN ('graduated', 'left')),
  left_on date NOT NULL DEFAULT current_date,
  last_class text,
  run_id uuid REFERENCES learning.school_promotion_runs(id) ON DELETE SET NULL,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, contact_id)
);
CREATE INDEX IF NOT EXISTS school_leavers_contact_idx ON learning.school_leavers (contact_id);
CREATE INDEX IF NOT EXISTS school_leavers_run_idx ON learning.school_leavers (run_id);

CREATE TABLE IF NOT EXISTS learning.school_behaviour (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  class_id uuid REFERENCES learning.school_classes(id) ON DELETE SET NULL,
  kind text NOT NULL CHECK (kind IN ('merit', 'incident')),
  category text NOT NULL CHECK (char_length(btrim(category)) BETWEEN 1 AND 80),
  points int NOT NULL DEFAULT 1 CHECK (points BETWEEN 0 AND 100),
  happened_on date NOT NULL DEFAULT current_date,
  details text CHECK (details IS NULL OR char_length(details) <= 4000),
  action_taken text CHECK (action_taken IS NULL OR char_length(action_taken) <= 2000),
  share_with_parents boolean NOT NULL DEFAULT false,
  notified_at timestamptz,
  notified text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_behaviour_tenant_idx ON learning.school_behaviour (tenant_id, happened_on DESC);
CREATE INDEX IF NOT EXISTS school_behaviour_contact_idx ON learning.school_behaviour (contact_id, happened_on);
CREATE INDEX IF NOT EXISTS school_behaviour_class_idx ON learning.school_behaviour (class_id);

CREATE TABLE IF NOT EXISTS learning.school_nurses (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  added_by uuid DEFAULT auth.uid(),
  added_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS learning.school_health (
  contact_id uuid PRIMARY KEY REFERENCES crm.contacts(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  allergies text CHECK (allergies IS NULL OR char_length(allergies) <= 2000),
  allergy_severity text CHECK (allergy_severity IS NULL OR allergy_severity IN ('mild', 'moderate', 'severe')),
  conditions text CHECK (conditions IS NULL OR char_length(conditions) <= 2000),
  dietary text CHECK (dietary IS NULL OR char_length(dietary) <= 1000),
  blood_group text CHECK (blood_group IS NULL OR char_length(blood_group) <= 10),
  doctor text CHECK (doctor IS NULL OR char_length(doctor) <= 300),
  emergency_contact text CHECK (emergency_contact IS NULL OR char_length(emergency_contact) <= 300),
  emergency_phone text CHECK (emergency_phone IS NULL OR char_length(emergency_phone) <= 40),
  emergency_plan text CHECK (emergency_plan IS NULL OR char_length(emergency_plan) <= 2000),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_health_tenant_idx ON learning.school_health (tenant_id);

CREATE TABLE IF NOT EXISTS learning.school_medications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 200),
  dose text NOT NULL CHECK (char_length(btrim(dose)) BETWEEN 1 AND 200),
  schedule text CHECK (schedule IS NULL OR char_length(schedule) <= 200),
  instructions text CHECK (instructions IS NULL OR char_length(instructions) <= 1000),
  kept_at text CHECK (kept_at IS NULL OR char_length(kept_at) <= 200),
  starts_on date,
  ends_on date,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on)
);
CREATE INDEX IF NOT EXISTS school_medications_contact_idx ON learning.school_medications (contact_id);
CREATE INDEX IF NOT EXISTS school_medications_tenant_idx ON learning.school_medications (tenant_id);

CREATE TABLE IF NOT EXISTS learning.school_nurse_visits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  visited_at timestamptz NOT NULL DEFAULT now(),
  reason text NOT NULL CHECK (char_length(btrim(reason)) BETWEEN 1 AND 1000),
  treatment text CHECK (treatment IS NULL OR char_length(treatment) <= 2000),
  medication_given text CHECK (medication_given IS NULL OR char_length(medication_given) <= 500),
  outcome text NOT NULL DEFAULT 'back_to_class' CHECK (outcome IN ('back_to_class', 'rested', 'sent_home', 'hospital', 'other')),
  parent_informed boolean NOT NULL DEFAULT false,
  seen_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_nurse_visits_contact_idx ON learning.school_nurse_visits (contact_id, visited_at DESC);
CREATE INDEX IF NOT EXISTS school_nurse_visits_tenant_idx ON learning.school_nurse_visits (tenant_id, visited_at DESC);

ALTER TABLE learning.school_message_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_announcements ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_absence_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_promotion_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_promotion_moves ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_leavers ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_behaviour ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_nurses ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_health ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_medications ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_nurse_visits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.school_message_settings, learning.school_announcements, learning.school_absence_alerts,
  learning.school_promotion_runs, learning.school_promotion_moves, learning.school_leavers, learning.school_behaviour,
  learning.school_nurses, learning.school_health, learning.school_medications, learning.school_nurse_visits
  FROM PUBLIC, anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------------

-- Today in the school's own time zone
CREATE OR REPLACE FUNCTION learning.school_today(p_tenant uuid)
RETURNS date LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (now() AT TIME ZONE coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = p_tenant), 'UTC'))::date;
$$;

CREATE OR REPLACE FUNCTION learning.school_class_label(c learning.school_classes)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT c.name || coalesce(' ' || c.section, '');
$$;

-- Admin write gate: owners and admins, or anyone Access allows; an explicit Access deny always blocks
CREATE OR REPLACE FUNCTION learning.school_gate_admin(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  PERFORM access.check(p_tenant, true, coalesce(learning.school_role(p_tenant), '') IN ('owner', 'admin'), 'Only owners and admins can do that');
END $$;

-- Staff write gate: any member who is not a viewer
CREATE OR REPLACE FUNCTION learning.school_gate_staff(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'Student records are only open to school staff');
END $$;

-- Health access: owners, admins and members named as a school nurse
CREATE OR REPLACE FUNCTION learning.school_health_access(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(learning.school_role(p_tenant) IN ('owner', 'admin'), false)
    OR (learning.school_role(p_tenant) IS NOT NULL
        AND EXISTS (SELECT 1 FROM learning.school_nurses WHERE tenant_id = p_tenant AND user_id = auth.uid()));
$$;

CREATE OR REPLACE FUNCTION learning.school_health_require(p_tenant uuid, p_write boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF learning.school_role(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT learning.school_health_access(p_tenant) THEN
    RAISE EXCEPTION 'Health records are private. Only the school nurse and admins can open them.' USING ERRCODE = '42501';
  END IF;
  IF p_write THEN PERFORM access.check(p_tenant, false, true, 'Health records are private'); END IF;
END $$;

-- A student of this school: enrolled now, or a recorded leaver
CREATE OR REPLACE FUNCTION learning.school_is_student(p_tenant uuid, p_contact uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM learning.school_enrolments WHERE tenant_id = p_tenant AND contact_id = p_contact)
      OR EXISTS (SELECT 1 FROM learning.school_leavers WHERE tenant_id = p_tenant AND contact_id = p_contact);
$$;

-- Sends one message to every guardian of the given students, through the existing email and SMS queues.
-- Email goes to each distinct guardian address; texts only to guardians who agreed to texts (sms_consents),
-- and only when the school has an SMS connection. Never raises: a failed channel is skipped with a warning.
CREATE OR REPLACE FUNCTION learning.school_send_to_guardians(p_tenant uuid, p_students uuid[], p_label text,
  p_subject text, p_text text, p_sms text, p_email boolean, p_text_on boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_school text; v_html text; v_emails int := 0; v_texts int := 0; v_mode text; camp uuid;
BEGIN
  v_school := coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'School');
  IF coalesce(p_email, false) THEN
    BEGIN
      v_html := '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
        || '<p style="margin:0 0 16px;font-weight:600;">' || marketing.esc(p_subject) || '</p>'
        || '<p style="margin:0 0 16px;">' || replace(marketing.esc(p_text), E'\n', '<br>') || '</p>'
        || '</td></tr><tr><td style="padding:0 32px 24px;font-size:12px;color:#8a8a94;">' || marketing.esc(v_school) || '</td></tr></table></body></html>';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, contact_id, subject, text_body, html, created_by)
      SELECT DISTINCT ON (lower(gc.email)) p_tenant, 'transactional', 'email', lower(btrim(gc.email)), left(gc.name, 120), gc.id,
        left(p_subject, 200), p_text || E'\n\n' || v_school, v_html, auth.uid()
      FROM learning.school_guardian_students gs
      JOIN learning.school_guardians g ON g.id = gs.guardian_id
      JOIN crm.contacts gc ON gc.id = g.contact_id
      WHERE gs.tenant_id = p_tenant AND gs.contact_id = ANY (p_students)
        AND btrim(coalesce(gc.email, '')) ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      ORDER BY lower(gc.email), gc.id;
      GET DIAGNOSTICS v_emails = ROW_COUNT;
    EXCEPTION WHEN others THEN
      v_emails := 0;
      RAISE WARNING 'school email (%) skipped: %', p_label, SQLERRM;
    END;
  END IF;
  IF coalesce(p_text_on, false) AND EXISTS (SELECT 1 FROM marketing.sms_connections WHERE tenant_id = p_tenant) THEN
    BEGIN
      v_mode := coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = p_tenant), 'test');
      IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN v_mode := 'test'; END IF;
      INSERT INTO marketing.sms_campaigns (tenant_id, name, body, status, mode, launched_at, created_by)
      VALUES (p_tenant, left(p_label, 120), left(p_sms, 1000), 'sending', v_mode, now(), auth.uid())
      RETURNING id INTO camp;
      INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name)
      SELECT DISTINCT ON (k.phone) p_tenant, camp, k.phone, gc.name
      FROM learning.school_guardian_students gs
      JOIN learning.school_guardians g ON g.id = gs.guardian_id
      JOIN crm.contacts gc ON gc.id = g.contact_id
      JOIN marketing.sms_consents k ON k.tenant_id = p_tenant AND k.status = 'opted_in'
        AND k.phone = marketing.wa_phone(gc.phone, marketing.sms_cc(p_tenant))
      WHERE gs.tenant_id = p_tenant AND gs.contact_id = ANY (p_students)
      ON CONFLICT DO NOTHING;
      GET DIAGNOSTICS v_texts = ROW_COUNT;
      IF v_texts = 0 THEN DELETE FROM marketing.sms_campaigns WHERE id = camp; END IF;
    EXCEPTION WHEN others THEN
      v_texts := 0;
      RAISE WARNING 'school text (%) skipped: %', p_label, SQLERRM;
    END;
  END IF;
  RETURN jsonb_build_object('emails', v_emails, 'texts', v_texts);
END $$;

-- Who can be reached: guardians of these students with an email, and with an opted-in phone
CREATE OR REPLACE FUNCTION learning.school_reach(p_tenant uuid, p_students uuid[])
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'students', coalesce(cardinality(p_students), 0),
    'guardians', count(DISTINCT g.id),
    'emails', count(DISTINCT lower(btrim(gc.email))) FILTER (WHERE btrim(coalesce(gc.email, '')) ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    'texts', CASE WHEN EXISTS (SELECT 1 FROM marketing.sms_connections WHERE tenant_id = p_tenant) THEN count(DISTINCT k.phone) ELSE 0 END)
  FROM learning.school_guardian_students gs
  JOIN learning.school_guardians g ON g.id = gs.guardian_id
  JOIN crm.contacts gc ON gc.id = g.contact_id
  LEFT JOIN marketing.sms_consents k ON k.tenant_id = p_tenant AND k.status = 'opted_in'
    AND k.phone = marketing.wa_phone(gc.phone, marketing.sms_cc(p_tenant))
  WHERE gs.tenant_id = p_tenant AND gs.contact_id = ANY (p_students);
$$;

-- Students in an audience: everyone in an active class, a year, or one class
CREATE OR REPLACE FUNCTION learning.school_audience(p_tenant uuid, p_audience text, p_year text, p_class uuid)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT e.contact_id), '{}'::uuid[])
  FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
  WHERE e.tenant_id = p_tenant AND c.is_active
    AND CASE p_audience WHEN 'school' THEN true
                        WHEN 'year' THEN c.year_label = p_year
                        WHEN 'class' THEN c.id = p_class
                        ELSE false END;
$$;

-- 1. Messages to parents -------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION learning.school_messages(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_message_settings;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO s FROM learning.school_message_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'settings', jsonb_build_object('absence_alerts', coalesce(s.absence_alerts, false), 'alert_email', coalesce(s.alert_email, true),
       'alert_sms', coalesce(s.alert_sms, true), 'absence_note', s.absence_note),
    'sms_mode', (SELECT mode FROM marketing.sms_connections WHERE tenant_id = p_tenant),
    'reach', learning.school_reach(p_tenant, learning.school_audience(p_tenant, 'school', NULL, NULL)),
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', learning.school_class_label(c), 'year_label', c.year_label) ORDER BY c.name, c.section)
       FROM learning.school_classes c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::jsonb),
    'years', coalesce((SELECT jsonb_agg(DISTINCT c.year_label) FROM learning.school_classes c
       WHERE c.tenant_id = p_tenant AND c.is_active AND c.year_label IS NOT NULL), '[]'::jsonb),
    'announcements', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'audience', a.audience,
         'year_label', a.year_label, 'class_id', a.class_id, 'class', (SELECT learning.school_class_label(c) FROM learning.school_classes c WHERE c.id = a.class_id),
         'send_email', a.send_email, 'send_sms', a.send_sms, 'in_portal', a.in_portal, 'students', a.students, 'emails', a.emails, 'texts', a.texts,
         'sent_at', a.sent_at, 'by', hr.member_name(a.created_by), 'created_at', a.created_at) ORDER BY a.created_at DESC)
       FROM (SELECT * FROM learning.school_announcements WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) a), '[]'::jsonb),
    'absence_alerts', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', x.contact_id, 'name', k.name, 'day', x.day, 'sent_at', x.sent_at,
         'emails', x.emails, 'texts', x.texts) ORDER BY x.sent_at DESC)
       FROM (SELECT * FROM learning.school_absence_alerts WHERE tenant_id = p_tenant AND day >= current_date - 14 ORDER BY sent_at DESC LIMIT 200) x
       JOIN crm.contacts k ON k.id = x.contact_id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_message_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  INSERT INTO learning.school_message_settings (tenant_id, absence_alerts, alert_email, alert_sms, absence_note, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'absence_alerts')::boolean, false), coalesce((p_data->>'alert_email')::boolean, true),
    coalesce((p_data->>'alert_sms')::boolean, true), nullif(btrim(p_data->>'absence_note'), ''), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET absence_alerts = excluded.absence_alerts, alert_email = excluded.alert_email,
    alert_sms = excluded.alert_sms, absence_note = excluded.absence_note, updated_by = excluded.updated_by, updated_at = now();
  RETURN learning.school_messages(p_tenant) -> 'settings';
END $$;

-- How many students and guardians an announcement would reach, before it is sent
CREATE OR REPLACE FUNCTION learning.school_announcement_preview(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_aud text := coalesce(p_data->>'audience', 'school'); v_class uuid := nullif(p_data->>'class_id', '')::uuid;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF v_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN learning.school_reach(p_tenant, learning.school_audience(p_tenant, v_aud, nullif(btrim(p_data->>'year_label'), ''), v_class));
END $$;

CREATE OR REPLACE FUNCTION learning.school_announcement_send(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_aud text := coalesce(p_data->>'audience', 'school');
  v_year text := nullif(btrim(p_data->>'year_label'), '');
  v_class uuid := nullif(p_data->>'class_id', '')::uuid;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_body text := btrim(coalesce(p_data->>'body', ''));
  v_email boolean := coalesce((p_data->>'send_email')::boolean, true);
  v_sms boolean := coalesce((p_data->>'send_sms')::boolean, false);
  v_portal boolean := coalesce((p_data->>'in_portal')::boolean, true);
  v_students uuid[]; v_id uuid; r jsonb; v_school text;
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  IF v_aud NOT IN ('school', 'year', 'class') THEN RAISE EXCEPTION 'Choose who the message is for'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the message a title'; END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write the message'; END IF;
  IF v_aud = 'year' AND v_year IS NULL THEN RAISE EXCEPTION 'Choose the year'; END IF;
  IF v_aud = 'class' AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the class'; END IF;
  IF NOT (v_email OR v_sms OR v_portal) THEN RAISE EXCEPTION 'Pick at least one way to send it'; END IF;
  v_students := learning.school_audience(p_tenant, v_aud, v_year, CASE WHEN v_aud = 'class' THEN v_class END);
  IF cardinality(v_students) = 0 THEN RAISE EXCEPTION 'There are no students in that group yet'; END IF;
  INSERT INTO learning.school_announcements (tenant_id, title, body, audience, year_label, class_id, send_email, send_sms, in_portal, students, sent_at)
  VALUES (p_tenant, v_title, v_body, v_aud, CASE WHEN v_aud = 'year' THEN v_year END, CASE WHEN v_aud = 'class' THEN v_class END,
    v_email, v_sms, v_portal, cardinality(v_students), now())
  RETURNING id INTO v_id;
  v_school := coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'School');
  r := learning.school_send_to_guardians(p_tenant, v_students, 'School message: ' || v_title, v_title, v_body,
    v_school || ': ' || v_title || '. ' || v_body, v_email, v_sms);
  UPDATE learning.school_announcements SET emails = (r->>'emails')::int, texts = (r->>'texts')::int WHERE id = v_id;
  RETURN jsonb_build_object('id', v_id, 'students', cardinality(v_students)) || r;
END $$;

-- Takes an announcement off the parent link and the list. Emails and texts already sent cannot be recalled.
CREATE OR REPLACE FUNCTION learning.school_announcement_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  DELETE FROM learning.school_announcements WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Same-day absence alert, fired by the register. Never blocks the register.
CREATE OR REPLACE FUNCTION learning.school_absence_alert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_message_settings; n int; v_child text; v_school text; v_text text; r jsonb;
BEGIN
  IF NEW.status <> 'absent' THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'absent' THEN RETURN NEW; END IF;
  SELECT * INTO s FROM learning.school_message_settings WHERE tenant_id = NEW.tenant_id;
  IF NOT coalesce(s.absence_alerts, false) OR NOT (s.alert_email OR s.alert_sms) THEN RETURN NEW; END IF;
  BEGIN
    IF NEW.day <> learning.school_today(NEW.tenant_id) THEN RETURN NEW; END IF;
    IF NOT EXISTS (SELECT 1 FROM learning.school_guardian_students WHERE tenant_id = NEW.tenant_id AND contact_id = NEW.contact_id) THEN RETURN NEW; END IF;
    INSERT INTO learning.school_absence_alerts (tenant_id, contact_id, day) VALUES (NEW.tenant_id, NEW.contact_id, NEW.day)
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n = 0 THEN RETURN NEW; END IF;   -- already alerted today
    v_child := coalesce((SELECT name FROM crm.contacts WHERE id = NEW.contact_id), 'Your child');
    v_school := coalesce((SELECT name FROM public.tenants WHERE id = NEW.tenant_id), 'School');
    v_text := v_child || ' was marked absent at ' || v_school || ' today (' || to_char(NEW.day, 'DD Mon YYYY') || '). '
      || 'If you did not expect this, please contact the school.' || coalesce(' ' || nullif(btrim(s.absence_note), ''), '');
    r := learning.school_send_to_guardians(NEW.tenant_id, ARRAY[NEW.contact_id], left('Absence: ' || v_child || ', ' || NEW.day, 120),
      v_child || ' is absent today', v_text, v_school || ': ' || v_text, s.alert_email, s.alert_sms);
    IF coalesce((r->>'emails')::int, 0) + coalesce((r->>'texts')::int, 0) = 0 THEN
      DELETE FROM learning.school_absence_alerts WHERE tenant_id = NEW.tenant_id AND contact_id = NEW.contact_id AND day = NEW.day;
    ELSE
      UPDATE learning.school_absence_alerts SET emails = (r->>'emails')::int, texts = (r->>'texts')::int
      WHERE tenant_id = NEW.tenant_id AND contact_id = NEW.contact_id AND day = NEW.day;
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'school absence alert skipped: %', SQLERRM;
  END;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS school_absence_alert ON learning.school_attendance;
CREATE TRIGGER school_absence_alert AFTER INSERT OR UPDATE OF status ON learning.school_attendance
  FOR EACH ROW WHEN (NEW.status = 'absent') EXECUTE FUNCTION learning.school_absence_alert();

-- 2. End-of-year promotion -----------------------------------------------------------------------------------------
-- p_plan: { "label": "2026 to 2027",
--           "classes": [ { "from": class id, "to": class id | null, "graduate": true|false } ],
--           "exceptions": [ { "contact_id": id, "from": class id (optional), "action": "promote"|"repeat"|"graduate"|"leave", "to": class id } ] }
-- A class with no "to" and no "graduate" is left as it is.

CREATE OR REPLACE FUNCTION learning.school_promotion_compute(p_tenant uuid, p_plan jsonb)
RETURNS TABLE (contact_id uuid, name text, roll_no text, enrolled_on date, from_class_id uuid, from_class text,
               action text, to_class_id uuid, to_class text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
#variable_conflict use_column
DECLARE x jsonb; v_bad text;
BEGIN
  -- Check the plan
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_plan->'classes', '[]'::jsonb)) LOOP
    IF NOT EXISTS (SELECT 1 FROM learning.school_classes c WHERE c.id = nullif(x->>'from', '')::uuid AND c.tenant_id = p_tenant) THEN RAISE EXCEPTION 'A class in the plan was not found'; END IF;
    IF nullif(x->>'to', '') IS NOT NULL THEN
      IF NOT EXISTS (SELECT 1 FROM learning.school_classes c WHERE c.id = (x->>'to')::uuid AND c.tenant_id = p_tenant) THEN RAISE EXCEPTION 'A next class in the plan was not found'; END IF;
      IF x->>'to' = x->>'from' THEN RAISE EXCEPTION 'A class cannot move into itself. Leave it as it is instead.'; END IF;
      IF coalesce((x->>'graduate')::boolean, false) THEN RAISE EXCEPTION 'Choose a next class or graduate, not both'; END IF;
    END IF;
  END LOOP;
  SELECT string_agg(f, ', ') INTO v_bad FROM (SELECT x2->>'from' f FROM jsonb_array_elements(coalesce(p_plan->'classes', '[]'::jsonb)) x2 GROUP BY 1 HAVING count(*) > 1) d;
  IF v_bad IS NOT NULL THEN RAISE EXCEPTION 'Each class can appear only once in the plan'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_plan->'exceptions', '[]'::jsonb)) LOOP
    IF coalesce(x->>'action', '') NOT IN ('promote', 'repeat', 'graduate', 'leave') THEN RAISE EXCEPTION 'Unknown choice for a student'; END IF;
    IF nullif(x->>'to', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes c WHERE c.id = (x->>'to')::uuid AND c.tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'A class chosen for a student was not found';
    END IF;
  END LOOP;

  RETURN QUERY
  WITH cls AS (
    SELECT (y->>'from')::uuid AS f, nullif(y->>'to', '')::uuid AS t, coalesce((y->>'graduate')::boolean, false) AS g
    FROM jsonb_array_elements(coalesce(p_plan->'classes', '[]'::jsonb)) y),
  ex AS (
    SELECT DISTINCT ON (nullif(y->>'contact_id', '')::uuid, nullif(y->>'from', '')::uuid)
      nullif(y->>'contact_id', '')::uuid AS xc, nullif(y->>'from', '')::uuid AS f, y->>'action' AS a, nullif(y->>'to', '')::uuid AS t
    FROM jsonb_array_elements(coalesce(p_plan->'exceptions', '[]'::jsonb)) y),
  base AS (
    SELECT e.contact_id AS cid, k.name AS kname, e.roll_no AS roll, e.enrolled_on AS eon, c.id AS fid, learning.school_class_label(c) AS fname,
      coalesce(ex1.a, ex0.a, CASE WHEN cls.g THEN 'graduate' ELSE 'promote' END) AS act,
      coalesce(ex1.t, ex0.t, cls.t) AS tid
    FROM cls
    JOIN learning.school_enrolments e ON e.class_id = cls.f AND e.tenant_id = p_tenant
    JOIN learning.school_classes c ON c.id = e.class_id
    JOIN crm.contacts k ON k.id = e.contact_id
    LEFT JOIN ex ex1 ON ex1.xc = e.contact_id AND ex1.f = e.class_id
    LEFT JOIN ex ex0 ON ex0.xc = e.contact_id AND ex0.f IS NULL
    WHERE cls.t IS NOT NULL OR cls.g)
  SELECT b.cid, b.kname, b.roll, b.eon, b.fid, b.fname, b.act,
    CASE WHEN b.act = 'promote' THEN b.tid END,
    CASE WHEN b.act = 'promote' THEN (SELECT learning.school_class_label(c2) FROM learning.school_classes c2 WHERE c2.id = b.tid) END
  FROM base b
  ORDER BY b.fname, b.roll NULLS LAST, b.kname;
END $$;

CREATE OR REPLACE FUNCTION learning.school_promotion_preview(p_tenant uuid, p_plan jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_rows jsonb; v_missing int;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  SELECT coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) INTO v_rows FROM learning.school_promotion_compute(p_tenant, p_plan) r;
  SELECT count(*) INTO v_missing FROM jsonb_array_elements(v_rows) r WHERE r->>'action' = 'promote' AND r->>'to_class_id' IS NULL;
  RETURN jsonb_build_object(
    'rows', v_rows,
    'counts', jsonb_build_object(
      'promote', (SELECT count(*) FROM jsonb_array_elements(v_rows) r WHERE r->>'action' = 'promote'),
      'repeat', (SELECT count(*) FROM jsonb_array_elements(v_rows) r WHERE r->>'action' = 'repeat'),
      'graduate', (SELECT count(*) FROM jsonb_array_elements(v_rows) r WHERE r->>'action' = 'graduate'),
      'leave', (SELECT count(*) FROM jsonb_array_elements(v_rows) r WHERE r->>'action' = 'leave')),
    'missing_class', v_missing,
    -- Each class that receives students: who is staying in it and who joins
    'targets', coalesce((SELECT jsonb_agg(jsonb_build_object('class_id', t.id, 'class', learning.school_class_label(t),
        'joining', (SELECT count(*) FROM jsonb_array_elements(v_rows) r WHERE (r->>'to_class_id')::uuid = t.id),
        'staying', (SELECT count(*) FROM learning.school_enrolments e WHERE e.class_id = t.id
            AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_rows) r WHERE (r->>'from_class_id')::uuid = t.id
              AND (r->>'contact_id')::uuid = e.contact_id AND r->>'action' <> 'repeat'))) ORDER BY t.name, t.section)
      FROM learning.school_classes t WHERE t.tenant_id = p_tenant
        AND t.id IN (SELECT (r->>'to_class_id')::uuid FROM jsonb_array_elements(v_rows) r WHERE r->>'to_class_id' IS NOT NULL)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_promotion_apply(p_tenant uuid, p_plan jsonb, p_confirm boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_run uuid; v_total int; v_today date := learning.school_today(p_tenant);
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Check the preview and confirm first'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_promotion_compute(p_tenant, p_plan) r WHERE r.action = 'promote' AND r.to_class_id IS NULL) THEN
    RAISE EXCEPTION 'Some students have no next class. Choose one or mark them as repeating, graduating or leaving.';
  END IF;
  INSERT INTO learning.school_promotion_runs (tenant_id, label, plan)
  VALUES (p_tenant, nullif(btrim(left(p_plan->>'label', 120)), ''), p_plan) RETURNING id INTO v_run;
  INSERT INTO learning.school_promotion_moves (tenant_id, run_id, contact_id, action, from_class_id, from_class, to_class_id, to_class, roll_no, enrolled_on)
  SELECT p_tenant, v_run, r.contact_id, r.action, r.from_class_id, r.from_class, r.to_class_id, r.to_class, r.roll_no, r.enrolled_on
  FROM learning.school_promotion_compute(p_tenant, p_plan) r;
  GET DIAGNOSTICS v_total = ROW_COUNT;
  IF v_total = 0 THEN RAISE EXCEPTION 'Nothing to change. Choose a next class or graduate for at least one class with students.'; END IF;

  -- Everyone who moves on leaves their old class first, so Year 1 to Year 2 and Year 2 to Year 3 can run together
  DELETE FROM learning.school_enrolments e USING learning.school_promotion_moves m
  WHERE m.run_id = v_run AND m.action <> 'repeat' AND e.tenant_id = p_tenant AND e.class_id = m.from_class_id AND e.contact_id = m.contact_id;

  WITH ins AS (
    INSERT INTO learning.school_enrolments (tenant_id, class_id, contact_id, roll_no, enrolled_on)
    SELECT DISTINCT ON (m.to_class_id, m.contact_id) p_tenant, m.to_class_id, m.contact_id, m.roll_no, v_today
    FROM learning.school_promotion_moves m WHERE m.run_id = v_run AND m.action = 'promote'
    ON CONFLICT (class_id, contact_id) DO NOTHING
    RETURNING class_id, contact_id)
  UPDATE learning.school_promotion_moves m SET created = true FROM ins
  WHERE m.run_id = v_run AND m.action = 'promote' AND m.to_class_id = ins.class_id AND m.contact_id = ins.contact_id;

  -- Graduates and leavers who are no longer in any class
  INSERT INTO learning.school_leavers (tenant_id, contact_id, reason, left_on, last_class, run_id)
  SELECT DISTINCT ON (m.contact_id) p_tenant, m.contact_id, CASE m.action WHEN 'graduate' THEN 'graduated' ELSE 'left' END, v_today, m.from_class, v_run
  FROM learning.school_promotion_moves m
  WHERE m.run_id = v_run AND m.action IN ('graduate', 'leave')
    AND NOT EXISTS (SELECT 1 FROM learning.school_enrolments e WHERE e.tenant_id = p_tenant AND e.contact_id = m.contact_id)
  ON CONFLICT (tenant_id, contact_id) DO UPDATE SET reason = excluded.reason, left_on = excluded.left_on,
    last_class = excluded.last_class, run_id = excluded.run_id, created_by = auth.uid(), created_at = now();

  UPDATE learning.school_promotion_runs SET
    promoted = (SELECT count(*) FROM learning.school_promotion_moves WHERE run_id = v_run AND action = 'promote'),
    repeated = (SELECT count(*) FROM learning.school_promotion_moves WHERE run_id = v_run AND action = 'repeat'),
    graduated = (SELECT count(*) FROM learning.school_promotion_moves WHERE run_id = v_run AND action = 'graduate'),
    left_school = (SELECT count(*) FROM learning.school_promotion_moves WHERE run_id = v_run AND action = 'leave')
  WHERE id = v_run;
  RETURN (SELECT jsonb_build_object('id', r.id, 'promoted', r.promoted, 'repeated', r.repeated, 'graduated', r.graduated, 'left', r.left_school)
          FROM learning.school_promotion_runs r WHERE r.id = v_run);
END $$;

-- Undo the latest run: students go back to the classes they were in, leavers made by the run are removed
CREATE OR REPLACE FUNCTION learning.school_promotion_undo(p_tenant uuid, p_run uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r learning.school_promotion_runs; n int;
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  SELECT * INTO r FROM learning.school_promotion_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.undone_at IS NOT NULL THEN RAISE EXCEPTION 'This run was already undone'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_promotion_runs WHERE tenant_id = p_tenant AND undone_at IS NULL AND created_at > r.created_at) THEN
    RAISE EXCEPTION 'Only the latest run can be undone. Undo the later run first.';
  END IF;
  DELETE FROM learning.school_enrolments e USING learning.school_promotion_moves m
  WHERE m.run_id = p_run AND m.action = 'promote' AND m.created AND e.tenant_id = p_tenant AND e.class_id = m.to_class_id AND e.contact_id = m.contact_id;
  INSERT INTO learning.school_enrolments (tenant_id, class_id, contact_id, roll_no, enrolled_on)
  SELECT p_tenant, m.from_class_id, m.contact_id, m.roll_no, coalesce(m.enrolled_on, current_date)
  FROM learning.school_promotion_moves m JOIN learning.school_classes c ON c.id = m.from_class_id AND c.tenant_id = p_tenant
  WHERE m.run_id = p_run AND m.action <> 'repeat'
  ON CONFLICT (class_id, contact_id) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  DELETE FROM learning.school_leavers WHERE tenant_id = p_tenant AND run_id = p_run;
  UPDATE learning.school_promotion_runs SET undone_at = now(), undone_by = auth.uid() WHERE id = p_run;
  RETURN jsonb_build_object('restored', n);
END $$;

CREATE OR REPLACE FUNCTION learning.school_promotions(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', learning.school_class_label(c), 'year_label', c.year_label, 'is_active', c.is_active,
        'students', (SELECT count(*) FROM learning.school_enrolments e WHERE e.class_id = c.id)) ORDER BY c.is_active DESC, c.year_label NULLS LAST, c.name, c.section)
      FROM learning.school_classes c WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'label', r.label, 'promoted', r.promoted, 'repeated', r.repeated, 'graduated', r.graduated,
        'left', r.left_school, 'by', hr.member_name(r.created_by), 'created_at', r.created_at, 'undone_at', r.undone_at, 'undone_by', hr.member_name(r.undone_by))
        ORDER BY r.created_at DESC)
      FROM learning.school_promotion_runs r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'leavers', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', l.contact_id, 'name', k.name, 'reason', l.reason, 'left_on', l.left_on,
        'last_class', l.last_class) ORDER BY l.left_on DESC, k.name)
      FROM (SELECT * FROM learning.school_leavers WHERE tenant_id = p_tenant ORDER BY left_on DESC LIMIT 300) l JOIN crm.contacts k ON k.id = l.contact_id), '[]'::jsonb));
END $$;

-- The audit of one run: each student's move
CREATE OR REPLACE FUNCTION learning.school_promotion_run(p_tenant uuid, p_run uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_promotion_runs WHERE id = p_run AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', m.contact_id, 'name', k.name, 'action', m.action, 'from_class', m.from_class,
      'to_class', m.to_class, 'roll_no', m.roll_no) ORDER BY m.from_class, m.roll_no NULLS LAST, k.name)
    FROM learning.school_promotion_moves m JOIN crm.contacts k ON k.id = m.contact_id WHERE m.run_id = p_run), '[]'::jsonb);
END $$;

-- 3. Behaviour log -------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION learning.school_behaviour(p_tenant uuid, p_class uuid DEFAULT NULL, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_from date := coalesce(p_from, current_date - 30); v_to date := coalesce(p_to, current_date); v_admin boolean;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF p_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_admin := learning.school_role(p_tenant) IN ('owner', 'admin');
  RETURN jsonb_build_object(
    'can_admin', v_admin,
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', learning.school_class_label(c)) ORDER BY c.name, c.section)
      FROM learning.school_classes c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::jsonb),
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'class_id', e.class_id, 'roll_no', e.roll_no) ORDER BY e.roll_no NULLS LAST, k.name)
      FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id JOIN learning.school_classes c ON c.id = e.class_id
      WHERE e.tenant_id = p_tenant AND c.is_active AND (p_class IS NULL OR e.class_id = p_class)), '[]'::jsonb),
    'entries', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'contact_id', b.contact_id, 'name', k.name, 'class_id', b.class_id,
        'class', (SELECT learning.school_class_label(c) FROM learning.school_classes c WHERE c.id = b.class_id),
        'kind', b.kind, 'category', b.category, 'points', b.points, 'happened_on', b.happened_on, 'details', b.details, 'action_taken', b.action_taken,
        'share_with_parents', b.share_with_parents, 'notified_at', b.notified_at, 'notified', b.notified, 'by', hr.member_name(b.created_by),
        'can_edit', v_admin OR b.created_by = auth.uid()) ORDER BY b.happened_on DESC, b.created_at DESC)
      FROM (SELECT * FROM learning.school_behaviour x WHERE x.tenant_id = p_tenant AND x.happened_on BETWEEN v_from AND v_to
              AND (p_class IS NULL OR x.class_id = p_class
                   OR x.contact_id IN (SELECT e.contact_id FROM learning.school_enrolments e WHERE e.class_id = p_class))
            ORDER BY x.happened_on DESC, x.created_at DESC LIMIT 500) b
      JOIN crm.contacts k ON k.id = b.contact_id), '[]'::jsonb),
    'totals', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', t.contact_id, 'name', k.name, 'merits', t.merits, 'merit_points', t.merit_points,
        'incidents', t.incidents, 'incident_points', t.incident_points, 'net', t.merit_points - t.incident_points) ORDER BY t.merit_points - t.incident_points DESC, k.name)
      FROM (SELECT x.contact_id, count(*) FILTER (WHERE x.kind = 'merit') AS merits, coalesce(sum(x.points) FILTER (WHERE x.kind = 'merit'), 0) AS merit_points,
                   count(*) FILTER (WHERE x.kind = 'incident') AS incidents, coalesce(sum(x.points) FILTER (WHERE x.kind = 'incident'), 0) AS incident_points
            FROM learning.school_behaviour x WHERE x.tenant_id = p_tenant AND x.happened_on BETWEEN v_from AND v_to
              AND (p_class IS NULL OR x.class_id = p_class
                   OR x.contact_id IN (SELECT e.contact_id FROM learning.school_enrolments e WHERE e.class_id = p_class))
            GROUP BY x.contact_id) t JOIN crm.contacts k ON k.id = t.contact_id), '[]'::jsonb),
    'categories', coalesce((SELECT jsonb_agg(DISTINCT jsonb_build_object('kind', x.kind, 'category', x.category))
      FROM learning.school_behaviour x WHERE x.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_behaviour_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id uuid := nullif(p_data->>'id', '')::uuid; b learning.school_behaviour;
  v_contact uuid := nullif(p_data->>'contact_id', '')::uuid;
  v_class uuid := nullif(p_data->>'class_id', '')::uuid;
  v_kind text := coalesce(p_data->>'kind', 'merit');
  v_points int := coalesce(nullif(p_data->>'points', '')::int, 1);
  v_notify boolean := coalesce((p_data->>'notify')::boolean, false);
  v_share boolean := coalesce((p_data->>'share_with_parents')::boolean, false) OR v_notify;
  v_child text; v_school text; v_subject text; v_text text; r jsonb; v_note text := NULL;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  IF v_kind NOT IN ('merit', 'incident') THEN RAISE EXCEPTION 'Choose merit or incident'; END IF;
  IF coalesce(btrim(p_data->>'category'), '') = '' THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_points < 0 OR v_points > 100 THEN RAISE EXCEPTION 'Points must be between 0 and 100'; END IF;
  IF nullif(p_data->>'happened_on', '')::date > current_date + 1 THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF v_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_id IS NULL THEN
    IF v_contact IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_enrolments WHERE tenant_id = p_tenant AND contact_id = v_contact) THEN
      RAISE EXCEPTION 'Choose a student who is in a class';
    END IF;
    v_class := coalesce(v_class, (SELECT e.class_id FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
                                   WHERE e.tenant_id = p_tenant AND e.contact_id = v_contact ORDER BY c.is_active DESC, e.enrolled_on DESC LIMIT 1));
    INSERT INTO learning.school_behaviour (tenant_id, contact_id, class_id, kind, category, points, happened_on, details, action_taken, share_with_parents)
    VALUES (p_tenant, v_contact, v_class, v_kind, btrim(p_data->>'category'), v_points, coalesce(nullif(p_data->>'happened_on', '')::date, current_date),
      nullif(btrim(p_data->>'details'), ''), nullif(btrim(p_data->>'action_taken'), ''), v_share)
    RETURNING * INTO b;
  ELSE
    SELECT * INTO b FROM learning.school_behaviour WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF b.created_by IS DISTINCT FROM auth.uid() AND learning.school_role(p_tenant) NOT IN ('owner', 'admin') THEN
      RAISE EXCEPTION 'Only the person who recorded this, or an admin, can change it';
    END IF;
    UPDATE learning.school_behaviour SET kind = v_kind, category = btrim(p_data->>'category'), points = v_points,
      class_id = coalesce(v_class, class_id), happened_on = coalesce(nullif(p_data->>'happened_on', '')::date, happened_on),
      details = nullif(btrim(p_data->>'details'), ''), action_taken = nullif(btrim(p_data->>'action_taken'), ''),
      share_with_parents = v_share OR notified_at IS NOT NULL, updated_at = now()
    WHERE id = v_id RETURNING * INTO b;
  END IF;

  IF v_notify AND b.notified_at IS NULL THEN
    v_child := coalesce((SELECT name FROM crm.contacts WHERE id = b.contact_id), 'Your child');
    v_school := coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'School');
    v_subject := CASE b.kind WHEN 'merit' THEN v_child || ' earned a merit' ELSE 'A note about ' || v_child || '''s behaviour' END;
    v_text := CASE b.kind WHEN 'merit' THEN v_child || ' earned a merit for ' || lower(b.category)
                ELSE v_child || ' was involved in an incident: ' || lower(b.category) END
      || ' on ' || to_char(b.happened_on, 'DD Mon YYYY') || '.'
      || coalesce(E'\n\n' || b.details, '') || coalesce(E'\n\nWhat we did: ' || b.action_taken, '')
      || CASE WHEN b.kind = 'incident' THEN E'\n\nPlease contact the school if you would like to talk about it.' ELSE '' END;
    r := learning.school_send_to_guardians(p_tenant, ARRAY[b.contact_id], left('Behaviour: ' || v_child || ', ' || b.category, 120),
      v_subject, v_text, v_school || ': ' || v_subject || '. ' || left(coalesce(b.details, b.category), 300), true, true);
    IF coalesce((r->>'emails')::int, 0) + coalesce((r->>'texts')::int, 0) > 0 THEN
      v_note := concat_ws(', ', CASE WHEN (r->>'emails')::int > 0 THEN (r->>'emails') || ' email' END, CASE WHEN (r->>'texts')::int > 0 THEN (r->>'texts') || ' text' END);
      UPDATE learning.school_behaviour SET notified_at = now(), notified = v_note, share_with_parents = true WHERE id = b.id;
    ELSE
      v_note := 'nobody to send to';
    END IF;
  END IF;
  RETURN jsonb_build_object('id', b.id, 'notified', v_note);
END $$;

CREATE OR REPLACE FUNCTION learning.school_behaviour_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b learning.school_behaviour;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  SELECT * INTO b FROM learning.school_behaviour WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.created_by IS DISTINCT FROM auth.uid() AND learning.school_role(p_tenant) NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only the person who recorded this, or an admin, can delete it';
  END IF;
  DELETE FROM learning.school_behaviour WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- Term totals for the report card (and the parent link through school_card_json)
CREATE OR REPLACE FUNCTION learning.school_behaviour_totals(p_tenant uuid, p_contact uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN count(*) = 0 THEN NULL ELSE jsonb_build_object(
    'merits', count(*) FILTER (WHERE kind = 'merit'), 'merit_points', coalesce(sum(points) FILTER (WHERE kind = 'merit'), 0),
    'incidents', count(*) FILTER (WHERE kind = 'incident'), 'incident_points', coalesce(sum(points) FILTER (WHERE kind = 'incident'), 0)) END
  FROM learning.school_behaviour
  WHERE tenant_id = p_tenant AND contact_id = p_contact
    AND happened_on >= coalesce(p_from, '-infinity'::date) AND happened_on <= coalesce(p_to, 'infinity'::date);
$$;

-- Same as before plus a 'behaviour' key
CREATE OR REPLACE FUNCTION learning.school_card_json(p_tenant uuid, p_contact uuid, p_term uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  WITH t AS (SELECT * FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant),
  sub AS (
    SELECT s.name, s.max_marks, s.position, m.marks, m.grade, m.comment
    FROM learning.school_subjects s JOIN learning.school_marks m ON m.subject_id = s.id AND m.term_id = p_term AND m.contact_id = p_contact
    WHERE s.tenant_id = p_tenant),
  att AS (
    SELECT count(*) AS days, count(*) FILTER (WHERE a.status IN ('present', 'late')) AS present, count(*) FILTER (WHERE a.status = 'absent') AS absent
    FROM learning.school_attendance a, t
    WHERE a.tenant_id = p_tenant AND a.contact_id = p_contact
      AND a.day >= coalesce(t.starts_on, '-infinity'::date) AND a.day <= coalesce(t.ends_on, 'infinity'::date))
  SELECT jsonb_build_object(
    'term', (SELECT jsonb_build_object('id', id, 'name', name, 'starts_on', starts_on, 'ends_on', ends_on) FROM t),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'max_marks', max_marks, 'marks', marks, 'grade', grade, 'comment', comment) ORDER BY position, name) FROM sub), '[]'::jsonb),
    'total', (SELECT sum(marks) FROM sub), 'out_of', (SELECT sum(max_marks) FROM sub WHERE marks IS NOT NULL),
    'percent', (SELECT round(100 * sum(marks) / nullif(sum(max_marks) FILTER (WHERE marks IS NOT NULL), 0), 1) FROM sub),
    'grade', (SELECT learning.school_grade(100 * sum(marks) / nullif(sum(max_marks) FILTER (WHERE marks IS NOT NULL), 0)) FROM sub),
    'attendance', (SELECT jsonb_build_object('days', days, 'present', present, 'absent', absent) FROM att),
    'behaviour', (SELECT learning.school_behaviour_totals(p_tenant, p_contact, t.starts_on, t.ends_on) FROM t));
$function$;

-- Report cards stay open for graduates and leavers (same as before otherwise)
CREATE OR REPLACE FUNCTION learning.school_report_card(p_tenant uuid, p_contact uuid, p_term uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $function$
DECLARE k crm.contacts;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO k FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT learning.school_is_student(p_tenant, p_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN learning.school_card_json(p_tenant, p_contact, p_term) || jsonb_build_object(
    'school', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'student', jsonb_build_object('id', k.id, 'name', k.name),
    'classes', (SELECT jsonb_agg(c.name || coalesce(' ' || c.section, '') || coalesce(' · ' || e.roll_no, '')) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.contact_id = p_contact AND e.tenant_id = p_tenant),
    'teacher', (SELECT string_agg(DISTINCT c.teacher, ', ') FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.contact_id = p_contact AND e.tenant_id = p_tenant));
END; $function$;

-- 4. Student health record -----------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION learning.school_health_json(p_tenant uuid, p_contact uuid, p_for_parent boolean)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'record', (SELECT jsonb_build_object('allergies', h.allergies, 'allergy_severity', h.allergy_severity, 'conditions', h.conditions,
        'dietary', h.dietary, 'blood_group', h.blood_group, 'doctor', h.doctor, 'emergency_contact', h.emergency_contact,
        'emergency_phone', h.emergency_phone, 'emergency_plan', h.emergency_plan, 'updated_at', h.updated_at,
        'updated_by', CASE WHEN p_for_parent THEN NULL ELSE hr.member_name(h.updated_by) END)
      FROM learning.school_health h WHERE h.contact_id = p_contact AND h.tenant_id = p_tenant),
    'medications', coalesce((SELECT jsonb_agg(jsonb_build_object('id', CASE WHEN p_for_parent THEN NULL ELSE m.id END, 'name', m.name, 'dose', m.dose,
        'schedule', m.schedule, 'instructions', m.instructions, 'kept_at', m.kept_at, 'starts_on', m.starts_on, 'ends_on', m.ends_on) ORDER BY m.name)
      FROM learning.school_medications m WHERE m.contact_id = p_contact AND m.tenant_id = p_tenant
        AND (NOT p_for_parent OR m.ends_on IS NULL OR m.ends_on >= current_date)), '[]'::jsonb),
    'visits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', CASE WHEN p_for_parent THEN NULL ELSE v.id END, 'visited_at', v.visited_at, 'reason', v.reason,
        'treatment', v.treatment, 'medication_given', v.medication_given, 'outcome', v.outcome, 'parent_informed', v.parent_informed,
        'seen_by', CASE WHEN p_for_parent THEN NULL ELSE hr.member_name(v.seen_by) END) ORDER BY v.visited_at DESC)
      FROM (SELECT * FROM learning.school_nurse_visits x WHERE x.contact_id = p_contact AND x.tenant_id = p_tenant
              AND (NOT p_for_parent OR x.visited_at > now() - interval '120 days') ORDER BY x.visited_at DESC LIMIT 50) v), '[]'::jsonb));
$$;

CREATE OR REPLACE FUNCTION learning.school_health_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean;
BEGIN
  PERFORM learning.school_health_require(p_tenant);
  v_admin := learning.school_role(p_tenant) IN ('owner', 'admin');
  RETURN jsonb_build_object(
    'can_admin', v_admin,
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', s.contact_id, 'name', k.name, 'classes', s.classes,
        'allergies', h.allergies, 'allergy_severity', h.allergy_severity, 'conditions', h.conditions, 'has_record', h.contact_id IS NOT NULL,
        'medications', (SELECT count(*) FROM learning.school_medications m WHERE m.contact_id = s.contact_id AND (m.ends_on IS NULL OR m.ends_on >= current_date)),
        'visits_30', (SELECT count(*) FROM learning.school_nurse_visits v WHERE v.contact_id = s.contact_id AND v.visited_at > now() - interval '30 days'))
        ORDER BY k.name)
      FROM (SELECT e.contact_id, array_agg(learning.school_class_label(c) ORDER BY c.name) AS classes
            FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
            WHERE e.tenant_id = p_tenant GROUP BY e.contact_id) s
      JOIN crm.contacts k ON k.id = s.contact_id
      LEFT JOIN learning.school_health h ON h.contact_id = s.contact_id AND h.tenant_id = p_tenant), '[]'::jsonb),
    'recent_visits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'contact_id', v.contact_id, 'name', k.name, 'visited_at', v.visited_at,
        'reason', v.reason, 'outcome', v.outcome, 'parent_informed', v.parent_informed) ORDER BY v.visited_at DESC)
      FROM (SELECT * FROM learning.school_nurse_visits WHERE tenant_id = p_tenant AND visited_at > now() - interval '14 days' ORDER BY visited_at DESC LIMIT 100) v
      JOIN crm.contacts k ON k.id = v.contact_id), '[]'::jsonb),
    'nurses', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', n.user_id, 'name', hr.member_name(n.user_id)) ORDER BY hr.member_name(n.user_id))
      FROM learning.school_nurses n WHERE n.tenant_id = p_tenant), '[]'::jsonb),
    'members', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role NOT IN ('owner', 'admin')), '[]'::jsonb) ELSE '[]'::jsonb END);
END $$;

CREATE OR REPLACE FUNCTION learning.school_health_get(p_tenant uuid, p_contact uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_health_require(p_tenant);
  IF NOT learning.school_is_student(p_tenant, p_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('contact_id', p_contact, 'name', (SELECT name FROM crm.contacts WHERE id = p_contact))
    || learning.school_health_json(p_tenant, p_contact, false);
END $$;

CREATE OR REPLACE FUNCTION learning.school_health_save(p_tenant uuid, p_contact uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_sev text := nullif(p_data->>'allergy_severity', '');
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  IF NOT learning.school_is_student(p_tenant, p_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_sev IS NOT NULL AND v_sev NOT IN ('mild', 'moderate', 'severe') THEN RAISE EXCEPTION 'Choose mild, moderate or severe'; END IF;
  INSERT INTO learning.school_health (contact_id, tenant_id, allergies, allergy_severity, conditions, dietary, blood_group, doctor,
    emergency_contact, emergency_phone, emergency_plan, updated_by, updated_at)
  VALUES (p_contact, p_tenant, nullif(btrim(p_data->>'allergies'), ''), CASE WHEN nullif(btrim(p_data->>'allergies'), '') IS NULL THEN NULL ELSE v_sev END,
    nullif(btrim(p_data->>'conditions'), ''), nullif(btrim(p_data->>'dietary'), ''), nullif(btrim(p_data->>'blood_group'), ''),
    nullif(btrim(p_data->>'doctor'), ''), nullif(btrim(p_data->>'emergency_contact'), ''), nullif(btrim(p_data->>'emergency_phone'), ''),
    nullif(btrim(p_data->>'emergency_plan'), ''), auth.uid(), now())
  ON CONFLICT (contact_id) DO UPDATE SET allergies = excluded.allergies, allergy_severity = excluded.allergy_severity,
    conditions = excluded.conditions, dietary = excluded.dietary, blood_group = excluded.blood_group, doctor = excluded.doctor,
    emergency_contact = excluded.emergency_contact, emergency_phone = excluded.emergency_phone, emergency_plan = excluded.emergency_plan,
    updated_by = excluded.updated_by, updated_at = now()
  WHERE learning.school_health.tenant_id = p_tenant;
  RETURN learning.school_health_get(p_tenant, p_contact);
END $$;

-- Removes a student's whole health record: details, medication and visits
CREATE OR REPLACE FUNCTION learning.school_health_delete(p_tenant uuid, p_contact uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  DELETE FROM learning.school_health WHERE tenant_id = p_tenant AND contact_id = p_contact;
  DELETE FROM learning.school_medications WHERE tenant_id = p_tenant AND contact_id = p_contact;
  DELETE FROM learning.school_nurse_visits WHERE tenant_id = p_tenant AND contact_id = p_contact;
END $$;

CREATE OR REPLACE FUNCTION learning.school_medication_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_contact uuid := nullif(p_data->>'contact_id', '')::uuid;
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the medicine'; END IF;
  IF coalesce(btrim(p_data->>'dose'), '') = '' THEN RAISE EXCEPTION 'Enter the dose'; END IF;
  IF nullif(p_data->>'ends_on', '')::date < nullif(p_data->>'starts_on', '')::date THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF v_id IS NULL THEN
    IF v_contact IS NULL OR NOT learning.school_is_student(p_tenant, v_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO learning.school_medications (tenant_id, contact_id, name, dose, schedule, instructions, kept_at, starts_on, ends_on)
    VALUES (p_tenant, v_contact, btrim(p_data->>'name'), btrim(p_data->>'dose'), nullif(btrim(p_data->>'schedule'), ''),
      nullif(btrim(p_data->>'instructions'), ''), nullif(btrim(p_data->>'kept_at'), ''), nullif(p_data->>'starts_on', '')::date, nullif(p_data->>'ends_on', '')::date)
    RETURNING id INTO v_id;
  ELSE
    UPDATE learning.school_medications SET name = btrim(p_data->>'name'), dose = btrim(p_data->>'dose'), schedule = nullif(btrim(p_data->>'schedule'), ''),
      instructions = nullif(btrim(p_data->>'instructions'), ''), kept_at = nullif(btrim(p_data->>'kept_at'), ''),
      starts_on = nullif(p_data->>'starts_on', '')::date, ends_on = nullif(p_data->>'ends_on', '')::date
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_medication_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  DELETE FROM learning.school_medications WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION learning.school_nurse_visit_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_contact uuid := nullif(p_data->>'contact_id', '')::uuid;
  v_outcome text := coalesce(nullif(p_data->>'outcome', ''), 'back_to_class'); v_at timestamptz := coalesce(nullif(p_data->>'visited_at', '')::timestamptz, now());
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  IF coalesce(btrim(p_data->>'reason'), '') = '' THEN RAISE EXCEPTION 'Enter why the student came'; END IF;
  IF v_outcome NOT IN ('back_to_class', 'rested', 'sent_home', 'hospital', 'other') THEN RAISE EXCEPTION 'Choose what happened next'; END IF;
  IF v_at > now() + interval '1 hour' THEN RAISE EXCEPTION 'The visit time cannot be in the future'; END IF;
  IF v_id IS NULL THEN
    IF v_contact IS NULL OR NOT learning.school_is_student(p_tenant, v_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO learning.school_nurse_visits (tenant_id, contact_id, visited_at, reason, treatment, medication_given, outcome, parent_informed)
    VALUES (p_tenant, v_contact, v_at, btrim(p_data->>'reason'), nullif(btrim(p_data->>'treatment'), ''), nullif(btrim(p_data->>'medication_given'), ''),
      v_outcome, coalesce((p_data->>'parent_informed')::boolean, false))
    RETURNING id INTO v_id;
  ELSE
    UPDATE learning.school_nurse_visits SET visited_at = v_at, reason = btrim(p_data->>'reason'), treatment = nullif(btrim(p_data->>'treatment'), ''),
      medication_given = nullif(btrim(p_data->>'medication_given'), ''), outcome = v_outcome,
      parent_informed = coalesce((p_data->>'parent_informed')::boolean, parent_informed)
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_nurse_visit_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_health_require(p_tenant, true);
  DELETE FROM learning.school_nurse_visits WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Owners and admins name the members who act as school nurse
CREATE OR REPLACE FUNCTION learning.school_nurse_set(p_tenant uuid, p_user uuid, p_on boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  IF coalesce(p_on, false) THEN
    IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN RAISE EXCEPTION 'Pick a member of this workspace'; END IF;
    INSERT INTO learning.school_nurses (tenant_id, user_id) VALUES (p_tenant, p_user) ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM learning.school_nurses WHERE tenant_id = p_tenant AND user_id = p_user;
  END IF;
END $$;

-- Class list: same as before plus an allergy flag. Teachers see only "has allergy"; the detail only with health access.
CREATE OR REPLACE FUNCTION learning.school_class(p_tenant uuid, p_class uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $function$
DECLARE c learning.school_classes; v_health boolean;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO c FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  v_health := learning.school_health_access(p_tenant);
  RETURN jsonb_build_object('id', c.id, 'name', c.name, 'section', c.section, 'year_label', c.year_label, 'teacher', c.teacher, 'is_active', c.is_active,
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'health_access', v_health,
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'email', k.email, 'phone', k.phone, 'roll_no', e.roll_no,
        'enrolled_on', e.enrolled_on, 'customer_id', k.customer_id, 'customer', (SELECT cu.name FROM accounting.customers cu WHERE cu.id = k.customer_id),
        'has_allergy', h.allergies IS NOT NULL,
        'allergy', CASE WHEN v_health AND h.allergies IS NOT NULL THEN h.allergies || coalesce(' (' || h.allergy_severity || ')', '') END)
        ORDER BY e.roll_no NULLS LAST, k.name)
      FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id
      LEFT JOIN learning.school_health h ON h.contact_id = e.contact_id AND h.tenant_id = p_tenant
      WHERE e.class_id = c.id AND k.tenant_id = p_tenant), '[]'::jsonb));
END; $function$;

-- Parent link: same as before plus announcements, shared behaviour and the child's health record (read-only)
CREATE OR REPLACE FUNCTION public.school_parent_portal(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE g learning.school_guardians; base JSONB; kids JSONB; d DATE; v_ann JSONB;
BEGIN
  base := learning.portal_guardian(p_token);
  SELECT * INTO g FROM learning.school_guardians WHERE portal_token = p_token;
  d := (now() AT TIME ZONE coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = g.tenant_id), 'UTC'))::date;
  SELECT coalesce(jsonb_agg(x.child || jsonb_build_object(
      'exam_cards', coalesce((SELECT jsonb_agg(learning.school_exam_card_data(g.tenant_id, s.id, t.id) ORDER BY t.starts_on DESC NULLS LAST)
         FROM learning.school_terms t WHERE t.tenant_id = g.tenant_id
           AND EXISTS (SELECT 1 FROM learning.school_marks m WHERE m.term_id = t.id AND m.contact_id = s.id)
           AND EXISTS (SELECT 1 FROM learning.school_exam_marks em JOIN learning.school_exams e ON e.id = em.exam_id WHERE e.term_id = t.id AND em.contact_id = s.id)), '[]'::jsonb),
      'bus', (SELECT jsonb_build_object('route', r.name, 'vehicle', r.vehicle, 'driver', r.driver, 'driver_phone', r.driver_phone, 'stop', st.name,
          'pickup_time', to_char(st.pickup_time, 'HH24:MI'),
          'near_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = st.id AND a.day = d AND a.kind = 'near'),
          'arrived_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = st.id AND a.day = d AND a.kind = 'arrived'),
          'last_seen', (SELECT jsonb_build_object('lat', p.lat, 'lng', p.lng, 'at', p.at) FROM learning.school_bus_pings p WHERE p.route_id = r.id AND p.at > now() - interval '3 hours' ORDER BY p.at DESC LIMIT 1))
        FROM learning.school_route_students rs JOIN learning.school_routes r ON r.id = rs.route_id LEFT JOIN learning.school_route_stops st ON st.id = rs.stop_id
        WHERE rs.contact_id = s.id AND rs.tenant_id = g.tenant_id),
      'behaviour', jsonb_build_object(
        'totals', learning.school_behaviour_totals(g.tenant_id, s.id, current_date - 90, NULL),
        'entries', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', b.kind, 'category', b.category, 'points', b.points, 'happened_on', b.happened_on,
            'details', b.details, 'action_taken', b.action_taken) ORDER BY b.happened_on DESC)
          FROM (SELECT * FROM learning.school_behaviour b0 WHERE b0.tenant_id = g.tenant_id AND b0.contact_id = s.id AND b0.share_with_parents
                  AND b0.happened_on >= current_date - 90 ORDER BY b0.happened_on DESC LIMIT 30) b), '[]'::jsonb)),
      'health', learning.school_health_json(g.tenant_id, s.id, true)) ORDER BY x.ord), '[]'::jsonb)
  INTO kids
  FROM jsonb_array_elements(base -> 'children') WITH ORDINALITY x(child, ord)
  JOIN LATERAL (SELECT k.id FROM learning.school_guardian_students gs JOIN crm.contacts k ON k.id = gs.contact_id
    WHERE gs.guardian_id = g.id AND k.name = x.child ->> 'name' ORDER BY k.id LIMIT 1) s ON true;

  -- Announcements for the whole school, or a year or class one of this parent's children is in
  SELECT coalesce(jsonb_agg(jsonb_build_object('title', a.title, 'body', a.body, 'sent_at', coalesce(a.sent_at, a.created_at),
      'for', CASE a.audience WHEN 'school' THEN 'Whole school' WHEN 'year' THEN a.year_label
                ELSE (SELECT learning.school_class_label(c) FROM learning.school_classes c WHERE c.id = a.class_id) END)
      ORDER BY a.created_at DESC), '[]'::jsonb)
  INTO v_ann
  FROM (SELECT * FROM learning.school_announcements a0
        WHERE a0.tenant_id = g.tenant_id AND a0.in_portal AND a0.created_at > now() - interval '120 days'
          AND (a0.audience = 'school'
               OR EXISTS (SELECT 1 FROM learning.school_guardian_students gs JOIN learning.school_enrolments e ON e.contact_id = gs.contact_id AND e.tenant_id = gs.tenant_id
                          JOIN learning.school_classes c ON c.id = e.class_id
                          WHERE gs.guardian_id = g.id AND ((a0.audience = 'class' AND c.id = a0.class_id) OR (a0.audience = 'year' AND c.year_label = a0.year_label))))
        ORDER BY a0.created_at DESC LIMIT 20) a;

  RETURN base || jsonb_build_object('children', kids, 'announcements', v_ann);
END $function$;

-- Grants -------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION learning.school_today(uuid), learning.school_class_label(learning.school_classes), learning.school_gate_admin(uuid),
  learning.school_gate_staff(uuid), learning.school_health_access(uuid), learning.school_health_require(uuid, boolean),
  learning.school_is_student(uuid, uuid), learning.school_send_to_guardians(uuid, uuid[], text, text, text, text, boolean, boolean),
  learning.school_reach(uuid, uuid[]), learning.school_audience(uuid, text, text, uuid), learning.school_absence_alert(),
  learning.school_promotion_compute(uuid, jsonb), learning.school_behaviour_totals(uuid, uuid, date, date),
  learning.school_health_json(uuid, uuid, boolean)
  FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION learning.school_messages(uuid), learning.school_message_settings_save(uuid, jsonb),
  learning.school_announcement_preview(uuid, jsonb), learning.school_announcement_send(uuid, jsonb), learning.school_announcement_delete(uuid, uuid),
  learning.school_promotion_preview(uuid, jsonb), learning.school_promotion_apply(uuid, jsonb, boolean), learning.school_promotion_undo(uuid, uuid),
  learning.school_promotions(uuid), learning.school_promotion_run(uuid, uuid),
  learning.school_behaviour(uuid, uuid, date, date), learning.school_behaviour_save(uuid, jsonb), learning.school_behaviour_delete(uuid, uuid),
  learning.school_health_overview(uuid), learning.school_health_get(uuid, uuid), learning.school_health_save(uuid, uuid, jsonb),
  learning.school_health_delete(uuid, uuid), learning.school_medication_save(uuid, jsonb), learning.school_medication_delete(uuid, uuid),
  learning.school_nurse_visit_save(uuid, jsonb), learning.school_nurse_visit_delete(uuid, uuid), learning.school_nurse_set(uuid, uuid, boolean)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.school_messages(uuid), learning.school_message_settings_save(uuid, jsonb),
  learning.school_announcement_preview(uuid, jsonb), learning.school_announcement_send(uuid, jsonb), learning.school_announcement_delete(uuid, uuid),
  learning.school_promotion_preview(uuid, jsonb), learning.school_promotion_apply(uuid, jsonb, boolean), learning.school_promotion_undo(uuid, uuid),
  learning.school_promotions(uuid), learning.school_promotion_run(uuid, uuid),
  learning.school_behaviour(uuid, uuid, date, date), learning.school_behaviour_save(uuid, jsonb), learning.school_behaviour_delete(uuid, uuid),
  learning.school_health_overview(uuid), learning.school_health_get(uuid, uuid), learning.school_health_save(uuid, uuid, jsonb),
  learning.school_health_delete(uuid, uuid), learning.school_medication_save(uuid, jsonb), learning.school_medication_delete(uuid, uuid),
  learning.school_nurse_visit_save(uuid, jsonb), learning.school_nurse_visit_delete(uuid, uuid), learning.school_nurse_set(uuid, uuid, boolean)
  TO authenticated;
-- school_card_json, school_report_card, school_class and public.school_parent_portal are replaced in place and keep their
-- existing grants (CREATE OR REPLACE keeps the ACL), so school_card_json stays internal and the parent link stays public.

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

NOTIFY pgrst, 'reload schema';
