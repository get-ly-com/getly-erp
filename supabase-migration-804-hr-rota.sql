-- 804: Staff rota in HR (/saas/hr/rota). Shift templates, a week grid of shifts per employee, copy last week,
-- publish the week, open shifts staff can claim with manager approval, and warnings for approved leave, double
-- booking, short rest between shifts and weekly hours over a limit. People come from hr.employees and leave from
-- hr.leave_requests; nothing is copied. Times are wall-clock times on the shift date; an end time at or before the
-- start time means the shift ends the next day.
-- Who plans: owners and admins plan everyone; a line manager plans the people who report to them and open shifts.
-- Everyone else sees their own published shifts and the published open shifts they can claim.

CREATE TABLE IF NOT EXISTS hr.rota_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  max_weekly_hours numeric NOT NULL DEFAULT 48 CHECK (max_weekly_hours > 0 AND max_weekly_hours <= 168),
  min_rest_hours numeric NOT NULL DEFAULT 11 CHECK (min_rest_hours >= 0 AND min_rest_hours <= 48),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS hr.rota_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  start_time time NOT NULL,
  end_time time NOT NULL,
  break_minutes int NOT NULL DEFAULT 0 CHECK (break_minutes >= 0 AND break_minutes <= 600),
  colour text NOT NULL DEFAULT '#3b82f6' CHECK (colour ~ '^#[0-9a-fA-F]{6}$'),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_time <> start_time)
);
CREATE UNIQUE INDEX IF NOT EXISTS rota_templates_name_idx ON hr.rota_templates (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS hr.rota_shifts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid REFERENCES hr.employees(id) ON DELETE CASCADE,   -- null = an open shift anyone can claim
  template_id uuid REFERENCES hr.rota_templates(id) ON DELETE SET NULL,
  shift_date date NOT NULL,
  start_time time NOT NULL,
  end_time time NOT NULL,
  break_minutes int NOT NULL DEFAULT 0 CHECK (break_minutes >= 0 AND break_minutes <= 600),
  starts_at timestamp GENERATED ALWAYS AS (shift_date + start_time) STORED,
  ends_at timestamp GENERATED ALWAYS AS (shift_date + end_time + CASE WHEN end_time <= start_time THEN interval '1 day' ELSE interval '0' END) STORED,
  hours numeric GENERATED ALWAYS AS (round(((extract(epoch FROM ((shift_date + end_time + CASE WHEN end_time <= start_time THEN interval '1 day' ELSE interval '0' END) - (shift_date + start_time))) / 60 - break_minutes) / 60)::numeric, 2)) STORED,
  location text,
  role text,
  note text,
  colour text CHECK (colour IS NULL OR colour ~ '^#[0-9a-fA-F]{6}$'),
  published boolean NOT NULL DEFAULT false,
  changed_since_publish boolean NOT NULL DEFAULT false,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_time <> start_time)
);
CREATE INDEX IF NOT EXISTS rota_shifts_week_idx ON hr.rota_shifts (tenant_id, shift_date);
CREATE INDEX IF NOT EXISTS rota_shifts_person_idx ON hr.rota_shifts (employee_id, starts_at);

CREATE TABLE IF NOT EXISTS hr.rota_weeks (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  week_start date NOT NULL,
  published_at timestamptz NOT NULL DEFAULT now(),
  published_by uuid DEFAULT auth.uid(),
  PRIMARY KEY (tenant_id, week_start)
);

CREATE TABLE IF NOT EXISTS hr.rota_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  shift_id uuid NOT NULL REFERENCES hr.rota_shifts(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'withdrawn')),
  note text,
  decided_by uuid,
  decided_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS rota_claims_pending_idx ON hr.rota_claims (shift_id, employee_id) WHERE status = 'pending';

ALTER TABLE hr.rota_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.rota_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.rota_shifts ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.rota_weeks ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.rota_claims ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.rota_settings, hr.rota_templates, hr.rota_shifts, hr.rota_weeks, hr.rota_claims FROM anon, authenticated;

-- The caller's employee record in this workspace
CREATE OR REPLACE FUNCTION hr.rota_me(p_tenant uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
$$;

-- 'admin' plans everyone (owners, admins, or anyone Access lets manage HR), 'lead' plans their reports, else 'staff'
CREATE OR REPLACE FUNCTION hr.rota_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me uuid;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'admin'; END IF;
  v_me := hr.rota_me(p_tenant);
  IF v_me IS NOT NULL AND EXISTS (SELECT 1 FROM hr.employees r WHERE r.tenant_id = p_tenant AND r.manager_id = v_me
      AND (r.end_date IS NULL OR r.end_date >= current_date)) THEN RETURN 'lead'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'admin'; END IF;
  RETURN 'staff';
END $$;

-- The write gate: Access rules first, then the rota rule. Returns the caller's role.
CREATE OR REPLACE FUNCTION hr.require_rota_planner(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.rota_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('admin', 'lead'), 'Only owners, admins and line managers can plan the rota');
  RETURN CASE WHEN v_role = 'staff' THEN 'admin' ELSE v_role END;
END $$;

CREATE OR REPLACE FUNCTION hr.require_rota_admin(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, true, hr.is_manager(p_tenant), 'Only owners and admins can change shift templates and rota settings');
END $$;

-- May this planner put shifts on this person? Open shifts (null) are fine for any planner.
CREATE OR REPLACE FUNCTION hr.rota_can_plan(p_tenant uuid, p_role text, p_employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_employee IS NULL OR p_role = 'admin'
    OR (p_role = 'lead' AND EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant
          AND e.manager_id = hr.rota_me(p_tenant)));
$$;

CREATE OR REPLACE FUNCTION hr.rota_hm(p_minutes numeric)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT floor(p_minutes / 60)::int || 'h' || CASE WHEN round(p_minutes)::int % 60 > 0 THEN ' ' || lpad((round(p_minutes)::int % 60)::text, 2, '0') || 'm' ELSE '' END;
$$;

-- Warnings for the week starting p_week (a Monday). shift_id is null for the weekly hours warning.
CREATE OR REPLACE FUNCTION hr.rota_warnings(p_tenant uuid, p_week date)
RETURNS TABLE (shift_id uuid, employee_id uuid, kind text, detail text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH cfg AS (
    SELECT coalesce((SELECT max_weekly_hours FROM hr.rota_settings WHERE tenant_id = p_tenant), 48) AS max_hours,
           coalesce((SELECT min_rest_hours FROM hr.rota_settings WHERE tenant_id = p_tenant), 11) AS rest_hours
  ), s AS (
    SELECT * FROM hr.rota_shifts WHERE tenant_id = p_tenant AND employee_id IS NOT NULL
      AND shift_date BETWEEN p_week - 3 AND p_week + 9
  ), wk AS (
    SELECT * FROM s WHERE shift_date BETWEEN p_week AND p_week + 6
  )
  SELECT a.id, a.employee_id, 'leave',
      'On approved ' || lower(coalesce(lt.name, 'leave')) || CASE WHEN l.half_day THEN ' (half day)' ELSE '' END
    FROM wk a
    JOIN hr.leave_requests l ON l.tenant_id = p_tenant AND l.employee_id = a.employee_id AND l.status = 'approved'
      AND l.start_date <= (a.ends_at - interval '1 minute')::date AND l.end_date >= a.shift_date
    LEFT JOIN hr.leave_types lt ON lt.id = l.leave_type_id
  UNION ALL
  SELECT a.id, a.employee_id, 'double',
      'Double booked with ' || trim(to_char(b.starts_at, 'Dy')) || ' ' || to_char(b.starts_at, 'HH24:MI') || ' to ' || to_char(b.ends_at, 'HH24:MI')
    FROM wk a JOIN s b ON b.employee_id = a.employee_id AND b.id <> a.id AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at
  UNION ALL
  SELECT a.id, a.employee_id, 'rest',
      'Only ' || hr.rota_hm(extract(epoch FROM (a.starts_at - p.ends_at)) / 60) || ' rest after the shift ending '
        || trim(to_char(p.ends_at, 'Dy')) || ' ' || to_char(p.ends_at, 'HH24:MI') || ' (' || hr.rota_hm((SELECT rest_hours FROM cfg) * 60) || ' needed)'
    FROM wk a
    CROSS JOIN LATERAL (SELECT b.ends_at FROM s b WHERE b.employee_id = a.employee_id AND b.id <> a.id AND b.ends_at <= a.starts_at
      ORDER BY b.ends_at DESC LIMIT 1) p
    WHERE a.starts_at - p.ends_at < make_interval(mins => ((SELECT rest_hours FROM cfg) * 60)::int)
  UNION ALL
  SELECT NULL::uuid, w.employee_id, 'hours',
      hr.rota_hm(sum(w.hours) * 60) || ' this week, over the ' || hr.rota_hm((SELECT max_hours FROM cfg) * 60) || ' limit'
    FROM wk w GROUP BY w.employee_id HAVING sum(w.hours) > (SELECT max_hours FROM cfg);
$$;

CREATE OR REPLACE FUNCTION hr.rota_shift_json(r hr.rota_shifts)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', r.id, 'employee_id', r.employee_id, 'template_id', r.template_id, 'date', r.shift_date,
    'start', to_char(r.start_time, 'HH24:MI'), 'end', to_char(r.end_time, 'HH24:MI'), 'break_minutes', r.break_minutes,
    'hours', r.hours, 'overnight', r.end_time <= r.start_time, 'starts_at', r.starts_at, 'ends_at', r.ends_at,
    'location', r.location, 'role', r.role, 'note', r.note,
    'colour', coalesce(r.colour, (SELECT t.colour FROM hr.rota_templates t WHERE t.id = r.template_id), '#64748b'),
    'template', (SELECT t.name FROM hr.rota_templates t WHERE t.id = r.template_id),
    'published', r.published, 'changed', r.changed_since_publish);
$$;

-- The rota page for one week: who the caller can see, their shifts with warnings, open shifts and claims
CREATE OR REPLACE FUNCTION hr.rota_overview(p_tenant uuid, p_week date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.rota_role(p_tenant); v_me uuid := hr.rota_me(p_tenant);
  v_week date := date_trunc('week', coalesce(p_week, current_date))::date; v_people uuid[]; v_plan boolean; v_warn jsonb;
BEGIN
  v_plan := v_role IN ('admin', 'lead');
  SELECT coalesce(jsonb_agg(jsonb_build_object('shift_id', w.shift_id, 'employee_id', w.employee_id, 'kind', w.kind, 'detail', w.detail)), '[]'::jsonb)
    INTO v_warn FROM hr.rota_warnings(p_tenant, v_week) w;
  SELECT coalesce(array_agg(e.id), '{}') INTO v_people FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_week) AND (e.start_date IS NULL OR e.start_date <= v_week + 6)
      AND (v_role = 'admin' OR e.id = v_me OR (v_role = 'lead' AND e.manager_id = v_me));
  RETURN jsonb_build_object(
    'role', v_role, 'me', v_me, 'week_start', v_week, 'week_end', v_week + 6,
    'settings', jsonb_build_object(
      'max_weekly_hours', coalesce((SELECT max_weekly_hours FROM hr.rota_settings WHERE tenant_id = p_tenant), 48),
      'min_rest_hours', coalesce((SELECT min_rest_hours FROM hr.rota_settings WHERE tenant_id = p_tenant), 11)),
    'published_at', (SELECT published_at FROM hr.rota_weeks WHERE tenant_id = p_tenant AND week_start = v_week),
    'published_by', (SELECT hr.member_name(published_by) FROM hr.rota_weeks WHERE tenant_id = p_tenant AND week_start = v_week),
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'start', to_char(t.start_time, 'HH24:MI'),
        'end', to_char(t.end_time, 'HH24:MI'), 'break_minutes', t.break_minutes, 'colour', t.colour,
        'used', (SELECT count(*) FROM hr.rota_shifts r WHERE r.template_id = t.id)) ORDER BY t.start_time, t.name)
      FROM hr.rota_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id), 'job_title', e.job_title,
        'employee_number', e.employee_number, 'is_me', e.id = v_me, 'can_plan', v_plan AND hr.rota_can_plan(p_tenant, v_role, e.id))
      ORDER BY e.id <> v_me, e.first_name, e.last_name) FROM hr.employees e WHERE e.id = ANY (v_people)), '[]'::jsonb),
    'shifts', coalesce((SELECT jsonb_agg(hr.rota_shift_json(r) || jsonb_build_object(
        'warnings', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', w->>'kind', 'detail', w->>'detail'))
          FROM jsonb_array_elements(v_warn) w WHERE w->>'shift_id' = r.id::text), '[]'::jsonb),
        'can_edit', v_plan AND hr.rota_can_plan(p_tenant, v_role, r.employee_id))
      ORDER BY r.starts_at)
      FROM hr.rota_shifts r WHERE r.tenant_id = p_tenant AND r.employee_id = ANY (v_people) AND r.shift_date BETWEEN v_week AND v_week + 6
        AND (v_plan AND hr.rota_can_plan(p_tenant, v_role, r.employee_id) OR r.published)), '[]'::jsonb),
    'person_warnings', coalesce((SELECT jsonb_agg(w - 'shift_id')
      FROM jsonb_array_elements(v_warn) w WHERE w->>'kind' = 'hours' AND (w->>'employee_id')::uuid = ANY (v_people)), '[]'::jsonb),
    'open_shifts', coalesce((SELECT jsonb_agg(hr.rota_shift_json(r) || jsonb_build_object('can_edit', v_plan,
        'claims', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'employee_id', c.employee_id, 'name', hr.person_name(c.employee_id),
            'status', c.status, 'note', c.note, 'created_at', c.created_at, 'is_me', c.employee_id = v_me,
            'can_decide', c.status = 'pending' AND (v_role = 'admin'
              OR (v_role = 'lead' AND EXISTS (SELECT 1 FROM hr.employees x WHERE x.id = c.employee_id AND x.manager_id = v_me)))) ORDER BY c.created_at)
          FROM hr.rota_claims c WHERE c.shift_id = r.id AND c.status IN ('pending', 'rejected')
            AND (v_role = 'admin' OR c.employee_id = v_me
              OR (v_role = 'lead' AND EXISTS (SELECT 1 FROM hr.employees x WHERE x.id = c.employee_id AND x.manager_id = v_me)))), '[]'::jsonb))
      ORDER BY r.starts_at)
      FROM hr.rota_shifts r WHERE r.tenant_id = p_tenant AND r.employee_id IS NULL AND r.shift_date BETWEEN v_week AND v_week + 6
        AND (v_plan OR r.published)), '[]'::jsonb),
    'leave', coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', l.employee_id, 'start_date', l.start_date, 'end_date', l.end_date,
        'half_day', l.half_day, 'type', coalesce(lt.name, 'Leave')) ORDER BY l.start_date)
      FROM hr.leave_requests l LEFT JOIN hr.leave_types lt ON lt.id = l.leave_type_id
      WHERE l.tenant_id = p_tenant AND l.status = 'approved' AND l.employee_id = ANY (v_people)
        AND l.start_date <= v_week + 6 AND l.end_date >= v_week), '[]'::jsonb),
    'draft_count', CASE WHEN v_plan THEN (SELECT count(*) FROM hr.rota_shifts r WHERE r.tenant_id = p_tenant
        AND r.shift_date BETWEEN v_week AND v_week + 6 AND (NOT r.published OR r.changed_since_publish)
        AND hr.rota_can_plan(p_tenant, v_role, r.employee_id)) ELSE 0 END
  );
END $$;

CREATE OR REPLACE FUNCTION hr.rota_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_max numeric := nullif(p_data->>'max_weekly_hours', '')::numeric; v_rest numeric := nullif(p_data->>'min_rest_hours', '')::numeric;
BEGIN
  PERFORM hr.require_rota_admin(p_tenant);
  IF v_max IS NULL OR v_max <= 0 OR v_max > 168 THEN RAISE EXCEPTION 'Weekly hours limit must be between 1 and 168'; END IF;
  IF v_rest IS NULL OR v_rest < 0 OR v_rest > 48 THEN RAISE EXCEPTION 'Rest between shifts must be between 0 and 48 hours'; END IF;
  INSERT INTO hr.rota_settings (tenant_id, max_weekly_hours, min_rest_hours) VALUES (p_tenant, v_max, v_rest)
    ON CONFLICT (tenant_id) DO UPDATE SET max_weekly_hours = excluded.max_weekly_hours, min_rest_hours = excluded.min_rest_hours, updated_at = now();
  RETURN jsonb_build_object('max_weekly_hours', v_max, 'min_rest_hours', v_rest);
END $$;

CREATE OR REPLACE FUNCTION hr.rota_template_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 80));
  v_start time := nullif(p_data->>'start', '')::time; v_end time := nullif(p_data->>'end', '')::time;
  v_break int := coalesce(nullif(p_data->>'break_minutes', '')::int, 0); v_colour text := coalesce(nullif(p_data->>'colour', ''), '#3b82f6');
  v_len int;
BEGIN
  PERFORM hr.require_rota_admin(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the shift, for example Early or Late'; END IF;
  IF v_start IS NULL OR v_end IS NULL THEN RAISE EXCEPTION 'Choose a start and an end time'; END IF;
  IF v_start = v_end THEN RAISE EXCEPTION 'The end time must differ from the start time'; END IF;
  v_len := extract(epoch FROM (CASE WHEN v_end > v_start THEN v_end - v_start ELSE v_end - v_start + interval '1 day' END))::int / 60;
  IF v_break < 0 OR v_break >= v_len THEN RAISE EXCEPTION 'The break must be shorter than the shift'; END IF;
  IF v_colour !~ '^#[0-9a-fA-F]{6}$' THEN RAISE EXCEPTION 'Pick a colour'; END IF;
  IF EXISTS (SELECT 1 FROM hr.rota_templates WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a shift template called %', v_name;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.rota_templates (tenant_id, name, start_time, end_time, break_minutes, colour)
      VALUES (p_tenant, v_name, v_start, v_end, v_break, v_colour) RETURNING id INTO v_id;
  ELSE
    UPDATE hr.rota_templates SET name = v_name, start_time = v_start, end_time = v_end, break_minutes = v_break, colour = v_colour
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That shift template was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

-- Shifts made from it keep their times; they just lose the link
CREATE OR REPLACE FUNCTION hr.rota_template_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_rota_admin(p_tenant);
  UPDATE hr.rota_shifts r SET colour = coalesce(r.colour, t.colour) FROM hr.rota_templates t
    WHERE t.id = p_id AND t.tenant_id = p_tenant AND r.template_id = t.id;
  DELETE FROM hr.rota_templates WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That shift template was not found'; END IF;
  RETURN true;
END $$;

-- Add or change a shift. employee_id null makes an open shift. Returns the shift and its warnings.
CREATE OR REPLACE FUNCTION hr.rota_shift_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_rota_planner(p_tenant); v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_emp uuid := nullif(p_data->>'employee_id', '')::uuid; v_tpl uuid := nullif(p_data->>'template_id', '')::uuid;
  v_date date := nullif(p_data->>'date', '')::date; v_start time := nullif(p_data->>'start', '')::time; v_end time := nullif(p_data->>'end', '')::time;
  v_break int; v_len int; t hr.rota_templates; old hr.rota_shifts; e hr.employees; v_colour text := nullif(p_data->>'colour', '');
BEGIN
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM hr.rota_shifts WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That shift was not found'; END IF;
    IF NOT hr.rota_can_plan(p_tenant, v_role, old.employee_id) THEN RAISE EXCEPTION 'You can only plan shifts for the people who report to you' USING ERRCODE = '42501'; END IF;
  END IF;
  IF v_tpl IS NOT NULL THEN
    SELECT * INTO t FROM hr.rota_templates WHERE id = v_tpl AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That shift template was not found'; END IF;
    v_start := coalesce(v_start, t.start_time); v_end := coalesce(v_end, t.end_time);
  END IF;
  v_break := coalesce(nullif(p_data->>'break_minutes', '')::int, t.break_minutes, 0);
  IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the day'; END IF;
  IF v_start IS NULL OR v_end IS NULL THEN RAISE EXCEPTION 'Choose a start and an end time'; END IF;
  IF v_start = v_end THEN RAISE EXCEPTION 'The end time must differ from the start time'; END IF;
  v_len := extract(epoch FROM (CASE WHEN v_end > v_start THEN v_end - v_start ELSE v_end - v_start + interval '1 day' END))::int / 60;
  IF v_break < 0 OR v_break >= v_len THEN RAISE EXCEPTION 'The break must be shorter than the shift'; END IF;
  IF v_colour IS NOT NULL AND v_colour !~ '^#[0-9a-fA-F]{6}$' THEN RAISE EXCEPTION 'Pick a colour'; END IF;
  IF v_emp IS NOT NULL THEN
    SELECT * INTO e FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That person was not found'; END IF;
    IF e.end_date IS NOT NULL AND e.end_date < v_date THEN RAISE EXCEPTION '% has left by then', hr.person_name(e.id); END IF;
    IF e.start_date IS NOT NULL AND e.start_date > v_date THEN RAISE EXCEPTION '% has not started by then', hr.person_name(e.id); END IF;
  END IF;
  IF NOT hr.rota_can_plan(p_tenant, v_role, v_emp) THEN RAISE EXCEPTION 'You can only plan shifts for the people who report to you' USING ERRCODE = '42501'; END IF;

  IF v_id IS NULL THEN
    INSERT INTO hr.rota_shifts (tenant_id, employee_id, template_id, shift_date, start_time, end_time, break_minutes, location, role, note, colour)
      VALUES (p_tenant, v_emp, v_tpl, v_date, v_start, v_end, v_break, nullif(btrim(left(p_data->>'location', 120)), ''),
        nullif(btrim(left(p_data->>'role', 120)), ''), nullif(btrim(left(p_data->>'note', 1000)), ''), v_colour)
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.rota_shifts SET employee_id = v_emp, template_id = v_tpl, shift_date = v_date, start_time = v_start, end_time = v_end,
      break_minutes = v_break, location = nullif(btrim(left(p_data->>'location', 120)), ''), role = nullif(btrim(left(p_data->>'role', 120)), ''),
      note = nullif(btrim(left(p_data->>'note', 1000)), ''), colour = v_colour, changed_since_publish = published, updated_at = now()
      WHERE id = v_id;
    -- Giving an open shift to someone settles its claims
    IF old.employee_id IS NULL AND v_emp IS NOT NULL THEN
      UPDATE hr.rota_claims SET status = CASE WHEN employee_id = v_emp THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now()
        WHERE shift_id = v_id AND status = 'pending';
    END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'warnings', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', w.kind, 'detail', w.detail))
    FROM hr.rota_warnings(p_tenant, date_trunc('week', v_date)::date) w
    WHERE v_emp IS NOT NULL AND (w.shift_id = v_id OR (w.kind = 'hours' AND w.employee_id = v_emp))), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION hr.rota_shift_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_rota_planner(p_tenant); r hr.rota_shifts;
BEGIN
  SELECT * INTO r FROM hr.rota_shifts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That shift was not found'; END IF;
  IF NOT hr.rota_can_plan(p_tenant, v_role, r.employee_id) THEN RAISE EXCEPTION 'You can only plan shifts for the people who report to you' USING ERRCODE = '42501'; END IF;
  DELETE FROM hr.rota_shifts WHERE id = p_id;
  RETURN true;
END $$;

-- Copy the week before into this week as drafts, skipping shifts already there and people who have left
CREATE OR REPLACE FUNCTION hr.rota_copy_week(p_tenant uuid, p_week date)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_rota_planner(p_tenant); v_week date := date_trunc('week', p_week)::date; n int;
BEGIN
  INSERT INTO hr.rota_shifts (tenant_id, employee_id, template_id, shift_date, start_time, end_time, break_minutes, location, role, note, colour)
    SELECT p_tenant, r.employee_id, r.template_id, r.shift_date + 7, r.start_time, r.end_time, r.break_minutes, r.location, r.role, r.note, r.colour
    FROM hr.rota_shifts r LEFT JOIN hr.employees e ON e.id = r.employee_id
    WHERE r.tenant_id = p_tenant AND r.shift_date BETWEEN v_week - 7 AND v_week - 1
      AND hr.rota_can_plan(p_tenant, v_role, r.employee_id)
      AND (r.employee_id IS NULL OR ((e.end_date IS NULL OR e.end_date >= r.shift_date + 7) AND (e.start_date IS NULL OR e.start_date <= r.shift_date + 7)))
      AND NOT EXISTS (SELECT 1 FROM hr.rota_shifts x WHERE x.tenant_id = p_tenant AND x.shift_date = r.shift_date + 7
        AND x.employee_id IS NOT DISTINCT FROM r.employee_id AND x.start_time = r.start_time AND x.end_time = r.end_time);
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 AND NOT EXISTS (SELECT 1 FROM hr.rota_shifts WHERE tenant_id = p_tenant AND shift_date BETWEEN v_week - 7 AND v_week - 1) THEN
    RAISE EXCEPTION 'Last week has no shifts to copy';
  END IF;
  RETURN n;
END $$;

-- Publish the week: draft and changed shifts become what staff see
CREATE OR REPLACE FUNCTION hr.rota_publish_week(p_tenant uuid, p_week date)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.require_rota_planner(p_tenant); v_week date := date_trunc('week', p_week)::date; n int;
BEGIN
  UPDATE hr.rota_shifts r SET published = true, changed_since_publish = false
    WHERE r.tenant_id = p_tenant AND r.shift_date BETWEEN v_week AND v_week + 6 AND (NOT r.published OR r.changed_since_publish)
      AND hr.rota_can_plan(p_tenant, v_role, r.employee_id);
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 AND NOT EXISTS (SELECT 1 FROM hr.rota_shifts WHERE tenant_id = p_tenant AND shift_date BETWEEN v_week AND v_week + 6) THEN
    RAISE EXCEPTION 'There are no shifts in this week to publish';
  END IF;
  INSERT INTO hr.rota_weeks (tenant_id, week_start) VALUES (p_tenant, v_week)
    ON CONFLICT (tenant_id, week_start) DO UPDATE SET published_at = now(), published_by = auth.uid();
  RETURN n;
END $$;

-- A member of staff asks for an open shift
CREATE OR REPLACE FUNCTION hr.rota_claim_shift(p_tenant uuid, p_shift uuid, p_note text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me uuid; r hr.rota_shifts; v_id uuid;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, false, true, 'You cannot claim shifts');
  v_me := hr.rota_me(p_tenant);
  IF v_me IS NULL THEN RAISE EXCEPTION 'Your sign-in is not linked to an employee, so you cannot claim shifts'; END IF;
  SELECT * INTO r FROM hr.rota_shifts WHERE id = p_shift AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT r.published THEN RAISE EXCEPTION 'That open shift was not found'; END IF;
  IF r.employee_id IS NOT NULL THEN RAISE EXCEPTION 'That shift has already been filled'; END IF;
  IF r.shift_date < current_date THEN RAISE EXCEPTION 'That shift is in the past'; END IF;
  IF EXISTS (SELECT 1 FROM hr.rota_claims WHERE shift_id = p_shift AND employee_id = v_me AND status = 'pending') THEN
    RAISE EXCEPTION 'You have already asked for this shift';
  END IF;
  INSERT INTO hr.rota_claims (tenant_id, shift_id, employee_id, note) VALUES (p_tenant, p_shift, v_me, nullif(btrim(left(p_note, 500)), ''))
    RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- The person withdraws their own claim (a planner may withdraw it too)
CREATE OR REPLACE FUNCTION hr.rota_claim_cancel(p_tenant uuid, p_claim uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.rota_claims; v_role text := hr.rota_role(p_tenant);
BEGIN
  SELECT * INTO c FROM hr.rota_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That claim was not found'; END IF;
  PERFORM access.check(p_tenant, false, c.employee_id = hr.rota_me(p_tenant) OR hr.rota_can_plan(p_tenant, v_role, c.employee_id) AND v_role <> 'staff',
    'Only the person who asked can withdraw this claim');
  IF c.status <> 'pending' THEN RAISE EXCEPTION 'This claim was already decided'; END IF;
  UPDATE hr.rota_claims SET status = 'withdrawn', decided_by = auth.uid(), decided_at = now() WHERE id = p_claim;
  RETURN true;
END $$;

-- The manager says yes (the shift becomes theirs, other claims are declined) or no
CREATE OR REPLACE FUNCTION hr.rota_claim_approve(p_tenant uuid, p_claim uuid, p_approve boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.rota_claims; r hr.rota_shifts; v_role text := hr.rota_role(p_tenant);
BEGIN
  SELECT * INTO c FROM hr.rota_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That claim was not found'; END IF;
  PERFORM access.check(p_tenant, true, v_role = 'admin' OR (v_role = 'lead' AND hr.rota_can_plan(p_tenant, v_role, c.employee_id)),
    'Only the person''s manager or an admin can decide this claim');
  IF EXISTS (SELECT 1 FROM hr.employees WHERE id = c.employee_id AND user_id = auth.uid()) AND v_role <> 'admin' THEN
    RAISE EXCEPTION 'You cannot approve your own claim';
  END IF;
  IF c.status <> 'pending' THEN RAISE EXCEPTION 'This claim was already decided'; END IF;
  SELECT * INTO r FROM hr.rota_shifts WHERE id = c.shift_id FOR UPDATE;
  IF NOT p_approve THEN
    UPDATE hr.rota_claims SET status = 'rejected', decided_by = auth.uid(), decided_at = now() WHERE id = p_claim;
    RETURN jsonb_build_object('status', 'rejected', 'warnings', '[]'::jsonb);
  END IF;
  IF r.employee_id IS NOT NULL THEN RAISE EXCEPTION 'That shift has already been filled'; END IF;
  UPDATE hr.rota_shifts SET employee_id = c.employee_id, changed_since_publish = false, updated_at = now() WHERE id = r.id;
  UPDATE hr.rota_claims SET status = 'approved', decided_by = auth.uid(), decided_at = now() WHERE id = p_claim;
  UPDATE hr.rota_claims SET status = 'rejected', decided_by = auth.uid(), decided_at = now() WHERE shift_id = r.id AND id <> p_claim AND status = 'pending';
  RETURN jsonb_build_object('status', 'approved', 'warnings', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', w.kind, 'detail', w.detail))
    FROM hr.rota_warnings(p_tenant, date_trunc('week', r.shift_date)::date) w
    WHERE w.shift_id = r.id OR (w.kind = 'hours' AND w.employee_id = c.employee_id)), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION hr.rota_me(uuid), hr.rota_role(uuid), hr.require_rota_planner(uuid), hr.require_rota_admin(uuid),
  hr.rota_can_plan(uuid, text, uuid), hr.rota_hm(numeric), hr.rota_warnings(uuid, date), hr.rota_shift_json(hr.rota_shifts)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.rota_overview(uuid, date), hr.rota_settings_save(uuid, jsonb), hr.rota_template_save(uuid, jsonb),
  hr.rota_template_delete(uuid, uuid), hr.rota_shift_save(uuid, jsonb), hr.rota_shift_delete(uuid, uuid), hr.rota_copy_week(uuid, date),
  hr.rota_publish_week(uuid, date), hr.rota_claim_shift(uuid, uuid, text), hr.rota_claim_cancel(uuid, uuid), hr.rota_claim_approve(uuid, uuid, boolean)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.rota_overview(uuid, date), hr.rota_settings_save(uuid, jsonb), hr.rota_template_save(uuid, jsonb),
  hr.rota_template_delete(uuid, uuid), hr.rota_shift_save(uuid, jsonb), hr.rota_shift_delete(uuid, uuid), hr.rota_copy_week(uuid, date),
  hr.rota_publish_week(uuid, date), hr.rota_claim_shift(uuid, uuid, text), hr.rota_claim_cancel(uuid, uuid), hr.rota_claim_approve(uuid, uuid, boolean)
  TO authenticated;
