-- 360: Fleet and logistics, the rest of the pack
--   Fuel expense account choice, fuel card statement import (CSV rows), multi-drop route ordering,
--   trailers, load planning and trailer moves, telematics and tachograph data (push link + CSV import).
-- Builds on 191b (field.fuel_logs, field.trips, field.driver_shifts, field.fleet_settings).

-- ============ Settings ============
ALTER TABLE field.fleet_settings ADD COLUMN IF NOT EXISTS fuel_account_id uuid REFERENCES accounting.accounts(id);
ALTER TABLE field.fleet_settings ADD COLUMN IF NOT EXISTS feed_token text;
CREATE UNIQUE INDEX IF NOT EXISTS fleet_settings_feed_token ON field.fleet_settings (feed_token) WHERE feed_token IS NOT NULL;
ALTER TABLE field.fuel_logs ADD COLUMN IF NOT EXISTS card_ref text;
ALTER TABLE field.fuel_logs ADD COLUMN IF NOT EXISTS import_key text;
CREATE UNIQUE INDEX IF NOT EXISTS fuel_logs_import_key ON field.fuel_logs (tenant_id, import_key) WHERE import_key IS NOT NULL;
ALTER TABLE field.vehicles ADD COLUMN IF NOT EXISTS max_payload_kg numeric(10,1);

-- ============ Tables ============
CREATE TABLE IF NOT EXISTS field.trip_stops (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL REFERENCES field.trips(id) ON DELETE CASCADE,
  seq int NOT NULL,
  label text NOT NULL,
  address text,
  lat numeric(9,6) CHECK (lat IS NULL OR lat BETWEEN -90 AND 90),
  lng numeric(9,6) CHECK (lng IS NULL OR lng BETWEEN -180 AND 180),
  is_depot boolean NOT NULL DEFAULT false,
  notes text,
  done_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS trip_stops_idx ON field.trip_stops (trip_id, seq);

CREATE TABLE IF NOT EXISTS field.trailers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL,
  kind text NOT NULL DEFAULT 'box' CHECK (kind IN ('box','curtain','flatbed','reefer','tanker','container','other')),
  max_payload_kg numeric(10,1) CHECK (max_payload_kg IS NULL OR max_payload_kg > 0),
  max_volume_m3 numeric(8,2) CHECK (max_volume_m3 IS NULL OR max_volume_m3 > 0),
  max_pallets int CHECK (max_pallets IS NULL OR max_pallets > 0),
  status text NOT NULL DEFAULT 'available' CHECK (status IN ('available','in_use','repair','retired')),
  vehicle_id uuid REFERENCES field.vehicles(id) ON DELETE SET NULL,
  location text,
  next_inspection date,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);

CREATE TABLE IF NOT EXISTS field.trailer_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trailer_id uuid NOT NULL REFERENCES field.trailers(id) ON DELETE CASCADE,
  event text NOT NULL CHECK (event IN ('hooked','dropped','moved','repair','back')),
  vehicle_id uuid REFERENCES field.vehicles(id) ON DELETE SET NULL,
  trip_id uuid REFERENCES field.trips(id) ON DELETE SET NULL,
  location text,
  at timestamptz NOT NULL DEFAULT now(),
  created_by uuid
);
CREATE INDEX IF NOT EXISTS trailer_moves_idx ON field.trailer_moves (trailer_id, at DESC);

ALTER TABLE field.trips ADD COLUMN IF NOT EXISTS trailer_id uuid REFERENCES field.trailers(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS field.trip_loads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL REFERENCES field.trips(id) ON DELETE CASCADE,
  stop_id uuid REFERENCES field.trip_stops(id) ON DELETE SET NULL,
  description text NOT NULL,
  weight_kg numeric(10,1) NOT NULL DEFAULT 0 CHECK (weight_kg >= 0),
  volume_m3 numeric(8,2) NOT NULL DEFAULT 0 CHECK (volume_m3 >= 0),
  pallets int NOT NULL DEFAULT 0 CHECK (pallets >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS trip_loads_idx ON field.trip_loads (trip_id);

CREATE TABLE IF NOT EXISTS field.telematics_readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  read_at timestamptz NOT NULL,
  odometer_km int CHECK (odometer_km IS NULL OR odometer_km >= 0),
  lat numeric(9,6), lng numeric(9,6),
  speed_kmh numeric(6,1),
  engine_hours numeric(10,1),
  driving_minutes int,
  source text NOT NULL DEFAULT 'csv',
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (vehicle_id, read_at)
);

CREATE TABLE IF NOT EXISTS field.tacho_activities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  driver_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  vehicle_id uuid REFERENCES field.vehicles(id) ON DELETE SET NULL,
  activity text NOT NULL CHECK (activity IN ('drive','work','available','rest')),
  started_at timestamptz NOT NULL,
  ended_at timestamptz NOT NULL,
  source text NOT NULL DEFAULT 'csv',
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ended_at > started_at),
  UNIQUE (driver_id, started_at, activity)
);
CREATE INDEX IF NOT EXISTS tacho_idx ON field.tacho_activities (tenant_id, driver_id, started_at DESC);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['trip_stops','trailers','trailer_moves','trip_loads','telematics_readings','tacho_activities'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_read ON field.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()))', t);
    EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t);
  END LOOP;
END $$;

-- ============ Fuel: expense account and fuel card import ============
CREATE OR REPLACE FUNCTION field.save_fuel_account(p_tenant uuid, p_account uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF p_account IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose an expense account';
  END IF;
  INSERT INTO field.fleet_settings (tenant_id, fuel_account_id) VALUES (p_tenant, p_account)
  ON CONFLICT (tenant_id) DO UPDATE SET fuel_account_id = excluded.fuel_account_id, updated_at = now();
END $$;

-- Same as before, but fuel posts to the account chosen in settings (or one passed in), and keeps the card reference
CREATE OR REPLACE FUNCTION field.log_fuel(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.vehicles; saved UUID; v_exp UUID; v_km INT := nullif(p_data->>'odometer_km', '')::int;
  v_date DATE := coalesce(nullif(p_data->>'fill_date', '')::date, current_date); v_cost NUMERIC := coalesce(nullif(p_data->>'cost', '')::numeric, 0);
  v_litres NUMERIC := nullif(p_data->>'litres', '')::numeric; v_prev INT; v_acct uuid;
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
    v_acct := coalesce(nullif(p_data->>'account_id', '')::uuid, (SELECT fuel_account_id FROM field.fleet_settings WHERE tenant_id = p_tenant));
    IF v_acct IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant AND type = 'expense') THEN
      RAISE EXCEPTION 'Choose an expense account for fuel';
    END IF;
    INSERT INTO accounting.expenses (tenant_id, amount, category, description, expense_date, account_id)
      VALUES (p_tenant, v_cost, 'Fuel', left('Fuel for ' || v.registration || coalesce(', ' || nullif(btrim(p_data->>'station'), ''), ''), 500), v_date, v_acct)
      RETURNING id INTO v_exp;
  END IF;
  INSERT INTO field.fuel_logs (tenant_id, vehicle_id, fill_date, odometer_km, litres, cost, full_tank, station, expense_id, card_ref, import_key, created_by)
    VALUES (p_tenant, v.id, v_date, v_km, v_litres, v_cost, coalesce((p_data->>'full_tank')::boolean, true), nullif(btrim(p_data->>'station'), ''), v_exp,
      nullif(btrim(p_data->>'card_ref'), ''), nullif(btrim(p_data->>'import_key'), ''), auth.uid())
    RETURNING id INTO saved;
  UPDATE field.vehicles SET odometer_km = greatest(odometer_km, v_km) WHERE id = v.id;
  RETURN saved;
END $$;

-- Import a fuel card statement. p_rows: [{date, registration, litres, amount, odometer_km, station, card}]
-- Rows already imported (same date, card, registration, litres, amount) are skipped. Rows that fail are returned with the reason.
CREATE OR REPLACE FUNCTION field.import_fuel_card(p_tenant uuid, p_rows jsonb, p_post boolean, p_account uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; n int := 0; skipped int := 0; problems jsonb := '[]'; v_id uuid; k text; i int := 0; v_km int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 2000 THEN RAISE EXCEPTION 'Import up to 2,000 rows at a time'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x ORDER BY x->>'date', nullif(x->>'odometer_km', '')::numeric NULLS LAST LOOP
    i := i + 1;
    SELECT id INTO v_id FROM field.vehicles WHERE tenant_id = p_tenant
      AND upper(regexp_replace(registration, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(coalesce(r->>'registration', ''), '[^A-Za-z0-9]', '', 'g'));
    IF v_id IS NULL THEN problems := problems || jsonb_build_object('row', r, 'reason', 'No vehicle with registration ' || coalesce(r->>'registration', '(blank)')); CONTINUE; END IF;
    k := md5(concat_ws('|', r->>'date', r->>'card', r->>'registration', r->>'litres', r->>'amount'));
    IF EXISTS (SELECT 1 FROM field.fuel_logs WHERE tenant_id = p_tenant AND import_key = k) THEN skipped := skipped + 1; CONTINUE; END IF;
    -- No odometer on the statement: keep the last known reading so cost per km still works
    v_km := coalesce(nullif(r->>'odometer_km', '')::numeric::int, (SELECT odometer_km FROM field.vehicles WHERE id = v_id));
    BEGIN
      PERFORM field.log_fuel(p_tenant, jsonb_build_object('vehicle_id', v_id, 'fill_date', r->>'date', 'odometer_km', v_km,
        'litres', r->>'litres', 'cost', r->>'amount', 'station', r->>'station', 'card_ref', r->>'card', 'import_key', k,
        'post_to_books', coalesce(p_post, false), 'account_id', p_account));
      n := n + 1;
    EXCEPTION WHEN raise_exception OR invalid_text_representation OR datetime_field_overflow OR invalid_datetime_format THEN
      problems := problems || jsonb_build_object('row', r, 'reason', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('imported', n, 'already_there', skipped, 'problems', problems);
END $$;

-- ============ Multi-drop routes ============
CREATE OR REPLACE FUNCTION field.km_between(a_lat numeric, a_lng numeric, b_lat numeric, b_lng numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT round((6371 * 2 * asin(sqrt(power(sin(radians(b_lat - a_lat) / 2), 2) +
    cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2))))::numeric, 2)
$$;

-- p_stops: [{label, address, lat, lng, is_depot, notes}] replaces the trip's stops in the order given
CREATE OR REPLACE FUNCTION field.save_trip_stops(p_tenant uuid, p_trip uuid, p_stops jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant AND status IN ('planned','done')) THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_stops, '[]')) s WHERE coalesce(btrim(s->>'label'), '') = '') THEN RAISE EXCEPTION 'Each stop needs a name'; END IF;
  DELETE FROM field.trip_stops WHERE trip_id = p_trip;
  INSERT INTO field.trip_stops (tenant_id, trip_id, seq, label, address, lat, lng, is_depot, notes)
    SELECT p_tenant, p_trip, n, btrim(s->>'label'), nullif(btrim(s->>'address'), ''), nullif(s->>'lat', '')::numeric, nullif(s->>'lng', '')::numeric,
      coalesce((s->>'is_depot')::boolean, false), nullif(btrim(s->>'notes'), '')
    FROM jsonb_array_elements(coalesce(p_stops, '[]')) WITH ORDINALITY x(s, n);
  RETURN field.trip_route(p_tenant, p_trip);
END $$;

CREATE OR REPLACE FUNCTION field.trip_route(p_tenant uuid, p_trip uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object('trip_id', p_trip,
    'stops', coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.seq) FROM field.trip_stops s WHERE s.trip_id = p_trip AND s.tenant_id = p_tenant), '[]'),
    'km', (SELECT coalesce(sum(field.km_between(a.lat, a.lng, b.lat, b.lng)), 0) FROM field.trip_stops a
           JOIN field.trip_stops b ON b.trip_id = a.trip_id AND b.seq = a.seq + 1 WHERE a.trip_id = p_trip AND a.tenant_id = p_tenant));
END $$;

-- Reorder the stops for the shortest straight-line route: nearest next stop, then 2-opt swaps.
-- The first stop stays first (the depot or start). A depot marked at the end stays last (round trip).
CREATE OR REPLACE FUNCTION field.optimise_trip_route(p_tenant uuid, p_trip uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE ids uuid[]; la numeric[]; lo numeric[]; n int; ord int[]; used boolean[]; cur int; best int; bd numeric; d numeric;
  improved boolean; i int; j int; k int; fixed_end boolean; last_idx int; before numeric; after numeric; tmp int[]; dist0 numeric; dist1 numeric;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF EXISTS (SELECT 1 FROM field.trip_stops WHERE trip_id = p_trip AND (lat IS NULL OR lng IS NULL)) THEN
    RAISE EXCEPTION 'Every stop needs a map position (latitude and longitude) before the route can be ordered';
  END IF;
  SELECT array_agg(id ORDER BY seq), array_agg(s.lat ORDER BY seq), array_agg(s.lng ORDER BY seq) INTO ids, la, lo FROM field.trip_stops s WHERE trip_id = p_trip;
  n := coalesce(array_length(ids, 1), 0);
  IF n < 3 THEN RETURN field.trip_route(p_tenant, p_trip); END IF;
  fixed_end := (SELECT is_depot FROM field.trip_stops WHERE id = ids[n]) AND n > 3;
  last_idx := CASE WHEN fixed_end THEN n - 1 ELSE n END;
  SELECT (field.trip_route(p_tenant, p_trip)->>'km')::numeric INTO before;
  -- nearest neighbour
  ord := ARRAY[1]; used := array_fill(false, ARRAY[n]); used[1] := true; cur := 1;
  IF fixed_end THEN used[n] := true; END IF;
  FOR k IN 2..last_idx LOOP
    best := NULL; bd := NULL;
    FOR i IN 1..n LOOP
      IF NOT used[i] THEN
        d := field.km_between(la[cur], lo[cur], la[i], lo[i]);
        IF bd IS NULL OR d < bd THEN bd := d; best := i; END IF;
      END IF;
    END LOOP;
    ord := ord || best; used[best] := true; cur := best;
  END LOOP;
  IF fixed_end THEN ord := ord || n; END IF;
  -- 2-opt (keep the first stop, and the last when it is a fixed depot)
  improved := true; k := 0;
  WHILE improved AND k < 50 LOOP
    improved := false; k := k + 1;
    FOR i IN 2..(array_length(ord, 1) - 2) LOOP
      FOR j IN (i + 1)..(array_length(ord, 1) - CASE WHEN fixed_end THEN 1 ELSE 0 END) LOOP
        IF j = array_length(ord, 1) THEN
          dist0 := field.km_between(la[ord[i-1]], lo[ord[i-1]], la[ord[i]], lo[ord[i]]);
          dist1 := field.km_between(la[ord[i-1]], lo[ord[i-1]], la[ord[j]], lo[ord[j]]);
        ELSE
          dist0 := field.km_between(la[ord[i-1]], lo[ord[i-1]], la[ord[i]], lo[ord[i]]) + field.km_between(la[ord[j]], lo[ord[j]], la[ord[j+1]], lo[ord[j+1]]);
          dist1 := field.km_between(la[ord[i-1]], lo[ord[i-1]], la[ord[j]], lo[ord[j]]) + field.km_between(la[ord[i]], lo[ord[i]], la[ord[j+1]], lo[ord[j+1]]);
        END IF;
        IF dist1 + 0.001 < dist0 THEN
          tmp := ord[1:i-1] || (SELECT array_agg(ord[x] ORDER BY x DESC) FROM generate_series(i, j) x) || coalesce(ord[j+1:], '{}'::int[]);
          ord := tmp; improved := true;
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
  -- write the new order (shift first to avoid clashes)
  UPDATE field.trip_stops SET seq = seq + 10000 WHERE trip_id = p_trip;
  FOR k IN 1..array_length(ord, 1) LOOP
    UPDATE field.trip_stops SET seq = k WHERE id = ids[ord[k]];
  END LOOP;
  SELECT (field.trip_route(p_tenant, p_trip)->>'km')::numeric INTO after;
  RETURN field.trip_route(p_tenant, p_trip) || jsonb_build_object('km_before', before, 'km_saved', round(before - after, 2));
END $$;

CREATE OR REPLACE FUNCTION field.stop_done(p_tenant uuid, p_stop uuid, p_done boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  UPDATE field.trip_stops SET done_at = CASE WHEN p_done THEN now() END WHERE id = p_stop AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Stop not found'; END IF;
END $$;

-- ============ Trailers and load planning ============
CREATE OR REPLACE FUNCTION field.save_trailer(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF coalesce(btrim(p_data->>'code'), '') = '' THEN RAISE EXCEPTION 'Enter the trailer number'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.trailers (tenant_id, code, kind, max_payload_kg, max_volume_m3, max_pallets, location, next_inspection, notes)
      VALUES (p_tenant, upper(btrim(p_data->>'code')), coalesce(nullif(p_data->>'kind', ''), 'box'), nullif(p_data->>'max_payload_kg', '')::numeric,
        nullif(p_data->>'max_volume_m3', '')::numeric, nullif(p_data->>'max_pallets', '')::int, nullif(btrim(p_data->>'location'), ''),
        nullif(p_data->>'next_inspection', '')::date, nullif(btrim(p_data->>'notes'), ''))
      RETURNING id INTO saved;
  ELSE
    UPDATE field.trailers SET code = upper(btrim(p_data->>'code')), kind = coalesce(nullif(p_data->>'kind', ''), kind),
      max_payload_kg = nullif(p_data->>'max_payload_kg', '')::numeric, max_volume_m3 = nullif(p_data->>'max_volume_m3', '')::numeric,
      max_pallets = nullif(p_data->>'max_pallets', '')::int, next_inspection = nullif(p_data->>'next_inspection', '')::date,
      status = coalesce(nullif(p_data->>'status', ''), status), notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Trailer not found'; END IF;
  END IF;
  RETURN saved;
EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'There is already a trailer with that number';
END $$;

-- Hook a trailer to a truck, drop it somewhere, or send it for repair. Keeps a history.
CREATE OR REPLACE FUNCTION field.move_trailer(p_tenant uuid, p_trailer uuid, p_event text, p_vehicle uuid, p_location text, p_trip uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t field.trailers; saved uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO t FROM field.trailers WHERE id = p_trailer AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trailer not found'; END IF;
  IF p_event NOT IN ('hooked','dropped','moved','repair','back') THEN RAISE EXCEPTION 'Choose hooked, dropped, moved, repair or back'; END IF;
  IF p_event = 'hooked' THEN
    IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = p_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the truck'; END IF;
    IF t.status IN ('repair','retired') THEN RAISE EXCEPTION 'Trailer % is %', t.code, t.status; END IF;
    IF EXISTS (SELECT 1 FROM field.trailers WHERE vehicle_id = p_vehicle AND id <> t.id) THEN RAISE EXCEPTION 'That truck already has a trailer hooked'; END IF;
  END IF;
  IF p_trip IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Trip not found'; END IF;
  UPDATE field.trailers SET
    vehicle_id = CASE WHEN p_event = 'hooked' THEN p_vehicle WHEN p_event IN ('dropped','repair') THEN NULL ELSE vehicle_id END,
    status = CASE p_event WHEN 'hooked' THEN 'in_use' WHEN 'dropped' THEN 'available' WHEN 'repair' THEN 'repair' WHEN 'back' THEN 'available' ELSE status END,
    location = coalesce(nullif(btrim(p_location), ''), location)
  WHERE id = t.id;
  IF p_trip IS NOT NULL AND p_event = 'hooked' THEN UPDATE field.trips SET trailer_id = t.id WHERE id = p_trip; END IF;
  INSERT INTO field.trailer_moves (tenant_id, trailer_id, event, vehicle_id, trip_id, location, created_by)
    VALUES (p_tenant, t.id, p_event, p_vehicle, p_trip, nullif(btrim(p_location), ''), auth.uid()) RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Put the load on a trip (replaces it) and check it against the trailer and truck limits.
CREATE OR REPLACE FUNCTION field.plan_load(p_tenant uuid, p_trip uuid, p_trailer uuid, p_items jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tr field.trips; tl field.trailers;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO tr FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  IF tr.status IN ('invoiced','cancelled') THEN RAISE EXCEPTION 'This trip is closed'; END IF;
  IF p_trailer IS NOT NULL THEN
    SELECT * INTO tl FROM field.trailers WHERE id = p_trailer AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Trailer not found'; END IF;
    IF tl.status IN ('repair','retired') THEN RAISE EXCEPTION 'Trailer % is %', tl.code, tl.status; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_items, '[]')) i WHERE coalesce(btrim(i->>'description'), '') = '') THEN RAISE EXCEPTION 'Each item needs a description'; END IF;
  UPDATE field.trips SET trailer_id = p_trailer WHERE id = tr.id;
  DELETE FROM field.trip_loads WHERE trip_id = tr.id;
  INSERT INTO field.trip_loads (tenant_id, trip_id, stop_id, description, weight_kg, volume_m3, pallets)
    SELECT p_tenant, tr.id, (SELECT id FROM field.trip_stops s WHERE s.id = nullif(i->>'stop_id', '')::uuid AND s.trip_id = tr.id),
      btrim(i->>'description'), coalesce(nullif(i->>'weight_kg', '')::numeric, 0), coalesce(nullif(i->>'volume_m3', '')::numeric, 0), coalesce(nullif(i->>'pallets', '')::int, 0)
    FROM jsonb_array_elements(coalesce(p_items, '[]')) i;
  RETURN field.load_check(p_tenant, tr.id);
END $$;

CREATE OR REPLACE FUNCTION field.load_check(p_tenant uuid, p_trip uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE tr field.trips; tl field.trailers; w numeric; vol numeric; pal int; warn text[] := '{}'; truck_max numeric;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO tr FROM field.trips WHERE id = p_trip AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;
  SELECT * INTO tl FROM field.trailers WHERE id = tr.trailer_id;
  SELECT max_payload_kg INTO truck_max FROM field.vehicles WHERE id = tr.vehicle_id;
  SELECT coalesce(sum(weight_kg), 0), coalesce(sum(volume_m3), 0), coalesce(sum(pallets), 0) INTO w, vol, pal FROM field.trip_loads WHERE trip_id = tr.id;
  IF tl.max_payload_kg IS NOT NULL AND w > tl.max_payload_kg THEN warn := warn || format('%s kg is over the trailer limit of %s kg', w, tl.max_payload_kg); END IF;
  IF tl.id IS NULL AND truck_max IS NOT NULL AND w > truck_max THEN warn := warn || format('%s kg is over the truck limit of %s kg', w, truck_max); END IF;
  IF tl.max_volume_m3 IS NOT NULL AND vol > tl.max_volume_m3 THEN warn := warn || format('%s m3 is more than the trailer holds (%s m3)', vol, tl.max_volume_m3); END IF;
  IF tl.max_pallets IS NOT NULL AND pal > tl.max_pallets THEN warn := warn || format('%s pallets, the trailer takes %s', pal, tl.max_pallets); END IF;
  RETURN jsonb_build_object('trip_id', tr.id, 'trailer', tl.code, 'weight_kg', w, 'volume_m3', vol, 'pallets', pal,
    'weight_pct', CASE WHEN coalesce(tl.max_payload_kg, truck_max) > 0 THEN round(100 * w / coalesce(tl.max_payload_kg, truck_max)) END,
    'volume_pct', CASE WHEN tl.max_volume_m3 > 0 THEN round(100 * vol / tl.max_volume_m3) END,
    'fits', array_length(warn, 1) IS NULL, 'warnings', to_jsonb(warn),
    'items', coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.created_at) FROM field.trip_loads l WHERE l.trip_id = tr.id), '[]'));
END $$;

-- ============ Telematics and tachograph data ============
CREATE OR REPLACE FUNCTION field.fleet_feed_token(p_tenant uuid, p_new boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tok text;
BEGIN
  PERFORM field.require_manager(p_tenant);
  SELECT feed_token INTO tok FROM field.fleet_settings WHERE tenant_id = p_tenant;
  IF tok IS NULL OR p_new THEN
    tok := encode(extensions.gen_random_bytes(24), 'hex');
    INSERT INTO field.fleet_settings (tenant_id, feed_token) VALUES (p_tenant, tok)
    ON CONFLICT (tenant_id) DO UPDATE SET feed_token = excluded.feed_token, updated_at = now();
  END IF;
  RETURN tok;
END $$;

-- Shared by the push link and the CSV import. rows: [{registration, read_at, odometer_km, lat, lng, speed_kmh, engine_hours, driving_minutes}]
CREATE OR REPLACE FUNCTION field.telematics_write(p_tenant uuid, p_rows jsonb, p_source text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; v uuid; n int := 0; bad jsonb := '[]';
BEGIN
  IF jsonb_typeof(p_rows) <> 'array' THEN RAISE EXCEPTION 'Send a list of readings'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Send up to 5,000 readings at a time'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    SELECT id INTO v FROM field.vehicles WHERE tenant_id = p_tenant
      AND upper(regexp_replace(registration, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(coalesce(r->>'registration', ''), '[^A-Za-z0-9]', '', 'g'));
    IF v IS NULL THEN bad := bad || jsonb_build_object('row', r, 'reason', 'Unknown vehicle'); CONTINUE; END IF;
    BEGIN
      INSERT INTO field.telematics_readings (tenant_id, vehicle_id, read_at, odometer_km, lat, lng, speed_kmh, engine_hours, driving_minutes, source)
        VALUES (p_tenant, v, (r->>'read_at')::timestamptz, nullif(r->>'odometer_km', '')::numeric::int, nullif(r->>'lat', '')::numeric, nullif(r->>'lng', '')::numeric,
          nullif(r->>'speed_kmh', '')::numeric, nullif(r->>'engine_hours', '')::numeric, nullif(r->>'driving_minutes', '')::int, p_source)
        ON CONFLICT (vehicle_id, read_at) DO NOTHING;
      IF FOUND THEN n := n + 1; END IF;
      IF nullif(r->>'odometer_km', '') IS NOT NULL THEN
        UPDATE field.vehicles SET odometer_km = greatest(coalesce(odometer_km, 0), (r->>'odometer_km')::numeric::int) WHERE id = v;
      END IF;
    EXCEPTION WHEN others THEN bad := bad || jsonb_build_object('row', r, 'reason', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('saved', n, 'problems', bad);
END $$;

CREATE OR REPLACE FUNCTION field.import_telematics(p_tenant uuid, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  RETURN field.telematics_write(p_tenant, p_rows, 'csv');
END $$;

-- Called by a tracker platform with the company's secret feed key (no login)
CREATE OR REPLACE FUNCTION field.telematics_push(p_key text, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t uuid;
BEGIN
  SELECT tenant_id INTO t FROM field.fleet_settings WHERE feed_token = p_key AND length(p_key) >= 32;
  IF t IS NULL THEN RAISE EXCEPTION 'Unknown feed key'; END IF;
  RETURN field.telematics_write(t, p_rows, 'push');
END $$;

-- Tachograph activity rows exported from the company's tachograph analysis tool.
-- rows: [{driver, registration, activity (drive/work/available/rest), start, end}]. Drivers are matched by name.
CREATE OR REPLACE FUNCTION field.import_tacho(p_tenant uuid, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; d uuid; v uuid; n int := 0; bad jsonb := '[]'; act text;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    SELECT id INTO d FROM field.technicians WHERE tenant_id = p_tenant AND lower(display_name) = lower(btrim(coalesce(r->>'driver', ''))) LIMIT 1;
    IF d IS NULL THEN bad := bad || jsonb_build_object('row', r, 'reason', 'No driver called ' || coalesce(r->>'driver', '(blank)')); CONTINUE; END IF;
    SELECT id INTO v FROM field.vehicles WHERE tenant_id = p_tenant
      AND upper(regexp_replace(registration, '[^A-Za-z0-9]', '', 'g')) = upper(regexp_replace(coalesce(r->>'registration', ''), '[^A-Za-z0-9]', '', 'g'));
    act := lower(btrim(coalesce(r->>'activity', '')));
    act := CASE WHEN act IN ('drive','driving') THEN 'drive' WHEN act IN ('work','other work') THEN 'work' WHEN act IN ('available','poa') THEN 'available'
      WHEN act IN ('rest','break','break/rest') THEN 'rest' END;
    IF act IS NULL THEN bad := bad || jsonb_build_object('row', r, 'reason', 'Activity must be drive, work, available or rest'); CONTINUE; END IF;
    BEGIN
      INSERT INTO field.tacho_activities (tenant_id, driver_id, vehicle_id, activity, started_at, ended_at)
        VALUES (p_tenant, d, v, act, (r->>'start')::timestamptz, (r->>'end')::timestamptz) ON CONFLICT DO NOTHING;
      IF FOUND THEN n := n + 1; END IF;
    EXCEPTION WHEN others THEN bad := bad || jsonb_build_object('row', r, 'reason', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('imported', n, 'problems', bad);
END $$;

-- Daily driving and longest stint per driver from tachograph rows, checked against the company's own limits
CREATE OR REPLACE FUNCTION field.tacho_summary(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.fleet_settings;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO s FROM field.fleet_settings WHERE tenant_id = p_tenant;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x.on_day DESC, x.driver) FROM (
    SELECT d.display_name AS driver, a.started_at::date AS on_day,
      round(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'drive') / 3600, 2) AS drive_hours,
      round(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'work') / 3600, 2) AS work_hours,
      round(sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'rest') / 3600, 2) AS rest_hours,
      CASE WHEN s.max_drive_hours_day IS NOT NULL AND sum(extract(epoch FROM a.ended_at - a.started_at)) FILTER (WHERE a.activity = 'drive') / 3600 > s.max_drive_hours_day
        THEN 'Over your daily driving limit of ' || s.max_drive_hours_day || ' hours' END problem
    FROM field.tacho_activities a JOIN field.technicians d ON d.id = a.driver_id
    WHERE a.tenant_id = p_tenant AND a.started_at::date BETWEEN coalesce(p_from, current_date - 28) AND coalesce(p_to, current_date)
    GROUP BY d.display_name, a.started_at::date) x), '[]');
END $$;

-- Everything the new fleet tools screen needs
CREATE OR REPLACE FUNCTION field.fleet_tools(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_set field.fleet_settings; v_role text;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT * INTO v_set FROM field.fleet_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner','admin'),
    'fuel_account_id', v_set.fuel_account_id,
    'has_feed_key', v_set.feed_token IS NOT NULL,
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', code || ' ' || name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'expense' AND is_active), '[]'),
    'vehicles', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', registration, 'max_payload_kg', max_payload_kg) ORDER BY registration) FROM field.vehicles WHERE tenant_id = p_tenant), '[]'),
    'trips', coalesce((SELECT jsonb_agg(x ORDER BY x.trip_date DESC) FROM (
      SELECT t.id, t.trip_date, t.origin, t.destination, t.status, v.registration, tl.code trailer,
        (SELECT count(*) FROM field.trip_stops s WHERE s.trip_id = t.id) stops,
        (SELECT coalesce(sum(weight_kg), 0) FROM field.trip_loads l WHERE l.trip_id = t.id) load_kg,
        t.trip_date::text || ' ' || v.registration || coalesce(' ' || t.origin || ' to ' || t.destination, '') label
      FROM field.trips t JOIN field.vehicles v ON v.id = t.vehicle_id LEFT JOIN field.trailers tl ON tl.id = t.trailer_id
      WHERE t.tenant_id = p_tenant AND t.status IN ('planned','done') ORDER BY t.trip_date DESC LIMIT 100) x), '[]'),
    'trailers', coalesce((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('truck', v.registration,
        'last_move', (SELECT to_jsonb(m) FROM field.trailer_moves m WHERE m.trailer_id = t.id ORDER BY m.at DESC LIMIT 1)) ORDER BY t.code)
      FROM field.trailers t LEFT JOIN field.vehicles v ON v.id = t.vehicle_id WHERE t.tenant_id = p_tenant), '[]'),
    'fuel_imports', coalesce((SELECT jsonb_agg(x ORDER BY x.fill_date DESC) FROM (
      SELECT f.fill_date, v.registration, f.litres, f.cost, f.card_ref, f.station, f.expense_id IS NOT NULL in_books
      FROM field.fuel_logs f JOIN field.vehicles v ON v.id = f.vehicle_id WHERE f.tenant_id = p_tenant AND f.import_key IS NOT NULL
      ORDER BY f.fill_date DESC LIMIT 100) x), '[]'),
    'readings', coalesce((SELECT jsonb_agg(x ORDER BY x.read_at DESC) FROM (
      SELECT r.read_at, v.registration, r.odometer_km, r.lat, r.lng, r.speed_kmh, r.source
      FROM field.telematics_readings r JOIN field.vehicles v ON v.id = r.vehicle_id WHERE r.tenant_id = p_tenant ORDER BY r.read_at DESC LIMIT 100) x), '[]'),
    'tacho', field.tacho_summary(p_tenant, current_date - 28, current_date));
END $$;

-- ============ Grants ============
REVOKE ALL ON FUNCTION field.km_between(numeric,numeric,numeric,numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION field.telematics_write(uuid,jsonb,text) FROM PUBLIC, anon, authenticated;
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.save_fuel_account(uuid,uuid)','field.log_fuel(uuid,jsonb)','field.import_fuel_card(uuid,jsonb,boolean,uuid)',
    'field.save_trip_stops(uuid,uuid,jsonb)','field.trip_route(uuid,uuid)','field.optimise_trip_route(uuid,uuid)','field.stop_done(uuid,uuid,boolean)',
    'field.save_trailer(uuid,uuid,jsonb)','field.move_trailer(uuid,uuid,text,uuid,text,uuid)','field.plan_load(uuid,uuid,uuid,jsonb)','field.load_check(uuid,uuid)',
    'field.fleet_feed_token(uuid,boolean)','field.import_telematics(uuid,jsonb)','field.import_tacho(uuid,jsonb)','field.tacho_summary(uuid,date,date)',
    'field.fleet_tools(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION field.telematics_push(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION field.telematics_push(text,jsonb) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
