-- 8640: subtasks on project tasks (ClickUp gap).
-- A subtask is an ordinary task with parent_id set, so it keeps dates, people,
-- time logging and dependencies. One level only: a subtask cannot have subtasks.
-- Deleting a task deletes its subtasks.

ALTER TABLE projects.tasks
  ADD COLUMN IF NOT EXISTS parent_id uuid REFERENCES projects.tasks(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS tasks_parent_idx ON projects.tasks (parent_id) WHERE parent_id IS NOT NULL;

-- Patch the live function bodies at fixed anchors instead of re-typing them,
-- so later fixes made in the database are kept. Fails if an anchor is missing.
DO $mig$
DECLARE
  def text;
  anchor text;
BEGIN
  -- save_task: accept parent_id when creating a task.
  def := pg_get_functiondef('projects.save_task(uuid, uuid, jsonb)'::regprocedure);
  anchor := E'  IF p_data ? ''description'' THEN';
  IF position(anchor IN def) = 0 THEN RAISE EXCEPTION '8640: save_task anchor not found'; END IF;
  IF position('parent_id' IN def) = 0 THEN
    def := replace(def, anchor, $add$  IF p_id IS NULL AND projects.uid(p_data->'parent_id') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM projects.tasks t WHERE t.id = projects.uid(p_data->'parent_id') AND t.parent_id IS NOT NULL) THEN
      RAISE EXCEPTION 'A subtask cannot have its own subtasks';
    END IF;
    SELECT t.id INTO k.parent_id
      FROM projects.tasks t WHERE t.id = projects.uid(p_data->'parent_id') AND t.project_id = p.id;
    IF k.parent_id IS NULL THEN RAISE EXCEPTION 'Choose a parent task on this project'; END IF;
  END IF;
$add$ || anchor);
    EXECUTE def;
  END IF;

  -- delete_task: subtasks go with the parent, so clear them from other tasks' "waits on" too.
  def := pg_get_functiondef('projects.delete_task(uuid, uuid)'::regprocedure);
  anchor := E'  DELETE FROM projects.tasks WHERE id = k.id;';
  IF position(anchor IN def) = 0 THEN RAISE EXCEPTION '8640: delete_task anchor not found'; END IF;
  IF position('parent_id' IN def) = 0 THEN
    def := replace(def, anchor, $add$  UPDATE projects.tasks t SET blocked_by = ARRAY(
      SELECT b FROM unnest(t.blocked_by) b WHERE b NOT IN (SELECT s.id FROM projects.tasks s WHERE s.parent_id = k.id))
    WHERE t.project_id = k.project_id
      AND t.blocked_by && ARRAY(SELECT s.id FROM projects.tasks s WHERE s.parent_id = k.id);
$add$ || anchor);
    EXECUTE def;
  END IF;
END
$mig$;
