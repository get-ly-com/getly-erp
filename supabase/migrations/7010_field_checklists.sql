-- 7010: Step-by-step job checklists
--  Templates per job type: ordered steps of kind yes/no, number reading (unit, min, max), text, photo,
--  signature or choice. Steps can be required, and can show only when an earlier step's answer equals a value.
--  A new job whose type has a template gets its own copy (snapshot); older jobs can attach one on demand.
--  Readings out of range are flagged and owners/admins get a notification.
--  A job cannot be marked completed while a visible required step is unanswered, unless a manager
--  overrides with a reason (logged to field.job_events).
-- Jobs without a checklist copy are not affected. The older free-text field.jobs.checklist is untouched.

BEGIN;

-- ============================================================ Tables
CREATE TABLE IF NOT EXISTS field.checklist_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_type_id uuid NOT NULL REFERENCES field.job_types(id) ON DELETE CASCADE,
  active boolean NOT NULL DEFAULT true,
  updated_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (job_type_id)
);
CREATE INDEX IF NOT EXISTS checklist_templates_tenant_idx ON field.checklist_templates (tenant_id);

CREATE TABLE IF NOT EXISTS field.checklist_template_steps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  template_id uuid NOT NULL REFERENCES field.checklist_templates(id) ON DELETE CASCADE,
  position int NOT NULL CHECK (position BETWEEN 1 AND 100),
  label text NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 200),
  kind text NOT NULL CHECK (kind IN ('yes_no','number','text','photo','signature','choice')),
  required boolean NOT NULL DEFAULT false,
  unit text CHECK (unit IS NULL OR length(unit) <= 20),
  min_value numeric,
  max_value numeric,
  options text[] NOT NULL DEFAULT '{}' CHECK (cardinality(options) <= 20),
  show_if_step uuid REFERENCES field.checklist_template_steps(id) ON DELETE SET NULL,
  show_if_value text CHECK (show_if_value IS NULL OR length(show_if_value) <= 200),
  CHECK (min_value IS NULL OR max_value IS NULL OR max_value >= min_value),
  UNIQUE (template_id, position)
);

CREATE TABLE IF NOT EXISTS field.job_checklists (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  template_id uuid REFERENCES field.checklist_templates(id) ON DELETE SET NULL,
  override_reason text CHECK (override_reason IS NULL OR length(override_reason) <= 300),
  override_by uuid,
  override_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (job_id)
);
CREATE INDEX IF NOT EXISTS job_checklists_tenant_idx ON field.job_checklists (tenant_id);

CREATE TABLE IF NOT EXISTS field.job_checklist_steps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  checklist_id uuid NOT NULL REFERENCES field.job_checklists(id) ON DELETE CASCADE,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  source_step uuid,
  position int NOT NULL,
  label text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('yes_no','number','text','photo','signature','choice')),
  required boolean NOT NULL DEFAULT false,
  unit text,
  min_value numeric,
  max_value numeric,
  options text[] NOT NULL DEFAULT '{}',
  show_if_step uuid REFERENCES field.job_checklist_steps(id) ON DELETE SET NULL,
  show_if_value text,
  answer text CHECK (answer IS NULL OR length(answer) <= 2000),
  answer_number numeric,
  out_of_range boolean NOT NULL DEFAULT false,
  answered_by uuid,
  answered_at timestamptz,
  UNIQUE (checklist_id, position)
);
CREATE INDEX IF NOT EXISTS job_checklist_steps_job_idx ON field.job_checklist_steps (job_id, position);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['checklist_templates','checklist_template_steps','job_checklists','job_checklist_steps'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON field.%I FOR SELECT USING (field.is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM anon', t);
    EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t);
  END LOOP;
END $$;

-- ============================================================ Helpers
-- Copies the job type's template onto the job. Returns the checklist id, or NULL when there is no template.
CREATE OR REPLACE FUNCTION field.cl_copy(p_job uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  tpl field.checklist_templates;
  v_id uuid;
BEGIN
  SELECT * INTO j FROM field.jobs WHERE id = p_job;
  IF j.job_type_id IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO tpl FROM field.checklist_templates WHERE job_type_id = j.job_type_id AND active;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM field.checklist_template_steps WHERE template_id = tpl.id) THEN RETURN NULL; END IF;
  INSERT INTO field.job_checklists (tenant_id, job_id, template_id) VALUES (j.tenant_id, j.id, tpl.id)
  ON CONFLICT (job_id) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN NULL; END IF;

  INSERT INTO field.job_checklist_steps (tenant_id, checklist_id, job_id, source_step, position, label, kind, required, unit,
    min_value, max_value, options, show_if_value)
  SELECT j.tenant_id, v_id, j.id, s.id, s.position, s.label, s.kind, s.required, s.unit, s.min_value, s.max_value,
    s.options, s.show_if_value
  FROM field.checklist_template_steps s WHERE s.template_id = tpl.id;
  UPDATE field.job_checklist_steps d SET show_if_step = p.id
  FROM field.checklist_template_steps s, field.job_checklist_steps p
  WHERE d.checklist_id = v_id AND s.id = d.source_step AND s.show_if_step IS NOT NULL
    AND p.checklist_id = v_id AND p.source_step = s.show_if_step;
  RETURN v_id;
END $function$;
REVOKE ALL ON FUNCTION field.cl_copy(uuid) FROM PUBLIC, anon, authenticated;

-- Steps of a job's checklist with a "visible" flag. A step is visible when it has no condition, or its
-- earlier step is visible and answered with the given value (case is ignored).
CREATE OR REPLACE FUNCTION field.cl_steps(p_job uuid)
 RETURNS TABLE (step field.job_checklist_steps, visible boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r field.job_checklist_steps;
  shown uuid[] := '{}';
  parent field.job_checklist_steps;
  v boolean;
BEGIN
  FOR r IN SELECT * FROM field.job_checklist_steps WHERE job_id = p_job ORDER BY position LOOP
    IF r.show_if_step IS NULL THEN
      v := true;
    ELSE
      SELECT * INTO parent FROM field.job_checklist_steps WHERE id = r.show_if_step;
      v := parent.id = ANY (shown) AND lower(btrim(coalesce(parent.answer, ''))) = lower(btrim(coalesce(r.show_if_value, '')));
    END IF;
    IF v THEN shown := shown || r.id; END IF;
    step := r; visible := v;
    RETURN NEXT;
  END LOOP;
END $function$;
REVOKE ALL ON FUNCTION field.cl_steps(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION field.cl_missing(p_job uuid)
 RETURNS int
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT count(*)::int FROM field.cl_steps(p_job) x
  WHERE x.visible AND (x.step).required AND nullif(btrim(coalesce((x.step).answer, '')), '') IS NULL;
$function$;
REVOKE ALL ON FUNCTION field.cl_missing(uuid) FROM PUBLIC, anon, authenticated;

-- ============================================================ Triggers on jobs
CREATE OR REPLACE FUNCTION field.cl_on_job_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.job_type_id IS NOT NULL THEN
    PERFORM field.cl_copy(NEW.id);
  END IF;
  RETURN NULL;
END $function$;
DROP TRIGGER IF EXISTS checklist_on_job_insert ON field.jobs;
CREATE TRIGGER checklist_on_job_insert AFTER INSERT ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.cl_on_job_insert();

-- The guard: status 'completed' needs every visible required step answered, or a manager override.
CREATE OR REPLACE FUNCTION field.cl_completion_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  c field.job_checklists;
  n int;
BEGIN
  IF NEW.status <> 'completed' OR OLD.status = 'completed' THEN RETURN NEW; END IF;
  SELECT * INTO c FROM field.job_checklists WHERE job_id = NEW.id;
  IF NOT FOUND OR c.override_at IS NOT NULL THEN RETURN NEW; END IF;
  n := field.cl_missing(NEW.id);
  IF n > 0 THEN
    RAISE EXCEPTION 'Finish the checklist first: % required % left', n, CASE WHEN n = 1 THEN 'step is' ELSE 'steps are' END
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER IF EXISTS checklist_completion_guard ON field.jobs;
CREATE TRIGGER checklist_completion_guard BEFORE UPDATE OF status ON field.jobs
  FOR EACH ROW EXECUTE FUNCTION field.cl_completion_guard();

-- ============================================================ RPCs
-- All job types with their template steps (for the builder page)
CREATE OR REPLACE FUNCTION field.cl_templates(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object('job_types', coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', jt.id, 'name', jt.name, 'active', jt.active,
      'template_id', t.id, 'template_active', coalesce(t.active, false), 'updated_at', t.updated_at,
      'steps', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'id', s.id, 'position', s.position, 'label', s.label, 'kind', s.kind, 'required', s.required,
          'unit', s.unit, 'min_value', s.min_value, 'max_value', s.max_value, 'options', to_jsonb(s.options),
          'show_if_step', s.show_if_step, 'show_if_value', s.show_if_value) ORDER BY s.position)
        FROM field.checklist_template_steps s WHERE s.template_id = t.id), '[]'::jsonb))
      ORDER BY jt.active DESC, lower(jt.name))
    FROM field.job_types jt LEFT JOIN field.checklist_templates t ON t.job_type_id = jt.id
    WHERE jt.tenant_id = p_tenant), '[]'::jsonb));
END $function$;

-- Replaces a job type's steps. p_data: {active, steps:[{key,label,kind,required,unit,min_value,max_value,options,show_if_key,show_if_value}]}
-- "key" is any text the page uses to link a condition to an earlier step. Copies already on jobs do not change.
CREATE OR REPLACE FUNCTION field.cl_save_template(p_tenant uuid, p_job_type uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_tpl uuid;
  st jsonb;
  pos int := 0;
  v_kind text;
  v_label text;
  v_min numeric;
  v_max numeric;
  v_opts text[];
  v_parent uuid;
  v_new uuid;
  keys jsonb := '{}';
  steps jsonb := coalesce(p_data->'steps', '[]');
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.job_types WHERE id = p_job_type AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Job type not found';
  END IF;
  IF jsonb_typeof(steps) <> 'array' OR jsonb_array_length(steps) > 100 THEN
    RAISE EXCEPTION 'A checklist can have up to 100 steps';
  END IF;

  INSERT INTO field.checklist_templates (tenant_id, job_type_id, active)
  VALUES (p_tenant, p_job_type, coalesce((p_data->>'active')::boolean, true))
  ON CONFLICT (job_type_id) DO UPDATE SET active = EXCLUDED.active, updated_at = now(), updated_by = auth.uid()
  RETURNING id INTO v_tpl;
  DELETE FROM field.checklist_template_steps WHERE template_id = v_tpl;

  FOR st IN SELECT * FROM jsonb_array_elements(steps) LOOP
    pos := pos + 1;
    v_label := left(btrim(coalesce(st->>'label', '')), 200);
    v_kind := coalesce(nullif(st->>'kind', ''), 'yes_no');
    IF v_label = '' THEN RAISE EXCEPTION 'Step % needs a name', pos; END IF;
    IF v_kind NOT IN ('yes_no','number','text','photo','signature','choice') THEN
      RAISE EXCEPTION 'Step % has an unknown type', pos;
    END IF;
    v_min := CASE WHEN v_kind = 'number' THEN nullif(st->>'min_value', '')::numeric END;
    v_max := CASE WHEN v_kind = 'number' THEN nullif(st->>'max_value', '')::numeric END;
    IF v_min IS NOT NULL AND v_max IS NOT NULL AND v_max < v_min THEN
      RAISE EXCEPTION 'Step %: the highest value is below the lowest', pos;
    END IF;
    v_opts := CASE WHEN v_kind = 'choice' THEN ARRAY(
      SELECT DISTINCT ON (lower(btrim(x))) left(btrim(x), 100) FROM jsonb_array_elements_text(coalesce(st->'options', '[]')) x
      WHERE btrim(x) <> '') ELSE '{}' END;
    IF v_kind = 'choice' AND cardinality(v_opts) < 2 THEN
      RAISE EXCEPTION 'Step % needs at least two choices', pos;
    END IF;
    v_parent := NULL;
    IF nullif(st->>'show_if_key', '') IS NOT NULL THEN
      v_parent := (keys->>(st->>'show_if_key'))::uuid;
      IF v_parent IS NULL THEN RAISE EXCEPTION 'Step % can only depend on an earlier step', pos; END IF;
      IF nullif(btrim(coalesce(st->>'show_if_value', '')), '') IS NULL THEN
        RAISE EXCEPTION 'Step %: choose the answer that shows it', pos;
      END IF;
    END IF;
    INSERT INTO field.checklist_template_steps (tenant_id, template_id, position, label, kind, required, unit,
      min_value, max_value, options, show_if_step, show_if_value)
    VALUES (p_tenant, v_tpl, pos, v_label, v_kind, coalesce((st->>'required')::boolean, false),
      CASE WHEN v_kind = 'number' THEN left(nullif(btrim(coalesce(st->>'unit', '')), ''), 20) END,
      v_min, v_max, v_opts, v_parent,
      CASE WHEN v_parent IS NOT NULL THEN left(btrim(st->>'show_if_value'), 200) END)
    RETURNING id INTO v_new;
    keys := keys || jsonb_build_object(coalesce(nullif(st->>'key', ''), pos::text), v_new);
  END LOOP;
  RETURN field.cl_templates(p_tenant);
END $function$;

-- A job's checklist. Returns {checklist: null} when the job has none.
CREATE OR REPLACE FUNCTION field.cl_job(p_tenant uuid, p_job uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  c field.job_checklists;
  has_template boolean;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  SELECT * INTO c FROM field.job_checklists WHERE job_id = j.id;
  has_template := EXISTS (SELECT 1 FROM field.checklist_templates t WHERE t.job_type_id = j.job_type_id AND t.active
    AND EXISTS (SELECT 1 FROM field.checklist_template_steps s WHERE s.template_id = t.id));
  IF c.id IS NULL THEN
    RETURN jsonb_build_object('checklist', NULL, 'can_attach', has_template, 'job_status', j.status);
  END IF;
  RETURN jsonb_build_object(
    'job_status', j.status, 'can_attach', false,
    'checklist', jsonb_build_object(
      'id', c.id, 'missing', field.cl_missing(j.id),
      'override_reason', c.override_reason, 'override_at', c.override_at,
      'steps', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', (x.step).id, 'position', (x.step).position, 'label', (x.step).label, 'kind', (x.step).kind,
        'required', (x.step).required, 'unit', (x.step).unit, 'min_value', (x.step).min_value, 'max_value', (x.step).max_value,
        'options', to_jsonb((x.step).options), 'show_if_step', (x.step).show_if_step, 'show_if_value', (x.step).show_if_value,
        'answer', (x.step).answer, 'answer_number', (x.step).answer_number, 'out_of_range', (x.step).out_of_range,
        'answered_at', (x.step).answered_at, 'visible', x.visible) ORDER BY (x.step).position)
        FROM field.cl_steps(j.id) x), '[]'::jsonb)));
END $function$;

-- Adds the job type's checklist to a job that has none (e.g. a job made before the template existed)
CREATE OR REPLACE FUNCTION field.cl_attach(p_tenant uuid, p_job uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE j field.jobs;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This job is already %', j.status; END IF;
  IF EXISTS (SELECT 1 FROM field.job_checklists WHERE job_id = j.id) THEN RAISE EXCEPTION 'This job already has a checklist'; END IF;
  IF field.cl_copy(j.id) IS NULL THEN RAISE EXCEPTION 'This job type has no checklist yet'; END IF;
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (p_tenant, j.id, j.status, 'Checklist added');
  RETURN field.cl_job(p_tenant, j.id);
END $function$;

-- Saves one answer. Empty value clears it. yes_no takes yes/no; number takes a number; choice must be one of the options;
-- photo takes the stored file path; signature takes the signer's name; text takes any text.
CREATE OR REPLACE FUNCTION field.cl_answer(p_tenant uuid, p_step uuid, p_value text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  st field.job_checklist_steps;
  j field.jobs;
  v text := left(nullif(btrim(coalesce(p_value, '')), ''), 2000);
  num numeric;
  flag boolean := false;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO st FROM field.job_checklist_steps WHERE id = p_step AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Step not found'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = st.job_id;
  IF j.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This job is already %', j.status; END IF;

  IF v IS NOT NULL THEN
    IF st.kind = 'yes_no' THEN
      v := lower(v);
      IF v NOT IN ('yes', 'no') THEN RAISE EXCEPTION 'Answer yes or no'; END IF;
    ELSIF st.kind = 'number' THEN
      BEGIN
        num := v::numeric;
      EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION 'Enter a number';
      END;
      v := num::text;
      flag := (st.min_value IS NOT NULL AND num < st.min_value) OR (st.max_value IS NOT NULL AND num > st.max_value);
    ELSIF st.kind = 'choice' THEN
      SELECT o INTO v FROM unnest(st.options) o WHERE lower(o) = lower(v);
      IF v IS NULL THEN RAISE EXCEPTION 'Pick one of the choices'; END IF;
    END IF;
  END IF;

  UPDATE field.job_checklist_steps SET answer = v, answer_number = num, out_of_range = flag,
    answered_by = CASE WHEN v IS NULL THEN NULL ELSE auth.uid() END,
    answered_at = CASE WHEN v IS NULL THEN NULL ELSE now() END
  WHERE id = st.id;

  IF flag AND NOT st.out_of_range THEN
    INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (p_tenant, j.id, j.status, left('Reading out of range: ' || st.label || ' = ' || v || coalesce(' ' || st.unit, ''), 300));
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    SELECT p_tenant, m.user_id, 'Reading out of range on ' || field.label(j.number),
      left(st.label || ': ' || v || coalesce(' ' || st.unit, '') || ' (expected '
        || coalesce(st.min_value::text, 'any') || ' to ' || coalesce(st.max_value::text, 'any') || ')', 500),
      '/dashboard/field/jobs/' || j.id, 'field-cl-range:' || st.id || ':' || v, 'field'
    FROM public.tenant_members m
    WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin')
      AND NOT EXISTS (SELECT 1 FROM crm.notifications n WHERE n.user_id = m.user_id AND n.dedupe_key = 'field-cl-range:' || st.id || ':' || v);
  END IF;
  RETURN field.cl_job(p_tenant, j.id);
END $function$;

-- Manager lets the job close with steps still open. The reason is kept on the checklist and in the job's activity.
CREATE OR REPLACE FUNCTION field.cl_override(p_tenant uuid, p_job uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  v_reason text := left(nullif(btrim(coalesce(p_reason, '')), ''), 300);
  n int;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_reason IS NULL OR length(v_reason) < 5 THEN RAISE EXCEPTION 'Give a reason for skipping the checklist'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM field.job_checklists WHERE job_id = j.id) THEN RAISE EXCEPTION 'This job has no checklist'; END IF;
  n := field.cl_missing(j.id);
  UPDATE field.job_checklists SET override_reason = v_reason, override_by = auth.uid(), override_at = now() WHERE job_id = j.id;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, j.id, j.status, left('Checklist skipped by a manager (' || n || ' required left): ' || v_reason, 300));
  RETURN field.cl_job(p_tenant, j.id);
END $function$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.cl_templates(uuid)', 'field.cl_save_template(uuid,uuid,jsonb)', 'field.cl_job(uuid,uuid)',
    'field.cl_attach(uuid,uuid)', 'field.cl_answer(uuid,uuid,text)', 'field.cl_override(uuid,uuid,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

COMMIT;
