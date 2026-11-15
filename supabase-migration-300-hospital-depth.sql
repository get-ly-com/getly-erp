-- Migration 300: Hospital pack, everything that was "coming".
--   1. Medication orders and a drug round schedule (prescribed vs given)
--   2. Nursing chart: consciousness and oxygen, vital-sign trends with NEWS2 early-warning scores
--   3. Deposits and advance payments (held as a liability, applied at discharge, refundable)
--   4. Insurance pre-authorisation and splitting the bill between insurer and patient
--   5. Operating theatre scheduling with clash checks and theatre charges
--   6. Pharmacy stock drawn per patient (stock goes down, the charge lands on the stay)
--   7. Bed days counted in the hospital's own time zone, and hourly-billed wards (day-care, ER)
--   8. Lab and imaging results: CSV or FHIR import on screen, and a FHIR/JSON webhook per hospital
-- Same privacy as the rest of the hospital: scheduler.clinic_require, access logged. RLS on, no policies.

-- ============================================================ schema changes
ALTER TABLE scheduler.hosp_wards ADD COLUMN IF NOT EXISTS billing TEXT NOT NULL DEFAULT 'daily';
ALTER TABLE scheduler.hosp_wards ADD COLUMN IF NOT EXISTS hourly_rate NUMERIC(14,2);
DO $$ BEGIN
  ALTER TABLE scheduler.hosp_wards ADD CONSTRAINT hosp_wards_billing_check CHECK (billing IN ('daily','hourly') AND (hourly_rate IS NULL OR hourly_rate >= 0));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
ALTER TABLE scheduler.hosp_bed_moves ADD COLUMN IF NOT EXISTS billing TEXT NOT NULL DEFAULT 'daily';
ALTER TABLE scheduler.hosp_bed_moves ADD COLUMN IF NOT EXISTS hourly_rate NUMERIC(14,2);

ALTER TABLE scheduler.hosp_charges DROP CONSTRAINT IF EXISTS hosp_charges_kind_check;
ALTER TABLE scheduler.hosp_charges ADD CONSTRAINT hosp_charges_kind_check CHECK (kind IN ('bed','service','hours','theatre','pharmacy'));
ALTER TABLE scheduler.hosp_charges ADD COLUMN IF NOT EXISTS item_id UUID;
ALTER TABLE scheduler.hosp_charges ADD COLUMN IF NOT EXISTS stock_qty INT;
ALTER TABLE scheduler.hosp_charges ADD COLUMN IF NOT EXISTS source_id UUID;
CREATE UNIQUE INDEX IF NOT EXISTS hosp_charges_source_uq ON scheduler.hosp_charges (source_id) WHERE source_id IS NOT NULL;

ALTER TABLE scheduler.hosp_chart ADD COLUMN IF NOT EXISTS consciousness TEXT;
ALTER TABLE scheduler.hosp_chart ADD COLUMN IF NOT EXISTS on_oxygen BOOLEAN;
ALTER TABLE scheduler.hosp_chart ADD COLUMN IF NOT EXISTS order_id UUID;
ALTER TABLE scheduler.hosp_chart ADD COLUMN IF NOT EXISTS due_at TIMESTAMPTZ;
ALTER TABLE scheduler.hosp_chart ADD COLUMN IF NOT EXISTS not_given BOOLEAN NOT NULL DEFAULT false;
DO $$ BEGIN
  ALTER TABLE scheduler.hosp_chart ADD CONSTRAINT hosp_chart_consciousness_check CHECK (consciousness IS NULL OR consciousness IN ('A','C','V','P','U'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE UNIQUE INDEX IF NOT EXISTS hosp_chart_dose_uq ON scheduler.hosp_chart (order_id, due_at) WHERE order_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS scheduler.hosp_med_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  drug TEXT NOT NULL CHECK (length(drug) BETWEEN 1 AND 200),
  dose TEXT NOT NULL CHECK (length(dose) BETWEEN 1 AND 100),
  route TEXT,
  every_hours NUMERIC(5,2) CHECK (every_hours IS NULL OR every_hours BETWEEN 0.25 AND 168),
  first_due_at TIMESTAMPTZ NOT NULL,
  until_at TIMESTAMPTZ,
  instructions TEXT,
  prescriber TEXT,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','stopped')),
  ordered_by UUID, ordered_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  stopped_by UUID, stopped_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS hosp_med_orders_stay_idx ON scheduler.hosp_med_orders (stay_id, status);
CREATE INDEX IF NOT EXISTS hosp_med_orders_tenant_idx ON scheduler.hosp_med_orders (tenant_id, status);

CREATE TABLE IF NOT EXISTS scheduler.hosp_deposits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('receive','apply','refund')),
  amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  method TEXT,
  cash_account_id UUID,
  entry_id UUID,
  invoice_id UUID,
  note TEXT,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  by_user UUID
);
CREATE INDEX IF NOT EXISTS hosp_deposits_stay_idx ON scheduler.hosp_deposits (stay_id, at);

CREATE TABLE IF NOT EXISTS scheduler.hosp_insurance (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stay_id UUID NOT NULL UNIQUE REFERENCES scheduler.hosp_stays(id) ON DELETE CASCADE,
  insurer_id UUID NOT NULL REFERENCES accounting.customers(id),
  policy_no TEXT, member_no TEXT, preauth_ref TEXT,
  requested_amount NUMERIC(14,2) CHECK (requested_amount IS NULL OR requested_amount >= 0),
  approved_amount NUMERIC(14,2) CHECK (approved_amount IS NULL OR approved_amount >= 0),
  covers_pct NUMERIC(5,2) NOT NULL DEFAULT 100 CHECK (covers_pct BETWEEN 0 AND 100),
  status TEXT NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','approved','declined')),
  note TEXT,
  insurer_invoice_id UUID, credit_note_id UUID, insurer_amount NUMERIC(14,2),
  updated_by UUID, updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.hosp_theatres (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  hourly_rate NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (hourly_rate >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hosp_theatres_name_uq ON scheduler.hosp_theatres (tenant_id, lower(name));
CREATE TABLE IF NOT EXISTS scheduler.hosp_theatre_bookings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  theatre_id UUID NOT NULL REFERENCES scheduler.hosp_theatres(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  stay_id UUID REFERENCES scheduler.hosp_stays(id) ON DELETE SET NULL,
  procedure TEXT NOT NULL CHECK (length(procedure) BETWEEN 1 AND 300),
  surgeon TEXT, anaesthetist TEXT, note TEXT,
  starts_at TIMESTAMPTZ NOT NULL, ends_at TIMESTAMPTZ NOT NULL,
  status TEXT NOT NULL DEFAULT 'booked' CHECK (status IN ('booked','done','cancelled')),
  booked_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at AND ends_at - starts_at <= interval '24 hours')
);
CREATE INDEX IF NOT EXISTS hosp_theatre_bookings_idx ON scheduler.hosp_theatre_bookings (tenant_id, starts_at);

CREATE TABLE IF NOT EXISTS scheduler.hosp_results (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  stay_id UUID REFERENCES scheduler.hosp_stays(id) ON DELETE SET NULL,
  source TEXT NOT NULL DEFAULT 'csv',
  order_ref TEXT, code TEXT, name TEXT NOT NULL, value TEXT, unit TEXT, ref_range TEXT, flag TEXT,
  observed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  raw JSONB
);
CREATE INDEX IF NOT EXISTS hosp_results_patient_idx ON scheduler.hosp_results (patient_id, observed_at DESC);
CREATE INDEX IF NOT EXISTS hosp_results_tenant_idx ON scheduler.hosp_results (tenant_id, received_at DESC);
CREATE TABLE IF NOT EXISTS scheduler.hosp_feed_keys (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  key TEXT NOT NULL UNIQUE,
  last_used_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['hosp_med_orders','hosp_deposits','hosp_insurance','hosp_theatres','hosp_theatre_bookings','hosp_results','hosp_feed_keys'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ============================================================ time zone and hourly billing
CREATE OR REPLACE FUNCTION scheduler.hosp_tz(p_tenant UUID) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT s.time_zone FROM scheduler.settings s WHERE s.tenant_id = p_tenant
    AND EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = s.time_zone)), 'UTC')
$$;
CREATE OR REPLACE FUNCTION scheduler.hosp_today(p_tenant UUID) RETURNS DATE
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT (now() AT TIME ZONE scheduler.hosp_tz(p_tenant))::date $$;

-- Each bed move remembers how its ward bills, so changing a ward later never re-prices old stays
CREATE OR REPLACE FUNCTION scheduler.hosp_move_billing() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  SELECT w.billing, coalesce(w.hourly_rate, 0) INTO NEW.billing, NEW.hourly_rate
    FROM scheduler.hosp_beds b JOIN scheduler.hosp_wards w ON w.id = b.ward_id WHERE b.id = NEW.bed_id;
  NEW.billing := coalesce(NEW.billing, 'daily');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hosp_move_billing ON scheduler.hosp_bed_moves;
CREATE TRIGGER hosp_move_billing BEFORE INSERT ON scheduler.hosp_bed_moves FOR EACH ROW EXECUTE FUNCTION scheduler.hosp_move_billing();

-- Daily bed charge, now counted in the hospital's own time zone (Scheduler settings).
-- Days spent in an hourly ward are not charged per day; their hours are charged instead.
CREATE OR REPLACE FUNCTION scheduler.hosp_post_bed_days(p_tenant UUID, p_stay UUID, p_through DATE)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; d DATE; m RECORD; n INT := 0; tz TEXT := scheduler.hosp_tz(p_tenant);
BEGIN
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  d := (s.admitted_at AT TIME ZONE tz)::date;
  WHILE d <= p_through LOOP
    m := NULL;
    SELECT mv.daily_rate, mv.billing, b.label, w.name AS ward INTO m
      FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id JOIN scheduler.hosp_wards w ON w.id = b.ward_id
      WHERE mv.stay_id = s.id AND mv.from_at < ((d + 1)::timestamp AT TIME ZONE tz)
      ORDER BY mv.from_at DESC LIMIT 1;
    IF m.ward IS NOT NULL AND m.billing = 'daily' THEN
      INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, charge_day, description, quantity, unit_price, added_by)
      VALUES (p_tenant, s.id, 'bed', d, left(m.ward || ', bed ' || m.label || ', ' || to_char(d, 'DD Mon YYYY'), 300), 1, m.daily_rate, auth.uid())
      ON CONFLICT (stay_id, charge_day) WHERE kind = 'bed' DO NOTHING;
      IF FOUND THEN n := n + 1; END IF;
    END IF;
    d := d + 1;
  END LOOP;
  RETURN n;
END $$;

-- Hours in hourly wards, for moves that have ended. Part hours round up. Charged once per move.
CREATE OR REPLACE FUNCTION scheduler.hosp_post_hours(p_tenant UUID, p_stay UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m RECORD; n INT := 0; h NUMERIC;
BEGIN
  FOR m IN SELECT mv.*, b.label, w.name AS ward FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id
      JOIN scheduler.hosp_wards w ON w.id = b.ward_id
    WHERE mv.stay_id = p_stay AND mv.tenant_id = p_tenant AND mv.billing = 'hourly' AND mv.to_at IS NOT NULL LOOP
    h := greatest(1, ceil(extract(epoch FROM m.to_at - m.from_at) / 3600));
    INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, description, quantity, unit_price, source_id, added_by)
    VALUES (p_tenant, p_stay, 'hours', left(m.ward || ', bed ' || m.label || ', ' || h || ' hours from ' || to_char(m.from_at AT TIME ZONE scheduler.hosp_tz(p_tenant), 'DD Mon HH24:MI'), 300),
      h, coalesce(m.hourly_rate, 0), m.id, auth.uid())
    ON CONFLICT (source_id) WHERE source_id IS NOT NULL DO NOTHING;
    IF FOUND THEN n := n + 1; END IF;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_post_bed_charges(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s RECORD; n INT := 0; k INT := 0;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  FOR s IN SELECT id FROM scheduler.hosp_stays WHERE tenant_id = p_tenant AND status = 'admitted' FOR UPDATE LOOP
    n := n + scheduler.hosp_post_bed_days(p_tenant, s.id, scheduler.hosp_today(p_tenant) - 1);
    n := n + scheduler.hosp_post_hours(p_tenant, s.id);
    k := k + 1;
  END LOOP;
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'post bed charges', n || ' charges');
  RETURN json_build_object('stays', k, 'days_posted', n);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_ward_billing(p_tenant UUID, p_ward UUID, p_billing TEXT, p_hourly_rate NUMERIC)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF p_billing NOT IN ('daily','hourly') THEN RAISE EXCEPTION 'Choose per day or per hour'; END IF;
  IF p_billing = 'hourly' AND coalesce(p_hourly_rate, -1) < 0 THEN RAISE EXCEPTION 'Enter the hourly rate'; END IF;
  UPDATE scheduler.hosp_wards SET billing = p_billing, hourly_rate = CASE WHEN p_billing = 'hourly' THEN round(p_hourly_rate, 2) END
    WHERE id = p_ward AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('success', true, 'time_zone', scheduler.hosp_tz(p_tenant));
END $$;

-- ============================================================ nursing chart with NEWS2
-- NEWS2 (Royal College of Physicians, SpO2 scale 1). Missing readings score 0 and the score is marked incomplete.
CREATE OR REPLACE FUNCTION scheduler.hosp_news2(rr INT, spo2 INT, o2 BOOLEAN, sbp INT, pulse INT, conc TEXT, temp NUMERIC)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE p INT[]; total INT; band TEXT;
BEGIN
  p := ARRAY[
    CASE WHEN rr IS NULL THEN 0 WHEN rr <= 8 THEN 3 WHEN rr <= 11 THEN 1 WHEN rr <= 20 THEN 0 WHEN rr <= 24 THEN 2 ELSE 3 END,
    CASE WHEN spo2 IS NULL THEN 0 WHEN spo2 <= 91 THEN 3 WHEN spo2 <= 93 THEN 2 WHEN spo2 <= 95 THEN 1 ELSE 0 END,
    CASE WHEN coalesce(o2, false) THEN 2 ELSE 0 END,
    CASE WHEN sbp IS NULL THEN 0 WHEN sbp <= 90 THEN 3 WHEN sbp <= 100 THEN 2 WHEN sbp <= 110 THEN 1 WHEN sbp <= 219 THEN 0 ELSE 3 END,
    CASE WHEN pulse IS NULL THEN 0 WHEN pulse <= 40 THEN 3 WHEN pulse <= 50 THEN 1 WHEN pulse <= 90 THEN 0 WHEN pulse <= 110 THEN 1 WHEN pulse <= 130 THEN 2 ELSE 3 END,
    CASE WHEN conc IS NULL OR conc = 'A' THEN 0 ELSE 3 END,
    CASE WHEN temp IS NULL THEN 0 WHEN temp <= 35.0 THEN 3 WHEN temp <= 36.0 THEN 1 WHEN temp <= 38.0 THEN 0 WHEN temp <= 39.0 THEN 1 ELSE 2 END];
  total := p[1] + p[2] + p[3] + p[4] + p[5] + p[6] + p[7];
  band := CASE WHEN total >= 7 THEN 'high' WHEN total >= 5 THEN 'medium' WHEN 3 = ANY (p) THEN 'low-medium' WHEN total >= 1 THEN 'low' ELSE 'none' END;
  RETURN jsonb_build_object('score', total, 'band', band,
    'complete', rr IS NOT NULL AND spo2 IS NOT NULL AND sbp IS NOT NULL AND pulse IS NOT NULL AND conc IS NOT NULL AND temp IS NOT NULL,
    'advice', CASE band WHEN 'high' THEN 'Emergency response: call the doctor now and consider moving to a higher level of care'
      WHEN 'medium' THEN 'Urgent review by a doctor; check vitals at least every hour'
      WHEN 'low-medium' THEN 'One reading is far off normal: ask a doctor to review'
      WHEN 'low' THEN 'Tell the nurse in charge; check vitals at least every 4 to 6 hours'
      ELSE 'Routine checks, at least every 12 hours' END);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_chart_add(p_tenant UUID, p_stay UUID, p_entry JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_kind TEXT := p_entry ->> 'kind'; v_id UUID; v_at TIMESTAMPTZ := coalesce(nullif(p_entry ->> 'at', '')::timestamptz, now());
  v_conc TEXT := nullif(upper(btrim(coalesce(p_entry ->> 'consciousness', ''))), '');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has been discharged, so the chart is closed'; END IF;
  IF v_kind NOT IN ('vitals', 'medication', 'note') THEN RAISE EXCEPTION 'Choose vitals, medication or a note'; END IF;
  IF v_at > now() + interval '15 minutes' THEN RAISE EXCEPTION 'The time can''t be in the future'; END IF;
  IF v_at < s.admitted_at - interval '1 hour' THEN RAISE EXCEPTION 'The time is before the admission'; END IF;
  IF v_conc IS NOT NULL AND v_conc NOT IN ('A','C','V','P','U') THEN RAISE EXCEPTION 'Choose how alert the patient is'; END IF;
  IF v_kind = 'vitals' AND coalesce(p_entry ->> 'temp_c', p_entry ->> 'pulse', p_entry ->> 'resp_rate', p_entry ->> 'bp_sys', p_entry ->> 'spo2', p_entry ->> 'pain', v_conc, '') = '' THEN
    RAISE EXCEPTION 'Enter at least one reading';
  END IF;
  IF v_kind = 'medication' AND (scheduler.clinic_txt(p_entry, 'drug', 200) IS NULL OR scheduler.clinic_txt(p_entry, 'dose', 100) IS NULL) THEN
    RAISE EXCEPTION 'Enter the medicine and the dose given';
  END IF;
  IF v_kind = 'note' AND scheduler.clinic_txt(p_entry, 'note', 5000) IS NULL THEN RAISE EXCEPTION 'Write the note'; END IF;
  INSERT INTO scheduler.hosp_chart (tenant_id, stay_id, kind, at, temp_c, pulse, resp_rate, bp_sys, bp_dia, spo2, pain, consciousness, on_oxygen, drug, dose, route, note, recorded_by)
  VALUES (p_tenant, s.id, v_kind, v_at,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'temp_c', '')::numeric END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'pulse', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'resp_rate', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'bp_sys', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'bp_dia', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'spo2', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN nullif(p_entry ->> 'pain', '')::int END,
    CASE WHEN v_kind = 'vitals' THEN v_conc END,
    CASE WHEN v_kind = 'vitals' THEN coalesce(nullif(p_entry ->> 'on_oxygen', '')::boolean, false) END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'drug', 200) END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'dose', 100) END,
    CASE WHEN v_kind = 'medication' THEN scheduler.clinic_txt(p_entry, 'route', 60) END,
    scheduler.clinic_txt(p_entry, 'note', 5000), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'chart ' || v_kind, s.number);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_vitals_json(p_stay UUID) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('at', h.at, 'temp_c', h.temp_c, 'pulse', h.pulse, 'resp_rate', h.resp_rate, 'bp_sys', h.bp_sys, 'bp_dia', h.bp_dia,
      'spo2', h.spo2, 'pain', h.pain, 'consciousness', h.consciousness, 'on_oxygen', h.on_oxygen,
      'news2', scheduler.hosp_news2(h.resp_rate, h.spo2, h.on_oxygen, h.bp_sys, h.pulse, h.consciousness, h.temp_c)) ORDER BY h.at), '[]'::jsonb)
  FROM scheduler.hosp_chart h WHERE h.stay_id = p_stay AND h.kind = 'vitals'
$$;

-- ============================================================ medication orders and the drug round
CREATE OR REPLACE FUNCTION scheduler.hosp_med_order_save(p_tenant UUID, p_stay UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_id UUID; v_every NUMERIC := nullif(p_data ->> 'every_hours', '')::numeric;
  v_first TIMESTAMPTZ := coalesce(nullif(p_data ->> 'first_due_at', '')::timestamptz, now()); v_until TIMESTAMPTZ := nullif(p_data ->> 'until_at', '')::timestamptz;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has been discharged'; END IF;
  IF scheduler.clinic_txt(p_data, 'drug', 200) IS NULL OR scheduler.clinic_txt(p_data, 'dose', 100) IS NULL THEN RAISE EXCEPTION 'Enter the medicine and the dose'; END IF;
  IF v_every IS NOT NULL AND (v_every < 0.25 OR v_every > 168) THEN RAISE EXCEPTION 'How often must be between every 15 minutes and once a week'; END IF;
  IF v_until IS NOT NULL AND v_until <= v_first THEN RAISE EXCEPTION 'The stop time must be after the first dose'; END IF;
  INSERT INTO scheduler.hosp_med_orders (tenant_id, stay_id, drug, dose, route, every_hours, first_due_at, until_at, instructions, prescriber, ordered_by)
  VALUES (p_tenant, s.id, scheduler.clinic_txt(p_data, 'drug', 200), scheduler.clinic_txt(p_data, 'dose', 100), scheduler.clinic_txt(p_data, 'route', 60),
    v_every, v_first, v_until, scheduler.clinic_txt(p_data, 'instructions', 1000), coalesce(scheduler.clinic_txt(p_data, 'prescriber', 200), s.doctor), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'prescribe', s.number);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_med_order_stop(p_tenant UUID, p_order UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.hosp_med_orders;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  UPDATE scheduler.hosp_med_orders SET status = 'stopped', stopped_at = now(), stopped_by = auth.uid()
    WHERE id = p_order AND tenant_id = p_tenant AND status = 'active' RETURNING * INTO o;
  IF o.id IS NULL THEN RAISE EXCEPTION 'This order is not active'; END IF;
  PERFORM scheduler.clinic_log(p_tenant, (SELECT patient_id FROM scheduler.hosp_stays WHERE id = o.stay_id), 'stop medicine', o.drug);
  RETURN json_build_object('success', true);
END $$;

-- Every dose due between two times, for every admitted patient (or one stay), with whether it was given
CREATE OR REPLACE FUNCTION scheduler.hosp_doses(p_tenant UUID, p_from TIMESTAMPTZ, p_to TIMESTAMPTZ, p_stay UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('order_id', o.id, 'stay_id', st.id, 'stay_number', st.number, 'patient', p.name,
      'bed', (SELECT w.name || ', bed ' || b.label FROM scheduler.hosp_bed_moves mv JOIN scheduler.hosp_beds b ON b.id = mv.bed_id JOIN scheduler.hosp_wards w ON w.id = b.ward_id
              WHERE mv.stay_id = st.id AND mv.to_at IS NULL),
      'drug', o.drug, 'dose', o.dose, 'route', o.route, 'instructions', o.instructions, 'due_at', d.due,
      'given_at', h.at, 'not_given', h.not_given, 'given_note', h.note, 'given_by', u.email,
      'state', CASE WHEN h.id IS NOT NULL AND h.not_given THEN 'not_given' WHEN h.id IS NOT NULL THEN 'given'
                    WHEN d.due < now() - interval '30 minutes' THEN 'overdue' ELSE 'due' END) ORDER BY d.due, p.name), '[]'::jsonb)
  FROM scheduler.hosp_med_orders o
  JOIN scheduler.hosp_stays st ON st.id = o.stay_id AND st.status = 'admitted'
  JOIN scheduler.clinic_patients p ON p.id = st.patient_id
  CROSS JOIN LATERAL (
    SELECT o.first_due_at + (k * coalesce(o.every_hours, 0) * interval '1 hour') AS due
    FROM generate_series(0, CASE WHEN o.every_hours IS NULL THEN 0 ELSE 2000 END) k
    WHERE o.first_due_at + (k * coalesce(o.every_hours, 0) * interval '1 hour') <= p_to
      AND (o.until_at IS NULL OR o.first_due_at + (k * coalesce(o.every_hours, 0) * interval '1 hour') <= o.until_at)
      AND (o.stopped_at IS NULL OR o.first_due_at + (k * coalesce(o.every_hours, 0) * interval '1 hour') <= o.stopped_at)
  ) d
  LEFT JOIN scheduler.hosp_chart h ON h.order_id = o.id AND h.due_at = d.due
  LEFT JOIN auth.users u ON u.id = h.recorded_by
  WHERE o.tenant_id = p_tenant AND d.due >= p_from AND (p_stay IS NULL OR o.stay_id = p_stay)
$$;

CREATE OR REPLACE FUNCTION scheduler.hosp_drug_round(p_tenant UUID, p_from TIMESTAMPTZ DEFAULT NULL, p_to TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'view drug round', NULL);
  RETURN jsonb_build_object('can_write', l IN ('manage','write'), 'time_zone', scheduler.hosp_tz(p_tenant),
    'doses', scheduler.hosp_doses(p_tenant, coalesce(p_from, now() - interval '12 hours'), coalesce(p_to, now() + interval '12 hours')),
    'early_warning', coalesce((SELECT jsonb_agg(x ORDER BY (x -> 'news2' ->> 'score')::int DESC) FROM (
        SELECT jsonb_build_object('stay_id', st.id, 'stay_number', st.number, 'patient', p.name, 'at', h.at,
          'news2', scheduler.hosp_news2(h.resp_rate, h.spo2, h.on_oxygen, h.bp_sys, h.pulse, h.consciousness, h.temp_c),
          'hours_since', round(extract(epoch FROM now() - h.at) / 3600, 1)) AS x
        FROM scheduler.hosp_stays st JOIN scheduler.clinic_patients p ON p.id = st.patient_id
        JOIN LATERAL (SELECT * FROM scheduler.hosp_chart c WHERE c.stay_id = st.id AND c.kind = 'vitals' ORDER BY c.at DESC LIMIT 1) h ON true
        WHERE st.tenant_id = p_tenant AND st.status = 'admitted') q), '[]'::jsonb),
    'no_vitals', coalesce((SELECT jsonb_agg(jsonb_build_object('stay_id', st.id, 'stay_number', st.number, 'patient', p.name))
        FROM scheduler.hosp_stays st JOIN scheduler.clinic_patients p ON p.id = st.patient_id
        WHERE st.tenant_id = p_tenant AND st.status = 'admitted' AND NOT EXISTS (SELECT 1 FROM scheduler.hosp_chart c WHERE c.stay_id = st.id AND c.kind = 'vitals')), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_med_give(p_tenant UUID, p_order UUID, p_due_at TIMESTAMPTZ, p_given BOOLEAN DEFAULT true, p_note TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.hosp_med_orders; s scheduler.hosp_stays; v_id UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO o FROM scheduler.hosp_med_orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  s := scheduler.hosp_stay_of(p_tenant, o.stay_id);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has been discharged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(scheduler.hosp_doses(p_tenant, p_due_at - interval '1 second', p_due_at + interval '1 second', o.stay_id)) d
                 WHERE (d ->> 'order_id')::uuid = o.id) THEN RAISE EXCEPTION 'That dose is not on this order''s schedule'; END IF;
  IF p_due_at > now() + interval '2 hours' THEN RAISE EXCEPTION 'That dose is not due yet'; END IF;
  IF NOT coalesce(p_given, true) AND nullif(btrim(p_note), '') IS NULL THEN RAISE EXCEPTION 'Say why the dose was not given'; END IF;
  INSERT INTO scheduler.hosp_chart (tenant_id, stay_id, kind, at, drug, dose, route, note, order_id, due_at, not_given, recorded_by)
  VALUES (p_tenant, s.id, 'medication', now(), o.drug, o.dose, o.route, left(nullif(btrim(p_note), ''), 2000), o.id, p_due_at, NOT coalesce(p_given, true), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, CASE WHEN coalesce(p_given, true) THEN 'give dose' ELSE 'dose not given' END, o.drug);
  RETURN v_id;
EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'This dose is already recorded';
END $$;

-- ============================================================ deposits
CREATE OR REPLACE FUNCTION scheduler.hosp_deposit_held(p_stay UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(CASE kind WHEN 'receive' THEN amount ELSE -amount END), 0) FROM scheduler.hosp_deposits WHERE stay_id = p_stay
$$;

CREATE OR REPLACE FUNCTION scheduler.hosp_deposit_move(p_tenant UUID, p_stay UUID, p_kind TEXT, p_amount NUMERIC, p_method TEXT, p_note TEXT, p_invoice UUID DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_amt NUMERIC := round(p_amount, 2); v_cash UUID; v_liab UUID := accounting.pl_account(p_tenant, '2350'); v_entry UUID; v_id UUID; v_who TEXT;
BEGIN
  s := scheduler.hosp_stay_of(p_tenant, p_stay, true);
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_kind IN ('apply','refund') AND v_amt > scheduler.hosp_deposit_held(s.id) THEN RAISE EXCEPTION 'Only % of the deposit is held', scheduler.hosp_deposit_held(s.id); END IF;
  v_cash := commerce.account_for(p_tenant, coalesce(p_method, 'cash'));
  SELECT name INTO v_who FROM scheduler.clinic_patients WHERE id = s.patient_id;
  IF p_kind = 'receive' THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Hospital deposit from ' || v_who || ', stay ' || s.number, 300), 'manual', s.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', v_amt), jsonb_build_object('account_id', v_liab, 'credit', v_amt)));
  ELSIF p_kind = 'refund' THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Hospital deposit refunded to ' || v_who || ', stay ' || s.number, 300), 'manual', s.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', v_cash, 'credit', v_amt)));
  ELSE
    -- apply: the invoice is paid from the cash account, and the held deposit moves out of that account again (net: deposit liability against the receivable)
    PERFORM accounting.record_payment(p_tenant, p_invoice, NULL, v_cash, current_date, v_amt, left('Deposit applied, stay ' || s.number, 200), NULL);
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Hospital deposit applied to the bill, stay ' || s.number, 300), 'manual', s.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', v_cash, 'credit', v_amt)));
  END IF;
  INSERT INTO scheduler.hosp_deposits (tenant_id, stay_id, kind, amount, method, cash_account_id, entry_id, invoice_id, note, by_user)
  VALUES (p_tenant, s.id, p_kind, v_amt, coalesce(p_method, 'cash'), v_cash, v_entry, p_invoice, left(nullif(btrim(p_note), ''), 500), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'deposit ' || p_kind, s.number || ' ' || v_amt);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_deposit_take(p_tenant UUID, p_stay UUID, p_amount NUMERIC, p_method TEXT, p_note TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM accounting.require_member(p_tenant);
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has been discharged. Take payment against the invoice instead.'; END IF;
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  PERFORM scheduler.hosp_deposit_move(p_tenant, p_stay, 'receive', p_amount, p_method, p_note);
  RETURN json_build_object('held', scheduler.hosp_deposit_held(p_stay));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_deposit_refund(p_tenant UUID, p_stay UUID, p_amount NUMERIC, p_method TEXT, p_note TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM accounting.require_manager(p_tenant);
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  PERFORM scheduler.hosp_deposit_move(p_tenant, p_stay, 'refund', p_amount, p_method, p_note);
  RETURN json_build_object('held', scheduler.hosp_deposit_held(p_stay));
END $$;

-- ============================================================ insurance
CREATE OR REPLACE FUNCTION scheduler.hosp_insurance_save(p_tenant UUID, p_stay UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; v_ins UUID := nullif(p_data ->> 'insurer_id', '')::uuid; v_status TEXT := coalesce(nullif(p_data ->> 'status', ''), 'requested');
  v_pct NUMERIC := coalesce(nullif(p_data ->> 'covers_pct', '')::numeric, 100); v_appr NUMERIC := nullif(p_data ->> 'approved_amount', '')::numeric;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This stay is already billed'; END IF;
  IF p_data ->> 'remove' = 'true' THEN
    DELETE FROM scheduler.hosp_insurance WHERE stay_id = s.id;
    RETURN json_build_object('removed', true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_ins AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the insurer (add them as a customer first)'; END IF;
  IF v_status NOT IN ('requested','approved','declined') THEN RAISE EXCEPTION 'Choose requested, approved or declined'; END IF;
  IF v_pct < 0 OR v_pct > 100 THEN RAISE EXCEPTION 'The share the insurer pays must be between 0 and 100 percent'; END IF;
  IF v_status = 'approved' AND (scheduler.clinic_txt(p_data, 'preauth_ref', 100) IS NULL OR v_appr IS NULL) THEN
    RAISE EXCEPTION 'Enter the pre-authorisation number and the approved amount';
  END IF;
  INSERT INTO scheduler.hosp_insurance (tenant_id, stay_id, insurer_id, policy_no, member_no, preauth_ref, requested_amount, approved_amount, covers_pct, status, note, updated_by, updated_at)
  VALUES (p_tenant, s.id, v_ins, scheduler.clinic_txt(p_data, 'policy_no', 100), scheduler.clinic_txt(p_data, 'member_no', 100), scheduler.clinic_txt(p_data, 'preauth_ref', 100),
    nullif(p_data ->> 'requested_amount', '')::numeric, v_appr, v_pct, v_status, scheduler.clinic_txt(p_data, 'note', 2000), auth.uid(), now())
  ON CONFLICT (stay_id) DO UPDATE SET insurer_id = EXCLUDED.insurer_id, policy_no = EXCLUDED.policy_no, member_no = EXCLUDED.member_no,
    preauth_ref = EXCLUDED.preauth_ref, requested_amount = EXCLUDED.requested_amount, approved_amount = EXCLUDED.approved_amount,
    covers_pct = EXCLUDED.covers_pct, status = EXCLUDED.status, note = EXCLUDED.note, updated_by = EXCLUDED.updated_by, updated_at = now();
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'insurance ' || v_status, s.number);
  RETURN json_build_object('success', true);
END $$;

-- ============================================================ discharge: insurer share, patient share, deposits applied
CREATE OR REPLACE FUNCTION scheduler.hosp_discharge(p_tenant UUID, p_stay UUID, p_confirm BOOLEAN DEFAULT false, p_note TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; p scheduler.clinic_patients; cur scheduler.hosp_bed_moves; q crm.quotes; cust UUID; inv UUID; v_total NUMERIC; v_lines JSONB;
  ins scheduler.hosp_insurance; v_ins_amt NUMERIC := 0; ins_inv UUID; v_cn UUID; v_held NUMERIC; v_apply NUMERIC := 0; v_due NUMERIC; dep RECORD; v_left NUMERIC; v_take NUMERIC;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the discharge first'; END IF;
  s := scheduler.hosp_stay_of(p_tenant, p_stay, true);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This patient has already been discharged'; END IF;
  p := scheduler.clinic_patient_of(p_tenant, s.patient_id);
  IF p.contact_id IS NULL THEN RAISE EXCEPTION 'Link % to a contact on their patient record first, so the bill knows who to go to', p.name; END IF;
  SELECT * INTO ins FROM scheduler.hosp_insurance WHERE stay_id = s.id;
  IF ins.id IS NOT NULL AND ins.status = 'requested' THEN RAISE EXCEPTION 'The insurer has not answered the pre-authorisation yet. Mark it approved or declined first.'; END IF;
  -- close the bed, then charge bed days (local time zone) and hours in hourly wards
  SELECT * INTO cur FROM scheduler.hosp_bed_moves WHERE stay_id = s.id AND to_at IS NULL;
  UPDATE scheduler.hosp_bed_moves SET to_at = now() WHERE id = cur.id;
  UPDATE scheduler.hosp_beds SET status = 'cleaning' WHERE id = cur.bed_id;
  PERFORM scheduler.hosp_post_bed_days(p_tenant, s.id, greatest((s.admitted_at AT TIME ZONE scheduler.hosp_tz(p_tenant))::date, scheduler.hosp_today(p_tenant) - 1));
  PERFORM scheduler.hosp_post_hours(p_tenant, s.id);
  -- a stay that was only ever in daily wards and left the same day still pays its first day
  IF NOT EXISTS (SELECT 1 FROM scheduler.hosp_charges WHERE stay_id = s.id AND kind IN ('bed','hours')) AND cur.billing = 'daily' THEN
    PERFORM scheduler.hosp_post_bed_days(p_tenant, s.id, (s.admitted_at AT TIME ZONE scheduler.hosp_tz(p_tenant))::date);
  END IF;
  SELECT jsonb_agg(jsonb_build_object('description', c.description, 'quantity', c.quantity, 'unit_price', c.unit_price) ORDER BY c.kind, c.charge_day, c.added_at),
         sum(round(c.quantity * c.unit_price, 2))
    INTO v_lines, v_total FROM scheduler.hosp_charges c WHERE c.stay_id = s.id;
  IF v_lines IS NULL THEN RAISE EXCEPTION 'The stay has no charges'; END IF;
  q.tenant_id := p_tenant; q.contact_id := p.contact_id;
  cust := crm.customer_for_quote(q);
  inv := accounting.issue_invoice_from_lines(p_tenant, cust, current_date, current_date, NULL, NULL, NULL, v_lines,
    left('Hospital stay ' || s.number || ': ' || p.name || ', ' || to_char(s.admitted_at, 'DD Mon') || ' to ' || to_char(now(), 'DD Mon YYYY'), 500), true);
  -- insurer share: its own invoice, and a credit note takes the same amount off the patient's bill
  IF ins.id IS NOT NULL AND ins.status = 'approved' THEN
    v_ins_amt := least(round(v_total * ins.covers_pct / 100, 2), coalesce(ins.approved_amount, 0));
    IF v_ins_amt > 0 THEN
      ins_inv := accounting.issue_invoice_from_lines(p_tenant, ins.insurer_id, current_date, current_date + 30, NULL, NULL, NULL,
        jsonb_build_array(jsonb_build_object('description', left('Hospital stay ' || s.number || ' for ' || p.name || ', pre-authorisation ' || ins.preauth_ref
          || coalesce(', policy ' || ins.policy_no, '') || coalesce(', member ' || ins.member_no, '') || '. Total bill ' || v_total, 500), 'quantity', 1, 'unit_price', v_ins_amt)),
        left('Insurer share, hospital stay ' || s.number, 500), true);
      v_cn := accounting.create_credit_note(p_tenant, inv, current_date, v_ins_amt, left('Covered by the insurer, pre-authorisation ' || ins.preauth_ref, 300));
    END IF;
    UPDATE scheduler.hosp_insurance SET insurer_invoice_id = ins_inv, credit_note_id = v_cn, insurer_amount = v_ins_amt WHERE id = ins.id;
  END IF;
  -- deposits pay the patient's share, oldest first, from the account each was taken into
  v_due := v_total - v_ins_amt;
  v_held := scheduler.hosp_deposit_held(s.id);
  IF v_held > 0 AND v_due > 0 THEN
    v_left := least(v_held, v_due);
    FOR dep IN SELECT method, sum(amount) AS amt FROM scheduler.hosp_deposits WHERE stay_id = s.id AND kind = 'receive' GROUP BY method ORDER BY min(at) LOOP
      EXIT WHEN v_left <= 0;
      v_take := least(dep.amt, v_left);
      PERFORM scheduler.hosp_deposit_move(p_tenant, s.id, 'apply', v_take, dep.method, 'Applied at discharge', inv);
      v_left := v_left - v_take; v_apply := v_apply + v_take;
    END LOOP;
  END IF;
  UPDATE scheduler.hosp_stays SET status = 'discharged', discharged_at = now(), discharged_by = auth.uid(),
    discharge_note = left(nullif(btrim(p_note), ''), 5000), invoice_id = inv WHERE id = s.id;
  UPDATE scheduler.hosp_med_orders SET status = 'stopped', stopped_at = now(), stopped_by = auth.uid() WHERE stay_id = s.id AND status = 'active';
  INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
  VALUES (p_tenant, 'note', left('Discharged from hospital stay ' || s.number || ', invoice ' || (SELECT invoice_number FROM accounting.invoices WHERE id = inv), 300), p.contact_id, auth.uid());
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'discharge', s.number);
  RETURN json_build_object('invoice_id', inv, 'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = inv), 'total', v_total,
    'insurer_amount', v_ins_amt, 'insurer_invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = ins_inv),
    'patient_amount', v_due, 'deposit_applied', v_apply, 'deposit_left', scheduler.hosp_deposit_held(s.id));
END $$;

-- ============================================================ pharmacy: stock drawn per patient
CREATE OR REPLACE FUNCTION scheduler.hosp_dispense(p_tenant UUID, p_stay UUID, p_item UUID, p_quantity INT, p_unit_price NUMERIC DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; it RECORD; v_id UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  PERFORM accounting.require_member(p_tenant);
  s := scheduler.hosp_stay_of(p_tenant, p_stay, true);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This stay is already billed'; END IF;
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'The quantity must be more than zero'; END IF;
  SELECT id, name, price, quantity, unit INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF it.id IS NULL THEN RAISE EXCEPTION 'Choose a stock item'; END IF;
  IF coalesce(it.quantity, 0) < p_quantity THEN RAISE EXCEPTION 'Only % of % in stock', coalesce(it.quantity, 0), it.name; END IF;
  IF p_unit_price IS NOT NULL AND p_unit_price < 0 THEN RAISE EXCEPTION 'Enter a price of zero or more'; END IF;
  PERFORM inventory.move_stock(p_tenant, it.id, -p_quantity, NULL, left('Dispensed to hospital stay ' || s.number, 200), NULL, NULL);
  INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, description, quantity, unit_price, item_id, stock_qty, added_by)
  VALUES (p_tenant, s.id, 'pharmacy', left('Pharmacy: ' || it.name, 300), p_quantity, round(coalesce(p_unit_price, it.price, 0), 2), it.id, p_quantity, auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'dispense', it.name || ' x' || p_quantity);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_charge_remove(p_tenant UUID, p_charge UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hosp_stays; c scheduler.hosp_charges;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO c FROM scheduler.hosp_charges WHERE id = p_charge AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  s := scheduler.hosp_stay_of(p_tenant, c.stay_id, true);
  IF s.status <> 'admitted' THEN RAISE EXCEPTION 'This stay is already billed, so its charges can''t change'; END IF;
  IF c.kind IN ('bed','hours') THEN RAISE EXCEPTION 'Bed charges come from the bed moves and can''t be removed by hand'; END IF;
  IF c.kind = 'pharmacy' AND c.item_id IS NOT NULL AND coalesce(c.stock_qty, 0) > 0 THEN
    -- the medicine goes back on the shelf
    PERFORM inventory.move_stock(p_tenant, c.item_id, c.stock_qty, (SELECT avg_cost FROM inventory.items WHERE id = c.item_id),
      left('Returned from hospital stay ' || s.number, 200), NULL, NULL);
  END IF;
  IF c.kind = 'theatre' THEN UPDATE scheduler.hosp_theatre_bookings SET status = 'booked' WHERE id = c.source_id; END IF;
  DELETE FROM scheduler.hosp_charges WHERE id = c.id;
  PERFORM scheduler.clinic_log(p_tenant, s.patient_id, 'remove charge', s.number);
  RETURN json_build_object('success', true);
END $$;

-- ============================================================ operating theatres
CREATE OR REPLACE FUNCTION scheduler.hosp_theatre_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF scheduler.clinic_txt(p_data, 'name', 120) IS NULL THEN RAISE EXCEPTION 'Name the theatre'; END IF;
  IF coalesce(nullif(p_data ->> 'hourly_rate', '')::numeric, 0) < 0 THEN RAISE EXCEPTION 'Enter a rate of zero or more'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.hosp_theatres (tenant_id, name, hourly_rate) VALUES (p_tenant, scheduler.clinic_txt(p_data, 'name', 120), coalesce(nullif(p_data ->> 'hourly_rate', '')::numeric, 0))
    RETURNING id INTO v_id;
  ELSE
    UPDATE scheduler.hosp_theatres SET name = scheduler.clinic_txt(p_data, 'name', 120), hourly_rate = coalesce(nullif(p_data ->> 'hourly_rate', '')::numeric, 0),
      is_active = coalesce(nullif(p_data ->> 'is_active', '')::boolean, true) WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_theatre_book(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t scheduler.hosp_theatres; p scheduler.clinic_patients; v_from TIMESTAMPTZ := nullif(p_data ->> 'starts_at', '')::timestamptz;
  v_to TIMESTAMPTZ := nullif(p_data ->> 'ends_at', '')::timestamptz; v_id UUID; v_clash TEXT; v_surgeon TEXT := scheduler.clinic_txt(p_data, 'surgeon', 200); v_stay UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO t FROM scheduler.hosp_theatres WHERE id = nullif(p_data ->> 'theatre_id', '')::uuid AND tenant_id = p_tenant;
  IF t.id IS NULL OR NOT t.is_active THEN RAISE EXCEPTION 'Choose a theatre'; END IF;
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_data ->> 'patient_id', '')::uuid);
  IF scheduler.clinic_txt(p_data, 'procedure', 300) IS NULL THEN RAISE EXCEPTION 'Enter the procedure'; END IF;
  IF v_from IS NULL OR v_to IS NULL OR v_to <= v_from THEN RAISE EXCEPTION 'The operation must end after it starts'; END IF;
  IF v_to - v_from > interval '24 hours' THEN RAISE EXCEPTION 'A booking can be at most 24 hours'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'hosp_theatre', 0));
  SELECT 'Clash: ' || t.name || ' is booked for ' || b.procedure || ' until ' || to_char(b.ends_at AT TIME ZONE scheduler.hosp_tz(p_tenant), 'HH24:MI') INTO v_clash
    FROM scheduler.hosp_theatre_bookings b WHERE b.theatre_id = t.id AND b.status <> 'cancelled' AND tstzrange(b.starts_at, b.ends_at) && tstzrange(v_from, v_to) LIMIT 1;
  IF v_clash IS NOT NULL THEN RAISE EXCEPTION '%', v_clash; END IF;
  IF v_surgeon IS NOT NULL THEN
    SELECT 'Clash: ' || v_surgeon || ' is already operating then (' || b.procedure || ')' INTO v_clash
      FROM scheduler.hosp_theatre_bookings b WHERE b.tenant_id = p_tenant AND b.status <> 'cancelled' AND lower(b.surgeon) = lower(v_surgeon)
        AND tstzrange(b.starts_at, b.ends_at) && tstzrange(v_from, v_to) LIMIT 1;
    IF v_clash IS NOT NULL THEN RAISE EXCEPTION '%', v_clash; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hosp_theatre_bookings b WHERE b.patient_id = p.id AND b.status <> 'cancelled' AND tstzrange(b.starts_at, b.ends_at) && tstzrange(v_from, v_to)) THEN
    RAISE EXCEPTION 'Clash: % already has an operation booked then', p.name;
  END IF;
  SELECT id INTO v_stay FROM scheduler.hosp_stays WHERE patient_id = p.id AND status = 'admitted';
  INSERT INTO scheduler.hosp_theatre_bookings (tenant_id, theatre_id, patient_id, stay_id, procedure, surgeon, anaesthetist, note, starts_at, ends_at, booked_by)
  VALUES (p_tenant, t.id, p.id, v_stay, scheduler.clinic_txt(p_data, 'procedure', 300), v_surgeon, scheduler.clinic_txt(p_data, 'anaesthetist', 200),
    scheduler.clinic_txt(p_data, 'note', 2000), v_from, v_to, auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'book theatre', t.name);
  RETURN v_id;
END $$;

-- Done: the theatre time is charged to the patient's open stay (if there is one). Cancelled: frees the slot.
CREATE OR REPLACE FUNCTION scheduler.hosp_theatre_status(p_tenant UUID, p_booking UUID, p_status TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.hosp_theatre_bookings; t scheduler.hosp_theatres; v_stay UUID; h NUMERIC; v_charge UUID;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO b FROM scheduler.hosp_theatre_bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status <> 'booked' THEN RAISE EXCEPTION 'This booking is already %', b.status; END IF;
  IF p_status NOT IN ('done','cancelled') THEN RAISE EXCEPTION 'Choose done or cancelled'; END IF;
  SELECT * INTO t FROM scheduler.hosp_theatres WHERE id = b.theatre_id;
  IF p_status = 'done' THEN
    SELECT id INTO v_stay FROM scheduler.hosp_stays WHERE patient_id = b.patient_id AND status = 'admitted';
    h := round(extract(epoch FROM b.ends_at - b.starts_at) / 3600, 2);
    IF v_stay IS NOT NULL AND t.hourly_rate > 0 THEN
      INSERT INTO scheduler.hosp_charges (tenant_id, stay_id, kind, description, quantity, unit_price, source_id, added_by)
      VALUES (p_tenant, v_stay, 'theatre', left(t.name || ': ' || b.procedure || coalesce(', ' || b.surgeon, ''), 300), h, t.hourly_rate, b.id, auth.uid())
      ON CONFLICT (source_id) WHERE source_id IS NOT NULL DO NOTHING RETURNING id INTO v_charge;
    END IF;
    UPDATE scheduler.hosp_theatre_bookings SET status = 'done', stay_id = coalesce(v_stay, stay_id) WHERE id = b.id;
  ELSE
    UPDATE scheduler.hosp_theatre_bookings SET status = 'cancelled' WHERE id = b.id;
  END IF;
  PERFORM scheduler.clinic_log(p_tenant, b.patient_id, 'theatre ' || p_status, t.name);
  RETURN json_build_object('success', true, 'charged', v_charge IS NOT NULL, 'hours', h);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_theatre_list(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT; tz TEXT := scheduler.hosp_tz(p_tenant); f DATE := coalesce(p_from, scheduler.hosp_today(p_tenant)); t DATE := coalesce(p_to, coalesce(p_from, scheduler.hosp_today(p_tenant)) + 6);
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'view theatre list', f::text);
  RETURN jsonb_build_object('can_write', l IN ('manage','write'), 'can_manage', l = 'manage', 'time_zone', tz, 'from', f, 'to', t,
    'currency', accounting.base_currency(p_tenant),
    'theatres', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.name) FROM scheduler.hosp_theatres x WHERE x.tenant_id = p_tenant), '[]'::jsonb),
    'patients', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name) ORDER BY p.name) FROM scheduler.clinic_patients p
      WHERE p.tenant_id = p_tenant AND NOT p.archived AND p.kind <> 'animal'), '[]'::jsonb),
    'bookings', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'theatre_id', b.theatre_id, 'theatre', th.name, 'patient', p.name, 'patient_id', p.id,
        'stay_number', st.number, 'procedure', b.procedure, 'surgeon', b.surgeon, 'anaesthetist', b.anaesthetist, 'note', b.note,
        'starts_at', b.starts_at, 'ends_at', b.ends_at, 'status', b.status) ORDER BY b.starts_at)
      FROM scheduler.hosp_theatre_bookings b JOIN scheduler.hosp_theatres th ON th.id = b.theatre_id JOIN scheduler.clinic_patients p ON p.id = b.patient_id
      LEFT JOIN scheduler.hosp_stays st ON st.id = b.stay_id
      WHERE b.tenant_id = p_tenant AND (b.starts_at AT TIME ZONE tz)::date BETWEEN f AND t), '[]'::jsonb));
END $$;

-- ============================================================ lab and imaging results (CSV, FHIR, webhook)
-- Accepts: a list of flat rows {stay_number|patient_name|patient_id, code, name, value, unit, ref_range, flag, observed_at, order_ref},
-- a FHIR Observation, a list of them, or a FHIR Bundle. The patient is found by admission number (subject.identifier.value) or exact name.
CREATE OR REPLACE FUNCTION scheduler.hosp_results_ingest(p_tenant UUID, p_payload JSONB, p_source TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE items JSONB; r JSONB; n INT := 0; skipped JSONB := '[]'::jsonb; v_pat UUID; v_stay UUID; v_name TEXT; v_value TEXT; v_unit TEXT; v_code TEXT;
  v_ref TEXT; v_flag TEXT; v_at TIMESTAMPTZ; v_key TEXT; v_who TEXT;
BEGIN
  items := CASE WHEN jsonb_typeof(p_payload) = 'array' THEN p_payload
    WHEN p_payload ->> 'resourceType' = 'Bundle' THEN coalesce((SELECT jsonb_agg(e -> 'resource') FROM jsonb_array_elements(coalesce(p_payload -> 'entry', '[]'::jsonb)) e), '[]'::jsonb)
    ELSE jsonb_build_array(p_payload) END;
  IF jsonb_array_length(items) > 2000 THEN RAISE EXCEPTION 'Send at most 2000 results at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(items) LOOP
    v_pat := NULL; v_stay := NULL;
    IF r ->> 'resourceType' = 'Observation' THEN
      v_key := coalesce(r #>> '{subject,identifier,value}', r #>> '{subject,reference}');
      v_who := r #>> '{subject,display}';
      v_code := coalesce(r #>> '{code,coding,0,code}', '');
      v_name := coalesce(r #>> '{code,text}', r #>> '{code,coding,0,display}', v_code);
      v_value := coalesce(r #>> '{valueQuantity,value}', r ->> 'valueString', r #>> '{valueCodeableConcept,text}', r #>> '{valueCodeableConcept,coding,0,display}');
      v_unit := coalesce(r #>> '{valueQuantity,unit}', r #>> '{valueQuantity,code}');
      v_ref := coalesce(r #>> '{referenceRange,0,text}', nullif(concat_ws(' to ', r #>> '{referenceRange,0,low,value}', r #>> '{referenceRange,0,high,value}'), ''));
      v_flag := coalesce(r #>> '{interpretation,0,coding,0,code}', r #>> '{interpretation,0,text}');
      v_at := coalesce(nullif(r ->> 'effectiveDateTime', '')::timestamptz, nullif(r ->> 'issued', '')::timestamptz, now());
    ELSE
      v_key := coalesce(nullif(btrim(r ->> 'stay_number'), ''), nullif(btrim(r ->> 'patient_id'), ''));
      v_who := nullif(btrim(r ->> 'patient_name'), '');
      v_code := nullif(btrim(r ->> 'code'), ''); v_name := coalesce(nullif(btrim(r ->> 'name'), ''), v_code);
      v_value := nullif(btrim(r ->> 'value'), ''); v_unit := nullif(btrim(r ->> 'unit'), ''); v_ref := nullif(btrim(r ->> 'ref_range'), '');
      v_flag := nullif(btrim(r ->> 'flag'), ''); v_at := coalesce(nullif(btrim(r ->> 'observed_at'), '')::timestamptz, now());
    END IF;
    IF v_key IS NOT NULL THEN
      SELECT st.patient_id, st.id INTO v_pat, v_stay FROM scheduler.hosp_stays st WHERE st.tenant_id = p_tenant AND upper(st.number) = upper(regexp_replace(v_key, '^.*/', ''));
      IF v_pat IS NULL AND v_key ~* '^[0-9a-f-]{36}$' THEN
        SELECT id INTO v_pat FROM scheduler.clinic_patients WHERE tenant_id = p_tenant AND id = v_key::uuid;
      END IF;
    END IF;
    IF v_pat IS NULL AND v_who IS NOT NULL AND (SELECT count(*) FROM scheduler.clinic_patients WHERE tenant_id = p_tenant AND lower(name) = lower(v_who) AND NOT archived) = 1 THEN
      SELECT id INTO v_pat FROM scheduler.clinic_patients WHERE tenant_id = p_tenant AND lower(name) = lower(v_who) AND NOT archived;
    END IF;
    IF v_pat IS NULL OR v_name IS NULL THEN
      skipped := skipped || jsonb_build_array(jsonb_build_object('row', n + jsonb_array_length(skipped) + 1, 'reason',
        CASE WHEN v_pat IS NULL THEN 'No patient matches ' || coalesce(v_key, v_who, 'this row') ELSE 'The test has no name' END));
      CONTINUE;
    END IF;
    IF v_stay IS NULL THEN SELECT id INTO v_stay FROM scheduler.hosp_stays WHERE patient_id = v_pat AND status = 'admitted'; END IF;
    INSERT INTO scheduler.hosp_results (tenant_id, patient_id, stay_id, source, order_ref, code, name, value, unit, ref_range, flag, observed_at, raw)
    VALUES (p_tenant, v_pat, v_stay, p_source, left(coalesce(r ->> 'order_ref', r #>> '{basedOn,0,reference}'), 100), left(v_code, 60), left(v_name, 200), left(v_value, 500),
      left(v_unit, 40), left(v_ref, 100), left(v_flag, 20), v_at, r);
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('imported', n, 'skipped', skipped);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_results_import(p_tenant UUID, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r JSONB;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  r := scheduler.hosp_results_ingest(p_tenant, p_payload, CASE WHEN p_payload ? 'resourceType' OR p_payload -> 0 ? 'resourceType' THEN 'fhir' ELSE 'csv' END);
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'import results', (r ->> 'imported') || ' results');
  RETURN r;
END $$;

-- Called by a lab system, middleware or interface engine with the hospital's secret key (no login).
CREATE OR REPLACE FUNCTION scheduler.hosp_results_webhook(p_key TEXT, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k scheduler.hosp_feed_keys;
BEGIN
  IF p_key IS NULL OR length(p_key) < 40 THEN RAISE EXCEPTION 'Unknown key'; END IF;
  SELECT * INTO k FROM scheduler.hosp_feed_keys WHERE key = p_key;
  IF k.tenant_id IS NULL THEN RAISE EXCEPTION 'Unknown key'; END IF;
  UPDATE scheduler.hosp_feed_keys SET last_used_at = now() WHERE tenant_id = k.tenant_id;
  RETURN scheduler.hosp_results_ingest(k.tenant_id, p_payload, 'webhook');
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_feed_key(p_tenant UUID, p_rotate BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k scheduler.hosp_feed_keys;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF p_rotate THEN
    INSERT INTO scheduler.hosp_feed_keys (tenant_id, key) VALUES (p_tenant, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''))
    ON CONFLICT (tenant_id) DO UPDATE SET key = EXCLUDED.key, last_used_at = NULL, created_at = now();
  END IF;
  SELECT * INTO k FROM scheduler.hosp_feed_keys WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('key', k.key, 'last_used_at', k.last_used_at);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hosp_results_list(p_tenant UUID, p_stay UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  PERFORM scheduler.clinic_log(p_tenant, NULL, 'view results', coalesce(p_stay::text, 'all'));
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'patient', p.name, 'stay_number', st.number, 'source', r.source, 'code', r.code, 'name', r.name,
      'value', r.value, 'unit', r.unit, 'ref_range', r.ref_range, 'flag', r.flag, 'observed_at', r.observed_at, 'received_at', r.received_at) ORDER BY r.observed_at DESC)
    FROM (SELECT * FROM scheduler.hosp_results WHERE tenant_id = p_tenant AND (p_stay IS NULL OR stay_id = p_stay) ORDER BY observed_at DESC LIMIT 500) r
    JOIN scheduler.clinic_patients p ON p.id = r.patient_id LEFT JOIN scheduler.hosp_stays st ON st.id = r.stay_id), '[]'::jsonb);
END $$;

-- ============================================================ everything new on one stay
CREATE OR REPLACE FUNCTION scheduler.hosp_stay_extra(p_tenant UUID, p_stay UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT; s scheduler.hosp_stays;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  s := scheduler.hosp_stay_of(p_tenant, p_stay);
  RETURN jsonb_build_object(
    'time_zone', scheduler.hosp_tz(p_tenant),
    'vitals', scheduler.hosp_vitals_json(s.id),
    'orders', coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.status, o.ordered_at DESC) FROM scheduler.hosp_med_orders o WHERE o.stay_id = s.id), '[]'::jsonb),
    'doses', CASE WHEN s.status = 'admitted' THEN scheduler.hosp_doses(p_tenant, now() - interval '24 hours', now() + interval '24 hours', s.id) ELSE '[]'::jsonb END,
    'deposits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'kind', d.kind, 'amount', d.amount, 'method', d.method, 'note', d.note, 'at', d.at) ORDER BY d.at)
      FROM scheduler.hosp_deposits d WHERE d.stay_id = s.id), '[]'::jsonb),
    'deposit_held', scheduler.hosp_deposit_held(s.id),
    'insurance', (SELECT to_jsonb(i) || jsonb_build_object('insurer', c.name, 'insurer_invoice_number', iv.invoice_number)
      FROM scheduler.hosp_insurance i JOIN accounting.customers c ON c.id = i.insurer_id LEFT JOIN accounting.invoices iv ON iv.id = i.insurer_invoice_id WHERE i.stay_id = s.id),
    'insurers', CASE WHEN s.status = 'admitted' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT id, name FROM accounting.customers WHERE tenant_id = p_tenant AND is_active ORDER BY name LIMIT 1000) c), '[]'::jsonb) ELSE '[]'::jsonb END,
    'stock', CASE WHEN s.status = 'admitted' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'price', i.price, 'quantity', i.quantity, 'unit', i.unit) ORDER BY i.name)
      FROM (SELECT * FROM inventory.items WHERE tenant_id = p_tenant AND quantity > 0 ORDER BY name LIMIT 1000) i), '[]'::jsonb) ELSE '[]'::jsonb END,
    'theatre', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'theatre', t.name, 'procedure', b.procedure, 'surgeon', b.surgeon, 'starts_at', b.starts_at,
        'ends_at', b.ends_at, 'status', b.status) ORDER BY b.starts_at)
      FROM scheduler.hosp_theatre_bookings b JOIN scheduler.hosp_theatres t ON t.id = b.theatre_id
      WHERE b.patient_id = s.patient_id AND b.starts_at >= s.admitted_at - interval '1 day' AND (s.discharged_at IS NULL OR b.starts_at <= s.discharged_at)), '[]'::jsonb),
    'results', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'code', r.code, 'value', r.value, 'unit', r.unit, 'ref_range', r.ref_range,
        'flag', r.flag, 'observed_at', r.observed_at, 'source', r.source) ORDER BY r.observed_at DESC)
      FROM scheduler.hosp_results r WHERE r.stay_id = s.id OR (r.patient_id = s.patient_id AND r.observed_at >= s.admitted_at AND r.stay_id IS NULL)), '[]'::jsonb));
END $$;

-- ============================================================ grants
DO $$
DECLARE f TEXT;
BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname IN ('hosp_tz','hosp_today','hosp_move_billing','hosp_post_bed_days','hosp_post_hours','hosp_news2','hosp_vitals_json',
      'hosp_doses','hosp_deposit_held','hosp_deposit_move','hosp_results_ingest','hosp_post_bed_charges','hosp_ward_billing','hosp_chart_add','hosp_med_order_save',
      'hosp_med_order_stop','hosp_drug_round','hosp_med_give','hosp_deposit_take','hosp_deposit_refund','hosp_insurance_save','hosp_discharge','hosp_dispense',
      'hosp_charge_remove','hosp_theatre_save','hosp_theatre_book','hosp_theatre_status','hosp_theatre_list','hosp_results_import','hosp_results_webhook',
      'hosp_feed_key','hosp_results_list','hosp_stay_extra') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname IN ('hosp_post_bed_charges','hosp_ward_billing','hosp_chart_add','hosp_med_order_save','hosp_med_order_stop',
      'hosp_drug_round','hosp_med_give','hosp_deposit_take','hosp_deposit_refund','hosp_insurance_save','hosp_discharge','hosp_dispense','hosp_charge_remove',
      'hosp_theatre_save','hosp_theatre_book','hosp_theatre_status','hosp_theatre_list','hosp_results_import','hosp_feed_key','hosp_results_list','hosp_stay_extra') LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  GRANT EXECUTE ON FUNCTION scheduler.hosp_results_webhook(TEXT, JSONB) TO anon, authenticated;
END $$;

NOTIFY pgrst, 'reload schema';
