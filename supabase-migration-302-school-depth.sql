-- Migration 302: School pack, everything that was "coming".
--   1. Automatic timetable builder from "lessons a week" per class and subject, keeping every clash rule
--   2. Substitute teacher cover: mark a teacher away, see their lessons, cover them with a free teacher
--   3. School bus tracking: stop locations, a tracking link for the driver's phone (or any GPS tracker),
--      "bus is near" / "bus has arrived" alerts per stop, shown to staff and on the parent link
--   4. Transport fees pro-rated for students who join mid-month
--   5. Exam report cards on the parent link (the parent link now goes through the public schema)
--   6. Exam seating plans and admit cards
--   7. Online admissions with entrance tests, and enrolling an accepted child in one step
--   8. Teachers linked to HR staff records
-- RLS on, no policies: tables are reached only through the functions. Public pages use public.* functions keyed by long secrets.

-- ============================================================ 1. timetable builder
CREATE TABLE IF NOT EXISTS learning.school_tt_needs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id UUID NOT NULL REFERENCES learning.school_classes(id) ON DELETE CASCADE,
  subject_id UUID NOT NULL REFERENCES learning.school_subjects(id) ON DELETE CASCADE,
  teacher_id UUID REFERENCES learning.school_teachers(id) ON DELETE SET NULL,
  room_id UUID REFERENCES learning.school_rooms(id) ON DELETE SET NULL,
  per_week INT NOT NULL CHECK (per_week BETWEEN 1 AND 40),
  UNIQUE (class_id, subject_id)
);

CREATE OR REPLACE FUNCTION learning.school_tt_needs(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'class_id', n.class_id, 'subject_id', n.subject_id, 'teacher_id', n.teacher_id, 'room_id', n.room_id,
      'per_week', n.per_week, 'class', CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END, 'subject', s.name, 'teacher', t.name, 'room', r.name,
      'placed', (SELECT count(*) FROM learning.school_timetable x WHERE x.class_id = n.class_id AND x.subject_id = n.subject_id)) ORDER BY c.name, c.section, s.position, s.name)
    FROM learning.school_tt_needs n JOIN learning.school_classes c ON c.id = n.class_id JOIN learning.school_subjects s ON s.id = n.subject_id
    LEFT JOIN learning.school_teachers t ON t.id = n.teacher_id LEFT JOIN learning.school_rooms r ON r.id = n.room_id
    WHERE n.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION learning.school_tt_need_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_class UUID := nullif(p_data ->> 'class_id', '')::uuid; v_subject UUID := nullif(p_data ->> 'subject_id', '')::uuid;
  v_teacher UUID := nullif(p_data ->> 'teacher_id', '')::uuid; v_room UUID := nullif(p_data ->> 'room_id', '')::uuid;
  v_n INT := nullif(p_data ->> 'per_week', '')::int; v_id UUID;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF p_data ->> 'remove' = 'true' THEN
    DELETE FROM learning.school_tt_needs WHERE id = nullif(p_data ->> 'id', '')::uuid AND tenant_id = p_tenant;
    RETURN NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a class'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = v_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a subject'; END IF;
  IF v_teacher IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = v_teacher AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_room IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_rooms WHERE id = v_room AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_n IS NULL OR v_n < 1 OR v_n > 40 THEN RAISE EXCEPTION 'Lessons a week must be between 1 and 40'; END IF;
  INSERT INTO learning.school_tt_needs (tenant_id, class_id, subject_id, teacher_id, room_id, per_week)
  VALUES (p_tenant, v_class, v_subject, v_teacher, v_room, v_n)
  ON CONFLICT (class_id, subject_id) DO UPDATE SET teacher_id = EXCLUDED.teacher_id, room_id = EXCLUDED.room_id, per_week = EXCLUDED.per_week
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Fills empty slots only (lessons placed by hand stay). Rules: a class has one lesson a slot, a teacher and a room are in one place
-- at a time, a teacher's weekly limit is kept, and a subject is spread across the week (fewest lessons that day first).
CREATE OR REPLACE FUNCTION learning.school_tt_autobuild(p_tenant UUID, p_days INT DEFAULT 5, p_class UUID DEFAULT NULL, p_clear BOOLEAN DEFAULT false, p_confirm BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n RECORD; i INT; slot RECORD; placed INT := 0; short JSONB := '[]'::jsonb; v_days INT := coalesce(p_days, 5); v_left INT;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm building the timetable first'; END IF;
  IF v_days NOT BETWEEN 1 AND 7 THEN RAISE EXCEPTION 'Choose 1 to 7 school days'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_periods WHERE tenant_id = p_tenant AND NOT is_break) THEN RAISE EXCEPTION 'Add your lesson periods first'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'school_tt', 0));
  IF coalesce(p_clear, false) THEN
    DELETE FROM learning.school_timetable x USING learning.school_tt_needs n
      WHERE x.tenant_id = p_tenant AND n.class_id = x.class_id AND n.subject_id = x.subject_id AND (p_class IS NULL OR x.class_id = p_class);
  END IF;
  FOR n IN SELECT nd.*, s.name AS subject, CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END AS class,
      (SELECT count(*) FROM learning.school_tt_needs z WHERE z.teacher_id = nd.teacher_id) AS teacher_load
    FROM learning.school_tt_needs nd JOIN learning.school_subjects s ON s.id = nd.subject_id JOIN learning.school_classes c ON c.id = nd.class_id
    WHERE nd.tenant_id = p_tenant AND c.is_active AND (p_class IS NULL OR nd.class_id = p_class)
    ORDER BY teacher_load DESC, nd.per_week DESC, random()
  LOOP
    v_left := n.per_week - (SELECT count(*) FROM learning.school_timetable x WHERE x.class_id = n.class_id AND x.subject_id = n.subject_id);
    FOR i IN 1 .. greatest(v_left, 0) LOOP
      slot := NULL;
      SELECT d.day, p.id AS period_id INTO slot
      FROM generate_series(1, v_days) d(day) CROSS JOIN learning.school_periods p
      WHERE p.tenant_id = p_tenant AND NOT p.is_break
        AND NOT EXISTS (SELECT 1 FROM learning.school_timetable x WHERE x.class_id = n.class_id AND x.weekday = d.day AND x.period_id = p.id)
        AND (n.teacher_id IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_timetable x WHERE x.tenant_id = p_tenant AND x.teacher_id = n.teacher_id AND x.weekday = d.day AND x.period_id = p.id))
        AND (n.room_id IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_timetable x WHERE x.tenant_id = p_tenant AND x.room_id = n.room_id AND x.weekday = d.day AND x.period_id = p.id))
        AND (n.teacher_id IS NULL OR (SELECT t.max_periods_week FROM learning.school_teachers t WHERE t.id = n.teacher_id) IS NULL
             OR (SELECT count(*) FROM learning.school_timetable x WHERE x.teacher_id = n.teacher_id) < (SELECT t.max_periods_week FROM learning.school_teachers t WHERE t.id = n.teacher_id))
      ORDER BY (SELECT count(*) FROM learning.school_timetable x WHERE x.class_id = n.class_id AND x.subject_id = n.subject_id AND x.weekday = d.day),
               (SELECT count(*) FROM learning.school_timetable x WHERE x.class_id = n.class_id AND x.weekday = d.day), p.starts_at, d.day
      LIMIT 1;
      IF slot.period_id IS NULL THEN
        short := short || jsonb_build_array(jsonb_build_object('class', n.class, 'subject', n.subject, 'missing', v_left - i + 1));
        EXIT;
      END IF;
      INSERT INTO learning.school_timetable (tenant_id, class_id, weekday, period_id, subject_id, teacher_id, room_id, updated_by)
      VALUES (p_tenant, n.class_id, slot.day, slot.period_id, n.subject_id, n.teacher_id, n.room_id, auth.uid());
      placed := placed + 1;
    END LOOP;
  END LOOP;
  RETURN jsonb_build_object('placed', placed, 'could_not_place', short);
END $$;

-- ============================================================ 2. substitute cover
CREATE TABLE IF NOT EXISTS learning.school_teacher_absences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  teacher_id UUID NOT NULL REFERENCES learning.school_teachers(id) ON DELETE CASCADE,
  day DATE NOT NULL, reason TEXT, created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (teacher_id, day)
);
CREATE TABLE IF NOT EXISTS learning.school_cover (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  day DATE NOT NULL,
  timetable_id UUID NOT NULL REFERENCES learning.school_timetable(id) ON DELETE CASCADE,
  substitute_id UUID NOT NULL REFERENCES learning.school_teachers(id) ON DELETE CASCADE,
  set_by UUID, set_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (day, timetable_id)
);
CREATE INDEX IF NOT EXISTS school_cover_day_idx ON learning.school_cover (tenant_id, day);

-- Is a teacher free in a slot on a date (not away, not teaching, not already covering)?
CREATE OR REPLACE FUNCTION learning.school_teacher_free(p_tenant UUID, p_teacher UUID, p_day DATE, p_period UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT NOT EXISTS (SELECT 1 FROM learning.school_teacher_absences a WHERE a.teacher_id = p_teacher AND a.day = p_day)
     AND NOT EXISTS (SELECT 1 FROM learning.school_timetable x WHERE x.teacher_id = p_teacher AND x.weekday = extract(isodow FROM p_day)::int AND x.period_id = p_period)
     AND NOT EXISTS (SELECT 1 FROM learning.school_cover c JOIN learning.school_timetable x ON x.id = c.timetable_id
                     WHERE c.substitute_id = p_teacher AND c.day = p_day AND x.period_id = p_period)
     AND EXISTS (SELECT 1 FROM learning.school_teachers t WHERE t.id = p_teacher AND t.tenant_id = p_tenant AND t.is_active)
$$;

CREATE OR REPLACE FUNCTION learning.school_cover_day(p_tenant UUID, p_day DATE)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d DATE := coalesce(p_day, current_date);
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object('day', d, 'can_admin', learning.school_role(p_tenant) IN ('owner','admin'),
    'teachers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM learning.school_teachers WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'away', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'teacher_id', a.teacher_id, 'teacher', t.name, 'reason', a.reason) ORDER BY t.name)
      FROM learning.school_teacher_absences a JOIN learning.school_teachers t ON t.id = a.teacher_id WHERE a.tenant_id = p_tenant AND a.day = d), '[]'::jsonb),
    'lessons', coalesce((SELECT jsonb_agg(jsonb_build_object('timetable_id', x.id, 'period', p.name, 'starts_at', to_char(p.starts_at, 'HH24:MI'),
        'class', CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END, 'subject', s.name, 'room', r.name, 'teacher', t.name,
        'substitute_id', cv.substitute_id, 'substitute', st.name,
        'free', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'name', f.name,
            'covers_today', (SELECT count(*) FROM learning.school_cover z WHERE z.substitute_id = f.id AND z.day = d)) ORDER BY f.name)
          FROM learning.school_teachers f WHERE f.tenant_id = p_tenant AND f.id <> t.id AND learning.school_teacher_free(p_tenant, f.id, d, x.period_id)), '[]'::jsonb))
        ORDER BY p.starts_at, c.name)
      FROM learning.school_teacher_absences a JOIN learning.school_teachers t ON t.id = a.teacher_id
      JOIN learning.school_timetable x ON x.teacher_id = a.teacher_id AND x.weekday = extract(isodow FROM d)::int
      JOIN learning.school_periods p ON p.id = x.period_id JOIN learning.school_classes c ON c.id = x.class_id
      LEFT JOIN learning.school_subjects s ON s.id = x.subject_id LEFT JOIN learning.school_rooms r ON r.id = x.room_id
      LEFT JOIN learning.school_cover cv ON cv.timetable_id = x.id AND cv.day = d LEFT JOIN learning.school_teachers st ON st.id = cv.substitute_id
      WHERE a.tenant_id = p_tenant AND a.day = d), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_absence_set(p_tenant UUID, p_teacher UUID, p_day DATE, p_reason TEXT DEFAULT NULL, p_remove BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = p_teacher AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a teacher'; END IF;
  IF p_day IS NULL THEN RAISE EXCEPTION 'Choose the day'; END IF;
  IF coalesce(p_remove, false) THEN
    DELETE FROM learning.school_teacher_absences WHERE teacher_id = p_teacher AND day = p_day;
    DELETE FROM learning.school_cover c USING learning.school_timetable x WHERE c.timetable_id = x.id AND x.teacher_id = p_teacher AND c.day = p_day;
  ELSE
    INSERT INTO learning.school_teacher_absences (tenant_id, teacher_id, day, reason, created_by) VALUES (p_tenant, p_teacher, p_day, left(nullif(btrim(p_reason), ''), 300), auth.uid())
    ON CONFLICT (teacher_id, day) DO UPDATE SET reason = EXCLUDED.reason;
    -- the absent teacher can no longer cover anyone that day
    DELETE FROM learning.school_cover WHERE substitute_id = p_teacher AND day = p_day;
  END IF;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION learning.school_cover_set(p_tenant UUID, p_day DATE, p_timetable UUID, p_substitute UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x learning.school_timetable;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  SELECT * INTO x FROM learning.school_timetable WHERE id = p_timetable AND tenant_id = p_tenant;
  IF x.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF x.weekday <> extract(isodow FROM p_day)::int THEN RAISE EXCEPTION 'That lesson is not on that day'; END IF;
  DELETE FROM learning.school_cover WHERE day = p_day AND timetable_id = x.id;
  IF p_substitute IS NULL THEN RETURN jsonb_build_object('cleared', true); END IF;
  IF NOT learning.school_teacher_free(p_tenant, p_substitute, p_day, x.period_id) THEN RAISE EXCEPTION 'That teacher is not free then'; END IF;
  INSERT INTO learning.school_cover (tenant_id, day, timetable_id, substitute_id, set_by) VALUES (p_tenant, p_day, x.id, p_substitute, auth.uid());
  RETURN jsonb_build_object('success', true);
END $$;

-- Covers every uncovered lesson that day with the free teacher who has done the fewest covers that day
CREATE OR REPLACE FUNCTION learning.school_cover_auto(p_tenant UUID, p_day DATE)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l RECORD; f UUID; n INT := 0; left_over INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  FOR l IN SELECT x.* FROM learning.school_teacher_absences a JOIN learning.school_timetable x ON x.teacher_id = a.teacher_id AND x.weekday = extract(isodow FROM p_day)::int
      JOIN learning.school_periods p ON p.id = x.period_id
    WHERE a.tenant_id = p_tenant AND a.day = p_day AND NOT EXISTS (SELECT 1 FROM learning.school_cover c WHERE c.timetable_id = x.id AND c.day = p_day)
    ORDER BY p.starts_at LOOP
    SELECT t.id INTO f FROM learning.school_teachers t
      WHERE t.tenant_id = p_tenant AND t.id <> l.teacher_id AND learning.school_teacher_free(p_tenant, t.id, p_day, l.period_id)
      ORDER BY (SELECT count(*) FROM learning.school_cover z WHERE z.substitute_id = t.id AND z.day = p_day),
               (SELECT count(*) FROM learning.school_timetable z WHERE z.teacher_id = t.id AND z.weekday = l.weekday), t.name LIMIT 1;
    IF f IS NULL THEN left_over := left_over + 1; CONTINUE; END IF;
    INSERT INTO learning.school_cover (tenant_id, day, timetable_id, substitute_id, set_by) VALUES (p_tenant, p_day, l.id, f, auth.uid());
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('covered', n, 'no_one_free', left_over);
END $$;

-- ============================================================ 3. bus tracking
ALTER TABLE learning.school_route_stops ADD COLUMN IF NOT EXISTS lat NUMERIC(9,6);
ALTER TABLE learning.school_route_stops ADD COLUMN IF NOT EXISTS lng NUMERIC(9,6);
ALTER TABLE learning.school_routes ADD COLUMN IF NOT EXISTS tracker_key TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS school_routes_tracker_uq ON learning.school_routes (tracker_key) WHERE tracker_key IS NOT NULL;
CREATE TABLE IF NOT EXISTS learning.school_bus_pings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  route_id UUID NOT NULL REFERENCES learning.school_routes(id) ON DELETE CASCADE,
  lat NUMERIC(9,6) NOT NULL CHECK (lat BETWEEN -90 AND 90), lng NUMERIC(9,6) NOT NULL CHECK (lng BETWEEN -180 AND 180),
  speed_kmh NUMERIC(6,1), at TIMESTAMPTZ NOT NULL DEFAULT now(), source TEXT NOT NULL DEFAULT 'phone'
);
CREATE INDEX IF NOT EXISTS school_bus_pings_idx ON learning.school_bus_pings (route_id, at DESC);
CREATE TABLE IF NOT EXISTS learning.school_stop_alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  route_id UUID NOT NULL REFERENCES learning.school_routes(id) ON DELETE CASCADE,
  stop_id UUID NOT NULL REFERENCES learning.school_route_stops(id) ON DELETE CASCADE,
  day DATE NOT NULL, kind TEXT NOT NULL CHECK (kind IN ('near','arrived')), at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (stop_id, day, kind)
);

CREATE OR REPLACE FUNCTION learning.school_metres(lat1 NUMERIC, lng1 NUMERIC, lat2 NUMERIC, lng2 NUMERIC) RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT round((2 * 6371000 * asin(sqrt(power(sin(radians((lat2 - lat1)::float8) / 2), 2)
    + cos(radians(lat1::float8)) * cos(radians(lat2::float8)) * power(sin(radians((lng2 - lng1)::float8) / 2), 2))))::numeric, 0)
$$;

-- Records a position and raises "near" (within 1 km) and "arrived" (within 150 m) once per stop per day
CREATE OR REPLACE FUNCTION learning.school_bus_record(p_route UUID, p_lat NUMERIC, p_lng NUMERIC, p_speed NUMERIC, p_at TIMESTAMPTZ, p_source TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r learning.school_routes; s RECORD; v_at TIMESTAMPTZ := least(coalesce(p_at, now()), now()); v_day DATE; alerts JSONB := '[]'::jsonb; dist NUMERIC;
BEGIN
  SELECT * INTO r FROM learning.school_routes WHERE id = p_route;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_lat IS NULL OR p_lng IS NULL OR p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180 THEN RAISE EXCEPTION 'That is not a valid position'; END IF;
  IF v_at < now() - interval '2 days' THEN RAISE EXCEPTION 'That position is too old'; END IF;
  v_day := (v_at AT TIME ZONE coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = r.tenant_id), 'UTC'))::date;
  INSERT INTO learning.school_bus_pings (tenant_id, route_id, lat, lng, speed_kmh, at, source) VALUES (r.tenant_id, r.id, round(p_lat, 6), round(p_lng, 6), p_speed, v_at, coalesce(p_source, 'phone'));
  FOR s IN SELECT * FROM learning.school_route_stops WHERE route_id = r.id AND lat IS NOT NULL AND lng IS NOT NULL LOOP
    dist := learning.school_metres(p_lat, p_lng, s.lat, s.lng);
    IF dist <= 1000 THEN
      INSERT INTO learning.school_stop_alerts (tenant_id, route_id, stop_id, day, kind, at) VALUES (r.tenant_id, r.id, s.id, v_day, 'near', v_at) ON CONFLICT DO NOTHING;
      IF FOUND THEN alerts := alerts || jsonb_build_array(jsonb_build_object('stop', s.name, 'kind', 'near')); END IF;
    END IF;
    IF dist <= 150 THEN
      INSERT INTO learning.school_stop_alerts (tenant_id, route_id, stop_id, day, kind, at) VALUES (r.tenant_id, r.id, s.id, v_day, 'arrived', v_at) ON CONFLICT DO NOTHING;
      IF FOUND THEN alerts := alerts || jsonb_build_array(jsonb_build_object('stop', s.name, 'kind', 'arrived')); END IF;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('route', r.name, 'alerts', alerts);
END $$;

CREATE OR REPLACE FUNCTION learning.school_bus_key(p_tenant UUID, p_route UUID, p_rotate BOOLEAN DEFAULT true)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF coalesce(p_rotate, true) THEN
    UPDATE learning.school_routes SET tracker_key = replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
      WHERE id = p_route AND tenant_id = p_tenant RETURNING tracker_key INTO k;
  ELSE
    SELECT tracker_key INTO k FROM learning.school_routes WHERE id = p_route AND tenant_id = p_tenant;
  END IF;
  RETURN k;
END $$;

CREATE OR REPLACE FUNCTION learning.school_stop_place(p_tenant UUID, p_stop UUID, p_lat NUMERIC, p_lng NUMERIC)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF (p_lat IS NULL) <> (p_lng IS NULL) OR (p_lat IS NOT NULL AND (p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180)) THEN RAISE EXCEPTION 'Enter a valid latitude and longitude'; END IF;
  UPDATE learning.school_route_stops SET lat = round(p_lat, 6), lng = round(p_lng, 6) WHERE id = p_stop AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- Positions from a tracker's export file: [{lat, lng, at, speed_kmh}]
CREATE OR REPLACE FUNCTION learning.school_bus_import(p_tenant UUID, p_route UUID, p_rows JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x JSONB; n INT := 0; bad INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_routes WHERE id = p_route AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Send a list of at most 5000 positions'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) ORDER BY coalesce(nullif(value ->> 'at', ''), '') LOOP
    BEGIN
      PERFORM learning.school_bus_record(p_route, (x ->> 'lat')::numeric, coalesce(x ->> 'lng', x ->> 'lon')::numeric, nullif(x ->> 'speed_kmh', '')::numeric,
        nullif(x ->> 'at', '')::timestamptz, 'import');
      n := n + 1;
    EXCEPTION WHEN others THEN bad := bad + 1;
    END;
  END LOOP;
  RETURN jsonb_build_object('imported', n, 'skipped', bad);
END $$;

CREATE OR REPLACE FUNCTION learning.school_bus_live(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d DATE := (now() AT TIME ZONE coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = p_tenant), 'UTC'))::date;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object('can_admin', learning.school_role(p_tenant) IN ('owner','admin'),
    'routes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'vehicle', r.vehicle, 'driver', r.driver, 'has_key', r.tracker_key IS NOT NULL,
      'last', (SELECT jsonb_build_object('lat', p.lat, 'lng', p.lng, 'at', p.at, 'speed_kmh', p.speed_kmh) FROM learning.school_bus_pings p WHERE p.route_id = r.id ORDER BY p.at DESC LIMIT 1),
      'stops', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'lat', s.lat, 'lng', s.lng, 'pickup_time', to_char(s.pickup_time, 'HH24:MI'),
          'near_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = s.id AND a.day = d AND a.kind = 'near'),
          'arrived_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = s.id AND a.day = d AND a.kind = 'arrived'),
          'riders', (SELECT count(*) FROM learning.school_route_students rs WHERE rs.stop_id = s.id)) ORDER BY s.position)
        FROM learning.school_route_stops s WHERE s.route_id = r.id), '[]'::jsonb)) ORDER BY r.name)
      FROM learning.school_routes r WHERE r.tenant_id = p_tenant AND r.is_active), '[]'::jsonb));
END $$;

-- ============================================================ 4. pro-rated transport fees
CREATE OR REPLACE FUNCTION learning.school_transport_bill(p_tenant uuid, p_month date, p_confirm boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_month DATE := date_trunc('month', p_month)::date; v_end DATE; v_days INT; s RECORD; inv UUID; n INT := 0; v_total NUMERIC := 0; v_fee NUMERIC; v_note TEXT;
  no_account JSONB := '[]'::jsonb; done INT := 0; free INT := 0; prorated INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF p_month IS NULL THEN RAISE EXCEPTION 'Choose a month'; END IF;
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the transport bills first'; END IF;
  v_end := (v_month + interval '1 month' - interval '1 day')::date;
  v_days := v_end - v_month + 1;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'school_transport_bill', 0));
  FOR s IN
    SELECT rs.contact_id, rs.starts_on, k.name, k.customer_id, r.id AS route_id, r.name AS route, st.name AS stop, coalesce(st.monthly_fee, r.monthly_fee) AS fee
    FROM learning.school_route_students rs JOIN learning.school_routes r ON r.id = rs.route_id JOIN crm.contacts k ON k.id = rs.contact_id
    LEFT JOIN learning.school_route_stops st ON st.id = rs.stop_id
    WHERE rs.tenant_id = p_tenant AND r.is_active AND rs.starts_on <= v_end
    ORDER BY k.name
  LOOP
    IF EXISTS (SELECT 1 FROM learning.school_transport_bills WHERE tenant_id = p_tenant AND contact_id = s.contact_id AND month = v_month) THEN
      done := done + 1; CONTINUE;
    END IF;
    IF coalesce(s.fee, 0) <= 0 THEN free := free + 1; CONTINUE; END IF;
    IF s.customer_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = s.customer_id AND tenant_id = p_tenant AND is_active) THEN
      no_account := no_account || jsonb_build_array(s.name); CONTINUE;
    END IF;
    -- Joined during this month: charge only the days from the start date to the month end
    v_fee := s.fee; v_note := '';
    IF s.starts_on > v_month THEN
      v_fee := round(s.fee * (v_end - s.starts_on + 1) / v_days, 2);
      v_note := ', from ' || to_char(s.starts_on, 'FMDD Mon') || ' (' || (v_end - s.starts_on + 1) || ' of ' || v_days || ' days)';
      prorated := prorated + 1;
    END IF;
    IF v_fee <= 0 THEN free := free + 1; CONTINUE; END IF;
    inv := accounting.issue_invoice_from_lines(p_tenant, s.customer_id, current_date, (v_month + 9), NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', left('School transport, ' || to_char(v_month, 'FMMonth YYYY') || ': ' || s.name || ', ' || s.route || coalesce(' (' || s.stop || ')', '') || v_note, 500),
        'quantity', 1, 'unit_price', v_fee)),
      left('School transport ' || to_char(v_month, 'FMMonth YYYY') || ' for ' || s.name, 500), true);
    INSERT INTO learning.school_transport_bills (tenant_id, contact_id, month, route_id, amount, invoice_id, created_by)
    VALUES (p_tenant, s.contact_id, v_month, s.route_id, v_fee, inv, auth.uid());
    n := n + 1; v_total := v_total + v_fee;
  END LOOP;
  RETURN jsonb_build_object('month', v_month, 'invoices', n, 'total', v_total, 'already_billed', done, 'no_fee', free, 'no_fee_account', no_account, 'part_month', prorated);
END $$;

-- ============================================================ 5. exam report cards on the parent link
-- The card itself, without the staff check (used by the staff page and by the parent link)
CREATE OR REPLACE FUNCTION learning.school_exam_card_data(p_tenant uuid, p_contact uuid, p_term uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r JSONB; v_class UUID; v_rank INT; v_size INT;
BEGIN
  r := learning.school_exam_result(p_tenant, p_contact, p_term);
  SELECT en.class_id INTO v_class FROM learning.school_enrolments en JOIN learning.school_classes c ON c.id = en.class_id
    WHERE en.contact_id = p_contact AND en.tenant_id = p_tenant ORDER BY c.is_active DESC, en.enrolled_on DESC NULLS LAST LIMIT 1;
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

CREATE OR REPLACE FUNCTION learning.school_exam_card(p_tenant uuid, p_contact uuid, p_term uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN learning.school_exam_card_data(p_tenant, p_contact, p_term);
END $$;

-- The parent link: everything it showed before, plus exam report cards (only for terms the school has published,
-- the same rule as the term report card) and today's school bus for each child.
CREATE OR REPLACE FUNCTION public.school_parent_portal(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g learning.school_guardians; base JSONB; kids JSONB; d DATE;
BEGIN
  base := learning.portal_guardian(p_token);
  SELECT * INTO g FROM learning.school_guardians WHERE portal_token = p_token;
  d := (now() AT TIME ZONE coalesce((SELECT time_zone FROM scheduler.settings WHERE tenant_id = g.tenant_id), 'UTC'))::date;
  SELECT coalesce(jsonb_agg(x.child || jsonb_build_object(
      'exam_cards', coalesce((SELECT jsonb_agg(learning.school_exam_card_data(g.tenant_id, s.id, t.id) ORDER BY t.starts_on DESC NULLS LAST)
         FROM learning.school_terms t WHERE t.tenant_id = g.tenant_id
           AND EXISTS (SELECT 1 FROM learning.school_marks m WHERE m.term_id = t.id AND m.contact_id = s.id)
           AND EXISTS (SELECT 1 FROM learning.school_exam_marks em JOIN learning.school_exams e ON e.id = em.exam_id WHERE e.term_id = t.id AND em.contact_id = s.id)), '[]'::jsonb),
      'bus', (SELECT jsonb_build_object('route', r.name, 'vehicle', r.vehicle, 'driver', r.driver, 'driver_phone', r.driver_phone, 'stop', st.name,
          'pickup_time', to_char(st.pickup_time, 'HH24:MI'),
          'near_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = st.id AND a.day = d AND a.kind = 'near'),
          'arrived_at', (SELECT at FROM learning.school_stop_alerts a WHERE a.stop_id = st.id AND a.day = d AND a.kind = 'arrived'),
          'last_seen', (SELECT jsonb_build_object('lat', p.lat, 'lng', p.lng, 'at', p.at) FROM learning.school_bus_pings p WHERE p.route_id = r.id AND p.at > now() - interval '3 hours' ORDER BY p.at DESC LIMIT 1))
        FROM learning.school_route_students rs JOIN learning.school_routes r ON r.id = rs.route_id LEFT JOIN learning.school_route_stops st ON st.id = rs.stop_id
        WHERE rs.contact_id = s.id AND rs.tenant_id = g.tenant_id)) ORDER BY x.ord), '[]'::jsonb)
  INTO kids
  FROM jsonb_array_elements(base -> 'children') WITH ORDINALITY x(child, ord)
  JOIN LATERAL (SELECT k.id FROM learning.school_guardian_students gs JOIN crm.contacts k ON k.id = gs.contact_id
    WHERE gs.guardian_id = g.id AND k.name = x.child ->> 'name' ORDER BY k.id LIMIT 1) s ON true;
  RETURN base || jsonb_build_object('children', kids);
END $$;

-- ============================================================ 6. seating plans and admit cards
CREATE TABLE IF NOT EXISTS learning.school_exam_seats (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  exam_id UUID NOT NULL REFERENCES learning.school_exams(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  class_id UUID REFERENCES learning.school_classes(id) ON DELETE SET NULL,
  room_id UUID NOT NULL REFERENCES learning.school_rooms(id) ON DELETE CASCADE,
  seat_no INT NOT NULL,
  UNIQUE (exam_id, contact_id), UNIQUE (exam_id, room_id, seat_no)
);

-- Seats students of the chosen classes into the chosen rooms (room capacity = seats), mixing classes so neighbours are from different classes
CREATE OR REPLACE FUNCTION learning.school_seating_build(p_tenant UUID, p_exam UUID, p_classes UUID[], p_rooms UUID[], p_confirm BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_seats INT; v_students INT; s RECORD; i INT := 0; cap INT[]; rid UUID[]; ri INT := 1; used INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the seating plan first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_exams WHERE id = p_exam AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose an exam'; END IF;
  IF coalesce(array_length(p_classes, 1), 0) = 0 OR coalesce(array_length(p_rooms, 1), 0) = 0 THEN RAISE EXCEPTION 'Choose the classes sitting the exam and the rooms'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_rooms WHERE id = ANY (p_rooms) AND tenant_id = p_tenant AND coalesce(capacity, 0) <= 0) THEN
    RAISE EXCEPTION 'Give every chosen room a number of seats (capacity) in the timetable setup';
  END IF;
  SELECT array_agg(id ORDER BY name), array_agg(capacity ORDER BY name), sum(capacity) INTO rid, cap, v_seats
    FROM learning.school_rooms WHERE id = ANY (p_rooms) AND tenant_id = p_tenant;
  SELECT count(DISTINCT e.contact_id) INTO v_students FROM learning.school_enrolments e
    JOIN learning.school_classes c ON c.id = e.class_id WHERE e.class_id = ANY (p_classes) AND c.tenant_id = p_tenant;
  IF v_students = 0 THEN RAISE EXCEPTION 'No students are enrolled in those classes'; END IF;
  IF v_students > v_seats THEN RAISE EXCEPTION '% students but only % seats in those rooms. Add another room.', v_students, v_seats; END IF;
  DELETE FROM learning.school_exam_seats WHERE exam_id = p_exam;
  FOR s IN SELECT * FROM (SELECT DISTINCT ON (e.contact_id) e.contact_id, e.class_id,
        row_number() OVER (PARTITION BY e.class_id ORDER BY k.name) AS rn
      FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id JOIN learning.school_classes c ON c.id = e.class_id
      WHERE e.class_id = ANY (p_classes) AND c.tenant_id = p_tenant ORDER BY e.contact_id) q
    ORDER BY q.rn, q.class_id LOOP
    WHILE used >= cap[ri] LOOP ri := ri + 1; used := 0; END LOOP;
    used := used + 1;
    INSERT INTO learning.school_exam_seats (tenant_id, exam_id, contact_id, class_id, room_id, seat_no) VALUES (p_tenant, p_exam, s.contact_id, s.class_id, rid[ri], used);
    i := i + 1;
  END LOOP;
  RETURN jsonb_build_object('seated', i, 'seats', v_seats);
END $$;

CREATE OR REPLACE FUNCTION learning.school_seating(p_tenant UUID, p_exam UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e learning.school_exams;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO e FROM learning.school_exams WHERE id = p_exam AND tenant_id = p_tenant;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('school', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'exam', jsonb_build_object('id', e.id, 'name', e.name, 'held_on', e.held_on, 'max_marks', e.max_marks),
    'term', (SELECT name FROM learning.school_terms WHERE id = e.term_id),
    'subjects', coalesce((SELECT jsonb_agg(name ORDER BY position, name) FROM learning.school_subjects WHERE tenant_id = p_tenant), '[]'::jsonb),
    'seats', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', s.contact_id, 'student', k.name, 'class', CASE WHEN c.section IS NULL THEN c.name ELSE c.name || ' ' || c.section END,
        'roll_no', en.roll_no, 'room', r.name, 'room_id', r.id, 'seat_no', s.seat_no) ORDER BY r.name, s.seat_no)
      FROM learning.school_exam_seats s JOIN crm.contacts k ON k.id = s.contact_id JOIN learning.school_rooms r ON r.id = s.room_id
      LEFT JOIN learning.school_classes c ON c.id = s.class_id LEFT JOIN learning.school_enrolments en ON en.class_id = s.class_id AND en.contact_id = s.contact_id
      WHERE s.exam_id = e.id), '[]'::jsonb));
END $$;

-- ============================================================ 7. online admissions and entrance tests
CREATE TABLE IF NOT EXISTS learning.school_admission_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE,
  is_open BOOLEAN NOT NULL DEFAULT true,
  intro TEXT,
  grades TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS learning.school_applications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  child_name TEXT NOT NULL CHECK (length(child_name) BETWEEN 1 AND 200),
  date_of_birth DATE,
  applying_for TEXT,
  previous_school TEXT,
  parent_name TEXT NOT NULL CHECK (length(parent_name) BETWEEN 1 AND 200),
  email TEXT, phone TEXT, address TEXT, notes TEXT,
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new','test_booked','offered','rejected','enrolled','withdrawn')),
  test_at TIMESTAMPTZ, test_score NUMERIC(8,2), test_max NUMERIC(8,2), test_notes TEXT,
  class_id UUID REFERENCES learning.school_classes(id) ON DELETE SET NULL,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID, updated_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS school_applications_idx ON learning.school_applications (tenant_id, status, created_at DESC);

CREATE OR REPLACE FUNCTION learning.school_admissions(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object('can_admin', learning.school_role(p_tenant) IN ('owner','admin'),
    'settings', (SELECT to_jsonb(s) FROM learning.school_admission_settings s WHERE s.tenant_id = p_tenant),
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', CASE WHEN section IS NULL THEN name ELSE name || ' ' || section END) ORDER BY name, section)
      FROM learning.school_classes WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'applications', coalesce((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('class', (SELECT name FROM learning.school_classes WHERE id = a.class_id)) ORDER BY a.created_at DESC)
      FROM learning.school_applications a WHERE a.tenant_id = p_tenant AND (a.status NOT IN ('enrolled','rejected','withdrawn') OR a.created_at > now() - interval '1 year')), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_admission_settings_save(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  INSERT INTO learning.school_admission_settings (tenant_id, token, is_open, intro, grades)
  VALUES (p_tenant, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''), coalesce((p_data ->> 'is_open')::boolean, true),
    left(nullif(btrim(p_data ->> 'intro'), ''), 3000), left(nullif(btrim(p_data ->> 'grades'), ''), 1000))
  ON CONFLICT (tenant_id) DO UPDATE SET is_open = EXCLUDED.is_open, intro = EXCLUDED.intro, grades = EXCLUDED.grades, updated_at = now(),
    token = CASE WHEN p_data ->> 'new_link' = 'true' THEN EXCLUDED.token ELSE learning.school_admission_settings.token END;
  RETURN (SELECT to_jsonb(s) FROM learning.school_admission_settings s WHERE s.tenant_id = p_tenant);
END $$;

CREATE OR REPLACE FUNCTION learning.school_application_update(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a learning.school_applications; v_status TEXT;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  SELECT * INTO a FROM learning.school_applications WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status = 'enrolled' THEN RAISE EXCEPTION 'This child is already enrolled'; END IF;
  v_status := coalesce(nullif(p_data ->> 'status', ''), a.status);
  IF v_status NOT IN ('new','test_booked','offered','rejected','withdrawn') THEN RAISE EXCEPTION 'Use Enrol to enrol the child'; END IF;
  IF v_status = 'test_booked' AND coalesce(nullif(p_data ->> 'test_at', '')::timestamptz, a.test_at) IS NULL THEN RAISE EXCEPTION 'Choose when the entrance test is'; END IF;
  IF nullif(p_data ->> 'test_score', '') IS NOT NULL AND nullif(p_data ->> 'test_max', '') IS NOT NULL AND (p_data ->> 'test_score')::numeric > (p_data ->> 'test_max')::numeric THEN
    RAISE EXCEPTION 'The score can''t be more than the test is out of';
  END IF;
  UPDATE learning.school_applications SET status = v_status,
    test_at = CASE WHEN p_data ? 'test_at' THEN nullif(p_data ->> 'test_at', '')::timestamptz ELSE test_at END,
    test_score = CASE WHEN p_data ? 'test_score' THEN nullif(p_data ->> 'test_score', '')::numeric ELSE test_score END,
    test_max = CASE WHEN p_data ? 'test_max' THEN nullif(p_data ->> 'test_max', '')::numeric ELSE test_max END,
    test_notes = CASE WHEN p_data ? 'test_notes' THEN left(nullif(btrim(p_data ->> 'test_notes'), ''), 2000) ELSE test_notes END,
    updated_by = auth.uid(), updated_at = now()
  WHERE id = a.id;
  RETURN (SELECT to_jsonb(x) FROM learning.school_applications x WHERE x.id = a.id);
END $$;

-- Enrol an accepted child: student contact, class enrolment, and the parent (with their parent link) in one step
CREATE OR REPLACE FUNCTION learning.school_application_enrol(p_tenant UUID, p_id UUID, p_class UUID, p_roll_no TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a learning.school_applications; v_child UUID; v_guardian UUID;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  SELECT * INTO a FROM learning.school_applications WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status = 'enrolled' THEN RAISE EXCEPTION 'This child is already enrolled'; END IF;
  IF a.status IN ('rejected','withdrawn') THEN RAISE EXCEPTION 'This application was closed. Reopen it first.'; END IF;
  v_child := learning.school_enrol(p_tenant, p_class, jsonb_build_object('name', a.child_name, 'roll_no', p_roll_no));
  v_guardian := learning.school_save_guardian(p_tenant, jsonb_build_object('name', a.parent_name, 'email', a.email, 'phone', a.phone, 'children', jsonb_build_array(v_child)));
  UPDATE learning.school_applications SET status = 'enrolled', class_id = p_class, contact_id = v_child, updated_by = auth.uid(), updated_at = now() WHERE id = a.id;
  RETURN jsonb_build_object('student_id', v_child, 'guardian_id', v_guardian);
END $$;

-- Public: the form a parent opens from the school's website
CREATE OR REPLACE FUNCTION public.school_admission_form(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_admission_settings;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO s FROM learning.school_admission_settings WHERE token = p_token;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  RETURN jsonb_build_object('school', (SELECT name FROM public.tenants WHERE id = s.tenant_id), 'is_open', s.is_open, 'intro', s.intro,
    'grades', CASE WHEN s.grades IS NULL THEN '[]'::jsonb ELSE to_jsonb(regexp_split_to_array(s.grades, '\s*,\s*')) END);
END $$;

CREATE OR REPLACE FUNCTION public.school_apply(p_token TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_admission_settings; v_num INT; v_email TEXT := lower(nullif(btrim(p_data ->> 'email'), '')); v_phone TEXT := nullif(btrim(p_data ->> 'phone'), '');
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO s FROM learning.school_admission_settings WHERE token = p_token;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  IF NOT s.is_open THEN RAISE EXCEPTION 'Admissions are closed at the moment'; END IF;
  IF coalesce(btrim(p_data ->> 'child_name'), '') = '' OR coalesce(btrim(p_data ->> 'parent_name'), '') = '' THEN RAISE EXCEPTION 'Enter the child’s name and your name'; END IF;
  IF v_email IS NULL AND v_phone IS NULL THEN RAISE EXCEPTION 'Enter an email address or a phone number so the school can reach you'; END IF;
  IF v_email IS NOT NULL AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Check the email address'; END IF;
  -- simple flood guard: at most 5 applications an hour from the same contact, 200 an hour per school
  IF (SELECT count(*) FROM learning.school_applications WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour'
        AND (lower(email) = v_email OR phone = v_phone)) >= 5
     OR (SELECT count(*) FROM learning.school_applications WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 200 THEN
    RAISE EXCEPTION 'Too many applications just now. Please try again later.';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(s.tenant_id::text || 'school_app', 0));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM learning.school_applications WHERE tenant_id = s.tenant_id;
  INSERT INTO learning.school_applications (tenant_id, number, child_name, date_of_birth, applying_for, previous_school, parent_name, email, phone, address, notes)
  VALUES (s.tenant_id, v_num, left(btrim(p_data ->> 'child_name'), 200), nullif(p_data ->> 'date_of_birth', '')::date, left(nullif(btrim(p_data ->> 'applying_for'), ''), 100),
    left(nullif(btrim(p_data ->> 'previous_school'), ''), 200), left(btrim(p_data ->> 'parent_name'), 200), left(v_email, 200), left(v_phone, 50),
    left(nullif(btrim(p_data ->> 'address'), ''), 500), left(nullif(btrim(p_data ->> 'notes'), ''), 2000));
  RETURN jsonb_build_object('number', v_num, 'school', (SELECT name FROM public.tenants WHERE id = s.tenant_id));
END $$;

-- Public: the driver's phone (or a GPS tracker) posts the bus position with the route's secret key
CREATE OR REPLACE FUNCTION public.school_bus_ping(p_key TEXT, p_lat NUMERIC, p_lng NUMERIC, p_speed NUMERIC DEFAULT NULL, p_at TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r learning.school_routes;
BEGIN
  IF p_key IS NULL OR length(p_key) < 40 THEN RAISE EXCEPTION 'This tracking link isn’t valid'; END IF;
  SELECT * INTO r FROM learning.school_routes WHERE tracker_key = p_key;
  IF r.id IS NULL OR NOT r.is_active THEN RAISE EXCEPTION 'This tracking link isn’t valid'; END IF;
  -- at most one position every 5 seconds per bus
  IF EXISTS (SELECT 1 FROM learning.school_bus_pings WHERE route_id = r.id AND at > now() - interval '5 seconds') THEN
    RETURN jsonb_build_object('route', r.name, 'alerts', '[]'::jsonb, 'skipped', true);
  END IF;
  RETURN learning.school_bus_record(r.id, p_lat, p_lng, p_speed, p_at, CASE WHEN p_at IS NULL THEN 'phone' ELSE 'tracker' END);
END $$;

CREATE OR REPLACE FUNCTION public.school_bus_route(p_key TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r learning.school_routes;
BEGIN
  IF p_key IS NULL OR length(p_key) < 40 THEN RAISE EXCEPTION 'This tracking link isn’t valid'; END IF;
  SELECT * INTO r FROM learning.school_routes WHERE tracker_key = p_key;
  IF r.id IS NULL THEN RAISE EXCEPTION 'This tracking link isn’t valid'; END IF;
  RETURN jsonb_build_object('school', (SELECT name FROM public.tenants WHERE id = r.tenant_id), 'route', r.name, 'vehicle', r.vehicle,
    'stops', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'located', lat IS NOT NULL) ORDER BY position) FROM learning.school_route_stops WHERE route_id = r.id), '[]'::jsonb));
END $$;

-- ============================================================ 8. teachers linked to HR staff
ALTER TABLE learning.school_teachers ADD COLUMN IF NOT EXISTS employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX IF NOT EXISTS school_teachers_employee_uq ON learning.school_teachers (employee_id) WHERE employee_id IS NOT NULL;

CREATE OR REPLACE FUNCTION learning.school_teacher_hr(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  RETURN jsonb_build_object(
    'teachers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'email', t.email, 'employee_id', t.employee_id,
        'employee', CASE WHEN e.id IS NOT NULL THEN e.first_name || ' ' || e.last_name END, 'job_title', e.job_title, 'employee_email', e.email,
        'suggested', (SELECT jsonb_build_object('id', z.id, 'name', z.first_name || ' ' || z.last_name) FROM hr.employees z
          WHERE t.employee_id IS NULL AND z.tenant_id = p_tenant AND NOT EXISTS (SELECT 1 FROM learning.school_teachers q WHERE q.employee_id = z.id)
            AND ((t.email IS NOT NULL AND lower(z.email) = lower(t.email)) OR lower(z.first_name || ' ' || z.last_name) = lower(t.name)) LIMIT 1)) ORDER BY t.name)
      FROM learning.school_teachers t LEFT JOIN hr.employees e ON e.id = t.employee_id WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', e.first_name || ' ' || e.last_name, 'job_title', e.job_title,
        'linked', EXISTS (SELECT 1 FROM learning.school_teachers q WHERE q.employee_id = e.id)) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_teacher_link(p_tenant UUID, p_teacher UUID, p_employee UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e RECORD;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = p_teacher AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_employee IS NOT NULL THEN
    SELECT * INTO e FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
    IF e.id IS NULL THEN RAISE EXCEPTION 'Choose a member of staff'; END IF;
    IF EXISTS (SELECT 1 FROM learning.school_teachers WHERE employee_id = p_employee AND id <> p_teacher) THEN RAISE EXCEPTION 'That person is already linked to another teacher'; END IF;
  END IF;
  -- the HR record is the source of truth for the teacher's email once linked
  UPDATE learning.school_teachers SET employee_id = p_employee, email = coalesce(CASE WHEN p_employee IS NOT NULL THEN e.email END, email) WHERE id = p_teacher;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION learning.school_teacher_link_auto(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t RECORD; n INT := 0;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  FOR t IN SELECT x ->> 'id' AS id, x -> 'suggested' ->> 'id' AS emp FROM jsonb_array_elements(learning.school_teacher_hr(p_tenant) -> 'teachers') x
    WHERE x -> 'suggested' ->> 'id' IS NOT NULL LOOP
    BEGIN
      PERFORM learning.school_teacher_link(p_tenant, t.id::uuid, t.emp::uuid);
      n := n + 1;
    EXCEPTION WHEN others THEN NULL;
    END;
  END LOOP;
  RETURN jsonb_build_object('linked', n);
END $$;

-- ============================================================ RLS and grants
DO $$
DECLARE t TEXT; f TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['school_tt_needs','school_teacher_absences','school_cover','school_bus_pings','school_stop_alerts','school_exam_seats',
    'school_admission_settings','school_applications'] LOOP
    EXECUTE format('ALTER TABLE learning.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON learning.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'learning' AND p.proname IN ('school_tt_needs','school_tt_need_save','school_tt_autobuild','school_teacher_free','school_cover_day','school_absence_set',
      'school_cover_set','school_cover_auto','school_metres','school_bus_record','school_bus_key','school_stop_place','school_bus_import','school_bus_live',
      'school_transport_bill','school_exam_card_data','school_exam_card','school_seating_build','school_seating','school_admissions','school_admission_settings_save',
      'school_application_update','school_application_enrol','school_teacher_hr','school_teacher_link','school_teacher_link_auto') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'learning' AND p.proname IN ('school_tt_needs','school_tt_need_save','school_tt_autobuild','school_cover_day','school_absence_set',
      'school_cover_set','school_cover_auto','school_bus_key','school_stop_place','school_bus_import','school_bus_live',
      'school_transport_bill','school_exam_card','school_seating_build','school_seating','school_admissions','school_admission_settings_save',
      'school_application_update','school_application_enrol','school_teacher_hr','school_teacher_link','school_teacher_link_auto') LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname IN ('school_parent_portal','school_admission_form','school_apply','school_bus_ping','school_bus_route') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
