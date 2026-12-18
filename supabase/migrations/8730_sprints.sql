-- 8730 Sprints (wave 2): sprints per project, story points on tasks, planning, start/complete with rollover,
-- burndown, velocity, a rule-based suggestion and the real cost of a sprint from the timesheet.

ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS points numeric CHECK (points IS NULL OR (points >= 0 AND points <= 1000));

CREATE TABLE IF NOT EXISTS projects.sprints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  goal text CHECK (length(goal) <= 1000),
  start_date date NOT NULL,
  end_date date NOT NULL,
  status text NOT NULL DEFAULT 'planned' CHECK (status IN ('planned', 'active', 'completed')),
  committed_points numeric,
  completed_points numeric,
  capacity_hours numeric,
  started_at timestamptz,
  completed_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_date >= start_date)
);
CREATE INDEX IF NOT EXISTS sprints_project_idx ON projects.sprints (tenant_id, project_id, start_date);
ALTER TABLE projects.sprints ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.sprints FROM anon, authenticated;

ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS sprint_id uuid REFERENCES projects.sprints(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS tasks_sprint_idx ON projects.tasks (sprint_id) WHERE sprint_id IS NOT NULL;

-- Patch save_task so it accepts "points" (small additive change, safe to run twice)
DO $$
DECLARE
  def text;
  a1 text := '  IF p_data ? ''checklist'' THEN';
  a2 text := 'estimated_hours = k.estimated_hours, checklist = k.checklist,';
BEGIN
  def := pg_get_functiondef('projects.save_task(uuid,uuid,jsonb)'::regprocedure);
  IF position('wave2 points' IN def) > 0 THEN RETURN; END IF;
  IF (length(def) - length(replace(def, a1, ''))) / length(a1) <> 1 THEN RAISE EXCEPTION 'save_task anchor 1 missing'; END IF;
  IF (length(def) - length(replace(def, a2, ''))) / length(a2) <> 1 THEN RAISE EXCEPTION 'save_task anchor 2 missing'; END IF;
  def := replace(def, a1, '  -- wave2 points' || E'\n' || '  IF p_data ? ''points'' THEN k.points := projects.num(p_data->''points'', ''the story points'', 0, 1000); END IF;' || E'\n' || a1);
  def := replace(def, a2, 'estimated_hours = k.estimated_hours, points = k.points, checklist = k.checklist,');
  EXECUTE def;
END $$;

-- People-hours available to a project between two days (allocations first, else the people on its open tasks)
CREATE OR REPLACE FUNCTION projects.sprint_capacity(p_tenant uuid, p_project uuid, p_start date, p_end date)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  weeks numeric := greatest(1, p_end - p_start + 1) / 7.0;
  cap numeric;
BEGIN
  SELECT coalesce(sum(least(a.hours_per_week, coalesce(pe.weekly_hours, a.hours_per_week))), 0) INTO cap
    FROM projects.allocations a
    LEFT JOIN projects.people pe ON pe.tenant_id = a.tenant_id AND pe.user_id = a.user_id
   WHERE a.tenant_id = p_tenant AND a.project_id = p_project
     AND a.start_date <= p_end AND a.end_date >= p_start
     AND a.status NOT IN ('cancelled', 'rejected', 'declined');
  IF cap = 0 THEN
    SELECT coalesce(sum(pe.weekly_hours), 0) INTO cap
      FROM projects.people pe
     WHERE pe.tenant_id = p_tenant
       AND pe.user_id IN (SELECT DISTINCT unnest(t.assignees) FROM projects.tasks t
                           WHERE t.project_id = p_project AND t.tenant_id = p_tenant);
  END IF;
  RETURN round(cap * weeks, 1);
END $$;

CREATE OR REPLACE FUNCTION projects.sprint_json(p_tenant uuid, s projects.sprints)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  stats jsonb;
  hrs numeric;
  cost numeric;
BEGIN
  SELECT jsonb_build_object('task_count', count(*), 'points', coalesce(sum(t.points), 0),
           'done_points', coalesce(sum(t.points) FILTER (WHERE st.is_done), 0),
           'done_count', count(*) FILTER (WHERE st.is_done)) INTO stats
    FROM projects.tasks t JOIN projects.stages st ON st.id = t.stage_id WHERE t.sprint_id = s.id;
  SELECT coalesce(sum(e.hours), 0), coalesce(sum(e.hours * coalesce(pe.cost_rate, 0)), 0) INTO hrs, cost
    FROM projects.time_entries e
    LEFT JOIN projects.people pe ON pe.tenant_id = e.tenant_id AND pe.user_id = e.user_id
   WHERE e.tenant_id = p_tenant AND e.project_id = s.project_id AND e.entry_date BETWEEN s.start_date AND s.end_date;
  RETURN to_jsonb(s) || stats || jsonb_build_object(
    'capacity_hours', CASE WHEN s.status = 'completed' THEN s.capacity_hours
                           ELSE projects.sprint_capacity(p_tenant, s.project_id, s.start_date, s.end_date) END,
    'logged_hours', hrs, 'cost', round(cost, 2));
END $$;

CREATE OR REPLACE FUNCTION projects.save_sprint(p_tenant uuid, p_project uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p projects.projects;
  s projects.sprints;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.sprints WHERE project_id = p.id) >= 200 THEN
      RAISE EXCEPTION 'A project can have up to 200 sprints';
    END IF;
    s.id := gen_random_uuid(); s.tenant_id := p_tenant; s.project_id := p.id;
    s.status := 'planned'; s.created_by := auth.uid();
  ELSE
    SELECT * INTO s FROM projects.sprints WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
    IF s.status = 'completed' THEN RAISE EXCEPTION 'A completed sprint cannot be changed'; END IF;
  END IF;
  IF p_data ? 'name' OR p_id IS NULL THEN
    s.name := projects.txt(p_data->'name', 120, 'the sprint name');
    IF s.name IS NULL THEN RAISE EXCEPTION 'Give the sprint a name'; END IF;
  END IF;
  IF p_data ? 'goal' THEN s.goal := projects.txt(p_data->'goal', 1000, 'the goal'); END IF;
  IF p_data ? 'start_date' OR p_id IS NULL THEN s.start_date := projects.day(p_data->'start_date', 'start'); END IF;
  IF p_data ? 'end_date' OR p_id IS NULL THEN s.end_date := projects.day(p_data->'end_date', 'end'); END IF;
  IF s.start_date IS NULL OR s.end_date IS NULL THEN RAISE EXCEPTION 'Choose the start and end dates'; END IF;
  IF s.end_date < s.start_date THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF s.end_date - s.start_date > 120 THEN RAISE EXCEPTION 'A sprint can last up to 120 days'; END IF;
  IF p_id IS NULL THEN INSERT INTO projects.sprints SELECT s.*;
  ELSE UPDATE projects.sprints SET name = s.name, goal = s.goal, start_date = s.start_date, end_date = s.end_date WHERE id = s.id;
  END IF;
  SELECT * INTO s FROM projects.sprints WHERE id = s.id;
  RETURN projects.sprint_json(p_tenant, s);
END $$;

CREATE OR REPLACE FUNCTION projects.delete_sprint(p_tenant uuid, p_sprint uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s projects.sprints;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.sprints WHERE id = p_sprint AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
  IF s.status <> 'planned' THEN RAISE EXCEPTION 'Only a sprint that has not started can be deleted'; END IF;
  DELETE FROM projects.sprints WHERE id = s.id;
  RETURN jsonb_build_object('success', true);
END $$;

-- Planning screen data: sprints (not yet completed first), the backlog and the tasks already planned
CREATE OR REPLACE FUNCTION projects.sprint_board(p_tenant uuid, p_project uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE p projects.projects;
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  RETURN jsonb_build_object(
    'sprints', coalesce((SELECT jsonb_agg(projects.sprint_json(p_tenant, s) ORDER BY (s.status = 'completed'), s.start_date)
                           FROM projects.sprints s WHERE s.project_id = p.id AND s.tenant_id = p_tenant), '[]'::jsonb),
    'tasks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'points', t.points,
                'priority', t.priority, 'assignees', t.assignees, 'sprint_id', t.sprint_id,
                'is_done', st.is_done, 'stage', st.name) ORDER BY t.sprint_id NULLS FIRST, t.position, t.created_at)
              FROM (SELECT * FROM projects.tasks WHERE project_id = p.id AND tenant_id = p_tenant AND parent_id IS NULL
                      ORDER BY created_at LIMIT 1000) t
              JOIN projects.stages st ON st.id = t.stage_id
              LEFT JOIN projects.sprints sp ON sp.id = t.sprint_id
             WHERE (t.sprint_id IS NULL AND NOT st.is_done) OR sp.status IN ('planned', 'active')), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.assign_sprint(p_tenant uuid, p_tasks uuid[], p_sprint uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s projects.sprints;
  n integer;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_tasks IS NULL OR cardinality(p_tasks) = 0 OR cardinality(p_tasks) > 100 THEN
    RAISE EXCEPTION 'Choose between 1 and 100 tasks';
  END IF;
  IF p_sprint IS NOT NULL THEN
    SELECT * INTO s FROM projects.sprints WHERE id = p_sprint AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
    IF s.status = 'completed' THEN RAISE EXCEPTION 'That sprint is already completed'; END IF;
    IF EXISTS (SELECT 1 FROM projects.tasks t WHERE t.id = ANY (p_tasks) AND t.tenant_id = p_tenant AND t.project_id <> s.project_id) THEN
      RAISE EXCEPTION 'Tasks can only join a sprint of their own project';
    END IF;
  END IF;
  UPDATE projects.tasks SET sprint_id = p_sprint, updated_at = now()
   WHERE id = ANY (p_tasks) AND tenant_id = p_tenant AND parent_id IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'No tasks found'; END IF;
  RETURN jsonb_build_object('success', true, 'moved', n);
END $$;

CREATE OR REPLACE FUNCTION projects.start_sprint(p_tenant uuid, p_sprint uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s projects.sprints;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.sprints WHERE id = p_sprint AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
  IF s.status <> 'planned' THEN RAISE EXCEPTION 'This sprint has already started'; END IF;
  IF EXISTS (SELECT 1 FROM projects.sprints WHERE project_id = s.project_id AND status = 'active') THEN
    RAISE EXCEPTION 'Complete the running sprint first';
  END IF;
  UPDATE projects.sprints SET status = 'active', started_at = now(),
    committed_points = (SELECT coalesce(sum(points), 0) FROM projects.tasks WHERE sprint_id = s.id),
    capacity_hours = projects.sprint_capacity(p_tenant, s.project_id, s.start_date, s.end_date)
   WHERE id = s.id;
  SELECT * INTO s FROM projects.sprints WHERE id = s.id;
  RETURN projects.sprint_json(p_tenant, s);
END $$;

-- Finish a sprint. Unfinished tasks go to p_next (a sprint that has not finished) or back to the backlog.
CREATE OR REPLACE FUNCTION projects.complete_sprint(p_tenant uuid, p_sprint uuid, p_next uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s projects.sprints;
  nx projects.sprints;
  moved integer;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.sprints WHERE id = p_sprint AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
  IF s.status <> 'active' THEN RAISE EXCEPTION 'Only a running sprint can be completed'; END IF;
  IF p_next IS NOT NULL THEN
    SELECT * INTO nx FROM projects.sprints WHERE id = p_next AND tenant_id = p_tenant AND project_id = s.project_id;
    IF NOT FOUND OR nx.id = s.id OR nx.status = 'completed' THEN RAISE EXCEPTION 'Choose a sprint that has not finished'; END IF;
  END IF;
  UPDATE projects.sprints SET status = 'completed', completed_at = now(),
    committed_points = (SELECT coalesce(sum(points), 0) FROM projects.tasks WHERE sprint_id = s.id),
    completed_points = (SELECT coalesce(sum(t.points), 0) FROM projects.tasks t JOIN projects.stages st ON st.id = t.stage_id
                         WHERE t.sprint_id = s.id AND st.is_done)
   WHERE id = s.id;
  UPDATE projects.tasks t SET sprint_id = p_next, updated_at = now()
   WHERE t.sprint_id = s.id AND NOT EXISTS (SELECT 1 FROM projects.stages st WHERE st.id = t.stage_id AND st.is_done);
  GET DIAGNOSTICS moved = ROW_COUNT;
  SELECT * INTO s FROM projects.sprints WHERE id = s.id;
  RETURN jsonb_build_object('sprint', projects.sprint_json(p_tenant, s), 'moved', moved, 'moved_to', p_next);
END $$;

CREATE OR REPLACE FUNCTION projects.sprint_burndown(p_tenant uuid, p_sprint uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s projects.sprints;
  scope numeric;
  n integer;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO s FROM projects.sprints WHERE id = p_sprint AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sprint not found'; END IF;
  scope := CASE WHEN s.status = 'planned' THEN (SELECT coalesce(sum(points), 0) FROM projects.tasks WHERE sprint_id = s.id)
                ELSE coalesce(s.committed_points, 0) END;
  IF s.status = 'active' THEN
    scope := greatest(scope, (SELECT coalesce(sum(points), 0) FROM projects.tasks WHERE sprint_id = s.id));
  END IF;
  n := s.end_date - s.start_date;
  RETURN jsonb_build_object('scope', scope, 'days', coalesce((
    SELECT jsonb_agg(jsonb_build_object('day', d::date,
      'ideal', round(scope * (1 - CASE WHEN n = 0 THEN 1 ELSE (d::date - s.start_date)::numeric / n END), 1),
      'remaining', CASE WHEN d::date > current_date AND s.status <> 'completed' THEN NULL
        ELSE scope - (SELECT coalesce(sum(t.points), 0) FROM projects.tasks t
                       WHERE t.sprint_id = s.id AND t.done_at IS NOT NULL AND t.done_at::date <= d::date) END) ORDER BY d)
    FROM generate_series(s.start_date::timestamp, s.end_date::timestamp, interval '1 day') d), '[]'::jsonb));
END $$;

-- Velocity of finished sprints plus a plain rule-based suggestion for the next one
CREATE OR REPLACE FUNCTION projects.sprint_insights(p_tenant uuid, p_project uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p projects.projects;
  nxt projects.sprints;
  avg_vel numeric;
  avg_cap numeric;
  cap_now numeric;
  sug numeric;
  why text;
  d1 date; d2 date;
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  SELECT avg(completed_points), avg(nullif(capacity_hours, 0)) INTO avg_vel, avg_cap
    FROM (SELECT * FROM projects.sprints WHERE project_id = p.id AND status = 'completed'
           ORDER BY end_date DESC LIMIT 3) x;
  SELECT * INTO nxt FROM projects.sprints WHERE project_id = p.id AND status = 'planned' ORDER BY start_date LIMIT 1;
  d1 := coalesce(nxt.start_date, current_date);
  d2 := coalesce(nxt.end_date, current_date + 13);
  cap_now := projects.sprint_capacity(p_tenant, p.id, d1, d2);
  IF avg_vel IS NOT NULL THEN
    sug := round(avg_vel * CASE WHEN avg_cap > 0 AND cap_now > 0 THEN cap_now / avg_cap ELSE 1 END);
    why := format('Your last finished sprints averaged %s points.', round(avg_vel, 1))
      || CASE WHEN avg_cap > 0 AND cap_now > 0
           THEN format(' Team time for this sprint is %s%% of that, so plan about %s points.', round(cap_now / avg_cap * 100), sug)
           ELSE format(' Plan about %s points.', sug) END;
  ELSIF cap_now > 0 THEN
    sug := round(cap_now / 6);
    why := format('No finished sprint yet. With %s hours of team time and about 6 hours per point, plan about %s points.', cap_now, sug);
  ELSE
    why := 'Finish a sprint or set team hours to get a suggestion.';
  END IF;
  RETURN jsonb_build_object(
    'velocity', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'committed', s.committed_points,
        'completed', s.completed_points, 'cost', (projects.sprint_json(p_tenant, s)->>'cost')::numeric) ORDER BY s.end_date)
      FROM (SELECT * FROM projects.sprints WHERE project_id = p.id AND status = 'completed' ORDER BY end_date DESC LIMIT 12) s), '[]'::jsonb),
    'average_velocity', round(avg_vel, 1), 'capacity_hours', cap_now, 'suggested_points', sug, 'reason', why);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['sprint_capacity(uuid,uuid,date,date)', 'sprint_json(uuid,projects.sprints)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['save_sprint(uuid,uuid,uuid,jsonb)', 'delete_sprint(uuid,uuid)', 'sprint_board(uuid,uuid)',
    'assign_sprint(uuid,uuid[],uuid)', 'start_sprint(uuid,uuid)', 'complete_sprint(uuid,uuid,uuid)',
    'sprint_burndown(uuid,uuid)', 'sprint_insights(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
END $$;
