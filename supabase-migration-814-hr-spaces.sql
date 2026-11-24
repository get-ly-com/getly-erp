-- 814: Room and desk booking in HR (/saas/hr/spaces). Spaces are meeting rooms, desks, parking spaces and phone booths,
-- each with a location, floor, capacity, features, opening hours and days, an on/off switch and an optional team
-- (hr.departments) that may book it. Bookings are by the signed-in member for a day, either timed or all day (desks and
-- parking only). Rules: no double booking (a btree_gist exclusion constraint on space and time for live bookings, plus
-- a locked check in the save RPC that gives a plain message), nothing in the past, no further ahead than the settings
-- allow (30 days by default), inside opening hours, and one desk or parking space per person at a time. A booking not
-- checked in within the grace minutes of its start shows as a no-show (display only, the slot is not freed).
-- Times are wall-clock times in the workspace time zone from hr.space_settings (UTC until a manager sets it).
-- Who: every member books, changes, checks in and cancels their own bookings. Owners, admins and anyone Access lets
-- manage HR set up spaces, change the rules, book for someone else and cancel anyone's booking.

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;

CREATE TABLE IF NOT EXISTS hr.space_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  max_days_ahead int NOT NULL DEFAULT 30 CHECK (max_days_ahead BETWEEN 1 AND 365),
  checkin_grace_minutes int NOT NULL DEFAULT 15 CHECK (checkin_grace_minutes BETWEEN 0 AND 240),
  time_zone text NOT NULL DEFAULT 'UTC',
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS hr.spaces (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (btrim(name) <> ''),
  kind text NOT NULL DEFAULT 'room' CHECK (kind IN ('room', 'desk', 'parking', 'booth')),
  location text,
  floor text,
  capacity int NOT NULL DEFAULT 1 CHECK (capacity BETWEEN 1 AND 1000),
  features text[] NOT NULL DEFAULT '{}',
  active boolean NOT NULL DEFAULT true,
  department_id uuid REFERENCES hr.departments(id) ON DELETE SET NULL,   -- null = everyone can book it
  opens_at time NOT NULL DEFAULT '08:00',
  closes_at time NOT NULL DEFAULT '18:00',
  open_days smallint[] NOT NULL DEFAULT '{1,2,3,4,5}' CHECK (open_days <@ '{1,2,3,4,5,6,7}'::smallint[] AND cardinality(open_days) > 0),
  notes text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (closes_at > opens_at)
);
CREATE UNIQUE INDEX IF NOT EXISTS spaces_name_idx ON hr.spaces (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS hr.space_bookings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  space_id uuid NOT NULL REFERENCES hr.spaces(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,                                  -- who the booking is for (a workspace member)
  booking_date date NOT NULL,
  start_time time NOT NULL,
  end_time time NOT NULL,                                 -- 24:00 is allowed for the end of the day
  all_day boolean NOT NULL DEFAULT false,
  starts_at timestamp GENERATED ALWAYS AS (booking_date + start_time) STORED,
  ends_at timestamp GENERATED ALWAYS AS (booking_date + end_time) STORED,
  title text,
  attendees int NOT NULL DEFAULT 1 CHECK (attendees BETWEEN 1 AND 1000),
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked', 'checked_in', 'cancelled')),
  checked_in_at timestamptz,
  cancelled_at timestamptz,
  cancelled_by uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_time > start_time),
  CONSTRAINT space_bookings_no_overlap EXCLUDE USING gist (
    space_id extensions.gist_uuid_ops WITH =,
    tsrange(booking_date + start_time, booking_date + end_time, '[)') WITH &&
  ) WHERE (status <> 'cancelled')
);
CREATE INDEX IF NOT EXISTS space_bookings_day_idx ON hr.space_bookings (tenant_id, booking_date);
CREATE INDEX IF NOT EXISTS space_bookings_user_idx ON hr.space_bookings (user_id, booking_date);

ALTER TABLE hr.space_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.spaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.space_bookings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.space_settings, hr.spaces, hr.space_bookings FROM anon, authenticated;

-- 'manager' sets up spaces and handles anyone's bookings; 'member' books for themselves
CREATE OR REPLACE FUNCTION hr.spaces_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'manager'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'manager'; END IF;
  RETURN 'member';
END $$;

CREATE OR REPLACE FUNCTION hr.require_spaces_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.spaces_role(p_tenant) = 'manager', 'Only owners and admins can set up rooms and desks');
END $$;

CREATE OR REPLACE FUNCTION hr.require_spaces_member(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.spaces_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot book rooms and desks');
  RETURN v_role;
END $$;

-- Workspace time zone, and the wall-clock time there now
CREATE OR REPLACE FUNCTION hr.space_tz(p_tenant uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT time_zone FROM hr.space_settings WHERE tenant_id = p_tenant), 'UTC');
$$;
CREATE OR REPLACE FUNCTION hr.space_now(p_tenant uuid)
RETURNS timestamp LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (now() AT TIME ZONE hr.space_tz(p_tenant))::timestamp(0);
$$;

-- The caller's team, for spaces only one team may book
CREATE OR REPLACE FUNCTION hr.space_my_department(p_tenant uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT department_id FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION hr.space_booking_json(b hr.space_bookings, p_role text, p_now timestamp, p_grace int)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', b.id, 'space_id', b.space_id, 'space', sp.name, 'kind', sp.kind,
    'where', nullif(concat_ws(', ', sp.location, sp.floor), ''),
    'user_id', b.user_id, 'name', hr.member_name(b.user_id), 'is_mine', b.user_id = auth.uid(),
    'date', b.booking_date, 'start', to_char(b.start_time, 'HH24:MI'),
    'end', CASE WHEN b.end_time = '24:00'::time THEN '24:00' ELSE to_char(b.end_time, 'HH24:MI') END,
    'all_day', b.all_day, 'title', b.title, 'attendees', b.attendees, 'capacity', sp.capacity,
    'over_capacity', b.attendees > sp.capacity, 'status', b.status, 'checked_in_at', b.checked_in_at,
    'in_progress', b.status <> 'cancelled' AND p_now >= b.starts_at AND p_now < b.ends_at,
    'past', p_now >= b.ends_at,
    'no_show', b.status = 'booked' AND p_grace > 0
      AND p_now > CASE WHEN b.all_day THEN b.booking_date + sp.opens_at ELSE b.starts_at END + make_interval(mins => p_grace),
    'can_cancel', b.status <> 'cancelled' AND p_now < b.ends_at AND (b.user_id = auth.uid() OR p_role = 'manager'),
    'can_change', b.status = 'booked' AND p_now < b.starts_at AND (b.user_id = auth.uid() OR p_role = 'manager'),
    'can_check_in', b.status = 'booked' AND (b.user_id = auth.uid() OR p_role = 'manager')
      AND p_now >= CASE WHEN b.all_day THEN b.booking_date + sp.opens_at ELSE b.starts_at END - interval '15 minutes'
      AND p_now < b.ends_at)
  FROM hr.spaces sp WHERE sp.id = b.space_id;
$$;

-- The page for one day: spaces, that day's bookings, the caller's upcoming bookings, stats and people
CREATE OR REPLACE FUNCTION hr.spaces_overview(p_tenant uuid, p_date date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.spaces_role(p_tenant); v_now timestamp := hr.space_now(p_tenant); v_today date; v_date date;
  v_dept uuid := hr.space_my_department(p_tenant); v_grace int; v_ahead int;
BEGIN
  v_today := v_now::date;
  v_date := coalesce(p_date, v_today);
  v_grace := coalesce((SELECT checkin_grace_minutes FROM hr.space_settings WHERE tenant_id = p_tenant), 15);
  v_ahead := coalesce((SELECT max_days_ahead FROM hr.space_settings WHERE tenant_id = p_tenant), 30);
  RETURN jsonb_build_object(
    'role', v_role, 'me', auth.uid(), 'today', v_today, 'date', v_date, 'now', to_char(v_now, 'YYYY-MM-DD"T"HH24:MI'),
    'settings', jsonb_build_object('max_days_ahead', v_ahead, 'checkin_grace_minutes', v_grace, 'time_zone', hr.space_tz(p_tenant)),
    'last_bookable', v_today + v_ahead,
    'departments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) ORDER BY d.name)
      FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'spaces', coalesce((SELECT jsonb_agg(jsonb_build_object('id', sp.id, 'name', sp.name, 'kind', sp.kind, 'location', sp.location,
        'floor', sp.floor, 'capacity', sp.capacity, 'features', to_jsonb(sp.features), 'active', sp.active,
        'department_id', sp.department_id, 'department', (SELECT d.name FROM hr.departments d WHERE d.id = sp.department_id),
        'opens_at', to_char(sp.opens_at, 'HH24:MI'), 'closes_at', CASE WHEN sp.closes_at = '24:00'::time THEN '24:00' ELSE to_char(sp.closes_at, 'HH24:MI') END,
        'open_days', to_jsonb(sp.open_days), 'notes', sp.notes,
        'open_on_date', extract(isodow FROM v_date)::smallint = ANY (sp.open_days),
        'can_book', sp.active AND (sp.department_id IS NULL OR v_role = 'manager' OR coalesce(sp.department_id = v_dept, false)),
        'upcoming', (SELECT count(*) FROM hr.space_bookings b WHERE b.space_id = sp.id AND b.status <> 'cancelled' AND b.ends_at > v_now))
      ORDER BY sp.kind, sp.location NULLS FIRST, sp.floor NULLS FIRST, sp.name)
      FROM hr.spaces sp WHERE sp.tenant_id = p_tenant AND (sp.active OR v_role = 'manager')), '[]'::jsonb),
    'bookings', coalesce((SELECT jsonb_agg(hr.space_booking_json(b, v_role, v_now, v_grace) ORDER BY b.starts_at)
      FROM hr.space_bookings b WHERE b.tenant_id = p_tenant AND b.booking_date = v_date AND b.status <> 'cancelled'), '[]'::jsonb),
    'my_bookings', coalesce((SELECT jsonb_agg(x.j ORDER BY x.starts_at) FROM (
        SELECT hr.space_booking_json(b, v_role, v_now, v_grace) AS j, b.starts_at FROM hr.space_bookings b
        WHERE b.tenant_id = p_tenant AND b.user_id = auth.uid() AND b.status <> 'cancelled' AND b.booking_date >= v_today
        ORDER BY b.starts_at LIMIT 60) x), '[]'::jsonb),
    'stats', jsonb_build_object(
      'bookings_today', (SELECT count(*) FROM hr.space_bookings b WHERE b.tenant_id = p_tenant AND b.booking_date = v_today AND b.status <> 'cancelled'),
      'desks_total', (SELECT count(*) FROM hr.spaces sp WHERE sp.tenant_id = p_tenant AND sp.active AND sp.kind = 'desk'),
      'desks_free_today', (SELECT count(*) FROM hr.spaces sp WHERE sp.tenant_id = p_tenant AND sp.active AND sp.kind = 'desk'
        AND extract(isodow FROM v_today)::smallint = ANY (sp.open_days)
        AND NOT EXISTS (SELECT 1 FROM hr.space_bookings b WHERE b.space_id = sp.id AND b.booking_date = v_today AND b.status <> 'cancelled')),
      'rooms_total', (SELECT count(*) FROM hr.spaces sp WHERE sp.tenant_id = p_tenant AND sp.active AND sp.kind IN ('room', 'booth')),
      'rooms_in_use_now', (SELECT count(DISTINCT b.space_id) FROM hr.space_bookings b JOIN hr.spaces sp ON sp.id = b.space_id
        WHERE b.tenant_id = p_tenant AND sp.kind IN ('room', 'booth') AND b.status <> 'cancelled'
          AND b.starts_at <= v_now AND b.ends_at > v_now)),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'email', u.email,
        'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION hr.space_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_ahead int := nullif(p_data->>'max_days_ahead', '')::int; v_grace int := nullif(p_data->>'checkin_grace_minutes', '')::int;
  v_tz text := coalesce(nullif(btrim(p_data->>'time_zone'), ''), 'UTC');
BEGIN
  PERFORM hr.require_spaces_manager(p_tenant);
  IF v_ahead IS NULL OR v_ahead < 1 OR v_ahead > 365 THEN RAISE EXCEPTION 'Book ahead must be between 1 and 365 days'; END IF;
  IF v_grace IS NULL OR v_grace < 0 OR v_grace > 240 THEN RAISE EXCEPTION 'Check-in grace must be between 0 and 240 minutes'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN RAISE EXCEPTION 'That time zone was not recognised, for example Europe/London'; END IF;
  INSERT INTO hr.space_settings (tenant_id, max_days_ahead, checkin_grace_minutes, time_zone) VALUES (p_tenant, v_ahead, v_grace, v_tz)
    ON CONFLICT (tenant_id) DO UPDATE SET max_days_ahead = excluded.max_days_ahead, checkin_grace_minutes = excluded.checkin_grace_minutes,
      time_zone = excluded.time_zone, updated_at = now();
  RETURN jsonb_build_object('max_days_ahead', v_ahead, 'checkin_grace_minutes', v_grace, 'time_zone', v_tz);
END $$;

-- Add or change a space
CREATE OR REPLACE FUNCTION hr.space_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 80));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'room'); v_cap int := coalesce(nullif(p_data->>'capacity', '')::int, 1);
  v_dept uuid := nullif(p_data->>'department_id', '')::uuid;
  v_open time := coalesce(nullif(p_data->>'opens_at', '')::time, '08:00'); v_close time := coalesce(nullif(p_data->>'closes_at', '')::time, '18:00');
  v_days smallint[]; v_features text[];
BEGIN
  PERFORM hr.require_spaces_manager(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the space, for example Board room or Desk 12'; END IF;
  IF v_kind NOT IN ('room', 'desk', 'parking', 'booth') THEN RAISE EXCEPTION 'Choose a room, desk, parking space or phone booth'; END IF;
  IF v_cap < 1 OR v_cap > 1000 THEN RAISE EXCEPTION 'Capacity must be between 1 and 1000'; END IF;
  IF v_close <= v_open THEN RAISE EXCEPTION 'Closing time must be after opening time'; END IF;
  IF jsonb_typeof(p_data->'open_days') = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT d::smallint ORDER BY d::smallint), '{}') INTO v_days FROM jsonb_array_elements_text(p_data->'open_days') d;
  ELSE v_days := '{1,2,3,4,5}'; END IF;
  IF cardinality(v_days) = 0 OR NOT v_days <@ '{1,2,3,4,5,6,7}'::smallint[] THEN RAISE EXCEPTION 'Pick at least one day the space is open'; END IF;
  IF jsonb_typeof(p_data->'features') = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT left(btrim(f), 40)), '{}') INTO v_features FROM jsonb_array_elements_text(p_data->'features') f WHERE btrim(f) <> '';
  ELSE v_features := '{}'; END IF;
  IF v_dept IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That team was not found';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.spaces WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a space called %', v_name;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.spaces (tenant_id, name, kind, location, floor, capacity, features, active, department_id, opens_at, closes_at, open_days, notes)
      VALUES (p_tenant, v_name, v_kind, nullif(btrim(left(p_data->>'location', 120)), ''), nullif(btrim(left(p_data->>'floor', 40)), ''),
        v_cap, v_features, coalesce((p_data->>'active')::boolean, true), v_dept, v_open, v_close, v_days, nullif(btrim(left(p_data->>'notes', 1000)), ''))
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.spaces SET name = v_name, kind = v_kind, location = nullif(btrim(left(p_data->>'location', 120)), ''),
      floor = nullif(btrim(left(p_data->>'floor', 40)), ''), capacity = v_cap, features = v_features,
      active = coalesce((p_data->>'active')::boolean, active), department_id = v_dept, opens_at = v_open, closes_at = v_close,
      open_days = v_days, notes = nullif(btrim(left(p_data->>'notes', 1000)), ''), updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That space was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

-- Delete a space with no upcoming bookings (its past bookings go with it). Otherwise turn it off instead.
CREATE OR REPLACE FUNCTION hr.space_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  PERFORM hr.require_spaces_manager(p_tenant);
  PERFORM 1 FROM hr.spaces WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That space was not found'; END IF;
  SELECT count(*) INTO n FROM hr.space_bookings WHERE space_id = p_id AND status <> 'cancelled' AND ends_at > hr.space_now(p_tenant);
  IF n > 0 THEN
    RAISE EXCEPTION 'This space has % upcoming %. Turn it off instead, or cancel them first', n, CASE WHEN n = 1 THEN 'booking' ELSE 'bookings' END;
  END IF;
  DELETE FROM hr.spaces WHERE id = p_id AND tenant_id = p_tenant;
  RETURN true;
END $$;

-- Book a space, or change a booking that has not started. Returns the booking id and any warnings.
CREATE OR REPLACE FUNCTION hr.space_booking_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_spaces_member(p_tenant); v_now timestamp := hr.space_now(p_tenant);
  v_id uuid := nullif(p_data->>'id', '')::uuid; v_space uuid := nullif(p_data->>'space_id', '')::uuid;
  v_user uuid := coalesce(nullif(p_data->>'user_id', '')::uuid, auth.uid()); v_date date := nullif(p_data->>'date', '')::date;
  v_all boolean := coalesce((p_data->>'all_day')::boolean, false); v_start time; v_end time;
  v_att int := coalesce(nullif(p_data->>'attendees', '')::int, 1); v_ahead int; sp hr.spaces; old hr.space_bookings; clash record;
  v_warn jsonb := '[]'::jsonb;
BEGIN
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM hr.space_bookings WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That booking was not found'; END IF;
    IF old.user_id <> auth.uid() AND v_role <> 'manager' THEN RAISE EXCEPTION 'You can only change your own bookings' USING ERRCODE = '42501'; END IF;
    IF old.status <> 'booked' THEN RAISE EXCEPTION 'Only a booking that is not checked in or cancelled can be changed'; END IF;
    IF old.starts_at <= v_now THEN RAISE EXCEPTION 'This booking has already started, so it cannot be changed'; END IF;
    v_user := CASE WHEN p_data ? 'user_id' THEN v_user ELSE old.user_id END;
  END IF;
  IF v_user <> auth.uid() AND v_role <> 'manager' THEN RAISE EXCEPTION 'You can only book for yourself' USING ERRCODE = '42501'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_user) THEN RAISE EXCEPTION 'That person is not in this workspace'; END IF;

  IF v_space IS NULL THEN RAISE EXCEPTION 'Choose a space'; END IF;
  -- Lock the space so two people booking the same slot at once queue here
  SELECT * INTO sp FROM hr.spaces WHERE id = v_space AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That space was not found'; END IF;
  IF NOT sp.active THEN RAISE EXCEPTION '% is turned off for booking', sp.name; END IF;
  IF sp.department_id IS NOT NULL AND v_role <> 'manager'
     AND sp.department_id IS DISTINCT FROM hr.space_my_department(p_tenant) THEN
    RAISE EXCEPTION '% can only be booked by the % team', sp.name, (SELECT name FROM hr.departments WHERE id = sp.department_id);
  END IF;

  IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the day'; END IF;
  IF v_all THEN
    IF sp.kind NOT IN ('desk', 'parking') THEN RAISE EXCEPTION 'Only desks and parking spaces can be booked all day. Choose a start and end time'; END IF;
    v_start := '00:00'; v_end := '24:00';
  ELSE
    v_start := nullif(p_data->>'start', '')::time; v_end := nullif(p_data->>'end', '')::time;
    IF v_start IS NULL OR v_end IS NULL THEN RAISE EXCEPTION 'Choose a start and an end time'; END IF;
    IF v_end = '00:00'::time THEN v_end := '24:00'; END IF;
    IF v_end <= v_start THEN RAISE EXCEPTION 'The end time must be after the start time'; END IF;
    IF v_start < sp.opens_at OR v_end > sp.closes_at THEN
      RAISE EXCEPTION '% is open % to %', sp.name, to_char(sp.opens_at, 'HH24:MI'), CASE WHEN sp.closes_at = '24:00'::time THEN '24:00' ELSE to_char(sp.closes_at, 'HH24:MI') END;
    END IF;
  END IF;
  IF NOT (extract(isodow FROM v_date)::smallint = ANY (sp.open_days)) THEN
    RAISE EXCEPTION '% is closed on %s', sp.name, trim(to_char(v_date, 'Day'));
  END IF;
  IF v_date < v_now::date OR (NOT v_all AND v_date + v_end <= v_now) THEN RAISE EXCEPTION 'You cannot book in the past'; END IF;
  IF NOT v_all AND v_date + v_start < v_now - interval '5 minutes' THEN
    RAISE EXCEPTION 'That start time has passed. Start at % or later', to_char(v_now, 'HH24:MI');
  END IF;
  v_ahead := coalesce((SELECT max_days_ahead FROM hr.space_settings WHERE tenant_id = p_tenant), 30);
  IF v_date > v_now::date + v_ahead THEN RAISE EXCEPTION 'You can book up to % days ahead, so % at the latest', v_ahead, to_char(v_now::date + v_ahead, 'DD Mon YYYY'); END IF;
  IF v_att < 1 OR v_att > 1000 THEN RAISE EXCEPTION 'Attendees must be between 1 and 1000'; END IF;

  -- No double booking (the exclusion constraint backs this up)
  SELECT b.start_time, b.end_time, b.all_day, b.user_id INTO clash FROM hr.space_bookings b
    WHERE b.space_id = v_space AND b.status <> 'cancelled' AND b.id IS DISTINCT FROM v_id
      AND b.starts_at < v_date + v_end AND b.ends_at > v_date + v_start
    ORDER BY b.starts_at LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '% is already booked %', sp.name,
      CASE WHEN clash.all_day THEN 'all day by ' || hr.member_name(clash.user_id)
        ELSE to_char(clash.start_time, 'HH24:MI') || ' to ' || CASE WHEN clash.end_time = '24:00'::time THEN '24:00' ELSE to_char(clash.end_time, 'HH24:MI') END
          || ' by ' || hr.member_name(clash.user_id) END
      USING ERRCODE = '23P01';
  END IF;
  -- One desk (or parking space) per person at a time
  IF sp.kind IN ('desk', 'parking') THEN
    SELECT x.name INTO clash FROM hr.space_bookings b JOIN hr.spaces x ON x.id = b.space_id
      WHERE b.tenant_id = p_tenant AND b.user_id = v_user AND x.kind = sp.kind AND b.status <> 'cancelled' AND b.id IS DISTINCT FROM v_id
        AND b.starts_at < v_date + v_end AND b.ends_at > v_date + v_start LIMIT 1;
    IF FOUND THEN
      RAISE EXCEPTION '% already % % then. Cancel that one first',
        CASE WHEN v_user = auth.uid() THEN 'You' ELSE hr.member_name(v_user) END, CASE WHEN v_user = auth.uid() THEN 'have' ELSE 'has' END, clash.name;
    END IF;
  END IF;

  IF v_att > sp.capacity THEN
    v_warn := v_warn || jsonb_build_array(jsonb_build_object('kind', 'capacity', 'detail', format('%s people is more than %s holds (%s)', v_att, sp.name, sp.capacity)));
  END IF;

  BEGIN
    IF v_id IS NULL THEN
      INSERT INTO hr.space_bookings (tenant_id, space_id, user_id, booking_date, start_time, end_time, all_day, title, attendees)
        VALUES (p_tenant, v_space, v_user, v_date, v_start, v_end, v_all, nullif(btrim(left(p_data->>'title', 120)), ''), v_att)
        RETURNING id INTO v_id;
    ELSE
      UPDATE hr.space_bookings SET space_id = v_space, user_id = v_user, booking_date = v_date, start_time = v_start, end_time = v_end,
        all_day = v_all, title = nullif(btrim(left(p_data->>'title', 120)), ''), attendees = v_att, updated_at = now()
        WHERE id = v_id;
    END IF;
  EXCEPTION WHEN exclusion_violation THEN
    RAISE EXCEPTION '% was just booked by someone else for that time. Pick another slot', sp.name USING ERRCODE = '23P01';
  END;
  RETURN jsonb_build_object('id', v_id, 'warnings', v_warn);
END $$;

-- Cancel a booking: your own, or anyone's if you manage spaces
CREATE OR REPLACE FUNCTION hr.space_booking_cancel(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_spaces_member(p_tenant); b hr.space_bookings;
BEGIN
  SELECT * INTO b FROM hr.space_bookings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That booking was not found'; END IF;
  IF b.user_id <> auth.uid() THEN
    PERFORM access.check(p_tenant, true, v_role = 'manager', 'You can only cancel your own bookings');
  END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is already cancelled'; END IF;
  IF b.ends_at <= hr.space_now(p_tenant) THEN RAISE EXCEPTION 'This booking has already ended'; END IF;
  UPDATE hr.space_bookings SET status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), updated_at = now() WHERE id = p_id;
  RETURN true;
END $$;

-- Check in from 15 minutes before the start until the end
CREATE OR REPLACE FUNCTION hr.space_booking_check_in(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_spaces_member(p_tenant); b hr.space_bookings; sp hr.spaces; v_now timestamp := hr.space_now(p_tenant); v_from timestamp;
BEGIN
  SELECT * INTO b FROM hr.space_bookings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That booking was not found'; END IF;
  IF b.user_id <> auth.uid() AND v_role <> 'manager' THEN RAISE EXCEPTION 'You can only check in to your own bookings' USING ERRCODE = '42501'; END IF;
  IF b.status = 'checked_in' THEN RAISE EXCEPTION 'You are already checked in'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking was cancelled'; END IF;
  SELECT * INTO sp FROM hr.spaces WHERE id = b.space_id;
  v_from := CASE WHEN b.all_day THEN b.booking_date + sp.opens_at ELSE b.starts_at END - interval '15 minutes';
  IF v_now < v_from THEN RAISE EXCEPTION 'Check-in opens at % on %', to_char(v_from, 'HH24:MI'), to_char(v_from, 'DD Mon'); END IF;
  IF v_now >= b.ends_at THEN RAISE EXCEPTION 'This booking has already ended'; END IF;
  UPDATE hr.space_bookings SET status = 'checked_in', checked_in_at = now(), updated_at = now() WHERE id = p_id;
  RETURN true;
END $$;

REVOKE ALL ON FUNCTION hr.spaces_role(uuid), hr.require_spaces_manager(uuid), hr.require_spaces_member(uuid), hr.space_tz(uuid),
  hr.space_now(uuid), hr.space_my_department(uuid), hr.space_booking_json(hr.space_bookings, text, timestamp, int)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.spaces_overview(uuid, date), hr.space_settings_save(uuid, jsonb), hr.space_save(uuid, jsonb),
  hr.space_delete(uuid, uuid), hr.space_booking_save(uuid, jsonb), hr.space_booking_cancel(uuid, uuid), hr.space_booking_check_in(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.spaces_overview(uuid, date), hr.space_settings_save(uuid, jsonb), hr.space_save(uuid, jsonb),
  hr.space_delete(uuid, uuid), hr.space_booking_save(uuid, jsonb), hr.space_booking_cancel(uuid, uuid), hr.space_booking_check_in(uuid, uuid)
  TO authenticated;
