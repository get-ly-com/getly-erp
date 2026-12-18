-- 8760 Task relationships (wave 2): non-blocking "related to" and "duplicate of" links, plus merging
-- a duplicate into the task you keep. Separate from blocked_by and Gantt links.

CREATE TABLE IF NOT EXISTS projects.task_relations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  task_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  other_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('related', 'duplicate')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (task_id <> other_id)
);
-- One link per pair, whichever way round it was added
CREATE UNIQUE INDEX IF NOT EXISTS task_relations_pair_idx ON projects.task_relations (least(task_id, other_id), greatest(task_id, other_id));
CREATE INDEX IF NOT EXISTS task_relations_task_idx ON projects.task_relations (task_id);
CREATE INDEX IF NOT EXISTS task_relations_other_idx ON projects.task_relations (other_id);
ALTER TABLE projects.task_relations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.task_relations FROM anon, authenticated;

CREATE OR REPLACE FUNCTION projects.task_relations_of(p_tenant uuid, p_task uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Task not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind,
      -- "duplicate" reads differently from each end: this task copies the other, or the other copies this one
      'direction', CASE WHEN r.kind = 'related' THEN 'related' WHEN r.task_id = p_task THEN 'duplicate_of' ELSE 'has_duplicate' END,
      'task_id', o.id, 'title', o.title, 'project_id', o.project_id, 'is_done', s.is_done) ORDER BY r.created_at)
    FROM projects.task_relations r
    JOIN projects.tasks o ON o.id = CASE WHEN r.task_id = p_task THEN r.other_id ELSE r.task_id END
    JOIN projects.stages s ON s.id = o.stage_id
    WHERE r.tenant_id = p_tenant AND p_task IN (r.task_id, r.other_id)), '[]'::jsonb);
END $$;

-- p_kind 'duplicate' means p_task is a duplicate OF p_other
CREATE OR REPLACE FUNCTION projects.add_task_relation(p_tenant uuid, p_task uuid, p_other uuid, p_kind text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_kind IS NULL OR p_kind NOT IN ('related', 'duplicate') THEN RAISE EXCEPTION 'Choose related or duplicate'; END IF;
  IF p_task IS NULL OR p_other IS NULL OR p_task = p_other THEN RAISE EXCEPTION 'Choose a different task'; END IF;
  IF (SELECT count(*) FROM projects.tasks WHERE id IN (p_task, p_other) AND tenant_id = p_tenant) <> 2 THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF (SELECT count(*) FROM projects.task_relations WHERE p_task IN (task_id, other_id)) >= 50 THEN RAISE EXCEPTION 'A task can have up to 50 links'; END IF;
  IF EXISTS (SELECT 1 FROM projects.task_relations WHERE least(task_id, other_id) = least(p_task, p_other) AND greatest(task_id, other_id) = greatest(p_task, p_other)) THEN
    RAISE EXCEPTION 'These tasks are already linked';
  END IF;
  INSERT INTO projects.task_relations (tenant_id, task_id, other_id, kind, created_by) VALUES (p_tenant, p_task, p_other, p_kind, auth.uid());
  RETURN projects.task_relations_of(p_tenant, p_task);
END $$;

CREATE OR REPLACE FUNCTION projects.remove_task_relation(p_tenant uuid, p_relation uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.task_relations WHERE id = p_relation AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Link not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- Fold a duplicate into the task you keep. Same project only. Everything moves; the duplicate is removed.
CREATE OR REPLACE FUNCTION projects.merge_tasks(p_tenant uuid, p_keep uuid, p_dup uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE k projects.tasks; d projects.tasks; c int; t int; f int; s int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_keep IS NULL OR p_dup IS NULL OR p_keep = p_dup THEN RAISE EXCEPTION 'Choose two different tasks'; END IF;
  SELECT * INTO k FROM projects.tasks WHERE id = p_keep AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  SELECT * INTO d FROM projects.tasks WHERE id = p_dup AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF k.project_id <> d.project_id THEN RAISE EXCEPTION 'Tasks can only be merged within the same project'; END IF;
  IF k.parent_id = d.id OR d.parent_id = k.id THEN RAISE EXCEPTION 'A task cannot be merged into its own subtask or parent'; END IF;
  UPDATE projects.task_comments SET task_id = k.id WHERE task_id = d.id; GET DIAGNOSTICS c = ROW_COUNT;
  UPDATE projects.time_entries SET task_id = k.id WHERE task_id = d.id; GET DIAGNOSTICS t = ROW_COUNT;
  UPDATE projects.task_files SET task_id = k.id WHERE task_id = d.id; GET DIAGNOSTICS f = ROW_COUNT;
  UPDATE projects.tasks SET parent_id = k.id WHERE parent_id = d.id; GET DIAGNOSTICS s = ROW_COUNT;
  -- anything that waited on the duplicate now waits on the survivor
  UPDATE projects.tasks SET blocked_by = ARRAY(SELECT DISTINCT CASE WHEN b = d.id THEN k.id ELSE b END FROM unnest(blocked_by) b WHERE CASE WHEN b = d.id THEN k.id ELSE b END <> projects.tasks.id)
   WHERE d.id = ANY (blocked_by);
  UPDATE projects.meeting_actions SET task_id = k.id WHERE task_id = d.id;
  UPDATE projects.tasks SET assignees = ARRAY(SELECT DISTINCT unnest(k.assignees || d.assignees)), updated_at = now(),
    tags = ARRAY(SELECT DISTINCT unnest(k.tags || d.tags)) WHERE id = k.id;
  -- links of the duplicate move over unless they would point at the survivor itself or repeat one
  UPDATE projects.task_relations r SET task_id = k.id WHERE r.task_id = d.id AND r.other_id <> k.id
    AND NOT EXISTS (SELECT 1 FROM projects.task_relations x WHERE least(x.task_id, x.other_id) = least(k.id, r.other_id) AND greatest(x.task_id, x.other_id) = greatest(k.id, r.other_id));
  UPDATE projects.task_relations r SET other_id = k.id WHERE r.other_id = d.id AND r.task_id <> k.id
    AND NOT EXISTS (SELECT 1 FROM projects.task_relations x WHERE least(x.task_id, x.other_id) = least(k.id, r.task_id) AND greatest(x.task_id, x.other_id) = greatest(k.id, r.task_id));
  INSERT INTO projects.task_comments (tenant_id, task_id, author_id, body)
  VALUES (p_tenant, k.id, auth.uid(), format('Merged "%s" into this task: %s comments, %s time entries, %s files and %s subtasks moved here.', d.title, c, t, f, s));
  DELETE FROM projects.tasks WHERE id = d.id;
  RETURN jsonb_build_object('success', true, 'task_id', k.id, 'comments', c, 'time_entries', t, 'files', f, 'subtasks', s);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['task_relations_of(uuid,uuid)', 'add_task_relation(uuid,uuid,uuid,text)', 'remove_task_relation(uuid,uuid)', 'merge_tasks(uuid,uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
END $$;
