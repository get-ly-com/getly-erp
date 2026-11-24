-- 842: Team calendar in HR (/saas/hr/calendar). Round 5 item 827, built as 842.
-- One calendar that reads what HR already keeps. Nothing is copied; every item is read live from its own table:
--   leave          approved hr.leave_requests (with hr.leave_types)
--   holiday        hr.holidays (the same public holidays payroll and overtime use)
--   birthday       day and month from hr.calendar_profiles (new, below). No year is stored, so no age is shown.
--   anniversary    hr.employees.start_date
--   shift          hr.rota_shifts
--   booking        hr.space_bookings (rooms and desks)
--   visitor        hr.visitors
--   training       learning.assignments still open with a due date
--   overtime       approved or paid hr.overtime_requests
--   event          hr.company_events (new, below): meetings, deadlines, closures, socials and training days
-- Who sees what (the same rules as each source's own page):
--   Leave: everyone sees who is off, as "Off". Only HR (owners, admins, anyone Access lets manage HR) and the person
--   themselves see the leave type, because sick leave is private. The reason is never shown here.
--   Birthdays: day and month only. Each person can hide their birthday and their work anniversary.
--   Shifts: HR sees every shift, line managers their reports' shifts, everyone else their own published shifts.
--   Bookings: your own; HR sees all. Visitors: the ones you host or added; reception and HR see all.
--   Training and overtime: your own, your reports' if you are a line manager, everyone's for HR.
--   Company events: events for everyone, plus events for your own department. HR sees all and manages them.
-- Coverage: a warning when more than N% of a department is off on a working day (rest days from the overtime settings
-- and public holidays are skipped). N is hr.settings.calendar_coverage_pct, 30 by default. HR sees every department,
-- line managers the departments their reports are in.
-- Calendar feed: each person with an employee record can make a private subscribe link (.ics) for Google, Outlook or
-- Apple calendars. Calendar apps cannot sign in, so the link itself is the key: 32 random bytes, of which only a
-- SHA-256 hash is stored. The feed shows the same items with the same privacy rules (owners and admins get the HR
-- view, everyone else the member view, which never shows anyone else's leave type). It stops working at once when the
-- person makes a new link, stops it, leaves the company or is removed from the workspace, or when Access blocks HR.
-- Why a second table: there is no birthday field anywhere, and hr.employees can be read by every member, so a
-- birthday or opt-out stored there would leak. hr.calendar_profiles has no grants at all; only these functions read it.

-- ============================================================ tables
ALTER TABLE hr.settings ADD COLUMN IF NOT EXISTS calendar_coverage_pct int NOT NULL DEFAULT 30
  CHECK (calendar_coverage_pct BETWEEN 1 AND 100);

CREATE TABLE IF NOT EXISTS hr.company_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (btrim(title) <> '' AND length(title) <= 200),
  category text NOT NULL DEFAULT 'event' CHECK (category IN ('event', 'deadline', 'closure', 'social', 'training')),
  starts_on date NOT NULL,
  ends_on date NOT NULL,
  all_day boolean NOT NULL DEFAULT true,
  start_time time,
  end_time time,
  location text CHECK (length(location) <= 200),
  audience text NOT NULL DEFAULT 'everyone' CHECK (audience IN ('everyone', 'department')),
  -- A department-only event goes with its department, so it never turns into an event for everyone
  department_id uuid REFERENCES hr.departments(id) ON DELETE CASCADE,
  details text CHECK (length(details) <= 2000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on - starts_on <= 366),
  CHECK (all_day = (start_time IS NULL) AND (start_time IS NULL) = (end_time IS NULL)),
  CHECK (all_day OR ends_on > starts_on OR end_time > start_time),
  CHECK ((audience = 'department') = (department_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS company_events_tenant_idx ON hr.company_events (tenant_id, starts_on, ends_on);
CREATE INDEX IF NOT EXISTS company_events_department_idx ON hr.company_events (department_id) WHERE department_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS hr.calendar_profiles (
  employee_id uuid PRIMARY KEY REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  birth_day smallint CHECK (birth_day BETWEEN 1 AND 31),
  birth_month smallint CHECK (birth_month BETWEEN 1 AND 12),
  hide_birthday boolean NOT NULL DEFAULT false,
  hide_anniversary boolean NOT NULL DEFAULT false,
  feed_hash text UNIQUE CHECK (feed_hash IS NULL OR feed_hash ~ '^[0-9a-f]{64}$'),
  feed_created_at timestamptz,
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((birth_day IS NULL) = (birth_month IS NULL)),
  CHECK (birth_day IS NULL OR birth_day <= CASE WHEN birth_month = 2 THEN 29 WHEN birth_month IN (4, 6, 9, 11) THEN 30 ELSE 31 END)
);
CREATE INDEX IF NOT EXISTS calendar_profiles_tenant_idx ON hr.calendar_profiles (tenant_id);

ALTER TABLE hr.company_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.calendar_profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.company_events, hr.calendar_profiles FROM anon, authenticated;

-- ============================================================ helpers
-- One person's employee record and department
CREATE OR REPLACE FUNCTION hr.calendar_me(p_tenant uuid, p_user uuid)
RETURNS hr.employees LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.* FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = p_user ORDER BY e.end_date NULLS FIRST LIMIT 1;
$$;

-- Every item between p_from and p_to that p_user may see. p_role is 'hr', 'lead' or 'staff' (hr.overtime_role on the
-- page; worked out from the membership for the feed). p_visitors_all is true for reception and HR.
CREATE OR REPLACE FUNCTION hr.calendar_build(p_tenant uuid, p_user uuid, p_role text, p_visitors_all boolean, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE me hr.employees := hr.calendar_me(p_tenant, p_user); v_scope uuid[]; v_out jsonb;
BEGIN
  SELECT coalesce(array_agg(e.id), '{}') INTO v_scope FROM hr.employees e WHERE e.tenant_id = p_tenant
    AND (p_role = 'hr' OR e.user_id = p_user OR (p_role = 'lead' AND me.id IS NOT NULL AND e.manager_id = me.id));

  WITH emp AS (
    SELECT e.id, e.user_id, e.department_id, e.start_date, e.end_date,
      btrim(e.first_name || ' ' || coalesce(e.last_name, '')) AS name
    FROM hr.employees e WHERE e.tenant_id = p_tenant
  ), items AS (
    SELECT jsonb_build_object('source', 'leave', 'id', l.id, 'employee_id', l.employee_id, 'person', e.name,
        'department_id', e.department_id, 'start', l.start_date, 'end', l.end_date, 'all_day', true, 'half_day', l.half_day,
        'title', CASE WHEN p_role = 'hr' OR e.user_id = p_user THEN coalesce(t.name, 'Leave') ELSE 'Off' END,
        'leave_type', CASE WHEN p_role = 'hr' OR e.user_id = p_user THEN t.name END,
        'is_mine', e.user_id IS NOT DISTINCT FROM p_user) AS j, l.start_date AS d
      FROM hr.leave_requests l JOIN emp e ON e.id = l.employee_id
      LEFT JOIN hr.leave_types t ON t.id = l.leave_type_id
      WHERE l.tenant_id = p_tenant AND l.status = 'approved' AND l.start_date <= p_to AND l.end_date >= p_from
    UNION ALL
    SELECT jsonb_build_object('source', 'holiday', 'id', h.id, 'title', h.name, 'start', h.holiday_date, 'end', h.holiday_date,
        'all_day', true), h.holiday_date
      FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT jsonb_build_object('source', 'birthday', 'id', e.id::text || '-' || y, 'employee_id', e.id, 'person', e.name,
        'department_id', e.department_id, 'title', e.name || '’s birthday', 'start', b.d, 'end', b.d, 'all_day', true,
        'is_mine', e.user_id IS NOT DISTINCT FROM p_user), b.d
      FROM hr.calendar_profiles cp JOIN emp e ON e.id = cp.employee_id
      CROSS JOIN LATERAL generate_series(extract(year FROM p_from)::int, extract(year FROM p_to)::int) y
      CROSS JOIN LATERAL (SELECT make_date(y, cp.birth_month, least(cp.birth_day,
        extract(day FROM (make_date(y, cp.birth_month, 1) + interval '1 month - 1 day'))::int)) AS d) b
      WHERE cp.tenant_id = p_tenant AND cp.birth_month IS NOT NULL AND NOT cp.hide_birthday
        AND (e.end_date IS NULL OR e.end_date >= b.d) AND b.d BETWEEN p_from AND p_to
    UNION ALL
    SELECT jsonb_build_object('source', 'anniversary', 'id', e.id::text || '-' || y, 'employee_id', e.id, 'person', e.name,
        'department_id', e.department_id, 'years', a.n,
        'title', e.name || ': ' || a.n || CASE WHEN a.n = 1 THEN ' year' ELSE ' years' END || ' with the company',
        'start', a.d, 'end', a.d, 'all_day', true, 'is_mine', e.user_id IS NOT DISTINCT FROM p_user), a.d
      FROM emp e LEFT JOIN hr.calendar_profiles cp ON cp.employee_id = e.id
      CROSS JOIN LATERAL generate_series(greatest(extract(year FROM p_from)::int, extract(year FROM e.start_date)::int + 1),
        extract(year FROM p_to)::int) y
      CROSS JOIN LATERAL (SELECT (e.start_date + make_interval(years => y - extract(year FROM e.start_date)::int))::date AS d,
        y - extract(year FROM e.start_date)::int AS n) a
      WHERE e.start_date IS NOT NULL AND NOT coalesce(cp.hide_anniversary, false)
        AND (e.end_date IS NULL OR e.end_date >= a.d) AND a.d BETWEEN p_from AND p_to
    UNION ALL
    SELECT jsonb_build_object('source', 'shift', 'id', s.id, 'employee_id', s.employee_id, 'person', e.name,
        'department_id', e.department_id, 'title', 'Shift' || coalesce(': ' || nullif(s.role, ''), ''),
        'start', s.shift_date, 'end', CASE WHEN s.end_time <= s.start_time THEN s.shift_date + 1 ELSE s.shift_date END,
        'all_day', false, 'start_time', to_char(s.start_time, 'HH24:MI'), 'end_time', to_char(s.end_time, 'HH24:MI'),
        'location', s.location, 'draft', NOT s.published, 'is_mine', e.user_id IS NOT DISTINCT FROM p_user), s.shift_date
      FROM hr.rota_shifts s JOIN emp e ON e.id = s.employee_id
      WHERE s.tenant_id = p_tenant AND s.shift_date BETWEEN p_from AND p_to AND s.employee_id = ANY (v_scope)
        AND (s.published OR p_role IN ('hr', 'lead'))
    UNION ALL
    SELECT jsonb_build_object('source', 'booking', 'id', b.id, 'employee_id', be.id, 'person', hr.member_name(b.user_id),
        'department_id', be.department_id, 'title', sp.name || coalesce(': ' || nullif(btrim(b.title), ''), ''),
        'start', b.booking_date, 'end', b.booking_date, 'all_day', b.all_day,
        'start_time', CASE WHEN NOT b.all_day THEN to_char(b.start_time, 'HH24:MI') END,
        'end_time', CASE WHEN NOT b.all_day THEN to_char(b.end_time, 'HH24:MI') END,
        'location', nullif(concat_ws(', ', sp.location, sp.floor), ''), 'is_mine', b.user_id IS NOT DISTINCT FROM p_user), b.booking_date
      FROM hr.space_bookings b JOIN hr.spaces sp ON sp.id = b.space_id
      LEFT JOIN LATERAL (SELECT x.id, x.department_id FROM emp x WHERE x.user_id = b.user_id ORDER BY x.end_date NULLS FIRST LIMIT 1) be ON true
      WHERE b.tenant_id = p_tenant AND b.status IN ('booked', 'checked_in') AND b.booking_date BETWEEN p_from AND p_to
        AND (p_role = 'hr' OR b.user_id = p_user)
    UNION ALL
    SELECT jsonb_build_object('source', 'visitor', 'id', v.id, 'employee_id', v.host_employee_id,
        'person', coalesce(e.name, hr.member_name(v.host_user_id)), 'department_id', e.department_id,
        'title', 'Visitor: ' || v.visitor_name || coalesce(' (' || nullif(btrim(v.company), '') || ')', ''),
        'start', coalesce(v.expected_date, v.arrived_at::date), 'end', coalesce(v.expected_date, v.arrived_at::date),
        'all_day', v.expected_time IS NULL, 'start_time', to_char(v.expected_time, 'HH24:MI'), 'detail', v.purpose,
        'status', v.status, 'is_mine', v.host_user_id IS NOT DISTINCT FROM p_user OR v.created_by IS NOT DISTINCT FROM p_user),
        coalesce(v.expected_date, v.arrived_at::date)
      FROM hr.visitors v LEFT JOIN emp e ON e.id = v.host_employee_id
      WHERE v.tenant_id = p_tenant AND v.status <> 'cancelled' AND coalesce(v.expected_date, v.arrived_at::date) BETWEEN p_from AND p_to
        AND (p_visitors_all OR v.host_user_id = p_user OR v.created_by = p_user OR (me.id IS NOT NULL AND v.host_employee_id = me.id))
    UNION ALL
    SELECT jsonb_build_object('source', 'training', 'id', a.id, 'employee_id', a.employee_id, 'person', e.name,
        'department_id', e.department_id, 'title', 'Training due: ' || c.title, 'start', a.due_date, 'end', a.due_date,
        'all_day', true, 'overdue', a.due_date < current_date, 'is_mine', e.user_id IS NOT DISTINCT FROM p_user), a.due_date
      FROM learning.assignments a JOIN learning.courses c ON c.id = a.course_id JOIN emp e ON e.id = a.employee_id
      WHERE a.tenant_id = p_tenant AND a.status = 'assigned' AND a.due_date BETWEEN p_from AND p_to AND a.employee_id = ANY (v_scope)
    UNION ALL
    SELECT jsonb_build_object('source', 'overtime', 'id', o.id, 'employee_id', o.employee_id, 'person', e.name,
        'department_id', e.department_id, 'title', 'Overtime ' || trim_scale(o.hours) || ' h', 'start', o.work_date,
        'end', CASE WHEN o.end_time IS NOT NULL AND o.end_time <= o.start_time THEN o.work_date + 1 ELSE o.work_date END,
        'all_day', o.start_time IS NULL, 'start_time', to_char(o.start_time, 'HH24:MI'), 'end_time', to_char(o.end_time, 'HH24:MI'),
        'status', o.status, 'is_mine', e.user_id IS NOT DISTINCT FROM p_user), o.work_date
      FROM hr.overtime_requests o JOIN emp e ON e.id = o.employee_id
      WHERE o.tenant_id = p_tenant AND o.status IN ('approved', 'paid') AND o.work_date BETWEEN p_from AND p_to
        AND o.employee_id = ANY (v_scope)
    UNION ALL
    SELECT jsonb_build_object('source', 'event', 'id', ev.id, 'title', ev.title, 'category', ev.category,
        'start', ev.starts_on, 'end', ev.ends_on, 'all_day', ev.all_day, 'start_time', to_char(ev.start_time, 'HH24:MI'),
        'end_time', to_char(ev.end_time, 'HH24:MI'), 'location', ev.location, 'detail', ev.details, 'audience', ev.audience,
        'department_id', ev.department_id, 'department', d.name), ev.starts_on
      FROM hr.company_events ev LEFT JOIN hr.departments d ON d.id = ev.department_id
      WHERE ev.tenant_id = p_tenant AND ev.starts_on <= p_to AND ev.ends_on >= p_from
        AND (p_role = 'hr' OR ev.audience = 'everyone' OR ev.department_id = me.department_id)
  )
  SELECT coalesce(jsonb_agg(x.j ORDER BY x.d), '[]'::jsonb) INTO v_out FROM (SELECT * FROM items ORDER BY d LIMIT 5000) x;
  RETURN v_out;
END $$;

-- Approved leave overlapping a period, for "who's off". The type only for HR and the person.
CREATE OR REPLACE FUNCTION hr.calendar_off(p_tenant uuid, p_role text, p_from date, p_to date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'employee_id', e.id,
      'person', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'department_id', e.department_id,
      'start', l.start_date, 'end', l.end_date, 'half_day', l.half_day, 'is_mine', e.user_id IS NOT DISTINCT FROM auth.uid(),
      'leave_type', CASE WHEN p_role = 'hr' OR e.user_id = auth.uid() THEN t.name END)
    ORDER BY l.start_date, e.first_name, e.last_name), '[]'::jsonb)
  FROM hr.leave_requests l JOIN hr.employees e ON e.id = l.employee_id LEFT JOIN hr.leave_types t ON t.id = l.leave_type_id
  WHERE l.tenant_id = p_tenant AND l.status = 'approved' AND l.start_date <= p_to AND l.end_date >= p_from;
$$;

-- Working days in the period where more than p_pct% of a department is off. p_depts NULL means every department.
CREATE OR REPLACE FUNCTION hr.calendar_coverage(p_tenant uuid, p_from date, p_to date, p_pct int, p_depts uuid[])
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH days AS (
    SELECT d::date AS d FROM generate_series(p_from, p_to, interval '1 day') d
    WHERE NOT (extract(isodow FROM d)::int = ANY ((hr.overtime_cfg(p_tenant)).rest_days))
      AND NOT EXISTS (SELECT 1 FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date = d::date)
  ), cnt AS (
    SELECT e.department_id, dy.d, count(*) AS heads,
      array_agg(btrim(e.first_name || ' ' || coalesce(e.last_name, '')) ORDER BY e.first_name)
        FILTER (WHERE EXISTS (SELECT 1 FROM hr.leave_requests l WHERE l.employee_id = e.id AND l.status = 'approved'
          AND dy.d BETWEEN l.start_date AND l.end_date)) AS off
    FROM days dy JOIN hr.employees e ON e.tenant_id = p_tenant AND e.department_id IS NOT NULL
      AND (e.start_date IS NULL OR e.start_date <= dy.d) AND (e.end_date IS NULL OR e.end_date >= dy.d)
    WHERE p_depts IS NULL OR e.department_id = ANY (p_depts)
    GROUP BY e.department_id, dy.d
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('date', c.d, 'department_id', c.department_id, 'department', dp.name,
      'off', cardinality(c.off), 'headcount', c.heads, 'pct', round(cardinality(c.off) * 100.0 / c.heads), 'people', to_jsonb(c.off))
    ORDER BY c.d, dp.name), '[]'::jsonb)
  FROM cnt c JOIN hr.departments dp ON dp.id = c.department_id
  WHERE c.off IS NOT NULL AND cardinality(c.off) * 100.0 / c.heads > p_pct;
$$;

-- ============================================================ the page
CREATE OR REPLACE FUNCTION hr.calendar_overview(p_tenant uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); v_today date := current_date;
  v_ws date := date_trunc('week', current_date)::date; me hr.employees := hr.calendar_me(p_tenant, auth.uid());
  v_from date; v_to date; v_pct int; v_depts uuid[]; prof hr.calendar_profiles;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see the team calendar');
  v_from := coalesce(p_from, date_trunc('month', v_today)::date);
  v_to := coalesce(p_to, (date_trunc('month', v_today) + interval '1 month - 1 day')::date);
  IF v_to < v_from THEN RAISE EXCEPTION 'The end date must be on or after the start date'; END IF;
  IF v_to - v_from > 400 THEN RAISE EXCEPTION 'Show at most 400 days at a time'; END IF;
  v_pct := coalesce((SELECT s.calendar_coverage_pct FROM hr.settings s WHERE s.tenant_id = p_tenant), 30);
  IF v_role = 'lead' THEN
    SELECT array_agg(DISTINCT e.department_id) INTO v_depts FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND e.department_id IS NOT NULL AND (e.manager_id = me.id OR e.id = me.id);
  END IF;
  IF me.id IS NOT NULL THEN SELECT * INTO prof FROM hr.calendar_profiles WHERE employee_id = me.id; END IF;

  RETURN jsonb_build_object(
    'role', v_role, 'today', v_today, 'week_start', v_ws, 'week_end', v_ws + 6, 'from', v_from, 'to', v_to,
    'me', me.id, 'my_department', me.department_id, 'can_manage', v_role = 'hr',
    'settings', jsonb_build_object('coverage_pct', v_pct, 'rest_days', to_jsonb((hr.overtime_cfg(p_tenant)).rest_days)),
    'items', hr.calendar_build(p_tenant, auth.uid(), v_role, hr.visitors_role(p_tenant) IN ('manager', 'reception'), v_from, v_to),
    'off_today', hr.calendar_off(p_tenant, v_role, v_today, v_today),
    'off_week', hr.calendar_off(p_tenant, v_role, v_ws, v_ws + 6),
    'coverage', CASE WHEN v_role = 'hr' THEN hr.calendar_coverage(p_tenant, v_from, v_to, v_pct, NULL)
      WHEN v_role = 'lead' AND v_depts IS NOT NULL THEN hr.calendar_coverage(p_tenant, v_from, v_to, v_pct, v_depts)
      ELSE '[]'::jsonb END,
    'departments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
        'headcount', (SELECT count(*) FROM hr.employees e WHERE e.department_id = d.id AND (e.end_date IS NULL OR e.end_date >= v_today)))
        ORDER BY d.name) FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'department_id', e.department_id, 'is_me', e.user_id IS NOT DISTINCT FROM auth.uid()) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_from)), '[]'::jsonb),
    'profile', CASE WHEN me.id IS NULL THEN NULL ELSE jsonb_build_object('employee_id', me.id, 'birth_day', prof.birth_day,
      'birth_month', prof.birth_month, 'hide_birthday', coalesce(prof.hide_birthday, false),
      'hide_anniversary', coalesce(prof.hide_anniversary, false), 'start_date', me.start_date,
      'has_feed', prof.feed_hash IS NOT NULL, 'feed_created_at', prof.feed_created_at) END,
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND (v_role = 'hr' OR m.user_id = auth.uid())), '[]'::jsonb)
  );
END $$;

-- ============================================================ company events
-- Add or change an event. Returns the id.
CREATE OR REPLACE FUNCTION hr.calendar_event_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_cat text := coalesce(nullif(p_data->>'category', ''), 'event');
  v_start date := nullif(p_data->>'starts_on', '')::date;
  v_end date := coalesce(nullif(p_data->>'ends_on', '')::date, nullif(p_data->>'starts_on', '')::date);
  v_all boolean := coalesce((p_data->>'all_day')::boolean, true);
  v_st time := nullif(p_data->>'start_time', '')::time;
  v_et time := nullif(p_data->>'end_time', '')::time;
  v_aud text := coalesce(nullif(p_data->>'audience', ''), 'everyone');
  v_dept uuid := nullif(p_data->>'department_id', '')::uuid;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can add company events');
  IF v_title = '' THEN RAISE EXCEPTION 'Give the event a title'; END IF;
  IF length(v_title) > 200 THEN RAISE EXCEPTION 'Keep the title under 200 characters'; END IF;
  IF v_cat NOT IN ('event', 'deadline', 'closure', 'social', 'training') THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Choose a date'; END IF;
  IF v_end < v_start THEN RAISE EXCEPTION 'The end date must be on or after the start date'; END IF;
  IF v_end - v_start > 366 THEN RAISE EXCEPTION 'An event can last at most a year'; END IF;
  IF v_all THEN v_st := NULL; v_et := NULL;
  ELSE
    IF v_st IS NULL OR v_et IS NULL THEN RAISE EXCEPTION 'Give a start and end time, or make it all day'; END IF;
    IF v_end = v_start AND v_et <= v_st THEN RAISE EXCEPTION 'The end time must be after the start time'; END IF;
  END IF;
  IF v_aud NOT IN ('everyone', 'department') THEN RAISE EXCEPTION 'Choose who the event is for'; END IF;
  IF v_aud = 'everyone' THEN v_dept := NULL;
  ELSIF v_dept IS NULL OR NOT EXISTS (SELECT 1 FROM hr.departments d WHERE d.id = v_dept AND d.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the department';
  END IF;
  IF length(p_data->>'location') > 200 THEN RAISE EXCEPTION 'Keep the location under 200 characters'; END IF;
  IF length(p_data->>'details') > 2000 THEN RAISE EXCEPTION 'Keep the details under 2000 characters'; END IF;

  IF v_id IS NULL THEN
    INSERT INTO hr.company_events (tenant_id, title, category, starts_on, ends_on, all_day, start_time, end_time, location,
        audience, department_id, details, created_by, updated_by)
      VALUES (p_tenant, v_title, v_cat, v_start, v_end, v_all, v_st, v_et, nullif(btrim(p_data->>'location'), ''),
        v_aud, v_dept, nullif(btrim(p_data->>'details'), ''), auth.uid(), auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.company_events SET title = v_title, category = v_cat, starts_on = v_start, ends_on = v_end, all_day = v_all,
        start_time = v_st, end_time = v_et, location = nullif(btrim(p_data->>'location'), ''), audience = v_aud,
        department_id = v_dept, details = nullif(btrim(p_data->>'details'), ''), updated_by = auth.uid(), updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That event was not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION hr.calendar_event_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can delete company events');
  DELETE FROM hr.company_events WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That event was not found'; END IF;
  RETURN true;
END $$;

-- ============================================================ settings and my calendar details
CREATE OR REPLACE FUNCTION hr.calendar_settings_save(p_tenant uuid, p_data jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_pct int := nullif(p_data->>'coverage_pct', '')::numeric::int;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change the calendar settings');
  IF v_pct IS NULL OR v_pct < 1 OR v_pct > 100 THEN RAISE EXCEPTION 'The coverage warning must be between 1 and 100 percent'; END IF;
  INSERT INTO hr.settings (tenant_id, calendar_coverage_pct, updated_at) VALUES (p_tenant, v_pct, now())
    ON CONFLICT (tenant_id) DO UPDATE SET calendar_coverage_pct = EXCLUDED.calendar_coverage_pct, updated_at = now();
  RETURN true;
END $$;

-- Your birthday (day and month) and whether to show it and your work anniversary. HR can set them for anyone.
CREATE OR REPLACE FUNCTION hr.calendar_profile_save(p_tenant uuid, p_data jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); me hr.employees := hr.calendar_me(p_tenant, auth.uid());
  v_emp uuid := coalesce(nullif(p_data->>'employee_id', '')::uuid, me.id);
  v_day int := nullif(p_data->>'birth_day', '')::int; v_month int := nullif(p_data->>'birth_month', '')::int;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot change calendar details');
  IF v_emp IS NULL THEN RAISE EXCEPTION 'You do not have an employee record in this company. Ask HR to add you'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = v_emp AND e.tenant_id = p_tenant) THEN RAISE EXCEPTION 'That person was not found'; END IF;
  IF v_emp IS DISTINCT FROM me.id AND v_role <> 'hr' THEN
    PERFORM access.check(p_tenant, true, false, 'You can change only your own calendar details');
  END IF;
  IF (v_day IS NULL) <> (v_month IS NULL) THEN RAISE EXCEPTION 'Give both the day and the month, or neither'; END IF;
  IF v_month IS NOT NULL AND (v_month NOT BETWEEN 1 AND 12 OR v_day < 1
      OR v_day > CASE WHEN v_month = 2 THEN 29 WHEN v_month IN (4, 6, 9, 11) THEN 30 ELSE 31 END) THEN
    RAISE EXCEPTION 'That is not a real date';
  END IF;
  INSERT INTO hr.calendar_profiles (employee_id, tenant_id, birth_day, birth_month, hide_birthday, hide_anniversary, updated_by, updated_at)
    VALUES (v_emp, p_tenant, v_day, v_month, coalesce((p_data->>'hide_birthday')::boolean, false),
      coalesce((p_data->>'hide_anniversary')::boolean, false), auth.uid(), now())
    ON CONFLICT (employee_id) DO UPDATE SET birth_day = EXCLUDED.birth_day, birth_month = EXCLUDED.birth_month,
      hide_birthday = EXCLUDED.hide_birthday, hide_anniversary = EXCLUDED.hide_anniversary,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN true;
END $$;

-- ============================================================ calendar feed
-- A new private subscribe link. Any older link stops working. The token is returned once and never stored.
CREATE OR REPLACE FUNCTION hr.calendar_feed_new(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me hr.employees := hr.calendar_me(p_tenant, auth.uid()); fresh text := encode(extensions.gen_random_bytes(32), 'hex');
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see the team calendar');
  IF me.id IS NULL THEN RAISE EXCEPTION 'You need an employee record in this company to subscribe. Ask HR to add you'; END IF;
  INSERT INTO hr.calendar_profiles (employee_id, tenant_id, feed_hash, feed_created_at, updated_by, updated_at)
    VALUES (me.id, p_tenant, encode(extensions.digest(fresh, 'sha256'), 'hex'), now(), auth.uid(), now())
    ON CONFLICT (employee_id) DO UPDATE SET feed_hash = EXCLUDED.feed_hash, feed_created_at = now(), updated_at = now();
  RETURN jsonb_build_object('token', fresh);
END $$;

CREATE OR REPLACE FUNCTION hr.calendar_feed_stop(p_tenant uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me hr.employees := hr.calendar_me(p_tenant, auth.uid());
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see the team calendar');
  UPDATE hr.calendar_profiles SET feed_hash = NULL, feed_created_at = NULL, updated_at = now() WHERE employee_id = me.id;
  RETURN true;
END $$;

-- One item as an iCalendar event. All-day items use dates; timed items use the wall-clock time (floating).
CREATE OR REPLACE FUNCTION hr.calendar_ics_event(j jsonb, p_stamp timestamptz)
RETURNS text LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT concat_ws(E'\r\n', 'BEGIN:VEVENT',
    scheduler.ics_fold('UID:' || (j->>'source') || '-' || (j->>'id') || '@team-calendar'),
    'DTSTAMP:' || scheduler.ics_utc(p_stamp),
    CASE WHEN (j->>'all_day')::boolean OR j->>'start_time' IS NULL
      THEN 'DTSTART;VALUE=DATE:' || to_char((j->>'start')::date, 'YYYYMMDD')
      ELSE 'DTSTART:' || to_char((j->>'start')::date + (j->>'start_time')::time, 'YYYYMMDD"T"HH24MISS') END,
    CASE WHEN (j->>'all_day')::boolean OR j->>'start_time' IS NULL
      THEN 'DTEND;VALUE=DATE:' || to_char((j->>'end')::date + 1, 'YYYYMMDD')
      WHEN j->>'end_time' IS NULL THEN 'DTEND:' || to_char((j->>'start')::date + (j->>'start_time')::time + interval '1 hour', 'YYYYMMDD"T"HH24MISS')
      ELSE 'DTEND:' || to_char((j->>'end')::date + (j->>'end_time')::time, 'YYYYMMDD"T"HH24MISS') END,
    scheduler.ics_fold('SUMMARY:' || scheduler.ics_text(
      CASE WHEN j->>'source' = 'leave' THEN coalesce(j->>'person', 'Someone') || ': ' || (j->>'title')
             || CASE WHEN (j->>'half_day')::boolean THEN ' (half day)' ELSE '' END
           WHEN j->>'source' IN ('shift', 'training', 'overtime') AND j->>'person' IS NOT NULL AND NOT coalesce((j->>'is_mine')::boolean, false)
             THEN (j->>'person') || ': ' || (j->>'title')
           ELSE j->>'title' END)),
    CASE WHEN nullif(j->>'location', '') IS NOT NULL THEN scheduler.ics_fold('LOCATION:' || scheduler.ics_text(j->>'location')) END,
    CASE WHEN j->>'source' = 'event' AND nullif(j->>'detail', '') IS NOT NULL THEN scheduler.ics_fold('DESCRIPTION:' || scheduler.ics_text(j->>'detail')) END,
    'TRANSP:TRANSPARENT', 'END:VEVENT');
$$;

-- The feed itself, from the secret in the link. NULL when the link is wrong, stopped, or the person has left.
CREATE OR REPLACE FUNCTION public.hr_calendar_ics(p_token text)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cp hr.calendar_profiles; e hr.employees; v_member text; v_company text; v_role text; d jsonb; v_events text;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO cp FROM hr.calendar_profiles WHERE feed_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO e FROM hr.employees WHERE id = cp.employee_id;
  IF e.user_id IS NULL OR (e.end_date IS NOT NULL AND e.end_date < current_date) THEN RETURN NULL; END IF;
  SELECT m.role, t.name INTO v_member, v_company FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id
    WHERE m.tenant_id = e.tenant_id AND m.user_id = e.user_id AND t.is_active IS NOT FALSE;
  IF v_member IS NULL THEN RETURN NULL; END IF;
  -- Access rules: a company-wide block, or a rule that denies this person HR, stops the feed too
  IF access.policy_block(e.tenant_id) IS NOT NULL THEN RETURN NULL; END IF;
  IF access.has_layer(e.tenant_id, e.user_id) THEN
    d := access.decide(e.tenant_id, e.user_id, 'hr.view');
    IF d ->> 'why' IS DISTINCT FROM 'No rule gives this permission' AND NOT coalesce((d ->> 'allowed')::boolean, false) THEN RETURN NULL; END IF;
  END IF;
  -- Owners and admins get the HR view. Everyone else gets the member view, which never shows another person's leave type.
  v_role := CASE WHEN v_member IN ('owner', 'admin') THEN 'hr'
    WHEN EXISTS (SELECT 1 FROM hr.employees r WHERE r.tenant_id = e.tenant_id AND r.manager_id = e.id
      AND (r.end_date IS NULL OR r.end_date >= current_date)) THEN 'lead' ELSE 'staff' END;
  SELECT string_agg(hr.calendar_ics_event(x.j, now()), E'\r\n') INTO v_events
    FROM jsonb_array_elements(hr.calendar_build(e.tenant_id, e.user_id, v_role,
      v_role = 'hr' OR e.user_id = ANY (coalesce((SELECT vs.reception_user_ids FROM hr.visitor_settings vs WHERE vs.tenant_id = e.tenant_id), '{}')),
      current_date - 60, current_date + 365)) AS x(j);
  RETURN scheduler.ics_calendar(v_company || ': team calendar', v_events);
END $$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION hr.calendar_me(uuid, uuid), hr.calendar_build(uuid, uuid, text, boolean, date, date),
  hr.calendar_off(uuid, text, date, date), hr.calendar_coverage(uuid, date, date, int, uuid[]),
  hr.calendar_ics_event(jsonb, timestamptz)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.calendar_overview(uuid, date, date), hr.calendar_event_save(uuid, jsonb), hr.calendar_event_delete(uuid, uuid),
  hr.calendar_settings_save(uuid, jsonb), hr.calendar_profile_save(uuid, jsonb), hr.calendar_feed_new(uuid), hr.calendar_feed_stop(uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.calendar_overview(uuid, date, date), hr.calendar_event_save(uuid, jsonb), hr.calendar_event_delete(uuid, uuid),
  hr.calendar_settings_save(uuid, jsonb), hr.calendar_profile_save(uuid, jsonb), hr.calendar_feed_new(uuid), hr.calendar_feed_stop(uuid)
  TO authenticated;
-- The feed is reached without signing in (calendar apps cannot); the 256-bit secret in the link is the key
REVOKE ALL ON FUNCTION public.hr_calendar_ics(text) FROM public;
GRANT EXECUTE ON FUNCTION public.hr_calendar_ics(text) TO anon, authenticated;
