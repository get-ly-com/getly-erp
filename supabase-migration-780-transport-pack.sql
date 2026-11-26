-- 780: Transport pack. Run sheets, vehicle/driver assignment, freight documents
-- (bill of lading, waybill, CMR), driver hours with daily/weekly limits and the
-- IFTA fuel tax report. Builds on field.trips / trip_stops / trip_loads /
-- tacho_activities / fuel_logs / fleet_settings; invoices go through field.invoice_trip.

ALTER TABLE field.fleet_settings
  ADD COLUMN IF NOT EXISTS max_duty_hours_day numeric,
  ADD COLUMN IF NOT EXISTS max_duty_hours_week numeric;

ALTER TABLE field.fuel_logs
  ADD COLUMN IF NOT EXISTS jurisdiction text,
  ADD COLUMN IF NOT EXISTS fuel_type text NOT NULL DEFAULT 'diesel';

CREATE TABLE IF NOT EXISTS field.freight_docs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  trip_id uuid NOT NULL REFERENCES field.trips(id) ON DELETE CASCADE,
  doc_type text NOT NULL CHECK (doc_type IN ('bol','waybill','cmr')),
  doc_number text NOT NULL,
  shipper_name text NOT NULL,
  shipper_address text,
  consignee_name text NOT NULL,
  consignee_address text,
  notify_party text,
  carrier_name text,
  place_of_loading text,
  place_of_delivery text,
  goods jsonb NOT NULL DEFAULT '[]',
  declared_value numeric CHECK (declared_value IS NULL OR declared_value >= 0),
  currency text,
  freight_terms text NOT NULL DEFAULT 'prepaid' CHECK (freight_terms IN ('prepaid','collect','third_party')),
  special_instructions text,
  issued_on date NOT NULL DEFAULT current_date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, doc_number)
);
CREATE INDEX IF NOT EXISTS freight_docs_trip_idx ON field.freight_docs (trip_id);
ALTER TABLE field.freight_docs ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS field.jurisdiction_miles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  vehicle_id uuid NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  trip_id uuid REFERENCES field.trips(id) ON DELETE SET NULL,
  travel_date date NOT NULL,
  jurisdiction text NOT NULL,
  miles numeric NOT NULL CHECK (miles > 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jurisdiction_miles_idx ON field.jurisdiction_miles (tenant_id, travel_date);
ALTER TABLE field.jurisdiction_miles ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS field.ifta_rates (
  tenant_id uuid NOT NULL,
  quarter text NOT NULL CHECK (quarter ~ '^\d{4}-Q[1-4]$'),
  jurisdiction text NOT NULL,
  rate_per_gallon numeric NOT NULL CHECK (rate_per_gallon >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, quarter, jurisdiction)
);
ALTER TABLE field.ifta_rates ENABLE ROW LEVEL SECURITY;

-- Everything the transport page needs in one call
CREATE OR REPLACE FUNCTION field.transport_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'trips', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'trip_date', t.trip_date, 'status', t.status,
        'label', to_char(t.trip_date, 'DD Mon') || ' ' || coalesce(t.origin, '?') || ' to ' || coalesce(t.destination, '?') || ' (' || v.registration || ')',
        'vehicle_id', t.vehicle_id, 'vehicle', v.registration, 'driver_id', t.driver_id, 'driver', d.display_name,
        'customer', c.name, 'customer_id', t.customer_id, 'revenue', t.revenue, 'invoice_id', t.invoice_id, 'origin', t.origin, 'destination', t.destination, 'cargo', t.cargo,
        'stops', (SELECT count(*) FROM field.trip_stops s WHERE s.trip_id = t.id)) ORDER BY t.trip_date DESC, t.created_at DESC)
      FROM field.trips t JOIN field.vehicles v ON v.id = t.vehicle_id
      LEFT JOIN field.technicians d ON d.id = t.driver_id LEFT JOIN accounting.customers c ON c.id = t.customer_id
      WHERE t.tenant_id = p_tenant AND t.status <> 'cancelled'), '[]'),
    'vehicles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'registration', registration, 'make_model', make_model) ORDER BY registration)
      FROM field.vehicles WHERE tenant_id = p_tenant AND status <> 'sold'), '[]'),
    'drivers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', display_name) ORDER BY display_name)
      FROM field.technicians WHERE tenant_id = p_tenant AND active), '[]'),
    'docs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'doc_type', f.doc_type, 'doc_number', f.doc_number, 'trip_id', f.trip_id,
        'shipper_name', f.shipper_name, 'consignee_name', f.consignee_name, 'issued_on', f.issued_on, 'trip_status', t.status, 'invoice_id', t.invoice_id) ORDER BY f.created_at DESC)
      FROM field.freight_docs f JOIN field.trips t ON t.id = f.trip_id WHERE f.tenant_id = p_tenant), '[]'),
    'settings', (SELECT to_jsonb(s) - 'feed_token' FROM field.fleet_settings s WHERE s.tenant_id = p_tenant));
END $$;

-- Put a vehicle and driver on a trip, warning about double bookings that day
CREATE OR REPLACE FUNCTION field.assign_trip(p_tenant uuid, p_trip uuid, p_vehicle uuid, p_driver uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t field.trips; w text[] := '{}';
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO t FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status = 'invoiced' THEN RAISE EXCEPTION 'This trip is already invoiced'; END IF;
  IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = p_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a vehicle'; END IF;
  IF p_driver IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = p_driver AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Driver not found'; END IF;
  UPDATE field.trips SET vehicle_id = p_vehicle, driver_id = p_driver WHERE id = p_trip;
  IF EXISTS (SELECT 1 FROM field.trips WHERE tenant_id = p_tenant AND id <> p_trip AND trip_date = t.trip_date AND vehicle_id = p_vehicle AND status = 'planned') THEN
    w := w || 'This vehicle already has another planned trip that day'::text; END IF;
  IF p_driver IS NOT NULL AND EXISTS (SELECT 1 FROM field.trips WHERE tenant_id = p_tenant AND id <> p_trip AND trip_date = t.trip_date AND driver_id = p_driver AND status = 'planned') THEN
    w := w || 'This driver already has another planned trip that day'::text; END IF;
  RETURN jsonb_build_object('ok', true, 'warnings', to_jsonb(w));
END $$;

-- Printable run sheet: trip, truck, driver, ordered stops, loads per stop
CREATE OR REPLACE FUNCTION field.run_sheet(p_tenant uuid, p_trip uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT jsonb_build_object('id', t.id, 'trip_date', t.trip_date, 'origin', t.origin, 'destination', t.destination, 'cargo', t.cargo, 'notes', t.notes, 'status', t.status,
      'vehicle', v.registration, 'make_model', v.make_model, 'driver', d.display_name, 'driver_phone', d.phone, 'customer', c.name,
      'trailer', (SELECT code FROM field.trailers WHERE id = t.trailer_id),
      'loads', coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.created_at) FROM field.trip_loads l WHERE l.trip_id = t.id), '[]'))
    INTO r FROM field.trips t JOIN field.vehicles v ON v.id = t.vehicle_id LEFT JOIN field.technicians d ON d.id = t.driver_id
    LEFT JOIN accounting.customers c ON c.id = t.customer_id WHERE t.id = p_trip AND t.tenant_id = p_tenant;
  IF r IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  RETURN r || field.trip_route(p_tenant, p_trip);
END $$;

-- Freight documents
CREATE OR REPLACE FUNCTION field.save_freight_doc(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_trip uuid := nullif(p_data->>'trip_id', '')::uuid; v_type text := coalesce(nullif(p_data->>'doc_type', ''), 'bol');
  v_goods jsonb := coalesce(p_data->'goods', '[]'); v_num text; saved uuid; v_terms text := coalesce(nullif(p_data->>'freight_terms', ''), 'prepaid');
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.trips WHERE id = v_trip AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the trip this freight goes on'; END IF;
  IF v_type NOT IN ('bol','waybill','cmr') THEN RAISE EXCEPTION 'Choose bill of lading, waybill or CMR'; END IF;
  IF v_terms NOT IN ('prepaid','collect','third_party') THEN RAISE EXCEPTION 'Choose prepaid, collect or third party'; END IF;
  IF nullif(btrim(p_data->>'shipper_name'), '') IS NULL THEN RAISE EXCEPTION 'Enter the shipper (sender)'; END IF;
  IF nullif(btrim(p_data->>'consignee_name'), '') IS NULL THEN RAISE EXCEPTION 'Enter the consignee (receiver)'; END IF;
  IF jsonb_typeof(v_goods) <> 'array' OR jsonb_array_length(v_goods) = 0 THEN RAISE EXCEPTION 'Add at least one line of goods'; END IF;
  IF p_id IS NULL THEN
    v_num := upper(CASE v_type WHEN 'bol' THEN 'BOL' WHEN 'waybill' THEN 'WB' ELSE 'CMR' END) || '-' ||
      lpad((1 + (SELECT count(*) FROM field.freight_docs WHERE tenant_id = p_tenant AND doc_type = v_type))::text, 5, '0');
    INSERT INTO field.freight_docs (tenant_id, trip_id, doc_type, doc_number, shipper_name, shipper_address, consignee_name, consignee_address, notify_party,
      carrier_name, place_of_loading, place_of_delivery, goods, declared_value, currency, freight_terms, special_instructions, issued_on, created_by)
    VALUES (p_tenant, v_trip, v_type, v_num, btrim(p_data->>'shipper_name'), nullif(btrim(p_data->>'shipper_address'), ''), btrim(p_data->>'consignee_name'),
      nullif(btrim(p_data->>'consignee_address'), ''), nullif(btrim(p_data->>'notify_party'), ''), nullif(btrim(p_data->>'carrier_name'), ''),
      nullif(btrim(p_data->>'place_of_loading'), ''), nullif(btrim(p_data->>'place_of_delivery'), ''), v_goods, nullif(p_data->>'declared_value', '')::numeric,
      nullif(btrim(p_data->>'currency'), ''), v_terms, nullif(btrim(p_data->>'special_instructions'), ''),
      coalesce(nullif(p_data->>'issued_on', '')::date, current_date), auth.uid())
    RETURNING id INTO saved;
  ELSE
    UPDATE field.freight_docs SET trip_id = v_trip, shipper_name = btrim(p_data->>'shipper_name'), shipper_address = nullif(btrim(p_data->>'shipper_address'), ''),
      consignee_name = btrim(p_data->>'consignee_name'), consignee_address = nullif(btrim(p_data->>'consignee_address'), ''), notify_party = nullif(btrim(p_data->>'notify_party'), ''),
      carrier_name = nullif(btrim(p_data->>'carrier_name'), ''), place_of_loading = nullif(btrim(p_data->>'place_of_loading'), ''),
      place_of_delivery = nullif(btrim(p_data->>'place_of_delivery'), ''), goods = v_goods, declared_value = nullif(p_data->>'declared_value', '')::numeric,
      currency = nullif(btrim(p_data->>'currency'), ''), freight_terms = v_terms, special_instructions = nullif(btrim(p_data->>'special_instructions'), ''),
      issued_on = coalesce(nullif(p_data->>'issued_on', '')::date, issued_on)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Document not found'; END IF;
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.freight_doc(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT to_jsonb(f) || jsonb_build_object('vehicle', v.registration, 'trailer', (SELECT code FROM field.trailers WHERE id = t.trailer_id), 'driver', d.display_name,
      'trip_date', t.trip_date, 'trip_status', t.status, 'revenue', t.revenue, 'invoice_id', t.invoice_id, 'customer', c.name,
      'company', (SELECT name FROM public.tenants WHERE id = p_tenant))
    INTO r FROM field.freight_docs f JOIN field.trips t ON t.id = f.trip_id JOIN field.vehicles v ON v.id = t.vehicle_id
    LEFT JOIN field.technicians d ON d.id = t.driver_id LEFT JOIN accounting.customers c ON c.id = t.customer_id
    WHERE f.id = p_id AND f.tenant_id = p_tenant;
  IF r IS NULL THEN RAISE EXCEPTION 'Document not found'; END IF;
  RETURN r;
END $$;

-- Driver hours: manual log into the shared tachograph activity table
CREATE OR REPLACE FUNCTION field.log_driver_hours(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_driver uuid := nullif(p_data->>'driver_id', '')::uuid; v_vehicle uuid := nullif(p_data->>'vehicle_id', '')::uuid;
  v_kind text := p_data->>'activity'; v_act text; v_from timestamptz := nullif(p_data->>'started_at', '')::timestamptz;
  v_to timestamptz := nullif(p_data->>'ended_at', '')::timestamptz; saved uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_driver AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a driver'; END IF;
  IF v_vehicle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = v_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  v_act := CASE v_kind WHEN 'driving' THEN 'drive' WHEN 'on_duty' THEN 'work' WHEN 'rest' THEN 'rest' WHEN 'drive' THEN 'drive' WHEN 'work' THEN 'work' END;
  IF v_act IS NULL THEN RAISE EXCEPTION 'Choose driving, on duty or rest'; END IF;
  IF v_from IS NULL OR v_to IS NULL OR v_to <= v_from THEN RAISE EXCEPTION 'The end time must be after the start time'; END IF;
  IF v_to - v_from > interval '24 hours' THEN RAISE EXCEPTION 'Log one stretch of up to 24 hours at a time'; END IF;
  IF v_to > now() + interval '1 hour' THEN RAISE EXCEPTION 'The end time cannot be in the future'; END IF;
  IF EXISTS (SELECT 1 FROM field.tacho_activities WHERE tenant_id = p_tenant AND driver_id = v_driver AND started_at < v_to AND ended_at > v_from) THEN
    RAISE EXCEPTION 'This overlaps time already logged for this driver'; END IF;
  INSERT INTO field.tacho_activities (tenant_id, driver_id, vehicle_id, activity, started_at, ended_at, source)
    VALUES (p_tenant, v_driver, v_vehicle, v_act, v_from, v_to, 'manual') RETURNING id INTO saved;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.driver_hours(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.fleet_settings; dd numeric; dw numeric; ud numeric; uw numeric; v_from date := coalesce(p_from, current_date - 13); v_to date := coalesce(p_to, current_date);
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO s FROM field.fleet_settings WHERE tenant_id = p_tenant;
  dd := coalesce(s.max_drive_hours_day, 11); dw := coalesce(s.max_drive_hours_week, 60);
  ud := coalesce(s.max_duty_hours_day, 14); uw := coalesce(s.max_duty_hours_week, 70);
  RETURN jsonb_build_object('limits', jsonb_build_object('drive_day', dd, 'drive_week', dw, 'duty_day', ud, 'duty_week', uw),
    'days', coalesce((SELECT jsonb_agg(x ORDER BY x.on_day DESC, x.driver) FROM (
      SELECT g.driver_id, g.driver, g.on_day, g.drive_hours, g.duty_hours, g.rest_hours,
        (SELECT round(coalesce(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'drive'), 0) / 3600, 2)
           FROM field.tacho_activities a WHERE a.tenant_id = p_tenant AND a.driver_id = g.driver_id AND a.started_at::date BETWEEN g.on_day - 6 AND g.on_day) AS drive_7d,
        (SELECT round(coalesce(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity IN ('drive','work')), 0) / 3600, 2)
           FROM field.tacho_activities a WHERE a.tenant_id = p_tenant AND a.driver_id = g.driver_id AND a.started_at::date BETWEEN g.on_day - 6 AND g.on_day) AS duty_7d
      FROM (SELECT a.driver_id, d.display_name AS driver, a.started_at::date AS on_day,
          round(coalesce(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'drive'), 0) / 3600, 2) AS drive_hours,
          round(coalesce(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity IN ('drive','work')), 0) / 3600, 2) AS duty_hours,
          round(coalesce(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'rest'), 0) / 3600, 2) AS rest_hours
        FROM field.tacho_activities a JOIN field.technicians d ON d.id = a.driver_id
        WHERE a.tenant_id = p_tenant AND a.started_at::date BETWEEN v_from AND v_to GROUP BY 1, 2, 3) g) x), '[]'),
    'entries', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'driver', d.display_name, 'vehicle', v.registration,
        'activity', CASE a.activity WHEN 'drive' THEN 'Driving' WHEN 'work' THEN 'On duty' WHEN 'rest' THEN 'Rest' ELSE 'Available' END,
        'started_at', a.started_at, 'ended_at', a.ended_at, 'hours', round(extract(epoch FROM a.ended_at - a.started_at) / 3600, 2), 'source', a.source) ORDER BY a.started_at DESC)
      FROM field.tacho_activities a JOIN field.technicians d ON d.id = a.driver_id LEFT JOIN field.vehicles v ON v.id = a.vehicle_id
      WHERE a.tenant_id = p_tenant AND a.started_at::date BETWEEN v_from AND v_to), '[]'));
END $$;

-- IFTA: miles by jurisdiction, fuel bought by jurisdiction, rates per quarter
CREATE OR REPLACE FUNCTION field.log_jurisdiction_miles(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_vehicle uuid := nullif(p_data->>'vehicle_id', '')::uuid; v_trip uuid := nullif(p_data->>'trip_id', '')::uuid; saved uuid;
  v_j text := upper(nullif(btrim(p_data->>'jurisdiction'), '')); v_m numeric := nullif(p_data->>'miles', '')::numeric;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = v_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a vehicle'; END IF;
  IF v_trip IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.trips WHERE id = v_trip AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF v_j IS NULL OR length(v_j) > 3 THEN RAISE EXCEPTION 'Enter the state or province code, for example TX or ON'; END IF;
  IF coalesce(v_m, 0) <= 0 THEN RAISE EXCEPTION 'Enter the miles driven there'; END IF;
  INSERT INTO field.jurisdiction_miles (tenant_id, vehicle_id, trip_id, travel_date, jurisdiction, miles, created_by)
    VALUES (p_tenant, v_vehicle, v_trip, coalesce(nullif(p_data->>'travel_date', '')::date, current_date), v_j, v_m, auth.uid()) RETURNING id INTO saved;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.log_ifta_fuel(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid; v_j text := upper(nullif(btrim(p_data->>'jurisdiction'), ''));
BEGIN
  IF v_j IS NULL OR length(v_j) > 3 THEN RAISE EXCEPTION 'Enter the state or province where you bought the fuel'; END IF;
  saved := field.log_fuel(p_tenant, p_data);
  UPDATE field.fuel_logs SET jurisdiction = v_j, fuel_type = coalesce(nullif(p_data->>'fuel_type', ''), 'diesel') WHERE id = saved;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.save_ifta_rate(p_tenant uuid, p_quarter text, p_jurisdiction text, p_rate numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_quarter !~ '^\d{4}-Q[1-4]$' THEN RAISE EXCEPTION 'Quarter looks like 2026-Q4'; END IF;
  IF nullif(btrim(p_jurisdiction), '') IS NULL THEN RAISE EXCEPTION 'Enter the jurisdiction'; END IF;
  IF p_rate IS NULL OR p_rate < 0 THEN RAISE EXCEPTION 'Enter the tax rate per gallon'; END IF;
  INSERT INTO field.ifta_rates (tenant_id, quarter, jurisdiction, rate_per_gallon) VALUES (p_tenant, p_quarter, upper(btrim(p_jurisdiction)), p_rate)
    ON CONFLICT (tenant_id, quarter, jurisdiction) DO UPDATE SET rate_per_gallon = excluded.rate_per_gallon, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION field.ifta_report(p_tenant uuid, p_quarter text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_start date; v_end date; tm numeric; tg numeric; mpg numeric;
BEGIN
  PERFORM field.require_member(p_tenant);
  IF p_quarter !~ '^\d{4}-Q[1-4]$' THEN RAISE EXCEPTION 'Quarter looks like 2026-Q4'; END IF;
  v_start := make_date(left(p_quarter, 4)::int, (right(p_quarter, 1)::int - 1) * 3 + 1, 1);
  v_end := (v_start + interval '3 months')::date - 1;
  SELECT coalesce(sum(miles), 0) INTO tm FROM field.jurisdiction_miles WHERE tenant_id = p_tenant AND travel_date BETWEEN v_start AND v_end;
  SELECT coalesce(sum(litres), 0) / 3.785411784 INTO tg FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date BETWEEN v_start AND v_end;
  mpg := CASE WHEN tg > 0 THEN tm / tg END;
  RETURN jsonb_build_object('quarter', p_quarter, 'from', v_start, 'to', v_end, 'total_miles', round(tm, 1), 'total_gallons', round(tg, 2), 'mpg', round(mpg, 2),
    'untagged_fuel', (SELECT count(*) FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date BETWEEN v_start AND v_end AND jurisdiction IS NULL),
    'rows', coalesce((SELECT jsonb_agg(r ORDER BY r.jurisdiction) FROM (
      SELECT j.jurisdiction, round(coalesce(m.miles, 0), 1) AS miles,
        round(CASE WHEN mpg > 0 THEN coalesce(m.miles, 0) / mpg ELSE 0 END, 2) AS taxable_gallons,
        round(coalesce(f.gallons, 0), 2) AS paid_gallons,
        round(CASE WHEN mpg > 0 THEN coalesce(m.miles, 0) / mpg ELSE 0 END - coalesce(f.gallons, 0), 2) AS net_gallons,
        rt.rate_per_gallon AS rate,
        round((CASE WHEN mpg > 0 THEN coalesce(m.miles, 0) / mpg ELSE 0 END - coalesce(f.gallons, 0)) * rt.rate_per_gallon, 2) AS tax_due
      FROM (SELECT jurisdiction FROM field.jurisdiction_miles WHERE tenant_id = p_tenant AND travel_date BETWEEN v_start AND v_end
            UNION SELECT jurisdiction FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date BETWEEN v_start AND v_end AND jurisdiction IS NOT NULL) j
      LEFT JOIN (SELECT jurisdiction, sum(miles) miles FROM field.jurisdiction_miles WHERE tenant_id = p_tenant AND travel_date BETWEEN v_start AND v_end GROUP BY 1) m USING (jurisdiction)
      LEFT JOIN (SELECT jurisdiction, sum(litres) / 3.785411784 gallons FROM field.fuel_logs WHERE tenant_id = p_tenant AND fill_date BETWEEN v_start AND v_end GROUP BY 1) f USING (jurisdiction)
      LEFT JOIN field.ifta_rates rt ON rt.tenant_id = p_tenant AND rt.quarter = p_quarter AND rt.jurisdiction = j.jurisdiction) r), '[]'),
    'miles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'travel_date', m.travel_date, 'vehicle', v.registration, 'jurisdiction', m.jurisdiction, 'miles', m.miles) ORDER BY m.travel_date DESC)
      FROM field.jurisdiction_miles m JOIN field.vehicles v ON v.id = m.vehicle_id WHERE m.tenant_id = p_tenant AND m.travel_date BETWEEN v_start AND v_end), '[]'),
    'fuel', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'fill_date', f.fill_date, 'vehicle', v.registration, 'jurisdiction', f.jurisdiction, 'litres', f.litres,
        'gallons', round(f.litres / 3.785411784, 2), 'cost', f.cost, 'station', f.station) ORDER BY f.fill_date DESC)
      FROM field.fuel_logs f JOIN field.vehicles v ON v.id = f.vehicle_id WHERE f.tenant_id = p_tenant AND f.fill_date BETWEEN v_start AND v_end), '[]'));
END $$;

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['transport_overview(uuid)','assign_trip(uuid,uuid,uuid,uuid)','run_sheet(uuid,uuid)','save_freight_doc(uuid,uuid,jsonb)',
    'freight_doc(uuid,uuid)','log_driver_hours(uuid,jsonb)','driver_hours(uuid,date,date)','log_jurisdiction_miles(uuid,jsonb)','log_ifta_fuel(uuid,jsonb)',
    'save_ifta_rate(uuid,text,text,numeric)','ifta_report(uuid,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION field.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION field.%s TO authenticated', f);
  END LOOP;
END $$;
