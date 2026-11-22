-- 845 (was 830): 1:1 check-ins in HR (/saas/hr/one-to-ones).
-- A series is a recurring 1:1 between a manager and one report (both hr.employees rows), with a cadence (weekly,
-- fortnightly or monthly) and the next date. Each meeting has a shared agenda both people add to beforehand (with
-- talking-point topics: wellbeing, priorities, blockers, growth, feedback), shared notes, a private note per person,
-- agreed actions (owner, due date, done) and an optional pulse rating from 1 to 5 that the report gives.
-- Actions belong to the series, so an action not done in one meeting shows again in every later meeting until it
-- is ticked off. Meetings link to the report's existing hr.goals rows (hr.oo_goal_links); goals are not copied.
-- Privacy:
--   * private notes are returned only to their author (hr.oo_private_notes.author_id = auth.uid());
--   * shared notes, agenda, actions, pulse and goal links are returned only to the two people in the series.
--     Owners, admins and HR managers get no read path. HR sees coverage figures only (hr.oo_overview 'coverage').
--   * every table has RLS on, no grants to anon or authenticated, so the RPCs below are the only way in.
-- Who sets up a series: the line manager (hr.employees.manager_id) for their reports, or HR (owner, admin, or Access
-- hr.manage) for any manager and report pair. Setting one up does not let HR read it.
-- Reminders: hr.oo_reminders() runs daily (cron 'hr-one-to-one-reminders') and puts a bell notification
-- (crm.notifications, same as 800 and 812) to both people the day before each meeting.
-- Note: the older appraisal 1:1 notes (hr.one_on_ones, migration 721) stay as they are on the Appraisals page.

CREATE TABLE IF NOT EXISTS hr.oo_series (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  manager_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  cadence text NOT NULL DEFAULT 'fortnightly' CHECK (cadence IN ('weekly', 'fortnightly', 'monthly')),
  next_on date NOT NULL,
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (manager_id <> employee_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS oo_series_pair_idx ON hr.oo_series (tenant_id, manager_id, employee_id) WHERE active;
CREATE INDEX IF NOT EXISTS oo_series_employee_idx ON hr.oo_series (employee_id);
CREATE INDEX IF NOT EXISTS oo_series_next_idx ON hr.oo_series (next_on) WHERE active;

CREATE TABLE IF NOT EXISTS hr.oo_meetings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  series_id uuid NOT NULL REFERENCES hr.oo_series(id) ON DELETE CASCADE,
  meet_on date NOT NULL,
  status text NOT NULL DEFAULT 'planned' CHECK (status IN ('planned', 'held', 'cancelled')),
  shared_notes text,
  mood int CHECK (mood BETWEEN 1 AND 5),
  held_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (series_id, meet_on),
  CHECK (status <> 'held' OR held_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS oo_meetings_date_idx ON hr.oo_meetings (tenant_id, meet_on);

CREATE TABLE IF NOT EXISTS hr.oo_agenda_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id uuid NOT NULL REFERENCES hr.oo_meetings(id) ON DELETE CASCADE,
  topic text NOT NULL DEFAULT 'other' CHECK (topic IN ('wellbeing', 'priorities', 'blockers', 'growth', 'feedback', 'other')),
  body text NOT NULL CHECK (btrim(body) <> ''),
  discussed boolean NOT NULL DEFAULT false,
  added_by uuid NOT NULL DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS oo_agenda_meeting_idx ON hr.oo_agenda_items (meeting_id, created_at);

CREATE TABLE IF NOT EXISTS hr.oo_private_notes (
  meeting_id uuid NOT NULL REFERENCES hr.oo_meetings(id) ON DELETE CASCADE,
  author_id uuid NOT NULL,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  body text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (meeting_id, author_id)
);

CREATE TABLE IF NOT EXISTS hr.oo_actions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  series_id uuid NOT NULL REFERENCES hr.oo_series(id) ON DELETE CASCADE,
  meeting_id uuid NOT NULL REFERENCES hr.oo_meetings(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (btrim(title) <> ''),
  action_owner uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  due_on date,
  done boolean NOT NULL DEFAULT false,
  done_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (done = (done_at IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS oo_actions_series_idx ON hr.oo_actions (series_id, done);
CREATE INDEX IF NOT EXISTS oo_actions_meeting_idx ON hr.oo_actions (meeting_id);

CREATE TABLE IF NOT EXISTS hr.oo_goal_links (
  meeting_id uuid NOT NULL REFERENCES hr.oo_meetings(id) ON DELETE CASCADE,
  goal_id uuid NOT NULL REFERENCES hr.goals(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  PRIMARY KEY (meeting_id, goal_id)
);
CREATE INDEX IF NOT EXISTS oo_goal_links_goal_idx ON hr.oo_goal_links (goal_id);

ALTER TABLE hr.oo_series ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.oo_meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.oo_agenda_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.oo_private_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.oo_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.oo_goal_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.oo_series, hr.oo_meetings, hr.oo_agenda_items, hr.oo_private_notes, hr.oo_actions, hr.oo_goal_links FROM anon, authenticated;

-- HR for set-up and coverage: owners, admins, or Access hr.manage. Never a read path to meeting content.
CREATE OR REPLACE FUNCTION hr.oo_is_hr(p_tenant uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF hr.is_manager(p_tenant) THEN RETURN true; END IF;
  RETURN access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow';
END $$;

-- 'manager' or 'report' for the caller in a series, or an error. Admins are not participants.
CREATE OR REPLACE FUNCTION hr.oo_role(p_tenant uuid, p_series uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.oo_series;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  SELECT * INTO s FROM hr.oo_series WHERE id = p_series AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That 1:1 was not found'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees WHERE id = s.manager_id AND user_id = auth.uid()) THEN RETURN 'manager'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees WHERE id = s.employee_id AND user_id = auth.uid()) THEN RETURN 'report'; END IF;
  RAISE EXCEPTION 'Only the two people in a 1:1 can open it' USING ERRCODE = '42501';
END $$;

-- The meeting's series and the caller's role in it (errors when the caller is not a participant)
CREATE OR REPLACE FUNCTION hr.oo_meeting_role(p_tenant uuid, p_meeting uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_series uuid;
BEGIN
  SELECT series_id INTO v_series FROM hr.oo_meetings WHERE id = p_meeting AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That meeting was not found'; END IF;
  RETURN hr.oo_role(p_tenant, v_series);
END $$;

CREATE OR REPLACE FUNCTION hr.oo_step(p_cadence text)
RETURNS interval LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_cadence WHEN 'weekly' THEN interval '7 days' WHEN 'fortnightly' THEN interval '14 days' ELSE interval '1 month' END;
$$;

CREATE OR REPLACE FUNCTION hr.oo_series_json(s hr.oo_series, p_me uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', s.id, 'manager_id', s.manager_id, 'manager', hr.person_name(s.manager_id),
    'employee_id', s.employee_id, 'employee', hr.person_name(s.employee_id),
    'job_title', (SELECT job_title FROM hr.employees WHERE id = s.employee_id),
    'cadence', s.cadence, 'next_on', s.next_on, 'active', s.active,
    'overdue', s.active AND s.next_on < current_date,
    'last_met', (SELECT max(m.meet_on) FROM hr.oo_meetings m WHERE m.series_id = s.id AND m.status = 'held'),
    'open_actions', (SELECT count(*) FROM hr.oo_actions a WHERE a.series_id = s.id AND NOT a.done),
    'next_meeting', (SELECT m.id FROM hr.oo_meetings m WHERE m.series_id = s.id AND m.status = 'planned' ORDER BY m.meet_on LIMIT 1),
    'role', CASE WHEN s.manager_id = p_me THEN 'manager' WHEN s.employee_id = p_me THEN 'report' END);
$$;

-- The page. Managers: their reports with last met, next due and overdue. Everyone: their own 1:1s.
-- HR: coverage figures only (no notes, no agenda, no names of what was said).
CREATE OR REPLACE FUNCTION hr.oo_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me uuid; v_hr boolean; v_cov jsonb;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  v_me := hr.rota_me(p_tenant);
  IF v_hr THEN
    WITH people AS (
      SELECT e.id, EXISTS (SELECT 1 FROM hr.oo_series s JOIN hr.oo_meetings m ON m.series_id = s.id
          WHERE s.employee_id = e.id AND m.status = 'held' AND m.meet_on > current_date - 30 AND m.meet_on <= current_date) AS met,
        EXISTS (SELECT 1 FROM hr.oo_series s WHERE s.employee_id = e.id AND s.active) AS has_series,
        EXISTS (SELECT 1 FROM hr.oo_series s WHERE s.employee_id = e.id AND s.active AND s.next_on < current_date) AS overdue
      FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND e.manager_id IS NOT NULL AND (e.end_date IS NULL OR e.end_date >= current_date)
    ), mgr AS (
      SELECT s.manager_id, count(*) AS series, count(*) FILTER (WHERE s.next_on < current_date) AS overdue,
        count(DISTINCT s.employee_id) FILTER (WHERE EXISTS (SELECT 1 FROM hr.oo_meetings m WHERE m.series_id = s.id AND m.status = 'held'
          AND m.meet_on > current_date - 30 AND m.meet_on <= current_date)) AS met
      FROM hr.oo_series s WHERE s.tenant_id = p_tenant AND s.active GROUP BY s.manager_id
    )
    SELECT jsonb_build_object(
      'people', (SELECT count(*) FROM people),
      'met_30', (SELECT count(*) FILTER (WHERE met) FROM people),
      'pct_30', (SELECT CASE WHEN count(*) = 0 THEN NULL ELSE round(100.0 * count(*) FILTER (WHERE met) / count(*)) END FROM people),
      'with_series', (SELECT count(*) FILTER (WHERE has_series) FROM people),
      'overdue', (SELECT count(*) FILTER (WHERE overdue) FROM people),
      'held_30', (SELECT count(*) FROM hr.oo_meetings m WHERE m.tenant_id = p_tenant AND m.status = 'held'
          AND m.meet_on > current_date - 30 AND m.meet_on <= current_date),
      'by_manager', coalesce((SELECT jsonb_agg(jsonb_build_object('manager_id', g.manager_id, 'manager', hr.person_name(g.manager_id),
          'series', g.series, 'met', g.met, 'overdue', g.overdue) ORDER BY hr.person_name(g.manager_id)) FROM mgr g), '[]'::jsonb)
    ) INTO v_cov;
  END IF;
  RETURN jsonb_build_object(
    'me', v_me, 'is_hr', v_hr, 'today', current_date,
    'reports', CASE WHEN v_me IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'employee_id', e.id, 'employee', hr.person_name(e.id), 'job_title', e.job_title,
        'series', (SELECT hr.oo_series_json(s, v_me) FROM hr.oo_series s WHERE s.employee_id = e.id AND s.manager_id = v_me AND s.active LIMIT 1))
      ORDER BY e.first_name, e.last_name) FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND e.manager_id = v_me AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb) END,
    -- every series the caller is in (as manager, including people who no longer report to them, or as report)
    'series', CASE WHEN v_me IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(hr.oo_series_json(s, v_me) ORDER BY s.active DESC, s.next_on)
      FROM hr.oo_series s WHERE s.tenant_id = p_tenant AND (s.manager_id = v_me OR s.employee_id = v_me)), '[]'::jsonb) END,
    'coverage', v_cov,
    -- HR set-up list: people with a line manager, and whether a series is running. No meeting content.
    'people', CASE WHEN v_hr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id),
        'manager_id', e.manager_id, 'manager', hr.person_name(e.manager_id),
        'has_series', EXISTS (SELECT 1 FROM hr.oo_series s WHERE s.employee_id = e.id AND s.manager_id = e.manager_id AND s.active))
      ORDER BY e.first_name, e.last_name) FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND e.manager_id IS NOT NULL AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb)
      ELSE '[]'::jsonb END
  );
END $$;

-- Start or change a series. p_data: id?, employee_id, manager_id? (defaults to the caller, or the line manager for HR),
-- cadence, next_on, active
CREATE OR REPLACE FUNCTION hr.oo_series_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_me uuid; v_hr boolean; s hr.oo_series;
  v_emp uuid := nullif(p_data->>'employee_id', '')::uuid; v_mgr uuid := nullif(p_data->>'manager_id', '')::uuid;
  v_cad text := coalesce(nullif(p_data->>'cadence', ''), 'fortnightly'); v_next date := nullif(p_data->>'next_on', '')::date;
  v_active boolean := coalesce((p_data->>'active')::boolean, true);
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  v_me := hr.rota_me(p_tenant);
  IF v_cad NOT IN ('weekly', 'fortnightly', 'monthly') THEN RAISE EXCEPTION 'Choose weekly, fortnightly or monthly'; END IF;
  IF v_next IS NULL THEN RAISE EXCEPTION 'Choose the date of the next 1:1'; END IF;
  IF v_next < current_date - 365 OR v_next > current_date + 400 THEN RAISE EXCEPTION 'Choose a next date within the next year'; END IF;
  IF v_id IS NOT NULL THEN
    SELECT * INTO s FROM hr.oo_series WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That 1:1 was not found'; END IF;
    IF NOT (s.manager_id = v_me OR v_hr) THEN RAISE EXCEPTION 'Only the manager or HR can change this 1:1' USING ERRCODE = '42501'; END IF;
    IF v_active AND NOT s.active AND EXISTS (SELECT 1 FROM hr.oo_series x WHERE x.tenant_id = p_tenant AND x.manager_id = s.manager_id
        AND x.employee_id = s.employee_id AND x.active AND x.id <> s.id) THEN RAISE EXCEPTION 'These two already have a 1:1 running'; END IF;
    UPDATE hr.oo_series SET cadence = v_cad, next_on = v_next, active = v_active, updated_at = now() WHERE id = s.id;
    RETURN s.id;
  END IF;
  IF v_emp IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant
      AND (end_date IS NULL OR end_date >= current_date)) THEN RAISE EXCEPTION 'Choose a current employee'; END IF;
  IF v_mgr IS NULL THEN
    v_mgr := CASE WHEN v_me IS NOT NULL AND EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND manager_id = v_me) THEN v_me
      ELSE (SELECT manager_id FROM hr.employees WHERE id = v_emp) END;
  END IF;
  IF v_mgr IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_mgr AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the manager for this 1:1'; END IF;
  IF v_mgr = v_emp THEN RAISE EXCEPTION 'A 1:1 needs two different people'; END IF;
  IF NOT v_hr AND NOT (v_mgr = v_me AND EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND manager_id = v_me)) THEN
    RAISE EXCEPTION 'You can start 1:1s with your own reports only' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.oo_series WHERE tenant_id = p_tenant AND manager_id = v_mgr AND employee_id = v_emp AND active) THEN
    RAISE EXCEPTION 'These two already have a 1:1 running';
  END IF;
  INSERT INTO hr.oo_series (tenant_id, manager_id, employee_id, cadence, next_on)
    VALUES (p_tenant, v_mgr, v_emp, v_cad, v_next) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Delete a series and everything in it. The manager only: HR ends a series by switching it off instead.
CREATE OR REPLACE FUNCTION hr.oo_series_delete(p_tenant uuid, p_series uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF hr.oo_role(p_tenant, p_series) <> 'manager' THEN RAISE EXCEPTION 'Only the manager can delete a 1:1 and its notes' USING ERRCODE = '42501'; END IF;
  DELETE FROM hr.oo_series WHERE id = p_series AND tenant_id = p_tenant;
END $$;

-- A series for its two people: meetings, open actions and the report's goals
CREATE OR REPLACE FUNCTION hr.oo_series_detail(p_tenant uuid, p_series uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_role(p_tenant, p_series); s hr.oo_series;
BEGIN
  SELECT * INTO s FROM hr.oo_series WHERE id = p_series;
  RETURN hr.oo_series_json(s, hr.rota_me(p_tenant)) || jsonb_build_object(
    'role', v_role,
    'meetings', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'meet_on', m.meet_on, 'status', m.status, 'mood', m.mood,
        'agenda', (SELECT count(*) FROM hr.oo_agenda_items a WHERE a.meeting_id = m.id),
        'actions', (SELECT count(*) FROM hr.oo_actions a WHERE a.meeting_id = m.id)) ORDER BY m.meet_on DESC)
      FROM hr.oo_meetings m WHERE m.series_id = s.id), '[]'::jsonb),
    'open_actions_list', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'owner_id', a.action_owner,
        'owner', hr.person_name(a.action_owner), 'due_on', a.due_on, 'raised_on', m.meet_on) ORDER BY a.due_on NULLS LAST, a.created_at)
      FROM hr.oo_actions a JOIN hr.oo_meetings m ON m.id = a.meeting_id WHERE a.series_id = s.id AND NOT a.done), '[]'::jsonb)
  );
END $$;

-- Open the meeting for a date (default: the series' next date), creating it if needed
CREATE OR REPLACE FUNCTION hr.oo_meeting_open(p_tenant uuid, p_series uuid, p_date date DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_role(p_tenant, p_series); s hr.oo_series; v_date date; v_id uuid;
BEGIN
  SELECT * INTO s FROM hr.oo_series WHERE id = p_series;
  v_date := coalesce(p_date, s.next_on);
  IF v_date < current_date - 365 OR v_date > current_date + 400 THEN RAISE EXCEPTION 'Choose a date within the next year'; END IF;
  SELECT id INTO v_id FROM hr.oo_meetings WHERE series_id = s.id AND meet_on = v_date;
  IF v_id IS NULL THEN
    IF NOT s.active THEN RAISE EXCEPTION 'This 1:1 is switched off. Switch it on to plan a meeting'; END IF;
    INSERT INTO hr.oo_meetings (tenant_id, series_id, meet_on) VALUES (p_tenant, s.id, v_date) RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END $$;

-- One meeting. Private notes: only the caller's own. Actions: raised here, plus earlier ones still open (carried over).
CREATE OR REPLACE FUNCTION hr.oo_meeting_detail(p_tenant uuid, p_meeting uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); m hr.oo_meetings; s hr.oo_series;
BEGIN
  SELECT * INTO m FROM hr.oo_meetings WHERE id = p_meeting;
  SELECT * INTO s FROM hr.oo_series WHERE id = m.series_id;
  RETURN jsonb_build_object(
    'id', m.id, 'series_id', s.id, 'role', v_role, 'meet_on', m.meet_on, 'status', m.status, 'mood', m.mood,
    'shared_notes', m.shared_notes, 'held_at', m.held_at,
    'manager_id', s.manager_id, 'manager', hr.person_name(s.manager_id), 'employee_id', s.employee_id, 'employee', hr.person_name(s.employee_id),
    'private_note', (SELECT body FROM hr.oo_private_notes WHERE meeting_id = m.id AND author_id = auth.uid()),
    'agenda', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'topic', a.topic, 'body', a.body, 'discussed', a.discussed,
        'by', hr.member_name(a.added_by), 'mine', a.added_by = auth.uid()) ORDER BY a.created_at) FROM hr.oo_agenda_items a WHERE a.meeting_id = m.id), '[]'::jsonb),
    'actions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'owner_id', a.action_owner, 'owner', hr.person_name(a.action_owner),
        'due_on', a.due_on, 'done', a.done, 'done_at', a.done_at, 'carried', a.meeting_id <> m.id, 'raised_on', rm.meet_on,
        'overdue', NOT a.done AND a.due_on < current_date) ORDER BY a.meeting_id = m.id, rm.meet_on, a.created_at)
      FROM hr.oo_actions a JOIN hr.oo_meetings rm ON rm.id = a.meeting_id
      WHERE a.series_id = s.id AND (a.meeting_id = m.id OR (NOT a.done AND rm.meet_on < m.meet_on))), '[]'::jsonb),
    'goals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'title', g.title, 'status', g.status, 'due_date', g.due_date,
        'progress', hr.goal_progress(g.start_value, g.target_value, g.current_value),
        'linked', EXISTS (SELECT 1 FROM hr.oo_goal_links l WHERE l.meeting_id = m.id AND l.goal_id = g.id))
        ORDER BY g.due_date NULLS LAST, g.title)
      FROM hr.goals g WHERE g.employee_id = s.employee_id AND g.tenant_id = p_tenant
        AND (g.status NOT IN ('done', 'cancelled', 'completed') OR EXISTS (SELECT 1 FROM hr.oo_goal_links l WHERE l.meeting_id = m.id AND l.goal_id = g.id))), '[]'::jsonb)
  );
END $$;

-- Shared notes, pulse (the report only), and the date while still planned
CREATE OR REPLACE FUNCTION hr.oo_meeting_save(p_tenant uuid, p_meeting uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); m hr.oo_meetings; v_mood int; v_date date;
BEGIN
  SELECT * INTO m FROM hr.oo_meetings WHERE id = p_meeting FOR UPDATE;
  IF p_data ? 'shared_notes' THEN
    UPDATE hr.oo_meetings SET shared_notes = nullif(btrim(left(p_data->>'shared_notes', 20000)), ''), updated_at = now() WHERE id = m.id;
  END IF;
  IF p_data ? 'mood' THEN
    IF v_role <> 'report' THEN RAISE EXCEPTION 'Only the report gives the pulse rating' USING ERRCODE = '42501'; END IF;
    v_mood := hr.appraisal_rating(p_data->'mood');
    UPDATE hr.oo_meetings SET mood = v_mood, updated_at = now() WHERE id = m.id;
  END IF;
  IF p_data ? 'meet_on' THEN
    v_date := nullif(p_data->>'meet_on', '')::date;
    IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the meeting date'; END IF;
    IF v_date <> m.meet_on THEN
      IF m.status = 'held' THEN RAISE EXCEPTION 'This meeting is already marked as held'; END IF;
      IF EXISTS (SELECT 1 FROM hr.oo_meetings WHERE series_id = m.series_id AND meet_on = v_date) THEN RAISE EXCEPTION 'There is already a meeting on that date'; END IF;
      UPDATE hr.oo_meetings SET meet_on = v_date, updated_at = now() WHERE id = m.id;
      UPDATE hr.oo_series SET next_on = v_date, updated_at = now() WHERE id = m.series_id AND next_on = m.meet_on;
    END IF;
  END IF;
END $$;

-- Mark a meeting held (moves the series' next date on by the cadence), or cancelled
CREATE OR REPLACE FUNCTION hr.oo_meeting_status(p_tenant uuid, p_meeting uuid, p_status text)
RETURNS date LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); m hr.oo_meetings; s hr.oo_series; v_next date;
BEGIN
  IF p_status NOT IN ('planned', 'held', 'cancelled') THEN RAISE EXCEPTION 'Unknown meeting status'; END IF;
  SELECT * INTO m FROM hr.oo_meetings WHERE id = p_meeting FOR UPDATE;
  SELECT * INTO s FROM hr.oo_series WHERE id = m.series_id FOR UPDATE;
  IF p_status = 'held' AND m.meet_on > current_date THEN RAISE EXCEPTION 'A meeting can be marked held on the day or after'; END IF;
  UPDATE hr.oo_meetings SET status = p_status, held_at = CASE WHEN p_status = 'held' THEN coalesce(held_at, now()) END, updated_at = now() WHERE id = m.id;
  v_next := s.next_on;
  IF p_status IN ('held', 'cancelled') AND s.next_on <= m.meet_on THEN
    v_next := (m.meet_on + hr.oo_step(s.cadence))::date;
    WHILE v_next < current_date LOOP v_next := (v_next + hr.oo_step(s.cadence))::date; END LOOP;
    UPDATE hr.oo_series SET next_on = v_next, updated_at = now() WHERE id = s.id;
  END IF;
  RETURN v_next;
END $$;

-- Delete a meeting: a planned or cancelled one by either person, a held one by the manager only
CREATE OR REPLACE FUNCTION hr.oo_meeting_delete(p_tenant uuid, p_meeting uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting);
BEGIN
  IF v_role <> 'manager' AND (SELECT status FROM hr.oo_meetings WHERE id = p_meeting) = 'held' THEN
    RAISE EXCEPTION 'Only the manager can delete a meeting that was held' USING ERRCODE = '42501';
  END IF;
  DELETE FROM hr.oo_meetings WHERE id = p_meeting;
END $$;

-- Agenda: either person adds; the author edits or removes their own; either ticks an item as discussed
CREATE OR REPLACE FUNCTION hr.oo_agenda_save(p_tenant uuid, p_meeting uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); v_id uuid := nullif(p_data->>'id', '')::uuid; a hr.oo_agenda_items;
  v_topic text := coalesce(nullif(p_data->>'topic', ''), 'other'); v_body text := nullif(btrim(left(p_data->>'body', 2000)), '');
BEGIN
  IF v_topic NOT IN ('wellbeing', 'priorities', 'blockers', 'growth', 'feedback', 'other') THEN RAISE EXCEPTION 'Unknown topic'; END IF;
  IF v_id IS NULL THEN
    IF v_body IS NULL THEN RAISE EXCEPTION 'Write the talking point'; END IF;
    IF (SELECT count(*) FROM hr.oo_agenda_items WHERE meeting_id = p_meeting) >= 100 THEN RAISE EXCEPTION 'This agenda is full'; END IF;
    INSERT INTO hr.oo_agenda_items (tenant_id, meeting_id, topic, body) VALUES (p_tenant, p_meeting, v_topic, v_body) RETURNING id INTO v_id;
    RETURN v_id;
  END IF;
  SELECT * INTO a FROM hr.oo_agenda_items WHERE id = v_id AND meeting_id = p_meeting FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That talking point was not found'; END IF;
  IF p_data ? 'discussed' THEN
    UPDATE hr.oo_agenda_items SET discussed = coalesce((p_data->>'discussed')::boolean, false) WHERE id = a.id;
  END IF;
  IF p_data ? 'body' OR p_data ? 'topic' THEN
    IF a.added_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Only the person who added a talking point can change it' USING ERRCODE = '42501'; END IF;
    IF v_body IS NULL THEN RAISE EXCEPTION 'Write the talking point'; END IF;
    UPDATE hr.oo_agenda_items SET topic = v_topic, body = v_body WHERE id = a.id;
  END IF;
  RETURN a.id;
END $$;

CREATE OR REPLACE FUNCTION hr.oo_agenda_delete(p_tenant uuid, p_item uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a hr.oo_agenda_items;
BEGIN
  SELECT * INTO a FROM hr.oo_agenda_items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That talking point was not found'; END IF;
  PERFORM hr.oo_meeting_role(p_tenant, a.meeting_id);
  IF a.added_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Only the person who added a talking point can remove it' USING ERRCODE = '42501'; END IF;
  DELETE FROM hr.oo_agenda_items WHERE id = a.id;
END $$;

-- The caller's own private note on a meeting. Empty text removes it.
CREATE OR REPLACE FUNCTION hr.oo_private_note_save(p_tenant uuid, p_meeting uuid, p_body text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); v_body text := nullif(btrim(left(p_body, 20000)), '');
BEGIN
  IF v_body IS NULL THEN
    DELETE FROM hr.oo_private_notes WHERE meeting_id = p_meeting AND author_id = auth.uid();
  ELSE
    INSERT INTO hr.oo_private_notes (meeting_id, author_id, tenant_id, body) VALUES (p_meeting, auth.uid(), p_tenant, v_body)
      ON CONFLICT (meeting_id, author_id) DO UPDATE SET body = excluded.body, updated_at = now();
  END IF;
END $$;

-- Agreed actions. p_data: id?, meeting_id (new ones), title, owner_id (manager or report), due_on, done
CREATE OR REPLACE FUNCTION hr.oo_action_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; a hr.oo_actions; s hr.oo_series; v_meeting uuid; v_owner uuid;
  v_title text; v_done boolean;
BEGIN
  IF v_id IS NOT NULL THEN
    SELECT * INTO a FROM hr.oo_actions WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That action was not found'; END IF;
    v_meeting := a.meeting_id;
  ELSE
    v_meeting := nullif(p_data->>'meeting_id', '')::uuid;
    IF v_meeting IS NULL THEN RAISE EXCEPTION 'Choose the meeting'; END IF;
  END IF;
  PERFORM hr.oo_meeting_role(p_tenant, v_meeting);
  SELECT s2.* INTO s FROM hr.oo_series s2 JOIN hr.oo_meetings m ON m.series_id = s2.id WHERE m.id = v_meeting;
  v_title := CASE WHEN p_data ? 'title' THEN nullif(btrim(left(p_data->>'title', 500)), '') ELSE a.title END;
  v_owner := CASE WHEN p_data ? 'owner_id' THEN nullif(p_data->>'owner_id', '')::uuid ELSE a.action_owner END;
  v_done := CASE WHEN p_data ? 'done' THEN coalesce((p_data->>'done')::boolean, false) ELSE coalesce(a.done, false) END;
  IF v_title IS NULL THEN RAISE EXCEPTION 'Write the action'; END IF;
  IF v_owner IS NULL OR v_owner NOT IN (s.manager_id, s.employee_id) THEN RAISE EXCEPTION 'The owner is one of the two people in the 1:1'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.oo_actions (tenant_id, series_id, meeting_id, title, action_owner, due_on, done, done_at)
      VALUES (p_tenant, s.id, v_meeting, v_title, v_owner, nullif(p_data->>'due_on', '')::date, v_done, CASE WHEN v_done THEN now() END)
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.oo_actions SET title = v_title, action_owner = v_owner,
      due_on = CASE WHEN p_data ? 'due_on' THEN nullif(p_data->>'due_on', '')::date ELSE due_on END,
      done = v_done, done_at = CASE WHEN v_done THEN coalesce(done_at, now()) END WHERE id = v_id;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION hr.oo_action_delete(p_tenant uuid, p_action uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_meeting uuid;
BEGIN
  SELECT meeting_id INTO v_meeting FROM hr.oo_actions WHERE id = p_action AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That action was not found'; END IF;
  PERFORM hr.oo_meeting_role(p_tenant, v_meeting);
  DELETE FROM hr.oo_actions WHERE id = p_action;
END $$;

-- Link or unlink one of the report's goals to a meeting
CREATE OR REPLACE FUNCTION hr.oo_goal_link(p_tenant uuid, p_meeting uuid, p_goal uuid, p_linked boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.oo_meeting_role(p_tenant, p_meeting); v_emp uuid;
BEGIN
  SELECT s.employee_id INTO v_emp FROM hr.oo_series s JOIN hr.oo_meetings m ON m.series_id = s.id WHERE m.id = p_meeting;
  IF p_linked THEN
    IF NOT EXISTS (SELECT 1 FROM hr.goals WHERE id = p_goal AND tenant_id = p_tenant AND employee_id = v_emp) THEN
      RAISE EXCEPTION 'That goal is not one of this person''s goals';
    END IF;
    INSERT INTO hr.oo_goal_links (meeting_id, goal_id, tenant_id) VALUES (p_meeting, p_goal, p_tenant) ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM hr.oo_goal_links WHERE meeting_id = p_meeting AND goal_id = p_goal;
  END IF;
END $$;

-- Daily: a bell reminder to both people the day before each 1:1 (planned meetings, and series due with no meeting yet)
CREATE OR REPLACE FUNCTION hr.oo_reminders()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int := 0; k int; r record;
BEGIN
  FOR r IN
    SELECT s.id AS series_id, s.tenant_id, s.manager_id, s.employee_id, d.meet_on, d.meeting_id
    FROM hr.oo_series s
    CROSS JOIN LATERAL (
      SELECT m.meet_on, m.id AS meeting_id FROM hr.oo_meetings m WHERE m.series_id = s.id AND m.status = 'planned' AND m.meet_on = current_date + 1
      UNION
      SELECT s.next_on, NULL::uuid WHERE s.next_on = current_date + 1
        AND NOT EXISTS (SELECT 1 FROM hr.oo_meetings m WHERE m.series_id = s.id AND m.meet_on = s.next_on)
    ) d
    WHERE s.active
  LOOP
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT r.tenant_id, e.user_id,
      left('1:1 tomorrow with ' || hr.person_name(CASE WHEN e.id = r.manager_id THEN r.employee_id ELSE r.manager_id END), 200),
      'Add anything you want to talk about to the shared agenda.',
      '/saas/hr/one-to-ones?series=' || r.series_id, 'oo-remind:' || r.series_id || ':' || r.meet_on || ':' || e.user_id
    FROM hr.employees e
    WHERE e.id IN (r.manager_id, r.employee_id) AND e.user_id IS NOT NULL
      AND EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = r.tenant_id AND tm.user_id = e.user_id)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    GET DIAGNOSTICS k = ROW_COUNT;
    n := n + k;
  END LOOP;
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION hr.oo_is_hr(uuid), hr.oo_role(uuid, uuid), hr.oo_meeting_role(uuid, uuid), hr.oo_step(text),
  hr.oo_series_json(hr.oo_series, uuid), hr.oo_reminders() FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.oo_overview(uuid), hr.oo_series_save(uuid, jsonb), hr.oo_series_delete(uuid, uuid),
  hr.oo_series_detail(uuid, uuid), hr.oo_meeting_open(uuid, uuid, date), hr.oo_meeting_detail(uuid, uuid),
  hr.oo_meeting_save(uuid, uuid, jsonb), hr.oo_meeting_status(uuid, uuid, text), hr.oo_meeting_delete(uuid, uuid),
  hr.oo_agenda_save(uuid, uuid, jsonb), hr.oo_agenda_delete(uuid, uuid), hr.oo_private_note_save(uuid, uuid, text),
  hr.oo_action_save(uuid, jsonb), hr.oo_action_delete(uuid, uuid), hr.oo_goal_link(uuid, uuid, uuid, boolean)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.oo_overview(uuid), hr.oo_series_save(uuid, jsonb), hr.oo_series_delete(uuid, uuid),
  hr.oo_series_detail(uuid, uuid), hr.oo_meeting_open(uuid, uuid, date), hr.oo_meeting_detail(uuid, uuid),
  hr.oo_meeting_save(uuid, uuid, jsonb), hr.oo_meeting_status(uuid, uuid, text), hr.oo_meeting_delete(uuid, uuid),
  hr.oo_agenda_save(uuid, uuid, jsonb), hr.oo_agenda_delete(uuid, uuid), hr.oo_private_note_save(uuid, uuid, text),
  hr.oo_action_save(uuid, jsonb), hr.oo_action_delete(uuid, uuid), hr.oo_goal_link(uuid, uuid, uuid, boolean)
  TO authenticated;

SELECT cron.unschedule('hr-one-to-one-reminders') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'hr-one-to-one-reminders');
SELECT cron.schedule('hr-one-to-one-reminders', '25 6 * * *', 'SELECT hr.oo_reminders()');
