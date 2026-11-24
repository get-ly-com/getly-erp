-- 191b: Logistics fleets (fuel, trips, driver hours, tyres/parts, profit per vehicle)
-- and small air charter operators (aircraft, flight log, maintenance by hours/cycles/date,
-- charter quotes and bookings with invoicing, crew duty hours).
-- Builds on field.vehicles / field.vehicle_services / field.technicians (service schedules by km and date already live there).
-- Limits for driver and crew hours are settings the company enters; nothing here is a legal rule.

-- ============ FLEET ============
CREATE TABLE IF NOT EXISTS field.fleet_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  max_drive_hours_day NUMERIC(5,2),
  max_drive_hours_week NUMERIC(6,2),
  max_continuous_hours NUMERIC(5,2),
  min_rest_hours NUMERIC(5,2),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.fuel_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id UUID NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  fill_date DATE NOT NULL,
  odometer_km INTEGER NOT NULL CHECK (odometer_km >= 0),
  litres NUMERIC(10,2) NOT NULL CHECK (litres > 0),
  cost NUMERIC(14,2) NOT NULL CHECK (cost >= 0),
  full_tank BOOLEAN NOT NULL DEFAULT true,
  station TEXT,
  expense_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS fuel_logs_vehicle_idx ON field.fuel_logs (tenant_id, vehicle_id, odometer_km);

CREATE TABLE IF NOT EXISTS field.trips (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id UUID NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  driver_id UUID REFERENCES field.technicians(id) ON DELETE SET NULL,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  trip_date DATE NOT NULL,
  origin TEXT, destination TEXT, cargo TEXT,
  start_km INTEGER, end_km INTEGER,
  revenue NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (revenue >= 0),
  toll_cost NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (toll_cost >= 0),
  driver_cost NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (driver_cost >= 0),
  other_cost NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (other_cost >= 0),
  status TEXT NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','done','invoiced','cancelled')),
  invoice_id UUID,
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (end_km IS NULL OR start_km IS NULL OR end_km >= start_km)
);
CREATE INDEX IF NOT EXISTS trips_tenant_idx ON field.trips (tenant_id, trip_date DESC);

CREATE TABLE IF NOT EXISTS field.driver_shifts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  driver_id UUID NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  vehicle_id UUID REFERENCES field.vehicles(id) ON DELETE SET NULL,
  started_at TIMESTAMPTZ NOT NULL,
  ended_at TIMESTAMPTZ NOT NULL,
  drive_hours NUMERIC(5,2) NOT NULL CHECK (drive_hours >= 0),
  longest_stint_hours NUMERIC(5,2),
  over_limit TEXT,
  override_reason TEXT,
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ended_at > started_at)
);
CREATE INDEX IF NOT EXISTS driver_shifts_idx ON field.driver_shifts (tenant_id, driver_id, started_at DESC);

CREATE TABLE IF NOT EXISTS field.vehicle_parts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id UUID NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  part_kind TEXT NOT NULL DEFAULT 'tyre' CHECK (part_kind IN ('tyre','battery','brakes','filter','other')),
  position TEXT, brand TEXT, serial TEXT,
  fitted_on DATE NOT NULL, fitted_km INTEGER,
  removed_on DATE, removed_km INTEGER, removed_reason TEXT,
  cost NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vehicle_parts_idx ON field.vehicle_parts (tenant_id, vehicle_id);

-- Fuel cost per km for one vehicle across a date range: fuel bought between the first and last fill, over the km driven between them
CREATE OR REPLACE FUNCTION field.fleet_cost_per_km(p_tenant UUID, p_vehicle UUID, p_from DATE, p_to DATE)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH f AS (SELECT odometer_km, cost, row_number() OVER (ORDER BY odometer_km, fill_date) rn FROM field.fuel_logs
             WHERE tenant_id = p_tenant AND vehicle_id = p_vehicle AND fill_date BETWEEN p_from AND p_to)
  SELECT CASE WHEN max(odometer_km) > min(odometer_km)
    THEN round(sum(cost) FILTER (WHERE rn > 1) / (max(odometer_km) - min(odometer_km)), 4) END FROM f;
$$;

CREATE OR REPLACE FUNCTION field.fleet_overview(p_tenant UUID, p_from DATE DEFAULT NULL, p_to DATE DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_from DATE := coalesce(p_from, current_date - 90); v_to DATE := coalesce(p_to, current_date); s field.fleet_settings;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO s FROM field.fleet_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'from', v_from, 'to', v_to,
    'settings', json_build_object('max_drive_hours_day', s.max_drive_hours_day, 'max_drive_hours_week', s.max_drive_hours_week,
       'max_continuous_hours', s.max_continuous_hours, 'min_rest_hours', s.min_rest_hours),
    'vehicles', coalesce((SELECT json_agg(json_build_object('id', id, 'registration', registration, 'make_model', make_model, 'odometer_km', odometer_km, 'status', status) ORDER BY registration)
       FROM field.vehicles WHERE tenant_id = p_tenant), '[]'),
    'drivers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', display_name) ORDER BY display_name) FROM field.technicians WHERE tenant_id = p_tenant AND active), '[]'),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'),
    'fuel', coalesce((SELECT json_agg(x ORDER BY x.fill_date DESC, x.odometer_km DESC) FROM (
       SELECT f.id, f.vehicle_id, v.registration, f.fill_date, f.odometer_km, f.litres, f.cost, f.full_tank, f.station, f.expense_id IS NOT NULL in_books,
         f.odometer_km - lag(f.odometer_km) OVER w km_since,
         CASE WHEN f.odometer_km > lag(f.odometer_km) OVER w THEN round(f.cost / (f.odometer_km - lag(f.odometer_km) OVER w), 4) END cost_per_km,
         CASE WHEN f.odometer_km > lag(f.odometer_km) OVER w THEN round(f.litres * 100 / (f.odometer_km - lag(f.odometer_km) OVER w), 2) END litres_per_100km
       FROM field.fuel_logs f JOIN field.vehicles v ON v.id = f.vehicle_id
       WHERE f.tenant_id = p_tenant
       WINDOW w AS (PARTITION BY f.vehicle_id ORDER BY f.odometer_km, f.fill_date)
       ORDER BY f.fill_date DESC LIMIT 200) x), '[]'),
    'trips', coalesce((SELECT json_agg(x ORDER BY x.trip_date DESC) FROM (
       SELECT t.*, v.registration, d.display_name driver, c.name customer,
         CASE WHEN t.end_km IS NOT NULL AND t.start_km IS NOT NULL THEN t.end_km - t.start_km END km,
         round(coalesce((t.end_km - t.start_km) * field.fleet_cost_per_km(p_tenant, t.vehicle_id, t.trip_date - 180, t.trip_date + 30), 0), 2) fuel_est
       FROM field.trips t JOIN field.vehicles v ON v.id = t.vehicle_id
       LEFT JOIN field.technicians d ON d.id = t.driver_id LEFT JOIN accounting.customers c ON c.id = t.customer_id
       WHERE t.tenant_id = p_tenant AND t.trip_date BETWEEN v_from AND v_to ORDER BY t.trip_date DESC LIMIT 300) x), '[]'),
    'shifts', coalesce((SELECT json_agg(x ORDER BY x.started_at DESC) FROM (
       SELECT sh.id, sh.driver_id, d.display_name driver, v.registration, sh.started_at, sh.ended_at, sh.drive_hours, sh.longest_stint_hours,
         sh.over_limit, sh.override_reason, sh.notes,
         round(extract(epoch FROM sh.started_at - lag(sh.ended_at) OVER (PARTITION BY sh.driver_id ORDER BY sh.started_at)) / 3600, 2) rest_before_hours
       FROM field.driver_shifts sh JOIN field.technicians d ON d.id = sh.driver_id LEFT JOIN field.vehicles v ON v.id = sh.vehicle_id
       WHERE sh.tenant_id = p_tenant AND sh.started_at >= v_from - 7 ORDER BY sh.started_at DESC LIMIT 300) x), '[]'),
    'driver_hours', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
       SELECT d.id, d.display_name name,
         coalesce(sum(sh.drive_hours) FILTER (WHERE sh.started_at >= current_date), 0) today,
         coalesce(sum(sh.drive_hours) FILTER (WHERE sh.started_at >= current_date - 6), 0) last_7_days,
         max(sh.ended_at) last_shift_end
       FROM field.technicians d LEFT JOIN field.driver_shifts sh ON sh.driver_id = d.id AND sh.started_at >= current_date - 6
       WHERE d.tenant_id = p_tenant AND d.active GROUP BY d.id, d.display_name) x), '[]'),
    'parts', coalesce((SELECT json_agg(x ORDER BY x.registration, x.removed_on NULLS FIRST, x.fitted_on DESC) FROM (
       SELECT p.*, v.registration, v.odometer_km current_km,
         coalesce(p.removed_km, v.odometer_km) - p.fitted_km km_run
       FROM field.vehicle_parts p JOIN field.vehicles v ON v.id = p.vehicle_id WHERE p.tenant_id = p_tenant) x), '[]'),
    'profit', field.vehicle_profit(p_tenant, v_from, v_to)
  );
END $$;

-- Profit per vehicle: trip revenue less trip costs, fuel bought, workshop work and parts fitted in the period
CREATE OR REPLACE FUNCTION field.vehicle_profit(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(x ORDER BY x.profit DESC) FROM (
    SELECT v.id, v.registration, v.make_model, r.trips, r.km, r.revenue, r.trip_costs, f.fuel, f.litres, m.maintenance, pa.parts,
      r.revenue - r.trip_costs - f.fuel - m.maintenance - pa.parts profit,
      CASE WHEN r.km > 0 THEN round((r.trip_costs + f.fuel + m.maintenance + pa.parts) / r.km, 4) END cost_per_km,
      field.fleet_cost_per_km(p_tenant, v.id, p_from, p_to) fuel_per_km
    FROM field.vehicles v
    CROSS JOIN LATERAL (SELECT count(*) trips, coalesce(sum(end_km - start_km), 0) km, coalesce(sum(revenue), 0) revenue,
        coalesce(sum(toll_cost + driver_cost + other_cost), 0) trip_costs
      FROM field.trips t WHERE t.vehicle_id = v.id AND t.status <> 'cancelled' AND t.trip_date BETWEEN p_from AND p_to) r
    CROSS JOIN LATERAL (SELECT coalesce(sum(cost), 0) fuel, coalesce(sum(litres), 0) litres FROM field.fuel_logs WHERE vehicle_id = v.id AND fill_date BETWEEN p_from AND p_to) f
    CROSS JOIN LATERAL (SELECT coalesce(sum(cost), 0) maintenance FROM field.vehicle_services WHERE vehicle_id = v.id AND service_date BETWEEN p_from AND p_to) m
    CROSS JOIN LATERAL (SELECT coalesce(sum(cost), 0) parts FROM field.vehicle_parts WHERE vehicle_id = v.id AND fitted_on BETWEEN p_from AND p_to) pa
    WHERE v.tenant_id = p_tenant) x), '[]');
END $$;

CREATE OR REPLACE FUNCTION field.save_fleet_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  INSERT INTO field.fleet_settings (tenant_id, max_drive_hours_day, max_drive_hours_week, max_continuous_hours, min_rest_hours, updated_at)
  VALUES (p_tenant, nullif(p_data->>'max_drive_hours_day', '')::numeric, nullif(p_data->>'max_drive_hours_week', '')::numeric,
          nullif(p_data->>'max_continuous_hours', '')::numeric, nullif(p_data->>'min_rest_hours', '')::numeric, now())
  ON CONFLICT (tenant_id) DO UPDATE SET max_drive_hours_day = excluded.max_drive_hours_day, max_drive_hours_week = excluded.max_drive_hours_week,
    max_continuous_hours = excluded.max_continuous_hours, min_rest_hours = excluded.min_rest_hours, updated_at = now();
END $$;

-- Log a fill-up. If asked, also records it as a paid expense in the books (Fuel, paid from cash/bank 1000)
CREATE OR REPLACE FUNCTION field.log_fuel(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.vehicles; saved UUID; v_exp UUID; v_km INT := nullif(p_data->>'odometer_km', '')::int;
  v_date DATE := coalesce(nullif(p_data->>'fill_date', '')::date, current_date); v_cost NUMERIC := coalesce(nullif(p_data->>'cost', '')::numeric, 0);
  v_litres NUMERIC := nullif(p_data->>'litres', '')::numeric; v_prev INT;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.vehicles WHERE id = nullif(p_data->>'vehicle_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a vehicle'; END IF;
  IF v_km IS NULL THEN RAISE EXCEPTION 'Enter the odometer reading'; END IF;
  IF coalesce(v_litres, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many litres went in'; END IF;
  IF v_cost < 0 THEN RAISE EXCEPTION 'The cost cannot be negative'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  SELECT max(odometer_km) INTO v_prev FROM field.fuel_logs WHERE vehicle_id = v.id AND fill_date <= v_date;
  IF v_prev IS NOT NULL AND v_km < v_prev THEN RAISE EXCEPTION 'The odometer reading is lower than the last fill-up (% km)', v_prev; END IF;
  IF coalesce((p_data->>'post_to_books')::boolean, false) AND v_cost > 0 THEN
    PERFORM accounting.require_member(p_tenant);
    INSERT INTO accounting.expenses (tenant_id, amount, category, description, expense_date)
      VALUES (p_tenant, v_cost, 'Fuel', left('Fuel for ' || v.registration || coalesce(', ' || nullif(btrim(p_data->>'station'), ''), ''), 500), v_date)
      RETURNING id INTO v_exp;
  END IF;
  INSERT INTO field.fuel_logs (tenant_id, vehicle_id, fill_date, odometer_km, litres, cost, full_tank, station, expense_id, created_by)
    VALUES (p_tenant, v.id, v_date, v_km, v_litres, v_cost, coalesce((p_data->>'full_tank')::boolean, true), nullif(btrim(p_data->>'station'), ''), v_exp, auth.uid())
    RETURNING id INTO saved;
  UPDATE field.vehicles SET odometer_km = greatest(odometer_km, v_km) WHERE id = v.id;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.save_trip(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_vehicle UUID := nullif(p_data->>'vehicle_id', '')::uuid; v_driver UUID := nullif(p_data->>'driver_id', '')::uuid;
  v_cust UUID := nullif(p_data->>'customer_id', '')::uuid; v_start INT := nullif(p_data->>'start_km', '')::int; v_end INT := nullif(p_data->>'end_km', '')::int;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'planned'); old field.trips;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = v_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a vehicle'; END IF;
  IF v_driver IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_driver AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Driver not found'; END IF;
  IF v_cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF v_status NOT IN ('planned','done','cancelled') THEN RAISE EXCEPTION 'Choose planned, done or cancelled'; END IF;
  IF v_start IS NOT NULL AND v_end IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end km must be more than the start km'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO old FROM field.trips WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
    IF old.status = 'invoiced' THEN RAISE EXCEPTION 'This trip is already invoiced. Change the invoice instead.'; END IF;
    UPDATE field.trips SET vehicle_id = v_vehicle, driver_id = v_driver, customer_id = v_cust,
      trip_date = coalesce(nullif(p_data->>'trip_date', '')::date, trip_date), origin = nullif(btrim(p_data->>'origin'), ''),
      destination = nullif(btrim(p_data->>'destination'), ''), cargo = nullif(btrim(p_data->>'cargo'), ''), start_km = v_start, end_km = v_end,
      revenue = coalesce(nullif(p_data->>'revenue', '')::numeric, 0), toll_cost = coalesce(nullif(p_data->>'toll_cost', '')::numeric, 0),
      driver_cost = coalesce(nullif(p_data->>'driver_cost', '')::numeric, 0), other_cost = coalesce(nullif(p_data->>'other_cost', '')::numeric, 0),
      status = v_status, notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id RETURNING id INTO saved;
  ELSE
    INSERT INTO field.trips (tenant_id, vehicle_id, driver_id, customer_id, trip_date, origin, destination, cargo, start_km, end_km,
      revenue, toll_cost, driver_cost, other_cost, status, notes, created_by)
    VALUES (p_tenant, v_vehicle, v_driver, v_cust, coalesce(nullif(p_data->>'trip_date', '')::date, current_date), nullif(btrim(p_data->>'origin'), ''),
      nullif(btrim(p_data->>'destination'), ''), nullif(btrim(p_data->>'cargo'), ''), v_start, v_end,
      coalesce(nullif(p_data->>'revenue', '')::numeric, 0), coalesce(nullif(p_data->>'toll_cost', '')::numeric, 0),
      coalesce(nullif(p_data->>'driver_cost', '')::numeric, 0), coalesce(nullif(p_data->>'other_cost', '')::numeric, 0), v_status,
      nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  END IF;
  IF v_end IS NOT NULL THEN UPDATE field.vehicles SET odometer_km = greatest(odometer_km, v_end) WHERE id = v_vehicle; END IF;
  RETURN saved;
END $$;

-- Bill a finished trip to its customer. Needs an explicit confirmation.
CREATE OR REPLACE FUNCTION field.invoice_trip(p_tenant UUID, p_id UUID, p_confirm BOOLEAN)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t field.trips; v_reg TEXT; inv UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO t FROM field.trips WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status = 'invoiced' THEN RAISE EXCEPTION 'This trip is already invoiced'; END IF;
  IF t.status <> 'done' THEN RAISE EXCEPTION 'Mark the trip as done before invoicing it'; END IF;
  IF t.customer_id IS NULL THEN RAISE EXCEPTION 'Choose who the trip was for first'; END IF;
  IF t.revenue <= 0 THEN RAISE EXCEPTION 'Enter the trip price first'; END IF;
  SELECT registration INTO v_reg FROM field.vehicles WHERE id = t.vehicle_id;
  inv := accounting.issue_invoice_from_lines(p_tenant, t.customer_id, current_date, current_date + 30, NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left('Transport ' || coalesce(t.origin, '') || ' to ' || coalesce(t.destination, '') ||
      ' on ' || to_char(t.trip_date, 'DD Mon YYYY') || coalesce(', ' || t.cargo, '') || ' (' || v_reg || ')', 300), 'quantity', 1, 'unit_price', t.revenue)),
    'Trip ' || to_char(t.trip_date, 'DD Mon YYYY'), true);
  UPDATE field.trips SET status = 'invoiced', invoice_id = inv WHERE id = t.id;
  RETURN inv;
END $$;

-- Log a driver shift and check it against the company's own limits. Going over needs a reason.
CREATE OR REPLACE FUNCTION field.log_driver_shift(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.fleet_settings; v_driver UUID := nullif(p_data->>'driver_id', '')::uuid; v_vehicle UUID := nullif(p_data->>'vehicle_id', '')::uuid;
  v_start TIMESTAMPTZ := nullif(p_data->>'started_at', '')::timestamptz; v_end TIMESTAMPTZ := nullif(p_data->>'ended_at', '')::timestamptz;
  v_drive NUMERIC := nullif(p_data->>'drive_hours', '')::numeric; v_stint NUMERIC := nullif(p_data->>'longest_stint_hours', '')::numeric;
  v_reason TEXT := nullif(btrim(p_data->>'override_reason'), ''); warn TEXT[] := '{}'; v_day NUMERIC; v_week NUMERIC; v_prev TIMESTAMPTZ; saved UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_driver AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a driver'; END IF;
  IF v_vehicle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = v_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF v_start IS NULL OR v_end IS NULL OR v_end <= v_start THEN RAISE EXCEPTION 'Enter when the shift started and ended'; END IF;
  IF v_drive IS NULL THEN v_drive := round(extract(epoch FROM v_end - v_start) / 3600, 2); END IF;
  IF v_drive < 0 OR v_drive > extract(epoch FROM v_end - v_start) / 3600 + 0.01 THEN RAISE EXCEPTION 'Driving hours cannot be more than the shift length'; END IF;
  IF EXISTS (SELECT 1 FROM field.driver_shifts WHERE driver_id = v_driver AND tstzrange(started_at, ended_at) && tstzrange(v_start, v_end)) THEN
    RAISE EXCEPTION 'This driver already has a shift in that time'; END IF;
  SELECT * INTO s FROM field.fleet_settings WHERE tenant_id = p_tenant;
  SELECT coalesce(sum(drive_hours), 0) + v_drive INTO v_day FROM field.driver_shifts WHERE driver_id = v_driver AND started_at::date = v_start::date;
  SELECT coalesce(sum(drive_hours), 0) + v_drive INTO v_week FROM field.driver_shifts WHERE driver_id = v_driver AND started_at > v_start - interval '7 days' AND started_at <= v_start;
  SELECT max(ended_at) INTO v_prev FROM field.driver_shifts WHERE driver_id = v_driver AND ended_at <= v_start;
  IF s.max_drive_hours_day IS NOT NULL AND v_day > s.max_drive_hours_day THEN warn := warn || format('%s driving hours that day, your limit is %s', v_day, s.max_drive_hours_day); END IF;
  IF s.max_drive_hours_week IS NOT NULL AND v_week > s.max_drive_hours_week THEN warn := warn || format('%s driving hours in 7 days, your limit is %s', v_week, s.max_drive_hours_week); END IF;
  IF s.max_continuous_hours IS NOT NULL AND v_stint IS NOT NULL AND v_stint > s.max_continuous_hours THEN warn := warn || format('%s hours without a break, your limit is %s', v_stint, s.max_continuous_hours); END IF;
  IF s.min_rest_hours IS NOT NULL AND v_prev IS NOT NULL AND extract(epoch FROM v_start - v_prev) / 3600 < s.min_rest_hours THEN
    warn := warn || format('only %s hours rest since the last shift, your minimum is %s', round(extract(epoch FROM v_start - v_prev) / 3600, 1), s.min_rest_hours); END IF;
  IF array_length(warn, 1) > 0 AND v_reason IS NULL THEN
    RAISE EXCEPTION 'Over your limits: %. Add a reason to save it anyway.', array_to_string(warn, '; ');
  END IF;
  INSERT INTO field.driver_shifts (tenant_id, driver_id, vehicle_id, started_at, ended_at, drive_hours, longest_stint_hours, over_limit, override_reason, notes, created_by)
    VALUES (p_tenant, v_driver, v_vehicle, v_start, v_end, v_drive, v_stint, nullif(array_to_string(warn, '; '), ''),
      CASE WHEN array_length(warn, 1) > 0 THEN v_reason END, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  RETURN json_build_object('id', saved, 'warnings', to_json(warn));
END $$;

CREATE OR REPLACE FUNCTION field.save_vehicle_part(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_vehicle UUID := nullif(p_data->>'vehicle_id', '')::uuid; v_rem_km INT := nullif(p_data->>'removed_km', '')::int;
  v_fit_km INT := nullif(p_data->>'fitted_km', '')::int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = v_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a vehicle'; END IF;
  IF v_rem_km IS NOT NULL AND v_fit_km IS NOT NULL AND v_rem_km < v_fit_km THEN RAISE EXCEPTION 'Removed km must be after fitted km'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.vehicle_parts (tenant_id, vehicle_id, part_kind, position, brand, serial, fitted_on, fitted_km, removed_on, removed_km, removed_reason, cost, created_by)
    VALUES (p_tenant, v_vehicle, coalesce(nullif(p_data->>'part_kind', ''), 'tyre'), nullif(btrim(p_data->>'position'), ''), nullif(btrim(p_data->>'brand'), ''),
      nullif(btrim(p_data->>'serial'), ''), coalesce(nullif(p_data->>'fitted_on', '')::date, current_date), v_fit_km,
      nullif(p_data->>'removed_on', '')::date, v_rem_km, nullif(btrim(p_data->>'removed_reason'), ''), coalesce(nullif(p_data->>'cost', '')::numeric, 0), auth.uid())
    RETURNING id INTO saved;
  ELSE
    UPDATE field.vehicle_parts SET vehicle_id = v_vehicle, part_kind = coalesce(nullif(p_data->>'part_kind', ''), part_kind), position = nullif(btrim(p_data->>'position'), ''),
      brand = nullif(btrim(p_data->>'brand'), ''), serial = nullif(btrim(p_data->>'serial'), ''), fitted_on = coalesce(nullif(p_data->>'fitted_on', '')::date, fitted_on),
      fitted_km = v_fit_km, removed_on = nullif(p_data->>'removed_on', '')::date, removed_km = v_rem_km, removed_reason = nullif(btrim(p_data->>'removed_reason'), ''),
      cost = coalesce(nullif(p_data->>'cost', '')::numeric, 0)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Part not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- ============ AIR CHARTER ============
CREATE TABLE IF NOT EXISTS field.air_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  max_duty_hours_day NUMERIC(5,2),
  max_flight_hours_28d NUMERIC(6,2),
  max_flight_hours_year NUMERIC(7,2),
  min_rest_hours NUMERIC(5,2),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.aircraft (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  registration TEXT NOT NULL,
  type TEXT, serial_no TEXT, year SMALLINT, seats SMALLINT, base TEXT,
  total_hours NUMERIC(10,1) NOT NULL DEFAULT 0 CHECK (total_hours >= 0),
  total_cycles INTEGER NOT NULL DEFAULT 0 CHECK (total_cycles >= 0),
  hourly_rate NUMERIC(14,2),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','maintenance','retired')),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, registration)
);

CREATE TABLE IF NOT EXISTS field.aircraft_maint_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id UUID NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  every_hours NUMERIC(8,1), every_cycles INTEGER, every_months SMALLINT,
  last_done_on DATE, last_done_hours NUMERIC(10,1), last_done_cycles INTEGER,
  last_cost NUMERIC(14,2),
  notes TEXT,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (every_hours IS NOT NULL OR every_cycles IS NOT NULL OR every_months IS NOT NULL)
);

CREATE TABLE IF NOT EXISTS field.aircraft_maint_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES field.aircraft_maint_items(id) ON DELETE CASCADE,
  done_on DATE NOT NULL, hours NUMERIC(10,1), cycles INTEGER, cost NUMERIC(14,2), notes TEXT,
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.charters (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  aircraft_id UUID REFERENCES field.aircraft(id) ON DELETE SET NULL,
  route TEXT NOT NULL,
  depart_on DATE NOT NULL,
  passengers SMALLINT,
  est_hours NUMERIC(6,1) NOT NULL CHECK (est_hours > 0),
  hourly_rate NUMERIC(14,2) NOT NULL CHECK (hourly_rate >= 0),
  fees NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (fees >= 0),
  bill_on TEXT NOT NULL DEFAULT 'actual' CHECK (bill_on IN ('actual','quoted')),
  status TEXT NOT NULL DEFAULT 'quote' CHECK (status IN ('quote','booked','flown','invoiced','cancelled')),
  invoice_id UUID,
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS field.aircraft_flights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  aircraft_id UUID NOT NULL REFERENCES field.aircraft(id) ON DELETE CASCADE,
  charter_id UUID REFERENCES field.charters(id) ON DELETE SET NULL,
  flight_date DATE NOT NULL,
  from_place TEXT, to_place TEXT,
  block_hours NUMERIC(6,1) NOT NULL CHECK (block_hours > 0),
  air_hours NUMERIC(6,1) NOT NULL CHECK (air_hours > 0),
  cycles INTEGER NOT NULL DEFAULT 1 CHECK (cycles >= 0),
  passengers SMALLINT,
  notes TEXT,
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS aircraft_flights_idx ON field.aircraft_flights (tenant_id, aircraft_id, flight_date DESC);

CREATE TABLE IF NOT EXISTS field.crew (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'pilot' CHECK (role IN ('captain','pilot','cabin','engineer','other')),
  licence_no TEXT, licence_expiry DATE, medical_expiry DATE,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.crew_duty (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  crew_id UUID NOT NULL REFERENCES field.crew(id) ON DELETE CASCADE,
  flight_id UUID REFERENCES field.aircraft_flights(id) ON DELETE SET NULL,
  duty_start TIMESTAMPTZ NOT NULL, duty_end TIMESTAMPTZ NOT NULL,
  flight_hours NUMERIC(5,1) NOT NULL DEFAULT 0 CHECK (flight_hours >= 0),
  over_limit TEXT, override_reason TEXT, notes TEXT,
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (duty_end > duty_start)
);
CREATE INDEX IF NOT EXISTS crew_duty_idx ON field.crew_duty (tenant_id, crew_id, duty_start DESC);

CREATE OR REPLACE FUNCTION field.air_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.air_settings;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO s FROM field.air_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'settings', json_build_object('max_duty_hours_day', s.max_duty_hours_day, 'max_flight_hours_28d', s.max_flight_hours_28d,
       'max_flight_hours_year', s.max_flight_hours_year, 'min_rest_hours', s.min_rest_hours),
    'aircraft', coalesce((SELECT json_agg(x ORDER BY x.registration) FROM (
       SELECT a.*, (SELECT coalesce(sum(block_hours), 0) FROM field.aircraft_flights f WHERE f.aircraft_id = a.id AND f.flight_date > current_date - 30) hours_30d
       FROM field.aircraft a WHERE a.tenant_id = p_tenant) x), '[]'),
    'maintenance', coalesce((SELECT json_agg(x ORDER BY x.registration, x.title) FROM (
       SELECT m.*, a.registration,
         CASE WHEN m.every_hours IS NOT NULL THEN coalesce(m.last_done_hours, 0) + m.every_hours END due_hours,
         CASE WHEN m.every_hours IS NOT NULL THEN coalesce(m.last_done_hours, 0) + m.every_hours - a.total_hours END hours_left,
         CASE WHEN m.every_cycles IS NOT NULL THEN coalesce(m.last_done_cycles, 0) + m.every_cycles END due_cycles,
         CASE WHEN m.every_cycles IS NOT NULL THEN coalesce(m.last_done_cycles, 0) + m.every_cycles - a.total_cycles END cycles_left,
         CASE WHEN m.every_months IS NOT NULL THEN (coalesce(m.last_done_on, m.created_at::date) + make_interval(months => m.every_months))::date END due_on
       FROM field.aircraft_maint_items m JOIN field.aircraft a ON a.id = m.aircraft_id WHERE m.tenant_id = p_tenant AND m.active) x), '[]'),
    'flights', coalesce((SELECT json_agg(x ORDER BY x.flight_date DESC, x.created_at DESC) FROM (
       SELECT f.*, a.registration, c.number charter_number FROM field.aircraft_flights f JOIN field.aircraft a ON a.id = f.aircraft_id
       LEFT JOIN field.charters c ON c.id = f.charter_id WHERE f.tenant_id = p_tenant ORDER BY f.flight_date DESC LIMIT 200) x), '[]'),
    'charters', coalesce((SELECT json_agg(x ORDER BY x.depart_on DESC, x.number DESC) FROM (
       SELECT c.*, cu.name customer, a.registration,
         round(c.est_hours * c.hourly_rate + c.fees, 2) quoted_total,
         (SELECT sum(block_hours) FROM field.aircraft_flights f WHERE f.charter_id = c.id) flown_hours
       FROM field.charters c JOIN accounting.customers cu ON cu.id = c.customer_id LEFT JOIN field.aircraft a ON a.id = c.aircraft_id
       WHERE c.tenant_id = p_tenant ORDER BY c.depart_on DESC LIMIT 300) x), '[]'),
    'crew', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
       SELECT cr.*,
         (SELECT coalesce(sum(flight_hours), 0) FROM field.crew_duty d WHERE d.crew_id = cr.id AND d.duty_start > now() - interval '28 days') flight_28d,
         (SELECT coalesce(sum(flight_hours), 0) FROM field.crew_duty d WHERE d.crew_id = cr.id AND d.duty_start > now() - interval '365 days') flight_year,
         (SELECT max(duty_end) FROM field.crew_duty d WHERE d.crew_id = cr.id) last_duty_end
       FROM field.crew cr WHERE cr.tenant_id = p_tenant) x), '[]'),
    'duty', coalesce((SELECT json_agg(x ORDER BY x.duty_start DESC) FROM (
       SELECT d.*, cr.name crew_name FROM field.crew_duty d JOIN field.crew cr ON cr.id = d.crew_id
       WHERE d.tenant_id = p_tenant ORDER BY d.duty_start DESC LIMIT 200) x), '[]'),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]')
  );
END $$;

CREATE OR REPLACE FUNCTION field.save_air_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  INSERT INTO field.air_settings (tenant_id, max_duty_hours_day, max_flight_hours_28d, max_flight_hours_year, min_rest_hours, updated_at)
  VALUES (p_tenant, nullif(p_data->>'max_duty_hours_day', '')::numeric, nullif(p_data->>'max_flight_hours_28d', '')::numeric,
          nullif(p_data->>'max_flight_hours_year', '')::numeric, nullif(p_data->>'min_rest_hours', '')::numeric, now())
  ON CONFLICT (tenant_id) DO UPDATE SET max_duty_hours_day = excluded.max_duty_hours_day, max_flight_hours_28d = excluded.max_flight_hours_28d,
    max_flight_hours_year = excluded.max_flight_hours_year, min_rest_hours = excluded.min_rest_hours, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION field.save_aircraft(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_reg TEXT := upper(btrim(coalesce(p_data->>'registration', '')));
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF v_reg = '' THEN RAISE EXCEPTION 'Enter the registration'; END IF;
  IF EXISTS (SELECT 1 FROM field.aircraft WHERE tenant_id = p_tenant AND registration = v_reg AND id IS DISTINCT FROM p_id) THEN RAISE EXCEPTION 'You already have %', v_reg; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.aircraft (tenant_id, registration, type, serial_no, year, seats, base, total_hours, total_cycles, hourly_rate, status, notes)
    VALUES (p_tenant, v_reg, nullif(btrim(p_data->>'type'), ''), nullif(btrim(p_data->>'serial_no'), ''), nullif(p_data->>'year', '')::smallint,
      nullif(p_data->>'seats', '')::smallint, nullif(btrim(p_data->>'base'), ''), coalesce(nullif(p_data->>'total_hours', '')::numeric, 0),
      coalesce(nullif(p_data->>'total_cycles', '')::int, 0), nullif(p_data->>'hourly_rate', '')::numeric, coalesce(nullif(p_data->>'status', ''), 'active'),
      nullif(btrim(p_data->>'notes'), ''))
    RETURNING id INTO saved;
  ELSE
    -- Hours and cycles only move forward by hand; flights add to them automatically
    UPDATE field.aircraft SET registration = v_reg, type = nullif(btrim(p_data->>'type'), ''), serial_no = nullif(btrim(p_data->>'serial_no'), ''),
      year = nullif(p_data->>'year', '')::smallint, seats = nullif(p_data->>'seats', '')::smallint, base = nullif(btrim(p_data->>'base'), ''),
      total_hours = greatest(total_hours, coalesce(nullif(p_data->>'total_hours', '')::numeric, 0)),
      total_cycles = greatest(total_cycles, coalesce(nullif(p_data->>'total_cycles', '')::int, 0)),
      hourly_rate = nullif(p_data->>'hourly_rate', '')::numeric, status = coalesce(nullif(p_data->>'status', ''), status), notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.log_flight(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a field.aircraft; saved UUID; v_charter UUID := nullif(p_data->>'charter_id', '')::uuid; c field.charters;
  v_block NUMERIC := nullif(p_data->>'block_hours', '')::numeric; v_air NUMERIC := nullif(p_data->>'air_hours', '')::numeric;
  v_cycles INT := coalesce(nullif(p_data->>'cycles', '')::int, 1); v_date DATE := coalesce(nullif(p_data->>'flight_date', '')::date, current_date);
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO a FROM field.aircraft WHERE id = nullif(p_data->>'aircraft_id', '')::uuid AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose an aircraft'; END IF;
  IF coalesce(v_block, 0) <= 0 THEN RAISE EXCEPTION 'Enter the block hours'; END IF;
  v_air := coalesce(v_air, v_block);
  IF v_air <= 0 OR v_air > v_block THEN RAISE EXCEPTION 'Air hours must be more than 0 and no more than block hours'; END IF;
  IF v_cycles < 0 THEN RAISE EXCEPTION 'Cycles cannot be negative'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'You can only log flights that have happened'; END IF;
  IF v_charter IS NOT NULL THEN
    SELECT * INTO c FROM field.charters WHERE id = v_charter AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Charter not found'; END IF;
    IF c.status NOT IN ('booked','flown') THEN RAISE EXCEPTION 'Only a booked charter can be flown'; END IF;
  END IF;
  INSERT INTO field.aircraft_flights (tenant_id, aircraft_id, charter_id, flight_date, from_place, to_place, block_hours, air_hours, cycles, passengers, notes, created_by)
    VALUES (p_tenant, a.id, v_charter, v_date, nullif(btrim(p_data->>'from_place'), ''), nullif(btrim(p_data->>'to_place'), ''), v_block, v_air, v_cycles,
      nullif(p_data->>'passengers', '')::smallint, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  UPDATE field.aircraft SET total_hours = total_hours + v_air, total_cycles = total_cycles + v_cycles WHERE id = a.id;
  IF v_charter IS NOT NULL THEN UPDATE field.charters SET status = 'flown', aircraft_id = coalesce(aircraft_id, a.id) WHERE id = v_charter; END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.save_maint_item(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_air UUID := nullif(p_data->>'aircraft_id', '')::uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.aircraft WHERE id = v_air AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose an aircraft'; END IF;
  IF btrim(coalesce(p_data->>'title', '')) = '' THEN RAISE EXCEPTION 'Name the check or part'; END IF;
  IF nullif(p_data->>'every_hours', '') IS NULL AND nullif(p_data->>'every_cycles', '') IS NULL AND nullif(p_data->>'every_months', '') IS NULL THEN
    RAISE EXCEPTION 'Set when it is due: every so many hours, cycles or months'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.aircraft_maint_items (tenant_id, aircraft_id, title, every_hours, every_cycles, every_months, last_done_on, last_done_hours, last_done_cycles, notes)
    VALUES (p_tenant, v_air, btrim(p_data->>'title'), nullif(p_data->>'every_hours', '')::numeric, nullif(p_data->>'every_cycles', '')::int,
      nullif(p_data->>'every_months', '')::smallint, nullif(p_data->>'last_done_on', '')::date, nullif(p_data->>'last_done_hours', '')::numeric,
      nullif(p_data->>'last_done_cycles', '')::int, nullif(btrim(p_data->>'notes'), ''))
    RETURNING id INTO saved;
  ELSE
    UPDATE field.aircraft_maint_items SET title = btrim(p_data->>'title'), every_hours = nullif(p_data->>'every_hours', '')::numeric,
      every_cycles = nullif(p_data->>'every_cycles', '')::int, every_months = nullif(p_data->>'every_months', '')::smallint,
      last_done_on = nullif(p_data->>'last_done_on', '')::date, last_done_hours = nullif(p_data->>'last_done_hours', '')::numeric,
      last_done_cycles = nullif(p_data->>'last_done_cycles', '')::int, notes = nullif(btrim(p_data->>'notes'), ''),
      active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- Sign off a maintenance item as done at the aircraft's current hours and cycles
CREATE OR REPLACE FUNCTION field.maint_done(p_tenant UUID, p_item UUID, p_date DATE, p_cost NUMERIC, p_notes TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m field.aircraft_maint_items; a field.aircraft; saved UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO m FROM field.aircraft_maint_items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Enter the date it was done'; END IF;
  IF p_cost < 0 THEN RAISE EXCEPTION 'The cost cannot be negative'; END IF;
  SELECT * INTO a FROM field.aircraft WHERE id = m.aircraft_id;
  INSERT INTO field.aircraft_maint_log (tenant_id, item_id, done_on, hours, cycles, cost, notes, created_by)
    VALUES (p_tenant, m.id, p_date, a.total_hours, a.total_cycles, p_cost, nullif(btrim(p_notes), ''), auth.uid()) RETURNING id INTO saved;
  UPDATE field.aircraft_maint_items SET last_done_on = p_date, last_done_hours = a.total_hours, last_done_cycles = a.total_cycles, last_cost = p_cost WHERE id = m.id;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.save_charter(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_cust UUID := nullif(p_data->>'customer_id', '')::uuid; v_air UUID := nullif(p_data->>'aircraft_id', '')::uuid;
  v_rate NUMERIC := nullif(p_data->>'hourly_rate', '')::numeric; old field.charters; v_num INT;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the customer'; END IF;
  IF v_air IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.aircraft WHERE id = v_air AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Aircraft not found'; END IF;
  IF btrim(coalesce(p_data->>'route', '')) = '' THEN RAISE EXCEPTION 'Enter the route'; END IF;
  IF coalesce(nullif(p_data->>'est_hours', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the estimated flight hours'; END IF;
  IF v_rate IS NULL AND v_air IS NOT NULL THEN SELECT hourly_rate INTO v_rate FROM field.aircraft WHERE id = v_air; END IF;
  IF v_rate IS NULL OR v_rate < 0 THEN RAISE EXCEPTION 'Enter the hourly rate'; END IF;
  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('charter-no-' || p_tenant::text));
    SELECT coalesce(max(number), 0) + 1 INTO v_num FROM field.charters WHERE tenant_id = p_tenant;
    INSERT INTO field.charters (tenant_id, number, customer_id, aircraft_id, route, depart_on, passengers, est_hours, hourly_rate, fees, bill_on, notes, created_by)
    VALUES (p_tenant, v_num, v_cust, v_air, btrim(p_data->>'route'), coalesce(nullif(p_data->>'depart_on', '')::date, current_date),
      nullif(p_data->>'passengers', '')::smallint, (p_data->>'est_hours')::numeric, v_rate, coalesce(nullif(p_data->>'fees', '')::numeric, 0),
      coalesce(nullif(p_data->>'bill_on', ''), 'actual'), nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  ELSE
    SELECT * INTO old FROM field.charters WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Charter not found'; END IF;
    IF old.status IN ('invoiced','cancelled') THEN RAISE EXCEPTION 'This charter is % and can no longer be changed', old.status; END IF;
    UPDATE field.charters SET customer_id = v_cust, aircraft_id = v_air, route = btrim(p_data->>'route'),
      depart_on = coalesce(nullif(p_data->>'depart_on', '')::date, depart_on), passengers = nullif(p_data->>'passengers', '')::smallint,
      est_hours = (p_data->>'est_hours')::numeric, hourly_rate = v_rate, fees = coalesce(nullif(p_data->>'fees', '')::numeric, 0),
      bill_on = coalesce(nullif(p_data->>'bill_on', ''), bill_on), notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id RETURNING id INTO saved;
  END IF;
  RETURN saved;
END $$;

-- Move a charter along: book (checks the aircraft is free that day) or cancel
CREATE OR REPLACE FUNCTION field.set_charter_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.charters;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.charters WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Charter not found'; END IF;
  IF p_status = 'booked' THEN
    IF c.status <> 'quote' THEN RAISE EXCEPTION 'Only a quote can be booked'; END IF;
    IF c.aircraft_id IS NULL THEN RAISE EXCEPTION 'Choose the aircraft before booking'; END IF;
    IF EXISTS (SELECT 1 FROM field.aircraft WHERE id = c.aircraft_id AND status <> 'active') THEN RAISE EXCEPTION 'That aircraft is not active'; END IF;
    IF EXISTS (SELECT 1 FROM field.charters WHERE tenant_id = p_tenant AND aircraft_id = c.aircraft_id AND depart_on = c.depart_on AND status = 'booked' AND id <> c.id) THEN
      RAISE EXCEPTION 'That aircraft already has a booked charter that day'; END IF;
  ELSIF p_status = 'cancelled' THEN
    IF c.status IN ('flown','invoiced') THEN RAISE EXCEPTION 'A flown charter cannot be cancelled'; END IF;
  ELSIF p_status = 'quote' THEN
    IF c.status <> 'booked' THEN RAISE EXCEPTION 'Only a booking can go back to a quote'; END IF;
  ELSE
    RAISE EXCEPTION 'Choose book, back to quote or cancel';
  END IF;
  UPDATE field.charters SET status = p_status WHERE id = c.id;
END $$;

-- Invoice a flown charter: actual block hours (or the quoted hours) at the hourly rate, plus fees. Needs confirmation.
CREATE OR REPLACE FUNCTION field.invoice_charter(p_tenant UUID, p_id UUID, p_confirm BOOLEAN)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.charters; v_hours NUMERIC; v_reg TEXT; inv UUID; v_lines JSONB;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO c FROM field.charters WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Charter not found'; END IF;
  IF c.status = 'invoiced' THEN RAISE EXCEPTION 'This charter is already invoiced'; END IF;
  IF c.status <> 'flown' THEN RAISE EXCEPTION 'Log the flight before invoicing'; END IF;
  SELECT sum(block_hours) INTO v_hours FROM field.aircraft_flights WHERE charter_id = c.id;
  IF c.bill_on = 'quoted' OR v_hours IS NULL THEN v_hours := c.est_hours; END IF;
  SELECT registration INTO v_reg FROM field.aircraft WHERE id = c.aircraft_id;
  v_lines := jsonb_build_array(jsonb_build_object('description', left('Charter ' || c.route || ' on ' || to_char(c.depart_on, 'DD Mon YYYY') ||
    coalesce(' (' || v_reg || ')', '') || ', flight hours', 300), 'quantity', v_hours, 'unit_price', c.hourly_rate));
  IF c.fees > 0 THEN v_lines := v_lines || jsonb_build_object('description', 'Landing, handling and other fees', 'quantity', 1, 'unit_price', c.fees); END IF;
  inv := accounting.issue_invoice_from_lines(p_tenant, c.customer_id, current_date, current_date + 14, NULL, NULL, NULL, v_lines, 'Charter #' || c.number, true);
  UPDATE field.charters SET status = 'invoiced', invoice_id = inv WHERE id = c.id;
  RETURN inv;
END $$;

CREATE OR REPLACE FUNCTION field.save_crew(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Enter the name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.crew (tenant_id, name, role, licence_no, licence_expiry, medical_expiry)
    VALUES (p_tenant, btrim(p_data->>'name'), coalesce(nullif(p_data->>'role', ''), 'pilot'), nullif(btrim(p_data->>'licence_no'), ''),
      nullif(p_data->>'licence_expiry', '')::date, nullif(p_data->>'medical_expiry', '')::date) RETURNING id INTO saved;
  ELSE
    UPDATE field.crew SET name = btrim(p_data->>'name'), role = coalesce(nullif(p_data->>'role', ''), role), licence_no = nullif(btrim(p_data->>'licence_no'), ''),
      licence_expiry = nullif(p_data->>'licence_expiry', '')::date, medical_expiry = nullif(p_data->>'medical_expiry', '')::date,
      active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Crew member not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- Log a crew duty period and check it against the company's own limits. Going over needs a reason.
CREATE OR REPLACE FUNCTION field.log_crew_duty(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.air_settings; cr field.crew; v_start TIMESTAMPTZ := nullif(p_data->>'duty_start', '')::timestamptz; v_end TIMESTAMPTZ := nullif(p_data->>'duty_end', '')::timestamptz;
  v_fh NUMERIC := coalesce(nullif(p_data->>'flight_hours', '')::numeric, 0); v_flight UUID := nullif(p_data->>'flight_id', '')::uuid;
  v_reason TEXT := nullif(btrim(p_data->>'override_reason'), ''); warn TEXT[] := '{}'; v_duty NUMERIC; v_28 NUMERIC; v_yr NUMERIC; v_prev TIMESTAMPTZ; saved UUID;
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
  SELECT max(duty_end) INTO v_prev FROM field.crew_duty WHERE crew_id = cr.id AND duty_end <= v_start;
  IF s.max_duty_hours_day IS NOT NULL AND v_duty > s.max_duty_hours_day THEN warn := warn || format('%s hours on duty, your limit is %s', v_duty, s.max_duty_hours_day); END IF;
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

-- ============ Security ============
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['fleet_settings','fuel_logs','trips','driver_shifts','vehicle_parts','air_settings','aircraft','aircraft_maint_items',
    'aircraft_maint_log','charters','aircraft_flights','crew','crew_duty'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

REVOKE ALL ON FUNCTION field.fleet_cost_per_km(UUID, UUID, DATE, DATE) FROM PUBLIC, anon, authenticated;
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.fleet_overview(uuid,date,date)','field.vehicle_profit(uuid,date,date)','field.save_fleet_settings(uuid,jsonb)',
    'field.log_fuel(uuid,jsonb)','field.save_trip(uuid,uuid,jsonb)','field.invoice_trip(uuid,uuid,boolean)','field.log_driver_shift(uuid,jsonb)',
    'field.save_vehicle_part(uuid,uuid,jsonb)','field.air_overview(uuid)','field.save_air_settings(uuid,jsonb)','field.save_aircraft(uuid,uuid,jsonb)',
    'field.log_flight(uuid,jsonb)','field.save_maint_item(uuid,uuid,jsonb)','field.maint_done(uuid,uuid,date,numeric,text)',
    'field.save_charter(uuid,uuid,jsonb)','field.set_charter_status(uuid,uuid,text)','field.invoice_charter(uuid,uuid,boolean)',
    'field.save_crew(uuid,uuid,jsonb)','field.log_crew_duty(uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
