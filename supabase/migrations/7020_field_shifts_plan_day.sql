-- 7020: Field service shifts and "Plan my day"
--  1. Shifts: per technician weekly hours (one start/end per weekday), time off (dates + reason) and an on-call rota.
--     HR leave, company holidays and scheduler days off are already read by field.away_reason; field time off is
--     added to it, not a copy of HR leave (use it for training days, vehicle off the road, etc.).
--     A technician with no weekly hours keeps the old behaviour (work_days / work_start / work_end on the technician).
--     Outside their hours a technician shows as busy ('off_shift' in field.busy_of), so the slot finders, conflict
--     checks, suggestions and the auto-planner all skip those times without changes of their own.
--  2. Plan my day: field.dispatch_propose was already the auto-scheduler (urgency order, SLA / distance / overtime /
--     workload scoring, travel chained from the last stop). It now also uses each day's shift hours and skips
--     technicians without the job's valid certificates. Review and accept with field.dispatch_accept (all or per job).
-- No AI. Nothing changes for a company until it fills in hours or time off.

BEGIN;

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS field.tech_hours (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),  -- ISO: 1 Monday .. 7 Sunday
  starts time NOT NULL,
  ends time NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (technician_id, weekday),
  CHECK (ends > starts)
);
CREATE INDEX IF NOT EXISTS tech_hours_tenant_idx ON field.tech_hours (tenant_id);

CREATE TABLE IF NOT EXISTS field.tech_time_off (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  starts_on date NOT NULL,
  ends_on date NOT NULL,
  reason text CHECK (reason IS NULL OR length(reason) <= 200),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on - starts_on <= 366)
);
CREATE INDEX IF NOT EXISTS tech_time_off_tech_idx ON field.tech_time_off (technician_id, starts_on, ends_on);
CREATE INDEX IF NOT EXISTS tech_time_off_tenant_idx ON field.tech_time_off (tenant_id, ends_on);

CREATE TABLE IF NOT EXISTS field.on_call (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  technician_id uuid NOT NULL REFERENCES field.technicians(id) ON DELETE CASCADE,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  note text CHECK (note IS NULL OR length(note) <= 200),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at AND ends_at - starts_at <= interval '31 days')
);
CREATE INDEX IF NOT EXISTS on_call_tenant_idx ON field.on_call (tenant_id, starts_at, ends_at);

DO $rls$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['tech_hours', 'tech_time_off', 'on_call'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON field.%I FOR SELECT USING (field.is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM anon', t);
    EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t);
  END LOOP;
END $rls$;

-- ============================================================ helpers
-- Shift hours for a day. NULL starts/ends with has_hours = true means "not working that weekday".
-- has_hours = false: no weekly hours set, the caller keeps using the technician's work_days/work_start/work_end.
CREATE OR REPLACE FUNCTION field.shift_of(p_tech uuid, p_day date)
 RETURNS TABLE(has_hours boolean, starts time, ends time)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM field.tech_hours h WHERE h.technician_id = p_tech),
    (SELECT h.starts FROM field.tech_hours h WHERE h.technician_id = p_tech AND h.weekday = extract(isodow FROM p_day)::smallint),
    (SELECT h.ends FROM field.tech_hours h WHERE h.technician_id = p_tech AND h.weekday = extract(isodow FROM p_day)::smallint);
$function$;

-- Same as before, plus field time off and "not on shift" for technicians with weekly hours
CREATE OR REPLACE FUNCTION field.away_reason(p_tenant uuid, p_tech uuid, p_day date)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH t AS (SELECT user_id FROM field.technicians WHERE id = p_tech AND tenant_id = p_tenant)
  SELECT coalesce(
    (SELECT 'Company holiday: ' || h.name FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date = p_day LIMIT 1),
    (SELECT CASE WHEN lr.half_day THEN 'On leave for half the day' ELSE 'On leave' END
       FROM hr.leave_requests lr JOIN hr.employees e ON e.id = lr.employee_id JOIN t ON t.user_id = e.user_id
       WHERE lr.tenant_id = p_tenant AND e.tenant_id = p_tenant AND lr.status = 'approved'
         AND p_day BETWEEN lr.start_date AND lr.end_date LIMIT 1),
    (SELECT CASE WHEN d.user_id IS NULL THEN 'The company is closed' ELSE 'Day off' END
       FROM scheduler.days_off d LEFT JOIN t ON true
       WHERE d.tenant_id = p_tenant AND d.off_date = p_day AND (d.user_id IS NULL OR d.user_id = t.user_id) LIMIT 1),
    (SELECT 'Time off' || coalesce(': ' || nullif(btrim(o.reason), ''), '') FROM field.tech_time_off o
       WHERE o.tenant_id = p_tenant AND o.technician_id = p_tech AND p_day BETWEEN o.starts_on AND o.ends_on LIMIT 1),
    (SELECT 'Not on shift that day' FROM field.shift_of(p_tech, p_day) sh WHERE sh.has_hours AND sh.starts IS NULL));
$function$;

-- Same as before, plus time outside the weekly hours ('off_shift') and field time off ('time_off').
-- Technicians without weekly hours get no off_shift rows, exactly as before.
CREATE OR REPLACE FUNCTION field.busy_of(p_tenant uuid, p_tech uuid, p_from timestamp with time zone, p_to timestamp with time zone, p_job uuid)
 RETURNS TABLE(starts_at timestamp with time zone, ends_at timestamp with time zone, kind text, label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH t AS (SELECT user_id FROM field.technicians WHERE id = p_tech AND tenant_id = p_tenant),
  z AS (SELECT field.zone(p_tenant) AS zone),
  days AS (
    SELECT d::date AS day, z.zone FROM z, generate_series((p_from AT TIME ZONE z.zone)::date, (p_to AT TIME ZONE z.zone)::date, interval '1 day') d
    WHERE p_from IS NOT NULL AND p_to IS NOT NULL AND p_to - p_from <= interval '62 days'
      AND EXISTS (SELECT 1 FROM field.tech_hours h WHERE h.technician_id = p_tech AND h.tenant_id = p_tenant)),
  off AS (
    SELECT (days.day::timestamp AT TIME ZONE days.zone) AS s,
      ((days.day + coalesce(h.starts, time '24:00'))::timestamp AT TIME ZONE days.zone) AS e
    FROM days LEFT JOIN field.tech_hours h ON h.technician_id = p_tech AND h.weekday = extract(isodow FROM days.day)::smallint
    UNION ALL
    SELECT ((days.day + h.ends)::timestamp AT TIME ZONE days.zone), ((days.day + 1)::timestamp AT TIME ZONE days.zone)
    FROM days JOIN field.tech_hours h ON h.technician_id = p_tech AND h.weekday = extract(isodow FROM days.day)::smallint)
  SELECT j.scheduled_start, j.scheduled_end, 'job', field.label(j.number) || ' ' || j.title
    FROM field.jobs j
    WHERE j.tenant_id = p_tenant AND j.technician_id = p_tech AND j.id IS DISTINCT FROM p_job
      AND j.status IN ('scheduled', 'travelling', 'on_site')
      AND j.scheduled_start < p_to AND j.scheduled_end > p_from
  UNION ALL
  SELECT b.starts_at, b.blocked_until, 'booking', 'Booking: ' || b.customer_name
    FROM scheduler.bookings b JOIN t ON t.user_id = b.staff_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.starts_at < p_to AND b.blocked_until > p_from
  UNION ALL
  SELECT m.starts_at, m.starts_at + m.duration_minutes * interval '1 minute', 'meeting', 'Meeting: ' || m.title
    FROM scheduler.meetings m JOIN t ON t.user_id = m.host_id
    WHERE m.tenant_id = p_tenant AND m.status <> 'cancelled' AND m.starts_at < p_to
      AND m.starts_at + m.duration_minutes * interval '1 minute' > p_from
  UNION ALL
  SELECT bb.starts_at, bb.ends_at, 'busy', 'Busy in their calendar'
    FROM scheduler.busy_blocks bb JOIN t ON t.user_id = bb.user_id
    WHERE bb.tenant_id = p_tenant AND bb.starts_at < p_to AND bb.ends_at > p_from
  UNION ALL
  SELECT off.s, off.e, 'off_shift', 'Outside working hours' FROM off WHERE off.e > off.s AND off.s < p_to AND off.e > p_from
  UNION ALL
  SELECT (o.starts_on::timestamp AT TIME ZONE z.zone), ((o.ends_on + 1)::timestamp AT TIME ZONE z.zone), 'time_off',
      'Time off' || coalesce(': ' || nullif(btrim(o.reason), ''), '')
    FROM field.tech_time_off o, z
    WHERE o.tenant_id = p_tenant AND o.technician_id = p_tech
      AND (o.starts_on::timestamp AT TIME ZONE z.zone) < p_to AND ((o.ends_on + 1)::timestamp AT TIME ZONE z.zone) > p_from;
$function$;

-- Can this technician take work between p_from and p_to? Returns { available, reasons[], on_call }
CREATE OR REPLACE FUNCTION field.tech_available(p_tenant uuid, p_tech uuid, p_from timestamptz, p_to timestamptz)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  zone text := field.zone(p_tenant);
  reasons text[];
  v_on_call boolean;
BEGIN
  PERFORM field.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from THEN RAISE EXCEPTION 'Choose a start before the end'; END IF;
  IF p_to - p_from > interval '31 days' THEN RAISE EXCEPTION 'Check up to 31 days at a time'; END IF;
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = p_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Technician not found'; END IF;

  SELECT array_agg(DISTINCT r ORDER BY r) INTO reasons FROM (
    SELECT field.away_reason(p_tenant, p_tech, d::date) AS r
      FROM generate_series((p_from AT TIME ZONE zone)::date, ((p_to - interval '1 second') AT TIME ZONE zone)::date, interval '1 day') d
    UNION ALL
    SELECT b.label || ' ' || to_char(b.starts_at AT TIME ZONE zone, 'DD Mon HH24:MI') || '-' || to_char(b.ends_at AT TIME ZONE zone, 'HH24:MI')
      FROM field.busy_of(p_tenant, p_tech, p_from, p_to, NULL) b WHERE b.kind NOT IN ('off_shift', 'time_off')
    UNION ALL
    SELECT 'Outside working hours' FROM field.busy_of(p_tenant, p_tech, p_from, p_to, NULL) b WHERE b.kind = 'off_shift'
  ) x WHERE r IS NOT NULL;

  v_on_call := EXISTS (SELECT 1 FROM field.on_call c WHERE c.tenant_id = p_tenant AND c.technician_id = p_tech
    AND c.starts_at < p_to AND c.ends_at > p_from);
  RETURN jsonb_build_object('available', coalesce(cardinality(reasons), 0) = 0, 'reasons', to_jsonb(coalesce(reasons, '{}')),
    'on_call', v_on_call);
END $function$;

-- ============================================================ save / list
-- p_hours: [{ "weekday": 1, "starts": "08:00", "ends": "17:00" }, ...]; an empty list clears the hours (back to defaults).
-- The technician's work_days / work_start / work_end follow the hours, so older screens stay in step.
CREATE OR REPLACE FUNCTION field.save_tech_hours(p_tenant uuid, p_tech uuid, p_hours jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  h jsonb;
  v_day smallint;
  v_s time;
  v_e time;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = p_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Technician not found'; END IF;
  IF p_hours IS NULL OR jsonb_typeof(p_hours) <> 'array' THEN RAISE EXCEPTION 'Send the hours as a list'; END IF;
  IF jsonb_array_length(p_hours) > 7 THEN RAISE EXCEPTION 'One line per weekday'; END IF;

  DELETE FROM field.tech_hours WHERE technician_id = p_tech AND tenant_id = p_tenant;
  FOR h IN SELECT x FROM jsonb_array_elements(p_hours) x LOOP
    BEGIN
      v_day := (h->>'weekday')::smallint;
      v_s := (h->>'starts')::time;
      v_e := (h->>'ends')::time;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Check the day and times';
    END;
    IF v_day IS NULL OR v_day NOT BETWEEN 1 AND 7 THEN RAISE EXCEPTION 'Choose a weekday'; END IF;
    IF v_s IS NULL OR v_e IS NULL OR v_e <= v_s THEN RAISE EXCEPTION 'The finish time must be after the start time'; END IF;
    IF EXISTS (SELECT 1 FROM field.tech_hours WHERE technician_id = p_tech AND weekday = v_day) THEN
      RAISE EXCEPTION 'Each weekday can only appear once';
    END IF;
    INSERT INTO field.tech_hours (tenant_id, technician_id, weekday, starts, ends) VALUES (p_tenant, p_tech, v_day, v_s, v_e);
  END LOOP;

  UPDATE field.technicians t SET
    work_days = coalesce((SELECT array_agg(weekday ORDER BY weekday) FROM field.tech_hours WHERE technician_id = p_tech), t.work_days),
    work_start = coalesce((SELECT min(starts) FROM field.tech_hours WHERE technician_id = p_tech), t.work_start),
    work_end = coalesce((SELECT max(ends) FROM field.tech_hours WHERE technician_id = p_tech), t.work_end)
  WHERE t.id = p_tech AND t.tenant_id = p_tenant;
  RETURN jsonb_build_object('saved', true, 'days', (SELECT count(*) FROM field.tech_hours WHERE technician_id = p_tech));
END $function$;

CREATE OR REPLACE FUNCTION field.save_time_off(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_tech uuid := nullif(p_data->>'technician_id', '')::uuid;
  v_s date := nullif(p_data->>'starts_on', '')::date;
  v_e date := coalesce(nullif(p_data->>'ends_on', '')::date, nullif(p_data->>'starts_on', '')::date);
  v_reason text := nullif(btrim(coalesce(p_data->>'reason', '')), '');
  v_id uuid;
  booked int;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a technician'; END IF;
  IF v_s IS NULL THEN RAISE EXCEPTION 'Choose the first day off'; END IF;
  IF v_e < v_s THEN RAISE EXCEPTION 'The last day must be on or after the first'; END IF;
  IF v_e - v_s > 366 THEN RAISE EXCEPTION 'Time off can be up to a year'; END IF;
  IF length(v_reason) > 200 THEN RAISE EXCEPTION 'Keep the reason under 200 characters'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO field.tech_time_off (tenant_id, technician_id, starts_on, ends_on, reason)
    VALUES (p_tenant, v_tech, v_s, v_e, v_reason) RETURNING id INTO v_id;
  ELSE
    UPDATE field.tech_time_off SET technician_id = v_tech, starts_on = v_s, ends_on = v_e, reason = v_reason
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Time off not found'; END IF;
  END IF;

  -- Jobs already booked in that time are not moved: say how many need a new technician
  SELECT count(*) INTO booked FROM field.jobs j
  WHERE j.tenant_id = p_tenant AND j.technician_id = v_tech AND j.status IN ('scheduled', 'travelling')
    AND (j.scheduled_start AT TIME ZONE field.zone(p_tenant))::date BETWEEN v_s AND v_e;
  RETURN jsonb_build_object('id', v_id, 'booked_jobs', booked);
END $function$;

CREATE OR REPLACE FUNCTION field.delete_time_off(p_tenant uuid, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.tech_time_off WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Time off not found'; END IF;
  RETURN jsonb_build_object('deleted', true);
END $function$;

CREATE OR REPLACE FUNCTION field.save_on_call(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  zone text := field.zone(p_tenant);
  v_tech uuid := nullif(p_data->>'technician_id', '')::uuid;
  v_s timestamptz;
  v_e timestamptz;
  v_note text := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_id uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a technician'; END IF;
  BEGIN
    -- Local wall-clock times in the company's time zone ("2026-12-20T18:00")
    v_s := (p_data->>'starts_at')::timestamp AT TIME ZONE zone;
    v_e := (p_data->>'ends_at')::timestamp AT TIME ZONE zone;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Check the start and end';
  END;
  IF v_s IS NULL OR v_e IS NULL OR v_e <= v_s THEN RAISE EXCEPTION 'The end must be after the start'; END IF;
  IF v_e - v_s > interval '31 days' THEN RAISE EXCEPTION 'An on-call turn can be up to 31 days'; END IF;
  IF length(v_note) > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO field.on_call (tenant_id, technician_id, starts_at, ends_at, note) VALUES (p_tenant, v_tech, v_s, v_e, v_note)
    RETURNING id INTO v_id;
  ELSE
    UPDATE field.on_call SET technician_id = v_tech, starts_at = v_s, ends_at = v_e, note = v_note
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'On-call turn not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END $function$;

CREATE OR REPLACE FUNCTION field.delete_on_call(p_tenant uuid, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.on_call WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'On-call turn not found'; END IF;
  RETURN jsonb_build_object('deleted', true);
END $function$;

-- Everything the Shifts screen needs: technicians with weekly hours, upcoming time off (incl. approved HR leave), on-call
CREATE OR REPLACE FUNCTION field.list_shifts(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  zone text := field.zone(p_tenant);
  today date := (now() AT TIME ZONE field.zone(p_tenant))::date;
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'today', today,
    'technicians', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.display_name,
        'work_days', to_jsonb(t.work_days), 'work_start', to_char(t.work_start, 'HH24:MI'), 'work_end', to_char(t.work_end, 'HH24:MI'),
        'hours', coalesce((SELECT jsonb_agg(jsonb_build_object('weekday', h.weekday, 'starts', to_char(h.starts, 'HH24:MI'),
            'ends', to_char(h.ends, 'HH24:MI')) ORDER BY h.weekday) FROM field.tech_hours h WHERE h.technician_id = t.id), '[]'),
        'today', field.away_reason(p_tenant, t.id, today)) ORDER BY t.display_name)
      FROM field.technicians t WHERE t.tenant_id = p_tenant AND t.active), '[]'),
    'time_off', coalesce((
      SELECT jsonb_agg(x ORDER BY x->>'starts_on') FROM (
        SELECT jsonb_build_object('id', o.id, 'source', 'field', 'technician_id', o.technician_id, 'technician', t.display_name,
          'starts_on', o.starts_on, 'ends_on', o.ends_on, 'reason', o.reason) x
        FROM field.tech_time_off o JOIN field.technicians t ON t.id = o.technician_id
        WHERE o.tenant_id = p_tenant AND o.ends_on >= today
        UNION ALL
        SELECT jsonb_build_object('id', lr.id, 'source', 'hr', 'technician_id', t.id, 'technician', t.display_name,
          'starts_on', lr.start_date, 'ends_on', lr.end_date, 'reason', 'Leave (from HR)')
        FROM hr.leave_requests lr JOIN hr.employees e ON e.id = lr.employee_id AND e.tenant_id = p_tenant
          JOIN field.technicians t ON t.user_id = e.user_id AND t.tenant_id = p_tenant
        WHERE lr.tenant_id = p_tenant AND lr.status = 'approved' AND lr.end_date >= today
        LIMIT 500) q), '[]'),
    'on_call', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', c.id, 'technician_id', c.technician_id, 'technician', t.display_name,
        'starts_at', to_char(c.starts_at AT TIME ZONE zone, 'YYYY-MM-DD"T"HH24:MI'),
        'ends_at', to_char(c.ends_at AT TIME ZONE zone, 'YYYY-MM-DD"T"HH24:MI'),
        'now', c.starts_at <= now() AND c.ends_at > now(), 'note', c.note) ORDER BY c.starts_at)
      FROM field.on_call c JOIN field.technicians t ON t.id = c.technician_id
      WHERE c.tenant_id = p_tenant AND c.ends_at > now() - interval '1 day'), '[]'));
END $function$;

-- Who is on call at a moment (for out-of-hours jobs)
CREATE OR REPLACE FUNCTION field.on_call_now(p_tenant uuid, p_at timestamptz DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('technician_id', t.id, 'name', t.display_name, 'phone', t.phone, 'until', c.ends_at, 'note', c.note)
      ORDER BY c.starts_at)
    FROM field.on_call c JOIN field.technicians t ON t.id = c.technician_id
    WHERE c.tenant_id = p_tenant AND c.starts_at <= coalesce(p_at, now()) AND c.ends_at > coalesce(p_at, now())), '[]');
END $function$;

-- ============================================================ Plan my day
-- Same auto-scheduler as before, plus: each day's shift hours (field.shift_of) instead of the single work_start/work_end,
-- and technicians without the job's valid certificates are skipped (the booking guard would refuse them anyway).
CREATE OR REPLACE FUNCTION field.dispatch_propose(p_tenant uuid, p_date date, p_settings jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  zone text := field.zone(p_tenant);
  cfg jsonb := field.dispatch_get_settings(p_tenant) || coalesce(p_settings, '{}');
  w_sla numeric := mfg.num(cfg->>'weight_sla', 'the SLA weight', 0, 1000, 10);
  w_km numeric := mfg.num(cfg->>'weight_km', 'the distance weight', 0, 1000, 1);
  w_ot numeric := mfg.num(cfg->>'weight_overtime', 'the overtime weight', 0, 1000, 2);
  w_bal numeric := mfg.num(cfg->>'weight_balance', 'the workload weight', 0, 1000, 5);
  v_speed numeric := mfg.num(cfg->>'average_speed_kmh', 'the average speed', 5, 150, 40);
  v_buffer int := mfg.num(cfg->>'buffer_minutes', 'the buffer between jobs', 0, 120, 10)::int;
  v_max_ot int := mfg.num(cfg->>'max_overtime_minutes', 'the overtime allowed', 0, 240, 0)::int;
  v_unknown int := mfg.num(cfg->>'unknown_travel_minutes', 'the travel time when an address has no map position', 0, 240, 20)::int;
  day_start timestamptz := p_date::timestamp AT TIME ZONE zone;
  day_end timestamptz := (p_date + 1)::timestamp AT TIME ZONE zone;
  now_q timestamptz := to_timestamp(ceil(extract(epoch FROM now()) / 900) * 900);
  state jsonb := '{}';
  st jsonb;
  j record;
  t record;
  v_km numeric;
  v_travel int;
  v_from timestamptz;
  v_to timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_ot int;
  v_late int;
  v_cost numeric;
  best jsonb;
  best_cost numeric;
  skilled int;
  certified int;
  assignments jsonb := '[]';
  unassigned jsonb := '[]';
  tot_km numeric := 0;
  tot_cost numeric := 0;
  v_id uuid;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('field.dispatch_propose', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM field.require_editor(p_tenant);
  IF p_date IS NULL THEN RAISE EXCEPTION 'Choose a day'; END IF;
  IF p_date < (now() AT TIME ZONE zone)::date THEN RAISE EXCEPTION 'Choose today or a later day'; END IF;
  IF p_date > (now() AT TIME ZONE zone)::date + 60 THEN RAISE EXCEPTION 'Plan up to 60 days ahead'; END IF;

  -- Each technician's day: hours (weekly shift if set), where they start from and how much is already booked
  FOR t IN
    SELECT tc.id, tc.display_name, tc.skills, tc.home_lat, tc.home_lng,
      CASE WHEN sh.has_hours THEN sh.starts ELSE tc.work_start END AS work_start,
      CASE WHEN sh.has_hours THEN sh.ends ELSE tc.work_end END AS work_end,
      CASE WHEN sh.has_hours THEN sh.starts IS NOT NULL ELSE (extract(isodow FROM p_date)::smallint = ANY (tc.work_days)) END AS works,
      field.away_reason(p_tenant, tc.id, p_date) AS away,
      (SELECT coalesce(sum(extract(epoch FROM j2.scheduled_end - j2.scheduled_start) / 60), 0) FROM field.jobs j2
        WHERE j2.tenant_id = p_tenant AND j2.technician_id = tc.id AND j2.status IN ('scheduled','travelling','on_site')
          AND j2.scheduled_start >= day_start AND j2.scheduled_start < day_end) AS booked,
      (SELECT j3.site_lat FROM field.jobs j3 WHERE j3.tenant_id = p_tenant AND j3.technician_id = tc.id
          AND j3.status IN ('scheduled','travelling','on_site') AND j3.scheduled_start >= day_start AND j3.scheduled_start < day_end
          AND j3.site_lat IS NOT NULL ORDER BY j3.scheduled_end DESC LIMIT 1) AS last_lat,
      (SELECT j3.site_lng FROM field.jobs j3 WHERE j3.tenant_id = p_tenant AND j3.technician_id = tc.id
          AND j3.status IN ('scheduled','travelling','on_site') AND j3.scheduled_start >= day_start AND j3.scheduled_start < day_end
          AND j3.site_lat IS NOT NULL ORDER BY j3.scheduled_end DESC LIMIT 1) AS last_lng
    FROM field.technicians tc CROSS JOIN LATERAL field.shift_of(tc.id, p_date) sh
    WHERE tc.tenant_id = p_tenant AND tc.active
  LOOP
    state := state || jsonb_build_object(t.id::text, jsonb_build_object(
      'name', t.display_name, 'skills', to_jsonb(coalesce(t.skills, '{}')),
      'lat', coalesce(t.last_lat, t.home_lat), 'lng', coalesce(t.last_lng, t.home_lng),
      'ws', (p_date + coalesce(t.work_start, time '00:00')) AT TIME ZONE zone,
      'we', (p_date + coalesce(t.work_end, time '00:00')) AT TIME ZONE zone,
      'ok', coalesce(t.works, false) AND t.away IS NULL, 'load', t.booked, 'jobs', 0, 'taken', '[]'::jsonb));
  END LOOP;

  IF state = '{}' THEN RAISE EXCEPTION 'Add a technician first'; END IF;

  -- Waiting jobs, most urgent first: priority, then SLA state, then the earliest target
  FOR j IN
    SELECT jb.*, field.sla_state(jb) AS sla
    FROM field.jobs jb
    WHERE jb.tenant_id = p_tenant AND jb.status = 'new' AND jb.technician_id IS NULL
      AND (jb.window_start IS NULL OR (jb.window_start < day_end AND jb.window_end > day_start))
    ORDER BY field.fd_priority_rank(jb.priority) DESC,
      CASE field.sla_state(jb) WHEN 'breached' THEN 0 WHEN 'at_risk' THEN 1 ELSE 2 END,
      least(jb.response_due, jb.resolve_due) NULLS LAST, jb.created_at
    LIMIT 300
  LOOP
    best := NULL; best_cost := NULL; skilled := 0; certified := 0;
    FOR t IN SELECT key AS tech_id, value AS s FROM jsonb_each(state) LOOP
      st := t.s;
      IF NOT (coalesce(j.required_skills, '{}') <@ ARRAY(SELECT jsonb_array_elements_text(st->'skills'))) THEN CONTINUE; END IF;
      skilled := skilled + 1;
      IF cardinality(field.cert_gaps(t.tech_id::uuid, j.required_certs, p_date)) > 0 THEN CONTINUE; END IF;
      certified := certified + 1;
      IF NOT (st->>'ok')::boolean THEN CONTINUE; END IF;
      v_km := field.km((st->>'lat')::numeric, (st->>'lng')::numeric, j.site_lat, j.site_lng);
      v_travel := CASE WHEN v_km IS NULL THEN v_unknown ELSE ceil(v_km / v_speed * 60)::int END + v_buffer;
      v_from := greatest((st->>'ws')::timestamptz, now_q, coalesce(j.window_start, day_start));
      v_to := least((st->>'we')::timestamptz + v_max_ot * interval '1 minute', coalesce(j.window_end, day_end), day_end);
      v_start := field.fd_slot(p_tenant, t.tech_id::uuid, v_from, v_to, j.estimated_minutes, v_travel, st->'taken');
      IF v_start IS NULL THEN CONTINUE; END IF;
      v_end := v_start + j.estimated_minutes * interval '1 minute';
      v_ot := greatest(0, ceil(extract(epoch FROM v_end - (st->>'we')::timestamptz) / 60))::int;
      v_late := CASE WHEN j.response_due IS NOT NULL AND v_start > j.response_due
        THEN ceil(extract(epoch FROM v_start - j.response_due) / 60)::int ELSE 0 END;
      v_cost := round(
        w_km * coalesce(v_km, v_unknown * v_speed / 60.0)
        + w_ot * v_ot
        + w_bal * ((st->>'load')::numeric + j.estimated_minutes) / 60.0
        + w_sla * (field.fd_priority_rank(j.priority) * extract(epoch FROM v_start - day_start) / 3600.0 + v_late / 10.0), 2);
      IF best_cost IS NULL OR v_cost < best_cost THEN
        best_cost := v_cost;
        best := jsonb_build_object('technician_id', t.tech_id, 'technician', st->>'name',
          'start', v_start, 'end', v_end, 'time', to_char(v_start AT TIME ZONE zone, 'HH24:MI'),
          'end_time', to_char(v_end AT TIME ZONE zone, 'HH24:MI'),
          'km', v_km, 'travel_minutes', v_travel, 'overtime_minutes', v_ot, 'late_minutes', v_late, 'cost', v_cost);
      END IF;
    END LOOP;

    IF best IS NULL THEN
      unassigned := unassigned || jsonb_build_object('job_id', j.id, 'number', field.label(j.number), 'title', j.title,
        'customer_name', j.customer_name, 'priority', j.priority, 'sla', j.sla,
        'reason', CASE WHEN skilled = 0 THEN 'Nobody has all the skills: ' || coalesce(array_to_string(j.required_skills, ', '), '')
          WHEN certified = 0 THEN 'Nobody with the skills holds a valid ' || array_to_string(j.required_certs, ', ')
          WHEN j.window_start IS NOT NULL THEN 'No free time inside the customer''s window'
          ELSE 'No technician has enough free time on shift that day' END);
      CONTINUE;
    END IF;

    assignments := assignments || (best || jsonb_build_object('job_id', j.id, 'number', field.label(j.number), 'title', j.title,
      'customer_name', j.customer_name, 'site_address', j.site_address, 'priority', j.priority, 'sla', j.sla,
      'minutes', j.estimated_minutes, 'response_due', j.response_due));
    tot_km := tot_km + coalesce((best->>'km')::numeric, 0);
    tot_cost := tot_cost + best_cost;
    st := state->(best->>'technician_id');
    st := st || jsonb_build_object(
      'lat', coalesce(j.site_lat, (st->>'lat')::numeric), 'lng', coalesce(j.site_lng, (st->>'lng')::numeric),
      'load', (st->>'load')::numeric + j.estimated_minutes, 'jobs', (st->>'jobs')::int + 1,
      'taken', (st->'taken') || jsonb_build_array(jsonb_build_object(
        's', (best->>'start')::timestamptz - (best->>'travel_minutes')::int * interval '1 minute', 'e', best->>'end')));
    state := state || jsonb_build_object(best->>'technician_id', st);
  END LOOP;

  INSERT INTO field.dispatch_proposals (tenant_id, plan_date, settings, assignments, unassigned, total_km, total_cost, created_by)
  VALUES (p_tenant, p_date, cfg, assignments, unassigned, round(tot_km, 1), round(tot_cost, 2), auth.uid())
  RETURNING id INTO v_id;

  -- Older open proposals for the same day are replaced by this one
  UPDATE field.dispatch_proposals SET status = 'discarded', decided_by = auth.uid(), decided_at = now()
  WHERE tenant_id = p_tenant AND plan_date = p_date AND status = 'proposed' AND id <> v_id;

  RETURN field.dispatch_proposal(p_tenant, v_id);
END $function$;

-- ============================================================ grants
DO $grants$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'field.tech_available(uuid, uuid, timestamptz, timestamptz)', 'field.save_tech_hours(uuid, uuid, jsonb)',
    'field.save_time_off(uuid, uuid, jsonb)', 'field.delete_time_off(uuid, uuid)', 'field.save_on_call(uuid, uuid, jsonb)',
    'field.delete_on_call(uuid, uuid)', 'field.list_shifts(uuid)', 'field.on_call_now(uuid, timestamptz)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  REVOKE ALL ON FUNCTION field.shift_of(uuid, date) FROM PUBLIC, anon;
END $grants$;

COMMIT;
