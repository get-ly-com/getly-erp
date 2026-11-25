-- 898: Signed waivers and intake forms for studio classes and service bookings.
-- Built on the patterns already in the Scheduler:
--   * clinic consent (172): a signed copy keeps its own wording and a SHA-256 of it, typed full name + "I agree" tick,
--     the staff member who witnessed a tablet signature, and a withdraw (revoke) path
--   * Documents e-sign: a signature can be typed or drawn (PNG data URL), and the signer's IP and browser are kept
--   * service questions (030/045): form questions use the same kinds (text, long, choice, yes_no) and the same
--     scheduler.clean_answers check, so the booking page answer fields are reused as they are
--   * the visitor's booking link (scheduler.booking_tokens): the public signing page is keyed by that secret
-- Tables:
--   waiver_forms       one template (waiver, intake or consent) with a current version number
--   waiver_versions    each published version of the questions and agreement text (never changed once made)
--   waiver_rules       which service or which studio class needs the form, how often (once, yearly, every booking)
--                      and what check-in does when it is missing (warn or block)
--   waiver_signatures  the signed copies (answers, wording, hash, name, signature, how it was signed)
--   waiver_settings    per company: email the signing link after booking
-- A signature only counts for the version that is current, so publishing a new version asks everyone to sign again.
-- Check-in (scheduler.mark_attendance 'attended') warns or blocks when a required form is missing.
-- Additive only, except mark_attendance (redefined from its live body with the form check added) and the
-- reminder_emails kind check (the live list with 'waiver' appended).

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS scheduler.waiver_forms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'waiver' CHECK (kind IN ('waiver', 'intake', 'consent')),
  description TEXT CHECK (length(description) <= 1000),
  is_active BOOLEAN NOT NULL DEFAULT true,
  current_version INT NOT NULL DEFAULT 1 CHECK (current_version >= 1),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS waiver_forms_tenant_idx ON scheduler.waiver_forms (tenant_id, lower(title));

CREATE TABLE IF NOT EXISTS scheduler.waiver_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  form_id UUID NOT NULL REFERENCES scheduler.waiver_forms(id) ON DELETE CASCADE,
  version INT NOT NULL CHECK (version >= 1),
  questions JSONB NOT NULL DEFAULT '[]'::jsonb,
  agreement TEXT NOT NULL CHECK (length(agreement) BETWEEN 1 AND 20000),
  body_sha256 TEXT NOT NULL,
  change_note TEXT CHECK (length(change_note) <= 500),
  published_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  published_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (form_id, version)
);
CREATE INDEX IF NOT EXISTS waiver_versions_tenant_idx ON scheduler.waiver_versions (tenant_id);

CREATE TABLE IF NOT EXISTS scheduler.waiver_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  form_id UUID NOT NULL REFERENCES scheduler.waiver_forms(id) ON DELETE CASCADE,
  service_id UUID REFERENCES scheduler.services(id) ON DELETE CASCADE,
  class_id UUID REFERENCES scheduler.studio_classes(id) ON DELETE CASCADE,
  frequency TEXT NOT NULL DEFAULT 'once' CHECK (frequency IN ('once', 'yearly', 'every_booking')),
  on_missing TEXT NOT NULL DEFAULT 'warn' CHECK (on_missing IN ('warn', 'block')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((service_id IS NULL) <> (class_id IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS waiver_rules_service_once ON scheduler.waiver_rules (form_id, service_id) WHERE service_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS waiver_rules_class_once ON scheduler.waiver_rules (form_id, class_id) WHERE class_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS waiver_rules_tenant_service ON scheduler.waiver_rules (tenant_id, service_id);
CREATE INDEX IF NOT EXISTS waiver_rules_class ON scheduler.waiver_rules (class_id);

-- A signed copy keeps its own wording, questions and answers, so later versions never change what was signed
CREATE TABLE IF NOT EXISTS scheduler.waiver_signatures (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  form_id UUID NOT NULL REFERENCES scheduler.waiver_forms(id) ON DELETE RESTRICT,
  version_id UUID NOT NULL REFERENCES scheduler.waiver_versions(id) ON DELETE RESTRICT,
  version INT NOT NULL,
  booking_id UUID REFERENCES scheduler.bookings(id) ON DELETE SET NULL,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  signer_email TEXT CHECK (length(signer_email) <= 254),
  title TEXT NOT NULL,
  agreement TEXT NOT NULL,
  questions JSONB NOT NULL DEFAULT '[]'::jsonb,
  answers JSONB NOT NULL DEFAULT '[]'::jsonb,
  body_sha256 TEXT NOT NULL,
  signed_name TEXT NOT NULL CHECK (length(signed_name) BETWEEN 2 AND 200),
  signer_relation TEXT NOT NULL DEFAULT 'self' CHECK (length(signer_relation) <= 60),
  signature_kind TEXT NOT NULL DEFAULT 'typed' CHECK (signature_kind IN ('typed', 'drawn')),
  signature_png TEXT CHECK (signature_png IS NULL OR (length(signature_png) <= 300000 AND signature_png ~ '^data:image/png;base64,[A-Za-z0-9+/=]+$')),
  method TEXT NOT NULL CHECK (method IN ('online', 'link', 'tablet')),
  witnessed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  sign_ip TEXT CHECK (length(sign_ip) <= 64),
  sign_agent TEXT CHECK (length(sign_agent) <= 400),
  signed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  revoked_at TIMESTAMPTZ,
  revoked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  revoke_reason TEXT CHECK (length(revoke_reason) <= 500)
);
CREATE INDEX IF NOT EXISTS waiver_signatures_tenant_idx ON scheduler.waiver_signatures (tenant_id, signed_at DESC);
CREATE INDEX IF NOT EXISTS waiver_signatures_contact_idx ON scheduler.waiver_signatures (contact_id, form_id);
CREATE INDEX IF NOT EXISTS waiver_signatures_booking_idx ON scheduler.waiver_signatures (booking_id);
CREATE INDEX IF NOT EXISTS waiver_signatures_email_idx ON scheduler.waiver_signatures (form_id, lower(signer_email));
CREATE INDEX IF NOT EXISTS waiver_signatures_version_idx ON scheduler.waiver_signatures (version_id);

CREATE TABLE IF NOT EXISTS scheduler.waiver_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  email_link BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- RLS on, no table access: only the functions below read or write these tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['waiver_forms','waiver_versions','waiver_rules','waiver_signatures','waiver_settings'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- The reminder email queue gets a 'waiver' kind for the signing link. Append to the live list, never rebuild it.
DO $$
DECLARE def TEXT; vals TEXT[];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO def FROM pg_constraint
    WHERE conrelid = 'scheduler.reminder_emails'::regclass AND conname = 'reminder_emails_kind_check';
  IF def IS NULL OR def LIKE '%''waiver''%' THEN RETURN; END IF;
  SELECT array_agg(m[1]) INTO vals FROM regexp_matches(def, '''([a-z_]+)''', 'g') m;
  vals := array_append(vals, 'waiver'::text);
  ALTER TABLE scheduler.reminder_emails DROP CONSTRAINT reminder_emails_kind_check;
  EXECUTE format('ALTER TABLE scheduler.reminder_emails ADD CONSTRAINT reminder_emails_kind_check CHECK (kind = ANY (%L::text[]))', vals);
END $$;

-- ---------------------------------------------------------------- helpers (internal)
-- Questions as on a service, up to 30 for an intake form
CREATE OR REPLACE FUNCTION scheduler.waiver_clean_questions(p_questions JSONB)
RETURNS JSONB LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE q JSONB; result JSONB := '[]'::jsonb; kind TEXT; label TEXT; qid TEXT; seen TEXT[] := '{}'; opts JSONB; opt TEXT;
BEGIN
  IF p_questions IS NULL OR jsonb_typeof(p_questions) = 'null' THEN RETURN '[]'::jsonb; END IF;
  IF jsonb_typeof(p_questions) <> 'array' OR jsonb_array_length(p_questions) > 30 THEN RAISE EXCEPTION 'Add up to 30 questions'; END IF;
  FOR q IN SELECT * FROM jsonb_array_elements(p_questions) LOOP
    IF jsonb_typeof(q) <> 'object' THEN RAISE EXCEPTION 'Each question needs a label'; END IF;
    label := btrim(coalesce(q->>'label', ''));
    kind := coalesce(nullif(q->>'kind', ''), 'text');
    IF length(label) = 0 OR length(label) > 200 THEN RAISE EXCEPTION 'Each question needs a label of up to 200 characters'; END IF;
    IF kind NOT IN ('text', 'long', 'choice', 'yes_no') THEN RAISE EXCEPTION 'Choose the kind of answer for each question'; END IF;
    qid := coalesce(q->>'id', '');
    IF qid !~ '^[a-z0-9]{6,16}$' OR qid = ANY (seen) THEN qid := encode(extensions.gen_random_bytes(5), 'hex'); END IF;
    seen := seen || qid;
    opts := '[]'::jsonb;
    IF kind = 'choice' THEN
      IF jsonb_typeof(coalesce(q->'options', 'null'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Give "%" 2 to 10 options', label; END IF;
      FOR opt IN SELECT btrim(x) FROM jsonb_array_elements_text(q->'options') x LOOP
        CONTINUE WHEN opt = '' OR opts ? opt;
        IF length(opt) > 100 THEN RAISE EXCEPTION 'Options can be up to 100 characters'; END IF;
        opts := opts || to_jsonb(opt);
      END LOOP;
      IF jsonb_array_length(opts) < 2 OR jsonb_array_length(opts) > 10 THEN RAISE EXCEPTION 'Give "%" 2 to 10 options', label; END IF;
    END IF;
    result := result || jsonb_build_array(jsonb_build_object('id', qid, 'label', label, 'kind', kind,
      'required', coalesce(q->>'required', '') = 'true', 'options', opts));
  END LOOP;
  RETURN result;
END $$;

-- The same questions ignoring ids, so re-saving unchanged questions does not make a new version
CREATE OR REPLACE FUNCTION scheduler.waiver_question_shape(p_questions JSONB)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(q - 'id' ORDER BY n), '[]'::jsonb) FROM jsonb_array_elements(coalesce(p_questions, '[]'::jsonb)) WITH ORDINALITY x(q, n);
$$;

-- What forms a booking needs and whether each one is signed.
-- A signature counts when it is for the form's CURRENT version, not withdrawn, and for the same client
-- (same CRM contact, or the same email when there is no contact). 'once' = any such signature,
-- 'yearly' = signed within a year before the booking starts, 'every_booking' = signed for this booking.
-- When several rules name the same form (service and class), the strictest frequency and check-in setting win.
CREATE OR REPLACE FUNCTION scheduler.waiver_needs(p_booking UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.bookings; cls UUID; result JSONB;
BEGIN
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking;
  IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.waiver_rules r WHERE r.tenant_id = b.tenant_id) THEN RETURN '[]'::jsonb; END IF;
  cls := scheduler.studio_class_of(b.id);
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'form_id', f.id, 'title', f.title, 'kind', f.kind, 'description', f.description,
      'version_id', v.id, 'version', v.version, 'frequency', need.frequency,
      'on_missing', CASE WHEN need.block THEN 'block' ELSE 'warn' END,
      'signed', sig.id IS NOT NULL, 'signature_id', sig.id, 'signed_at', sig.signed_at,
      'older_version_signed', sig.id IS NULL AND EXISTS (SELECT 1 FROM scheduler.waiver_signatures o WHERE o.form_id = f.id AND o.revoked_at IS NULL
        AND o.version < v.version AND ((b.contact_id IS NOT NULL AND o.contact_id = b.contact_id)
          OR (b.customer_email IS NOT NULL AND lower(o.signer_email) = lower(b.customer_email)) OR o.booking_id = b.id))
    ) ORDER BY f.title), '[]'::jsonb) INTO result
  FROM (
    SELECT r.form_id,
      CASE max(CASE r.frequency WHEN 'every_booking' THEN 3 WHEN 'yearly' THEN 2 ELSE 1 END)
        WHEN 3 THEN 'every_booking' WHEN 2 THEN 'yearly' ELSE 'once' END AS frequency,
      bool_or(r.on_missing = 'block') AS block
    FROM scheduler.waiver_rules r
    WHERE r.tenant_id = b.tenant_id AND (r.service_id = b.service_id OR (cls IS NOT NULL AND r.class_id = cls))
    GROUP BY r.form_id) need
  JOIN scheduler.waiver_forms f ON f.id = need.form_id AND f.is_active
  JOIN scheduler.waiver_versions v ON v.form_id = f.id AND v.version = f.current_version
  LEFT JOIN LATERAL (
    SELECT s.id, s.signed_at FROM scheduler.waiver_signatures s
    WHERE s.form_id = f.id AND s.version_id = v.id AND s.revoked_at IS NULL
      AND (s.booking_id = b.id OR (need.frequency <> 'every_booking' AND (
        (b.contact_id IS NOT NULL AND s.contact_id = b.contact_id)
        OR (b.customer_email IS NOT NULL AND s.signer_email IS NOT NULL AND lower(s.signer_email) = lower(b.customer_email)))))
      AND (need.frequency <> 'yearly' OR s.signed_at > b.starts_at - interval '1 year')
    ORDER BY s.signed_at DESC LIMIT 1) sig ON true;
  RETURN result;
END $$;

-- Only the forms still to sign
CREATE OR REPLACE FUNCTION scheduler.waiver_missing(p_booking UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(x), '[]'::jsonb) FROM jsonb_array_elements(scheduler.waiver_needs(p_booking)) x WHERE NOT (x->>'signed')::boolean;
$$;

-- Record one signature for a booking. Used by the public page (online / link) and the check-in tablet.
CREATE OR REPLACE FUNCTION scheduler.waiver_record(p_booking UUID, p_form UUID, p_data JSONB, p_method TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b scheduler.bookings;
  need JSONB;
  f scheduler.waiver_forms;
  v scheduler.waiver_versions;
  given JSONB;
  who TEXT := btrim(coalesce(p_data->>'signed_name', ''));
  relation TEXT := coalesce(nullif(left(btrim(coalesce(p_data->>'relation', '')), 60), ''), 'self');
  png TEXT := nullif(btrim(coalesce(p_data->>'signature', '')), '');
  headers JSON;
  v_id UUID;
BEGIN
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.status <> 'booked' THEN RAISE EXCEPTION 'This booking is cancelled'; END IF;
  SELECT x INTO need FROM jsonb_array_elements(scheduler.waiver_needs(b.id)) x WHERE x->>'form_id' = p_form::text;
  IF need IS NULL THEN RAISE EXCEPTION 'This booking does not need that form'; END IF;
  IF (need->>'signed')::boolean THEN RAISE EXCEPTION 'This form is already signed'; END IF;
  SELECT * INTO f FROM scheduler.waiver_forms WHERE id = p_form;
  SELECT * INTO v FROM scheduler.waiver_versions WHERE id = (need->>'version_id')::uuid;
  IF coalesce(p_data->>'agree', '') <> 'true' THEN RAISE EXCEPTION 'Tick that you have read and agree to the form'; END IF;
  IF length(who) < 2 OR length(who) > 200 THEN RAISE EXCEPTION 'Type your full name to sign'; END IF;
  IF png IS NOT NULL AND (length(png) > 300000 OR png !~ '^data:image/png;base64,[A-Za-z0-9+/=]+$') THEN
    RAISE EXCEPTION 'Your signature could not be read. Please draw it again.';
  END IF;
  given := scheduler.clean_answers(v.questions, p_data->'answers', true);
  BEGIN
    headers := nullif(current_setting('request.headers', true), '')::json;
  EXCEPTION WHEN OTHERS THEN headers := NULL;
  END;
  INSERT INTO scheduler.waiver_signatures (tenant_id, form_id, version_id, version, booking_id, contact_id, signer_email, title,
    agreement, questions, answers, body_sha256, signed_name, signer_relation, signature_kind, signature_png, method, witnessed_by, sign_ip, sign_agent)
  VALUES (b.tenant_id, f.id, v.id, v.version, b.id, b.contact_id, lower(btrim(b.customer_email)), f.title, v.agreement, v.questions, given,
    v.body_sha256, who, relation, CASE WHEN png IS NULL THEN 'typed' ELSE 'drawn' END, png, p_method,
    CASE WHEN p_method = 'tablet' THEN auth.uid() END,
    left(btrim(split_part(coalesce(headers->>'x-forwarded-for', ''), ',', 1)), 64), left(headers->>'user-agent', 400))
  RETURNING id INTO v_id;
  -- A line on the client's CRM timeline. Never stops the signature.
  IF b.contact_id IS NOT NULL THEN
    BEGIN
      INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
        VALUES (b.tenant_id, 'note', left('Signed ' || f.title || ' (version ' || v.version || ')'
          || CASE p_method WHEN 'tablet' THEN ' at check-in' WHEN 'online' THEN ' when booking' ELSE ' from the booking link' END, 300),
          b.contact_id, scheduler.current_member(b.tenant_id, b.staff_id));
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;
  RETURN v_id;
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['waiver_clean_questions(jsonb)','waiver_question_shape(jsonb)','waiver_needs(uuid)','waiver_missing(uuid)',
    'waiver_record(uuid,uuid,jsonb,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION scheduler.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- staff RPCs
-- Everything the Forms page needs: templates with their rules, the services and classes to attach them to,
-- signed forms, upcoming bookings still missing a form, and the team list for witness names.
CREATE OR REPLACE FUNCTION scheduler.waiver_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := scheduler.role_of(p_tenant); zone TEXT;
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  zone := scheduler.tz(p_tenant);
  RETURN json_build_object(
    'can_edit', r <> 'viewer',
    'can_manage', scheduler.is_manager(p_tenant),
    'email_connected', coalesce(accounting.email_connected(), false),
    'settings', json_build_object('email_link', coalesce((SELECT email_link FROM scheduler.waiver_settings WHERE tenant_id = p_tenant), false)),
    'forms', coalesce((SELECT json_agg(json_build_object(
        'id', f.id, 'title', f.title, 'kind', f.kind, 'description', f.description, 'is_active', f.is_active,
        'current_version', f.current_version, 'updated_at', f.updated_at,
        'questions', v.questions, 'agreement', v.agreement, 'published_at', v.published_at,
        'signed_count', (SELECT count(*) FROM scheduler.waiver_signatures s WHERE s.form_id = f.id AND s.revoked_at IS NULL),
        'signed_current', (SELECT count(*) FROM scheduler.waiver_signatures s WHERE s.form_id = f.id AND s.version_id = v.id AND s.revoked_at IS NULL),
        'versions', (SELECT json_agg(json_build_object('version', x.version, 'published_at', x.published_at, 'change_note', x.change_note) ORDER BY x.version DESC)
          FROM scheduler.waiver_versions x WHERE x.form_id = f.id),
        'rules', coalesce((SELECT json_agg(json_build_object('id', ru.id, 'service_id', ru.service_id, 'class_id', ru.class_id,
            'frequency', ru.frequency, 'on_missing', ru.on_missing,
            'target', CASE WHEN ru.service_id IS NOT NULL THEN sv.name
              ELSE csv.name || ', ' || to_char(c.starts_at AT TIME ZONE zone, 'Dy DD Mon HH24:MI') END) ORDER BY sv.name, c.starts_at)
          FROM scheduler.waiver_rules ru LEFT JOIN scheduler.services sv ON sv.id = ru.service_id
          LEFT JOIN scheduler.studio_classes c ON c.id = ru.class_id LEFT JOIN scheduler.services csv ON csv.id = c.service_id
          WHERE ru.form_id = f.id), '[]'::json)
      ) ORDER BY f.is_active DESC, lower(f.title))
      FROM scheduler.waiver_forms f JOIN scheduler.waiver_versions v ON v.form_id = f.id AND v.version = f.current_version
      WHERE f.tenant_id = p_tenant), '[]'::json),
    'services', coalesce((SELECT json_agg(json_build_object('id', s.id, 'name', s.name, 'capacity', s.capacity, 'is_active', s.is_active) ORDER BY lower(s.name))
      FROM scheduler.services s WHERE s.tenant_id = p_tenant), '[]'::json),
    'classes', coalesce((SELECT json_agg(json_build_object('id', c.id, 'label', s.name || ', ' || to_char(c.starts_at AT TIME ZONE zone, 'Dy DD Mon HH24:MI')
        || coalesce(' (' || c.room || ')', '')) ORDER BY c.starts_at)
      FROM scheduler.studio_classes c JOIN scheduler.services s ON s.id = c.service_id
      WHERE c.tenant_id = p_tenant AND c.status = 'scheduled' AND c.starts_at > now() - interval '1 day' AND c.starts_at < now() + interval '60 days'), '[]'::json),
    'signatures', CASE WHEN r = 'viewer' THEN '[]'::json ELSE coalesce((SELECT json_agg(x ORDER BY x.signed_at DESC) FROM (
      SELECT s.id, s.form_id, s.title, s.version, f.current_version, s.version = f.current_version AS is_current,
        s.signed_name, s.method, s.signature_kind, s.signed_at, s.revoked_at, s.booking_id, s.contact_id,
        coalesce(ct.name, b.customer_name) AS client, s.signer_email,
        (SELECT st.display_name FROM scheduler.staff st WHERE st.tenant_id = p_tenant AND st.user_id = s.witnessed_by) AS witnessed_by_name
      FROM scheduler.waiver_signatures s JOIN scheduler.waiver_forms f ON f.id = s.form_id
      LEFT JOIN crm.contacts ct ON ct.id = s.contact_id LEFT JOIN scheduler.bookings b ON b.id = s.booking_id
      WHERE s.tenant_id = p_tenant ORDER BY s.signed_at DESC LIMIT 300) x), '[]'::json) END,
    'missing', coalesce((SELECT json_agg(x ORDER BY x.starts_at) FROM (
      SELECT b.id AS booking_id, b.customer_name, b.customer_email, b.contact_id, sv.name AS service, b.starts_at,
        to_char(b.starts_at AT TIME ZONE zone, 'Dy DD Mon HH24:MI') AS when_text,
        (SELECT json_agg(m->>'title') FROM jsonb_array_elements(miss) m) AS forms,
        EXISTS (SELECT 1 FROM jsonb_array_elements(miss) m WHERE m->>'on_missing' = 'block') AS blocks_check_in
      FROM scheduler.bookings b JOIN scheduler.services sv ON sv.id = b.service_id
      CROSS JOIN LATERAL (SELECT scheduler.waiver_missing(b.id) AS miss) mm
      WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.attendance IS NULL
        AND b.starts_at > now() - interval '1 day' AND b.starts_at < now() + interval '14 days'
        AND EXISTS (SELECT 1 FROM scheduler.waiver_rules ru WHERE ru.tenant_id = p_tenant AND (ru.service_id = b.service_id OR ru.class_id IS NOT NULL))
        AND jsonb_array_length(mm.miss) > 0
      ORDER BY b.starts_at LIMIT 200) x), '[]'::json),
    'people', coalesce((SELECT json_agg(json_build_object('user_id', st.user_id, 'name', st.display_name) ORDER BY st.display_name)
      FROM scheduler.staff st WHERE st.tenant_id = p_tenant), '[]'::json)
  );
END $$;

-- Save a template. A change to the questions or the agreement publishes a new version, and everyone signs again.
CREATE OR REPLACE FUNCTION scheduler.waiver_form_save(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'waiver');
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_agreement TEXT := btrim(coalesce(p_data->>'agreement', ''));
  v_note TEXT := nullif(left(btrim(coalesce(p_data->>'change_note', '')), 500), '');
  v_questions JSONB;
  f scheduler.waiver_forms;
  cur scheduler.waiver_versions;
  v_new BOOLEAN := false;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF length(v_title) = 0 OR length(v_title) > 200 THEN RAISE EXCEPTION 'Give the form a title of up to 200 characters'; END IF;
  IF v_kind NOT IN ('waiver', 'intake', 'consent') THEN RAISE EXCEPTION 'Choose waiver, intake or consent'; END IF;
  IF length(coalesce(v_desc, '')) > 1000 THEN RAISE EXCEPTION 'Keep the description under 1,000 characters'; END IF;
  IF length(v_agreement) = 0 THEN RAISE EXCEPTION 'Add the agreement text the client signs'; END IF;
  IF length(v_agreement) > 20000 THEN RAISE EXCEPTION 'Keep the agreement text under 20,000 characters'; END IF;
  v_questions := scheduler.waiver_clean_questions(p_data->'questions');
  IF v_id IS NULL THEN
    INSERT INTO scheduler.waiver_forms (tenant_id, title, kind, description, is_active, created_by)
      VALUES (p_tenant, v_title, v_kind, v_desc, coalesce((p_data->>'is_active')::boolean, true), auth.uid()) RETURNING * INTO f;
    INSERT INTO scheduler.waiver_versions (tenant_id, form_id, version, questions, agreement, body_sha256, change_note, published_by)
      VALUES (p_tenant, f.id, 1, v_questions, v_agreement,
        encode(extensions.digest(f.title || E'\n' || v_agreement || E'\n' || v_questions::text, 'sha256'), 'hex'), v_note, auth.uid());
    RETURN json_build_object('id', f.id, 'version', 1, 'new_version', true);
  END IF;
  SELECT * INTO f FROM scheduler.waiver_forms WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO cur FROM scheduler.waiver_versions WHERE form_id = f.id AND version = f.current_version;
  IF cur.agreement IS DISTINCT FROM v_agreement OR scheduler.waiver_question_shape(cur.questions) IS DISTINCT FROM scheduler.waiver_question_shape(v_questions) THEN
    v_new := true;
    INSERT INTO scheduler.waiver_versions (tenant_id, form_id, version, questions, agreement, body_sha256, change_note, published_by)
      VALUES (p_tenant, f.id, f.current_version + 1, v_questions, v_agreement,
        encode(extensions.digest(v_title || E'\n' || v_agreement || E'\n' || v_questions::text, 'sha256'), 'hex'), v_note, auth.uid());
  END IF;
  UPDATE scheduler.waiver_forms SET title = v_title, kind = v_kind, description = v_desc,
    is_active = coalesce((p_data->>'is_active')::boolean, is_active),
    current_version = CASE WHEN v_new THEN current_version + 1 ELSE current_version END, updated_at = now()
  WHERE id = f.id AND tenant_id = p_tenant RETURNING * INTO f;
  RETURN json_build_object('id', f.id, 'version', f.current_version, 'new_version', v_new);
END $$;

-- Delete a template that nobody has signed yet; one with signed copies can only be turned off
CREATE OR REPLACE FUNCTION scheduler.waiver_form_delete(p_tenant UUID, p_form UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.waiver_forms WHERE id = p_form AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.waiver_signatures WHERE form_id = p_form) THEN
    RAISE EXCEPTION 'This form has signed copies, so it is kept. Turn it off instead.';
  END IF;
  DELETE FROM scheduler.waiver_forms WHERE id = p_form AND tenant_id = p_tenant;
  RETURN json_build_object('success', true);
END $$;

-- Say which service or class needs a form, how often, and what check-in does when it is missing
CREATE OR REPLACE FUNCTION scheduler.waiver_rule_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_form UUID := nullif(p_data->>'form_id', '')::uuid;
  v_service UUID := nullif(p_data->>'service_id', '')::uuid;
  v_class UUID := nullif(p_data->>'class_id', '')::uuid;
  v_freq TEXT := coalesce(nullif(p_data->>'frequency', ''), 'once');
  v_missing TEXT := coalesce(nullif(p_data->>'on_missing', ''), 'warn');
  v_existing UUID;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.waiver_forms WHERE id = v_form AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a form'; END IF;
  IF (v_service IS NULL) = (v_class IS NULL) THEN RAISE EXCEPTION 'Choose one service or one class'; END IF;
  IF v_service IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = v_service AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Service not found'; END IF;
  IF v_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.studio_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Class not found'; END IF;
  IF v_freq NOT IN ('once', 'yearly', 'every_booking') THEN RAISE EXCEPTION 'Choose once, every year or every booking'; END IF;
  IF v_missing NOT IN ('warn', 'block') THEN RAISE EXCEPTION 'Choose warn or block at check-in'; END IF;
  -- One rule per form and target: saving the same pair again changes it
  SELECT id INTO v_existing FROM scheduler.waiver_rules WHERE form_id = v_form
    AND service_id IS NOT DISTINCT FROM v_service AND class_id IS NOT DISTINCT FROM v_class;
  IF v_id IS NULL THEN v_id := v_existing; ELSIF v_existing IS NOT NULL AND v_existing <> v_id THEN
    RAISE EXCEPTION 'That form is already set for this service or class';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.waiver_rules (tenant_id, form_id, service_id, class_id, frequency, on_missing, created_by)
      VALUES (p_tenant, v_form, v_service, v_class, v_freq, v_missing, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE scheduler.waiver_rules SET form_id = v_form, service_id = v_service, class_id = v_class, frequency = v_freq, on_missing = v_missing
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.waiver_rule_delete(p_tenant UUID, p_rule UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  DELETE FROM scheduler.waiver_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION scheduler.waiver_settings_save(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  INSERT INTO scheduler.waiver_settings (tenant_id, email_link, updated_by, updated_at)
    VALUES (p_tenant, coalesce((p_data->>'email_link')::boolean, false), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET email_link = EXCLUDED.email_link, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN json_build_object('email_link', coalesce((p_data->>'email_link')::boolean, false));
END $$;

-- The forms one booking needs, with the questions to fill in, and the client's own signing link
CREATE OR REPLACE FUNCTION scheduler.waiver_booking_status(p_tenant UUID, p_booking UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.bookings; needs JSONB;
BEGIN
  IF scheduler.role_of(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  needs := scheduler.waiver_needs(b.id);
  RETURN json_build_object(
    'booking', json_build_object('id', b.id, 'customer_name', b.customer_name, 'customer_email', b.customer_email, 'contact_id', b.contact_id,
      'status', b.status, 'attendance', b.attendance, 'starts_at', b.starts_at,
      'service', (SELECT name FROM scheduler.services WHERE id = b.service_id),
      'when_text', to_char(b.starts_at AT TIME ZONE scheduler.tz(p_tenant), 'Dy DD Mon HH24:MI')),
    'forms', coalesce((SELECT jsonb_agg(n || jsonb_build_object('questions', v.questions, 'agreement', v.agreement))
      FROM jsonb_array_elements(needs) n JOIN scheduler.waiver_versions v ON v.id = (n->>'version_id')::uuid), '[]'::jsonb),
    'link', (SELECT '/book/forms/' || k.token FROM scheduler.booking_tokens k WHERE k.booking_id = b.id LIMIT 1),
    'can_sign', scheduler.role_of(p_tenant) <> 'viewer' AND b.status = 'booked'
  );
END $$;

-- Check-in tablet: the client signs on the front-desk device, the signed-in staff member is the witness
CREATE OR REPLACE FUNCTION scheduler.waiver_sign_tablet(p_tenant UUID, p_booking UUID, p_form UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Booking not found'; END IF;
  RETURN scheduler.waiver_record(p_booking, p_form, p_data, 'tablet');
END $$;

-- Signed forms on a client record (no answers here; open one to read it)
CREATE OR REPLACE FUNCTION scheduler.waiver_client_forms(p_tenant UUID, p_contact UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := scheduler.role_of(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'has_forms', EXISTS (SELECT 1 FROM scheduler.waiver_forms WHERE tenant_id = p_tenant),
    'can_open', r <> 'viewer',
    'signatures', coalesce((SELECT json_agg(json_build_object('id', s.id, 'title', s.title, 'version', s.version,
        'is_current', s.version = f.current_version, 'signed_name', s.signed_name, 'method', s.method, 'signed_at', s.signed_at,
        'revoked_at', s.revoked_at, 'booking_id', s.booking_id) ORDER BY s.signed_at DESC)
      FROM scheduler.waiver_signatures s JOIN scheduler.waiver_forms f ON f.id = s.form_id
      WHERE s.tenant_id = p_tenant AND (s.contact_id = p_contact
        OR (s.contact_id IS NULL AND s.signer_email IS NOT NULL AND s.signer_email = (SELECT lower(btrim(c.email)) FROM crm.contacts c WHERE c.id = p_contact AND c.tenant_id = p_tenant)))), '[]'::json)
  );
END $$;

-- The full signed copy: wording, answers, signature and trail
CREATE OR REPLACE FUNCTION scheduler.waiver_signature_get(p_tenant UUID, p_signature UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE x JSON;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT json_build_object('id', s.id, 'title', s.title, 'version', s.version, 'current_version', f.current_version,
    'agreement', s.agreement, 'questions', s.questions, 'answers', s.answers, 'body_sha256', s.body_sha256,
    'signed_name', s.signed_name, 'signer_relation', s.signer_relation, 'signature_kind', s.signature_kind, 'signature_png', s.signature_png,
    'method', s.method, 'signed_at', s.signed_at, 'sign_ip', s.sign_ip, 'sign_agent', s.sign_agent,
    'witnessed_by_name', (SELECT st.display_name FROM scheduler.staff st WHERE st.tenant_id = p_tenant AND st.user_id = s.witnessed_by),
    'client', coalesce(ct.name, b.customer_name), 'contact_id', s.contact_id, 'signer_email', s.signer_email,
    'booking_id', s.booking_id, 'booking_when', CASE WHEN b.id IS NOT NULL THEN to_char(b.starts_at AT TIME ZONE scheduler.tz(p_tenant), 'Dy DD Mon YYYY HH24:MI') END,
    'service', (SELECT name FROM scheduler.services WHERE id = b.service_id),
    'revoked_at', s.revoked_at, 'revoke_reason', s.revoke_reason,
    'revoked_by_name', (SELECT st.display_name FROM scheduler.staff st WHERE st.tenant_id = p_tenant AND st.user_id = s.revoked_by),
    'can_delete', scheduler.is_manager(p_tenant)) INTO x
  FROM scheduler.waiver_signatures s JOIN scheduler.waiver_forms f ON f.id = s.form_id
  LEFT JOIN crm.contacts ct ON ct.id = s.contact_id LEFT JOIN scheduler.bookings b ON b.id = s.booking_id
  WHERE s.id = p_signature AND s.tenant_id = p_tenant;
  IF x IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN x;
END $$;

-- The client withdraws a signed form (kept on file, no longer counts)
CREATE OR REPLACE FUNCTION scheduler.waiver_signature_revoke(p_tenant UUID, p_signature UUID, p_reason TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  UPDATE scheduler.waiver_signatures SET revoked_at = now(), revoked_by = auth.uid(), revoke_reason = nullif(left(btrim(coalesce(p_reason, '')), 500), '')
    WHERE id = p_signature AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('success', true);
END $$;

-- Remove a signed copy completely (signed by mistake, or an erasure request). Owners and admins only.
CREATE OR REPLACE FUNCTION scheduler.waiver_signature_delete(p_tenant UUID, p_signature UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  DELETE FROM scheduler.waiver_signatures WHERE id = p_signature AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('success', true);
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['waiver_overview(uuid)','waiver_form_save(uuid,jsonb)','waiver_form_delete(uuid,uuid)','waiver_rule_save(uuid,jsonb)',
    'waiver_rule_delete(uuid,uuid)','waiver_settings_save(uuid,jsonb)','waiver_booking_status(uuid,uuid)','waiver_sign_tablet(uuid,uuid,uuid,jsonb)',
    'waiver_client_forms(uuid,uuid)','waiver_signature_get(uuid,uuid)','waiver_signature_revoke(uuid,uuid,text)','waiver_signature_delete(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION scheduler.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION scheduler.%s TO authenticated', f);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- public signing page (no sign-in; the booking link is the key)
CREATE OR REPLACE FUNCTION public.booking_forms(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_booking UUID; b scheduler.bookings; needs JSONB;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT k.booking_id INTO v_booking FROM scheduler.booking_tokens k WHERE k.token = p_token;
  IF v_booking IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = v_booking;
  needs := scheduler.waiver_needs(b.id);
  RETURN json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = b.tenant_id),
    'service', (SELECT name FROM scheduler.services WHERE id = b.service_id),
    'when', scheduler.when_text(b.starts_at, scheduler.tz(b.tenant_id)),
    'name', b.customer_name,
    'open', b.status = 'booked',
    'forms', coalesce((SELECT jsonb_agg(jsonb_build_object('form_id', n->>'form_id', 'title', n->>'title', 'kind', n->>'kind',
        'description', n->>'description', 'version', (n->>'version')::int, 'signed', (n->>'signed')::boolean, 'signed_at', n->>'signed_at',
        'older_version_signed', (n->>'older_version_signed')::boolean)
        || CASE WHEN (n->>'signed')::boolean THEN '{}'::jsonb ELSE jsonb_build_object('questions', v.questions, 'agreement', v.agreement) END)
      FROM jsonb_array_elements(needs) n JOIN scheduler.waiver_versions v ON v.id = (n->>'version_id')::uuid), '[]'::jsonb)
  );
END $$;

-- p_data: { answers: {question id: answer}, signed_name, agree: true, signature: optional PNG data URL, relation: optional,
--           on_booking: true when signed straight after booking on the public page }
CREATE OR REPLACE FUNCTION public.booking_form_sign(p_token TEXT, p_form UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_booking UUID; v_id UUID;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT k.booking_id INTO v_booking FROM scheduler.booking_tokens k WHERE k.token = p_token;
  IF v_booking IS NULL THEN RAISE EXCEPTION 'This link is not available'; END IF;
  IF jsonb_typeof(coalesce(p_data, 'null'::jsonb)) <> 'object' THEN RAISE EXCEPTION 'Fill in the form and try again'; END IF;
  v_id := scheduler.waiver_record(v_booking, p_form, p_data, CASE WHEN coalesce(p_data->>'on_booking', '') = 'true' THEN 'online' ELSE 'link' END);
  RETURN json_build_object('signed', true, 'id', v_id);
END $$;

REVOKE ALL ON FUNCTION public.booking_forms(TEXT), public.booking_form_sign(TEXT, UUID, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.booking_forms(TEXT), public.booking_form_sign(TEXT, UUID, JSONB) TO anon, authenticated;

-- ---------------------------------------------------------------- email the signing link after booking
-- When the company turns it on (and email is connected), each new upcoming booking that still needs a form gets one
-- email with its own signing link, through the same queue and sender as booking reminders (446).
CREATE OR REPLACE FUNCTION scheduler.queue_waiver_links()
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE queued INT := 0;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN jsonb_build_object('queued', 0, 'connected', false); END IF;
  WITH due AS (
    SELECT b.id, b.tenant_id, b.customer_name, btrim(b.customer_email) AS email, b.starts_at, sv.name AS service, tn.name AS org,
      scheduler.tz(b.tenant_id) AS zone, k.token,
      (SELECT string_agg(m->>'title', ', ') FROM jsonb_array_elements(scheduler.waiver_missing(b.id)) m) AS forms
    FROM scheduler.bookings b
    JOIN scheduler.waiver_settings ws ON ws.tenant_id = b.tenant_id AND ws.email_link
    JOIN scheduler.services sv ON sv.id = b.service_id
    JOIN public.tenants tn ON tn.id = b.tenant_id
    JOIN scheduler.booking_tokens k ON k.booking_id = b.id
    WHERE b.status = 'booked' AND b.starts_at > now() AND b.created_at > now() - interval '2 days'
      AND b.customer_email ~* '^\s*[^@\s]+@[^@\s]+\.[^@\s]+\s*$'
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM scheduler.reminder_emails g WHERE g.booking_id = b.id AND g.kind = 'waiver')
      AND (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= date_trunc('day', now())) < 500),
  ins AS (
    INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
    SELECT tenant_id, id, 'waiver', email, left(format('Please sign before your %s', service), 200),
      format(E'Dear %s,\n\nThank you for booking %s on %s (%s time).\n\nBefore your visit, please read and sign: %s.\nIt takes a minute and you can do it here:\n%s\n\n%s',
        customer_name, service, to_char(starts_at AT TIME ZONE zone, 'FMDay FMDD FMMonth YYYY "at" HH24:MI'), zone, forms,
        accounting.app_url() || '/book/forms/' || token, org)
    FROM due WHERE forms IS NOT NULL
    ON CONFLICT (booking_id, kind) DO NOTHING RETURNING 1)
  SELECT count(*) INTO queued FROM ins;
  RETURN jsonb_build_object('queued', queued, 'connected', true);
END $$;
REVOKE ALL ON FUNCTION scheduler.queue_waiver_links() FROM PUBLIC, anon, authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'scheduler-waiver-links';
  PERFORM cron.schedule('scheduler-waiver-links', '*/10 * * * *', 'SELECT scheduler.queue_waiver_links()');
END $$;

-- ---------------------------------------------------------------- check-in
-- The live mark_attendance with one addition: marking someone attended checks their forms. A missing form whose
-- rule says block stops check-in; otherwise the result carries forms_missing so the page can warn.
CREATE OR REPLACE FUNCTION scheduler.mark_attendance(p_tenant uuid, p_booking uuid, p_value text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  val TEXT := nullif(btrim(coalesce(p_value, '')), '');
  missing JSONB := '[]'::jsonb;
  blocking TEXT;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Booking not found';
  END IF;
  IF b.status <> 'booked' THEN
    RAISE EXCEPTION 'This booking is cancelled';
  END IF;
  IF b.starts_at > now() THEN
    RAISE EXCEPTION 'You can mark this once the booking has started';
  END IF;
  IF val IS NOT NULL AND val NOT IN ('attended', 'no_show') THEN
    RAISE EXCEPTION 'Choose attended or no-show';
  END IF;
  IF val = 'attended' THEN
    missing := scheduler.waiver_missing(b.id);
    SELECT string_agg(m->>'title', ', ') INTO blocking FROM jsonb_array_elements(missing) m WHERE m->>'on_missing' = 'block';
    IF blocking IS NOT NULL AND b.attendance IS DISTINCT FROM 'attended' THEN
      RAISE EXCEPTION 'Check-in needs a signed form first: %. Open Scheduler, Forms to sign it on a tablet.', blocking;
    END IF;
  END IF;
  UPDATE scheduler.bookings SET attendance = val,
    attendance_at = CASE WHEN val IS NULL THEN NULL ELSE now() END,
    attendance_by = CASE WHEN val IS NULL THEN NULL ELSE auth.uid() END,
    updated_at = now()
  WHERE id = b.id;
  IF val = 'no_show' AND b.attendance IS DISTINCT FROM 'no_show'
     AND b.contact_id IS NOT NULL AND EXISTS (SELECT 1 FROM crm.contacts WHERE id = b.contact_id) THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
      VALUES (p_tenant, 'note', left('No-show: ' || (SELECT name FROM scheduler.services WHERE id = b.service_id)
        || ' on ' || scheduler.when_text(b.starts_at, scheduler.tz(p_tenant)), 300),
        b.contact_id, scheduler.current_member(p_tenant, b.staff_id));
  END IF;
  IF jsonb_array_length(missing) = 0 THEN
    RETURN scheduler.booking_json(b.id);
  END IF;
  RETURN (scheduler.booking_json(b.id)::jsonb
    || jsonb_build_object('forms_missing', (SELECT jsonb_agg(m->>'title') FROM jsonb_array_elements(missing) m)))::json;
END;
$function$;
