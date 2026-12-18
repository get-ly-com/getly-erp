-- 8700: ClickUp-parity wave 1 (A+B): saved views, bulk task updates, duplicate, move to project, convert.
-- New objects only; no live function is rewritten.

CREATE TABLE IF NOT EXISTS projects.saved_views (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 60),
  config jsonb NOT NULL DEFAULT '{}'::jsonb,
  shared boolean NOT NULL DEFAULT false,
  created_at timestamp without time zone NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.view_defaults (
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  view_id uuid NOT NULL REFERENCES projects.saved_views(id) ON DELETE CASCADE,
  PRIMARY KEY (project_id, user_id)
);
CREATE INDEX IF NOT EXISTS saved_views_project_idx ON projects.saved_views (project_id);
ALTER TABLE projects.saved_views ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.view_defaults ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.saved_views, projects.view_defaults FROM anon, authenticated;

-- Views I can see on a project: mine plus shared ones, and which one is my default
CREATE OR REPLACE FUNCTION projects.saved_views_list(p_tenant uuid, p_project uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE d uuid;
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  SELECT view_id INTO d FROM projects.view_defaults WHERE project_id = p_project AND user_id = auth.uid();
  RETURN jsonb_build_object('default_id', d, 'views', coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'config', v.config, 'shared', v.shared,
      'mine', v.owner_id = auth.uid(), 'owner_name', projects.person_name(p_tenant, v.owner_id)) ORDER BY v.created_at)
    FROM projects.saved_views v
    WHERE v.project_id = p_project AND v.tenant_id = p_tenant AND (v.owner_id = auth.uid() OR v.shared)), '[]'::jsonb));
END $f$;

CREATE OR REPLACE FUNCTION projects.saved_view_save(p_tenant uuid, p_project uuid, p_id uuid, p_name text, p_config jsonb, p_shared boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE v_id uuid; v_name text := btrim(coalesce(p_name, ''));
BEGIN
  PERFORM projects.require_editor(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  IF v_name = '' OR length(v_name) > 60 THEN RAISE EXCEPTION 'Name the view with up to 60 characters'; END IF;
  IF p_config IS NULL OR jsonb_typeof(p_config) <> 'object' OR length(p_config::text) > 4000 THEN
    RAISE EXCEPTION 'That view setup is not valid';
  END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.saved_views WHERE project_id = p_project AND owner_id = auth.uid()) >= 30 THEN
      RAISE EXCEPTION 'You can keep up to 30 saved views per project';
    END IF;
    INSERT INTO projects.saved_views (tenant_id, project_id, owner_id, name, config, shared)
      VALUES (p_tenant, p_project, auth.uid(), v_name, p_config, coalesce(p_shared, false)) RETURNING id INTO v_id;
  ELSE
    UPDATE projects.saved_views SET name = v_name, config = p_config, shared = coalesce(p_shared, false)
      WHERE id = p_id AND project_id = p_project AND tenant_id = p_tenant AND owner_id = auth.uid() RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'View not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END $f$;

CREATE OR REPLACE FUNCTION projects.saved_view_delete(p_tenant uuid, p_view uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.saved_views WHERE id = p_view AND tenant_id = p_tenant AND owner_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'View not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

-- Pin (or clear, with a null view) my default view on a project
CREATE OR REPLACE FUNCTION projects.saved_view_default(p_tenant uuid, p_project uuid, p_view uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  IF p_view IS NULL THEN
    DELETE FROM projects.view_defaults WHERE project_id = p_project AND user_id = auth.uid();
  ELSE
    IF NOT EXISTS (SELECT 1 FROM projects.saved_views WHERE id = p_view AND project_id = p_project
        AND tenant_id = p_tenant AND (owner_id = auth.uid() OR shared)) THEN
      RAISE EXCEPTION 'View not found';
    END IF;
    INSERT INTO projects.view_defaults (tenant_id, project_id, user_id, view_id)
      VALUES (p_tenant, p_project, auth.uid(), p_view)
      ON CONFLICT (project_id, user_id) DO UPDATE SET view_id = EXCLUDED.view_id;
  END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

-- B1: change up to 200 tasks at once. Reuses save_task / move_task / delete_task, so every
-- rule they enforce still applies, and the first task that fails undoes the whole batch.
CREATE OR REPLACE FUNCTION projects.bulk_update_tasks(p_tenant uuid, p_ids uuid[], p_action text, p_value jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE
  k projects.tasks; v_ids uuid[]; v_n int := 0; v_stage uuid; v_name text; v_list uuid[]; v_tags text[]; v_val jsonb := coalesce(p_value, '{}'::jsonb);
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_action IS NULL OR p_action NOT IN ('move','assign','unassign','priority','due_date','add_tags','remove_tags','delete') THEN
    RAISE EXCEPTION 'Choose what to change';
  END IF;
  IF jsonb_typeof(v_val) <> 'object' THEN RAISE EXCEPTION 'That change is not valid'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_ids FROM unnest(coalesce(p_ids, '{}')) x;
  IF cardinality(v_ids) = 0 THEN RAISE EXCEPTION 'Choose some tasks first'; END IF;
  IF cardinality(v_ids) > 200 THEN RAISE EXCEPTION 'Change up to 200 tasks at a time'; END IF;
  IF (SELECT count(*) FROM projects.tasks WHERE id = ANY (v_ids) AND tenant_id = p_tenant) <> cardinality(v_ids) THEN
    RAISE EXCEPTION 'One of the chosen tasks was not found';
  END IF;
  IF p_action IN ('assign','unassign') THEN
    IF jsonb_typeof(v_val->'user_ids') <> 'array' OR jsonb_array_length(v_val->'user_ids') NOT BETWEEN 1 AND 20 THEN
      RAISE EXCEPTION 'Choose up to 20 people';
    END IF;
    SELECT array_agg(DISTINCT projects.uid(x)) INTO v_list FROM jsonb_array_elements(v_val->'user_ids') x;
  ELSIF p_action IN ('add_tags','remove_tags') THEN
    IF jsonb_typeof(v_val->'tags') <> 'array' OR jsonb_array_length(v_val->'tags') NOT BETWEEN 1 AND 10 THEN
      RAISE EXCEPTION 'Choose up to 10 tags';
    END IF;
    SELECT array_agg(DISTINCT lower(btrim(x))) INTO v_tags FROM jsonb_array_elements_text(v_val->'tags') x WHERE btrim(x) <> '';
    IF v_tags IS NULL THEN RAISE EXCEPTION 'Choose up to 10 tags'; END IF;
  ELSIF p_action = 'move' THEN
    v_stage := projects.uid(v_val->'stage_id');
    SELECT lower(name) INTO v_name FROM projects.stages WHERE id = v_stage AND tenant_id = p_tenant;
    IF v_name IS NULL THEN RAISE EXCEPTION 'Choose a stage'; END IF;
  END IF;

  FOR k IN SELECT * FROM projects.tasks WHERE id = ANY (v_ids) ORDER BY project_id, position LOOP
    BEGIN
      IF p_action = 'delete' THEN
        PERFORM projects.delete_task(p_tenant, k.id);
      ELSIF p_action = 'move' THEN
        -- Same project: use the stage itself. Other project: the stage with the same name.
        SELECT id INTO v_stage FROM projects.stages
          WHERE project_id = k.project_id AND (id = projects.uid(v_val->'stage_id') OR lower(name) = v_name)
          ORDER BY (id = projects.uid(v_val->'stage_id')) DESC LIMIT 1;
        IF v_stage IS NULL THEN RAISE EXCEPTION 'This project has no stage called "%"', v_name; END IF;
        PERFORM projects.move_task(p_tenant, k.id, v_stage, NULL);
      ELSIF p_action = 'priority' THEN
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('priority', v_val->'priority'));
      ELSIF p_action = 'due_date' THEN
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('due_date', v_val->'due_date'));
      ELSIF p_action = 'assign' THEN
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('assignees', to_jsonb(ARRAY(
          SELECT DISTINCT a FROM unnest(k.assignees || v_list) a))));
      ELSIF p_action = 'unassign' THEN
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('assignees', to_jsonb(ARRAY(
          SELECT a FROM unnest(k.assignees) a WHERE a <> ALL (v_list)))));
      ELSIF p_action = 'add_tags' THEN
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('tags', to_jsonb(ARRAY(
          SELECT DISTINCT t FROM unnest(k.tags || v_tags) t))));
      ELSE
        PERFORM projects.save_task(p_tenant, k.id, jsonb_build_object('tags', to_jsonb(ARRAY(
          SELECT t FROM unnest(k.tags) t WHERE t <> ALL (v_tags)))));
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION '"%": %', k.title, SQLERRM;
    END;
    v_n := v_n + 1;
  END LOOP;
  RETURN jsonb_build_object('changed', v_n);
END $f$;

-- B2: duplicate a task with its checklist (all unticked) and its subtasks
CREATE OR REPLACE FUNCTION projects.duplicate_task(p_tenant uuid, p_task uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks; v_new uuid := gen_random_uuid(); s projects.tasks; v_pos int; v_subs int := 0;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF (SELECT status FROM projects.projects WHERE id = k.project_id) = 'cancelled' THEN
    RAISE EXCEPTION 'This project is cancelled. Reopen it to change its tasks.';
  END IF;
  SELECT coalesce(max(position) + 1, 0) INTO v_pos FROM projects.tasks WHERE stage_id = k.stage_id;
  INSERT INTO projects.tasks (id, tenant_id, project_id, stage_id, milestone_id, title, description, assignees, start_date,
      due_date, priority, tags, estimated_hours, checklist, blocked_by, position, created_by, parent_id)
    VALUES (v_new, p_tenant, k.project_id, k.stage_id, k.milestone_id, left('Copy of ' || k.title, 300), k.description, k.assignees,
      k.start_date, k.due_date, k.priority, k.tags, k.estimated_hours,
      coalesce((SELECT jsonb_agg(jsonb_set(x, '{done}', 'false'::jsonb)) FROM jsonb_array_elements(k.checklist) x), '[]'::jsonb),
      '{}', v_pos, auth.uid(), k.parent_id);
  IF k.parent_id IS NULL THEN
    FOR s IN SELECT * FROM projects.tasks WHERE parent_id = k.id ORDER BY position, created_at LOOP
      INSERT INTO projects.tasks (tenant_id, project_id, stage_id, milestone_id, title, description, assignees, start_date,
          due_date, priority, tags, estimated_hours, checklist, blocked_by, position, created_by, parent_id)
        VALUES (p_tenant, s.project_id, s.stage_id, s.milestone_id, s.title, s.description, s.assignees, s.start_date,
          s.due_date, s.priority, s.tags, s.estimated_hours,
          coalesce((SELECT jsonb_agg(jsonb_set(x, '{done}', 'false'::jsonb)) FROM jsonb_array_elements(s.checklist) x), '[]'::jsonb),
          '{}', s.position, auth.uid(), v_new);
      v_subs := v_subs + 1;
    END LOOP;
  END IF;
  RETURN jsonb_build_object('id', v_new, 'subtasks', v_subs);
END $f$;

-- B2: move a task (and its subtasks) to another project. Stages map by name; the first
-- stage is the fallback. Dependencies are dropped, comments, files and time stay.
CREATE OR REPLACE FUNCTION projects.move_task_to_project(p_tenant uuid, p_task uuid, p_project uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks; p projects.projects; ids uuid[]; t projects.tasks; v_stage uuid; v_old_name text; v_pos int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  p := projects.get_project(p_tenant, p_project);
  IF p.id = k.project_id THEN RAISE EXCEPTION 'The task is already in this project'; END IF;
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'That project is cancelled. Reopen it first.'; END IF;
  IF k.parent_id IS NOT NULL THEN RAISE EXCEPTION 'Make this subtask a task first, then move it'; END IF;
  ids := ARRAY[k.id] || ARRAY(SELECT id FROM projects.tasks WHERE parent_id = k.id);
  FOR t IN SELECT * FROM projects.tasks WHERE id = ANY (ids) ORDER BY (id <> k.id), position LOOP
    SELECT lower(name) INTO v_old_name FROM projects.stages WHERE id = t.stage_id;
    SELECT id INTO v_stage FROM projects.stages WHERE project_id = p.id
      ORDER BY (lower(name) = v_old_name) DESC, position, name LIMIT 1;
    IF v_stage IS NULL THEN RAISE EXCEPTION 'That project has no stages yet'; END IF;
    SELECT coalesce(max(position) + 1, 0) INTO v_pos FROM projects.tasks WHERE stage_id = v_stage;
    UPDATE projects.tasks SET project_id = p.id, stage_id = v_stage, milestone_id = NULL, blocked_by = '{}',
      position = v_pos, updated_at = now() WHERE id = t.id;
  END LOOP;
  UPDATE projects.tasks SET blocked_by = ARRAY(SELECT b FROM unnest(blocked_by) b WHERE b <> ALL (ids))
    WHERE project_id = k.project_id AND blocked_by && ids;
  UPDATE projects.time_entries SET project_id = p.id WHERE task_id = ANY (ids) AND invoice_id IS NULL;
  RETURN jsonb_build_object('id', k.id, 'project_id', p.id);
END $f$;

-- B2: a subtask becomes a task ('task'), or a task becomes a subtask of another task ('subtask')
CREATE OR REPLACE FUNCTION projects.convert_task(p_tenant uuid, p_task uuid, p_to text, p_parent uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks; par projects.tasks;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF p_to = 'task' THEN
    IF k.parent_id IS NULL THEN RAISE EXCEPTION 'This is already a task'; END IF;
    UPDATE projects.tasks SET parent_id = NULL, updated_at = now() WHERE id = k.id;
  ELSIF p_to = 'subtask' THEN
    IF k.parent_id IS NOT NULL THEN RAISE EXCEPTION 'This is already a subtask'; END IF;
    SELECT * INTO par FROM projects.tasks WHERE id = p_parent AND tenant_id = p_tenant AND project_id = k.project_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a parent task on this project'; END IF;
    IF par.parent_id IS NOT NULL OR par.id = k.id THEN RAISE EXCEPTION 'Choose a task that is not itself a subtask'; END IF;
    IF EXISTS (SELECT 1 FROM projects.tasks WHERE parent_id = k.id) THEN
      RAISE EXCEPTION 'This task has subtasks, so it cannot become one';
    END IF;
    UPDATE projects.tasks SET parent_id = par.id, blocked_by = '{}', updated_at = now() WHERE id = k.id;
    UPDATE projects.tasks SET blocked_by = array_remove(blocked_by, k.id) WHERE project_id = k.project_id AND k.id = ANY (blocked_by);
  ELSE
    RAISE EXCEPTION 'Choose task or subtask';
  END IF;
  RETURN jsonb_build_object('id', k.id);
END $f$;

DO $g$
DECLARE fn text;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'projects.saved_views_list(uuid,uuid)', 'projects.saved_view_save(uuid,uuid,uuid,text,jsonb,boolean)',
    'projects.saved_view_delete(uuid,uuid)', 'projects.saved_view_default(uuid,uuid,uuid)',
    'projects.bulk_update_tasks(uuid,uuid[],text,jsonb)', 'projects.duplicate_task(uuid,uuid)',
    'projects.move_task_to_project(uuid,uuid,uuid)', 'projects.convert_task(uuid,uuid,text,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', fn);
  END LOOP;
END $g$;
