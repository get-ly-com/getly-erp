-- 8670: custom fields on project tasks (ClickUp gap).
-- A project lead adds up to 20 fields to a project: text, number, date, dropdown, tick-box or
-- person. Values live on the task as one small JSON object keyed by field id, so tasks, boards
-- and exports carry them with no extra joins. Every value is checked on save.

CREATE TABLE IF NOT EXISTS projects.custom_fields (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  name text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('text', 'number', 'date', 'dropdown', 'checkbox', 'person')),
  options jsonb NOT NULL DEFAULT '[]'::jsonb,
  show_on_card boolean NOT NULL DEFAULT false,
  position integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS custom_fields_project_name ON projects.custom_fields (project_id, lower(name));
ALTER TABLE projects.custom_fields ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.custom_fields FROM anon, authenticated;

ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS custom jsonb NOT NULL DEFAULT '{}'::jsonb;

-- Code that builds a task row by hand can leave the value empty; make that mean "no values"
CREATE OR REPLACE FUNCTION projects.tasks_custom_default()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
  NEW.custom := coalesce(NEW.custom, '{}'::jsonb);
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS tasks_custom_default ON projects.tasks;
CREATE TRIGGER tasks_custom_default BEFORE INSERT ON projects.tasks
  FOR EACH ROW EXECUTE FUNCTION projects.tasks_custom_default();

-- Merge new values into a task's existing ones. null, blank text and an unticked box clear a value.
CREATE OR REPLACE FUNCTION projects.clean_custom(p_tenant uuid, p_project uuid, p_old jsonb, p_input jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v jsonb;
  f projects.custom_fields;
  v_key text;
  val jsonb;
  v_text text;
  v_person uuid;
BEGIN
  IF p_input IS NULL OR jsonb_typeof(p_input) <> 'object' THEN
    RAISE EXCEPTION 'The custom field values were not understood';
  END IF;
  -- values for fields that were deleted drop away on the next save
  SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) INTO v
  FROM jsonb_each(coalesce(p_old, '{}'::jsonb)) e
  WHERE EXISTS (SELECT 1 FROM projects.custom_fields c WHERE c.project_id = p_project AND c.id::text = e.key);

  FOR v_key, val IN SELECT * FROM jsonb_each(p_input) LOOP
    SELECT * INTO f FROM projects.custom_fields c
      WHERE c.project_id = p_project AND c.tenant_id = p_tenant AND c.id::text = v_key;
    IF NOT FOUND THEN RAISE EXCEPTION 'That field is not on this project'; END IF;
    IF jsonb_typeof(val) = 'null' OR (jsonb_typeof(val) = 'string' AND btrim(val #>> '{}') = '')
       OR (f.kind = 'checkbox' AND val = 'false'::jsonb) THEN
      v := v - v_key;
      CONTINUE;
    END IF;
    IF f.kind = 'text' THEN
      IF jsonb_typeof(val) <> 'string' THEN RAISE EXCEPTION 'Enter % as text', f.name; END IF;
      v_text := btrim(val #>> '{}');
      IF length(v_text) > 500 THEN RAISE EXCEPTION 'Keep % to 500 characters', f.name; END IF;
      v := v || jsonb_build_object(v_key, v_text);
    ELSIF f.kind = 'number' THEN
      v := v || jsonb_build_object(v_key, projects.num(val, f.name, -1000000000000, 1000000000000));
    ELSIF f.kind = 'date' THEN
      v := v || jsonb_build_object(v_key, projects.day(val, f.name)::text);
    ELSIF f.kind = 'dropdown' THEN
      IF jsonb_typeof(val) <> 'string' OR NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(f.options) o WHERE o->>'id' = val #>> '{}') THEN
        RAISE EXCEPTION 'Choose one of the options for %', f.name;
      END IF;
      v := v || jsonb_build_object(v_key, val #>> '{}');
    ELSIF f.kind = 'checkbox' THEN
      IF jsonb_typeof(val) <> 'boolean' THEN RAISE EXCEPTION 'Tick or untick %', f.name; END IF;
      v := v || jsonb_build_object(v_key, true);
    ELSE
      v_person := projects.uid(val);
      IF v_person IS NULL OR NOT projects.is_person(p_tenant, v_person) THEN
        RAISE EXCEPTION 'Choose a person from your team for %', f.name;
      END IF;
      v := v || jsonb_build_object(v_key, v_person::text);
    END IF;
  END LOOP;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION projects.clean_custom(uuid, uuid, jsonb, jsonb) FROM PUBLIC, anon, authenticated;

-- Add or change a field. The kind cannot change after it is made. Only the project lead may.
CREATE OR REPLACE FUNCTION projects.save_field(p_tenant uuid, p_project uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p projects.projects;
  f projects.custom_fields;
  v_name text;
  v_kind text;
  v_opts jsonb;
  v_removed text[];
  v_show boolean;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF NOT projects.leads(p) THEN RAISE EXCEPTION 'Only the project lead can change its fields'; END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO f FROM projects.custom_fields WHERE id = p_id AND project_id = p.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Field not found'; END IF;
  ELSIF (SELECT count(*) FROM projects.custom_fields WHERE project_id = p.id) >= 20 THEN
    RAISE EXCEPTION 'Use up to 20 fields on a project';
  END IF;

  v_name := CASE WHEN p_data ? 'name' OR p_id IS NULL THEN projects.txt(p_data->'name', 60, 'the field name') ELSE f.name END;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Give the field a name'; END IF;
  IF EXISTS (SELECT 1 FROM projects.custom_fields WHERE project_id = p.id AND lower(name) = lower(v_name)
      AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'A field called "%" is already on this project', v_name;
  END IF;
  v_kind := CASE WHEN p_id IS NULL THEN p_data->>'kind' ELSE f.kind END;
  IF v_kind IS NULL OR v_kind NOT IN ('text', 'number', 'date', 'dropdown', 'checkbox', 'person') THEN
    RAISE EXCEPTION 'Choose a field type';
  END IF;
  v_show := CASE WHEN p_data ? 'show_on_card' THEN coalesce((p_data->>'show_on_card')::boolean, false)
    ELSE coalesce(f.show_on_card, false) END;

  v_opts := CASE WHEN p_id IS NULL THEN '[]'::jsonb ELSE f.options END;
  IF v_kind = 'dropdown' AND (p_data ? 'options' OR p_id IS NULL) THEN
    IF jsonb_typeof(p_data->'options') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'options') NOT BETWEEN 1 AND 30 THEN
      RAISE EXCEPTION 'Give a dropdown 1 to 30 options';
    END IF;
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', coalesce(nullif(CASE WHEN jsonb_typeof(x) = 'object' THEN x->>'id' END, ''), substr(md5(gen_random_uuid()::text), 1, 8)),
        'label', btrim(CASE WHEN jsonb_typeof(x) = 'object' THEN x->>'label' ELSE x #>> '{}' END)) ORDER BY n), '[]'::jsonb)
      INTO v_opts FROM jsonb_array_elements(p_data->'options') WITH ORDINALITY y(x, n);
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_opts) o WHERE length(o->>'label') NOT BETWEEN 1 AND 60) THEN
      RAISE EXCEPTION 'Each option needs a label of up to 60 characters';
    END IF;
    IF (SELECT count(DISTINCT lower(o->>'label')) FROM jsonb_array_elements(v_opts) o) <> jsonb_array_length(v_opts)
       OR (SELECT count(DISTINCT o->>'id') FROM jsonb_array_elements(v_opts) o) <> jsonb_array_length(v_opts) THEN
      RAISE EXCEPTION 'Each option needs its own label';
    END IF;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO projects.custom_fields (tenant_id, project_id, name, kind, options, show_on_card, position)
      VALUES (p_tenant, p.id, v_name, v_kind, v_opts, v_show,
        coalesce((SELECT max(position) + 1 FROM projects.custom_fields WHERE project_id = p.id), 0))
      RETURNING * INTO f;
  ELSE
    -- tasks that held a removed option lose that value
    SELECT coalesce(array_agg(o->>'id'), '{}') INTO v_removed FROM jsonb_array_elements(f.options) o
      WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_opts) n WHERE n->>'id' = o->>'id');
    IF array_length(v_removed, 1) > 0 THEN
      UPDATE projects.tasks SET custom = custom - f.id::text
        WHERE project_id = p.id AND custom->>(f.id::text) = ANY (v_removed);
    END IF;
    UPDATE projects.custom_fields SET name = v_name, options = v_opts, show_on_card = v_show
      WHERE id = f.id RETURNING * INTO f;
  END IF;
  RETURN to_jsonb(f) - 'tenant_id';
END;
$$;

CREATE OR REPLACE FUNCTION projects.delete_field(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  f projects.custom_fields;
  p projects.projects;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO f FROM projects.custom_fields WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Field not found'; END IF;
  p := projects.get_project(p_tenant, f.project_id, true);
  IF NOT projects.leads(p) THEN RAISE EXCEPTION 'Only the project lead can change its fields'; END IF;
  UPDATE projects.tasks SET custom = custom - f.id::text WHERE project_id = p.id AND custom ? f.id::text;
  DELETE FROM projects.custom_fields WHERE id = f.id;
  RETURN jsonb_build_object('id', f.id);
END;
$$;

REVOKE ALL ON FUNCTION projects.save_field(uuid, uuid, uuid, jsonb), projects.delete_field(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.save_field(uuid, uuid, uuid, jsonb), projects.delete_field(uuid, uuid) TO authenticated;

-- Tasks save their values, and the project page loads the field list with the project.
-- Each patch fails loudly if its anchor is gone and is safe to run twice.
DO $$
DECLARE
  def text := pg_get_functiondef('projects.save_task(uuid, uuid, jsonb)'::regprocedure);
  a1 text := E'  IF st.is_done AND NOT coalesce(was_done, false) THEN';
  a2 text := 'blocked_by = k.blocked_by, position = k.position,';
BEGIN
  IF position('clean_custom' IN def) > 0 THEN RETURN; END IF;
  IF position(a1 IN def) = 0 OR position(a2 IN def) = 0 THEN RAISE EXCEPTION '8670: save_task anchor not found'; END IF;
  def := replace(def, a1,
    E'  IF p_data ? ''custom'' THEN\n'
    || E'    k.custom := projects.clean_custom(p_tenant, p.id, k.custom, p_data->''custom'');\n'
    || E'  END IF;\n' || a1);
  def := replace(def, a2, 'blocked_by = k.blocked_by, custom = coalesce(k.custom, ''{}''::jsonb), position = k.position,');
  EXECUTE def;
END $$;

DO $$
DECLARE
  def text := pg_get_functiondef('projects.project_detail(uuid, uuid)'::regprocedure);
  a text := E'    ''can_edit'', my_role <> ''viewer'',';
BEGIN
  IF position('custom_fields' IN def) > 0 THEN RETURN; END IF;
  IF position(a IN def) = 0 THEN RAISE EXCEPTION '8670: project_detail anchor not found'; END IF;
  def := replace(def, a,
    E'    ''fields'', coalesce((SELECT jsonb_agg(to_jsonb(c) - ''tenant_id'' ORDER BY c.position, c.name)\n'
    || E'      FROM projects.custom_fields c WHERE c.project_id = p.id), ''[]''::jsonb),\n' || a);
  EXECUTE def;
END $$;
