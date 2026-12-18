-- 8770 Project folders (wave 2): group projects in folders, two levels deep, with a progress and budget summary.

CREATE TABLE IF NOT EXISTS projects.folders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  parent_id uuid REFERENCES projects.folders(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 100),
  position integer NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE projects.folders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.folders FROM anon, authenticated;
ALTER TABLE projects.projects ADD COLUMN IF NOT EXISTS folder_id uuid REFERENCES projects.folders(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS projects_folder_idx ON projects.projects (folder_id) WHERE folder_id IS NOT NULL;

CREATE OR REPLACE FUNCTION projects.save_folder(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE fo projects.folders; par projects.folders; nm text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.folders WHERE tenant_id = p_tenant) >= 200 THEN RAISE EXCEPTION 'You can keep up to 200 folders'; END IF;
    fo.id := gen_random_uuid(); fo.tenant_id := p_tenant; fo.created_by := auth.uid(); fo.position := 0;
  ELSE
    SELECT * INTO fo FROM projects.folders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Folder not found'; END IF;
  END IF;
  IF p_data ? 'name' OR p_id IS NULL THEN
    nm := projects.txt(p_data->'name', 100, 'the folder name');
    IF nm IS NULL THEN RAISE EXCEPTION 'Give the folder a name'; END IF;
    fo.name := nm;
  END IF;
  IF p_data ? 'parent_id' OR p_id IS NULL THEN
    fo.parent_id := projects.uid(p_data->'parent_id');
    IF fo.parent_id IS NOT NULL THEN
      SELECT * INTO par FROM projects.folders WHERE id = fo.parent_id AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Folder not found'; END IF;
      IF par.parent_id IS NOT NULL THEN RAISE EXCEPTION 'Folders go two levels deep'; END IF;
      IF fo.parent_id = fo.id THEN RAISE EXCEPTION 'A folder cannot sit inside itself'; END IF;
      IF p_id IS NOT NULL AND EXISTS (SELECT 1 FROM projects.folders WHERE parent_id = fo.id) THEN RAISE EXCEPTION 'Folders go two levels deep'; END IF;
    END IF;
  END IF;
  IF p_id IS NULL THEN INSERT INTO projects.folders SELECT fo.*;
  ELSE UPDATE projects.folders SET name = fo.name, parent_id = fo.parent_id WHERE id = fo.id;
  END IF;
  RETURN to_jsonb(fo);
END $$;

-- Projects inside go up one level (to the parent folder, or out of folders)
CREATE OR REPLACE FUNCTION projects.delete_folder(p_tenant uuid, p_folder uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE fo projects.folders;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO fo FROM projects.folders WHERE id = p_folder AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Folder not found'; END IF;
  UPDATE projects.projects SET folder_id = fo.parent_id WHERE folder_id = fo.id;
  UPDATE projects.folders SET parent_id = NULL WHERE parent_id = fo.id;
  DELETE FROM projects.folders WHERE id = fo.id;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION projects.move_project_to_folder(p_tenant uuid, p_project uuid, p_folder uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  IF p_folder IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.folders WHERE id = p_folder AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Folder not found'; END IF;
  UPDATE projects.projects SET folder_id = p_folder WHERE id = p_project AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END $$;

-- Every folder with its projects' ids and a roll-up (a parent folder counts its sub-folders too)
CREATE OR REPLACE FUNCTION projects.folders_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', fo.id, 'name', fo.name, 'parent_id', fo.parent_id,
      'project_ids', coalesce((SELECT jsonb_agg(p.id) FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.folder_id = ANY (tr.ids)), '[]'::jsonb),
      'project_count', (SELECT count(*) FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.folder_id = ANY (tr.ids)),
      'budget', (SELECT coalesce(sum(p.budget_amount), 0) FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.folder_id = ANY (tr.ids)),
      'tasks_total', (SELECT count(*) FROM projects.tasks t JOIN projects.projects p ON p.id = t.project_id WHERE p.tenant_id = p_tenant AND p.folder_id = ANY (tr.ids) AND t.parent_id IS NULL),
      'tasks_done', (SELECT count(*) FROM projects.tasks t JOIN projects.stages s ON s.id = t.stage_id JOIN projects.projects p ON p.id = t.project_id
                      WHERE p.tenant_id = p_tenant AND p.folder_id = ANY (tr.ids) AND t.parent_id IS NULL AND s.is_done))
      ORDER BY fo.parent_id NULLS FIRST, fo.name)
    FROM projects.folders fo
    CROSS JOIN LATERAL (SELECT array_agg(q.x) AS ids FROM (SELECT fo.id AS x UNION ALL SELECT c.id FROM projects.folders c WHERE c.parent_id = fo.id) q) tr
    WHERE fo.tenant_id = p_tenant), '[]'::jsonb);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['save_folder(uuid,uuid,jsonb)', 'delete_folder(uuid,uuid)', 'move_project_to_folder(uuid,uuid,uuid)', 'folders_list(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
END $$;
