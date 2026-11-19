-- 361: Air charter, the rest of the pack
--   Flight and duty limit presets per regulator (checked when crew duty is logged), components with life limits,
--   airworthiness directives, parts stock, weight and balance with a simple flight plan, maintenance costs posted
--   to the books, passenger seats on charters with internal e-ticket numbers, booking import from a GDS export,
--   and BSP statement import with reconciliation.
-- Presets are starting values from each rule's headline limits. The operator's approved manual decides.

ALTER TABLE field.air_settings ADD COLUMN IF NOT EXISTS regulator text;
ALTER TABLE field.air_settings ADD COLUMN IF NOT EXISTS max_flight_hours_day numeric(5,2);
ALTER TABLE field.air_settings ADD COLUMN IF NOT EXISTS max_flight_hours_7d numeric(6,2);
ALTER TABLE field.air_settings ADD COLUMN IF NOT EXISTS max_duty_hours_7d numeric(6,2);

ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS empty_weight_kg numeric(10,1);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS empty_arm_m numeric(8,3);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS mtow_kg numeric(10,1);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS cg_fwd_m numeric(8,3);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS cg_aft_m numeric(8,3);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS fuel_arm_m numeric(8,3);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS fuel_burn_kg_h numeric(8,1);
ALTER TABLE field.aircraft ADD COLUMN IF NOT EXISTS cruise_kts numeric(6,1);

ALTER TABLE field.aircraft_maint_log ADD COLUMN IF NOT EXISTS expense_id uuid;
ALTER TABLE field.aircraft_maint_log ADD COLUMN IF NOT EXISTS bill_id uuid;
ALTER TABLE field.aircraft_maint_log ADD COLUMN IF NOT EXISTS aircraft_id uuid REFERENCES field.aircraft(id) ON DELETE CASCADE;
ALTER TABLE field.aircraft_maint_log ADD COLUMN IF NOT EXISTS title text;
ALTER TABLE field.aircraft_maint_log ALTER COLUMN item_id DROP NOT NULL;

CREATE TABLE IF NOT EXISTS field.aircraft_stations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id uuid NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  name text NOT NULL,
  arm_m numeric(8,3) NOT NULL,
  max_kg numeric(8,1),
  position int NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS field.flight_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id uuid NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  charter_id uuid REFERENCES field.charters(id) ON DELETE SET NULL,
  from_place text, to_place text,
  distance_nm numeric(8,1),
  est_hours numeric(6,2),
  trip_fuel_kg numeric(8,1),
  fuel_kg numeric(8,1),
  loads jsonb NOT NULL DEFAULT '[]',
  takeoff_kg numeric(10,1),
  cg_m numeric(8,3),
  landing_kg numeric(10,1),
  landing_cg_m numeric(8,3),
  within_limits boolean,
  problems text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.aircraft_parts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  part_no text NOT NULL,
  description text NOT NULL,
  qty numeric(10,2) NOT NULL DEFAULT 0 CHECK (qty >= 0),
  unit_cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (unit_cost >= 0),
  min_qty numeric(10,2),
  location text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, part_no)
);

CREATE TABLE IF NOT EXISTS field.aircraft_components (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id uuid NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  part_id uuid REFERENCES field.aircraft_parts(id) ON DELETE SET NULL,
  part_no text NOT NULL,
  serial_no text,
  description text,
  position text,
  installed_on date NOT NULL,
  installed_at_hours numeric(10,1) NOT NULL DEFAULT 0,
  installed_at_cycles int NOT NULL DEFAULT 0,
  hours_at_install numeric(10,1) NOT NULL DEFAULT 0,
  cycles_at_install int NOT NULL DEFAULT 0,
  life_hours numeric(10,1), life_cycles int, life_months int,
  removed_on date, removed_reason text,
  cost numeric(14,2) NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.aircraft_ads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id uuid NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  ad_number text NOT NULL,
  title text NOT NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','complied','recurring','not_applicable')),
  due_on date, due_hours numeric(10,1),
  every_hours numeric(10,1), every_months int,
  last_done_on date, last_done_hours numeric(10,1),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (aircraft_id, ad_number)
);

CREATE TABLE IF NOT EXISTS field.air_passengers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  charter_id uuid NOT NULL REFERENCES field.charters(id) ON DELETE CASCADE,
  name text NOT NULL,
  seat text,
  weight_kg numeric(6,1),
  bag_kg numeric(6,1),
  fare numeric(14,2) NOT NULL DEFAULT 0 CHECK (fare >= 0),
  pnr text,
  ticket_number text,
  source text NOT NULL DEFAULT 'manual',
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked','ticketed','flown','cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ticket_number)
);

CREATE TABLE IF NOT EXISTS field.air_bsp_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period text NOT NULL,
  ticket_number text NOT NULL,
  fare numeric(14,2) NOT NULL DEFAULT 0,
  tax numeric(14,2) NOT NULL DEFAULT 0,
  commission numeric(14,2) NOT NULL DEFAULT 0,
  net numeric(14,2) NOT NULL DEFAULT 0,
  passenger_id uuid REFERENCES field.air_passengers(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, period, ticket_number)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['aircraft_stations','flight_plans','aircraft_parts','aircraft_components','aircraft_ads','air_passengers','air_bsp_lines'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_read ON field.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()))', t);
    EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t);
  END LOOP;
END $$;

-- ============ Flight and duty limits per regulator ============
CREATE OR REPLACE FUNCTION field.air_ftl_presets()
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_array(
    jsonb_build_object('code', 'easa', 'name', 'EASA (ORO.FTL)', 'max_duty_hours_day', 13, 'max_flight_hours_day', NULL, 'max_flight_hours_7d', NULL,
      'max_duty_hours_7d', 60, 'max_flight_hours_28d', 100, 'max_flight_hours_year', 1000, 'min_rest_hours', 12,
      'note', 'Basic 13 hour flight duty period, 60 duty hours in 7 days, 100 flight hours in 28 days, 1,000 in 12 months, 12 hours rest at home base.'),
    jsonb_build_object('code', 'uk_caa', 'name', 'UK CAA (retained ORO.FTL)', 'max_duty_hours_day', 13, 'max_flight_hours_day', NULL, 'max_flight_hours_7d', NULL,
      'max_duty_hours_7d', 60, 'max_flight_hours_28d', 100, 'max_flight_hours_year', 1000, 'min_rest_hours', 12,
      'note', 'Same headline limits as EASA.'),
    jsonb_build_object('code', 'faa_135', 'name', 'FAA Part 135 (unscheduled)', 'max_duty_hours_day', 14, 'max_flight_hours_day', 8, 'max_flight_hours_7d', NULL,
      'max_duty_hours_7d', NULL, 'max_flight_hours_28d', NULL, 'max_flight_hours_year', 1400, 'min_rest_hours', 10,
      'note', '8 flight hours in 24 hours for one pilot (10 with two), 14 hour duty, 10 hours rest, 1,400 flight hours a calendar year.'),
    jsonb_build_object('code', 'gcaa', 'name', 'UAE GCAA (CAR-OPS)', 'max_duty_hours_day', 13, 'max_flight_hours_day', NULL, 'max_flight_hours_7d', NULL,
      'max_duty_hours_7d', 60, 'max_flight_hours_28d', 100, 'max_flight_hours_year', 900, 'min_rest_hours', 12,
      'note', 'Headline limits; check your approved scheme.'))
$$;

CREATE OR REPLACE FUNCTION field.air_apply_ftl_preset(p_tenant uuid, p_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pr jsonb;
BEGIN
  PERFORM field.require_manager(p_tenant);
  SELECT x INTO pr FROM jsonb_array_elements(field.air_ftl_presets()) x WHERE x->>'code' = p_code;
  IF pr IS NULL THEN RAISE EXCEPTION 'Choose a regulator'; END IF;
  INSERT INTO field.air_settings (tenant_id, regulator, max_duty_hours_day, max_flight_hours_day, max_flight_hours_7d, max_duty_hours_7d,
      max_flight_hours_28d, max_flight_hours_year, min_rest_hours, updated_at)
    VALUES (p_tenant, p_code, (pr->>'max_duty_hours_day')::numeric, (pr->>'max_flight_hours_day')::numeric, (pr->>'max_flight_hours_7d')::numeric,
      (pr->>'max_duty_hours_7d')::numeric, (pr->>'max_flight_hours_28d')::numeric, (pr->>'max_flight_hours_year')::numeric, (pr->>'min_rest_hours')::numeric, now())
  ON CONFLICT (tenant_id) DO UPDATE SET regulator = excluded.regulator, max_duty_hours_day = excluded.max_duty_hours_day,
    max_flight_hours_day = excluded.max_flight_hours_day, max_flight_hours_7d = excluded.max_flight_hours_7d, max_duty_hours_7d = excluded.max_duty_hours_7d,
    max_flight_hours_28d = excluded.max_flight_hours_28d, max_flight_hours_year = excluded.max_flight_hours_year, min_rest_hours = excluded.min_rest_hours, updated_at = now();
  RETURN pr;
END $$;

-- Same as before plus flight hours per duty, 7-day flight and duty totals
CREATE OR REPLACE FUNCTION field.log_crew_duty(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.air_settings; cr field.crew; v_start TIMESTAMPTZ := nullif(p_data->>'duty_start', '')::timestamptz; v_end TIMESTAMPTZ := nullif(p_data->>'duty_end', '')::timestamptz;
  v_fh NUMERIC := coalesce(nullif(p_data->>'flight_hours', '')::numeric, 0); v_flight UUID := nullif(p_data->>'flight_id', '')::uuid;
  v_reason TEXT := nullif(btrim(p_data->>'override_reason'), ''); warn TEXT[] := '{}'; v_duty NUMERIC; v_28 NUMERIC; v_yr NUMERIC; v_prev TIMESTAMPTZ; saved UUID;
  v_7f NUMERIC; v_7d NUMERIC;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO cr FROM field.crew WHERE id = nullif(p_data->>'crew_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the crew member'; END IF;
  IF v_flight IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.aircraft_flights WHERE id = v_flight AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Flight not found'; END IF;
  IF v_start IS NULL OR v_end IS NULL OR v_end <= v_start THEN RAISE EXCEPTION 'Enter when the duty started and ended'; END IF;
  v_duty := round(extract(epoch FROM v_end - v_start) / 3600, 2);
  IF v_fh < 0 OR v_fh > v_duty THEN RAISE EXCEPTION 'Flight hours cannot be more than the duty length'; END IF;
  IF EXISTS (SELECT 1 FROM field.crew_duty WHERE crew_id = cr.id AND tstzrange(duty_start, duty_end) && tstzrange(v_start, v_end)) THEN
    RAISE EXCEPTION '% already has duty in that time', cr.name; END IF;
  SELECT * INTO s FROM field.air_settings WHERE tenant_id = p_tenant;
  SELECT coalesce(sum(flight_hours), 0) + v_fh INTO v_28 FROM field.crew_duty WHERE crew_id = cr.id AND duty_start > v_start - interval '28 days' AND duty_start <= v_start;
  SELECT coalesce(sum(flight_hours), 0) + v_fh INTO v_yr FROM field.crew_duty WHERE crew_id = cr.id AND duty_start > v_start - interval '365 days' AND duty_start <= v_start;
  SELECT coalesce(sum(flight_hours), 0) + v_fh, coalesce(sum(extract(epoch FROM duty_end - duty_start) / 3600), 0) + v_duty INTO v_7f, v_7d
    FROM field.crew_duty WHERE crew_id = cr.id AND duty_start > v_start - interval '7 days' AND duty_start <= v_start;
  SELECT max(duty_end) INTO v_prev FROM field.crew_duty WHERE crew_id = cr.id AND duty_end <= v_start;
  IF s.max_duty_hours_day IS NOT NULL AND v_duty > s.max_duty_hours_day THEN warn := warn || format('%s hours on duty, your limit is %s', v_duty, s.max_duty_hours_day); END IF;
  IF s.max_flight_hours_day IS NOT NULL AND v_fh > s.max_flight_hours_day THEN warn := warn || format('%s flight hours in one duty, your limit is %s', v_fh, s.max_flight_hours_day); END IF;
  IF s.max_flight_hours_7d IS NOT NULL AND v_7f > s.max_flight_hours_7d THEN warn := warn || format('%s flight hours in 7 days, your limit is %s', v_7f, s.max_flight_hours_7d); END IF;
  IF s.max_duty_hours_7d IS NOT NULL AND v_7d > s.max_duty_hours_7d THEN warn := warn || format('%s duty hours in 7 days, your limit is %s', round(v_7d, 1), s.max_duty_hours_7d); END IF;
  IF s.max_flight_hours_28d IS NOT NULL AND v_28 > s.max_flight_hours_28d THEN warn := warn || format('%s flight hours in 28 days, your limit is %s', v_28, s.max_flight_hours_28d); END IF;
  IF s.max_flight_hours_year IS NOT NULL AND v_yr > s.max_flight_hours_year THEN warn := warn || format('%s flight hours in 12 months, your limit is %s', v_yr, s.max_flight_hours_year); END IF;
  IF s.min_rest_hours IS NOT NULL AND v_prev IS NOT NULL AND extract(epoch FROM v_start - v_prev) / 3600 < s.min_rest_hours THEN
    warn := warn || format('only %s hours rest before this duty, your minimum is %s', round(extract(epoch FROM v_start - v_prev) / 3600, 1), s.min_rest_hours); END IF;
  IF cr.licence_expiry IS NOT NULL AND cr.licence_expiry < v_start::date THEN warn := warn || 'licence had expired'::text; END IF;
  IF cr.medical_expiry IS NOT NULL AND cr.medical_expiry < v_start::date THEN warn := warn || 'medical had expired'::text; END IF;
  IF array_length(warn, 1) > 0 AND v_reason IS NULL THEN
    RAISE EXCEPTION 'Over your limits: %. Add a reason to save it anyway.', array_to_string(warn, '; ');
  END IF;
  INSERT INTO field.crew_duty (tenant_id, crew_id, flight_id, duty_start, duty_end, flight_hours, over_limit, override_reason, notes, created_by)
    VALUES (p_tenant, cr.id, v_flight, v_start, v_end, v_fh, nullif(array_to_string(warn, '; '), ''), CASE WHEN array_length(warn, 1) > 0 THEN v_reason END,
      nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  RETURN json_build_object('id', saved, 'warnings', to_json(warn));
END $$;

-- ============ Parts stock, components and ADs ============
CREATE OR REPLACE FUNCTION field.air_save_part(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid; add_qty numeric := coalesce(nullif(p_data->>'qty', '')::numeric, 0); cost numeric := nullif(p_data->>'unit_cost', '')::numeric;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF coalesce(btrim(p_data->>'part_no'), '') = '' OR coalesce(btrim(p_data->>'description'), '') = '' THEN RAISE EXCEPTION 'Enter the part number and what it is'; END IF;
  IF add_qty < 0 OR coalesce(cost, 0) < 0 THEN RAISE EXCEPTION 'Quantity and cost cannot be negative'; END IF;
  -- Receiving more of a part averages the unit cost
  INSERT INTO field.aircraft_parts (tenant_id, part_no, description, qty, unit_cost, min_qty, location)
    VALUES (p_tenant, upper(btrim(p_data->>'part_no')), btrim(p_data->>'description'), add_qty, coalesce(cost, 0), nullif(p_data->>'min_qty', '')::numeric, nullif(btrim(p_data->>'location'), ''))
  ON CONFLICT (tenant_id, part_no) DO UPDATE SET
    unit_cost = CASE WHEN field.aircraft_parts.qty + excluded.qty > 0 AND cost IS NOT NULL
      THEN round((field.aircraft_parts.qty * field.aircraft_parts.unit_cost + excluded.qty * excluded.unit_cost) / (field.aircraft_parts.qty + excluded.qty), 2)
      ELSE field.aircraft_parts.unit_cost END,
    qty = field.aircraft_parts.qty + excluded.qty, description = excluded.description,
    min_qty = coalesce(excluded.min_qty, field.aircraft_parts.min_qty), location = coalesce(excluded.location, field.aircraft_parts.location)
  RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Fit a component. If it comes from parts stock, one is taken out of stock at its cost.
-- An existing component in the same position is marked removed.
CREATE OR REPLACE FUNCTION field.air_install_component(p_tenant uuid, p_aircraft uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a field.aircraft; pt field.aircraft_parts; saved uuid; v_pos text := nullif(btrim(p_data->>'position'), ''); v_cost numeric := 0;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO a FROM field.aircraft WHERE id = p_aircraft AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  IF nullif(p_data->>'part_id', '') IS NOT NULL THEN
    SELECT * INTO pt FROM field.aircraft_parts WHERE id = (p_data->>'part_id')::uuid AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Part not found'; END IF;
    IF pt.qty < 1 THEN RAISE EXCEPTION 'No % left in stock', pt.part_no; END IF;
    UPDATE field.aircraft_parts SET qty = qty - 1 WHERE id = pt.id;
    v_cost := pt.unit_cost;
  ELSIF coalesce(btrim(p_data->>'part_no'), '') = '' THEN
    RAISE EXCEPTION 'Choose a part from stock or enter the part number';
  END IF;
  IF v_pos IS NOT NULL THEN
    UPDATE field.aircraft_components SET removed_on = current_date, removed_reason = coalesce(nullif(btrim(p_data->>'removed_reason'), ''), 'Replaced')
      WHERE aircraft_id = a.id AND position = v_pos AND removed_on IS NULL;
  END IF;
  INSERT INTO field.aircraft_components (tenant_id, aircraft_id, part_id, part_no, serial_no, description, position, installed_on,
      installed_at_hours, installed_at_cycles, hours_at_install, cycles_at_install, life_hours, life_cycles, life_months, cost, created_by)
    VALUES (p_tenant, a.id, pt.id, coalesce(pt.part_no, upper(btrim(p_data->>'part_no'))), nullif(btrim(p_data->>'serial_no'), ''),
      coalesce(pt.description, nullif(btrim(p_data->>'description'), '')), v_pos, coalesce(nullif(p_data->>'installed_on', '')::date, current_date),
      a.total_hours, a.total_cycles, coalesce(nullif(p_data->>'hours_at_install', '')::numeric, 0), coalesce(nullif(p_data->>'cycles_at_install', '')::int, 0),
      nullif(p_data->>'life_hours', '')::numeric, nullif(p_data->>'life_cycles', '')::int, nullif(p_data->>'life_months', '')::int,
      coalesce(nullif(p_data->>'cost', '')::numeric, v_cost), auth.uid())
    RETURNING id INTO saved;
  -- The part's cost goes on the maintenance log so it can be posted to the books
  IF coalesce(nullif(p_data->>'cost', '')::numeric, v_cost) > 0 THEN
    INSERT INTO field.aircraft_maint_log (tenant_id, aircraft_id, title, done_on, hours, cycles, cost, notes, created_by)
      VALUES (p_tenant, a.id, 'Fitted ' || coalesce(pt.part_no, upper(btrim(p_data->>'part_no'))) || coalesce(' at ' || v_pos, ''), current_date,
        a.total_hours, a.total_cycles, coalesce(nullif(p_data->>'cost', '')::numeric, v_cost), 'Component fitted', auth.uid());
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.air_save_ad(p_tenant uuid, p_aircraft uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.aircraft WHERE id = p_aircraft AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  IF coalesce(btrim(p_data->>'ad_number'), '') = '' OR coalesce(btrim(p_data->>'title'), '') = '' THEN RAISE EXCEPTION 'Enter the directive number and title'; END IF;
  INSERT INTO field.aircraft_ads (tenant_id, aircraft_id, ad_number, title, status, due_on, due_hours, every_hours, every_months, notes)
    VALUES (p_tenant, p_aircraft, upper(btrim(p_data->>'ad_number')), btrim(p_data->>'title'), coalesce(nullif(p_data->>'status', ''), 'open'),
      nullif(p_data->>'due_on', '')::date, nullif(p_data->>'due_hours', '')::numeric, nullif(p_data->>'every_hours', '')::numeric, nullif(p_data->>'every_months', '')::int,
      nullif(btrim(p_data->>'notes'), ''))
  ON CONFLICT (aircraft_id, ad_number) DO UPDATE SET title = excluded.title, status = excluded.status, due_on = excluded.due_on, due_hours = excluded.due_hours,
    every_hours = excluded.every_hours, every_months = excluded.every_months, notes = excluded.notes
  RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Sign off a directive. Repeating ones roll forward to the next due date and hours.
CREATE OR REPLACE FUNCTION field.air_comply_ad(p_tenant uuid, p_ad uuid, p_date date, p_cost numeric, p_notes text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d field.aircraft_ads; a field.aircraft;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO d FROM field.aircraft_ads WHERE id = p_ad AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Directive not found'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Enter the date it was done'; END IF;
  SELECT * INTO a FROM field.aircraft WHERE id = d.aircraft_id;
  UPDATE field.aircraft_ads SET last_done_on = p_date, last_done_hours = a.total_hours,
    status = CASE WHEN every_hours IS NOT NULL OR every_months IS NOT NULL THEN 'recurring' ELSE 'complied' END,
    due_on = CASE WHEN every_months IS NOT NULL THEN (p_date + make_interval(months => every_months))::date END,
    due_hours = CASE WHEN every_hours IS NOT NULL THEN a.total_hours + every_hours END
  WHERE id = d.id RETURNING * INTO d;
  INSERT INTO field.aircraft_maint_log (tenant_id, aircraft_id, title, done_on, hours, cycles, cost, notes, created_by)
    VALUES (p_tenant, a.id, 'AD ' || d.ad_number || ': ' || d.title, p_date, a.total_hours, a.total_cycles, coalesce(p_cost, 0), nullif(btrim(p_notes), ''), auth.uid());
  RETURN to_jsonb(d);
END $$;

-- ============ Maintenance costs into the books ============
-- With a supplier: a bill to pay later. Without: a paid expense. Default account is the maintenance account chosen, else General Expenses.
CREATE OR REPLACE FUNCTION field.air_post_maint_cost(p_tenant uuid, p_log uuid, p_vendor uuid, p_account uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l field.aircraft_maint_log; reg text; label text; acct uuid; v_bill uuid; v_exp uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO l FROM field.aircraft_maint_log WHERE id = p_log AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Maintenance record not found'; END IF;
  IF l.expense_id IS NOT NULL OR l.bill_id IS NOT NULL THEN RAISE EXCEPTION 'This cost is already in the books'; END IF;
  IF coalesce(l.cost, 0) <= 0 THEN RAISE EXCEPTION 'Enter the cost first'; END IF;
  acct := coalesce(p_account, accounting.account_by_code(p_tenant, '6000'));
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = acct AND tenant_id = p_tenant AND type IN ('expense','asset')) THEN RAISE EXCEPTION 'Choose an expense account'; END IF;
  SELECT a.registration INTO reg FROM field.aircraft a
    WHERE a.id = coalesce(l.aircraft_id, (SELECT i.aircraft_id FROM field.aircraft_maint_items i WHERE i.id = l.item_id));
  label := left('Aircraft ' || coalesce(reg, '') || ': ' || coalesce(l.title, (SELECT i.title FROM field.aircraft_maint_items i WHERE i.id = l.item_id), 'maintenance') || ' on ' || l.done_on, 300);
  IF p_vendor IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
    INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, line_items, amount, notes)
      VALUES (p_tenant, p_vendor, NULL, l.done_on, jsonb_build_array(jsonb_build_object('description', label, 'account_id', acct, 'amount', l.cost)), l.cost, 'From aircraft maintenance')
      RETURNING id INTO v_bill;
  ELSE
    INSERT INTO accounting.expenses (tenant_id, amount, category, description, expense_date, account_id)
      VALUES (p_tenant, l.cost, 'Aircraft maintenance', label, l.done_on, acct) RETURNING id INTO v_exp;
  END IF;
  UPDATE field.aircraft_maint_log SET bill_id = v_bill, expense_id = v_exp WHERE id = l.id;
  RETURN jsonb_build_object('bill_id', v_bill, 'expense_id', v_exp, 'amount', l.cost);
END $$;

-- ============ Weight and balance, flight plan ============
CREATE OR REPLACE FUNCTION field.air_save_wb(p_tenant uuid, p_aircraft uuid, p_data jsonb, p_stations jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  UPDATE field.aircraft SET empty_weight_kg = nullif(p_data->>'empty_weight_kg', '')::numeric, empty_arm_m = nullif(p_data->>'empty_arm_m', '')::numeric,
    mtow_kg = nullif(p_data->>'mtow_kg', '')::numeric, cg_fwd_m = nullif(p_data->>'cg_fwd_m', '')::numeric, cg_aft_m = nullif(p_data->>'cg_aft_m', '')::numeric,
    fuel_arm_m = nullif(p_data->>'fuel_arm_m', '')::numeric, fuel_burn_kg_h = nullif(p_data->>'fuel_burn_kg_h', '')::numeric, cruise_kts = nullif(p_data->>'cruise_kts', '')::numeric
  WHERE id = p_aircraft AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  IF p_stations IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_stations) x WHERE coalesce(btrim(x->>'name'), '') = '' OR nullif(x->>'arm_m', '') IS NULL) THEN
      RAISE EXCEPTION 'Each loading station needs a name and an arm';
    END IF;
    DELETE FROM field.aircraft_stations WHERE aircraft_id = p_aircraft;
    INSERT INTO field.aircraft_stations (tenant_id, aircraft_id, name, arm_m, max_kg, position)
      SELECT p_tenant, p_aircraft, btrim(x->>'name'), (x->>'arm_m')::numeric, nullif(x->>'max_kg', '')::numeric, n
      FROM jsonb_array_elements(p_stations) WITH ORDINALITY y(x, n);
  END IF;
END $$;

-- p_loads: [{station_id, kg}]. Distance in nautical miles gives time and trip fuel from the aircraft's cruise speed and burn.
-- p_save true keeps the plan (optionally against a charter).
CREATE OR REPLACE FUNCTION field.air_plan_flight(p_tenant uuid, p_aircraft uuid, p_data jsonb, p_save boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a field.aircraft; w numeric; mom numeric; probs text[] := '{}'; ld jsonb; st field.aircraft_stations;
  dist numeric := nullif(p_data->>'distance_nm', '')::numeric; fuel numeric := coalesce(nullif(p_data->>'fuel_kg', '')::numeric, 0);
  hrs numeric; trip_fuel numeric; cg numeric; lw numeric; lcg numeric; saved uuid; ch uuid := nullif(p_data->>'charter_id', '')::uuid;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO a FROM field.aircraft WHERE id = p_aircraft AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  IF a.empty_weight_kg IS NULL OR a.empty_arm_m IS NULL THEN RAISE EXCEPTION 'Enter the aircraft''s empty weight and arm first'; END IF;
  w := a.empty_weight_kg; mom := a.empty_weight_kg * a.empty_arm_m;
  FOR ld IN SELECT x FROM jsonb_array_elements(coalesce(p_data->'loads', '[]')) x LOOP
    SELECT * INTO st FROM field.aircraft_stations WHERE id = nullif(ld->>'station_id', '')::uuid AND aircraft_id = a.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Loading station not found'; END IF;
    IF st.max_kg IS NOT NULL AND (ld->>'kg')::numeric > st.max_kg THEN probs := probs || format('%s is over its %s kg limit', st.name, st.max_kg); END IF;
    w := w + coalesce((ld->>'kg')::numeric, 0); mom := mom + coalesce((ld->>'kg')::numeric, 0) * st.arm_m;
  END LOOP;
  IF dist IS NOT NULL AND a.cruise_kts > 0 THEN hrs := round(dist / a.cruise_kts, 2); END IF;
  IF hrs IS NOT NULL AND a.fuel_burn_kg_h > 0 THEN trip_fuel := round(hrs * a.fuel_burn_kg_h, 1); END IF;
  IF trip_fuel IS NOT NULL AND fuel < trip_fuel THEN probs := probs || format('%s kg of fuel is less than the %s kg the trip needs', fuel, trip_fuel); END IF;
  IF fuel > 0 AND a.fuel_arm_m IS NULL THEN RAISE EXCEPTION 'Enter the fuel tank arm for this aircraft'; END IF;
  lw := w; lcg := CASE WHEN w > 0 THEN mom / w END;
  IF fuel > 0 THEN
    cg := round((mom + fuel * a.fuel_arm_m) / (w + fuel), 3);
    lw := w + fuel - coalesce(trip_fuel, 0);
    lcg := round((mom + (fuel - coalesce(trip_fuel, 0)) * a.fuel_arm_m) / lw, 3);
    w := w + fuel;
  ELSE
    cg := round(mom / w, 3);
  END IF;
  IF a.mtow_kg IS NOT NULL AND w > a.mtow_kg THEN probs := probs || format('take-off weight %s kg is over the maximum of %s kg', round(w, 1), a.mtow_kg); END IF;
  IF a.cg_fwd_m IS NOT NULL AND (cg < a.cg_fwd_m OR lcg < a.cg_fwd_m) THEN probs := probs || format('centre of gravity is ahead of the forward limit %s m', a.cg_fwd_m); END IF;
  IF a.cg_aft_m IS NOT NULL AND (cg > a.cg_aft_m OR lcg > a.cg_aft_m) THEN probs := probs || format('centre of gravity is behind the aft limit %s m', a.cg_aft_m); END IF;
  IF p_save THEN
    PERFORM field.require_editor(p_tenant);
    IF ch IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.charters WHERE id = ch AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Charter not found'; END IF;
    INSERT INTO field.flight_plans (tenant_id, aircraft_id, charter_id, from_place, to_place, distance_nm, est_hours, trip_fuel_kg, fuel_kg, loads,
        takeoff_kg, cg_m, landing_kg, landing_cg_m, within_limits, problems, created_by)
      VALUES (p_tenant, a.id, ch, nullif(btrim(p_data->>'from_place'), ''), nullif(btrim(p_data->>'to_place'), ''), dist, hrs, trip_fuel, fuel,
        coalesce(p_data->'loads', '[]'), round(w, 1), cg, round(lw, 1), round(lcg, 3), array_length(probs, 1) IS NULL, nullif(array_to_string(probs, '; '), ''), auth.uid())
      RETURNING id INTO saved;
  END IF;
  RETURN jsonb_build_object('id', saved, 'takeoff_kg', round(w, 1), 'cg_m', cg, 'landing_kg', round(lw, 1), 'landing_cg_m', round(lcg, 3),
    'est_hours', hrs, 'trip_fuel_kg', trip_fuel, 'within_limits', array_length(probs, 1) IS NULL, 'problems', to_jsonb(probs));
END $$;

-- ============ Passengers, e-tickets, GDS and BSP imports ============
CREATE OR REPLACE FUNCTION field.air_add_passenger(p_tenant uuid, p_charter uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.charters; saved uuid; seats int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.charters WHERE id = p_charter AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Charter not found'; END IF;
  IF c.status IN ('invoiced','cancelled') THEN RAISE EXCEPTION 'This charter is closed'; END IF;
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the passenger''s name'; END IF;
  SELECT a.seats INTO seats FROM field.aircraft a WHERE a.id = c.aircraft_id;
  IF seats IS NOT NULL AND (SELECT count(*) FROM field.air_passengers WHERE charter_id = c.id AND status <> 'cancelled') >= seats THEN
    RAISE EXCEPTION 'All % seats are taken', seats;
  END IF;
  INSERT INTO field.air_passengers (tenant_id, charter_id, name, seat, weight_kg, bag_kg, fare, pnr, source)
    VALUES (p_tenant, c.id, btrim(p_data->>'name'), nullif(btrim(p_data->>'seat'), ''), nullif(p_data->>'weight_kg', '')::numeric, nullif(p_data->>'bag_kg', '')::numeric,
      coalesce(nullif(p_data->>'fare', '')::numeric, 0), nullif(upper(btrim(p_data->>'pnr')), ''), coalesce(nullif(p_data->>'source', ''), 'manual'))
    RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Internal e-ticket number: company prefix + charter number + running number. Not an IATA ticket.
CREATE OR REPLACE FUNCTION field.air_issue_ticket(p_tenant uuid, p_passenger uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p field.air_passengers; c field.charters; num text;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO p FROM field.air_passengers WHERE id = p_passenger AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Passenger not found'; END IF;
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is cancelled'; END IF;
  IF p.ticket_number IS NOT NULL THEN RETURN p.ticket_number; END IF;
  SELECT * INTO c FROM field.charters WHERE id = p.charter_id;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':air_ticket', 0));
  num := 'ET' || lpad(c.number::text, 5, '0') || '-' || lpad(((SELECT count(*) FROM field.air_passengers WHERE charter_id = c.id AND ticket_number IS NOT NULL) + 1)::text, 3, '0');
  UPDATE field.air_passengers SET ticket_number = num, status = 'ticketed' WHERE id = p.id;
  RETURN num;
END $$;

-- Bookings exported from a reservation system: [{charter_number, name, seat, fare, pnr, ticket_number}]
CREATE OR REPLACE FUNCTION field.air_import_bookings(p_tenant uuid, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; c uuid; n int := 0; bad jsonb := '[]'; pid uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    SELECT id INTO c FROM field.charters WHERE tenant_id = p_tenant AND number = nullif(regexp_replace(coalesce(r->>'charter_number', ''), '\D', '', 'g'), '')::int;
    IF c IS NULL THEN bad := bad || jsonb_build_object('row', r, 'reason', 'No charter with that number'); CONTINUE; END IF;
    IF nullif(r->>'pnr', '') IS NOT NULL AND EXISTS (SELECT 1 FROM field.air_passengers WHERE charter_id = c AND pnr = upper(btrim(r->>'pnr')) AND lower(name) = lower(btrim(r->>'name'))) THEN
      CONTINUE;
    END IF;
    BEGIN
      pid := field.air_add_passenger(p_tenant, c, r || jsonb_build_object('source', 'import'));
      IF nullif(btrim(r->>'ticket_number'), '') IS NOT NULL THEN
        UPDATE field.air_passengers SET ticket_number = btrim(r->>'ticket_number'), status = 'ticketed' WHERE id = pid;
      END IF;
      n := n + 1;
    EXCEPTION WHEN raise_exception OR unique_violation THEN bad := bad || jsonb_build_object('row', r, 'reason', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('imported', n, 'problems', bad);
END $$;

-- BSP billing statement rows: [{ticket_number, fare, tax, commission, net}] for one period. Matched to tickets on file.
CREATE OR REPLACE FUNCTION field.air_import_bsp(p_tenant uuid, p_period text, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; n int := 0;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF coalesce(btrim(p_period), '') = '' THEN RAISE EXCEPTION 'Enter the billing period, like 2026-11-1'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    IF coalesce(btrim(r->>'ticket_number'), '') = '' THEN CONTINUE; END IF;
    INSERT INTO field.air_bsp_lines (tenant_id, period, ticket_number, fare, tax, commission, net, passenger_id)
      VALUES (p_tenant, btrim(p_period), btrim(r->>'ticket_number'), coalesce(nullif(r->>'fare', '')::numeric, 0), coalesce(nullif(r->>'tax', '')::numeric, 0),
        coalesce(nullif(r->>'commission', '')::numeric, 0), coalesce(nullif(r->>'net', '')::numeric, 0),
        (SELECT id FROM field.air_passengers WHERE tenant_id = p_tenant AND ticket_number = btrim(r->>'ticket_number')))
    ON CONFLICT (tenant_id, period, ticket_number) DO UPDATE SET fare = excluded.fare, tax = excluded.tax, commission = excluded.commission,
      net = excluded.net, passenger_id = excluded.passenger_id;
    n := n + 1;
  END LOOP;
  RETURN field.air_bsp_check(p_tenant, p_period) || jsonb_build_object('imported', n);
END $$;

CREATE OR REPLACE FUNCTION field.air_bsp_check(p_tenant uuid, p_period text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object('period', p_period,
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('ticket_number', b.ticket_number, 'fare', b.fare, 'tax', b.tax, 'commission', b.commission, 'net', b.net,
        'our_fare', p.fare, 'passenger', p.name,
        'result', CASE WHEN p.id IS NULL THEN 'Not in our tickets' WHEN p.fare <> b.fare THEN 'Fare differs' ELSE 'Matches' END) ORDER BY b.ticket_number)
      FROM field.air_bsp_lines b LEFT JOIN field.air_passengers p ON p.id = b.passenger_id WHERE b.tenant_id = p_tenant AND b.period = p_period), '[]'),
    'total_net', (SELECT coalesce(sum(net), 0) FROM field.air_bsp_lines WHERE tenant_id = p_tenant AND period = p_period));
END $$;

-- ============ Screen data ============
CREATE OR REPLACE FUNCTION field.air_tools(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_set field.air_settings; v_role text;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT * INTO v_set FROM field.air_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner','admin'),
    'regulator', v_set.regulator, 'presets', field.air_ftl_presets(),
    'limits', to_jsonb(v_set),
    'aircraft', coalesce((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('value', a.id, 'label', a.registration,
        'stations', coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.position) FROM field.aircraft_stations s WHERE s.aircraft_id = a.id), '[]')) ORDER BY a.registration)
      FROM field.aircraft a WHERE a.tenant_id = p_tenant AND a.status <> 'retired'), '[]'),
    'charters', coalesce((SELECT jsonb_agg(jsonb_build_object('value', c.id, 'label', '#' || c.number || ' ' || c.route || ' ' || c.depart_on, 'number', c.number) ORDER BY c.depart_on DESC)
      FROM field.charters c WHERE c.tenant_id = p_tenant AND c.status IN ('quote','booked','flown')), '[]'),
    'parts', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('value', p.id, 'label', p.part_no || ' ' || p.description || ' (' || p.qty || ' in stock)',
        'low', p.min_qty IS NOT NULL AND p.qty <= p.min_qty) ORDER BY p.part_no) FROM field.aircraft_parts p WHERE p.tenant_id = p_tenant), '[]'),
    'components', coalesce((SELECT jsonb_agg(x ORDER BY x.remaining_pct NULLS LAST) FROM (
      SELECT c.id, a.registration, c.part_no, c.serial_no, c.description, c.position, c.installed_on,
        c.hours_at_install + (a.total_hours - c.installed_at_hours) AS hours_since_new,
        c.cycles_at_install + (a.total_cycles - c.installed_at_cycles) AS cycles_since_new,
        c.life_hours - (c.hours_at_install + (a.total_hours - c.installed_at_hours)) AS hours_left,
        c.life_cycles - (c.cycles_at_install + (a.total_cycles - c.installed_at_cycles)) AS cycles_left,
        CASE WHEN c.life_months IS NOT NULL THEN (c.installed_on + make_interval(months => c.life_months))::date END AS expires_on,
        least(
          CASE WHEN c.life_hours > 0 THEN round(100 * (c.life_hours - (c.hours_at_install + (a.total_hours - c.installed_at_hours))) / c.life_hours) END,
          CASE WHEN c.life_cycles > 0 THEN round(100.0 * (c.life_cycles - (c.cycles_at_install + (a.total_cycles - c.installed_at_cycles))) / c.life_cycles) END) AS remaining_pct
      FROM field.aircraft_components c JOIN field.aircraft a ON a.id = c.aircraft_id WHERE c.tenant_id = p_tenant AND c.removed_on IS NULL) x), '[]'),
    'ads', coalesce((SELECT jsonb_agg(to_jsonb(d) || jsonb_build_object('registration', a.registration,
        'overdue', d.status IN ('open','recurring') AND ((d.due_on IS NOT NULL AND d.due_on < current_date) OR (d.due_hours IS NOT NULL AND a.total_hours >= d.due_hours)),
        'hours_left', d.due_hours - a.total_hours) ORDER BY d.due_on NULLS LAST)
      FROM field.aircraft_ads d JOIN field.aircraft a ON a.id = d.aircraft_id WHERE d.tenant_id = p_tenant AND d.status <> 'not_applicable'), '[]'),
    'maint_costs', coalesce((SELECT jsonb_agg(x ORDER BY x.done_on DESC) FROM (
      SELECT l.id, l.done_on, l.cost, coalesce(l.title, i.title) AS title, a.registration, l.bill_id IS NOT NULL OR l.expense_id IS NOT NULL AS in_books
      FROM field.aircraft_maint_log l LEFT JOIN field.aircraft_maint_items i ON i.id = l.item_id
      LEFT JOIN field.aircraft a ON a.id = coalesce(l.aircraft_id, i.aircraft_id)
      WHERE l.tenant_id = p_tenant AND coalesce(l.cost, 0) > 0 ORDER BY l.done_on DESC LIMIT 100) x), '[]'),
    'plans', coalesce((SELECT jsonb_agg(to_jsonb(f) || jsonb_build_object('registration', a.registration) ORDER BY f.created_at DESC)
      FROM (SELECT * FROM field.flight_plans WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) f JOIN field.aircraft a ON a.id = f.aircraft_id), '[]'),
    'passengers', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('charter', '#' || c.number || ' ' || c.route) ORDER BY c.depart_on DESC, p.name)
      FROM field.air_passengers p JOIN field.charters c ON c.id = p.charter_id WHERE p.tenant_id = p_tenant AND c.depart_on >= current_date - 60), '[]'),
    'bsp_periods', coalesce((SELECT jsonb_agg(DISTINCT period) FROM field.air_bsp_lines WHERE tenant_id = p_tenant), '[]'),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', name) ORDER BY name) FROM accounting.vendors WHERE tenant_id = p_tenant AND is_active), '[]'),
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', code || ' ' || name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'expense' AND is_active), '[]'));
END $$;

REVOKE ALL ON FUNCTION field.air_ftl_presets() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION field.air_ftl_presets() TO authenticated;
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.air_apply_ftl_preset(uuid,text)','field.log_crew_duty(uuid,jsonb)','field.air_save_part(uuid,jsonb)',
    'field.air_install_component(uuid,uuid,jsonb)','field.air_save_ad(uuid,uuid,jsonb)','field.air_comply_ad(uuid,uuid,date,numeric,text)',
    'field.air_post_maint_cost(uuid,uuid,uuid,uuid)','field.air_save_wb(uuid,uuid,jsonb,jsonb)','field.air_plan_flight(uuid,uuid,jsonb,boolean)',
    'field.air_add_passenger(uuid,uuid,jsonb)','field.air_issue_ticket(uuid,uuid)','field.air_import_bookings(uuid,jsonb)',
    'field.air_import_bsp(uuid,text,jsonb)','field.air_bsp_check(uuid,text)','field.air_tools(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
