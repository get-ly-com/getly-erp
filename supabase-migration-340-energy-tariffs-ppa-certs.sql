-- 340: Power and renewable energy pack, the features that were "coming":
--   * Time-of-use and tiered tariffs on each meter (bands by hour and weekday, or by volume steps)
--   * Meter data import (CSV upload, or pulled from a connected IoT device that the AMR/SCADA system posts to)
--   * Power purchase agreements: capacity payments per MW per month and price indexation (fixed escalation or an index)
--   * Grid curtailment and outages, availability, and deemed-energy claims invoiced to the offtaker
--   * Renewable certificates (REC, I-REC, GO, REGO) and carbon credits: issued, sold, retired, against eligible generation
-- Builds on 190c (mfg.res_sites, mfg.res_meters, mfg.res_meter_readings, mfg.res_energy_invoice).
-- Rates, indexes and factors are entered by the company; nothing here encodes a legal or market rate.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS mfg.en_ppas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  name text NOT NULL,
  start_date date NOT NULL,
  end_date date,
  energy_rate numeric(14,6) NOT NULL DEFAULT 0 CHECK (energy_rate >= 0),
  energy_unit text NOT NULL DEFAULT 'MWh' CHECK (energy_unit IN ('kWh','MWh','GWh')),
  capacity_mw numeric(12,4) NOT NULL DEFAULT 0 CHECK (capacity_mw >= 0),
  capacity_rate numeric(14,4) NOT NULL DEFAULT 0 CHECK (capacity_rate >= 0),
  deemed_rate numeric(14,6) CHECK (deemed_rate >= 0),
  availability_guarantee_pct numeric(6,3) NOT NULL DEFAULT 0 CHECK (availability_guarantee_pct BETWEEN 0 AND 100),
  index_method text NOT NULL DEFAULT 'none' CHECK (index_method IN ('none','fixed','index')),
  escalation_pct numeric(8,4) NOT NULL DEFAULT 0,
  index_name text,
  base_index_value numeric(14,6),
  base_date date,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.en_index_values (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  index_name text NOT NULL,
  period date NOT NULL,
  value numeric(14,6) NOT NULL CHECK (value > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, index_name, period)
);

ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS tariff_mode text NOT NULL DEFAULT 'flat';
ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS ppa_id uuid REFERENCES mfg.en_ppas(id);
ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS iot_device_id uuid REFERENCES iot.devices(id);
ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS iot_metric text;
ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS iot_kind text;
ALTER TABLE mfg.res_meters ADD COLUMN IF NOT EXISTS iot_synced_to timestamptz;
DO $$ BEGIN
  ALTER TABLE mfg.res_meters ADD CONSTRAINT res_meters_tariff_mode_chk CHECK (tariff_mode IN ('flat','tou','tiered'));
  ALTER TABLE mfg.res_meters ADD CONSTRAINT res_meters_iot_kind_chk CHECK (iot_kind IS NULL OR iot_kind IN ('interval','register'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS mfg.en_tariff_bands (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  meter_id uuid NOT NULL REFERENCES mfg.res_meters(id) ON DELETE CASCADE,
  name text NOT NULL,
  days text NOT NULL DEFAULT 'all' CHECK (days IN ('all','weekday','weekend')),
  start_hour int CHECK (start_hour BETWEEN 0 AND 23),
  end_hour int CHECK (end_hour BETWEEN 1 AND 24),
  from_qty numeric(18,3) CHECK (from_qty >= 0),
  to_qty numeric(18,3),
  rate numeric(14,6) NOT NULL CHECK (rate >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);
-- Interval data from AMR / SCADA: the quantity used in the period that starts at started_at (meter local time)
CREATE TABLE IF NOT EXISTS mfg.en_intervals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  meter_id uuid NOT NULL REFERENCES mfg.res_meters(id),
  started_at timestamp NOT NULL,
  quantity numeric(18,4) NOT NULL CHECK (quantity >= 0),
  source text NOT NULL DEFAULT 'import' CHECK (source IN ('manual','import','device')),
  invoice_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (meter_id, started_at)
);
CREATE INDEX IF NOT EXISTS en_intervals_unbilled_idx ON mfg.en_intervals (tenant_id, meter_id) WHERE invoice_id IS NULL;

CREATE TABLE IF NOT EXISTS mfg.en_outages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  ppa_id uuid REFERENCES mfg.en_ppas(id),
  cause text NOT NULL CHECK (cause IN ('curtailment','grid_outage','forced','planned')),
  started_at timestamp NOT NULL,
  ended_at timestamp NOT NULL,
  available_mw numeric(12,4) NOT NULL DEFAULT 0 CHECK (available_mw >= 0),
  lost_mwh numeric(16,4) CHECK (lost_mwh >= 0),
  reference text,
  notes text,
  claim_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ended_at > started_at)
);
CREATE TABLE IF NOT EXISTS mfg.en_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  ppa_id uuid NOT NULL REFERENCES mfg.en_ppas(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  deemed_mwh numeric(16,4) NOT NULL,
  rate numeric(14,6) NOT NULL,
  amount numeric(16,2) NOT NULL,
  availability_pct numeric(7,3),
  events int NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','invoiced')),
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.en_capacity_bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  ppa_id uuid NOT NULL REFERENCES mfg.en_ppas(id),
  month date NOT NULL,
  capacity_mw numeric(12,4) NOT NULL,
  rate numeric(14,4) NOT NULL,
  index_factor numeric(14,6) NOT NULL,
  availability_pct numeric(7,3) NOT NULL,
  amount numeric(16,2) NOT NULL,
  invoice_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (ppa_id, month)
);
CREATE TABLE IF NOT EXISTS mfg.en_certificates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid REFERENCES mfg.res_sites(id),
  kind text NOT NULL CHECK (kind IN ('REC','I-REC','GO','REGO','carbon_credit','other')),
  registry text,
  vintage_from date NOT NULL,
  vintage_to date NOT NULL,
  serial_from text,
  serial_to text,
  quantity numeric(16,3) NOT NULL CHECK (quantity > 0),
  unit text NOT NULL DEFAULT 'MWh' CHECK (unit IN ('MWh','tCO2e')),
  status text NOT NULL DEFAULT 'held' CHECK (status IN ('held','sold','retired','cancelled')),
  customer_id uuid REFERENCES accounting.customers(id),
  price numeric(14,4),
  sold_on date,
  invoice_id uuid,
  retired_on date,
  retired_for text,
  parent_id uuid REFERENCES mfg.en_certificates(id),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (vintage_to >= vintage_from)
);

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION mfg.en_unit_factor(p_from text, p_to text) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (CASE p_from WHEN 'kWh' THEN 1 WHEN 'MWh' THEN 1000 WHEN 'GWh' THEN 1000000 ELSE NULL END)::numeric
       / NULLIF((CASE p_to WHEN 'kWh' THEN 1 WHEN 'MWh' THEN 1000 WHEN 'GWh' THEN 1000000 ELSE NULL END)::numeric, 0)
$$;

-- How much a PPA price has moved from its base on a given date
CREATE OR REPLACE FUNCTION mfg.en_ppa_factor(p_ppa uuid, p_on date) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p mfg.en_ppas; v numeric; yrs int;
BEGIN
  SELECT * INTO p FROM mfg.en_ppas WHERE id = p_ppa;
  IF p.id IS NULL OR p.index_method = 'none' THEN RETURN 1; END IF;
  IF p.index_method = 'fixed' THEN
    yrs := GREATEST(0, (extract(year FROM age(p_on, COALESCE(p.base_date, p.start_date))))::int);
    RETURN round(power(1 + p.escalation_pct / 100, yrs), 6);
  END IF;
  SELECT value INTO v FROM mfg.en_index_values WHERE tenant_id = p.tenant_id AND index_name = p.index_name AND period <= p_on ORDER BY period DESC LIMIT 1;
  IF v IS NULL THEN RAISE EXCEPTION 'Enter a value for the % index on or before % (Indexes tab)', p.index_name, p_on; END IF;
  RETURN round(v / p.base_index_value, 6);
END $$;

-- Availability of a site over a period: share of hours not lost to forced or planned outages
CREATE OR REPLACE FUNCTION mfg.en_availability(p_tenant uuid, p_site uuid, p_from timestamp, p_to timestamp) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT round(100 * GREATEST(0, 1 - COALESCE(sum(extract(epoch FROM (LEAST(o.ended_at, p_to) - GREATEST(o.started_at, p_from)))), 0)
           / NULLIF(extract(epoch FROM (p_to - p_from)), 0)), 3)
  FROM mfg.en_outages o
  WHERE o.tenant_id = p_tenant AND o.site_id = p_site AND o.cause IN ('forced','planned')
    AND o.started_at < p_to AND o.ended_at > p_from
$$;

CREATE OR REPLACE FUNCTION mfg.en_ppa_check(p_tenant uuid, p_ppa uuid) RETURNS mfg.en_ppas
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p mfg.en_ppas;
BEGIN
  SELECT * INTO p FROM mfg.en_ppas WHERE id = p_ppa AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Agreement not found'; END IF;
  RETURN p;
END $$;

-- ---------------------------------------------------------------- PPAs and indexes
CREATE OR REPLACE FUNCTION mfg.en_ppa_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; cust uuid := NULLIF(p_data->>'customer_id','')::uuid; m text := COALESCE(NULLIF(p_data->>'index_method',''),'none');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF cust IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the buyer (offtaker)'; END IF;
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the agreement'; END IF;
  IF NULLIF(p_data->>'start_date','') IS NULL THEN RAISE EXCEPTION 'Enter the start date'; END IF;
  IF m = 'index' AND (COALESCE(trim(p_data->>'index_name'),'') = '' OR COALESCE(NULLIF(p_data->>'base_index_value','')::numeric,0) <= 0) THEN
    RAISE EXCEPTION 'For index-linked prices, enter the index name and its value on the base date';
  END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.en_ppas (tenant_id, customer_id, name, start_date) VALUES (p_tenant, cust, trim(p_data->>'name'), (p_data->>'start_date')::date) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.en_ppas WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Agreement not found';
  END IF;
  UPDATE mfg.en_ppas SET customer_id = cust, name = left(trim(p_data->>'name'),120), site_id = NULLIF(p_data->>'site_id','')::uuid,
    start_date = (p_data->>'start_date')::date, end_date = NULLIF(p_data->>'end_date','')::date,
    energy_rate = COALESCE(NULLIF(p_data->>'energy_rate','')::numeric,0), energy_unit = COALESCE(NULLIF(p_data->>'energy_unit',''),'MWh'),
    capacity_mw = COALESCE(NULLIF(p_data->>'capacity_mw','')::numeric,0), capacity_rate = COALESCE(NULLIF(p_data->>'capacity_rate','')::numeric,0),
    deemed_rate = NULLIF(p_data->>'deemed_rate','')::numeric,
    availability_guarantee_pct = COALESCE(NULLIF(p_data->>'availability_guarantee_pct','')::numeric,0),
    index_method = m, escalation_pct = COALESCE(NULLIF(p_data->>'escalation_pct','')::numeric,0),
    index_name = NULLIF(trim(p_data->>'index_name'),''), base_index_value = NULLIF(p_data->>'base_index_value','')::numeric,
    base_date = COALESCE(NULLIF(p_data->>'base_date','')::date, (p_data->>'start_date')::date),
    active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_index_save(p_tenant uuid, p_name text, p_period date, p_value numeric) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF COALESCE(trim(p_name),'') = '' OR p_period IS NULL OR COALESCE(p_value,0) <= 0 THEN RAISE EXCEPTION 'Enter the index name, month and value'; END IF;
  INSERT INTO mfg.en_index_values (tenant_id, index_name, period, value) VALUES (p_tenant, trim(p_name), p_period, p_value)
  ON CONFLICT (tenant_id, index_name, period) DO UPDATE SET value = EXCLUDED.value RETURNING id INTO v;
  RETURN v;
END $$;

-- ---------------------------------------------------------------- meter tariffs
CREATE OR REPLACE FUNCTION mfg.en_meter_setup(p_tenant uuid, p_meter uuid, p_data jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m mfg.res_meters; ppa uuid := NULLIF(p_data->>'ppa_id','')::uuid; dev uuid := NULLIF(p_data->>'iot_device_id','')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO m FROM mfg.res_meters WHERE id = p_meter AND tenant_id = p_tenant;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Meter not found'; END IF;
  IF ppa IS NOT NULL AND NOT EXISTS (SELECT 1 FROM mfg.en_ppas WHERE id = ppa AND tenant_id = p_tenant AND customer_id = m.customer_id) THEN
    RAISE EXCEPTION 'That agreement is with a different buyer from this meter';
  END IF;
  IF dev IS NOT NULL AND NOT EXISTS (SELECT 1 FROM iot.devices WHERE id = dev AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Device not found'; END IF;
  IF dev IS NOT NULL AND COALESCE(p_data->>'iot_kind','') NOT IN ('interval','register') THEN RAISE EXCEPTION 'Say whether the device sends usage per period or the meter register'; END IF;
  IF ppa IS NOT NULL AND m.unit NOT IN ('kWh','MWh','GWh') THEN RAISE EXCEPTION 'Agreement prices work with meters in kWh, MWh or GWh'; END IF;
  UPDATE mfg.res_meters SET tariff_mode = COALESCE(NULLIF(p_data->>'tariff_mode',''), tariff_mode), ppa_id = ppa,
    iot_device_id = dev, iot_metric = CASE WHEN dev IS NULL THEN NULL ELSE COALESCE(NULLIF(lower(trim(p_data->>'iot_metric')),''),'energy') END,
    iot_kind = CASE WHEN dev IS NULL THEN NULL ELSE p_data->>'iot_kind' END
  WHERE id = m.id;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_band_save(p_tenant uuid, p_meter uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; m mfg.res_meters; sh int := NULLIF(p_data->>'start_hour','')::int; eh int := NULLIF(p_data->>'end_hour','')::int;
  fq numeric := NULLIF(p_data->>'from_qty','')::numeric; tq numeric := NULLIF(p_data->>'to_qty','')::numeric; r numeric := NULLIF(p_data->>'rate','')::numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO m FROM mfg.res_meters WHERE id = p_meter AND tenant_id = p_tenant;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Meter not found'; END IF;
  IF m.tariff_mode = 'flat' THEN RAISE EXCEPTION 'Set the meter to time-of-use or tiered first'; END IF;
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the band, for example Peak or First 10,000 kWh'; END IF;
  IF r IS NULL OR r < 0 THEN RAISE EXCEPTION 'Enter the price per unit for this band'; END IF;
  IF m.tariff_mode = 'tou' THEN
    IF sh IS NULL OR eh IS NULL OR eh <= sh THEN RAISE EXCEPTION 'Enter the hours the band covers, for example 17 to 22'; END IF;
    IF EXISTS (SELECT 1 FROM mfg.en_tariff_bands b WHERE b.meter_id = m.id AND b.id IS DISTINCT FROM v AND b.start_hour < eh AND b.end_hour > sh
               AND (b.days = 'all' OR COALESCE(p_data->>'days','all') = 'all' OR b.days = p_data->>'days')) THEN
      RAISE EXCEPTION 'These hours overlap another band on this meter';
    END IF;
    fq := NULL; tq := NULL;
  ELSE
    IF fq IS NULL OR fq < 0 OR (tq IS NOT NULL AND tq <= fq) THEN RAISE EXCEPTION 'Enter where the step starts and ends (leave the end empty for the top step)'; END IF;
    IF EXISTS (SELECT 1 FROM mfg.en_tariff_bands b WHERE b.meter_id = m.id AND b.id IS DISTINCT FROM v
               AND b.from_qty < COALESCE(tq, 'Infinity'::numeric) AND COALESCE(b.to_qty, 'Infinity'::numeric) > fq) THEN
      RAISE EXCEPTION 'This step overlaps another step on this meter';
    END IF;
    sh := NULL; eh := NULL;
  END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.en_tariff_bands (tenant_id, meter_id, name, rate) VALUES (p_tenant, m.id, trim(p_data->>'name'), r) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.en_tariff_bands WHERE id = v AND meter_id = m.id) THEN RAISE EXCEPTION 'Band not found';
  END IF;
  UPDATE mfg.en_tariff_bands SET name = left(trim(p_data->>'name'),80), rate = r, days = COALESCE(NULLIF(p_data->>'days',''),'all'),
    start_hour = sh, end_hour = eh, from_qty = fq, to_qty = tq WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_band_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM mfg.en_tariff_bands WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Band not found'; END IF;
END $$;

-- ---------------------------------------------------------------- meter data import (AMR / SCADA)
-- p_rows: [{meter: name or id, at: '2026-11-01 13:00', quantity: 12.5}]  -> usage for the period starting at "at"
--      or [{meter, date: '2026-11-01', reading: 10234.5}]               -> register reading (same rules as typing it in)
CREATE OR REPLACE FUNCTION mfg.en_import(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; i int := 0; m uuid; ok int := 0; dup int := 0; errs jsonb := '[]'::jsonb; n int;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 20000 THEN RAISE EXCEPTION 'Import at most 20,000 rows at a time'; END IF;
  FOR r IN SELECT e.value FROM jsonb_array_elements(p_rows) e
           ORDER BY COALESCE(e.value->>'date', e.value->>'at') LOOP
    i := i + 1;
    BEGIN
      SELECT id INTO m FROM mfg.res_meters WHERE tenant_id = p_tenant
        AND (id::text = trim(r->>'meter') OR lower(name) = lower(trim(r->>'meter'))) LIMIT 1;
      IF m IS NULL THEN RAISE EXCEPTION 'No meter called "%"', left(r->>'meter',60); END IF;
      IF NULLIF(r->>'reading','') IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM mfg.res_meter_readings WHERE meter_id = m AND read_on = (r->>'date')::date AND reading = (r->>'reading')::numeric) THEN
          dup := dup + 1;
        ELSE
          PERFORM mfg.res_meter_read(p_tenant, m, (r->>'date')::date, (r->>'reading')::numeric);
          ok := ok + 1;
        END IF;
      ELSE
        IF NULLIF(r->>'at','') IS NULL OR NULLIF(r->>'quantity','') IS NULL THEN RAISE EXCEPTION 'Give either date and reading, or at and quantity'; END IF;
        IF (r->>'quantity')::numeric < 0 THEN RAISE EXCEPTION 'Quantity cannot be negative'; END IF;
        INSERT INTO mfg.en_intervals (tenant_id, meter_id, started_at, quantity, source)
        VALUES (p_tenant, m, (r->>'at')::timestamp, (r->>'quantity')::numeric, 'import') ON CONFLICT (meter_id, started_at) DO NOTHING;
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n = 1 THEN ok := ok + 1; ELSE dup := dup + 1; END IF;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      IF jsonb_array_length(errs) < 50 THEN errs := errs || jsonb_build_object('row', i, 'error', SQLERRM); END IF;
    END;
  END LOOP;
  RETURN jsonb_build_object('added', ok, 'duplicates', dup, 'failed', i - ok - dup, 'errors', errs);
END $$;

-- Pull readings that the AMR / SCADA system posted to a connected IoT device (Connected devices > device key)
CREATE OR REPLACE FUNCTION mfg.en_device_pull(p_tenant uuid, p_meter uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m mfg.res_meters; ok int := 0; last_ts timestamptz; rd record; prev_on date;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO m FROM mfg.res_meters WHERE id = p_meter AND tenant_id = p_tenant FOR UPDATE;
  IF m.id IS NULL THEN RAISE EXCEPTION 'Meter not found'; END IF;
  IF m.iot_device_id IS NULL THEN RAISE EXCEPTION 'Connect this meter to a device first'; END IF;
  SELECT max(ts) INTO last_ts FROM iot.readings WHERE device_id = m.iot_device_id AND metric = m.iot_metric AND tenant_id = p_tenant;
  IF m.iot_kind = 'interval' THEN
    INSERT INTO mfg.en_intervals (tenant_id, meter_id, started_at, quantity, source)
    SELECT p_tenant, m.id, (r.ts AT TIME ZONE 'UTC'), GREATEST(r.value,0)::numeric, 'device' FROM iot.readings r
    WHERE r.device_id = m.iot_device_id AND r.metric = m.iot_metric AND r.tenant_id = p_tenant AND NOT r.simulated
      AND (m.iot_synced_to IS NULL OR r.ts > m.iot_synced_to)
    ON CONFLICT (meter_id, started_at) DO NOTHING;
    GET DIAGNOSTICS ok = ROW_COUNT;
  ELSE
    SELECT max(read_on) INTO prev_on FROM mfg.res_meter_readings WHERE meter_id = m.id;
    FOR rd IN SELECT DISTINCT ON ((r.ts AT TIME ZONE 'UTC')::date) (r.ts AT TIME ZONE 'UTC')::date d, r.value::numeric v FROM iot.readings r
              WHERE r.device_id = m.iot_device_id AND r.metric = m.iot_metric AND r.tenant_id = p_tenant AND NOT r.simulated
                AND (m.iot_synced_to IS NULL OR r.ts > m.iot_synced_to) AND (prev_on IS NULL OR (r.ts AT TIME ZONE 'UTC')::date > prev_on)
                AND (r.ts AT TIME ZONE 'UTC')::date <= current_date
              ORDER BY (r.ts AT TIME ZONE 'UTC')::date, r.ts DESC LOOP
      PERFORM mfg.res_meter_read(p_tenant, m.id, rd.d, rd.v);
      ok := ok + 1;
    END LOOP;
  END IF;
  UPDATE mfg.res_meters SET iot_synced_to = COALESCE(last_ts, iot_synced_to) WHERE id = m.id;
  RETURN jsonb_build_object('added', ok);
END $$;

-- ---------------------------------------------------------------- billing with tariffs and indexation
-- Price lines for every unbilled reading/interval of one buyer. Used by the preview and by the invoice.
CREATE OR REPLACE FUNCTION mfg.en_bill_lines(p_tenant uuid, p_customer uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE m record; lines jsonb := '[]'::jsonb; q numeric; f numeric; conv numeric; b record; part numeric; d1 date; d2 date; miss record;
BEGIN
  FOR m IN SELECT * FROM mfg.res_meters WHERE tenant_id = p_tenant AND customer_id = p_customer ORDER BY name LOOP
    f := 1; conv := 1;
    IF m.ppa_id IS NOT NULL THEN f := mfg.en_ppa_factor(m.ppa_id, current_date); END IF;
    IF m.tariff_mode = 'tou' THEN
      SELECT i.started_at INTO miss FROM mfg.en_intervals i WHERE i.meter_id = m.id AND i.invoice_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM mfg.en_tariff_bands t WHERE t.meter_id = m.id AND extract(hour FROM i.started_at) >= t.start_hour AND extract(hour FROM i.started_at) < t.end_hour
          AND (t.days = 'all' OR (t.days = 'weekend') = (extract(isodow FROM i.started_at) >= 6))) LIMIT 1;
      IF FOUND THEN RAISE EXCEPTION 'Meter %: usage at % is not covered by any time band. Add a band for that hour.', m.name, miss.started_at; END IF;
      FOR b IN SELECT t.name, t.rate, sum(i.quantity) qty, min(i.started_at)::date d1, max(i.started_at)::date d2
               FROM mfg.en_intervals i JOIN mfg.en_tariff_bands t ON t.meter_id = m.id AND extract(hour FROM i.started_at) >= t.start_hour AND extract(hour FROM i.started_at) < t.end_hour
                 AND (t.days = 'all' OR (t.days = 'weekend') = (extract(isodow FROM i.started_at) >= 6))
               WHERE i.meter_id = m.id AND i.invoice_id IS NULL GROUP BY t.id, t.name, t.rate, t.start_hour ORDER BY t.start_hour LOOP
        lines := lines || jsonb_build_object('meter_id', m.id, 'description', format('%s, %s: %s %s (%s to %s)', m.name, b.name, round(b.qty * m.multiplier,3), m.unit, b.d1, b.d2),
          'quantity', round(b.qty * m.multiplier, 3), 'unit_price', round(b.rate * f, 6));
      END LOOP;
    ELSE
      SELECT sum(consumption), min(read_on), max(read_on) INTO q, d1, d2 FROM mfg.res_meter_readings WHERE meter_id = m.id AND invoice_id IS NULL AND consumption > 0;
      IF q IS NULL OR q = 0 THEN
        SELECT sum(quantity) * m.multiplier, min(started_at)::date, max(started_at)::date INTO q, d1, d2 FROM mfg.en_intervals WHERE meter_id = m.id AND invoice_id IS NULL;
      END IF;
      CONTINUE WHEN COALESCE(q,0) = 0;
      IF m.tariff_mode = 'tiered' THEN
        IF NOT EXISTS (SELECT 1 FROM mfg.en_tariff_bands WHERE meter_id = m.id) THEN RAISE EXCEPTION 'Meter % has no price steps yet', m.name; END IF;
        FOR b IN SELECT * FROM mfg.en_tariff_bands WHERE meter_id = m.id ORDER BY from_qty LOOP
          part := GREATEST(0, LEAST(q, COALESCE(b.to_qty, q)) - b.from_qty);
          IF part > 0 THEN
            lines := lines || jsonb_build_object('meter_id', m.id, 'description', format('%s, %s: %s %s (%s to %s)', m.name, b.name, round(part,3), m.unit, d1, d2),
              'quantity', round(part,3), 'unit_price', round(b.rate * f, 6));
          END IF;
        END LOOP;
        IF q > COALESCE((SELECT max(COALESCE(to_qty, 'Infinity'::numeric)) FROM mfg.en_tariff_bands WHERE meter_id = m.id), 0) THEN
          RAISE EXCEPTION 'Meter %: % % is more than the top price step covers. Leave the top step open-ended.', m.name, q, m.unit;
        END IF;
      ELSE
        IF m.ppa_id IS NOT NULL THEN
          SELECT p.energy_rate * mfg.en_unit_factor(m.unit, p.energy_unit) INTO part FROM mfg.en_ppas p WHERE p.id = m.ppa_id;
        ELSE part := m.tariff; END IF;
        lines := lines || jsonb_build_object('meter_id', m.id, 'description', format('%s: %s %s (%s to %s)', m.name, round(q,3), m.unit, d1, d2),
          'quantity', round(q,3), 'unit_price', round(part * f, 6));
      END IF;
    END IF;
  END LOOP;
  RETURN lines;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_bill_preview(p_tenant uuid, p_customer uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  l := mfg.en_bill_lines(p_tenant, p_customer);
  RETURN jsonb_build_object('lines', l, 'total', (SELECT COALESCE(round(sum((x->>'quantity')::numeric * (x->>'unit_price')::numeric),2),0) FROM jsonb_array_elements(l) x));
END $$;

-- One invoice for all unbilled usage of a buyer, priced by each meter's tariff, steps, time bands and agreement indexation
CREATE OR REPLACE FUNCTION mfg.en_invoice(p_tenant uuid, p_customer uuid, p_due_days int DEFAULT 15) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l jsonb; inv uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || p_customer::text, 19031));
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  l := mfg.en_bill_lines(p_tenant, p_customer);
  IF jsonb_array_length(l) = 0 THEN RAISE EXCEPTION 'No unbilled usage for this buyer'; END IF;
  inv := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date + GREATEST(COALESCE(p_due_days,15),0), NULL, NULL, NULL,
    (SELECT jsonb_agg(x - 'meter_id') FROM jsonb_array_elements(l) x), 'Energy supplied', true);
  UPDATE mfg.res_meter_readings r SET invoice_id = inv FROM mfg.res_meters m
   WHERE m.id = r.meter_id AND m.customer_id = p_customer AND r.tenant_id = p_tenant AND r.invoice_id IS NULL
     AND m.id IN (SELECT (x->>'meter_id')::uuid FROM jsonb_array_elements(l) x);
  UPDATE mfg.en_intervals i SET invoice_id = inv FROM mfg.res_meters m
   WHERE m.id = i.meter_id AND m.customer_id = p_customer AND i.tenant_id = p_tenant AND i.invoice_id IS NULL
     AND m.id IN (SELECT (x->>'meter_id')::uuid FROM jsonb_array_elements(l) x);
  RETURN inv;
END $$;

-- ---------------------------------------------------------------- capacity payments
CREATE OR REPLACE FUNCTION mfg.en_capacity_invoice(p_tenant uuid, p_ppa uuid, p_month date, p_due_days int DEFAULT 15) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p mfg.en_ppas; mon date := date_trunc('month', p_month)::date; f numeric; av numeric; adj numeric; amt numeric; inv uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  p := mfg.en_ppa_check(p_tenant, p_ppa);
  IF p.capacity_mw <= 0 OR p.capacity_rate <= 0 THEN RAISE EXCEPTION 'This agreement has no capacity payment'; END IF;
  IF mon < date_trunc('month', p.start_date) OR (p.end_date IS NOT NULL AND mon > p.end_date) THEN RAISE EXCEPTION 'That month is outside the agreement'; END IF;
  IF EXISTS (SELECT 1 FROM mfg.en_capacity_bills WHERE ppa_id = p.id AND month = mon) THEN RAISE EXCEPTION 'Capacity for % is already invoiced', to_char(mon, 'Mon YYYY'); END IF;
  f := mfg.en_ppa_factor(p.id, mon);
  av := CASE WHEN p.site_id IS NULL THEN 100 ELSE mfg.en_availability(p_tenant, p.site_id, mon::timestamp, (mon + interval '1 month')::timestamp) END;
  adj := CASE WHEN p.availability_guarantee_pct > 0 THEN LEAST(1, av / p.availability_guarantee_pct) ELSE 1 END;
  amt := round(p.capacity_mw * p.capacity_rate * f * adj, 2);
  inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, current_date, current_date + GREATEST(COALESCE(p_due_days,15),0), NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left(format('Capacity payment %s: %s MW at %s per MW%s%s', to_char(mon,'Mon YYYY'), p.capacity_mw, round(p.capacity_rate * f, 4),
       CASE WHEN f <> 1 THEN format(' (indexed x%s)', f) ELSE '' END,
       CASE WHEN adj < 1 THEN format(', availability %s%% against %s%% guaranteed', av, p.availability_guarantee_pct) ELSE '' END), 500),
      'quantity', 1, 'unit_price', amt)), left(format('%s capacity %s', p.name, to_char(mon,'Mon YYYY')), 500), true);
  INSERT INTO mfg.en_capacity_bills (tenant_id, ppa_id, month, capacity_mw, rate, index_factor, availability_pct, amount, invoice_id)
  VALUES (p_tenant, p.id, mon, p.capacity_mw, p.capacity_rate, f, av, amt, inv);
  RETURN jsonb_build_object('invoice_id', inv, 'amount', amt, 'availability_pct', av, 'index_factor', f);
END $$;

-- ---------------------------------------------------------------- outages, curtailment and claims
CREATE OR REPLACE FUNCTION mfg.en_outage_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; ppa uuid := NULLIF(p_data->>'ppa_id','')::uuid; s timestamp := NULLIF(p_data->>'started_at','')::timestamp; e timestamp := NULLIF(p_data->>'ended_at','')::timestamp;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF ppa IS NOT NULL THEN PERFORM mfg.en_ppa_check(p_tenant, ppa); END IF;
  IF COALESCE(p_data->>'cause','') NOT IN ('curtailment','grid_outage','forced','planned') THEN RAISE EXCEPTION 'Choose what caused it'; END IF;
  IF s IS NULL OR e IS NULL OR e <= s THEN RAISE EXCEPTION 'Enter when it started and when it ended'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.en_outages (tenant_id, site_id, cause, started_at, ended_at, created_by)
    VALUES (p_tenant, (p_data->>'site_id')::uuid, p_data->>'cause', s, e, auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.en_outages WHERE id = v AND tenant_id = p_tenant AND claim_id IS NULL) THEN RAISE EXCEPTION 'Event not found or already claimed';
  END IF;
  UPDATE mfg.en_outages SET site_id = (p_data->>'site_id')::uuid, ppa_id = ppa, cause = p_data->>'cause', started_at = s, ended_at = e,
    available_mw = COALESCE(NULLIF(p_data->>'available_mw','')::numeric,0), lost_mwh = NULLIF(p_data->>'lost_mwh','')::numeric,
    reference = NULLIF(trim(p_data->>'reference'),''), notes = NULLIF(trim(p_data->>'notes'),'')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_outage_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  DELETE FROM mfg.en_outages WHERE id = p_id AND tenant_id = p_tenant AND claim_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found or already claimed'; END IF;
END $$;

-- Deemed energy for grid curtailment and grid outages in a period, priced at the agreement's deemed (or energy) rate
CREATE OR REPLACE FUNCTION mfg.en_claim_build(p_tenant uuid, p_ppa uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p mfg.en_ppas; mwh numeric; n int; rate numeric; av numeric; cid uuid; amt numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  p := mfg.en_ppa_check(p_tenant, p_ppa);
  IF p.site_id IS NULL THEN RAISE EXCEPTION 'Link this agreement to a plant first'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p.id::text, 19340));
  SELECT COALESCE(sum(COALESCE(o.lost_mwh, o.available_mw * extract(epoch FROM (o.ended_at - o.started_at)) / 3600)),0), count(*)
  INTO mwh, n FROM mfg.en_outages o
  WHERE o.tenant_id = p_tenant AND o.site_id = p.site_id AND (o.ppa_id IS NULL OR o.ppa_id = p.id) AND o.claim_id IS NULL
    AND o.cause IN ('curtailment','grid_outage') AND o.started_at::date BETWEEN p_from AND p_to;
  IF n = 0 THEN RAISE EXCEPTION 'No unclaimed curtailment or grid outages in this period'; END IF;
  rate := round(COALESCE(p.deemed_rate, p.energy_rate) * mfg.en_unit_factor('MWh', p.energy_unit) * mfg.en_ppa_factor(p.id, p_to), 6);
  amt := round(mwh * rate, 2);
  av := mfg.en_availability(p_tenant, p.site_id, p_from::timestamp, (p_to + 1)::timestamp);
  INSERT INTO mfg.en_claims (tenant_id, ppa_id, period_from, period_to, deemed_mwh, rate, amount, availability_pct, events, created_by)
  VALUES (p_tenant, p.id, p_from, p_to, round(mwh,4), rate, amt, av, n, auth.uid()) RETURNING id INTO cid;
  UPDATE mfg.en_outages o SET claim_id = cid
  WHERE o.tenant_id = p_tenant AND o.site_id = p.site_id AND (o.ppa_id IS NULL OR o.ppa_id = p.id) AND o.claim_id IS NULL
    AND o.cause IN ('curtailment','grid_outage') AND o.started_at::date BETWEEN p_from AND p_to;
  RETURN jsonb_build_object('claim_id', cid, 'deemed_mwh', round(mwh,4), 'rate', rate, 'amount', amt, 'availability_pct', av, 'events', n);
END $$;

CREATE OR REPLACE FUNCTION mfg.en_claim_cancel(p_tenant uuid, p_claim uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM mfg.en_claims WHERE id = p_claim AND tenant_id = p_tenant AND status = 'draft') THEN RAISE EXCEPTION 'Only a claim that is not invoiced can be cancelled'; END IF;
  UPDATE mfg.en_outages SET claim_id = NULL WHERE claim_id = p_claim AND tenant_id = p_tenant;
  DELETE FROM mfg.en_claims WHERE id = p_claim;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_claim_invoice(p_tenant uuid, p_claim uuid, p_due_days int DEFAULT 30) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c mfg.en_claims; p mfg.en_ppas; inv uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM mfg.en_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Claim not found'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'This claim is already invoiced'; END IF;
  IF c.amount <= 0 THEN RAISE EXCEPTION 'This claim has nothing to invoice'; END IF;
  p := mfg.en_ppa_check(p_tenant, c.ppa_id);
  inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, current_date, current_date + GREATEST(COALESCE(p_due_days,30),0), NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left(format('Deemed energy for grid curtailment and outages %s to %s (%s events)', c.period_from, c.period_to, c.events), 500),
      'quantity', c.deemed_mwh, 'unit_price', c.rate)), left(format('%s curtailment claim %s to %s', p.name, c.period_from, c.period_to), 500), true);
  UPDATE mfg.en_claims SET status = 'invoiced', invoice_id = inv WHERE id = c.id;
  RETURN inv;
END $$;

-- ---------------------------------------------------------------- certificates and carbon credits
CREATE OR REPLACE FUNCTION mfg.en_cert_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; q numeric := NULLIF(p_data->>'quantity','')::numeric; u text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF COALESCE(p_data->>'kind','') NOT IN ('REC','I-REC','GO','REGO','carbon_credit','other') THEN RAISE EXCEPTION 'Choose the certificate type'; END IF;
  IF q IS NULL OR q <= 0 THEN RAISE EXCEPTION 'Enter how many'; END IF;
  IF NULLIF(p_data->>'vintage_from','') IS NULL OR NULLIF(p_data->>'vintage_to','') IS NULL THEN RAISE EXCEPTION 'Enter the generation period (vintage)'; END IF;
  u := CASE WHEN p_data->>'kind' = 'carbon_credit' THEN 'tCO2e' ELSE 'MWh' END;
  INSERT INTO mfg.en_certificates (tenant_id, site_id, kind, registry, vintage_from, vintage_to, serial_from, serial_to, quantity, unit, notes, created_by)
  VALUES (p_tenant, NULLIF(p_data->>'site_id','')::uuid, p_data->>'kind', NULLIF(trim(p_data->>'registry'),''), (p_data->>'vintage_from')::date, (p_data->>'vintage_to')::date,
    NULLIF(trim(p_data->>'serial_from'),''), NULLIF(trim(p_data->>'serial_to'),''), q, u, NULLIF(trim(p_data->>'notes'),''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- Split part of a holding off so it can be sold or retired on its own
CREATE OR REPLACE FUNCTION mfg.en_cert_take(p_tenant uuid, p_cert uuid, p_qty numeric) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c mfg.en_certificates; v uuid;
BEGIN
  SELECT * INTO c FROM mfg.en_certificates WHERE id = p_cert AND tenant_id = p_tenant FOR UPDATE;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Certificates not found'; END IF;
  IF c.status <> 'held' THEN RAISE EXCEPTION 'These certificates are already %', c.status; END IF;
  IF p_qty IS NULL OR p_qty = c.quantity THEN RETURN c.id; END IF;
  IF p_qty <= 0 OR p_qty > c.quantity THEN RAISE EXCEPTION 'You hold % here', c.quantity; END IF;
  UPDATE mfg.en_certificates SET quantity = quantity - p_qty WHERE id = c.id;
  INSERT INTO mfg.en_certificates (tenant_id, site_id, kind, registry, vintage_from, vintage_to, quantity, unit, parent_id, created_by)
  VALUES (p_tenant, c.site_id, c.kind, c.registry, c.vintage_from, c.vintage_to, p_qty, c.unit, c.id, auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_cert_sell(p_tenant uuid, p_cert uuid, p_customer uuid, p_price numeric, p_qty numeric DEFAULT NULL, p_due_days int DEFAULT 30) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; c mfg.en_certificates; inv uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_customer IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the buyer'; END IF;
  IF p_price IS NULL OR p_price < 0 THEN RAISE EXCEPTION 'Enter the price per certificate'; END IF;
  v := mfg.en_cert_take(p_tenant, p_cert, p_qty);
  SELECT * INTO c FROM mfg.en_certificates WHERE id = v;
  inv := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date + GREATEST(COALESCE(p_due_days,30),0), NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left(format('%s %s, vintage %s to %s%s', c.quantity, CASE WHEN c.kind = 'carbon_credit' THEN 'carbon credits (tCO2e)' ELSE c.kind || ' certificates (MWh)' END,
      c.vintage_from, c.vintage_to, COALESCE(', ' || c.registry, '')), 500), 'quantity', c.quantity, 'unit_price', p_price)), 'Certificate sale', true);
  UPDATE mfg.en_certificates SET status = 'sold', customer_id = p_customer, price = p_price, sold_on = current_date, invoice_id = inv WHERE id = v;
  RETURN inv;
END $$;

CREATE OR REPLACE FUNCTION mfg.en_cert_retire(p_tenant uuid, p_cert uuid, p_for text, p_qty numeric DEFAULT NULL, p_on date DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF COALESCE(trim(p_for),'') = '' THEN RAISE EXCEPTION 'Say who or what they are retired for'; END IF;
  v := mfg.en_cert_take(p_tenant, p_cert, p_qty);
  UPDATE mfg.en_certificates SET status = 'retired', retired_on = COALESCE(p_on, current_date), retired_for = left(trim(p_for), 300) WHERE id = v;
  RETURN v;
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION mfg.en_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'sites', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'unit', unit) ORDER BY name), '[]') FROM mfg.res_sites WHERE tenant_id = p_tenant),
    'customers', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]') FROM accounting.customers WHERE tenant_id = p_tenant AND is_active IS NOT FALSE),
    'devices', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]') FROM iot.devices WHERE tenant_id = p_tenant AND active),
    'meters', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'unit', m.unit, 'tariff', m.tariff, 'tariff_mode', m.tariff_mode, 'ppa_id', m.ppa_id,
        'customer_id', m.customer_id, 'customer', c.name, 'iot_device_id', m.iot_device_id, 'iot_metric', m.iot_metric, 'iot_kind', m.iot_kind,
        'bands', (SELECT COALESCE(jsonb_agg(to_jsonb(b) ORDER BY b.start_hour NULLS LAST, b.from_qty), '[]') FROM mfg.en_tariff_bands b WHERE b.meter_id = m.id),
        'unbilled_intervals', (SELECT count(*) FROM mfg.en_intervals i WHERE i.meter_id = m.id AND i.invoice_id IS NULL),
        'unbilled_quantity', (SELECT COALESCE(sum(i.quantity),0) FROM mfg.en_intervals i WHERE i.meter_id = m.id AND i.invoice_id IS NULL)
          + (SELECT COALESCE(sum(r.consumption),0) FROM mfg.res_meter_readings r WHERE r.meter_id = m.id AND r.invoice_id IS NULL),
        'last_interval', (SELECT max(i.started_at) FROM mfg.en_intervals i WHERE i.meter_id = m.id)) ORDER BY m.name), '[]')
      FROM mfg.res_meters m JOIN accounting.customers c ON c.id = m.customer_id WHERE m.tenant_id = p_tenant),
    'ppas', (SELECT COALESCE(jsonb_agg(to_jsonb(p) || jsonb_build_object('customer', c.name, 'site', s.name,
        'factor_today', CASE WHEN p.index_method = 'index' AND NOT EXISTS (SELECT 1 FROM mfg.en_index_values iv WHERE iv.tenant_id = p_tenant AND iv.index_name = p.index_name AND iv.period <= current_date)
                             THEN NULL ELSE mfg.en_ppa_factor(p.id, current_date) END) ORDER BY p.name), '[]')
      FROM mfg.en_ppas p JOIN accounting.customers c ON c.id = p.customer_id LEFT JOIN mfg.res_sites s ON s.id = p.site_id WHERE p.tenant_id = p_tenant),
    'index_values', (SELECT COALESCE(jsonb_agg(to_jsonb(v) ORDER BY v.index_name, v.period DESC), '[]') FROM mfg.en_index_values v WHERE v.tenant_id = p_tenant),
    'capacity_bills', (SELECT COALESCE(jsonb_agg(to_jsonb(b) || jsonb_build_object('ppa', p.name) ORDER BY b.month DESC), '[]') FROM mfg.en_capacity_bills b JOIN mfg.en_ppas p ON p.id = b.ppa_id WHERE b.tenant_id = p_tenant),
    'outages', (SELECT COALESCE(jsonb_agg(to_jsonb(o) || jsonb_build_object('site', s.name, 'hours', round(extract(epoch FROM (o.ended_at - o.started_at)) / 3600, 2),
        'mwh', round(COALESCE(o.lost_mwh, o.available_mw * extract(epoch FROM (o.ended_at - o.started_at)) / 3600), 3)) ORDER BY o.started_at DESC), '[]')
      FROM (SELECT * FROM mfg.en_outages WHERE tenant_id = p_tenant ORDER BY started_at DESC LIMIT 300) o JOIN mfg.res_sites s ON s.id = o.site_id),
    'claims', (SELECT COALESCE(jsonb_agg(to_jsonb(c) || jsonb_build_object('ppa', p.name) ORDER BY c.period_to DESC), '[]') FROM mfg.en_claims c JOIN mfg.en_ppas p ON p.id = c.ppa_id WHERE c.tenant_id = p_tenant),
    'certificates', (SELECT COALESCE(jsonb_agg(to_jsonb(c) || jsonb_build_object('site', s.name, 'buyer', cu.name) ORDER BY c.vintage_from DESC, c.created_at DESC), '[]')
      FROM mfg.en_certificates c LEFT JOIN mfg.res_sites s ON s.id = c.site_id LEFT JOIN accounting.customers cu ON cu.id = c.customer_id WHERE c.tenant_id = p_tenant),
    -- Generation logged at renewable plants (in MWh) against certificates already issued for it
    'eligible', (SELECT COALESCE(jsonb_agg(x ORDER BY x->>'site'), '[]') FROM (
        SELECT jsonb_build_object('site_id', s.id, 'site', s.name,
          'generated_mwh', round(COALESCE((SELECT sum(p.quantity * mfg.en_unit_factor(p.unit, 'MWh')) FROM mfg.res_production p WHERE p.site_id = s.id AND p.unit IN ('kWh','MWh','GWh')), 0), 3),
          'certified_mwh', COALESCE((SELECT sum(c.quantity) FROM mfg.en_certificates c WHERE c.site_id = s.id AND c.unit = 'MWh' AND c.status <> 'cancelled'), 0)) x
        FROM mfg.res_sites s WHERE s.tenant_id = p_tenant AND s.kind IN ('solar','wind','hydro','plant')) q)
  );
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['mfg.en_ppas','mfg.en_index_values','mfg.en_tariff_bands','mfg.en_intervals','mfg.en_outages','mfg.en_claims','mfg.en_capacity_bills','mfg.en_certificates'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_read ON %s FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'mfg' AND p.proname LIKE 'en\_%'
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname NOT IN ('en_ppa_factor','en_availability','en_ppa_check','en_bill_lines','en_cert_take','en_unit_factor') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
