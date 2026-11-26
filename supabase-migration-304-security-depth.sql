-- Migration 304: Security guarding pack, everything that was "coming".
--   1. GPS geofenced check-in: each site has a location and radius; a guard's phone location is checked at check-in and check-out
--   2. Missed-patrol alerts: each site can require a patrol round every N minutes; a job every 10 minutes raises alerts
--      for checkpoints not scanned in time during a live shift, and notifies owners and admins
--   3. Guard licence and training expiry: records with expiry dates; a guard with an expired required licence can't be rostered
--   4. Overtime and night-rate pay rules: weekly overtime threshold and multiplier, night window and premium,
--      a pay report per guard, and the premiums sent into a draft pay run
--   5. Client portal: a private link per client showing their sites' incidents, patrol scans and guard hours
-- Same roles as the guarding pages (commerce.ind3_staff / ind3_manager). RLS on, no policies.

-- ============================================================ 1. geofenced check-in
ALTER TABLE hr.sg_sites ADD COLUMN IF NOT EXISTS lat numeric(9,6);
ALTER TABLE hr.sg_sites ADD COLUMN IF NOT EXISTS lng numeric(9,6);
ALTER TABLE hr.sg_sites ADD COLUMN IF NOT EXISTS radius_m int NOT NULL DEFAULT 200;
ALTER TABLE hr.sg_sites ADD COLUMN IF NOT EXISTS geofence boolean NOT NULL DEFAULT false;
ALTER TABLE hr.sg_sites ADD COLUMN IF NOT EXISTS patrol_every_minutes int;
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS in_lat numeric(9,6);
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS in_lng numeric(9,6);
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS in_distance_m int;
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS out_lat numeric(9,6);
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS out_lng numeric(9,6);
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS out_distance_m int;
ALTER TABLE hr.sg_shifts ADD COLUMN IF NOT EXISTS geo_override_by uuid;

CREATE OR REPLACE FUNCTION hr.sg_metres(lat1 numeric, lng1 numeric, lat2 numeric, lng2 numeric) RETURNS int
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT round(2 * 6371000 * asin(sqrt(power(sin(radians((lat2 - lat1)::float8) / 2), 2)
    + cos(radians(lat1::float8)) * cos(radians(lat2::float8)) * power(sin(radians((lng2 - lng1)::float8) / 2), 2))))::int
$$;

CREATE OR REPLACE FUNCTION hr.sg_site_geo(p_tenant uuid, p_site uuid, p_lat numeric, p_lng numeric, p_radius int, p_geofence boolean, p_patrol_minutes int) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF (p_lat IS NULL) <> (p_lng IS NULL) OR (p_lat IS NOT NULL AND (p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180)) THEN RAISE EXCEPTION 'Enter a valid latitude and longitude'; END IF;
  IF coalesce(p_radius, 200) NOT BETWEEN 20 AND 5000 THEN RAISE EXCEPTION 'The check-in area must be between 20 and 5000 metres'; END IF;
  IF coalesce(p_geofence, false) AND p_lat IS NULL THEN RAISE EXCEPTION 'Set the site location before turning on the check-in area'; END IF;
  IF p_patrol_minutes IS NOT NULL AND p_patrol_minutes NOT BETWEEN 10 AND 1440 THEN RAISE EXCEPTION 'A patrol round must be every 10 minutes to 24 hours'; END IF;
  UPDATE hr.sg_sites SET lat = round(p_lat, 6), lng = round(p_lng, 6), radius_m = coalesce(p_radius, 200), geofence = coalesce(p_geofence, false), patrol_every_minutes = p_patrol_minutes
    WHERE id = p_site AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Site not found'; END IF;
END $$;

-- Check in or out with the phone's location. Outside the site's area a guard is refused; an owner or admin may override (recorded).
CREATE OR REPLACE FUNCTION hr.sg_clock_geo(p_tenant uuid, p_shift uuid, p_action text, p_lat numeric, p_lng numeric, p_accuracy numeric DEFAULT NULL, p_override boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE h hr.sg_shifts; s hr.sg_sites; r text := commerce.ind3_staff(p_tenant); dist int; res jsonb; slack int;
BEGIN
  SELECT * INTO h FROM hr.sg_shifts WHERE id = p_shift AND tenant_id = p_tenant;
  IF h.id IS NULL THEN RAISE EXCEPTION 'Shift not found'; END IF;
  SELECT * INTO s FROM hr.sg_sites WHERE id = h.site_id;
  IF p_lat IS NOT NULL AND s.lat IS NOT NULL THEN dist := hr.sg_metres(p_lat, p_lng, s.lat, s.lng); END IF;
  slack := least(coalesce(p_accuracy, 0), 100)::int;
  IF s.geofence THEN
    IF p_lat IS NULL AND NOT (coalesce(p_override, false) AND r IN ('owner','admin')) THEN RAISE EXCEPTION 'Allow location on your phone to check in at %', s.name; END IF;
    IF dist IS NOT NULL AND dist > s.radius_m + slack THEN
      IF NOT (coalesce(p_override, false) AND r IN ('owner','admin')) THEN
        RAISE EXCEPTION 'You are % metres from %. Check in at the site (within % metres).', dist, s.name, s.radius_m;
      END IF;
    END IF;
  END IF;
  res := hr.sg_clock(p_tenant, p_shift, p_action);
  IF p_action = 'in' THEN
    UPDATE hr.sg_shifts SET in_lat = round(p_lat, 6), in_lng = round(p_lng, 6), in_distance_m = dist,
      geo_override_by = CASE WHEN coalesce(p_override, false) AND s.geofence AND (dist IS NULL OR dist > s.radius_m + slack) THEN auth.uid() ELSE geo_override_by END WHERE id = h.id;
  ELSE
    UPDATE hr.sg_shifts SET out_lat = round(p_lat, 6), out_lng = round(p_lng, 6), out_distance_m = dist,
      geo_override_by = CASE WHEN coalesce(p_override, false) AND s.geofence AND (dist IS NULL OR dist > s.radius_m + slack) THEN auth.uid() ELSE geo_override_by END WHERE id = h.id;
  END IF;
  RETURN res || jsonb_build_object('distance_m', dist, 'site', s.name);
END $$;

-- ============================================================ 2. missed-patrol alerts
CREATE TABLE IF NOT EXISTS hr.sg_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  site_id uuid NOT NULL REFERENCES hr.sg_sites(id) ON DELETE CASCADE,
  shift_id uuid NOT NULL REFERENCES hr.sg_shifts(id) ON DELETE CASCADE,
  checkpoint_id uuid NOT NULL REFERENCES hr.sg_checkpoints(id) ON DELETE CASCADE,
  due_at timestamptz NOT NULL,
  raised_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz, resolved_by uuid, resolved_note text,
  UNIQUE (shift_id, checkpoint_id, due_at)
);
CREATE INDEX IF NOT EXISTS sg_alerts_open_idx ON hr.sg_alerts (tenant_id, resolved_at, raised_at DESC);

-- For every live shift at a site with a patrol interval: each checkpoint must be scanned within the interval
-- (counting from check-in, then from its last scan). Raises one alert per missed round and tells owners and admins.
CREATE OR REPLACE FUNCTION hr.sg_check_patrols(p_tenant uuid) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x record; n int := 0; m record;
BEGIN
  FOR x IN
    SELECT h.id AS shift_id, h.tenant_id, h.site_id, s.name AS site, s.patrol_every_minutes AS every, k.id AS checkpoint_id, k.name AS checkpoint,
      greatest(h.checked_in_at, coalesce((SELECT max(sc.scanned_at) FROM hr.sg_scans sc WHERE sc.checkpoint_id = k.id AND sc.scanned_at >= h.checked_in_at), h.checked_in_at))
        + make_interval(mins => s.patrol_every_minutes) AS due_at,
      (SELECT e.first_name || ' ' || e.last_name FROM hr.employees e WHERE e.id = h.employee_id) AS guard
    FROM hr.sg_shifts h JOIN hr.sg_sites s ON s.id = h.site_id JOIN hr.sg_checkpoints k ON k.site_id = s.id
    WHERE h.checked_in_at IS NOT NULL AND h.checked_out_at IS NULL AND s.patrol_every_minutes IS NOT NULL AND s.active
      AND (p_tenant IS NULL OR h.tenant_id = p_tenant) AND h.checked_in_at > now() - interval '26 hours'
  LOOP
    CONTINUE WHEN x.due_at > now();
    INSERT INTO hr.sg_alerts (tenant_id, site_id, shift_id, checkpoint_id, due_at) VALUES (x.tenant_id, x.site_id, x.shift_id, x.checkpoint_id, x.due_at)
    ON CONFLICT DO NOTHING;
    IF FOUND THEN
      n := n + 1;
      FOR m IN SELECT user_id FROM public.tenant_members WHERE tenant_id = x.tenant_id AND role IN ('owner','admin') LOOP
        PERFORM scheduler.notify(x.tenant_id, m.user_id, left('Missed patrol: ' || x.checkpoint || ' at ' || x.site, 200),
          coalesce(x.guard, 'The guard') || ' has not scanned ' || x.checkpoint || ' since ' || to_char(x.due_at - make_interval(mins => x.every), 'HH24:MI') || ' (UTC).',
          '/saas/hr/security', 'sg_missed_' || x.shift_id || '_' || x.checkpoint_id || '_' || extract(epoch FROM x.due_at)::bigint);
      END LOOP;
    END IF;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION hr.sg_alerts_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  PERFORM hr.sg_check_patrols(p_tenant);
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'),
    'alerts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'site', s.name, 'checkpoint', k.name, 'due_at', a.due_at, 'raised_at', a.raised_at,
        'resolved_at', a.resolved_at, 'resolved_note', a.resolved_note,
        'guard', (SELECT e.first_name || ' ' || e.last_name FROM hr.sg_shifts h JOIN hr.employees e ON e.id = h.employee_id WHERE h.id = a.shift_id)) ORDER BY a.resolved_at NULLS FIRST, a.raised_at DESC)
      FROM (SELECT * FROM hr.sg_alerts WHERE tenant_id = p_tenant AND (resolved_at IS NULL OR raised_at > now() - interval '7 days') ORDER BY raised_at DESC LIMIT 200) a
      JOIN hr.sg_sites s ON s.id = a.site_id JOIN hr.sg_checkpoints k ON k.id = a.checkpoint_id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION hr.sg_alert_resolve(p_tenant uuid, p_id uuid, p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  UPDATE hr.sg_alerts SET resolved_at = now(), resolved_by = auth.uid(), resolved_note = left(nullif(btrim(p_note), ''), 500)
    WHERE id = p_id AND tenant_id = p_tenant AND resolved_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Alert not found or already dealt with'; END IF;
END $$;

-- ============================================================ 3. licences and training
CREATE TABLE IF NOT EXISTS hr.sg_licences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  kind text NOT NULL DEFAULT 'licence' CHECK (kind IN ('licence','training','other')),
  name text NOT NULL, number text, issued_on date, expires_on date,
  required boolean NOT NULL DEFAULT true,
  notes text, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sg_licences_idx ON hr.sg_licences (tenant_id, expires_on);

CREATE OR REPLACE FUNCTION hr.sg_licences_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'),
    'guards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', e.first_name || ' ' || e.last_name) ORDER BY e.first_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb),
    'licences', coalesce((SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object('guard', e.first_name || ' ' || e.last_name, 'days_left', l.expires_on - current_date,
        'state', CASE WHEN l.expires_on IS NULL THEN 'no_expiry' WHEN l.expires_on < current_date THEN 'expired' WHEN l.expires_on <= current_date + 60 THEN 'expiring' ELSE 'ok' END)
        ORDER BY l.expires_on NULLS LAST, e.first_name)
      FROM hr.sg_licences l JOIN hr.employees e ON e.id = l.employee_id WHERE l.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION hr.sg_licence_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF p_data ->> 'remove' = 'true' THEN
    DELETE FROM hr.sg_licences WHERE id = (p_data ->> 'id')::uuid AND tenant_id = p_tenant;
    RETURN NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = nullif(p_data ->> 'employee_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the guard'; END IF;
  IF coalesce(btrim(p_data ->> 'name'), '') = '' THEN RAISE EXCEPTION 'Name the licence or course'; END IF;
  IF nullif(p_data ->> 'issued_on', '') IS NOT NULL AND nullif(p_data ->> 'expires_on', '') IS NOT NULL AND (p_data ->> 'expires_on')::date < (p_data ->> 'issued_on')::date THEN
    RAISE EXCEPTION 'The expiry date is before the issue date';
  END IF;
  IF nullif(p_data ->> 'id', '') IS NULL THEN
    INSERT INTO hr.sg_licences (tenant_id, employee_id, kind, name, number, issued_on, expires_on, required, notes)
    VALUES (p_tenant, (p_data ->> 'employee_id')::uuid, coalesce(nullif(p_data ->> 'kind', ''), 'licence'), btrim(p_data ->> 'name'), nullif(btrim(p_data ->> 'number'), ''),
      nullif(p_data ->> 'issued_on', '')::date, nullif(p_data ->> 'expires_on', '')::date, coalesce((p_data ->> 'required')::boolean, true), nullif(btrim(p_data ->> 'notes'), ''))
    RETURNING id INTO v;
  ELSE
    UPDATE hr.sg_licences SET employee_id = (p_data ->> 'employee_id')::uuid, kind = coalesce(nullif(p_data ->> 'kind', ''), kind), name = btrim(p_data ->> 'name'),
      number = nullif(btrim(p_data ->> 'number'), ''), issued_on = nullif(p_data ->> 'issued_on', '')::date, expires_on = nullif(p_data ->> 'expires_on', '')::date,
      required = coalesce((p_data ->> 'required')::boolean, required), notes = nullif(btrim(p_data ->> 'notes'), '')
    WHERE id = (p_data ->> 'id')::uuid AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v;
END $$;

-- Rostering now refuses a guard whose required licence or training has expired by the end of the shift
CREATE OR REPLACE FUNCTION hr.sg_shift_save(p_tenant uuid, p_site uuid, p_employee uuid, p_starts timestamptz, p_ends timestamptz, p_note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; lapsed text;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.sg_sites WHERE id = p_site AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Site not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the guard'; END IF;
  IF p_starts IS NULL OR p_ends IS NULL OR p_ends <= p_starts THEN RAISE EXCEPTION 'The shift must end after it starts'; END IF;
  IF p_ends - p_starts > interval '24 hours' THEN RAISE EXCEPTION 'A shift can be at most 24 hours'; END IF;
  SELECT string_agg(name || ' (expired ' || to_char(expires_on, 'DD Mon YYYY') || ')', ', ') INTO lapsed
    FROM hr.sg_licences WHERE employee_id = p_employee AND tenant_id = p_tenant AND required AND expires_on IS NOT NULL AND expires_on < p_ends::date;
  IF lapsed IS NOT NULL THEN RAISE EXCEPTION 'This guard can''t be rostered: %', lapsed; END IF;
  IF EXISTS (SELECT 1 FROM hr.sg_shifts WHERE tenant_id = p_tenant AND employee_id = p_employee AND tstzrange(starts_at, ends_at) && tstzrange(p_starts, p_ends)) THEN
    RAISE EXCEPTION 'This guard already has a shift at that time';
  END IF;
  INSERT INTO hr.sg_shifts (tenant_id, site_id, employee_id, starts_at, ends_at, note, created_by)
    VALUES (p_tenant, p_site, p_employee, p_starts, p_ends, nullif(btrim(p_note), ''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- ============================================================ 4. overtime and night pay
CREATE TABLE IF NOT EXISTS hr.sg_pay_rules (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  base_rate numeric(10,2) NOT NULL DEFAULT 0 CHECK (base_rate >= 0),
  overtime_after_hours numeric(5,2) NOT NULL DEFAULT 48 CHECK (overtime_after_hours BETWEEN 0 AND 168),
  overtime_multiplier numeric(4,2) NOT NULL DEFAULT 1.5 CHECK (overtime_multiplier BETWEEN 1 AND 5),
  night_start time NOT NULL DEFAULT '22:00', night_end time NOT NULL DEFAULT '06:00',
  night_multiplier numeric(4,2) NOT NULL DEFAULT 1.25 CHECK (night_multiplier BETWEEN 1 AND 5),
  weekend_multiplier numeric(4,2) NOT NULL DEFAULT 1 CHECK (weekend_multiplier BETWEEN 1 AND 5),
  time_zone text NOT NULL DEFAULT 'UTC',
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS hr.sg_guard_rates (
  employee_id uuid PRIMARY KEY REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  hourly_rate numeric(10,2) NOT NULL CHECK (hourly_rate >= 0)
);
CREATE TABLE IF NOT EXISTS hr.sg_pay_exports (
  run_id uuid NOT NULL, employee_id uuid NOT NULL, tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  amount numeric(12,2) NOT NULL, period_from date NOT NULL, period_to date NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (run_id, employee_id)
);

CREATE OR REPLACE FUNCTION hr.sg_pay_rules_get(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  IF r NOT IN ('owner','admin') THEN RAISE EXCEPTION 'Only an owner or admin can see pay rules'; END IF;
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant),
    'rules', coalesce((SELECT to_jsonb(x) FROM hr.sg_pay_rules x WHERE x.tenant_id = p_tenant), jsonb_build_object('base_rate', 0, 'overtime_after_hours', 48, 'overtime_multiplier', 1.5,
      'night_start', '22:00', 'night_end', '06:00', 'night_multiplier', 1.25, 'weekend_multiplier', 1, 'time_zone', 'UTC')),
    'rates', coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', e.id, 'name', e.first_name || ' ' || e.last_name, 'hourly_rate', g.hourly_rate) ORDER BY e.first_name)
      FROM hr.employees e LEFT JOIN hr.sg_guard_rates g ON g.employee_id = e.id WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'run_number', run_number, 'period_start', period_start, 'period_end', period_end) ORDER BY period_start DESC)
      FROM hr.pay_runs WHERE tenant_id = p_tenant AND status = 'draft'), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION hr.sg_pay_rules_save(p_tenant uuid, p_rules jsonb, p_rates jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; tz text := coalesce(nullif(btrim(p_rules ->> 'time_zone'), ''), 'UTC');
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = tz) THEN RAISE EXCEPTION 'Choose a valid time zone'; END IF;
  IF p_rules IS NOT NULL THEN
    INSERT INTO hr.sg_pay_rules (tenant_id, base_rate, overtime_after_hours, overtime_multiplier, night_start, night_end, night_multiplier, weekend_multiplier, time_zone, updated_at)
    VALUES (p_tenant, coalesce(nullif(p_rules ->> 'base_rate', '')::numeric, 0), coalesce(nullif(p_rules ->> 'overtime_after_hours', '')::numeric, 48),
      coalesce(nullif(p_rules ->> 'overtime_multiplier', '')::numeric, 1.5), coalesce(nullif(p_rules ->> 'night_start', '')::time, '22:00'),
      coalesce(nullif(p_rules ->> 'night_end', '')::time, '06:00'), coalesce(nullif(p_rules ->> 'night_multiplier', '')::numeric, 1.25),
      coalesce(nullif(p_rules ->> 'weekend_multiplier', '')::numeric, 1), tz, now())
    ON CONFLICT (tenant_id) DO UPDATE SET base_rate = EXCLUDED.base_rate, overtime_after_hours = EXCLUDED.overtime_after_hours, overtime_multiplier = EXCLUDED.overtime_multiplier,
      night_start = EXCLUDED.night_start, night_end = EXCLUDED.night_end, night_multiplier = EXCLUDED.night_multiplier, weekend_multiplier = EXCLUDED.weekend_multiplier,
      time_zone = EXCLUDED.time_zone, updated_at = now();
  END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_rates, '[]'::jsonb)) LOOP
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = (x ->> 'employee_id')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Guard not found'; END IF;
    IF nullif(x ->> 'hourly_rate', '') IS NULL THEN
      DELETE FROM hr.sg_guard_rates WHERE employee_id = (x ->> 'employee_id')::uuid;
    ELSE
      INSERT INTO hr.sg_guard_rates (employee_id, tenant_id, hourly_rate) VALUES ((x ->> 'employee_id')::uuid, p_tenant, (x ->> 'hourly_rate')::numeric)
      ON CONFLICT (employee_id) DO UPDATE SET hourly_rate = EXCLUDED.hourly_rate;
    END IF;
  END LOOP;
END $$;

-- Hours worked (checked in to checked out) between two dates, split into regular, overtime (hours over the weekly
-- threshold, counted in order through each week), night (inside the night window) and weekend, with pay at each guard's rate.
CREATE OR REPLACE FUNCTION hr.sg_pay_calc(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE ru hr.sg_pay_rules; sh record; guards jsonb := '{}'::jsonb; g jsonb; k text; wk text; week_hours jsonb := '{}'::jsonb;
  hrs numeric; night numeric; prior numeric; ot numeric; wkend numeric; rate numeric; d date; ns timestamptz; ne timestamptz; lines jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO ru FROM hr.sg_pay_rules WHERE tenant_id = p_tenant;
  IF ru.tenant_id IS NULL THEN ru.base_rate := 0; ru.overtime_after_hours := 48; ru.overtime_multiplier := 1.5; ru.night_start := '22:00'; ru.night_end := '06:00';
    ru.night_multiplier := 1.25; ru.weekend_multiplier := 1; ru.time_zone := 'UTC'; END IF;
  FOR sh IN SELECT h.*, e.first_name || ' ' || e.last_name AS guard, s.name AS site, coalesce(gr.hourly_rate, ru.base_rate) AS rate
    FROM hr.sg_shifts h JOIN hr.employees e ON e.id = h.employee_id JOIN hr.sg_sites s ON s.id = h.site_id LEFT JOIN hr.sg_guard_rates gr ON gr.employee_id = h.employee_id
    WHERE h.tenant_id = p_tenant AND h.checked_in_at IS NOT NULL AND h.checked_out_at IS NOT NULL
      AND (h.checked_in_at AT TIME ZONE ru.time_zone)::date BETWEEN p_from AND p_to
    ORDER BY h.employee_id, h.checked_in_at
  LOOP
    hrs := round(extract(epoch FROM sh.checked_out_at - sh.checked_in_at) / 3600, 2);
    -- night: overlap with each night window touching the shift (local time)
    night := 0; wkend := 0;
    d := (sh.checked_in_at AT TIME ZONE ru.time_zone)::date - 1;
    WHILE d <= (sh.checked_out_at AT TIME ZONE ru.time_zone)::date LOOP
      ns := (d + ru.night_start) AT TIME ZONE ru.time_zone;
      ne := (CASE WHEN ru.night_end <= ru.night_start THEN d + 1 ELSE d END + ru.night_end) AT TIME ZONE ru.time_zone;
      night := night + greatest(0, extract(epoch FROM least(ne, sh.checked_out_at) - greatest(ns, sh.checked_in_at)) / 3600);
      -- weekend: Saturday and Sunday (local)
      IF extract(isodow FROM d + 1) IN (6, 7) THEN
        wkend := wkend + greatest(0, extract(epoch FROM least(((d + 2)::timestamp AT TIME ZONE ru.time_zone), sh.checked_out_at) - greatest(((d + 1)::timestamp AT TIME ZONE ru.time_zone), sh.checked_in_at)) / 3600);
      END IF;
      d := d + 1;
    END LOOP;
    night := round(night, 2); wkend := round(wkend, 2);
    wk := sh.employee_id::text || ':' || to_char((sh.checked_in_at AT TIME ZONE ru.time_zone)::date, 'IYYY-IW');
    prior := coalesce((week_hours ->> wk)::numeric, 0);
    ot := round(greatest(0, prior + hrs - ru.overtime_after_hours) - greatest(0, prior - ru.overtime_after_hours), 2);
    week_hours := week_hours || jsonb_build_object(wk, prior + hrs);
    rate := sh.rate;
    lines := lines || jsonb_build_array(jsonb_build_object('shift_id', sh.id, 'guard', sh.guard, 'employee_id', sh.employee_id, 'site', sh.site, 'in', sh.checked_in_at, 'out', sh.checked_out_at,
      'hours', hrs, 'overtime', ot, 'night', night, 'weekend', wkend, 'rate', rate));
    k := sh.employee_id::text;
    g := coalesce(guards -> k, jsonb_build_object('employee_id', sh.employee_id, 'guard', sh.guard, 'rate', rate, 'hours', 0, 'overtime', 0, 'night', 0, 'weekend', 0, 'shifts', 0));
    g := g || jsonb_build_object('hours', (g ->> 'hours')::numeric + hrs, 'overtime', (g ->> 'overtime')::numeric + ot, 'night', (g ->> 'night')::numeric + night,
      'weekend', (g ->> 'weekend')::numeric + wkend, 'shifts', (g ->> 'shifts')::int + 1);
    guards := guards || jsonb_build_object(k, g);
  END LOOP;
  RETURN jsonb_build_object('rules', to_jsonb(ru), 'from', p_from, 'to', p_to, 'shifts', lines,
    'guards', coalesce((SELECT jsonb_agg(v || jsonb_build_object(
        'base_pay', round((v ->> 'hours')::numeric * (v ->> 'rate')::numeric, 2),
        'overtime_premium', round((v ->> 'overtime')::numeric * (v ->> 'rate')::numeric * (ru.overtime_multiplier - 1), 2),
        'night_premium', round((v ->> 'night')::numeric * (v ->> 'rate')::numeric * (ru.night_multiplier - 1), 2),
        'weekend_premium', round((v ->> 'weekend')::numeric * (v ->> 'rate')::numeric * (ru.weekend_multiplier - 1), 2),
        'total', round((v ->> 'hours')::numeric * (v ->> 'rate')::numeric
          + (v ->> 'overtime')::numeric * (v ->> 'rate')::numeric * (ru.overtime_multiplier - 1)
          + (v ->> 'night')::numeric * (v ->> 'rate')::numeric * (ru.night_multiplier - 1)
          + (v ->> 'weekend')::numeric * (v ->> 'rate')::numeric * (ru.weekend_multiplier - 1), 2)) ORDER BY v ->> 'guard')
      FROM jsonb_each(guards) e(key, v)), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION hr.sg_pay_report(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a date range'; END IF;
  IF p_to - p_from > 92 THEN RAISE EXCEPTION 'Choose at most three months at a time'; END IF;
  RETURN hr.sg_pay_calc(p_tenant, p_from, p_to) || jsonb_build_object('currency', commerce.ind3_currency(p_tenant));
END $$;

-- Adds each guard's overtime, night and weekend premiums to their line in a draft pay run (as additions).
-- Sending again for the same run replaces what was sent before, so it never double-pays.
CREATE OR REPLACE FUNCTION hr.sg_pay_to_run(p_tenant uuid, p_run uuid, p_from date, p_to date, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE calc jsonb; g jsonb; line hr.pay_lines; prem numeric; prev numeric; n int := 0; missing jsonb := '[]'::jsonb;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm sending the premiums to payroll first'; END IF;
  PERFORM hr.draft_run(p_tenant, p_run);
  calc := hr.sg_pay_calc(p_tenant, p_from, p_to);
  FOR g IN SELECT * FROM jsonb_array_elements(calc -> 'guards') LOOP
    prem := (g ->> 'overtime_premium')::numeric + (g ->> 'night_premium')::numeric + (g ->> 'weekend_premium')::numeric;
    SELECT * INTO line FROM hr.pay_lines WHERE run_id = p_run AND employee_id = (g ->> 'employee_id')::uuid AND tenant_id = p_tenant;
    IF line.id IS NULL THEN missing := missing || jsonb_build_array(g ->> 'guard'); CONTINUE; END IF;
    SELECT amount INTO prev FROM hr.sg_pay_exports WHERE run_id = p_run AND employee_id = line.employee_id;
    PERFORM hr.update_pay_line(p_tenant, line.id, jsonb_build_object('additions', greatest(0, line.additions - coalesce(prev, 0) + prem),
      'note', left('Guarding premiums ' || p_from || ' to ' || p_to || ': overtime ' || (g ->> 'overtime') || ' h, night ' || (g ->> 'night') || ' h', 200)));
    INSERT INTO hr.sg_pay_exports (run_id, employee_id, tenant_id, amount, period_from, period_to) VALUES (p_run, line.employee_id, p_tenant, prem, p_from, p_to)
    ON CONFLICT (run_id, employee_id) DO UPDATE SET amount = EXCLUDED.amount, period_from = EXCLUDED.period_from, period_to = EXCLUDED.period_to, created_at = now();
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('updated', n, 'not_in_run', missing);
END $$;

-- ============================================================ 5. client portal
CREATE TABLE IF NOT EXISTS hr.sg_client_links (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token text NOT NULL UNIQUE,
  views int NOT NULL DEFAULT 0, last_viewed_at timestamptz,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION hr.sg_client_links_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('customer_id', c.id, 'client', c.name, 'sites', (SELECT count(*) FROM hr.sg_sites s WHERE s.customer_id = c.id AND s.active),
      'token', l.token, 'views', l.views, 'last_viewed_at', l.last_viewed_at) ORDER BY c.name)
    FROM accounting.customers c LEFT JOIN hr.sg_client_links l ON l.customer_id = c.id
    WHERE c.tenant_id = p_tenant AND EXISTS (SELECT 1 FROM hr.sg_sites s WHERE s.customer_id = c.id)), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.sg_client_link(p_tenant uuid, p_customer uuid, p_off boolean DEFAULT false) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Client not found'; END IF;
  IF coalesce(p_off, false) THEN DELETE FROM hr.sg_client_links WHERE customer_id = p_customer; RETURN NULL; END IF;
  INSERT INTO hr.sg_client_links (customer_id, tenant_id, token, created_by) VALUES (p_customer, p_tenant, k, auth.uid())
  ON CONFLICT (customer_id) DO UPDATE SET token = EXCLUDED.token, views = 0, last_viewed_at = NULL, created_by = EXCLUDED.created_by, created_at = now();
  RETURN k;
END $$;

-- Public: what a client sees from their private link. Guards' names are left out; incident details are shown.
CREATE OR REPLACE FUNCTION public.guarding_portal(p_token text, p_days int DEFAULT 30) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l hr.sg_client_links; d int := least(greatest(coalesce(p_days, 30), 1), 180);
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO l FROM hr.sg_client_links WHERE token = p_token;
  IF l.customer_id IS NULL THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  UPDATE hr.sg_client_links SET views = views + 1, last_viewed_at = now() WHERE customer_id = l.customer_id;
  RETURN jsonb_build_object('company', (SELECT name FROM public.tenants WHERE id = l.tenant_id), 'client', (SELECT name FROM accounting.customers WHERE id = l.customer_id), 'days', d,
    'sites', coalesce((SELECT jsonb_agg(jsonb_build_object('name', s.name, 'address', s.address,
        'hours', (SELECT coalesce(round(sum(extract(epoch FROM h.checked_out_at - h.checked_in_at) / 3600)::numeric, 1), 0) FROM hr.sg_shifts h
          WHERE h.site_id = s.id AND h.checked_out_at IS NOT NULL AND h.checked_in_at > now() - make_interval(days => d)),
        'shifts', (SELECT count(*) FROM hr.sg_shifts h WHERE h.site_id = s.id AND h.checked_in_at > now() - make_interval(days => d)),
        'scans', (SELECT count(*) FROM hr.sg_scans x WHERE x.site_id = s.id AND x.scanned_at > now() - make_interval(days => d)),
        'missed_patrols', (SELECT count(*) FROM hr.sg_alerts a WHERE a.site_id = s.id AND a.raised_at > now() - make_interval(days => d)),
        'on_duty_now', EXISTS (SELECT 1 FROM hr.sg_shifts h WHERE h.site_id = s.id AND h.checked_in_at IS NOT NULL AND h.checked_out_at IS NULL)) ORDER BY s.name)
      FROM hr.sg_sites s WHERE s.customer_id = l.customer_id AND s.active), '[]'::jsonb),
    'incidents', coalesce((SELECT jsonb_agg(jsonb_build_object('site', s.name, 'occurred_at', i.occurred_at, 'severity', i.severity, 'title', i.title, 'details', i.details,
        'status', i.status, 'closed_note', i.closed_note, 'closed_at', i.closed_at) ORDER BY i.occurred_at DESC)
      FROM hr.sg_incidents i JOIN hr.sg_sites s ON s.id = i.site_id WHERE s.customer_id = l.customer_id AND (i.status = 'open' OR i.occurred_at > now() - make_interval(days => d))), '[]'::jsonb));
END $$;

-- ============================================================ job, RLS, grants
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'sg-missed-patrols') THEN PERFORM cron.unschedule('sg-missed-patrols'); END IF;
  PERFORM cron.schedule('sg-missed-patrols', '*/10 * * * *', 'SELECT hr.sg_check_patrols(NULL)');
END $$;

DO $$
DECLARE t text; f record;
BEGIN
  FOREACH t IN ARRAY ARRAY['sg_alerts','sg_licences','sg_pay_rules','sg_guard_rates','sg_pay_exports','sg_client_links'] LOOP
    EXECUTE format('ALTER TABLE hr.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON hr.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'hr' AND p.proname IN ('sg_metres','sg_site_geo','sg_clock_geo','sg_check_patrols','sg_alerts_list','sg_alert_resolve','sg_licences_list','sg_licence_save',
      'sg_shift_save','sg_pay_rules_get','sg_pay_rules_save','sg_pay_calc','sg_pay_report','sg_pay_to_run','sg_client_links_list','sg_client_link') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    IF f.proname NOT IN ('sg_metres','sg_check_patrols','sg_pay_calc') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
  REVOKE ALL ON FUNCTION public.guarding_portal(text, int) FROM PUBLIC;
  GRANT EXECUTE ON FUNCTION public.guarding_portal(text, int) TO anon, authenticated;
END $$;

NOTIFY pgrst, 'reload schema';
