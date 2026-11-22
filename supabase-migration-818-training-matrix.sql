-- 818: Training matrix in HR (/saas/hr/learning/matrix). Rows are people, columns are required trainings, each cell is
-- in date, expiring within 60 days, expired, missing or not required.
-- Reuses the learning module: learning.courses (valid_months), learning.certificates (issued and expiry dates from
-- finished courses), learning.assignments (open training) and learning.assign / learning.record_completion.
-- Adds two tables:
--   learning.requirements      which training (an in-app course or a named outside certification) is required for
--                              everyone, a department, a job title or a workspace role, and how often it must be renewed.
--   learning.external_records  training done outside the app (first aid, forklift, food hygiene...) with provider,
--                              completion and expiry dates and an optional certificate link. Also used to record an
--                              in-app course that was taught in a classroom.
-- Expiry of a piece of evidence: its own expiry date, else its completion date plus the strictest renewal period of the
-- requirements that apply to that person, else it does not expire. The newest-lasting evidence wins.
-- Who: owners, admins and anyone Access lets manage HR see everyone, set requirements and record training. Every other
-- member sees only their own row.

CREATE TABLE IF NOT EXISTS learning.requirements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  course_id uuid REFERENCES learning.courses(id) ON DELETE CASCADE,          -- an in-app course, or
  training_name text CHECK (training_name IS NULL OR length(btrim(training_name)) BETWEEN 1 AND 160),  -- outside training
  applies_to text NOT NULL CHECK (applies_to IN ('everyone', 'department', 'job_title', 'role')),
  department_id uuid REFERENCES hr.departments(id) ON DELETE CASCADE,
  job_title text CHECK (job_title IS NULL OR length(btrim(job_title)) BETWEEN 1 AND 120),
  member_role text CHECK (member_role IS NULL OR member_role IN ('owner', 'admin', 'accountant', 'viewer')),
  renew_months int CHECK (renew_months IS NULL OR renew_months BETWEEN 1 AND 120),
  notes text CHECK (notes IS NULL OR length(notes) <= 1000),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((course_id IS NULL) <> (training_name IS NULL)),
  CHECK ((applies_to = 'everyone' AND department_id IS NULL AND job_title IS NULL AND member_role IS NULL)
      OR (applies_to = 'department' AND department_id IS NOT NULL AND job_title IS NULL AND member_role IS NULL)
      OR (applies_to = 'job_title' AND job_title IS NOT NULL AND department_id IS NULL AND member_role IS NULL)
      OR (applies_to = 'role' AND member_role IS NOT NULL AND department_id IS NULL AND job_title IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_learning_requirements ON learning.requirements (tenant_id,
  coalesce(course_id::text, lower(btrim(training_name))), applies_to,
  coalesce(department_id::text, lower(btrim(job_title)), member_role, ''));
CREATE INDEX IF NOT EXISTS idx_learning_requirements_course ON learning.requirements (course_id);
CREATE INDEX IF NOT EXISTS idx_learning_requirements_department ON learning.requirements (department_id);
CREATE INDEX IF NOT EXISTS idx_learning_requirements_created_by ON learning.requirements (created_by);

CREATE TABLE IF NOT EXISTS learning.external_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  course_id uuid REFERENCES learning.courses(id) ON DELETE SET NULL,
  course_name text NOT NULL CHECK (length(btrim(course_name)) BETWEEN 1 AND 160),
  provider text CHECK (provider IS NULL OR length(provider) <= 160),
  completed_on date NOT NULL,
  expires_on date,
  certificate_url text CHECK (certificate_url IS NULL OR (length(certificate_url) <= 1000 AND certificate_url ~* '^https?://')),
  notes text CHECK (notes IS NULL OR length(notes) <= 1000),
  recorded_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (expires_on IS NULL OR expires_on >= completed_on)
);
CREATE INDEX IF NOT EXISTS idx_learning_external_tenant ON learning.external_records (tenant_id, employee_id);
CREATE INDEX IF NOT EXISTS idx_learning_external_employee ON learning.external_records (employee_id, completed_on DESC);
CREATE INDEX IF NOT EXISTS idx_learning_external_course ON learning.external_records (course_id);
CREATE INDEX IF NOT EXISTS idx_learning_external_recorded_by ON learning.external_records (recorded_by);

ALTER TABLE learning.requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.external_records ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.requirements, learning.external_records FROM anon, authenticated;
DROP POLICY IF EXISTS tenant_rows ON learning.requirements;
CREATE POLICY tenant_rows ON learning.requirements FOR SELECT TO authenticated USING (hr.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON learning.external_records;
CREATE POLICY tenant_rows ON learning.external_records FOR SELECT TO authenticated USING (hr.can_see_employee(tenant_id, employee_id));
GRANT SELECT ON learning.requirements, learning.external_records TO authenticated;

-- 'manager' sees everyone and changes requirements and records; 'member' sees their own row
CREATE OR REPLACE FUNCTION learning.matrix_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'manager'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'manager'; END IF;
  RETURN 'member';
END $$;

CREATE OR REPLACE FUNCTION learning.require_matrix_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, learning.matrix_role(p_tenant) = 'manager', 'Only owners and admins can change training requirements and records');
END $$;

-- Column key of a requirement or record: 'c:<course id>' for in-app courses, 'x:<lower name>' for outside training
CREATE OR REPLACE FUNCTION learning.training_key(p_course uuid, p_name text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_course IS NOT NULL THEN 'c:' || p_course::text ELSE 'x:' || lower(btrim(coalesce(p_name, ''))) END;
$$;

-- The whole matrix: columns, people with a cell per column, stats, and (for managers) requirements and pick lists
CREATE OR REPLACE FUNCTION learning.matrix_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role text := learning.matrix_role(p_tenant);
  v_me uuid;
  v_today date := current_date;
  v_out jsonb;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see training');
  SELECT e.id INTO v_me FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() ORDER BY e.end_date NULLS FIRST LIMIT 1;

  WITH req AS (
    SELECT r.*, learning.training_key(r.course_id, r.training_name) AS key FROM learning.requirements r WHERE r.tenant_id = p_tenant
  ), cols AS (
    SELECT q.key, (array_agg(q.course_id))[1] AS course_id,
      coalesce(max(c.title), max(btrim(q.training_name))) AS name, max(c.status) AS course_status,
      max(c.valid_months) AS course_months, min(q.renew_months) AS renew_months, count(*) AS rules
    FROM req q LEFT JOIN learning.courses c ON c.id = q.course_id GROUP BY q.key
  ), ppl AS (
    SELECT e.id, e.first_name, e.last_name, e.job_title, e.department_id, d.name AS department, tm.role AS member_role
    FROM hr.employees e
    LEFT JOIN hr.departments d ON d.id = e.department_id
    LEFT JOIN public.tenant_members tm ON tm.tenant_id = e.tenant_id AND tm.user_id = e.user_id
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_today)
      AND (v_role = 'manager' OR e.id = v_me)
  ), need AS (
    SELECT p.id AS employee_id, q.key, min(q.renew_months) AS renew_months
    FROM ppl p JOIN req q ON q.applies_to = 'everyone'
      OR (q.applies_to = 'department' AND q.department_id = p.department_id)
      OR (q.applies_to = 'job_title' AND lower(btrim(q.job_title)) = lower(btrim(p.job_title)))
      OR (q.applies_to = 'role' AND q.member_role = p.member_role)
    GROUP BY 1, 2
  ), ev AS (
    SELECT p.id AS employee_id, k.key, 'certificate'::text AS source, x.id AS ref_id, x.issued_on AS done_on, x.expires_on,
      x.number AS label, NULL::text AS provider, NULL::text AS url
    FROM ppl p JOIN learning.certificates x ON x.employee_id = p.id AND x.tenant_id = p_tenant
    JOIN cols k ON k.course_id = x.course_id
    UNION ALL
    SELECT p.id, k.key, 'record', x.id, x.completed_on, x.expires_on, x.course_name, x.provider, x.certificate_url
    FROM ppl p JOIN learning.external_records x ON x.employee_id = p.id AND x.tenant_id = p_tenant
    JOIN cols k ON k.course_id = x.course_id OR k.key = learning.training_key(NULL, x.course_name)
  ), ev2 AS (
    SELECT e.*, coalesce(e.expires_on, CASE WHEN n.renew_months IS NOT NULL
      THEN (e.done_on + make_interval(months => n.renew_months))::date END) AS until
    FROM ev e LEFT JOIN need n ON n.employee_id = e.employee_id AND n.key = e.key
  ), best AS (
    SELECT DISTINCT ON (employee_id, key) * FROM ev2
    ORDER BY employee_id, key, until DESC NULLS FIRST, done_on DESC
  ), asg AS (
    SELECT DISTINCT ON (a.employee_id, a.course_id) a.employee_id, a.course_id, a.id, a.due_date
    FROM learning.assignments a WHERE a.tenant_id = p_tenant AND a.status = 'assigned'
    ORDER BY a.employee_id, a.course_id, a.due_date
  ), cells AS (
    SELECT p.id AS employee_id, k.key,
      CASE WHEN n.key IS NULL THEN 'not_required'
        WHEN b.ref_id IS NULL THEN 'missing'
        WHEN b.until IS NULL OR b.until > v_today + 60 THEN 'in_date'
        WHEN b.until >= v_today THEN 'expiring'
        ELSE 'expired' END AS state,
      b.source, b.ref_id, b.done_on, b.until, b.label, b.provider, b.url, a.id AS assignment_id, a.due_date
    FROM ppl p CROSS JOIN cols k
    LEFT JOIN need n ON n.employee_id = p.id AND n.key = k.key
    LEFT JOIN best b ON b.employee_id = p.id AND b.key = k.key
    LEFT JOIN asg a ON a.employee_id = p.id AND a.course_id = k.course_id
  ), st AS (
    SELECT count(*) FILTER (WHERE state <> 'not_required') AS required,
      count(*) FILTER (WHERE state IN ('in_date', 'expiring')) AS compliant,
      count(*) FILTER (WHERE state = 'in_date') AS in_date,
      count(*) FILTER (WHERE state = 'expiring') AS expiring,
      count(*) FILTER (WHERE state = 'expired') AS expired,
      count(*) FILTER (WHERE state = 'missing') AS missing
    FROM cells
  )
  SELECT jsonb_build_object(
    'role', v_role,
    'me', v_me,
    'today', v_today,
    'columns', coalesce((SELECT jsonb_agg(jsonb_build_object('key', k.key, 'course_id', k.course_id, 'name', k.name,
        'in_app', k.course_id IS NOT NULL, 'course_status', k.course_status,
        'renew_months', coalesce(k.renew_months, k.course_months), 'rules', k.rules) ORDER BY lower(k.name)) FROM cols k), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', p.id, 'name', btrim(p.first_name || ' ' || p.last_name),
        'job_title', p.job_title, 'department_id', p.department_id, 'department', p.department, 'role', p.member_role, 'is_me', p.id = v_me,
        'cells', coalesce((SELECT jsonb_object_agg(c.key, jsonb_strip_nulls(jsonb_build_object('state', c.state, 'source', c.source,
            'ref_id', c.ref_id, 'done_on', c.done_on, 'expires_on', c.until, 'label', c.label, 'provider', c.provider, 'url', c.url,
            'assignment_id', c.assignment_id, 'due_date', c.due_date)))
          FROM cells c WHERE c.employee_id = p.id), '{}'::jsonb))
        ORDER BY lower(p.first_name), lower(p.last_name)) FROM ppl p), '[]'::jsonb),
    'stats', (SELECT jsonb_build_object('required', required, 'compliant', compliant, 'in_date', in_date, 'expiring', expiring,
        'expired', expired, 'missing', missing,
        'compliance_pct', CASE WHEN required > 0 THEN round(100.0 * compliant / required) END) FROM st),
    'requirements', CASE WHEN v_role = 'manager' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'key', q.key,
        'course_id', q.course_id, 'training_name', q.training_name, 'name', coalesce(c.title, q.training_name),
        'applies_to', q.applies_to, 'department_id', q.department_id, 'department', d.name, 'job_title', q.job_title,
        'member_role', q.member_role, 'renew_months', q.renew_months, 'course_months', c.valid_months, 'notes', q.notes,
        'people', (SELECT count(*) FROM ppl p WHERE q.applies_to = 'everyone'
            OR (q.applies_to = 'department' AND q.department_id = p.department_id)
            OR (q.applies_to = 'job_title' AND lower(btrim(q.job_title)) = lower(btrim(p.job_title)))
            OR (q.applies_to = 'role' AND q.member_role = p.member_role)))
        ORDER BY lower(coalesce(c.title, q.training_name)), q.applies_to)
      FROM req q LEFT JOIN learning.courses c ON c.id = q.course_id LEFT JOIN hr.departments d ON d.id = q.department_id), '[]'::jsonb)
      ELSE '[]'::jsonb END,
    'departments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) ORDER BY lower(d.name))
      FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'job_titles', coalesce((SELECT jsonb_agg(t ORDER BY lower(t)) FROM (SELECT DISTINCT btrim(e.job_title) AS t FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND v_role = 'manager' AND nullif(btrim(e.job_title), '') IS NOT NULL
        AND (e.end_date IS NULL OR e.end_date >= v_today)) x), '[]'::jsonb),
    'courses', CASE WHEN v_role = 'manager' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title,
        'status', c.status, 'valid_months', c.valid_months, 'default_due_days', c.default_due_days) ORDER BY lower(c.title))
      FROM learning.courses c WHERE c.tenant_id = p_tenant AND c.status <> 'archived'), '[]'::jsonb) ELSE '[]'::jsonb END
  ) INTO v_out;
  RETURN v_out;
END $$;

-- Every certificate and outside record of one person (managers: anyone; members: themselves)
CREATE OR REPLACE FUNCTION learning.get_training_history(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := learning.matrix_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see training');
  IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant
      AND (v_role = 'manager' OR e.user_id = auth.uid())) THEN
    RAISE EXCEPTION 'Person not found';
  END IF;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'done_on' DESC) FROM (
    SELECT jsonb_build_object('source', 'certificate', 'id', c.id, 'key', learning.training_key(c.course_id, NULL),
      'name', co.title, 'number', c.number, 'done_on', c.issued_on, 'expires_on', c.expires_on) AS x
    FROM learning.certificates c JOIN learning.courses co ON co.id = c.course_id
    WHERE c.tenant_id = p_tenant AND c.employee_id = p_employee
    UNION ALL
    SELECT jsonb_build_object('source', 'record', 'id', r.id, 'key', learning.training_key(r.course_id, r.course_name),
      'name_key', learning.training_key(NULL, r.course_name), 'course_id', r.course_id,
      'name', r.course_name, 'provider', r.provider, 'done_on', r.completed_on, 'expires_on', r.expires_on,
      'url', r.certificate_url, 'notes', r.notes)
    FROM learning.external_records r WHERE r.tenant_id = p_tenant AND r.employee_id = p_employee) s), '[]'::jsonb);
END $$;

-- Adds or changes a requirement. p_data: id?, course_id | training_name, applies_to, department_id, job_title,
-- member_role, renew_months, notes
CREATE OR REPLACE FUNCTION learning.save_requirement(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_course uuid := nullif(p_data->>'course_id', '')::uuid;
  v_name text := nullif(btrim(coalesce(p_data->>'training_name', '')), '');
  v_applies text := coalesce(nullif(p_data->>'applies_to', ''), 'everyone');
  v_dept uuid := nullif(p_data->>'department_id', '')::uuid;
  v_title text := nullif(btrim(coalesce(p_data->>'job_title', '')), '');
  v_role text := nullif(p_data->>'member_role', '');
  v_months int := nullif(p_data->>'renew_months', '')::int;
  v_notes text := nullif(btrim(coalesce(p_data->>'notes', '')), '');
BEGIN
  PERFORM learning.require_matrix_manager(p_tenant);
  IF v_course IS NOT NULL THEN
    v_name := NULL;
    IF NOT EXISTS (SELECT 1 FROM learning.courses WHERE id = v_course AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Course not found'; END IF;
  ELSIF v_name IS NULL THEN
    RAISE EXCEPTION 'Choose a course or type the name of the training';
  ELSIF length(v_name) > 160 THEN
    RAISE EXCEPTION 'Keep the training name under 160 characters';
  ELSIF EXISTS (SELECT 1 FROM learning.courses WHERE tenant_id = p_tenant AND status <> 'archived' AND lower(btrim(title)) = lower(v_name)) THEN
    RAISE EXCEPTION 'There is a course called % in the app. Choose it from the course list instead', v_name;
  END IF;
  IF v_applies NOT IN ('everyone', 'department', 'job_title', 'role') THEN RAISE EXCEPTION 'Choose who this applies to'; END IF;
  IF v_applies <> 'department' THEN v_dept := NULL; END IF;
  IF v_applies <> 'job_title' THEN v_title := NULL; END IF;
  IF v_applies <> 'role' THEN v_role := NULL; END IF;
  IF v_applies = 'department' AND (v_dept IS NULL OR NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Choose a department';
  END IF;
  IF v_applies = 'job_title' AND v_title IS NULL THEN RAISE EXCEPTION 'Type the job title'; END IF;
  IF v_applies = 'job_title' AND length(v_title) > 120 THEN RAISE EXCEPTION 'Keep the job title under 120 characters'; END IF;
  IF v_applies = 'role' AND (v_role IS NULL OR v_role NOT IN ('owner', 'admin', 'accountant', 'viewer')) THEN RAISE EXCEPTION 'Choose a role'; END IF;
  IF v_months IS NOT NULL AND v_months NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Renew every 1 to 120 months, or leave it blank'; END IF;
  IF v_notes IS NOT NULL AND length(v_notes) > 1000 THEN RAISE EXCEPTION 'Keep notes under 1000 characters'; END IF;
  IF EXISTS (SELECT 1 FROM learning.requirements r WHERE r.tenant_id = p_tenant AND r.id IS DISTINCT FROM v_id
      AND learning.training_key(r.course_id, r.training_name) = learning.training_key(v_course, v_name)
      AND r.applies_to = v_applies AND coalesce(r.department_id::text, lower(btrim(r.job_title)), r.member_role, '')
        = coalesce(v_dept::text, lower(v_title), v_role, '')) THEN
    RAISE EXCEPTION 'That requirement is already set';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.requirements (tenant_id, course_id, training_name, applies_to, department_id, job_title, member_role, renew_months, notes, created_by)
      VALUES (p_tenant, v_course, v_name, v_applies, v_dept, v_title, v_role, v_months, v_notes, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE learning.requirements SET course_id = v_course, training_name = v_name, applies_to = v_applies, department_id = v_dept,
      job_title = v_title, member_role = v_role, renew_months = v_months, notes = v_notes, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Requirement not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.delete_requirement(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.require_matrix_manager(p_tenant);
  DELETE FROM learning.requirements WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Requirement not found'; END IF;
  RETURN true;
END $$;

-- Records training done outside the app, or an in-app course taught in person. p_data: id?, employee_id, course_id?,
-- course_name, provider, completed_on, expires_on, certificate_url, notes
CREATE OR REPLACE FUNCTION learning.save_training_record(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
  v_course uuid := nullif(p_data->>'course_id', '')::uuid;
  v_name text := nullif(btrim(coalesce(p_data->>'course_name', '')), '');
  v_provider text := nullif(btrim(coalesce(p_data->>'provider', '')), '');
  v_done date := nullif(p_data->>'completed_on', '')::date;
  v_expires date := nullif(p_data->>'expires_on', '')::date;
  v_url text := nullif(btrim(coalesce(p_data->>'certificate_url', '')), '');
  v_notes text := nullif(btrim(coalesce(p_data->>'notes', '')), '');
BEGIN
  PERFORM learning.require_matrix_manager(p_tenant);
  IF v_emp IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a person'; END IF;
  IF v_course IS NOT NULL THEN
    SELECT coalesce(v_name, title) INTO v_name FROM learning.courses WHERE id = v_course AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Course not found'; END IF;
  END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Type the name of the training'; END IF;
  IF length(v_name) > 160 THEN RAISE EXCEPTION 'Keep the training name under 160 characters'; END IF;
  IF v_provider IS NOT NULL AND length(v_provider) > 160 THEN RAISE EXCEPTION 'Keep the provider under 160 characters'; END IF;
  IF v_done IS NULL THEN RAISE EXCEPTION 'Enter the date it was completed'; END IF;
  IF v_done > current_date THEN RAISE EXCEPTION 'The completion date cannot be in the future'; END IF;
  IF v_expires IS NOT NULL AND v_expires < v_done THEN RAISE EXCEPTION 'The expiry date must be on or after the completion date'; END IF;
  IF v_url IS NOT NULL AND (v_url !~* '^https?://' OR length(v_url) > 1000) THEN RAISE EXCEPTION 'The certificate link must start with https://'; END IF;
  IF v_notes IS NOT NULL AND length(v_notes) > 1000 THEN RAISE EXCEPTION 'Keep notes under 1000 characters'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.external_records (tenant_id, employee_id, course_id, course_name, provider, completed_on, expires_on, certificate_url, notes, recorded_by)
      VALUES (p_tenant, v_emp, v_course, v_name, v_provider, v_done, v_expires, v_url, v_notes, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE learning.external_records SET employee_id = v_emp, course_id = v_course, course_name = v_name, provider = v_provider,
      completed_on = v_done, expires_on = v_expires, certificate_url = v_url, notes = v_notes, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Training record not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.delete_training_record(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.require_matrix_manager(p_tenant);
  DELETE FROM learning.external_records WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Training record not found'; END IF;
  RETURN true;
END $$;

REVOKE ALL ON FUNCTION learning.matrix_role(uuid), learning.require_matrix_manager(uuid) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION learning.matrix_overview(uuid), learning.get_training_history(uuid, uuid), learning.save_requirement(uuid, jsonb),
  learning.delete_requirement(uuid, uuid), learning.save_training_record(uuid, jsonb), learning.delete_training_record(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION learning.training_key(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION learning.matrix_overview(uuid), learning.get_training_history(uuid, uuid), learning.save_requirement(uuid, jsonb),
  learning.delete_requirement(uuid, uuid), learning.save_training_record(uuid, jsonb), learning.delete_training_record(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
