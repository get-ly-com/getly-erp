-- Migration 172: Clinical records for clinics, dental practices, vets and labs.
-- Lives in the scheduler schema next to bookings (appointments). Patients link to CRM contacts
-- (the patient themself, or the pet's owner). Health data is private:
--   * only owners/admins and members with an explicit clinical grant can read or write
--   * every opening of a patient record (and every lab report) is written to clinic_access_log
--   * RLS is on for every table with no policies, so tables can only be reached through these functions
-- Additive only.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS scheduler.clinic_staff (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  can_write BOOLEAN NOT NULL DEFAULT true,
  granted_by UUID,
  granted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_patients (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL DEFAULT 'person' CHECK (kind IN ('person', 'animal')),
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  date_of_birth DATE,
  sex TEXT,
  species TEXT,
  breed TEXT,
  colour TEXT,
  microchip TEXT,
  weight_kg NUMERIC(8,2),
  allergies TEXT,
  conditions TEXT,
  medications TEXT,
  notes TEXT,
  archived BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_patients_tenant_idx ON scheduler.clinic_patients (tenant_id, lower(name));
CREATE INDEX IF NOT EXISTS clinic_patients_contact_idx ON scheduler.clinic_patients (contact_id);

CREATE TABLE IF NOT EXISTS scheduler.clinic_visits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  booking_id UUID REFERENCES scheduler.bookings(id) ON DELETE SET NULL,
  visit_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  reason TEXT,
  findings TEXT,
  diagnosis TEXT,
  plan TEXT,
  written_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_visits_patient_idx ON scheduler.clinic_visits (patient_id, visit_at DESC);

CREATE TABLE IF NOT EXISTS scheduler.clinic_files (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  document_id UUID NOT NULL REFERENCES docs.documents(id) ON DELETE CASCADE,
  label TEXT,
  added_by UUID,
  added_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (patient_id, document_id)
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_consent_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 20000),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- A signed consent keeps its own copy of the wording, so later template edits never change what was signed
CREATE TABLE IF NOT EXISTS scheduler.clinic_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  template_id UUID REFERENCES scheduler.clinic_consent_templates(id) ON DELETE SET NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  body_sha256 TEXT NOT NULL,
  signed_name TEXT NOT NULL CHECK (length(signed_name) BETWEEN 2 AND 200),
  signer_relation TEXT NOT NULL DEFAULT 'patient',
  signed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  witnessed_by UUID,
  revoked_at TIMESTAMPTZ,
  revoked_by UUID,
  revoke_reason TEXT
);
CREATE INDEX IF NOT EXISTS clinic_consents_patient_idx ON scheduler.clinic_consents (patient_id, signed_at DESC);

CREATE TABLE IF NOT EXISTS scheduler.clinic_teeth (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  tooth TEXT NOT NULL CHECK (tooth ~ '^[1-8][1-8]$'),
  surfaces TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('condition', 'procedure')),
  label TEXT NOT NULL CHECK (length(label) BETWEEN 1 AND 200),
  status TEXT NOT NULL DEFAULT 'existing' CHECK (status IN ('existing', 'planned', 'done')),
  notes TEXT,
  recorded_by UUID,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_teeth_patient_idx ON scheduler.clinic_teeth (patient_id, tooth);

CREATE TABLE IF NOT EXISTS scheduler.clinic_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_plan_steps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES scheduler.clinic_plans(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  tooth TEXT CHECK (tooth IS NULL OR tooth ~ '^[1-8][1-8]$'),
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 300),
  fee NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (fee >= 0),
  decision TEXT NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending', 'accepted', 'declined')),
  decided_at TIMESTAMPTZ,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS clinic_plan_steps_plan_idx ON scheduler.clinic_plan_steps (plan_id, position);

CREATE TABLE IF NOT EXISTS scheduler.clinic_vaccinations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  vaccine TEXT NOT NULL CHECK (length(vaccine) BETWEEN 1 AND 200),
  given_on DATE,
  due_on DATE,
  batch TEXT,
  notes TEXT,
  recorded_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_vacc_due_idx ON scheduler.clinic_vaccinations (tenant_id, due_on);

CREATE TABLE IF NOT EXISTS scheduler.clinic_tests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
  sample_type TEXT,
  unit TEXT,
  ref_low NUMERIC,
  ref_high NUMERIC,
  ref_text TEXT,
  price NUMERIC(14,2),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_lab_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  booking_id UUID REFERENCES scheduler.bookings(id) ON DELETE SET NULL,
  order_number TEXT NOT NULL,
  sample_code TEXT NOT NULL,
  sample_type TEXT,
  status TEXT NOT NULL DEFAULT 'ordered' CHECK (status IN ('ordered', 'collected', 'received', 'testing', 'resulted', 'reported', 'cancelled')),
  priority TEXT NOT NULL DEFAULT 'routine' CHECK (priority IN ('routine', 'urgent')),
  notes TEXT,
  ordered_by UUID,
  ordered_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  collected_at TIMESTAMPTZ,
  received_at TIMESTAMPTZ,
  resulted_at TIMESTAMPTZ,
  reported_at TIMESTAMPTZ,
  reported_by UUID,
  UNIQUE (tenant_id, order_number)
);
CREATE INDEX IF NOT EXISTS clinic_lab_orders_status_idx ON scheduler.clinic_lab_orders (tenant_id, status, ordered_at DESC);

CREATE TABLE IF NOT EXISTS scheduler.clinic_lab_results (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES scheduler.clinic_lab_orders(id) ON DELETE CASCADE,
  test_id UUID REFERENCES scheduler.clinic_tests(id) ON DELETE SET NULL,
  test_name TEXT NOT NULL,
  unit TEXT,
  ref_low NUMERIC,
  ref_high NUMERIC,
  ref_text TEXT,
  value TEXT,
  flag TEXT CHECK (flag IS NULL OR flag IN ('low', 'normal', 'high', 'abnormal')),
  comment TEXT,
  entered_by UUID,
  entered_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS clinic_lab_results_order_idx ON scheduler.clinic_lab_results (order_id);

CREATE TABLE IF NOT EXISTS scheduler.clinic_claims (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  insurer TEXT NOT NULL CHECK (length(insurer) BETWEEN 1 AND 200),
  policy_number TEXT,
  claim_reference TEXT,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  amount_claimed NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (amount_claimed >= 0),
  amount_approved NUMERIC(14,2) CHECK (amount_approved IS NULL OR amount_approved >= 0),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'part_paid', 'paid', 'rejected')),
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_access_log (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID,
  patient_id UUID,
  action TEXT NOT NULL,
  detail TEXT,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_access_log_idx ON scheduler.clinic_access_log (tenant_id, at DESC);
CREATE INDEX IF NOT EXISTS clinic_access_log_patient_idx ON scheduler.clinic_access_log (patient_id, at DESC);

-- RLS on, no policies: nothing is readable through the table API, only through the functions below
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['clinic_staff','clinic_patients','clinic_visits','clinic_files','clinic_consent_templates','clinic_consents',
    'clinic_teeth','clinic_plans','clinic_plan_steps','clinic_vaccinations','clinic_tests','clinic_lab_orders','clinic_lab_results',
    'clinic_claims','clinic_access_log'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
REVOKE ALL ON SEQUENCE scheduler.clinic_access_log_id_seq FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- access helpers
-- 'manage' = owner/admin, 'write' = granted member, 'read' = granted read-only (or viewer), NULL = no access
CREATE OR REPLACE FUNCTION scheduler.clinic_level(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT; g scheduler.clinic_staff;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RETURN NULL; END IF;
  IF r IN ('owner', 'admin') THEN RETURN 'manage'; END IF;
  SELECT * INTO g FROM scheduler.clinic_staff WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF g.user_id IS NULL THEN RETURN NULL; END IF;
  IF g.can_write AND r <> 'viewer' THEN RETURN 'write'; END IF;
  RETURN 'read';
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_require(p_tenant UUID, p_need TEXT)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT := scheduler.clinic_level(p_tenant);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF l IS NULL THEN
    RAISE EXCEPTION 'Patient records are private. Ask an owner or admin to give you clinical access.';
  END IF;
  IF p_need = 'write' AND l = 'read' THEN RAISE EXCEPTION 'You can read patient records but not change them'; END IF;
  IF p_need = 'manage' AND l <> 'manage' THEN RAISE EXCEPTION 'Only owners and admins can do that'; END IF;
  RETURN l;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_log(p_tenant UUID, p_patient UUID, p_action TEXT, p_detail TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO scheduler.clinic_access_log (tenant_id, user_id, patient_id, action, detail)
  VALUES (p_tenant, auth.uid(), p_patient, p_action, left(p_detail, 300));
$$;

CREATE OR REPLACE FUNCTION scheduler.clinic_patient_of(p_tenant UUID, p_patient UUID)
RETURNS scheduler.clinic_patients LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients;
BEGIN
  SELECT * INTO p FROM scheduler.clinic_patients WHERE id = p_patient AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN p;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_txt(p JSONB, k TEXT, max_len INT DEFAULT 5000)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT nullif(left(btrim(p ->> k), max_len), '');
$$;

-- ---------------------------------------------------------------- overview and access grants
CREATE OR REPLACE FUNCTION scheduler.clinic_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  l := scheduler.clinic_level(p_tenant);
  IF l IS NULL THEN RETURN json_build_object('level', NULL); END IF;
  RETURN json_build_object(
    'level', l,
    'can_write', l IN ('manage', 'write'),
    'can_manage', l = 'manage',
    'patients', (SELECT count(*) FROM scheduler.clinic_patients WHERE tenant_id = p_tenant AND NOT archived),
    'animals', (SELECT count(*) FROM scheduler.clinic_patients WHERE tenant_id = p_tenant AND NOT archived AND kind = 'animal'),
    'vaccines_due', (SELECT count(*) FROM scheduler.clinic_vaccinations v WHERE v.tenant_id = p_tenant AND v.due_on <= current_date + 30
       AND NOT EXISTS (SELECT 1 FROM scheduler.clinic_vaccinations n WHERE n.patient_id = v.patient_id AND lower(n.vaccine) = lower(v.vaccine) AND n.given_on >= v.due_on)),
    'samples_open', (SELECT count(*) FROM scheduler.clinic_lab_orders WHERE tenant_id = p_tenant AND status NOT IN ('reported', 'cancelled')),
    'claims_open', (SELECT count(*) FROM scheduler.clinic_claims WHERE tenant_id = p_tenant AND status IN ('draft', 'submitted', 'approved', 'part_paid')),
    'team', CASE WHEN l = 'manage' THEN coalesce((
      SELECT json_agg(json_build_object('user_id', tm.user_id, 'email', u.email, 'role', tm.role,
        'granted', g.user_id IS NOT NULL OR tm.role IN ('owner', 'admin'), 'can_write', CASE WHEN tm.role IN ('owner', 'admin') THEN true ELSE coalesce(g.can_write, false) AND tm.role <> 'viewer' END,
        'granted_at', g.granted_at) ORDER BY u.email)
      FROM public.tenant_members tm JOIN auth.users u ON u.id = tm.user_id
      LEFT JOIN scheduler.clinic_staff g ON g.tenant_id = tm.tenant_id AND g.user_id = tm.user_id
      WHERE tm.tenant_id = p_tenant), '[]'::json) END
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_grant(p_tenant UUID, p_user UUID, p_can_write BOOLEAN DEFAULT true)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO scheduler.clinic_staff (tenant_id, user_id, can_write, granted_by)
  VALUES (p_tenant, p_user, coalesce(p_can_write, true), auth.uid())
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET can_write = EXCLUDED.can_write, granted_by = EXCLUDED.granted_by, granted_at = now();
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'grant', p_user::text || CASE WHEN p_can_write THEN ' read and write' ELSE ' read only' END);
  RETURN json_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_revoke(p_tenant UUID, p_user UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  DELETE FROM scheduler.clinic_staff WHERE tenant_id = p_tenant AND user_id = p_user;
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'revoke', p_user::text);
  RETURN json_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_access_log_list(p_tenant UUID, p_patient UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  RETURN coalesce((SELECT json_agg(x) FROM (
    SELECT l.at, l.action, l.detail, l.patient_id, p.name AS patient_name, u.email
    FROM scheduler.clinic_access_log l
    LEFT JOIN scheduler.clinic_patients p ON p.id = l.patient_id
    LEFT JOIN auth.users u ON u.id = l.user_id
    WHERE l.tenant_id = p_tenant AND (p_patient IS NULL OR l.patient_id = p_patient)
    ORDER BY l.at DESC LIMIT 300) x), '[]'::json);
END $$;

-- ---------------------------------------------------------------- patients
CREATE OR REPLACE FUNCTION scheduler.clinic_patients_list(p_tenant UUID, p_search TEXT DEFAULT NULL, p_kind TEXT DEFAULT NULL, p_archived BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  IF nullif(btrim(p_search), '') IS NOT NULL THEN
    PERFORM scheduler.clinic_log(p_tenant, NULL, 'search', p_search);
  END IF;
  RETURN coalesce((SELECT json_agg(x) FROM (
    SELECT p.id, p.kind, p.name, p.date_of_birth, p.species, p.breed, p.contact_id, c.name AS contact_name, c.phone AS contact_phone,
      (p.allergies IS NOT NULL) AS has_allergies,
      (SELECT max(v.visit_at) FROM scheduler.clinic_visits v WHERE v.patient_id = p.id) AS last_visit
    FROM scheduler.clinic_patients p LEFT JOIN crm.contacts c ON c.id = p.contact_id
    WHERE p.tenant_id = p_tenant AND p.archived = coalesce(p_archived, false)
      AND (p_kind IS NULL OR p.kind = p_kind)
      AND (nullif(btrim(p_search), '') IS NULL OR p.name ILIKE '%' || btrim(p_search) || '%' OR c.name ILIKE '%' || btrim(p_search) || '%'
           OR p.microchip ILIKE btrim(p_search) || '%')
    ORDER BY p.name LIMIT 500) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_patient_save(p_tenant UUID, p_patient JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_patient ->> 'id', '')::uuid; v_contact UUID := nullif(p_patient ->> 'contact_id', '')::uuid;
  v_kind TEXT := coalesce(nullif(p_patient ->> 'kind', ''), 'person');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  IF scheduler.clinic_txt(p_patient, 'name', 200) IS NULL THEN RAISE EXCEPTION 'Add a name'; END IF;
  IF v_kind NOT IN ('person', 'animal') THEN RAISE EXCEPTION 'Choose person or animal'; END IF;
  IF v_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_kind = 'animal' AND v_contact IS NULL THEN RAISE EXCEPTION 'Choose the owner for this animal'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_patients (tenant_id, kind, name, contact_id, created_by) VALUES (p_tenant, v_kind, scheduler.clinic_txt(p_patient, 'name', 200), v_contact, auth.uid())
    RETURNING id INTO v_id;
    PERFORM scheduler.clinic_log(p_tenant, v_id, 'create');
  ELSE
    PERFORM scheduler.clinic_patient_of(p_tenant, v_id);
    PERFORM scheduler.clinic_log(p_tenant, v_id, 'edit profile');
  END IF;
  UPDATE scheduler.clinic_patients SET
    kind = v_kind, name = scheduler.clinic_txt(p_patient, 'name', 200), contact_id = v_contact,
    date_of_birth = nullif(p_patient ->> 'date_of_birth', '')::date, sex = scheduler.clinic_txt(p_patient, 'sex', 40),
    species = scheduler.clinic_txt(p_patient, 'species', 80), breed = scheduler.clinic_txt(p_patient, 'breed', 120),
    colour = scheduler.clinic_txt(p_patient, 'colour', 80), microchip = scheduler.clinic_txt(p_patient, 'microchip', 60),
    weight_kg = nullif(p_patient ->> 'weight_kg', '')::numeric,
    allergies = scheduler.clinic_txt(p_patient, 'allergies'), conditions = scheduler.clinic_txt(p_patient, 'conditions'),
    medications = scheduler.clinic_txt(p_patient, 'medications'), notes = scheduler.clinic_txt(p_patient, 'notes'),
    archived = coalesce((p_patient ->> 'archived')::boolean, false), updated_at = now()
  WHERE id = v_id;
  RETURN v_id;
END $$;

-- The whole record in one call. Every call is logged.
CREATE OR REPLACE FUNCTION scheduler.clinic_patient_get(p_tenant UUID, p_patient UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; l TEXT;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  p := scheduler.clinic_patient_of(p_tenant, p_patient);
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'view');
  RETURN json_build_object(
    'level', l,
    'patient', (SELECT row_to_json(x) FROM (SELECT p.*, c.name AS contact_name, c.email AS contact_email, c.phone AS contact_phone
       FROM (SELECT 1) s LEFT JOIN crm.contacts c ON c.id = p.contact_id) x),
    'visits', coalesce((SELECT json_agg(x ORDER BY x.visit_at DESC) FROM (
       SELECT v.*, u.email AS written_by_email, sv.name AS service_name, b.starts_at AS booking_at
       FROM scheduler.clinic_visits v LEFT JOIN auth.users u ON u.id = v.written_by
       LEFT JOIN scheduler.bookings b ON b.id = v.booking_id LEFT JOIN scheduler.services sv ON sv.id = b.service_id
       WHERE v.patient_id = p.id) x), '[]'::json),
    'files', coalesce((SELECT json_agg(x ORDER BY x.added_at DESC) FROM (
       SELECT f.id, f.label, f.added_at, d.id AS document_id, d.name, d.mime_type, d.size_bytes
       FROM scheduler.clinic_files f JOIN docs.documents d ON d.id = f.document_id AND d.deleted_at IS NULL WHERE f.patient_id = p.id) x), '[]'::json),
    'consents', coalesce((SELECT json_agg(x ORDER BY x.signed_at DESC) FROM (
       SELECT c.*, u.email AS witnessed_by_email FROM scheduler.clinic_consents c LEFT JOIN auth.users u ON u.id = c.witnessed_by WHERE c.patient_id = p.id) x), '[]'::json),
    'teeth', coalesce((SELECT json_agg(t ORDER BY t.tooth, t.recorded_at) FROM scheduler.clinic_teeth t WHERE t.patient_id = p.id), '[]'::json),
    'plans', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
       SELECT pl.*, coalesce((SELECT json_agg(json_build_object('id', s.id, 'position', s.position, 'tooth', s.tooth, 'description', s.description,
           'fee', s.fee, 'decision', s.decision, 'decided_at', s.decided_at, 'invoice_id', s.invoice_id, 'invoice_number', i.invoice_number) ORDER BY s.position)
         FROM scheduler.clinic_plan_steps s LEFT JOIN accounting.invoices i ON i.id = s.invoice_id WHERE s.plan_id = pl.id), '[]'::json) AS steps
       FROM scheduler.clinic_plans pl WHERE pl.patient_id = p.id) x), '[]'::json),
    'vaccinations', coalesce((SELECT json_agg(v ORDER BY v.due_on NULLS LAST, v.given_on DESC) FROM scheduler.clinic_vaccinations v WHERE v.patient_id = p.id), '[]'::json),
    'lab_orders', coalesce((SELECT json_agg(x ORDER BY x.ordered_at DESC) FROM (
       SELECT o.id, o.order_number, o.sample_code, o.status, o.ordered_at, o.reported_at,
         (SELECT string_agg(r.test_name, ', ') FROM scheduler.clinic_lab_results r WHERE r.order_id = o.id) AS tests
       FROM scheduler.clinic_lab_orders o WHERE o.patient_id = p.id) x), '[]'::json),
    'claims', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
       SELECT cl.*, i.invoice_number FROM scheduler.clinic_claims cl LEFT JOIN accounting.invoices i ON i.id = cl.invoice_id WHERE cl.patient_id = p.id) x), '[]'::json),
    'bookings', coalesce((SELECT json_agg(x ORDER BY x.starts_at DESC) FROM (
       SELECT b.id, b.starts_at, b.status, sv.name AS service_name FROM scheduler.bookings b LEFT JOIN scheduler.services sv ON sv.id = b.service_id
       WHERE b.tenant_id = p_tenant AND p.contact_id IS NOT NULL AND b.contact_id = p.contact_id ORDER BY b.starts_at DESC LIMIT 30) x), '[]'::json),
    'recent_access', CASE WHEN l = 'manage' THEN coalesce((SELECT json_agg(x) FROM (
       SELECT a.at, a.action, u.email FROM scheduler.clinic_access_log a LEFT JOIN auth.users u ON u.id = a.user_id
       WHERE a.patient_id = p.id ORDER BY a.at DESC LIMIT 20) x), '[]'::json) END
  );
END $$;

-- ---------------------------------------------------------------- visits and files
CREATE OR REPLACE FUNCTION scheduler.clinic_visit_save(p_tenant UUID, p_visit JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_visit ->> 'id', '')::uuid; v_booking UUID := nullif(p_visit ->> 'booking_id', '')::uuid;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_visit ->> 'patient_id', '')::uuid);
  IF v_booking IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.bookings WHERE id = v_booking AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(scheduler.clinic_txt(p_visit, 'reason'), scheduler.clinic_txt(p_visit, 'findings'), scheduler.clinic_txt(p_visit, 'diagnosis'), scheduler.clinic_txt(p_visit, 'plan')) IS NULL THEN
    RAISE EXCEPTION 'Write something in the visit note';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_visits (tenant_id, patient_id, written_by) VALUES (p_tenant, p.id, auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_visits WHERE id = v_id AND patient_id = p.id) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_visits SET booking_id = v_booking,
    visit_at = coalesce(nullif(p_visit ->> 'visit_at', '')::timestamptz, (SELECT starts_at FROM scheduler.bookings WHERE id = v_booking), visit_at),
    reason = scheduler.clinic_txt(p_visit, 'reason', 1000), findings = scheduler.clinic_txt(p_visit, 'findings', 20000),
    diagnosis = scheduler.clinic_txt(p_visit, 'diagnosis', 2000), plan = scheduler.clinic_txt(p_visit, 'plan', 20000), updated_at = now()
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'write visit note');
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_documents(p_tenant UUID, p_search TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  RETURN coalesce((SELECT json_agg(x) FROM (
    SELECT d.id, d.name, d.mime_type, d.created_at FROM docs.documents d
    WHERE d.tenant_id = p_tenant AND d.deleted_at IS NULL AND (nullif(btrim(p_search), '') IS NULL OR d.name ILIKE '%' || btrim(p_search) || '%')
    ORDER BY d.created_at DESC LIMIT 50) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_file_add(p_tenant UUID, p_patient UUID, p_document UUID, p_label TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM scheduler.clinic_patient_of(p_tenant, p_patient);
  IF NOT EXISTS (SELECT 1 FROM docs.documents WHERE id = p_document AND tenant_id = p_tenant AND deleted_at IS NULL) THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO scheduler.clinic_files (tenant_id, patient_id, document_id, label, added_by)
  VALUES (p_tenant, p_patient, p_document, nullif(left(btrim(p_label), 200), ''), auth.uid())
  ON CONFLICT (patient_id, document_id) DO UPDATE SET label = EXCLUDED.label;
  PERFORM scheduler.clinic_log(p_tenant, p_patient, 'attach file');
  RETURN json_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_file_remove(p_tenant UUID, p_file UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_patient UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  DELETE FROM scheduler.clinic_files WHERE id = p_file AND tenant_id = p_tenant RETURNING patient_id INTO v_patient;
  IF v_patient IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, v_patient, 'unlink file');
  RETURN json_build_object('success', true);
END $$;

-- ---------------------------------------------------------------- consent forms
CREATE OR REPLACE FUNCTION scheduler.clinic_consent_templates_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN coalesce((SELECT json_agg(t ORDER BY t.is_active DESC, t.title) FROM scheduler.clinic_consent_templates t WHERE t.tenant_id = p_tenant), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_consent_template_save(p_tenant UUID, p_template JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_template ->> 'id', '')::uuid;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF scheduler.clinic_txt(p_template, 'title', 200) IS NULL OR scheduler.clinic_txt(p_template, 'body', 20000) IS NULL THEN
    RAISE EXCEPTION 'Add a title and the consent wording';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_consent_templates (tenant_id, title, body, created_by)
    VALUES (p_tenant, scheduler.clinic_txt(p_template, 'title', 200), scheduler.clinic_txt(p_template, 'body', 20000), auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE scheduler.clinic_consent_templates SET title = scheduler.clinic_txt(p_template, 'title', 200), body = scheduler.clinic_txt(p_template, 'body', 20000),
      is_active = coalesce((p_template ->> 'is_active')::boolean, true), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

-- Typed-name e-signature: the signer types their full name, we keep the time, the staff member who witnessed it
-- and a SHA-256 of the exact wording they agreed to (the same idea as the Documents e-sign trail).
CREATE OR REPLACE FUNCTION scheduler.clinic_consent_sign(p_tenant UUID, p_patient UUID, p_template UUID, p_signed_name TEXT, p_relation TEXT DEFAULT 'patient', p_agree BOOLEAN DEFAULT false)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t scheduler.clinic_consent_templates; v_id UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM scheduler.clinic_patient_of(p_tenant, p_patient);
  SELECT * INTO t FROM scheduler.clinic_consent_templates WHERE id = p_template AND tenant_id = p_tenant AND is_active;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT coalesce(p_agree, false) THEN RAISE EXCEPTION 'The signer must tick that they have read and agree'; END IF;
  IF length(btrim(coalesce(p_signed_name, ''))) < 2 THEN RAISE EXCEPTION 'The signer must type their full name'; END IF;
  INSERT INTO scheduler.clinic_consents (tenant_id, patient_id, template_id, title, body, body_sha256, signed_name, signer_relation, witnessed_by)
  VALUES (p_tenant, p_patient, t.id, t.title, t.body, encode(extensions.digest(t.body, 'sha256'), 'hex'), left(btrim(p_signed_name), 200),
    coalesce(nullif(left(btrim(p_relation), 60), ''), 'patient'), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, p_patient, 'consent signed', t.title);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_consent_revoke(p_tenant UUID, p_consent UUID, p_reason TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_patient UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  UPDATE scheduler.clinic_consents SET revoked_at = now(), revoked_by = auth.uid(), revoke_reason = nullif(left(btrim(p_reason), 500), '')
  WHERE id = p_consent AND tenant_id = p_tenant AND revoked_at IS NULL RETURNING patient_id INTO v_patient;
  IF v_patient IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, v_patient, 'consent withdrawn');
  RETURN json_build_object('success', true);
END $$;

-- ---------------------------------------------------------------- tooth chart
CREATE OR REPLACE FUNCTION scheduler.clinic_tooth_save(p_tenant UUID, p_entry JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_entry ->> 'id', '')::uuid; v_tooth TEXT := btrim(p_entry ->> 'tooth');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_entry ->> 'patient_id', '')::uuid);
  IF v_tooth IS NULL OR v_tooth !~ '^[1-8][1-8]$' THEN RAISE EXCEPTION 'Choose a tooth'; END IF;
  IF scheduler.clinic_txt(p_entry, 'label', 200) IS NULL THEN RAISE EXCEPTION 'Say what was found or done'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_teeth (tenant_id, patient_id, tooth, kind, label, recorded_by)
    VALUES (p_tenant, p.id, v_tooth, coalesce(nullif(p_entry ->> 'kind', ''), 'condition'), scheduler.clinic_txt(p_entry, 'label', 200), auth.uid())
    RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_teeth WHERE id = v_id AND patient_id = p.id) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_teeth SET tooth = v_tooth, kind = coalesce(nullif(p_entry ->> 'kind', ''), 'condition'),
    label = scheduler.clinic_txt(p_entry, 'label', 200), surfaces = scheduler.clinic_txt(p_entry, 'surfaces', 10),
    status = coalesce(nullif(p_entry ->> 'status', ''), 'existing'), notes = scheduler.clinic_txt(p_entry, 'notes', 2000)
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'tooth chart', v_tooth);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_tooth_remove(p_tenant UUID, p_entry UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_patient UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  DELETE FROM scheduler.clinic_teeth WHERE id = p_entry AND tenant_id = p_tenant RETURNING patient_id INTO v_patient;
  IF v_patient IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, v_patient, 'tooth chart entry removed');
  RETURN json_build_object('success', true);
END $$;

-- ---------------------------------------------------------------- treatment plans
-- Steps already invoiced are kept as they are; others are replaced by the list sent
CREATE OR REPLACE FUNCTION scheduler.clinic_plan_save(p_tenant UUID, p_plan JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_plan ->> 'id', '')::uuid; s JSONB; n INT := 0; v_step UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_plan ->> 'patient_id', '')::uuid);
  IF scheduler.clinic_txt(p_plan, 'title', 200) IS NULL THEN RAISE EXCEPTION 'Give the plan a name'; END IF;
  IF jsonb_typeof(p_plan -> 'steps') <> 'array' OR jsonb_array_length(p_plan -> 'steps') = 0 THEN RAISE EXCEPTION 'Add at least one step'; END IF;
  IF jsonb_array_length(p_plan -> 'steps') > 60 THEN RAISE EXCEPTION 'A plan can have up to 60 steps'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_plans (tenant_id, patient_id, title, created_by) VALUES (p_tenant, p.id, scheduler.clinic_txt(p_plan, 'title', 200), auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_plans WHERE id = v_id AND patient_id = p.id) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_plans SET title = scheduler.clinic_txt(p_plan, 'title', 200), notes = scheduler.clinic_txt(p_plan, 'notes', 5000), updated_at = now() WHERE id = v_id;
  DELETE FROM scheduler.clinic_plan_steps WHERE plan_id = v_id AND invoice_id IS NULL
    AND id NOT IN (SELECT nullif(x ->> 'id', '')::uuid FROM jsonb_array_elements(p_plan -> 'steps') x WHERE nullif(x ->> 'id', '') IS NOT NULL);
  FOR s IN SELECT * FROM jsonb_array_elements(p_plan -> 'steps') LOOP
    n := n + 1;
    IF scheduler.clinic_txt(s, 'description', 300) IS NULL THEN RAISE EXCEPTION 'Step % needs a description', n; END IF;
    IF coalesce(nullif(s ->> 'fee', '')::numeric, 0) < 0 THEN RAISE EXCEPTION 'Fees can''t be negative'; END IF;
    v_step := nullif(s ->> 'id', '')::uuid;
    IF v_step IS NOT NULL AND EXISTS (SELECT 1 FROM scheduler.clinic_plan_steps WHERE id = v_step AND plan_id = v_id) THEN
      UPDATE scheduler.clinic_plan_steps SET position = n,
        tooth = CASE WHEN invoice_id IS NULL THEN nullif(btrim(s ->> 'tooth'), '') ELSE tooth END,
        description = CASE WHEN invoice_id IS NULL THEN scheduler.clinic_txt(s, 'description', 300) ELSE description END,
        fee = CASE WHEN invoice_id IS NULL THEN round(coalesce(nullif(s ->> 'fee', '')::numeric, 0), 2) ELSE fee END
      WHERE id = v_step;
    ELSE
      INSERT INTO scheduler.clinic_plan_steps (tenant_id, plan_id, position, tooth, description, fee)
      VALUES (p_tenant, v_id, n, nullif(btrim(s ->> 'tooth'), ''), scheduler.clinic_txt(s, 'description', 300), round(coalesce(nullif(s ->> 'fee', '')::numeric, 0), 2));
    END IF;
  END LOOP;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'treatment plan saved', scheduler.clinic_txt(p_plan, 'title', 200));
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_plan_decide(p_tenant UUID, p_step UUID, p_decision TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_patient UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  IF p_decision NOT IN ('pending', 'accepted', 'declined') THEN RAISE EXCEPTION 'Choose accepted or declined'; END IF;
  UPDATE scheduler.clinic_plan_steps s SET decision = p_decision, decided_at = CASE WHEN p_decision = 'pending' THEN NULL ELSE now() END
  FROM scheduler.clinic_plans pl
  WHERE s.id = p_step AND s.tenant_id = p_tenant AND pl.id = s.plan_id AND s.invoice_id IS NULL
  RETURNING pl.patient_id INTO v_patient;
  IF v_patient IS NULL THEN RAISE EXCEPTION 'That step is already on an invoice, so its answer can''t change'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, v_patient, 'plan step ' || p_decision);
  RETURN json_build_object('success', true);
END $$;

-- Accepted, not-yet-invoiced steps become one draft invoice for the patient's contact (or the pet's owner).
-- The invoice stays a draft: the finance team reviews and issues it in Invoicing.
CREATE OR REPLACE FUNCTION scheduler.clinic_plan_invoice(p_tenant UUID, p_plan UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl scheduler.clinic_plans; p scheduler.clinic_patients; q crm.quotes; next_number BIGINT; inv accounting.invoices; v_lines JSONB; v_total NUMERIC;
  r TEXT;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
  SELECT * INTO pl FROM scheduler.clinic_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF pl.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  p := scheduler.clinic_patient_of(p_tenant, pl.patient_id);
  IF p.contact_id IS NULL THEN RAISE EXCEPTION 'Link this patient to a contact first, so the invoice knows who to bill'; END IF;
  SELECT jsonb_agg(jsonb_build_object('description', left(s.description || CASE WHEN s.tooth IS NOT NULL THEN ' (tooth ' || s.tooth || ')' ELSE '' END, 500),
      'quantity', 1, 'unit_price', s.fee) ORDER BY s.position), sum(s.fee)
    INTO v_lines, v_total
  FROM scheduler.clinic_plan_steps s WHERE s.plan_id = pl.id AND s.decision = 'accepted' AND s.invoice_id IS NULL;
  IF v_lines IS NULL THEN RAISE EXCEPTION 'No accepted steps are waiting to be invoiced'; END IF;
  q.tenant_id := p_tenant;
  q.contact_id := p.contact_id;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7));
  SELECT coalesce(max(substring(i.invoice_number FROM '^INV-(\d+)$')::bigint), 0) + 1 INTO next_number
    FROM accounting.invoices i WHERE i.tenant_id = p_tenant;
  INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, due_date, amount, currency, line_items, description)
  VALUES (p_tenant, 'INV-' || lpad(next_number::text, 4, '0'), crm.customer_for_quote(q), current_date, 0,
    accounting.base_currency(p_tenant), v_lines, left('Treatment plan: ' || pl.title, 500))
  RETURNING * INTO inv;
  UPDATE scheduler.clinic_plan_steps SET invoice_id = inv.id WHERE plan_id = pl.id AND decision = 'accepted' AND invoice_id IS NULL;
  INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
  VALUES (p_tenant, 'note', left('Invoice ' || inv.invoice_number || ' drafted from a treatment plan', 300), p.contact_id, auth.uid());
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'plan invoiced', inv.invoice_number);
  RETURN json_build_object('invoice_id', inv.id, 'invoice_number', inv.invoice_number, 'total', v_total);
END $$;

-- ---------------------------------------------------------------- vaccinations (pets, and people too)
CREATE OR REPLACE FUNCTION scheduler.clinic_vaccination_save(p_tenant UUID, p_entry JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_entry ->> 'id', '')::uuid; v_given DATE := nullif(p_entry ->> 'given_on', '')::date;
  v_due DATE := nullif(p_entry ->> 'due_on', '')::date;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_entry ->> 'patient_id', '')::uuid);
  IF scheduler.clinic_txt(p_entry, 'vaccine', 200) IS NULL THEN RAISE EXCEPTION 'Name the vaccine'; END IF;
  IF v_given IS NULL AND v_due IS NULL THEN RAISE EXCEPTION 'Add the date given or the date it is due'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_vaccinations (tenant_id, patient_id, vaccine, recorded_by) VALUES (p_tenant, p.id, scheduler.clinic_txt(p_entry, 'vaccine', 200), auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_vaccinations WHERE id = v_id AND patient_id = p.id) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_vaccinations SET vaccine = scheduler.clinic_txt(p_entry, 'vaccine', 200), given_on = v_given, due_on = v_due,
    batch = scheduler.clinic_txt(p_entry, 'batch', 80), notes = scheduler.clinic_txt(p_entry, 'notes', 1000)
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'vaccination saved');
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_vaccination_remove(p_tenant UUID, p_entry UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_patient UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  DELETE FROM scheduler.clinic_vaccinations WHERE id = p_entry AND tenant_id = p_tenant RETURNING patient_id INTO v_patient;
  IF v_patient IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, v_patient, 'vaccination removed');
  RETURN json_build_object('success', true);
END $$;

-- Due in the next p_days (or overdue), skipping ones already given on or after the due date
CREATE OR REPLACE FUNCTION scheduler.clinic_vaccinations_due(p_tenant UUID, p_days INT DEFAULT 30)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN coalesce((SELECT json_agg(x ORDER BY x.due_on) FROM (
    SELECT v.id, v.vaccine, v.due_on, p.id AS patient_id, p.name AS patient_name, p.species, c.name AS owner_name, c.phone AS owner_phone, c.email AS owner_email
    FROM scheduler.clinic_vaccinations v JOIN scheduler.clinic_patients p ON p.id = v.patient_id AND NOT p.archived
    LEFT JOIN crm.contacts c ON c.id = p.contact_id
    WHERE v.tenant_id = p_tenant AND v.due_on <= current_date + greatest(0, least(coalesce(p_days, 30), 365))
      AND NOT EXISTS (SELECT 1 FROM scheduler.clinic_vaccinations n WHERE n.patient_id = v.patient_id AND lower(n.vaccine) = lower(v.vaccine) AND n.given_on >= v.due_on)
    LIMIT 500) x), '[]'::json);
END $$;

-- ---------------------------------------------------------------- lab: tests, orders, samples, results, reports
CREATE OR REPLACE FUNCTION scheduler.clinic_tests_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN coalesce((SELECT json_agg(t ORDER BY t.is_active DESC, t.name) FROM scheduler.clinic_tests t WHERE t.tenant_id = p_tenant), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_test_save(p_tenant UUID, p_test JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_test ->> 'id', '')::uuid; lo NUMERIC := nullif(p_test ->> 'ref_low', '')::numeric; hi NUMERIC := nullif(p_test ->> 'ref_high', '')::numeric;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  IF scheduler.clinic_txt(p_test, 'name', 200) IS NULL THEN RAISE EXCEPTION 'Name the test'; END IF;
  IF lo IS NOT NULL AND hi IS NOT NULL AND lo > hi THEN RAISE EXCEPTION 'The low end of the range must be below the high end'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_tests (tenant_id, name) VALUES (p_tenant, scheduler.clinic_txt(p_test, 'name', 200)) RETURNING id INTO v_id;
  END IF;
  UPDATE scheduler.clinic_tests SET name = scheduler.clinic_txt(p_test, 'name', 200), code = scheduler.clinic_txt(p_test, 'code', 40),
    sample_type = scheduler.clinic_txt(p_test, 'sample_type', 80), unit = scheduler.clinic_txt(p_test, 'unit', 40), ref_low = lo, ref_high = hi,
    ref_text = scheduler.clinic_txt(p_test, 'ref_text', 200), price = nullif(p_test ->> 'price', '')::numeric,
    is_active = coalesce((p_test ->> 'is_active')::boolean, true)
  WHERE id = v_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_lab_order_create(p_tenant UUID, p_patient UUID, p_tests UUID[], p_priority TEXT DEFAULT 'routine', p_notes TEXT DEFAULT NULL, p_booking UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID; v_num BIGINT; v_number TEXT; v_code TEXT; v_count INT;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM scheduler.clinic_patient_of(p_tenant, p_patient);
  IF p_booking IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT count(*) INTO v_count FROM scheduler.clinic_tests WHERE tenant_id = p_tenant AND is_active AND id = ANY(coalesce(p_tests, '{}'));
  IF v_count = 0 THEN RAISE EXCEPTION 'Choose at least one test'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'clinic_lab', 0));
  SELECT coalesce(max(substring(order_number FROM '^LAB-(\d+)$')::bigint), 0) + 1 INTO v_num FROM scheduler.clinic_lab_orders WHERE tenant_id = p_tenant;
  v_number := 'LAB-' || lpad(v_num::text, 5, '0');
  v_code := 'S' || to_char(now(), 'YYMMDD') || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 5));
  INSERT INTO scheduler.clinic_lab_orders (tenant_id, patient_id, booking_id, order_number, sample_code, sample_type, priority, notes, ordered_by)
  VALUES (p_tenant, p_patient, p_booking, v_number, v_code,
    (SELECT string_agg(DISTINCT sample_type, ', ') FROM scheduler.clinic_tests WHERE tenant_id = p_tenant AND id = ANY(p_tests)),
    CASE WHEN p_priority = 'urgent' THEN 'urgent' ELSE 'routine' END, nullif(left(btrim(p_notes), 2000), ''), auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO scheduler.clinic_lab_results (tenant_id, order_id, test_id, test_name, unit, ref_low, ref_high, ref_text)
  SELECT p_tenant, v_id, t.id, t.name, t.unit, t.ref_low, t.ref_high, t.ref_text
  FROM scheduler.clinic_tests t WHERE t.tenant_id = p_tenant AND t.is_active AND t.id = ANY(p_tests) ORDER BY t.name;
  PERFORM scheduler.clinic_log(p_tenant, p_patient, 'lab order', v_number);
  RETURN json_build_object('id', v_id, 'order_number', v_number, 'sample_code', v_code);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_lab_orders_list(p_tenant UUID, p_status TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN coalesce((SELECT json_agg(x ORDER BY x.priority = 'urgent' DESC, x.ordered_at DESC) FROM (
    SELECT o.id, o.order_number, o.sample_code, o.sample_type, o.status, o.priority, o.ordered_at, o.collected_at, o.received_at, o.resulted_at, o.reported_at,
      p.id AS patient_id, p.name AS patient_name,
      (SELECT count(*) FROM scheduler.clinic_lab_results r WHERE r.order_id = o.id) AS tests,
      (SELECT count(*) FROM scheduler.clinic_lab_results r WHERE r.order_id = o.id AND r.value IS NOT NULL) AS done,
      (SELECT string_agg(r.test_name, ', ') FROM scheduler.clinic_lab_results r WHERE r.order_id = o.id) AS test_names
    FROM scheduler.clinic_lab_orders o JOIN scheduler.clinic_patients p ON p.id = o.patient_id
    WHERE o.tenant_id = p_tenant
      AND (p_status IS NULL OR (p_status = 'open' AND o.status NOT IN ('reported', 'cancelled')) OR o.status = p_status)
      AND (nullif(btrim(p_search), '') IS NULL OR o.order_number ILIKE '%' || btrim(p_search) || '%' OR o.sample_code ILIKE '%' || btrim(p_search) || '%' OR p.name ILIKE '%' || btrim(p_search) || '%')
    ORDER BY o.ordered_at DESC LIMIT 300) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_lab_status(p_tenant UUID, p_order UUID, p_status TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.clinic_lab_orders;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  IF p_status NOT IN ('ordered', 'collected', 'received', 'testing', 'cancelled') THEN RAISE EXCEPTION 'Choose a sample status'; END IF;
  SELECT * INTO o FROM scheduler.clinic_lab_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status = 'reported' THEN RAISE EXCEPTION 'This report has been released, so the sample status is locked'; END IF;
  UPDATE scheduler.clinic_lab_orders SET status = p_status,
    collected_at = CASE WHEN p_status IN ('collected', 'received', 'testing') THEN coalesce(collected_at, now()) ELSE collected_at END,
    received_at = CASE WHEN p_status IN ('received', 'testing') THEN coalesce(received_at, now()) ELSE received_at END
  WHERE id = o.id;
  PERFORM scheduler.clinic_log(p_tenant, o.patient_id, 'sample ' || p_status, o.order_number);
  RETURN json_build_object('success', true);
END $$;

-- p_results: [{id, value, comment}]. Flags are worked out from the reference range when the value is a number.
-- p_release true marks the report final (reported); after that results are locked.
CREATE OR REPLACE FUNCTION scheduler.clinic_lab_results_save(p_tenant UUID, p_order UUID, p_results JSONB, p_release BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.clinic_lab_orders; r JSONB; v_val TEXT; v_num NUMERIC; res scheduler.clinic_lab_results; v_flag TEXT; v_missing INT;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO o FROM scheduler.clinic_lab_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status IN ('reported', 'cancelled') THEN RAISE EXCEPTION 'This order is closed, so results can''t change'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_results, '[]'::jsonb)) LOOP
    SELECT * INTO res FROM scheduler.clinic_lab_results WHERE id = nullif(r ->> 'id', '')::uuid AND order_id = o.id;
    IF res.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    v_val := nullif(left(btrim(r ->> 'value'), 200), '');
    v_num := CASE WHEN v_val ~ '^[-+]?[0-9]*\.?[0-9]+$' THEN v_val::numeric END;
    v_flag := CASE WHEN v_val IS NULL THEN NULL
      WHEN v_num IS NOT NULL AND res.ref_low IS NOT NULL AND v_num < res.ref_low THEN 'low'
      WHEN v_num IS NOT NULL AND res.ref_high IS NOT NULL AND v_num > res.ref_high THEN 'high'
      WHEN v_num IS NOT NULL AND (res.ref_low IS NOT NULL OR res.ref_high IS NOT NULL) THEN 'normal'
      WHEN nullif(r ->> 'flag', '') IN ('normal', 'abnormal') THEN r ->> 'flag'
      ELSE NULL END;
    UPDATE scheduler.clinic_lab_results SET value = v_val, flag = v_flag, comment = nullif(left(btrim(r ->> 'comment'), 1000), ''),
      entered_by = CASE WHEN v_val IS DISTINCT FROM res.value THEN auth.uid() ELSE entered_by END,
      entered_at = CASE WHEN v_val IS DISTINCT FROM res.value THEN now() ELSE entered_at END
    WHERE id = res.id;
  END LOOP;
  SELECT count(*) INTO v_missing FROM scheduler.clinic_lab_results WHERE order_id = o.id AND value IS NULL;
  IF coalesce(p_release, false) THEN
    IF v_missing > 0 THEN RAISE EXCEPTION 'Enter every result before releasing the report (% to go)', v_missing; END IF;
    UPDATE scheduler.clinic_lab_orders SET status = 'reported', resulted_at = coalesce(resulted_at, now()), reported_at = now(), reported_by = auth.uid(),
      collected_at = coalesce(collected_at, now()), received_at = coalesce(received_at, now()) WHERE id = o.id;
  ELSIF v_missing = 0 THEN
    UPDATE scheduler.clinic_lab_orders SET status = 'resulted', resulted_at = coalesce(resulted_at, now()) WHERE id = o.id;
  ELSE
    UPDATE scheduler.clinic_lab_orders SET status = CASE WHEN status IN ('ordered', 'collected', 'received') THEN 'testing' ELSE status END WHERE id = o.id;
  END IF;
  PERFORM scheduler.clinic_log(p_tenant, o.patient_id, CASE WHEN p_release THEN 'report released' ELSE 'results entered' END, o.order_number);
  RETURN json_build_object('success', true, 'missing', v_missing);
END $$;

-- The printable report (and the result entry screen). Logged as a read.
CREATE OR REPLACE FUNCTION scheduler.clinic_lab_report(p_tenant UUID, p_order UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.clinic_lab_orders; l TEXT;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  SELECT * INTO o FROM scheduler.clinic_lab_orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, o.patient_id, 'view lab report', o.order_number);
  RETURN json_build_object(
    'can_write', l IN ('manage', 'write'),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'order', (SELECT row_to_json(x) FROM (SELECT o.*, u.email AS ordered_by_email, ru.email AS reported_by_email
       FROM (SELECT 1) s LEFT JOIN auth.users u ON u.id = o.ordered_by LEFT JOIN auth.users ru ON ru.id = o.reported_by) x),
    'patient', (SELECT row_to_json(x) FROM (SELECT p.id, p.name, p.kind, p.date_of_birth, p.sex, p.species, p.breed, c.name AS contact_name
       FROM scheduler.clinic_patients p LEFT JOIN crm.contacts c ON c.id = p.contact_id WHERE p.id = o.patient_id) x),
    'results', coalesce((SELECT json_agg(r ORDER BY r.test_name) FROM scheduler.clinic_lab_results r WHERE r.order_id = o.id), '[]'::json)
  );
END $$;

-- ---------------------------------------------------------------- insurance claims (simple record + status)
CREATE OR REPLACE FUNCTION scheduler.clinic_claim_save(p_tenant UUID, p_claim JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_claim ->> 'id', '')::uuid; v_inv UUID := nullif(p_claim ->> 'invoice_id', '')::uuid;
  v_status TEXT := coalesce(nullif(p_claim ->> 'status', ''), 'draft');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_claim ->> 'patient_id', '')::uuid);
  IF scheduler.clinic_txt(p_claim, 'insurer', 200) IS NULL THEN RAISE EXCEPTION 'Name the insurer'; END IF;
  IF v_status NOT IN ('draft', 'submitted', 'approved', 'part_paid', 'paid', 'rejected') THEN RAISE EXCEPTION 'Choose a claim status'; END IF;
  IF v_inv IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.invoices WHERE id = v_inv AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_claims (tenant_id, patient_id, insurer, created_by) VALUES (p_tenant, p.id, scheduler.clinic_txt(p_claim, 'insurer', 200), auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_claims WHERE id = v_id AND patient_id = p.id) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_claims SET insurer = scheduler.clinic_txt(p_claim, 'insurer', 200), policy_number = scheduler.clinic_txt(p_claim, 'policy_number', 80),
    claim_reference = scheduler.clinic_txt(p_claim, 'claim_reference', 80), invoice_id = v_inv,
    amount_claimed = round(coalesce(nullif(p_claim ->> 'amount_claimed', '')::numeric, 0), 2),
    amount_approved = round(nullif(p_claim ->> 'amount_approved', '')::numeric, 2),
    status = v_status, notes = scheduler.clinic_txt(p_claim, 'notes', 2000), updated_at = now()
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'claim ' || v_status);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_claims_list(p_tenant UUID, p_status TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN coalesce((SELECT json_agg(x ORDER BY x.updated_at DESC) FROM (
    SELECT c.*, p.name AS patient_name, i.invoice_number FROM scheduler.clinic_claims c JOIN scheduler.clinic_patients p ON p.id = c.patient_id
    LEFT JOIN accounting.invoices i ON i.id = c.invoice_id
    WHERE c.tenant_id = p_tenant AND (p_status IS NULL OR (p_status = 'open' AND c.status IN ('draft', 'submitted', 'approved', 'part_paid')) OR c.status = p_status)
    LIMIT 500) x), '[]'::json);
END $$;

-- ---------------------------------------------------------------- grants
DO $$
DECLARE f RECORD;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname LIKE 'clinic\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname IN ('clinic_level', 'clinic_require', 'clinic_log', 'clinic_patient_of', 'clinic_txt') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
