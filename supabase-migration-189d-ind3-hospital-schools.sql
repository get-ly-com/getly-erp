-- Migration 189d: Hospitals with inpatients, and schools at scale.
-- (189, 189b and 189c were already taken by the AI install migrations.)
-- Applied live in three parts: 189d_ind3_hospital_schools (hospital), 189e_ind3_school_scale (school tables), 189d_ind3_school_functions (school functions).
--
-- Hospital (scheduler schema, next to the clinical records from migration 172):
--   wards, beds, admissions (stays) linked to scheduler.clinic_patients, bed moves (transfers),
--   nursing chart (vitals, medication given, notes), charges accrued on the stay (daily bed charge + services),
--   and a discharge that issues ONE invoice through accounting.issue_invoice_from_lines.
--   Same privacy as clinical records: scheduler.clinic_require (owner/admin or explicit clinical grant),
--   every read of a stay or the bed board is written to scheduler.clinic_access_log.
--
-- School (learning schema, next to round-1 classes, terms, subjects and marks from migration 176):
--   timetable (rooms, teachers, periods, slots) with hard clash protection,
--   exams inside a term with weights, a grade scale the school sets, exam report card, and a roll-up into the
--   round-1 term marks so the existing report card and parent link show the result,
--   school transport (routes, stops, students per route) and monthly transport fee invoices.
-- RLS on, no policies: tables are reached only through the functions. Additive only.

-- =================================================================== HOSPITAL
CREATE TABLE IF NOT EXISTS scheduler.hosp_wards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  kind TEXT,
  daily_rate NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (daily_rate >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hosp_wards_name_uq ON scheduler.hosp_wards (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS scheduler.hosp_beds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ward_id UUID NOT NULL REFERENCES scheduler.hosp_wards(id) ON DELETE CASCADE,
  label TEXT NOT NULL CHECK (length(label) BETWEEN 1 AND 40),
  -- 'occupied' is never stored: a bed is occupied when a stay has an open move into it
  status TEXT NOT NULL DEFAULT 'free' CHECK (status IN ('free', 'cleaning', 'out_of_service')),
  daily_rate NUMERIC(14,2) CHECK (daily_rate IS NULL OR daily_rate >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hosp_beds_label_uq ON scheduler.hosp_beds (ward_id, lower(label));

CREATE TABLE IF NOT EXISTS scheduler.hosp_stays (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'admitted' CHECK (status IN ('admitted', 'discharged')),
  admitted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  reason TEXT,
  doctor TEXT,
  discharged_at TIMESTAMPTZ,
  discharge_note TEXT,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_by UUID,
  discharged_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
-- A patient can only be in one bed at a time
CREATE UNIQUE INDEX IF NOT EXISTS hosp_stays_one_open ON scheduler.hosp_stays (patient_id) WHERE status = 'admitted';
CREATE INDEX IF NOT EXISTS hosp_stays_tenant_idx ON scheduler.hosp_stays (tenant_id, status, admitted_at DESC);

CREATE TABLE IF NOT EXISTS scheduler.hosp_bed_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  bed_id UUID NOT NULL REFERENCES scheduler.hosp_beds(id) ON DELETE CASCADE,
  daily_rate NUMERIC(14,2) NOT NULL DEFAULT 0,
  from_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  to_at TIMESTAMPTZ,
  note TEXT,
  moved_by UUID
);
-- A bed can only hold one patient, and a stay can only be in one bed
CREATE UNIQUE INDEX IF NOT EXISTS hosp_moves_bed_open ON scheduler.hosp_bed_moves (bed_id) WHERE to_at IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS hosp_moves_stay_open ON scheduler.hosp_bed_moves (stay_id) WHERE to_at IS NULL;
CREATE INDEX IF NOT EXISTS hosp_moves_stay_idx ON scheduler.hosp_bed_moves (stay_id, from_at);

CREATE TABLE IF NOT EXISTS scheduler.hosp_charges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('bed', 'service')),
  charge_day DATE,
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 300),
  quantity NUMERIC(12,2) NOT NULL DEFAULT 1 CHECK (quantity > 0),
  unit_price NUMERIC(14,2) NOT NULL CHECK (unit_price >= 0),
  added_by UUID,
  added_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- One bed charge per stay per day, so posting twice never double-bills
CREATE UNIQUE INDEX IF NOT EXISTS hosp_charges_bed_day ON scheduler.hosp_charges (stay_id, charge_day) WHERE kind = 'bed';
CREATE INDEX IF NOT EXISTS hosp_charges_stay_idx ON scheduler.hosp_charges (stay_id, added_at);

CREATE TABLE IF NOT EXISTS scheduler.hosp_chart (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('vitals', 'medication', 'note')),
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  temp_c NUMERIC(4,1) CHECK (temp_c IS NULL OR temp_c BETWEEN 25 AND 45),
  pulse INT CHECK (pulse IS NULL OR pulse BETWEEN 0 AND 300),
  resp_rate INT CHECK (resp_rate IS NULL OR resp_rate BETWEEN 0 AND 100),
  bp_sys INT CHECK (bp_sys IS NULL OR bp_sys BETWEEN 0 AND 300),
  bp_dia INT CHECK (bp_dia IS NULL OR bp_dia BETWEEN 0 AND 250),
  spo2 INT CHECK (spo2 IS NULL OR spo2 BETWEEN 0 AND 100),
  pain INT CHECK (pain IS NULL OR pain BETWEEN 0 AND 10),
  drug TEXT,
  dose TEXT,
  route TEXT,
  note TEXT,
  recorded_by UUID,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS hosp_chart_stay_idx ON scheduler.hosp_chart (stay_id, at DESC);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['hosp_wards','hosp_beds','hosp_stays','hosp_bed_moves','hosp_charges','hosp_chart'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION scheduler.hosp_stay_of(p_tenant UUID, p_stay UUID, p_lock BOOLEAN DEFAULT false)
RETURNS scheduler.hosp_stays LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays;
BEGIN
  IF p_lock THEN
    SELECT * INTO s FROM scheduler.hosp_stays WHERE id = p_stay AND tenant_id = p_tenant FOR UPDATE;
  ELSE
    SELECT * INTO s FROM scheduler.hosp_stays WHERE id = p_stay AND tenant_id = p_tenant;
  END IF;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN s;
END $$;

-- The bed charge rule: every calendar day from the admission day up to (not including) the day the
-- patient leaves, at least one day. Each day is charged at the rate of the bed the patient was in at the end of that day.
-- Posts only days not yet charged, so it is safe to run any number of times.
CREATE OR REPLACE FUNCTION scheduler.hosp_post_bed_days(p_tenant UUID, p_stay UUID, p_through DATE)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; d DATE; m RECORD; n INT := 0;
BEGIN
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  d := s.admitted_at::date;
  WHILE d <= p_through LOOP
    SELECT mv.daily_rate, b.label, w.name AS ward INTO m
      FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id JOIN scheduler.hosp_wards w ON w.id = b.ward_id
      WHERE mv.stay_id = s.id AND mv.from_at < (d + 1)::timestamptz
      ORDER BY mv.from_at DESC LIMIT 1;
    IF m.ward IS NOT NULL THEN
      INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, charge_day, description, quantity, unit_price, added_by)
      VALUES (p_tenant, s.id, 'bed', d, left(m.ward || ', bed ' || m.label || ', ' || to_char(d, 'DD Mon YYYY'), 300), 1, m.daily_rate, auth.uid())
      ON CONFLICT (stay_id, charge_day) WHERE kind = 'bed' DO NOTHING;
      IF FOUND THEN n := n + 1; END IF;
    END IF;
    d := d + 1;
  END LOOP;
  RETURN n;
END $$;

-- ------------------------------------------------------------- wards and beds (owners and admins)
CREATE OR REPLACE FUNCTION scheduler.hosp_ward_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_rate NUMERIC := coalesce(nullif(p_data ->> 'daily_rate', '')::numeric, 0);
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF scheduler.clinic_txt(p_data, 'name', 120) IS NULL THEN RAISE EXCEPTION 'Give the ward a name'; END IF;
  IF v_rate < 0 THEN RAISE EXCEPTION 'The daily bed charge can''t be negative'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_wards WHERE tenant_id = p_tenant AND lower(name) = lower(scheduler.clinic_txt(p_data, 'name', 120)) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a ward with that name';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.hosp_wards (tenant_id, name) VALUES (p_tenant, scheduler.clinic_txt(p_data, 'name', 120)) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.hosp_wards WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.hosp_wards SET name = scheduler.clinic_txt(p_data, 'name', 120), kind = scheduler.clinic_txt(p_data, 'kind', 80),
    daily_rate = v_rate, is_active = coalesce((p_data ->> 'is_active')::boolean, true),
    position = coalesce(nullif(p_data ->> 'position', '')::int, position)
  WHERE id = v_id;
  -- Adding beds in one go: "beds": 6 adds beds 1..6 after the last number used
  IF coalesce(nullif(p_data ->> 'add_beds', '')::int, 0) > 0 THEN
    IF (p_data ->> 'add_beds')::int > 200 THEN RAISE EXCEPTION 'Add up to 200 beds at a time'; END IF;
    INSERT INTO scheduler.hosp_beds (tenant_id, ward_id, label)
    SELECT p_tenant, v_id, (coalesce((SELECT max(label::int) FROM scheduler.hosp_beds WHERE ward_id = v_id AND label ~ '^\d{1,6}$'), 0) + g)::text
    FROM generate_series(1, (p_data ->> 'add_beds')::int) g;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_bed_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_ward UUID := nullif(p_data ->> 'ward_id', '')::uuid;
  v_rate NUMERIC := nullif(p_data ->> 'daily_rate', '')::numeric; v_active BOOLEAN := coalesce((p_data ->> 'is_active')::boolean, true);
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF NOT EXISTS (SELECT 1 FROM scheduler.hosp_wards WHERE id = v_ward AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a ward'; END IF;
  IF scheduler.clinic_txt(p_data, 'label', 40) IS NULL THEN RAISE EXCEPTION 'Give the bed a name or number'; END IF;
  IF v_rate < 0 THEN RAISE EXCEPTION 'The daily bed charge can''t be negative'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_beds WHERE ward_id = v_ward AND lower(label) = lower(scheduler.clinic_txt(p_data, 'label', 40)) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'That ward already has a bed with that name';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.hosp_beds (tenant_id, ward_id, label) VALUES (p_tenant, v_ward, scheduler.clinic_txt(p_data, 'label', 40)) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.hosp_beds WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF NOT v_active AND EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves WHERE bed_id = v_id AND to_at IS NULL) THEN
    RAISE EXCEPTION 'A patient is in this bed. Move them before taking the bed away.';
  END IF;
  UPDATE scheduler.hosp_beds SET ward_id = v_ward, label = scheduler.clinic_txt(p_data, 'label', 40), daily_rate = v_rate, is_active = v_active WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_bed_status(p_tenant UUID, p_bed UUID, p_status TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  IF p_status NOT IN ('free', 'cleaning', 'out_of_service') THEN RAISE EXCEPTION 'Choose free, cleaning or out of service'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.hosp_beds WHERE id = p_bed AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves WHERE bed_id = p_bed AND to_at IS NULL) THEN
    RAISE EXCEPTION 'A patient is in this bed. Discharge or move them first.';
  END IF;
  UPDATE scheduler.hosp_beds SET status = p_status WHERE id = p_bed;
  RETURN json_build_object('success', true);
END $$;

-- ------------------------------------------------------------- bed board
CREATE OR REPLACE FUNCTION scheduler.hosp_board(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'view bed board');
  RETURN json_build_object(
    'level', l, 'can_write', l IN ('manage', 'write'), 'can_manage', l = 'manage',
    'currency', accounting.base_currency(p_tenant),
    'wards', coalesce((SELECT json_agg(json_build_object('id', w.id, 'name', w.name, 'kind', w.kind, 'daily_rate', w.daily_rate, 'is_active', w.is_active,
        'beds', coalesce((SELECT json_agg(json_build_object('id', b.id, 'label', b.label, 'daily_rate', b.daily_rate, 'is_active', b.is_active,
            'state', CASE WHEN o.stay_id IS NOT NULL THEN 'occupied' ELSE b.status END,
            'stay_id', o.stay_id, 'stay_number', o.number, 'patient_name', o.patient_name, 'admitted_at', o.admitted_at, 'since', o.from_at)
            ORDER BY CASE WHEN b.label ~ '^\d{1,6}$' THEN lpad(b.label, 6, '0') ELSE b.label END)
          FROM scheduler.hosp_beds b
          LEFT JOIN LATERAL (SELECT mv.stay_id, mv.from_at, s.number, s.admitted_at, p.name AS patient_name
              FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_stays s ON s.id = mv.stay_id JOIN scheduler.clinic_patients p ON p.id = s.patient_id
              WHERE mv.bed_id = b.id AND mv.to_at IS NULL) o ON true
          WHERE b.ward_id = w.id AND (b.is_active OR o.stay_id IS NOT NULL)), '[]'::json)
      ) ORDER BY w.position, w.name) FROM scheduler.hosp_wards w WHERE w.tenant_id = p_tenant), '[]'::json),
    'counts', (SELECT json_build_object(
        'beds', count(*),
        'occupied', count(*) FILTER (WHERE EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves mv WHERE mv.bed_id = b.id AND mv.to_at IS NULL)),
        'cleaning', count(*) FILTER (WHERE b.status = 'cleaning' AND NOT EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves mv WHERE mv.bed_id = b.id AND mv.to_at IS NULL)),
        'free', count(*) FILTER (WHERE b.status = 'free' AND NOT EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves mv WHERE mv.bed_id = b.id AND mv.to_at IS NULL)))
      FROM scheduler.hosp_beds b JOIN scheduler.hosp_wards w ON w.id = b.ward_id WHERE b.tenant_id = p_tenant AND b.is_active AND w.is_active),
    'discharged_recent', coalesce((SELECT json_agg(x) FROM (
        SELECT s.id, s.number, p.name AS patient_name, s.admitted_at, s.discharged_at, i.invoice_number, s.invoice_id
        FROM scheduler.hosp_stays s JOIN scheduler.clinic_patients p ON p.id = s.patient_id LEFT JOIN accounting.invoices i ON i.id = s.invoice_id
        WHERE s.tenant_id = p_tenant AND s.status = 'discharged' ORDER BY s.discharged_at DESC LIMIT 15) x), '[]'::json)
  );
END $$;

-- ------------------------------------------------------------- admit, transfer
CREATE OR REPLACE FUNCTION scheduler.hosp_take_bed(p_tenant UUID, p_bed UUID)
RETURNS NUMERIC LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.hosp_beds; w scheduler.hosp_wards;
BEGIN
  SELECT * INTO b FROM scheduler.hosp_beds WHERE id = p_bed AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Choose a bed'; END IF;
  SELECT * INTO w FROM scheduler.hosp_wards WHERE id = b.ward_id;
  IF NOT b.is_active OR NOT w.is_active THEN RAISE EXCEPTION 'That bed is not in use'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves WHERE bed_id = b.id AND to_at IS NULL) THEN RAISE EXCEPTION 'Bed % in % already has a patient', b.label, w.name; END IF;
  IF b.status = 'cleaning' THEN RAISE EXCEPTION 'Bed % in % is still being cleaned. Mark it free first.', b.label, w.name; END IF;
  IF b.status = 'out_of_service' THEN RAISE EXCEPTION 'Bed % in % is out of service', b.label, w.name; END IF;
  RETURN coalesce(b.daily_rate, w.daily_rate);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_admit(p_tenant UUID, p_patient UUID, p_bed UUID, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_rate NUMERIC; v_id UUID; v_num TEXT; v_at TIMESTAMPTZ := coalesce(nullif(p_data ->> 'admitted_at', '')::timestamptz, now());
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, p_patient);
  IF p.archived THEN RAISE EXCEPTION 'This patient record is archived'; END IF;
  IF v_at > now() + interval '1 hour' THEN RAISE EXCEPTION 'The admission time can''t be in the future'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_stays WHERE patient_id = p.id AND status = 'admitted') THEN
    RAISE EXCEPTION '% is already admitted', p.name;
  END IF;
  v_rate := scheduler.hosp_take_bed(p_tenant, p_bed);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'hosp_stay', 0));
  SELECT 'ADM-' || lpad((coalesce(max(substring(number FROM '^ADM-(\d+)$')::bigint), 0) + 1)::text, 4, '0') INTO v_num
    FROM scheduler.hosp_stays WHERE tenant_id = p_tenant;
  INSERT INTO scheduler.hosp_stays (tenant_id, number, patient_id, admitted_at, reason, doctor, created_by)
  VALUES (p_tenant, v_num, p.id, v_at, scheduler.clinic_txt(p_data, 'reason', 1000), scheduler.clinic_txt(p_data, 'doctor', 200), auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO scheduler.hosp_bed_moves (tenant_id, stay_id, bed_id, daily_rate, from_at, note, moved_by)
  VALUES (p_tenant, v_id, p_bed, v_rate, v_at, 'Admitted', auth.uid());
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'admit', v_num);
  RETURN json_build_object('stay_id', v_id, 'number', v_num);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_transfer(p_tenant UUID, p_stay UUID, p_bed UUID, p_note TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; cur scheduler.hosp_bed_moves; v_rate NUMERIC;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay, true);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'Only an admitted patient can be moved'; END IF;
  SELECT * INTO cur FROM scheduler.hosp_bed_moves WHERE stay_id = s.id AND to_at IS NULL FOR UPDATE;
  IF cur.bed_id = p_bed THEN RAISE EXCEPTION 'The patient is already in that bed'; END IF;
  v_rate := scheduler.hosp_take_bed(p_tenant, p_bed);
  UPDATE scheduler.hosp_bed_moves SET to_at = now() WHERE id = cur.id;
  UPDATE scheduler.hosp_beds SET status = 'cleaning' WHERE id = cur.bed_id;
  INSERT INTO scheduler.hosp_bed_moves (tenant_id, stay_id, bed_id, daily_rate, from_at, note, moved_by)
  VALUES (p_tenant, s.id, p_bed, v_rate, now(), left(nullif(btrim(p_note), ''), 500), auth.uid());
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'transfer', s.number);
  RETURN json_build_object('success', true);
END $$;

-- ------------------------------------------------------------- the stay: chart, charges
CREATE OR REPLACE FUNCTION scheduler.hosp_stay_get(p_tenant UUID, p_stay UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT; s scheduler.hosp_stays; v_days INT; v_estimate NUMERIC;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'view stay', s.number);
  -- Bed days not posted yet, worked out the same way discharge will charge them (today counts as the leaving day)
  SELECT count(*), coalesce(sum(r.daily_rate), 0) INTO v_days, v_estimate
  FROM generate_series(s.admitted_at::date, greatest(s.admitted_at::date, current_date - 1), interval '1 day') g(day)
  CROSS JOIN LATERAL (SELECT mv.daily_rate FROM scheduler.hosp_bed_moves mv WHERE mv.stay_id = s.id AND mv.from_at < (g.day::date + 1)::timestamptz ORDER BY mv.from_at DESC LIMIT 1) r
  WHERE s.status = 'admitted' AND NOT EXISTS (SELECT 1 FROM scheduler.hosp_charges c WHERE c.stay_id = s.id AND c.kind = 'bed' AND c.charge_day = g.day::date);
  RETURN json_build_object(
    'level', l, 'can_write', l IN ('manage', 'write'), 'currency', accounting.base_currency(p_tenant),
    'stay', (SELECT row_to_json(x) FROM (SELECT s.*, i.invoice_number, i.amount AS invoice_amount, i.status AS invoice_status,
        cu.email AS admitted_by_email FROM (SELECT 1) one LEFT JOIN accounting.invoices i ON i.id = s.invoice_id LEFT JOIN auth.users cu ON cu.id = s.created_by) x),
    'patient', (SELECT json_build_object('id', p.id, 'name', p.name, 'kind', p.kind, 'date_of_birth', p.date_of_birth, 'sex', p.sex,
        'allergies', p.allergies, 'conditions', p.conditions, 'medications', p.medications, 'weight_kg', p.weight_kg,
        'contact_id', p.contact_id, 'contact_name', c.name, 'contact_phone', c.phone)
      FROM scheduler.clinic_patients p LEFT JOIN crm.contacts c ON c.id = p.contact_id WHERE p.id = s.patient_id),
    'bed', (SELECT json_build_object('bed_id', b.id, 'label', b.label, 'ward', w.name, 'daily_rate', mv.daily_rate, 'since', mv.from_at)
      FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id JOIN scheduler.hosp_wards w ON w.id = b.ward_id
      WHERE mv.stay_id = s.id AND mv.to_at IS NULL),
    'moves', coalesce((SELECT json_agg(json_build_object('id', mv.id, 'ward', w.name, 'bed', b.label, 'daily_rate', mv.daily_rate, 'from_at', mv.from_at, 'to_at', mv.to_at,
        'note', mv.note, 'by', u.email) ORDER BY mv.from_at)
      FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id JOIN scheduler.hosp_wards w ON w.id = b.ward_id
      LEFT JOIN auth.users u ON u.id = mv.moved_by WHERE mv.stay_id = s.id), '[]'::json),
    'chart', coalesce((SELECT json_agg(json_build_object('id', h.id, 'kind', h.kind, 'at', h.at, 'temp_c', h.temp_c, 'pulse', h.pulse, 'resp_rate', h.resp_rate,
        'bp_sys', h.bp_sys, 'bp_dia', h.bp_dia, 'spo2', h.spo2, 'pain', h.pain, 'drug', h.drug, 'dose', h.dose, 'route', h.route, 'note', h.note, 'by', u.email)
        ORDER BY h.at DESC) FROM scheduler.hosp_chart h LEFT JOIN auth.users u ON u.id = h.recorded_by WHERE h.stay_id = s.id), '[]'::json),
    'charges', coalesce((SELECT json_agg(json_build_object('id', c.id, 'kind', c.kind, 'charge_day', c.charge_day, 'description', c.description,
        'quantity', c.quantity, 'unit_price', c.unit_price, 'total', round(c.quantity * c.unit_price, 2), 'added_at', c.added_at)
        ORDER BY c.kind, c.charge_day, c.added_at) FROM scheduler.hosp_charges c WHERE c.stay_id = s.id), '[]'::json),
    'charged_total', (SELECT coalesce(sum(round(quantity * unit_price, 2)), 0) FROM scheduler.hosp_charges WHERE stay_id = s.id),
    'pending_bed_days', v_days, 'pending_bed_amount', v_estimate,
    'free_beds', CASE WHEN s.status = 'admitted' THEN coalesce((SELECT json_agg(json_build_object('id', b.id, 'label', b.label, 'ward', w.name,
        'daily_rate', coalesce(b.daily_rate, w.daily_rate)) ORDER BY w.position, w.name, b.label)
      FROM scheduler.hosp_beds b JOIN scheduler.hosp_wards w ON w.id = b.ward_id
      WHERE b.tenant_id = p_tenant AND b.is_active AND w.is_active AND b.status = 'free'
        AND NOT EXISTS (SELECT 1 FROM scheduler.hosp_bed_moves mv WHERE mv.bed_id = b.id AND mv.to_at IS NULL)), '[]'::json) END
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_chart_add(p_tenant UUID, p_stay UUID, p_entry JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_kind TEXT := p_entry ->> 'kind'; v_id UUID; v_at TIMESTAMPTZ := coalesce(nullif(p_entry ->> 'at', '')::timestamptz, now());
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has been discharged, so the chart is closed'; END IF;
  IF v_kind NOT IN ('vitals', 'medication', 'note') THEN RAISE EXCEPTION 'Choose vitals, medication or a note'; END IF;
  IF v_at > now() + interval '15 minutes' THEN RAISE EXCEPTION 'The time can''t be in the future'; END IF;
  IF v_at < s.admitted_at - interval '1 hour' THEN RAISE EXCEPTION 'The time is before the admission'; END IF;
  IF v_kind = 'vitals' AND coalesce(p_entry ->> 'temp_c', p_entry ->> 'pulse', p_entry ->> 'resp_rate', p_entry ->> 'bp_sys', p_entry ->> 'spo2', p_entry ->> 'pain', '') = '' THEN
    RAISE EXCEPTION 'Enter at least one reading';
  END IF;
  IF v_kind = 'medication' AND (scheduler.clinic_txt(p_entry, 'drug', 200) IS NULL OR scheduler.clinic_txt(p_entry, 'dose', 100) IS NULL) THEN
    RAISE EXCEPTION 'Enter the medicine and the dose given';
  END IF;
  IF v_kind = 'note' AND scheduler.clinic_txt(p_entry, 'note') IS NULL THEN RAISE EXCEPTION 'Write the note'; END IF;
  INSERT INTO scheduler.hosp_chart (tenant_id, stay_id, kind, at, temp_c, pulse, resp_rate, bp_sys, bp_dia, spo2, pain, drug, dose, route, note, recorded_by)
  VALUES (p_tenant, s.id, v_kind, v_at,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'temp_c', '')::numeric END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'pulse', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'resp_rate', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'bp_sys', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'bp_dia', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'spo2', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'pain', '')::int END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'drug', 200) END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'dose', 100) END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'route', 60) END,
    scheduler.clinic_txt(p_entry, 'note', 5000), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'chart ' || v_kind, s.number);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_charge_add(p_tenant UUID, p_stay UUID, p_description TEXT, p_quantity NUMERIC, p_unit_price NUMERIC)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_id UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This stay is already billed'; END IF;
  IF nullif(btrim(p_description), '') IS NULL THEN RAISE EXCEPTION 'Describe the service'; END IF;
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'The quantity must be more than zero'; END IF;
  IF p_unit_price IS NULL OR p_unit_price < 0 THEN RAISE EXCEPTION 'Enter a price of zero or more'; END IF;
  INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, description, quantity, unit_price, added_by)
  VALUES (p_tenant, s.id, 'service', left(btrim(p_description), 300), round(p_quantity, 2), round(p_unit_price, 2), auth.uid()) RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'add charge', s.number);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_charge_remove(p_tenant UUID, p_charge UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT st.* INTO s FROM scheduler.hosp_charges c JOIN scheduler.hosp_stays st ON st.id = c.stay_id WHERE c.id = p_charge AND c.tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This stay is already billed, so its charges can''t change'; END IF;
  DELETE FROM scheduler.hosp_charges WHERE id = p_charge AND kind = 'service';
  IF NOT FOUND THEN RAISE EXCEPTION 'Bed days come from the bed moves and can''t be removed by hand'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'remove charge', s.number);
  RETURN json_build_object('success', true);
END $$;

-- Posts every admitted patient's bed days up to yesterday. Safe to press every morning, or many times.
CREATE OR REPLACE FUNCTION scheduler.hosp_post_bed_charges(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s RECORD; n INT := 0; k INT := 0;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  FOR s IN SELECT id FROM scheduler.hosp_stays WHERE tenant_id = p_tenant AND status = 'admitted' FOR UPDATE LOOP
    n := n + scheduler.hosp_post_bed_days(p_tenant, s.id, current_date - 1);
    k := k + 1;
  END LOOP;
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'post bed charges', n || ' days');
  RETURN json_build_object('stays', k, 'days_posted', n);
END $$;

-- ------------------------------------------------------------- discharge: one invoice for the whole stay
CREATE OR REPLACE FUNCTION scheduler.hosp_discharge(p_tenant UUID, p_stay UUID, p_confirm BOOLEAN DEFAULT false, p_note TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; p scheduler.clinic_patients; cur scheduler.hosp_bed_moves; q crm.quotes; cust UUID; inv UUID; v_total NUMERIC; v_lines JSONB;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the discharge first'; END IF;
  s := scheduler.hosp_stay_of(p_tenant, p_stay, true);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has already been discharged'; END IF;
  p := scheduler.clinic_patient_of(p_tenant, s.patient_id);
  IF p.contact_id IS NULL THEN RAISE EXCEPTION 'Link % to a contact on their patient record first, so the bill knows who to go to', p.name; END IF;
  -- Bed days up to the day before today, at least the admission day
  PERFORM scheduler.hosp_post_bed_days(p_tenant, s.id, greatest(s.admitted_at::date, current_date - 1));
  SELECT jsonb_agg(jsonb_build_object('description', c.description, 'quantity', c.quantity, 'unit_price', c.unit_price) ORDER BY c.kind, c.charge_day, c.added_at),
         sum(round(c.quantity * c.unit_price, 2))
    INTO v_lines, v_total FROM scheduler.hosp_charges c WHERE c.stay_id = s.id;
  IF v_lines IS NULL THEN RAISE EXCEPTION 'The stay has no charges'; END IF;
  q.tenant_id := p_tenant; q.contact_id := p.contact_id;
  cust := crm.customer_for_quote(q);
  inv := accounting.issue_invoice_from_lines(p_tenant, cust, current_date, current_date, NULL, NULL, NULL, v_lines,
    left('Hospital stay ' || s.number || ': ' || p.name || ', ' || to_char(s.admitted_at, 'DD Mon') || ' to ' || to_char(now(), 'DD Mon YYYY'), 500), true);
  SELECT * INTO cur FROM scheduler.hosp_bed_moves WHERE stay_id = s.id AND to_at IS NULL;
  UPDATE scheduler.hosp_bed_moves SET to_at = now() WHERE id = cur.id;
  UPDATE scheduler.hosp_beds SET status = 'cleaning' WHERE id = cur.bed_id;
  UPDATE scheduler.hosp_stays SET status = 'discharged', discharged_at = now(), discharged_by = auth.uid(),
    discharge_note = left(nullif(btrim(p_note), ''), 5000), invoice_id = inv WHERE id = s.id;
  INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
  VALUES (p_tenant, 'note', left('Discharged from hospital stay ' || s.number || ', invoice ' || (SELECT invoice_number FROM accounting.invoices WHERE id = inv), 300), p.contact_id, auth.uid());
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'discharge', s.number);
  RETURN json_build_object('invoice_id', inv, 'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = inv), 'total', v_total);
END $$;

-- =================================================================== SCHOOL: timetable
CREATE TABLE IF NOT EXISTS learning.school_rooms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  capacity INT CHECK (capacity IS NULL OR capacity > 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS school_rooms_name_uq ON learning.school_rooms (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS learning.school_teachers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  email TEXT,
  max_periods_week INT CHECK (max_periods_week IS NULL OR max_periods_week > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS school_teachers_name_uq ON learning.school_teachers (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS learning.school_periods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 40),
  starts_at TIME NOT NULL,
  ends_at TIME NOT NULL,
  is_break BOOLEAN NOT NULL DEFAULT false,
  CHECK (ends_at > starts_at)
);

CREATE TABLE IF NOT EXISTS learning.school_timetable (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id UUID NOT NULL REFERENCES learning.school_classes(id) ON DELETE CASCADE,
  weekday INT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  period_id UUID NOT NULL REFERENCES learning.school_periods(id) ON DELETE CASCADE,
  subject_id UUID REFERENCES learning.school_subjects(id) ON DELETE SET NULL,
  teacher_id UUID REFERENCES learning.school_teachers(id) ON DELETE SET NULL,
  room_id UUID REFERENCES learning.school_rooms(id) ON DELETE SET NULL,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (class_id, weekday, period_id)
);
-- Hard clash protection: a teacher or a room can only be in one place in a period
CREATE UNIQUE INDEX IF NOT EXISTS school_tt_teacher_uq ON learning.school_timetable (tenant_id, weekday, period_id, teacher_id) WHERE teacher_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS school_tt_room_uq ON learning.school_timetable (tenant_id, weekday, period_id, room_id) WHERE room_id IS NOT NULL;

-- =================================================================== SCHOOL: exams and grade scale
CREATE TABLE IF NOT EXISTS learning.school_grade_bands (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_percent NUMERIC(5,2) NOT NULL CHECK (min_percent BETWEEN 0 AND 100),
  grade TEXT NOT NULL CHECK (length(grade) BETWEEN 1 AND 10),
  remark TEXT,
  UNIQUE (tenant_id, min_percent)
);

CREATE TABLE IF NOT EXISTS learning.school_exams (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  term_id UUID NOT NULL REFERENCES learning.school_terms(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  weight NUMERIC(6,2) NOT NULL DEFAULT 100 CHECK (weight > 0),
  max_marks NUMERIC(8,2) NOT NULL DEFAULT 100 CHECK (max_marks > 0),
  held_on DATE,
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS school_exams_name_uq ON learning.school_exams (term_id, lower(name));

CREATE TABLE IF NOT EXISTS learning.school_exam_marks (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  exam_id UUID NOT NULL REFERENCES learning.school_exams(id) ON DELETE CASCADE,
  subject_id UUID NOT NULL REFERENCES learning.school_subjects(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  class_id UUID REFERENCES learning.school_classes(id) ON DELETE SET NULL,
  marks NUMERIC(8,2),
  absent BOOLEAN NOT NULL DEFAULT false,
  comment TEXT,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (exam_id, subject_id, contact_id)
);
CREATE INDEX IF NOT EXISTS school_exam_marks_contact_idx ON learning.school_exam_marks (tenant_id, contact_id);

-- =================================================================== SCHOOL: transport
CREATE TABLE IF NOT EXISTS learning.school_routes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  vehicle TEXT,
  driver TEXT,
  driver_phone TEXT,
  capacity INT CHECK (capacity IS NULL OR capacity > 0),
  monthly_fee NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (monthly_fee >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS school_routes_name_uq ON learning.school_routes (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS learning.school_route_stops (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  route_id UUID NOT NULL REFERENCES learning.school_routes(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 160),
  pickup_time TIME,
  drop_time TIME,
  position INT NOT NULL DEFAULT 0,
  monthly_fee NUMERIC(14,2) CHECK (monthly_fee IS NULL OR monthly_fee >= 0)
);

CREATE TABLE IF NOT EXISTS learning.school_route_students (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  route_id UUID NOT NULL REFERENCES learning.school_routes(id) ON DELETE CASCADE,
  stop_id UUID REFERENCES learning.school_route_stops(id) ON DELETE SET NULL,
  starts_on DATE NOT NULL DEFAULT current_date,
  added_by UUID,
  PRIMARY KEY (tenant_id, contact_id)
);
CREATE INDEX IF NOT EXISTS school_route_students_route_idx ON learning.school_route_students (route_id);

-- One transport bill per student per month, so running the month again never bills twice
CREATE TABLE IF NOT EXISTS learning.school_transport_bills (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  route_id UUID REFERENCES learning.school_routes(id) ON DELETE SET NULL,
  amount NUMERIC(14,2) NOT NULL,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, contact_id, month)
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['school_rooms','school_teachers','school_periods','school_timetable','school_grade_bands','school_exams',
    'school_exam_marks','school_routes','school_route_stops','school_route_students','school_transport_bills'] LOOP
    EXECUTE format('ALTER TABLE learning.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON learning.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ------------------------------------------------------------- timetable functions
CREATE OR REPLACE FUNCTION learning.school_tt_setup(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'section', section) ORDER BY name, section) FROM learning.school_classes WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY position, name) FROM learning.school_subjects WHERE tenant_id = p_tenant), '[]'::jsonb),
    'teachers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'email', t.email, 'max_periods_week', t.max_periods_week, 'is_active', t.is_active,
        'periods', (SELECT count(*) FROM learning.school_timetable x WHERE x.teacher_id = t.id)) ORDER BY t.name) FROM learning.school_teachers t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'rooms', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'capacity', capacity) ORDER BY name) FROM learning.school_rooms WHERE tenant_id = p_tenant), '[]'::jsonb),
    'periods', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'starts_at', to_char(starts_at, 'HH24:MI'), 'ends_at', to_char(ends_at, 'HH24:MI'), 'is_break', is_break) ORDER BY starts_at)
      FROM learning.school_periods WHERE tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION learning.school_tt_save(p_tenant UUID, p_kind TEXT, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_name TEXT := nullif(left(btrim(p_data ->> 'name'), 120), '');
  v_start TIME; v_end TIME;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF v_name IS NULL THEN RAISE EXCEPTION 'Add a name'; END IF;
  IF p_kind = 'room' THEN
    IF EXISTS (SELECT 1 FROM learning.school_rooms WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN RAISE EXCEPTION 'There is already a room called %', v_name; END IF;
    IF v_id IS NULL THEN INSERT INTO learning.school_rooms (tenant_id, name) VALUES (p_tenant, v_name) RETURNING id INTO v_id;
    ELSIF NOT EXISTS (SELECT 1 FROM learning.school_rooms WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE learning.school_rooms SET name = v_name, capacity = nullif(p_data ->> 'capacity', '')::int WHERE id = v_id;
  ELSIF p_kind = 'teacher' THEN
    IF EXISTS (SELECT 1 FROM learning.school_teachers WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN RAISE EXCEPTION 'There is already a teacher called %', v_name; END IF;
    IF v_id IS NULL THEN INSERT INTO learning.school_teachers (tenant_id, name) VALUES (p_tenant, v_name) RETURNING id INTO v_id;
    ELSIF NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE learning.school_teachers SET name = v_name, email = nullif(left(btrim(p_data ->> 'email'), 200), ''),
      max_periods_week = nullif(p_data ->> 'max_periods_week', '')::int, is_active = coalesce((p_data ->> 'is_active')::boolean, true) WHERE id = v_id;
  ELSIF p_kind = 'period' THEN
    v_start := nullif(p_data ->> 'starts_at', '')::time; v_end := nullif(p_data ->> 'ends_at', '')::time;
    IF v_start IS NULL OR v_end IS NULL OR v_end <= v_start THEN RAISE EXCEPTION 'The period must end after it starts'; END IF;
    IF EXISTS (SELECT 1 FROM learning.school_periods WHERE tenant_id = p_tenant AND id IS DISTINCT FROM v_id AND starts_at < v_end AND ends_at > v_start) THEN
      RAISE EXCEPTION 'That time overlaps another period';
    END IF;
    IF v_id IS NULL THEN INSERT INTO learning.school_periods (tenant_id, name, starts_at, ends_at) VALUES (p_tenant, left(v_name, 40), v_start, v_end) RETURNING id INTO v_id;
    ELSIF NOT EXISTS (SELECT 1 FROM learning.school_periods WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE learning.school_periods SET name = left(v_name, 40), starts_at = v_start, ends_at = v_end, is_break = coalesce((p_data ->> 'is_break')::boolean, false) WHERE id = v_id;
  ELSE
    RAISE EXCEPTION 'Choose room, teacher or period';
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_tt_grid(p_tenant UUID, p_class UUID DEFAULT NULL, p_teacher UUID DEFAULT NULL, p_room UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF num_nonnulls(p_class, p_teacher, p_room) <> 1 THEN RAISE EXCEPTION 'Choose a class, a teacher or a room'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'class_id', x.class_id, 'weekday', x.weekday, 'period_id', x.period_id,
      'subject_id', x.subject_id, 'teacher_id', x.teacher_id, 'room_id', x.room_id,
      'class', CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END, 'subject', s.name, 'teacher', t.name, 'room', r.name))
    FROM learning.school_timetable x JOIN learning.school_classes c ON c.id = x.class_id
    LEFT JOIN learning.school_subjects s ON s.id = x.subject_id LEFT JOIN learning.school_teachers t ON t.id = x.teacher_id LEFT JOIN learning.school_rooms r ON r.id = x.room_id
    WHERE x.tenant_id = p_tenant AND (x.class_id = p_class OR x.teacher_id = p_teacher OR x.room_id = p_room)), '[]'::jsonb);
END $$;

-- Puts a lesson in a class's slot. A teacher or room already used in that period is refused with who has it.
CREATE OR REPLACE FUNCTION learning.school_tt_set(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_class UUID := nullif(p_data ->> 'class_id', '')::uuid; v_day INT := nullif(p_data ->> 'weekday', '')::int;
  v_period UUID := nullif(p_data ->> 'period_id', '')::uuid; v_subject UUID := nullif(p_data ->> 'subject_id', '')::uuid;
  v_teacher UUID := nullif(p_data ->> 'teacher_id', '')::uuid; v_room UUID := nullif(p_data ->> 'room_id', '')::uuid;
  v_clash TEXT; v_id UUID; v_max INT; v_used INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_day IS NULL OR v_day NOT BETWEEN 1 AND 7 THEN RAISE EXCEPTION 'Choose a day'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_periods WHERE id = v_period AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF (SELECT is_break FROM learning.school_periods WHERE id = v_period) THEN RAISE EXCEPTION 'That period is a break'; END IF;
  IF v_subject IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = v_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_teacher IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = v_teacher AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_room IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_rooms WHERE id = v_room AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_subject IS NULL AND v_teacher IS NULL AND v_room IS NULL THEN
    DELETE FROM learning.school_timetable WHERE class_id = v_class AND weekday = v_day AND period_id = v_period;
    RETURN jsonb_build_object('cleared', true);
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'school_tt', 0));
  SELECT t.name || ' is already teaching ' || CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END || ' then' INTO v_clash
    FROM learning.school_timetable x JOIN learning.school_teachers t ON t.id = x.teacher_id JOIN learning.school_classes c ON c.id = x.class_id
    WHERE x.tenant_id = p_tenant AND x.weekday = v_day AND x.period_id = v_period AND x.teacher_id = v_teacher AND x.class_id <> v_class;
  IF v_clash IS NOT NULL THEN RAISE EXCEPTION 'Clash: %', v_clash; END IF;
  SELECT r.name || ' is already used by ' || CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END || ' then' INTO v_clash
    FROM learning.school_timetable x JOIN learning.school_rooms r ON r.id = x.room_id JOIN learning.school_classes c ON c.id = x.class_id
    WHERE x.tenant_id = p_tenant AND x.weekday = v_day AND x.period_id = v_period AND x.room_id = v_room AND x.class_id <> v_class;
  IF v_clash IS NOT NULL THEN RAISE EXCEPTION 'Clash: %', v_clash; END IF;
  INSERT INTO learning.school_timetable (tenant_id, class_id, weekday, period_id, subject_id, teacher_id, room_id, updated_by)
  VALUES (p_tenant, v_class, v_day, v_period, v_subject, v_teacher, v_room, auth.uid())
  ON CONFLICT (class_id, weekday, period_id) DO UPDATE SET subject_id = EXCLUDED.subject_id, teacher_id = EXCLUDED.teacher_id,
    room_id = EXCLUDED.room_id, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING id INTO v_id;
  SELECT max_periods_week INTO v_max FROM learning.school_teachers WHERE id = v_teacher;
  SELECT count(*) INTO v_used FROM learning.school_timetable WHERE teacher_id = v_teacher;
  RETURN jsonb_build_object('id', v_id, 'teacher_load', v_used, 'teacher_max', v_max,
    'warning', CASE WHEN v_max IS NOT NULL AND v_used > v_max THEN 'This teacher now has ' || v_used || ' periods a week, over their limit of ' || v_max END);
END $$;

-- Every clash in the whole timetable (should stay empty: the indexes block new ones; this also reports teacher overloads)
CREATE OR REPLACE FUNCTION learning.school_tt_clashes(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('teacher', t.name, 'periods', n, 'max', t.max_periods_week))
    FROM (SELECT teacher_id, count(*) n FROM learning.school_timetable WHERE tenant_id = p_tenant AND teacher_id IS NOT NULL GROUP BY 1) x
    JOIN learning.school_teachers t ON t.id = x.teacher_id WHERE t.max_periods_week IS NOT NULL AND x.n > t.max_periods_week), '[]'::jsonb);
END $$;

-- ------------------------------------------------------------- exams and grade scale
-- The school's own scale, or the built-in A-F scale until the school sets one
CREATE OR REPLACE FUNCTION learning.school_scale_grade(p_tenant UUID, p_pct NUMERIC)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN p_pct IS NULL THEN NULL ELSE coalesce(
    (SELECT grade FROM learning.school_grade_bands WHERE tenant_id = p_tenant AND min_percent <= p_pct ORDER BY min_percent DESC LIMIT 1),
    CASE WHEN EXISTS (SELECT 1 FROM learning.school_grade_bands WHERE tenant_id = p_tenant) THEN NULL ELSE learning.school_grade(p_pct) END) END;
$$;

CREATE OR REPLACE FUNCTION learning.school_exam_setup(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('min_percent', min_percent, 'grade', grade, 'remark', remark) ORDER BY min_percent DESC)
      FROM learning.school_grade_bands WHERE tenant_id = p_tenant), '[]'::jsonb),
    'exams', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'term_id', e.term_id, 'term', t.name, 'name', e.name, 'weight', e.weight, 'max_marks', e.max_marks,
        'held_on', e.held_on, 'marks', (SELECT count(*) FROM learning.school_exam_marks m WHERE m.exam_id = e.id)) ORDER BY t.starts_on DESC NULLS LAST, e.position, e.held_on, e.name)
      FROM learning.school_exams e JOIN learning.school_terms t ON t.id = e.term_id WHERE e.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

-- Replaces the whole scale at once: [{min_percent, grade, remark}]. An empty list goes back to the built-in A-F scale.
CREATE OR REPLACE FUNCTION learning.school_save_scale(p_tenant UUID, p_bands JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF jsonb_typeof(coalesce(p_bands, '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Send a list of grades'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_to_recordset(coalesce(p_bands, '[]'::jsonb)) x(min_percent NUMERIC, grade TEXT)
             WHERE x.min_percent IS NULL OR x.min_percent < 0 OR x.min_percent > 100 OR nullif(btrim(x.grade), '') IS NULL OR length(btrim(x.grade)) > 10) THEN
    RAISE EXCEPTION 'Each grade needs a name of up to 10 letters and a lowest percent from 0 to 100';
  END IF;
  IF (SELECT count(*) <> count(DISTINCT x.min_percent) FROM jsonb_to_recordset(coalesce(p_bands, '[]'::jsonb)) x(min_percent NUMERIC)) THEN
    RAISE EXCEPTION 'Two grades start at the same percent';
  END IF;
  IF jsonb_array_length(coalesce(p_bands, '[]'::jsonb)) > 0 AND NOT EXISTS (SELECT 1 FROM jsonb_to_recordset(p_bands) x(min_percent NUMERIC) WHERE x.min_percent = 0) THEN
    RAISE EXCEPTION 'The lowest grade must start at 0%%, so every mark gets a grade';
  END IF;
  DELETE FROM learning.school_grade_bands WHERE tenant_id = p_tenant;
  INSERT INTO learning.school_grade_bands (tenant_id, min_percent, grade, remark)
  SELECT p_tenant, x.min_percent, btrim(x.grade), nullif(left(btrim(x.remark), 120), '') FROM jsonb_to_recordset(coalesce(p_bands, '[]'::jsonb)) x(min_percent NUMERIC, grade TEXT, remark TEXT);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION learning.school_save_exam(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_term UUID := nullif(p_data ->> 'term_id', '')::uuid;
  v_name TEXT := nullif(left(btrim(p_data ->> 'name'), 120), '');
  v_weight NUMERIC := coalesce(nullif(p_data ->> 'weight', '')::numeric, 100); v_max NUMERIC := coalesce(nullif(p_data ->> 'max_marks', '')::numeric, 100);
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = v_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a term'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Give the exam a name'; END IF;
  IF v_weight <= 0 OR v_max <= 0 THEN RAISE EXCEPTION 'The weight and the full marks must be more than zero'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_exams WHERE term_id = v_term AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'That term already has an exam called %', v_name;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_exams (tenant_id, term_id, name) VALUES (p_tenant, v_term, v_name) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM learning.school_exams WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  ELSIF v_max < coalesce((SELECT max(marks) FROM learning.school_exam_marks WHERE exam_id = v_id), 0) THEN
    RAISE EXCEPTION 'Some marks already entered are above %', v_max;
  END IF;
  UPDATE learning.school_exams SET term_id = v_term, name = v_name, weight = v_weight, max_marks = v_max,
    held_on = nullif(p_data ->> 'held_on', '')::date, position = coalesce(nullif(p_data ->> 'position', '')::int, position) WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_exam_sheet(p_tenant UUID, p_class UUID, p_exam UUID, p_subject UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e learning.school_exams;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO e FROM learning.school_exams WHERE id = p_exam AND tenant_id = p_tenant;
  IF e.id IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = p_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('max_marks', e.max_marks, 'rows', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'roll_no', en.roll_no,
      'marks', m.marks, 'absent', coalesce(m.absent, false), 'comment', m.comment,
      'grade', CASE WHEN m.marks IS NOT NULL THEN learning.school_scale_grade(p_tenant, 100 * m.marks / e.max_marks) END)
      ORDER BY en.roll_no NULLS LAST, k.name)
    FROM learning.school_enrolments en JOIN crm.contacts k ON k.id = en.contact_id
    LEFT JOIN learning.school_exam_marks m ON m.exam_id = e.id AND m.subject_id = p_subject AND m.contact_id = k.id
    WHERE en.class_id = p_class AND en.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_save_exam_marks(p_tenant UUID, p_class UUID, p_exam UUID, p_subject UUID, p_marks JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e learning.school_exams; n INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO e FROM learning.school_exams WHERE id = p_exam AND tenant_id = p_tenant;
  IF e.id IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = p_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_to_recordset(coalesce(p_marks, '[]'::jsonb)) AS x(marks NUMERIC) WHERE x.marks < 0 OR x.marks > e.max_marks) THEN
    RAISE EXCEPTION 'Marks must be between 0 and %', e.max_marks;
  END IF;
  INSERT INTO learning.school_exam_marks (tenant_id, exam_id, subject_id, contact_id, class_id, marks, absent, comment, updated_by)
  SELECT p_tenant, e.id, p_subject, en.contact_id, p_class, CASE WHEN coalesce(x.absent, false) THEN NULL ELSE x.marks END, coalesce(x.absent, false),
    nullif(left(btrim(x.comment), 500), ''), auth.uid()
  FROM jsonb_to_recordset(coalesce(p_marks, '[]'::jsonb)) AS x(contact_id UUID, marks NUMERIC, absent BOOLEAN, comment TEXT)
  JOIN learning.school_enrolments en ON en.class_id = p_class AND en.contact_id = x.contact_id AND en.tenant_id = p_tenant
  ON CONFLICT (exam_id, subject_id, contact_id) DO UPDATE SET marks = EXCLUDED.marks, absent = EXCLUDED.absent, comment = EXCLUDED.comment,
    class_id = EXCLUDED.class_id, updated_by = EXCLUDED.updated_by, updated_at = now();
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Weighted term result per subject for one student: each exam's percent times its weight, over the weights of exams sat.
-- An absent exam counts as zero; an exam with no mark yet is left out.
CREATE OR REPLACE FUNCTION learning.school_exam_result(p_tenant UUID, p_contact UUID, p_term UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH ex AS (SELECT * FROM learning.school_exams WHERE tenant_id = p_tenant AND term_id = p_term),
  m AS (SELECT m.subject_id, ex.id AS exam_id, ex.weight, ex.max_marks, m.marks, m.absent,
          CASE WHEN m.absent THEN 0 ELSE 100 * m.marks / ex.max_marks END AS pct
        FROM learning.school_exam_marks m JOIN ex ON ex.id = m.exam_id WHERE m.contact_id = p_contact AND (m.marks IS NOT NULL OR m.absent)),
  sub AS (SELECT s.id, s.name, s.position, round(sum(m.pct * m.weight) / nullif(sum(m.weight), 0), 1) AS pct,
            jsonb_object_agg(m.exam_id::text, jsonb_build_object('marks', m.marks, 'absent', m.absent, 'max', m.max_marks)) AS exams
          FROM m JOIN learning.school_subjects s ON s.id = m.subject_id GROUP BY s.id, s.name, s.position)
  SELECT jsonb_build_object(
    'exams', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'weight', weight, 'max_marks', max_marks) ORDER BY position, held_on, name) FROM ex), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'percent', pct, 'grade', learning.school_scale_grade(p_tenant, pct), 'exams', exams) ORDER BY position, name) FROM sub), '[]'::jsonb),
    'percent', (SELECT round(avg(pct), 1) FROM sub),
    'grade', (SELECT learning.school_scale_grade(p_tenant, avg(pct)) FROM sub));
$$;

CREATE OR REPLACE FUNCTION learning.school_exam_card(p_tenant UUID, p_contact UUID, p_term UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r JSONB; v_class UUID; v_rank INT; v_size INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  r := learning.school_exam_result(p_tenant, p_contact, p_term);
  SELECT en.class_id INTO v_class FROM learning.school_enrolments en JOIN learning.school_classes c ON c.id = en.class_id
    WHERE en.contact_id = p_contact AND en.tenant_id = p_tenant ORDER BY c.is_active DESC, en.enrolled_on DESC NULLS LAST LIMIT 1;
  -- Position in class by overall percent
  IF v_class IS NOT NULL AND (r ->> 'percent') IS NOT NULL THEN
    SELECT count(*) FILTER (WHERE (x.res ->> 'percent')::numeric > (r ->> 'percent')::numeric) + 1, count(*) FILTER (WHERE (x.res ->> 'percent') IS NOT NULL)
      INTO v_rank, v_size
    FROM (SELECT learning.school_exam_result(p_tenant, en.contact_id, p_term) AS res FROM learning.school_enrolments en WHERE en.class_id = v_class) x;
  END IF;
  RETURN r || jsonb_build_object(
    'school', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'student', (SELECT jsonb_build_object('id', id, 'name', name) FROM crm.contacts WHERE id = p_contact),
    'term', (SELECT jsonb_build_object('id', id, 'name', name, 'starts_on', starts_on, 'ends_on', ends_on) FROM learning.school_terms WHERE id = p_term),
    'class', (SELECT CASE WHEN section IS NULL THEN name ELSE name || ' ' || section END FROM learning.school_classes WHERE id = v_class),
    'teacher', (SELECT teacher FROM learning.school_classes WHERE id = v_class),
    'roll_no', (SELECT roll_no FROM learning.school_enrolments WHERE class_id = v_class AND contact_id = p_contact),
    'position', v_rank, 'class_size', v_size,
    'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('min_percent', min_percent, 'grade', grade, 'remark', remark) ORDER BY min_percent DESC)
      FROM learning.school_grade_bands WHERE tenant_id = p_tenant), '[]'::jsonb),
    'attendance', (SELECT jsonb_build_object('days', count(*), 'present', count(*) FILTER (WHERE a.status IN ('present', 'late')), 'absent', count(*) FILTER (WHERE a.status = 'absent'))
      FROM learning.school_attendance a, learning.school_terms t WHERE t.id = p_term AND a.tenant_id = p_tenant AND a.contact_id = p_contact
        AND a.day >= coalesce(t.starts_on, '-infinity'::date) AND a.day <= coalesce(t.ends_on, 'infinity'::date)));
END $$;

-- Copies each student's weighted exam result into the round-1 term marks, so the existing report card and
-- the parents' link show it. Marks are scaled to each subject's full marks; the grade uses the school's scale.
CREATE OR REPLACE FUNCTION learning.school_exam_publish(p_tenant UUID, p_class UUID, p_term UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO learning.school_marks (tenant_id, term_id, subject_id, contact_id, class_id, marks, grade, updated_by)
  SELECT p_tenant, p_term, (s ->> 'id')::uuid, en.contact_id, p_class, round(sb.max_marks * (s ->> 'percent')::numeric / 100, 2), s ->> 'grade', auth.uid()
  FROM learning.school_enrolments en
  CROSS JOIN LATERAL jsonb_array_elements(learning.school_exam_result(p_tenant, en.contact_id, p_term) -> 'subjects') s
  JOIN learning.school_subjects sb ON sb.id = (s ->> 'id')::uuid
  WHERE en.class_id = p_class AND en.tenant_id = p_tenant AND (s ->> 'percent') IS NOT NULL
  ON CONFLICT (term_id, subject_id, contact_id) DO UPDATE SET marks = EXCLUDED.marks, grade = EXCLUDED.grade, class_id = EXCLUDED.class_id,
    updated_by = EXCLUDED.updated_by, updated_at = now();
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- ------------------------------------------------------------- transport
CREATE OR REPLACE FUNCTION learning.school_transport(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'currency', accounting.base_currency(p_tenant),
    'routes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'vehicle', r.vehicle, 'driver', r.driver, 'driver_phone', r.driver_phone,
        'capacity', r.capacity, 'monthly_fee', r.monthly_fee, 'is_active', r.is_active,
        'stops', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'pickup_time', to_char(s.pickup_time, 'HH24:MI'), 'drop_time', to_char(s.drop_time, 'HH24:MI'),
            'position', s.position, 'monthly_fee', s.monthly_fee, 'students', (SELECT count(*) FROM learning.school_route_students rs WHERE rs.stop_id = s.id)) ORDER BY s.position, s.pickup_time)
          FROM learning.school_route_stops s WHERE s.route_id = r.id), '[]'::jsonb),
        'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'stop_id', rs.stop_id, 'stop', st.name, 'starts_on', rs.starts_on,
            'fee', coalesce(st.monthly_fee, r.monthly_fee), 'has_fee_account', k.customer_id IS NOT NULL) ORDER BY k.name)
          FROM learning.school_route_students rs JOIN crm.contacts k ON k.id = rs.contact_id LEFT JOIN learning.school_route_stops st ON st.id = rs.stop_id
          WHERE rs.route_id = r.id), '[]'::jsonb)) ORDER BY r.is_active DESC, r.name)
      FROM learning.school_routes r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'students', coalesce((SELECT jsonb_agg(y.x ORDER BY y.x ->> 'name') FROM (SELECT DISTINCT ON (k.id) jsonb_build_object('contact_id', k.id, 'name', k.name,
        'class', CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END) x
      FROM learning.school_enrolments en JOIN crm.contacts k ON k.id = en.contact_id JOIN learning.school_classes c ON c.id = en.class_id
      WHERE en.tenant_id = p_tenant AND c.is_active ORDER BY k.id) y), '[]'::jsonb),
    'bills', coalesce((SELECT jsonb_agg(jsonb_build_object('month', month, 'count', n, 'total', total) ORDER BY month DESC) FROM (
      SELECT month, count(*) n, sum(amount) total FROM learning.school_transport_bills WHERE tenant_id = p_tenant GROUP BY month ORDER BY month DESC LIMIT 12) b), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION learning.school_save_route(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_name TEXT := nullif(left(btrim(p_data ->> 'name'), 120), '');
  v_fee NUMERIC := coalesce(nullif(p_data ->> 'monthly_fee', '')::numeric, 0); v_cap INT := nullif(p_data ->> 'capacity', '')::int;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF v_name IS NULL THEN RAISE EXCEPTION 'Give the route a name'; END IF;
  IF v_fee < 0 THEN RAISE EXCEPTION 'The fee can''t be negative'; END IF;
  IF v_cap IS NOT NULL AND v_cap <= 0 THEN RAISE EXCEPTION 'Seats must be more than zero'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_routes WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN RAISE EXCEPTION 'There is already a route called %', v_name; END IF;
  IF v_id IS NULL THEN INSERT INTO learning.school_routes (tenant_id, name) VALUES (p_tenant, v_name) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM learning.school_routes WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_cap IS NOT NULL AND v_cap < (SELECT count(*) FROM learning.school_route_students WHERE route_id = v_id) THEN
    RAISE EXCEPTION 'More students than that already ride this route';
  END IF;
  UPDATE learning.school_routes SET name = v_name, vehicle = nullif(left(btrim(p_data ->> 'vehicle'), 120), ''), driver = nullif(left(btrim(p_data ->> 'driver'), 120), ''),
    driver_phone = nullif(left(btrim(p_data ->> 'driver_phone'), 40), ''), capacity = v_cap, monthly_fee = v_fee,
    is_active = coalesce((p_data ->> 'is_active')::boolean, true) WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_save_stop(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_route UUID := nullif(p_data ->> 'route_id', '')::uuid; v_name TEXT := nullif(left(btrim(p_data ->> 'name'), 160), '');
  v_fee NUMERIC := nullif(p_data ->> 'monthly_fee', '')::numeric;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_routes WHERE id = v_route AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Give the stop a name'; END IF;
  IF v_fee < 0 THEN RAISE EXCEPTION 'The fee can''t be negative'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_route_stops (tenant_id, route_id, name, position)
    VALUES (p_tenant, v_route, v_name, coalesce((SELECT max(position) + 1 FROM learning.school_route_stops WHERE route_id = v_route), 0)) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM learning.school_route_stops WHERE id = v_id AND route_id = v_route AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  UPDATE learning.school_route_stops SET name = v_name, pickup_time = nullif(p_data ->> 'pickup_time', '')::time, drop_time = nullif(p_data ->> 'drop_time', '')::time,
    monthly_fee = v_fee, position = coalesce(nullif(p_data ->> 'position', '')::int, position) WHERE id = v_id;
  RETURN v_id;
END $$;

-- Put a student on a route (moves them if they are on another one). NULL route takes them off transport.
CREATE OR REPLACE FUNCTION learning.school_assign_transport(p_tenant UUID, p_contact UUID, p_route UUID, p_stop UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r learning.school_routes;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_enrolments WHERE contact_id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a student enrolled in a class'; END IF;
  IF p_route IS NULL THEN
    DELETE FROM learning.school_route_students WHERE tenant_id = p_tenant AND contact_id = p_contact;
    RETURN jsonb_build_object('removed', true);
  END IF;
  SELECT * INTO r FROM learning.school_routes WHERE id = p_route AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT r.is_active THEN RAISE EXCEPTION 'That route is not running'; END IF;
  IF p_stop IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_route_stops WHERE id = p_stop AND route_id = r.id) THEN RAISE EXCEPTION 'That stop is not on this route'; END IF;
  IF r.capacity IS NOT NULL AND (SELECT count(*) FROM learning.school_route_students WHERE route_id = r.id AND contact_id <> p_contact) >= r.capacity THEN
    RAISE EXCEPTION '% is full (% seats)', r.name, r.capacity;
  END IF;
  INSERT INTO learning.school_route_students (tenant_id, contact_id, route_id, stop_id, added_by) VALUES (p_tenant, p_contact, r.id, p_stop, auth.uid())
  ON CONFLICT (tenant_id, contact_id) DO UPDATE SET route_id = EXCLUDED.route_id, stop_id = EXCLUDED.stop_id, added_by = EXCLUDED.added_by,
    starts_on = CASE WHEN learning.school_route_students.route_id = EXCLUDED.route_id THEN learning.school_route_students.starts_on ELSE current_date END;
  RETURN jsonb_build_object('success', true);
END $$;

-- One invoice per student for the month's transport, to the student's fee account (set on the class page).
-- Students already billed for the month are skipped, so it is safe to run again after adding riders.
CREATE OR REPLACE FUNCTION learning.school_transport_bill(p_tenant UUID, p_month DATE, p_confirm BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_month DATE := date_trunc('month', p_month)::date; s RECORD; inv UUID; n INT := 0; v_total NUMERIC := 0;
  no_account JSONB := '[]'::jsonb; done INT := 0; free INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF p_month IS NULL THEN RAISE EXCEPTION 'Choose a month'; END IF;
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the transport bills first'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'school_transport_bill', 0));
  FOR s IN
    SELECT rs.contact_id, k.name, k.customer_id, r.id AS route_id, r.name AS route, st.name AS stop, coalesce(st.monthly_fee, r.monthly_fee) AS fee
    FROM learning.school_route_students rs JOIN learning.school_routes r ON r.id = rs.route_id JOIN crm.contacts k ON k.id = rs.contact_id
    LEFT JOIN learning.school_route_stops st ON st.id = rs.stop_id
    WHERE rs.tenant_id = p_tenant AND r.is_active AND rs.starts_on <= (v_month + interval '1 month' - interval '1 day')::date
    ORDER BY k.name
  LOOP
    IF EXISTS (SELECT 1 FROM learning.school_transport_bills WHERE tenant_id = p_tenant AND contact_id = s.contact_id AND month = v_month) THEN
      done := done + 1; CONTINUE;
    END IF;
    IF coalesce(s.fee, 0) <= 0 THEN free := free + 1; CONTINUE; END IF;
    IF s.customer_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = s.customer_id AND tenant_id = p_tenant AND is_active) THEN
      no_account := no_account || jsonb_build_array(s.name); CONTINUE;
    END IF;
    inv := accounting.issue_invoice_from_lines(p_tenant, s.customer_id, current_date, (v_month + 9), NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', left('School transport, ' || to_char(v_month, 'FMMonth YYYY') || ': ' || s.name || ', ' || s.route || coalesce(' (' || s.stop || ')', ''), 500),
        'quantity', 1, 'unit_price', s.fee)),
      left('School transport ' || to_char(v_month, 'FMMonth YYYY') || ' for ' || s.name, 500), true);
    INSERT INTO learning.school_transport_bills (tenant_id, contact_id, month, route_id, amount, invoice_id, created_by)
    VALUES (p_tenant, s.contact_id, v_month, s.route_id, s.fee, inv, auth.uid());
    n := n + 1; v_total := v_total + s.fee;
  END LOOP;
  RETURN jsonb_build_object('month', v_month, 'invoices', n, 'total', v_total, 'already_billed', done, 'no_fee', free, 'no_fee_account', no_account);
END $$;

-- =================================================================== grants
DO $$
DECLARE f TEXT;
BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'scheduler' AND p.proname LIKE 'hosp\_%')
       OR (n.nspname = 'learning' AND p.proname IN ('school_tt_setup','school_tt_save','school_tt_grid','school_tt_set','school_tt_clashes','school_scale_grade',
         'school_exam_setup','school_save_scale','school_save_exam','school_exam_sheet','school_save_exam_marks','school_exam_result','school_exam_card','school_exam_publish',
         'school_transport','school_save_route','school_save_stop','school_assign_transport','school_transport_bill')) LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  -- Only the page-facing functions are callable; the helpers run inside them
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'scheduler' AND p.proname IN ('hosp_ward_save','hosp_bed_save','hosp_bed_status','hosp_board','hosp_admit','hosp_transfer','hosp_stay_get',
         'hosp_chart_add','hosp_charge_add','hosp_charge_remove','hosp_post_bed_charges','hosp_discharge'))
       OR (n.nspname = 'learning' AND p.proname IN ('school_tt_setup','school_tt_save','school_tt_grid','school_tt_set','school_tt_clashes',
         'school_exam_setup','school_save_scale','school_save_exam','school_exam_sheet','school_save_exam_marks','school_exam_card','school_exam_publish',
         'school_transport','school_save_route','school_save_stop','school_assign_transport','school_transport_bill')) LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
