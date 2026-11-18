-- 401: Fishing pack, the rest of it
--   Quotas by species (per vessel or fleet-wide) with kilograms used from the catch log.
--   Catch certificates: lot codes, catch area and gear on every catch line; numbered certificates per buyer;
--     look up any lot to trace it back to the vessel and trip.
--   Auction and fish market import: sale rows (CSV) become the trip's catch at the hammer price, and can
--     raise one invoice per buyer.
--   Vessel tracking (VMS): positions from a feed token (migration 400), CSV import or by hand.
--   Crew payout through the payroll run: settled crew shares go onto the crew member's pay line in a draft run.
-- Additive only.

ALTER TABLE projects.fish_catch ADD COLUMN IF NOT EXISTS lot_code text;
ALTER TABLE projects.fish_catch ADD COLUMN IF NOT EXISTS catch_area text;
ALTER TABLE projects.fish_catch ADD COLUMN IF NOT EXISTS gear text;
ALTER TABLE projects.fish_catch ADD COLUMN IF NOT EXISTS buyer text;
ALTER TABLE projects.fish_catch ADD COLUMN IF NOT EXISTS auction_import_id uuid;
CREATE UNIQUE INDEX IF NOT EXISTS fish_catch_lot_idx ON projects.fish_catch (tenant_id, lot_code) WHERE lot_code IS NOT NULL;

ALTER TABLE projects.fish_crew ADD COLUMN IF NOT EXISTS employee_id uuid REFERENCES hr.employees(id);
ALTER TABLE projects.fish_crew ADD COLUMN IF NOT EXISTS payroll_run_id uuid REFERENCES hr.pay_runs(id);
ALTER TABLE projects.fish_crew ADD COLUMN IF NOT EXISTS payroll_amount numeric(14,2);

CREATE TABLE IF NOT EXISTS projects.fish_quotas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  species text NOT NULL,
  vessel_id uuid REFERENCES projects.vessels(id),
  period_start date NOT NULL,
  period_end date NOT NULL,
  quota_kg numeric(14,2) NOT NULL CHECK (quota_kg > 0),
  reference text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start)
);
CREATE TABLE IF NOT EXISTS projects.fish_certificates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  trip_id uuid NOT NULL REFERENCES projects.fish_trips(id),
  buyer text NOT NULL,
  issued_on date NOT NULL DEFAULT current_date,
  lines jsonb NOT NULL,
  total_kg numeric(14,2) NOT NULL,
  notes text,
  issued_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS projects.fish_auction_imports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  trip_id uuid NOT NULL REFERENCES projects.fish_trips(id),
  market text,
  sale_date date,
  rows_count int NOT NULL,
  total_kg numeric(14,2) NOT NULL,
  total_value numeric(14,2) NOT NULL,
  invoices jsonb NOT NULL DEFAULT '[]',
  imported_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.fish_vms_positions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  vessel_id uuid NOT NULL REFERENCES projects.vessels(id),
  at timestamptz NOT NULL,
  lat numeric(9,6) NOT NULL CHECK (lat BETWEEN -90 AND 90),
  lon numeric(9,6) NOT NULL CHECK (lon BETWEEN -180 AND 180),
  speed_kn numeric(6,2),
  course numeric(5,1),
  source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual','csv','feed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (vessel_id, at)
);
CREATE INDEX IF NOT EXISTS fish_vms_idx ON projects.fish_vms_positions (tenant_id, vessel_id, at DESC);

-- ---------------------------------------------------------------- quotas
CREATE OR REPLACE FUNCTION projects.fish_quota_used(q projects.fish_quotas) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(c.weight_kg), 0) FROM projects.fish_catch c JOIN projects.fish_trips t ON t.id = c.trip_id
  WHERE c.tenant_id = q.tenant_id AND lower(btrim(c.species)) = lower(btrim(q.species))
    AND coalesce(t.returned_on, t.departed_on) BETWEEN q.period_start AND q.period_end
    AND (q.vessel_id IS NULL OR t.vessel_id = q.vessel_id)
$$;

CREATE OR REPLACE FUNCTION projects.fish_quota_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; ves uuid := nullif(p_data->>'vessel_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'species'), '') = '' THEN RAISE EXCEPTION 'Enter the species'; END IF;
  IF nullif(p_data->>'period_start', '') IS NULL OR nullif(p_data->>'period_end', '') IS NULL THEN RAISE EXCEPTION 'Enter the quota period'; END IF;
  IF (p_data->>'period_end')::date < (p_data->>'period_start')::date THEN RAISE EXCEPTION 'The period ends before it starts'; END IF;
  IF coalesce(nullif(p_data->>'quota_kg', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the quota in kg'; END IF;
  IF ves IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.vessels WHERE id = ves AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vessel not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.fish_quotas (tenant_id, species, period_start, period_end, quota_kg, created_by)
      VALUES (p_tenant, btrim(p_data->>'species'), (p_data->>'period_start')::date, (p_data->>'period_end')::date, (p_data->>'quota_kg')::numeric, auth.uid())
      RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.fish_quotas WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Quota not found'; END IF;
  UPDATE projects.fish_quotas SET species = left(btrim(p_data->>'species'), 80), vessel_id = ves,
    period_start = (p_data->>'period_start')::date, period_end = (p_data->>'period_end')::date,
    quota_kg = (p_data->>'quota_kg')::numeric, reference = nullif(btrim(p_data->>'reference'), '')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_quota_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM projects.fish_quotas WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quota not found'; END IF;
END $$;

-- ---------------------------------------------------------------- traceability
-- Gives every catch line without one a lot code like L-2611-AB3K and sets area/gear when given
CREATE OR REPLACE FUNCTION projects.fish_catch_trace(p_tenant uuid, p_catch uuid, p_data jsonb) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.fish_catch; lot text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO c FROM projects.fish_catch WHERE id = p_catch AND tenant_id = p_tenant FOR UPDATE;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Catch line not found'; END IF;
  lot := coalesce(nullif(upper(btrim(p_data->>'lot_code')), ''), c.lot_code, 'L-' || to_char(current_date, 'YYMM') || '-' || commerce.ind3_code(4));
  IF EXISTS (SELECT 1 FROM projects.fish_catch WHERE tenant_id = p_tenant AND lot_code = lot AND id <> c.id) THEN RAISE EXCEPTION 'Lot % is already used', lot; END IF;
  UPDATE projects.fish_catch SET lot_code = lot,
    catch_area = CASE WHEN p_data ? 'catch_area' THEN nullif(btrim(p_data->>'catch_area'), '') ELSE catch_area END,
    gear = CASE WHEN p_data ? 'gear' THEN nullif(btrim(p_data->>'gear'), '') ELSE gear END,
    buyer = CASE WHEN p_data ? 'buyer' THEN nullif(btrim(p_data->>'buyer'), '') ELSE buyer END
  WHERE id = c.id;
  RETURN lot;
END $$;

-- Issues a numbered catch certificate for some of a trip's catch lines (all lines when p_catch is empty)
CREATE OR REPLACE FUNCTION projects.fish_certificate_issue(p_tenant uuid, p_trip uuid, p_catch uuid[], p_buyer text, p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.fish_trips; c record; lines jsonb := '[]'; kg numeric := 0; num int; cert projects.fish_certificates;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO t FROM projects.fish_trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status = 'at_sea' THEN RAISE EXCEPTION 'Enter the landing date before issuing a certificate'; END IF;
  IF coalesce(btrim(p_buyer), '') = '' THEN RAISE EXCEPTION 'Enter who the fish is going to'; END IF;
  FOR c IN SELECT * FROM projects.fish_catch WHERE trip_id = t.id AND tenant_id = p_tenant
      AND (coalesce(array_length(p_catch, 1), 0) = 0 OR id = ANY(p_catch)) ORDER BY created_at LOOP
    IF c.lot_code IS NULL THEN PERFORM projects.fish_catch_trace(p_tenant, c.id, '{}'); END IF;
    lines := lines || jsonb_build_array((SELECT jsonb_build_object('catch_id', x.id, 'lot_code', x.lot_code, 'species', x.species,
      'weight_kg', x.weight_kg, 'catch_area', x.catch_area, 'gear', x.gear) FROM projects.fish_catch x WHERE x.id = c.id));
    kg := kg + c.weight_kg;
  END LOOP;
  IF jsonb_array_length(lines) = 0 THEN RAISE EXCEPTION 'There is no catch on this trip to certify'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('fish_cert' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM projects.fish_certificates WHERE tenant_id = p_tenant;
  INSERT INTO projects.fish_certificates (tenant_id, number, trip_id, buyer, lines, total_kg, notes, issued_by)
    VALUES (p_tenant, num, t.id, left(btrim(p_buyer), 160), lines, kg, nullif(btrim(p_notes), ''), auth.uid()) RETURNING * INTO cert;
  RETURN projects.fish_certificate_get(p_tenant, cert.id);
END $$;

CREATE OR REPLACE FUNCTION projects.fish_certificate_get(p_tenant uuid, p_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN (SELECT to_jsonb(c) || jsonb_build_object('vessel', v.name, 'registration', v.registration, 'home_port', v.home_port,
      'departed_on', t.departed_on, 'returned_on', t.returned_on, 'landing_port', t.landing_port,
      'company', (SELECT name FROM public.tenants WHERE id = p_tenant))
    FROM projects.fish_certificates c JOIN projects.fish_trips t ON t.id = c.trip_id JOIN projects.vessels v ON v.id = t.vessel_id
    WHERE c.id = p_id AND c.tenant_id = p_tenant);
END $$;

-- Trace a lot code back to its vessel, trip, catch line and every certificate that names it
CREATE OR REPLACE FUNCTION projects.fish_trace(p_tenant uuid, p_lot text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT jsonb_build_object('lot_code', c.lot_code, 'species', c.species, 'weight_kg', c.weight_kg, 'catch_area', c.catch_area, 'gear', c.gear,
      'buyer', c.buyer, 'vessel', v.name, 'registration', v.registration, 'departed_on', t.departed_on, 'returned_on', t.returned_on,
      'landing_port', t.landing_port, 'trip_id', t.id,
      'certificates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'number', f.number, 'buyer', f.buyer, 'issued_on', f.issued_on))
        FROM projects.fish_certificates f WHERE f.tenant_id = p_tenant AND f.lines @> jsonb_build_array(jsonb_build_object('lot_code', c.lot_code))), '[]'),
      'track', coalesce((SELECT jsonb_agg(jsonb_build_object('at', p.at, 'lat', p.lat, 'lon', p.lon) ORDER BY p.at)
        FROM projects.fish_vms_positions p WHERE p.vessel_id = v.id AND p.at::date BETWEEN t.departed_on AND coalesce(t.returned_on, current_date)), '[]'))
  INTO r
  FROM projects.fish_catch c JOIN projects.fish_trips t ON t.id = c.trip_id JOIN projects.vessels v ON v.id = t.vessel_id
  WHERE c.tenant_id = p_tenant AND c.lot_code = upper(btrim(p_lot));
  IF r IS NULL THEN RAISE EXCEPTION 'No catch with lot %', upper(btrim(p_lot)); END IF;
  RETURN r;
END $$;

-- ---------------------------------------------------------------- auction / fish market import
-- p_rows: [{species, weight_kg, price_per_kg | amount, buyer, lot}] from the market's sale sheet.
-- p_replace drops the trip's existing catch lines first (the sale sheet becomes the record).
-- p_invoice raises one sent invoice per buyer (the market's own deductions are entered as a bill).
CREATE OR REPLACE FUNCTION projects.fish_auction_import(p_tenant uuid, p_trip uuid, p_market text, p_sale_date date, p_rows jsonb,
  p_replace boolean DEFAULT false, p_invoice boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; imp uuid; n int := 0; kg numeric := 0; val numeric := 0; w numeric; pr numeric; sp text; lot text;
  b record; inv uuid; invs jsonb := '[]'; i int := 0;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_invoice THEN PERFORM accounting.require_manager(p_tenant); END IF;
  PERFORM projects.fish_trip_open(p_tenant, p_trip);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The sale sheet has no rows'; END IF;
  INSERT INTO projects.fish_auction_imports (tenant_id, trip_id, market, sale_date, rows_count, total_kg, total_value, imported_by)
    VALUES (p_tenant, p_trip, nullif(btrim(p_market), ''), coalesce(p_sale_date, current_date), 0, 0, 0, auth.uid()) RETURNING id INTO imp;
  IF p_replace THEN DELETE FROM projects.fish_catch WHERE trip_id = p_trip AND tenant_id = p_tenant; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    sp := nullif(btrim(x->>'species'), '');
    IF sp IS NULL THEN RAISE EXCEPTION 'Row %: species is missing', i; END IF;
    w := nullif(btrim(x->>'weight_kg'), '')::numeric;
    IF w IS NULL OR w <= 0 THEN RAISE EXCEPTION 'Row %: weight is missing', i; END IF;
    pr := coalesce(nullif(btrim(x->>'price_per_kg'), '')::numeric, round(nullif(btrim(x->>'amount'), '')::numeric / w, 4), 0);
    IF pr < 0 THEN RAISE EXCEPTION 'Row %: price cannot be negative', i; END IF;
    lot := nullif(upper(btrim(x->>'lot')), '');
    IF lot IS NOT NULL AND EXISTS (SELECT 1 FROM projects.fish_catch WHERE tenant_id = p_tenant AND lot_code = lot) THEN
      RAISE EXCEPTION 'Row %: lot % is already recorded', i, lot;
    END IF;
    INSERT INTO projects.fish_catch (tenant_id, trip_id, species, weight_kg, price_per_kg, lot_code, buyer, auction_import_id)
      VALUES (p_tenant, p_trip, left(sp, 80), w, pr, lot, nullif(btrim(x->>'buyer'), ''), imp);
    n := n + 1; kg := kg + w; val := val + round(w * pr, 2);
  END LOOP;
  IF p_invoice THEN
    FOR b IN SELECT buyer, jsonb_agg(jsonb_build_object('description', species || ' ' || weight_kg || ' kg' || coalesce(' (lot ' || lot_code || ')', ''),
        'quantity', weight_kg, 'unit_price', price_per_kg) ORDER BY created_at) lines
      FROM projects.fish_catch WHERE auction_import_id = imp AND buyer IS NOT NULL AND price_per_kg > 0 GROUP BY buyer LOOP
      inv := accounting.issue_invoice_from_lines(p_tenant, commerce.ind3_customer(p_tenant, b.buyer, NULL), coalesce(p_sale_date, current_date),
        coalesce(p_sale_date, current_date) + 7, NULL, NULL, NULL, b.lines, left('Fish sold at ' || coalesce(nullif(btrim(p_market), ''), 'market'), 500), true);
      invs := invs || jsonb_build_array(jsonb_build_object('buyer', b.buyer, 'invoice_id', inv,
        'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = inv), 'amount', (SELECT amount FROM accounting.invoices WHERE id = inv)));
    END LOOP;
  END IF;
  UPDATE projects.fish_auction_imports SET rows_count = n, total_kg = kg, total_value = val, invoices = invs WHERE id = imp;
  RETURN jsonb_build_object('import_id', imp, 'rows', n, 'kg', kg, 'value', val, 'invoices', invs);
END $$;

-- ---------------------------------------------------------------- vessel tracking
-- rows: [{vessel (registration or name) | vessel_id, at, lat, lon, speed_kn, course}]
CREATE OR REPLACE FUNCTION projects.fish_vms_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; ves uuid; n int := 0; i int := 0; key text;
BEGIN
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    key := btrim(coalesce(x->>'vessel_id', x->>'vessel', x->>'registration', ''));
    SELECT id INTO ves FROM projects.vessels WHERE tenant_id = p_tenant
      AND (id::text = key OR lower(registration) = lower(key) OR lower(name) = lower(key)) ORDER BY (id::text = key) DESC LIMIT 1;
    IF ves IS NULL THEN RAISE EXCEPTION 'Row %: no vessel matches "%"', i, key; END IF;
    IF nullif(x->>'lat', '') IS NULL OR nullif(x->>'lon', '') IS NULL THEN RAISE EXCEPTION 'Row %: latitude and longitude are needed', i; END IF;
    INSERT INTO projects.fish_vms_positions (tenant_id, vessel_id, at, lat, lon, speed_kn, course, source)
      VALUES (p_tenant, ves, coalesce(nullif(x->>'at', '')::timestamptz, now()), (x->>'lat')::numeric, (x->>'lon')::numeric,
        nullif(x->>'speed_kn', '')::numeric, nullif(x->>'course', '')::numeric, p_source)
      ON CONFLICT (vessel_id, at) DO UPDATE SET lat = EXCLUDED.lat, lon = EXCLUDED.lon, speed_kn = EXCLUDED.speed_kn, course = EXCLUDED.course;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION projects.fish_vms_import(p_tenant uuid, p_rows jsonb) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'There are no positions to add'; END IF;
  RETURN projects.fish_vms_take(p_tenant, p_rows, CASE WHEN jsonb_array_length(p_rows) = 1 THEN 'manual' ELSE 'csv' END);
END $$;

-- ---------------------------------------------------------------- crew payout through payroll
CREATE OR REPLACE FUNCTION projects.fish_crew_link(p_tenant uuid, p_crew uuid, p_employee uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_employee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Employee not found'; END IF;
  UPDATE projects.fish_crew SET employee_id = p_employee WHERE id = p_crew AND tenant_id = p_tenant AND payroll_run_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Crew line not found or already paid through payroll'; END IF;
END $$;

-- Puts each linked crew member's share of a settled trip onto their line in a draft pay run.
-- Settling already booked the pool as wages owed; this moves it back out of wages owed because the
-- pay run books the wages itself, so the cost is counted once.
CREATE OR REPLACE FUNCTION projects.fish_trip_to_payroll(p_tenant uuid, p_trip uuid, p_run uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.fish_trips; f jsonb; per numeric; c record; ln hr.pay_lines; amt numeric; total numeric := 0; n int := 0; skipped jsonb := '[]';
  vname text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO t FROM projects.fish_trips WHERE id = p_trip AND tenant_id = p_tenant FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF t.status <> 'settled' THEN RAISE EXCEPTION 'Settle the trip first'; END IF;
  PERFORM hr.draft_run(p_tenant, p_run);
  SELECT name INTO vname FROM projects.vessels WHERE id = t.vessel_id;
  f := projects.fish_trip_figures(t.id);
  per := coalesce((f->>'per_share')::numeric, 0);
  FOR c IN SELECT * FROM projects.fish_crew WHERE trip_id = t.id AND payroll_run_id IS NULL ORDER BY created_at LOOP
    IF c.employee_id IS NULL THEN skipped := skipped || jsonb_build_array(jsonb_build_object('name', c.name, 'why', 'not linked to an employee')); CONTINUE; END IF;
    SELECT * INTO ln FROM hr.pay_lines WHERE run_id = p_run AND employee_id = c.employee_id AND tenant_id = p_tenant;
    IF ln.id IS NULL THEN skipped := skipped || jsonb_build_array(jsonb_build_object('name', c.name, 'why', 'not in this pay run')); CONTINUE; END IF;
    amt := round(per * c.shares, 2);
    CONTINUE WHEN amt <= 0;
    PERFORM hr.update_pay_line(p_tenant, ln.id, jsonb_build_object('additions', ln.additions + amt,
      'note', left(concat_ws('; ', ln.note, 'Crew share ' || vname || ' ' || t.departed_on || ': ' || amt), 200)));
    UPDATE projects.fish_crew SET payroll_run_id = p_run, payroll_amount = amt WHERE id = c.id;
    total := total + amt; n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'No crew could go on this pay run. Link crew to employees who are in the run.'; END IF;
  PERFORM accounting.insert_entry(p_tenant, current_date, format('Crew shares moved to payroll, %s trip %s', vname, t.departed_on),
    'accrual', t.id, NULL, accounting.transfer_lines(p_tenant, '2500', '6200', total));
  RETURN jsonb_build_object('added', n, 'total', total, 'skipped', skipped);
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION projects.fishing_more(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE my_role text := projects.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_manage', my_role IN ('owner','admin'),
    'vessels', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'registration', v.registration,
        'last', (SELECT jsonb_build_object('at', p.at, 'lat', p.lat, 'lon', p.lon, 'speed_kn', p.speed_kn, 'source', p.source)
          FROM projects.fish_vms_positions p WHERE p.vessel_id = v.id ORDER BY p.at DESC LIMIT 1),
        'positions_today', (SELECT count(*) FROM projects.fish_vms_positions p WHERE p.vessel_id = v.id AND p.at >= current_date)) ORDER BY v.name)
      FROM projects.vessels v WHERE v.tenant_id = p_tenant), '[]'),
    'quotas', coalesce((SELECT jsonb_agg(to_jsonb(q) || jsonb_build_object('vessel', v.name, 'used_kg', projects.fish_quota_used(q),
        'left_kg', q.quota_kg - projects.fish_quota_used(q), 'used_pct', round(projects.fish_quota_used(q) * 100 / q.quota_kg, 1)) ORDER BY q.period_end DESC, q.species)
      FROM projects.fish_quotas q LEFT JOIN projects.vessels v ON v.id = q.vessel_id WHERE q.tenant_id = p_tenant), '[]'),
    'trips', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'vessel', v.name, 'departed_on', t.departed_on, 'returned_on', t.returned_on,
        'status', t.status, 'per_share', (projects.fish_trip_figures(t.id))->>'per_share',
        'catch', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'species', c.species, 'weight_kg', c.weight_kg, 'price_per_kg', c.price_per_kg,
            'lot_code', c.lot_code, 'catch_area', c.catch_area, 'gear', c.gear, 'buyer', c.buyer) ORDER BY c.created_at) FROM projects.fish_catch c WHERE c.trip_id = t.id), '[]'),
        'crew', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'shares', c.shares, 'employee_id', c.employee_id,
            'payroll_run_id', c.payroll_run_id, 'payroll_amount', c.payroll_amount) ORDER BY c.created_at) FROM projects.fish_crew c WHERE c.trip_id = t.id), '[]'))
        ORDER BY t.departed_on DESC)
      FROM (SELECT * FROM projects.fish_trips WHERE tenant_id = p_tenant ORDER BY departed_on DESC LIMIT 100) t JOIN projects.vessels v ON v.id = t.vessel_id), '[]'),
    'certificates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'number', c.number, 'buyer', c.buyer, 'issued_on', c.issued_on,
        'total_kg', c.total_kg, 'vessel', v.name, 'departed_on', t.departed_on) ORDER BY c.number DESC)
      FROM projects.fish_certificates c JOIN projects.fish_trips t ON t.id = c.trip_id JOIN projects.vessels v ON v.id = t.vessel_id WHERE c.tenant_id = p_tenant), '[]'),
    'imports', coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY i.created_at DESC) FROM (SELECT * FROM projects.fish_auction_imports WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) i), '[]'),
    'employees', CASE WHEN hr.can_run_payroll(p_tenant) THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', concat_ws(' ', e.first_name, e.last_name)) ORDER BY e.first_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]') ELSE '[]' END,
    'pay_runs', CASE WHEN hr.can_run_payroll(p_tenant) THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'run_number', r.run_number, 'period_start', r.period_start, 'period_end', r.period_end) ORDER BY r.period_start DESC)
      FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status = 'draft'), '[]') ELSE '[]' END,
    'can_payroll', hr.can_run_payroll(p_tenant));
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['projects.fish_quotas','projects.fish_certificates','projects.fish_auction_imports','projects.fish_vms_positions'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'projects' AND p.proname IN ('fish_quota_used','fish_quota_save','fish_quota_remove','fish_catch_trace','fish_certificate_issue',
      'fish_certificate_get','fish_trace','fish_auction_import','fish_vms_take','fish_vms_import','fish_crew_link','fish_trip_to_payroll','fishing_more')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname IN ('fish_quota_used','fish_vms_take') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
