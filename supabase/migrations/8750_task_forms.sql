-- 8750 Forms to tasks (wave 2): a form per project (internal for the team, or public by secret link).
-- Every submission becomes a task in a chosen stage, with an assignee rule, an alert and a log.
-- The public pages call public.project_form_get / public.project_form_submit with only the secret token.

CREATE TABLE IF NOT EXISTS projects.task_forms (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 150),
  description text CHECK (length(description) <= 2000),
  mode text NOT NULL DEFAULT 'internal' CHECK (mode IN ('internal', 'public')),
  token text UNIQUE CHECK (token ~ '^[0-9a-f]{64}$'),
  enabled boolean NOT NULL DEFAULT true,
  stage_id uuid REFERENCES projects.stages(id) ON DELETE SET NULL,
  assignee_id uuid,
  alert_people uuid[] NOT NULL DEFAULT '{}',
  ask_priority boolean NOT NULL DEFAULT false,
  ask_due boolean NOT NULL DEFAULT false,
  fields jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.form_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  form_id uuid NOT NULL REFERENCES projects.task_forms(id) ON DELETE CASCADE,
  task_id uuid REFERENCES projects.tasks(id) ON DELETE SET NULL,
  submitter text CHECK (length(submitter) <= 200),
  data jsonb NOT NULL,
  via text NOT NULL DEFAULT 'internal' CHECK (via IN ('internal', 'public')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS task_forms_project_idx ON projects.task_forms (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS form_submissions_form_idx ON projects.form_submissions (form_id, created_at DESC);
ALTER TABLE projects.task_forms ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.form_submissions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.task_forms, projects.form_submissions FROM anon, authenticated;

-- What a visitor may see of a form (never the tenant, people or stage ids)
CREATE OR REPLACE FUNCTION projects.form_public_json(f projects.task_forms)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT jsonb_build_object('name', f.name, 'description', f.description, 'fields', f.fields,
    'ask_priority', f.ask_priority, 'ask_due', f.ask_due);
$$;

CREATE OR REPLACE FUNCTION projects.form_admin_json(f projects.task_forms)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT to_jsonb(f) || jsonb_build_object(
    'submission_count', (SELECT count(*) FROM projects.form_submissions s WHERE s.form_id = f.id));
$$;

-- Check the answers and make the task. Used by both the team and public doors.
CREATE OR REPLACE FUNCTION projects.form_create_task(f projects.task_forms, p_data jsonb, p_submitter text, p_via text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p projects.projects;
  st projects.stages;
  fld jsonb; v text; title text; pr text := 'normal'; due date;
  lines text := ''; tid uuid := gen_random_uuid(); who uuid[];
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Fill in the form first'; END IF;
  SELECT * INTO p FROM projects.projects WHERE id = f.project_id AND tenant_id = f.tenant_id AND status NOT IN ('cancelled', 'done');
  IF NOT FOUND THEN RAISE EXCEPTION 'This form is not available'; END IF;
  title := projects.txt(p_data->'title', 300, 'the title');
  IF title IS NULL THEN RAISE EXCEPTION 'Give your request a title'; END IF;
  FOR fld IN SELECT * FROM jsonb_array_elements(f.fields) LOOP
    v := nullif(btrim(p_data->>(fld->>'key')), '');
    IF v IS NULL THEN
      IF coalesce((fld->>'required')::boolean, false) THEN RAISE EXCEPTION 'Please answer: %', fld->>'label'; END IF;
      CONTINUE;
    END IF;
    IF length(v) > 2000 THEN RAISE EXCEPTION 'Keep "%" to 2000 characters', fld->>'label'; END IF;
    IF fld->>'type' = 'number' AND v !~ '^-?\d{1,15}(\.\d{1,6})?$' THEN RAISE EXCEPTION '"%" must be a number', fld->>'label'; END IF;
    IF fld->>'type' = 'dropdown' AND NOT (fld->'options') @> to_jsonb(v) THEN RAISE EXCEPTION 'Choose one of the options for "%"', fld->>'label'; END IF;
    lines := lines || E'\n' || (fld->>'label') || ': ' || v;
  END LOOP;
  IF f.ask_priority AND nullif(p_data->>'priority', '') IS NOT NULL THEN
    pr := p_data->>'priority';
    IF pr NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose a priority'; END IF;
  END IF;
  IF f.ask_due THEN due := projects.day(p_data->'due_date', 'due'); END IF;
  SELECT * INTO st FROM projects.stages WHERE id = f.stage_id AND project_id = p.id;
  IF NOT FOUND THEN SELECT * INTO st FROM projects.stages WHERE project_id = p.id ORDER BY position, name LIMIT 1; END IF;
  IF st.id IS NULL THEN RAISE EXCEPTION 'This form is not available'; END IF;
  who := CASE WHEN f.assignee_id IS NOT NULL AND projects.is_person(f.tenant_id, f.assignee_id) THEN ARRAY[f.assignee_id] ELSE '{}' END;
  INSERT INTO projects.tasks (id, tenant_id, project_id, stage_id, title, description, assignees, priority, due_date, position, created_by)
  VALUES (tid, f.tenant_id, p.id, st.id, title,
    left(coalesce(projects.txt(p_data->'description', 10000, 'the description'), '') || lines
      || CASE WHEN p_submitter IS NOT NULL THEN E'\n\nSent by: ' || p_submitter ELSE '' END, 10000),
    who, pr, due, coalesce((SELECT max(position) + 1 FROM projects.tasks WHERE stage_id = st.id), 0), NULL);
  INSERT INTO projects.form_submissions (tenant_id, form_id, task_id, submitter, data, via)
  VALUES (f.tenant_id, f.id, tid, left(p_submitter, 200), p_data, p_via);
  PERFORM projects.notify_people(f.tenant_id, f.alert_people || who, 'New request: ' || title, f.name,
    '/dashboard/projects/' || p.id || '?task=' || tid, 'pm-form:' || tid);
  RETURN tid;
END $$;

CREATE OR REPLACE FUNCTION projects.save_form(p_tenant uuid, p_project uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p projects.projects; f projects.task_forms; v text; fld jsonb; keys text[] := '{}'; clean jsonb := '[]'::jsonb; ppl uuid[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.task_forms WHERE project_id = p.id) >= 20 THEN RAISE EXCEPTION 'A project can have up to 20 forms'; END IF;
    f.id := gen_random_uuid(); f.tenant_id := p_tenant; f.project_id := p.id; f.created_by := auth.uid();
    f.mode := 'internal'; f.enabled := true; f.alert_people := '{}'; f.ask_priority := false; f.ask_due := false; f.fields := '[]';
  ELSE
    SELECT * INTO f FROM projects.task_forms WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Form not found'; END IF;
  END IF;
  IF p_data ? 'name' OR p_id IS NULL THEN
    f.name := projects.txt(p_data->'name', 150, 'the form name');
    IF f.name IS NULL THEN RAISE EXCEPTION 'Give the form a name'; END IF;
  END IF;
  IF p_data ? 'description' THEN f.description := projects.txt(p_data->'description', 2000, 'the description'); END IF;
  IF p_data ? 'mode' THEN
    v := p_data->>'mode';
    IF v IS NULL OR v NOT IN ('internal', 'public') THEN RAISE EXCEPTION 'Choose who can use the form'; END IF;
    f.mode := v;
  END IF;
  IF p_data ? 'enabled' THEN f.enabled := coalesce((p_data->>'enabled')::boolean, true); END IF;
  IF p_data ? 'stage_id' THEN
    f.stage_id := projects.uid(p_data->'stage_id');
    IF f.stage_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.stages WHERE id = f.stage_id AND project_id = p.id) THEN
      RAISE EXCEPTION 'Choose a stage on this project';
    END IF;
  END IF;
  IF p_data ? 'assignee_id' THEN
    f.assignee_id := projects.uid(p_data->'assignee_id');
    IF f.assignee_id IS NOT NULL AND NOT projects.is_person(p_tenant, f.assignee_id) THEN RAISE EXCEPTION 'Choose people from your team'; END IF;
  END IF;
  IF p_data ? 'alert_people' THEN
    IF jsonb_typeof(p_data->'alert_people') <> 'array' OR jsonb_array_length(p_data->'alert_people') > 20 THEN RAISE EXCEPTION 'Choose up to 20 people to alert'; END IF;
    SELECT coalesce(array_agg(DISTINCT projects.uid(x)), '{}') INTO ppl FROM jsonb_array_elements(p_data->'alert_people') x;
    IF EXISTS (SELECT 1 FROM unnest(ppl) a WHERE NOT projects.is_person(p_tenant, a)) THEN RAISE EXCEPTION 'Choose people from your team'; END IF;
    f.alert_people := ppl;
  END IF;
  IF p_data ? 'ask_priority' THEN f.ask_priority := coalesce((p_data->>'ask_priority')::boolean, false); END IF;
  IF p_data ? 'ask_due' THEN f.ask_due := coalesce((p_data->>'ask_due')::boolean, false); END IF;
  IF p_data ? 'fields' THEN
    IF jsonb_typeof(p_data->'fields') <> 'array' OR jsonb_array_length(p_data->'fields') > 15 THEN RAISE EXCEPTION 'A form can have up to 15 extra questions'; END IF;
    FOR fld IN SELECT * FROM jsonb_array_elements(p_data->'fields') LOOP
      IF jsonb_typeof(fld) <> 'object' OR fld->>'type' NOT IN ('text', 'number', 'dropdown') THEN RAISE EXCEPTION 'Each question must be text, number or dropdown'; END IF;
      v := projects.txt(fld->'label', 120, 'the question');
      IF v IS NULL THEN RAISE EXCEPTION 'Give every question a label'; END IF;
      IF fld->>'type' = 'dropdown' AND (jsonb_typeof(fld->'options') <> 'array' OR jsonb_array_length(fld->'options') NOT BETWEEN 1 AND 30
         OR EXISTS (SELECT 1 FROM jsonb_array_elements(fld->'options') o WHERE jsonb_typeof(o) <> 'string' OR length(o #>> '{}') NOT BETWEEN 1 AND 100)) THEN
        RAISE EXCEPTION 'A dropdown needs 1 to 30 options';
      END IF;
      clean := clean || jsonb_build_array(jsonb_build_object('key', 'f' || (jsonb_array_length(clean) + 1), 'label', v, 'type', fld->>'type',
        'required', coalesce((fld->>'required')::boolean, false),
        'options', CASE WHEN fld->>'type' = 'dropdown' THEN fld->'options' ELSE '[]'::jsonb END));
    END LOOP;
    f.fields := clean;
  END IF;
  IF f.mode = 'public' AND (f.token IS NULL OR coalesce((p_data->>'new_link')::boolean, false)) THEN
    f.token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  ELSIF f.mode = 'internal' THEN f.token := NULL;
  END IF;
  IF p_id IS NULL THEN INSERT INTO projects.task_forms SELECT f.*;
  ELSE UPDATE projects.task_forms SET name = f.name, description = f.description, mode = f.mode, token = f.token, enabled = f.enabled,
    stage_id = f.stage_id, assignee_id = f.assignee_id, alert_people = f.alert_people, ask_priority = f.ask_priority,
    ask_due = f.ask_due, fields = f.fields WHERE id = f.id;
  END IF;
  SELECT * INTO f FROM projects.task_forms WHERE id = f.id;
  RETURN projects.form_admin_json(f);
END $$;

CREATE OR REPLACE FUNCTION projects.delete_form(p_tenant uuid, p_form uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.task_forms WHERE id = p_form AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Form not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION projects.forms_list(p_tenant uuid, p_project uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  RETURN coalesce((SELECT jsonb_agg(projects.form_admin_json(f) ORDER BY f.created_at)
    FROM projects.task_forms f WHERE f.tenant_id = p_tenant AND f.project_id = p_project), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.form_log(p_tenant uuid, p_form uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.task_forms WHERE id = p_form AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Form not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'task_id', s.task_id, 'task_title', t.title, 'submitter', s.submitter,
      'via', s.via, 'created_at', s.created_at, 'data', s.data) ORDER BY s.created_at DESC)
    FROM (SELECT * FROM projects.form_submissions WHERE form_id = p_form ORDER BY created_at DESC LIMIT 100) s
    LEFT JOIN projects.tasks t ON t.id = s.task_id), '[]'::jsonb);
END $$;

-- A team member fills in an internal (or public) form from inside the app
CREATE OR REPLACE FUNCTION projects.submit_form(p_tenant uuid, p_form uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE f projects.task_forms; tid uuid;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO f FROM projects.task_forms WHERE id = p_form AND tenant_id = p_tenant AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This form is not available'; END IF;
  tid := projects.form_create_task(f, p_data, projects.person_name(p_tenant, auth.uid()), 'internal');
  RETURN jsonb_build_object('success', true, 'task_id', tid);
END $$;

-- Public doors: only the secret token is known. Every miss looks the same.
CREATE OR REPLACE FUNCTION public.project_form_get(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE f projects.task_forms;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO f FROM projects.task_forms t WHERE t.token = p_token AND t.mode = 'public' AND t.enabled
    AND EXISTS (SELECT 1 FROM projects.projects p WHERE p.id = t.project_id AND p.status NOT IN ('cancelled', 'done'));
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN projects.form_public_json(f);
END $$;

CREATE OR REPLACE FUNCTION public.project_form_submit(p_token text, p_data jsonb, p_name text DEFAULT NULL, p_website text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE f projects.task_forms; who text := left(nullif(btrim(p_name), ''), 200);
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN jsonb_build_object('success', false, 'message', 'This form is not available'); END IF;
  SELECT * INTO f FROM projects.task_forms t WHERE t.token = p_token AND t.mode = 'public' AND t.enabled
    AND EXISTS (SELECT 1 FROM projects.projects p WHERE p.id = t.project_id AND p.status NOT IN ('cancelled', 'done'));
  IF NOT FOUND THEN RETURN jsonb_build_object('success', false, 'message', 'This form is not available'); END IF;
  -- Honeypot: a hidden box people never fill. Bots do, so they get a normal-looking answer and nothing is saved.
  IF nullif(btrim(p_website), '') IS NOT NULL THEN RETURN jsonb_build_object('success', true); END IF;
  -- Rate limit per form, so one link cannot flood the team
  IF (SELECT count(*) FROM projects.form_submissions WHERE form_id = f.id AND via = 'public' AND created_at > now() - interval '1 hour') >= 20
     OR (SELECT count(*) FROM projects.form_submissions WHERE form_id = f.id AND via = 'public' AND created_at > now() - interval '1 day') >= 100 THEN
    RETURN jsonb_build_object('success', false, 'message', 'Too many requests right now. Please try again later.');
  END IF;
  BEGIN
    PERFORM projects.form_create_task(f, p_data, who, 'public');
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('success', false, 'message', SQLERRM);
  END;
  RETURN jsonb_build_object('success', true);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['projects.form_public_json(projects.task_forms)', 'projects.form_admin_json(projects.task_forms)',
    'projects.form_create_task(projects.task_forms,jsonb,text,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['save_form(uuid,uuid,uuid,jsonb)', 'delete_form(uuid,uuid)', 'forms_list(uuid,uuid)', 'form_log(uuid,uuid)', 'submit_form(uuid,uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
  REVOKE ALL ON FUNCTION public.project_form_get(text) FROM PUBLIC;
  REVOKE ALL ON FUNCTION public.project_form_submit(text, jsonb, text, text) FROM PUBLIC;
  GRANT EXECUTE ON FUNCTION public.project_form_get(text) TO anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.project_form_submit(text, jsonb, text, text) TO anon, authenticated;
END $$;
