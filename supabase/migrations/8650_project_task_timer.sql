-- 8650: start/stop timer on project tasks (ClickUp gap).
-- One running timer per person per company, kept in the database so it survives reloads
-- and other devices. Stopping it logs the time through projects.log_time, so every rule
-- for typed-in time (day total, cancelled projects, billable rate, draft status) applies.
-- Starting a timer while another runs stops and logs the old one first.

CREATE TABLE IF NOT EXISTS projects.timers (
  tenant_id uuid NOT NULL,
  user_id uuid NOT NULL,
  task_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  started_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);
ALTER TABLE projects.timers ENABLE ROW LEVEL SECURITY;
-- No policies: only the SECURITY DEFINER functions below read or write it.
REVOKE ALL ON projects.timers FROM anon, authenticated;

-- The caller's running timer with its task and project, or NULL.
CREATE OR REPLACE FUNCTION projects.timer_json(p_tenant uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object('task_id', t.task_id, 'started_at', t.started_at,
    'task_title', k.title, 'project_id', k.project_id, 'project_name', p.name,
    'seconds', floor(extract(epoch FROM now() - t.started_at)))
  FROM projects.timers t
  JOIN projects.tasks k ON k.id = t.task_id
  JOIN projects.projects p ON p.id = k.project_id
  WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION projects.my_timer(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object('timer', projects.timer_json(p_tenant));
END;
$$;

CREATE OR REPLACE FUNCTION projects.stop_timer(p_tenant uuid, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  t projects.timers;
  k projects.tasks;
  v_hours numeric;
  v_entry jsonb;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.timers WHERE tenant_id = p_tenant AND user_id = auth.uid() RETURNING * INTO t;
  IF t.task_id IS NULL THEN RAISE EXCEPTION 'No timer is running'; END IF;
  SELECT * INTO k FROM projects.tasks WHERE id = t.task_id;
  v_hours := round(extract(epoch FROM now() - t.started_at) / 3600.0, 2);
  -- Under about half a minute: nothing worth logging.
  IF v_hours < 0.01 THEN
    RETURN jsonb_build_object('logged', false, 'hours', 0, 'timer', NULL);
  END IF;
  IF v_hours > 12 THEN
    RAISE EXCEPTION 'This timer ran for % hours, which looks forgotten. Log the real hours by hand, then discard the timer.', round(v_hours, 1);
  END IF;
  -- log_time checks the day total; if it refuses, the whole stop rolls back and the timer keeps running.
  v_entry := projects.log_time(p_tenant, NULL, jsonb_build_object(
    'project_id', k.project_id, 'task_id', k.id, 'hours', v_hours,
    'entry_date', (t.started_at AT TIME ZONE 'UTC')::date, 'note', nullif(btrim(coalesce(p_note, '')), '')));
  RETURN jsonb_build_object('logged', true, 'hours', v_hours, 'entry', v_entry, 'timer', NULL);
END;
$$;

CREATE OR REPLACE FUNCTION projects.start_timer(p_tenant uuid, p_task uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  k projects.tasks;
  p projects.projects;
  v_stopped jsonb;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  p := projects.get_project(p_tenant, k.project_id);
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'This project is cancelled, so time can''t be logged on it'; END IF;
  IF EXISTS (SELECT 1 FROM projects.timers WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    IF EXISTS (SELECT 1 FROM projects.timers WHERE tenant_id = p_tenant AND user_id = auth.uid() AND task_id = k.id) THEN
      RETURN jsonb_build_object('timer', projects.timer_json(p_tenant), 'stopped', NULL);
    END IF;
    v_stopped := projects.stop_timer(p_tenant, NULL);
  END IF;
  INSERT INTO projects.timers (tenant_id, user_id, task_id) VALUES (p_tenant, auth.uid(), k.id);
  RETURN jsonb_build_object('timer', projects.timer_json(p_tenant), 'stopped', v_stopped);
END;
$$;

CREATE OR REPLACE FUNCTION projects.discard_timer(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  DELETE FROM projects.timers WHERE tenant_id = p_tenant AND user_id = auth.uid();
  RETURN jsonb_build_object('timer', NULL);
END;
$$;

REVOKE ALL ON FUNCTION projects.timer_json(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION projects.my_timer(uuid), projects.stop_timer(uuid, text),
  projects.start_timer(uuid, uuid), projects.discard_timer(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.my_timer(uuid), projects.stop_timer(uuid, text),
  projects.start_timer(uuid, uuid), projects.discard_timer(uuid) TO authenticated;
