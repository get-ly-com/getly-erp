-- 844 (brief item 829): Job descriptions and role profiles in HR (/saas/hr/roles).
-- A role profile is the written job: title, department, reports-to role, grade (comp.grades, with its pay bands from
-- comp.bands) and optional job level (comp.job_levels), location and work mode, purpose, key responsibilities, required
-- and preferred skills and qualifications, competencies with a level from 1 to 5, KPIs, working hours, and a version
-- that is approved by someone with an effective date. Every approval keeps a snapshot, so earlier versions stay.
-- Links, no copies:
--   * Employees keep their job title in hr.employees. A profile matches every employee whose job title is the same
--     (ignoring case and spaces). hr.role_profile_links is a manual override per employee: a different profile, or none.
--   * Required training is learning.requirements (migration 818). A profile shows the requirements set for its job
--     title, its department and everyone; the page adds new ones through learning.save_requirement. Renaming a profile
--     carries its job title requirements over to the new title.
--   * Pay comes from comp.grades and comp.bands (Compensation). Nothing about pay is stored here.
--   * "Use for a job posting" calls the existing recruitment RPC hr.save_job and records the profile on hr.jobs
--     (new nullable column role_profile_id), so postings can be traced back to the role.
-- Who: owners, admins and anyone Access lets manage HR manage profiles. Members see only their own approved profile.

CREATE TABLE IF NOT EXISTS hr.role_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (btrim(title) <> '' AND length(title) <= 120),
  department_id uuid REFERENCES hr.departments(id) ON DELETE SET NULL,
  reports_to_id uuid REFERENCES hr.role_profiles(id) ON DELETE SET NULL,
  grade_id uuid REFERENCES comp.grades(id) ON DELETE SET NULL,
  level_id uuid REFERENCES comp.job_levels(id) ON DELETE SET NULL,
  location text CHECK (length(location) <= 120),
  work_mode text NOT NULL DEFAULT 'on_site' CHECK (work_mode IN ('on_site', 'hybrid', 'remote')),
  employment_type text NOT NULL DEFAULT 'full_time' CHECK (employment_type IN ('full_time', 'part_time', 'contractor')),
  purpose text CHECK (length(purpose) <= 2000),
  responsibilities jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(responsibilities) = 'array'),
  skills_required jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(skills_required) = 'array'),
  skills_preferred jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(skills_preferred) = 'array'),
  quals_required jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(quals_required) = 'array'),
  quals_preferred jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(quals_preferred) = 'array'),
  competencies jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(competencies) = 'array'),   -- [{name, level 1-5}]
  kpis jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(kpis) = 'array'),                   -- [{name, target}]
  working_hours text CHECK (length(working_hours) <= 200),
  hours_per_week numeric(5,2) CHECK (hours_per_week IS NULL OR hours_per_week BETWEEN 0 AND 100),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'archived')),
  version int NOT NULL DEFAULT 1 CHECK (version >= 1),
  approved_by uuid,
  approved_at timestamptz,
  effective_date date,
  notes text CHECK (length(notes) <= 2000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (reports_to_id IS DISTINCT FROM id)
);
-- One live profile per job title, so title matching is never ambiguous
CREATE UNIQUE INDEX IF NOT EXISTS role_profiles_title_idx ON hr.role_profiles (tenant_id, lower(btrim(title))) WHERE status <> 'archived';
CREATE INDEX IF NOT EXISTS role_profiles_tenant_idx ON hr.role_profiles (tenant_id, status);
CREATE INDEX IF NOT EXISTS role_profiles_reports_idx ON hr.role_profiles (reports_to_id);

-- Manual override per employee. role_id NULL means "no profile" even if the job title matches one.
CREATE TABLE IF NOT EXISTS hr.role_profile_links (
  employee_id uuid PRIMARY KEY REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  role_id uuid REFERENCES hr.role_profiles(id) ON DELETE CASCADE,
  set_by uuid DEFAULT auth.uid(),
  set_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS role_profile_links_role_idx ON hr.role_profile_links (role_id);
CREATE INDEX IF NOT EXISTS role_profile_links_tenant_idx ON hr.role_profile_links (tenant_id);

-- A snapshot of each approved version
CREATE TABLE IF NOT EXISTS hr.role_profile_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  role_id uuid NOT NULL REFERENCES hr.role_profiles(id) ON DELETE CASCADE,
  version int NOT NULL,
  snapshot jsonb NOT NULL,
  approved_by uuid,
  approved_at timestamptz NOT NULL DEFAULT now(),
  effective_date date,
  UNIQUE (role_id, version)
);
CREATE INDEX IF NOT EXISTS role_profile_versions_tenant_idx ON hr.role_profile_versions (tenant_id);

-- Postings made from a profile
ALTER TABLE hr.jobs ADD COLUMN IF NOT EXISTS role_profile_id uuid REFERENCES hr.role_profiles(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS jobs_role_profile_idx ON hr.jobs (role_profile_id) WHERE role_profile_id IS NOT NULL;

ALTER TABLE hr.role_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.role_profile_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.role_profile_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.role_profiles, hr.role_profile_links, hr.role_profile_versions FROM anon, authenticated;

-- 'manager' manages profiles; 'member' sees only their own approved profile
CREATE OR REPLACE FUNCTION hr.roles_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'manager'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'manager'; END IF;
  RETURN 'member';
END $$;

CREATE OR REPLACE FUNCTION hr.require_roles_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.roles_role(p_tenant) = 'manager', 'Only owners and admins can change role profiles');
END $$;

-- Which profile each employee is on: the manual override first, then a profile with the same job title
CREATE OR REPLACE FUNCTION hr.role_assignments(p_tenant uuid)
RETURNS TABLE (employee_id uuid, role_id uuid, source text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.id,
    CASE WHEN l.employee_id IS NOT NULL THEN l.role_id ELSE m.id END,
    CASE WHEN l.employee_id IS NOT NULL THEN CASE WHEN l.role_id IS NULL THEN 'none' ELSE 'manual' END
         WHEN m.id IS NOT NULL THEN 'title' END
  FROM hr.employees e
  LEFT JOIN hr.role_profile_links l ON l.employee_id = e.id
  LEFT JOIN LATERAL (SELECT r.id FROM hr.role_profiles r WHERE r.tenant_id = e.tenant_id AND r.status <> 'archived'
      AND e.job_title IS NOT NULL AND lower(btrim(r.title)) = lower(btrim(e.job_title)) LIMIT 1) m ON true
  WHERE e.tenant_id = p_tenant;
$$;

-- Clean a list of short texts: trimmed, no blanks, no repeats, capped
CREATE OR REPLACE FUNCTION hr.role_text_list(p jsonb, p_max int DEFAULT 40, p_len int DEFAULT 500)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(y.v ORDER BY y.n), '[]'::jsonb) FROM (
    SELECT x.v, x.n FROM (
      SELECT DISTINCT ON (lower(btrim(t.v))) btrim(left(t.v, p_len)) AS v, t.n
      FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p) = 'array' THEN p ELSE '[]'::jsonb END) WITH ORDINALITY t(v, n)
      WHERE btrim(t.v) <> '' ORDER BY lower(btrim(t.v)), t.n) x
    ORDER BY x.n LIMIT p_max) y;
$$;

CREATE OR REPLACE FUNCTION hr.role_json(r hr.role_profiles)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', r.id, 'title', r.title, 'department_id', r.department_id, 'department', d.name,
    'reports_to_id', r.reports_to_id, 'reports_to', rt.title, 'grade_id', r.grade_id, 'grade_code', g.code, 'grade', g.name,
    'level_id', r.level_id, 'level', lv.name, 'family', jf.name,
    'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', b.currency, 'min', b.min_amount, 'mid', b.mid_amount, 'max', b.max_amount) ORDER BY b.currency)
      FROM comp.bands b WHERE b.grade_id = r.grade_id), '[]'::jsonb),
    'location', r.location, 'work_mode', r.work_mode, 'employment_type', r.employment_type, 'purpose', r.purpose,
    'responsibilities', r.responsibilities, 'skills_required', r.skills_required, 'skills_preferred', r.skills_preferred,
    'quals_required', r.quals_required, 'quals_preferred', r.quals_preferred, 'competencies', r.competencies, 'kpis', r.kpis,
    'working_hours', r.working_hours, 'hours_per_week', r.hours_per_week, 'status', r.status, 'version', r.version,
    'approved', r.approved_at IS NOT NULL, 'approved_by_id', r.approved_by,
    'approved_by', CASE WHEN r.approved_by IS NULL THEN NULL ELSE hr.member_name(r.approved_by) END,
    'approved_at', r.approved_at, 'effective_date', r.effective_date, 'notes', r.notes, 'updated_at', r.updated_at)
  FROM (SELECT 1) one
  LEFT JOIN hr.departments d ON d.id = r.department_id
  LEFT JOIN hr.role_profiles rt ON rt.id = r.reports_to_id
  LEFT JOIN comp.grades g ON g.id = r.grade_id
  LEFT JOIN comp.job_levels lv ON lv.id = r.level_id
  LEFT JOIN comp.job_families jf ON jf.id = lv.family_id;
$$;

-- Training that applies to a profile: its job title, its department and everyone (learning.requirements)
CREATE OR REPLACE FUNCTION hr.role_training(r hr.role_profiles)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'course_id', q.course_id,
      'name', coalesce(c.title, q.training_name), 'applies_to', q.applies_to, 'renew_months', coalesce(q.renew_months, c.valid_months),
      'notes', q.notes, 'own', q.applies_to = 'job_title')
    ORDER BY CASE q.applies_to WHEN 'job_title' THEN 0 WHEN 'department' THEN 1 ELSE 2 END, lower(coalesce(c.title, q.training_name))), '[]'::jsonb)
  FROM learning.requirements q LEFT JOIN learning.courses c ON c.id = q.course_id
  WHERE q.tenant_id = r.tenant_id
    AND ((q.applies_to = 'job_title' AND lower(btrim(q.job_title)) = lower(btrim(r.title)))
      OR (q.applies_to = 'department' AND r.department_id IS NOT NULL AND q.department_id = r.department_id)
      OR q.applies_to = 'everyone');
$$;

-- The text for a job posting made from a profile, in the fields hr.save_job takes
CREATE OR REPLACE FUNCTION hr.role_posting(r hr.role_profiles)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_text text := ''; v_band record; v_pay text;
BEGIN
  IF r.purpose IS NOT NULL THEN v_text := r.purpose || E'\n\n'; END IF;
  IF jsonb_array_length(r.responsibilities) > 0 THEN
    v_text := v_text || E'What you will do\n' || (SELECT string_agg('- ' || x, E'\n') FROM jsonb_array_elements_text(r.responsibilities) x) || E'\n\n';
  END IF;
  IF jsonb_array_length(r.skills_required) + jsonb_array_length(r.quals_required) > 0 THEN
    v_text := v_text || E'What you need\n' || (SELECT string_agg('- ' || x, E'\n') FROM (
      SELECT x FROM jsonb_array_elements_text(r.quals_required) x UNION ALL SELECT x FROM jsonb_array_elements_text(r.skills_required) x) y) || E'\n\n';
  END IF;
  IF jsonb_array_length(r.skills_preferred) + jsonb_array_length(r.quals_preferred) > 0 THEN
    v_text := v_text || E'Nice to have\n' || (SELECT string_agg('- ' || x, E'\n') FROM (
      SELECT x FROM jsonb_array_elements_text(r.quals_preferred) x UNION ALL SELECT x FROM jsonb_array_elements_text(r.skills_preferred) x) y) || E'\n\n';
  END IF;
  IF r.working_hours IS NOT NULL THEN v_text := v_text || 'Working hours: ' || r.working_hours || E'\n'; END IF;
  SELECT b.currency, b.min_amount, b.max_amount INTO v_band FROM comp.bands b WHERE b.grade_id = r.grade_id ORDER BY b.currency LIMIT 1;
  IF FOUND AND v_band.min_amount IS NOT NULL AND v_band.max_amount IS NOT NULL THEN
    v_pay := v_band.currency || ' ' || to_char(v_band.min_amount, 'FM999,999,999') || ' to ' || to_char(v_band.max_amount, 'FM999,999,999');
  END IF;
  RETURN jsonb_build_object('title', r.title, 'department_id', r.department_id, 'location', r.location,
    'employment_type', r.employment_type, 'work_mode', r.work_mode, 'salary_text', left(v_pay, 120), 'openings', 1,
    'description', left(btrim(v_text), 10000));
END $$;

-- The page: role, stats, profiles with headcount (managers), employees and which profile they are on, job titles with
-- no profile, and the pickers. Members get only the id of their own approved profile.
CREATE OR REPLACE FUNCTION hr.roles_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.roles_role(p_tenant); v_today date := current_date; v_mgr boolean; v_my uuid; v_emp uuid;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see role profiles');
  v_mgr := v_role = 'manager';
  SELECT e.id INTO v_emp FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() ORDER BY e.end_date NULLS FIRST LIMIT 1;
  IF v_emp IS NOT NULL THEN
    SELECT a.role_id INTO v_my FROM hr.role_assignments(p_tenant) a JOIN hr.role_profiles r ON r.id = a.role_id
      WHERE a.employee_id = v_emp AND (v_mgr OR r.status = 'active');
  END IF;

  RETURN jsonb_build_object(
    'role', v_role, 'me', auth.uid(), 'today', v_today, 'my_employee_id', v_emp, 'my_role_id', v_my,
    'can_train', v_mgr AND learning.matrix_role(p_tenant) = 'manager',
    'stats', CASE WHEN v_mgr THEN (
      SELECT jsonb_build_object(
        'roles', (SELECT count(*) FROM hr.role_profiles r WHERE r.tenant_id = p_tenant AND r.status <> 'archived'),
        'active', (SELECT count(*) FROM hr.role_profiles r WHERE r.tenant_id = p_tenant AND r.status = 'active'),
        'awaiting', (SELECT count(*) FROM hr.role_profiles r WHERE r.tenant_id = p_tenant AND r.status <> 'archived' AND r.approved_at IS NULL),
        'staff', count(*),
        'covered', count(*) FILTER (WHERE a.role_id IS NOT NULL),
        'manual', count(*) FILTER (WHERE a.source = 'manual'))
      FROM hr.employees e JOIN hr.role_assignments(p_tenant) a ON a.employee_id = e.id
      WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_today)) ELSE NULL END,
    'roles', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title,
        'department_id', r.department_id, 'department', d.name, 'reports_to_id', r.reports_to_id, 'reports_to', rt.title,
        'grade_id', r.grade_id, 'grade_code', g.code, 'grade', g.name, 'work_mode', r.work_mode, 'employment_type', r.employment_type,
        'location', r.location, 'status', r.status, 'version', r.version, 'approved', r.approved_at IS NOT NULL,
        'effective_date', r.effective_date, 'updated_at', r.updated_at,
        'headcount', (SELECT count(*) FROM hr.role_assignments(p_tenant) a JOIN hr.employees e ON e.id = a.employee_id
          WHERE a.role_id = r.id AND (e.end_date IS NULL OR e.end_date >= v_today)),
        'open_jobs', (SELECT coalesce(sum(j.openings), 0) FROM hr.jobs j WHERE j.tenant_id = p_tenant AND j.status = 'open'
          AND (j.role_profile_id = r.id OR (j.role_profile_id IS NULL AND lower(btrim(j.title)) = lower(btrim(r.title))))),
        'training', (SELECT count(*) FROM learning.requirements q WHERE q.tenant_id = p_tenant AND q.applies_to = 'job_title'
          AND lower(btrim(q.job_title)) = lower(btrim(r.title))))
      ORDER BY r.status = 'archived', d.name NULLS LAST, lower(r.title))
      FROM hr.role_profiles r
      LEFT JOIN hr.departments d ON d.id = r.department_id
      LEFT JOIN hr.role_profiles rt ON rt.id = r.reports_to_id
      LEFT JOIN comp.grades g ON g.id = r.grade_id
      WHERE r.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'employees', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id,
        'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title, 'department', d.name,
        'left', e.end_date IS NOT NULL AND e.end_date < v_today, 'role_id', a.role_id, 'role', r.title, 'source', a.source)
      ORDER BY e.first_name, e.last_name)
      FROM hr.employees e JOIN hr.role_assignments(p_tenant) a ON a.employee_id = e.id
      LEFT JOIN hr.role_profiles r ON r.id = a.role_id
      LEFT JOIN hr.departments d ON d.id = e.department_id
      WHERE e.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'unmatched_titles', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('title', x.title, 'count', x.n,
        'department_id', x.department_id) ORDER BY x.n DESC, x.title)
      FROM (SELECT min(btrim(e.job_title)) AS title, count(*) AS n, (array_agg(e.department_id) FILTER (WHERE e.department_id IS NOT NULL))[1] AS department_id
        FROM hr.employees e JOIN hr.role_assignments(p_tenant) a ON a.employee_id = e.id
        WHERE e.tenant_id = p_tenant AND a.source IS NULL AND btrim(coalesce(e.job_title, '')) <> ''
          AND (e.end_date IS NULL OR e.end_date >= v_today)
        GROUP BY lower(btrim(e.job_title))) x), '[]'::jsonb) ELSE '[]'::jsonb END,
    'departments', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) ORDER BY d.name)
      FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'grades', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'code', g.code, 'name', g.name,
        'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', b.currency, 'min', b.min_amount, 'max', b.max_amount)) FROM comp.bands b WHERE b.grade_id = g.id), '[]'::jsonb))
      ORDER BY g.rank, g.code) FROM comp.grades g WHERE g.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'levels', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'family', f.name, 'grade_id', l.grade_id)
      ORDER BY f.name, l.rank) FROM comp.job_levels l LEFT JOIN comp.job_families f ON f.id = l.family_id WHERE l.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'courses', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) ORDER BY c.title)
      FROM learning.courses c WHERE c.tenant_id = p_tenant AND c.status <> 'archived'), '[]'::jsonb) ELSE '[]'::jsonb END,
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND (v_mgr OR m.user_id = auth.uid())), '[]'::jsonb)
  );
END $$;

-- One profile in full, for the drawer and the printable job description. NULL means "my own profile".
-- Members can only open their own approved profile.
CREATE OR REPLACE FUNCTION hr.role_get(p_tenant uuid, p_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.roles_role(p_tenant); v_mgr boolean; v_today date := current_date; v_id uuid := p_id; v_emp uuid; v_mine uuid;
  r hr.role_profiles;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see role profiles');
  v_mgr := v_role = 'manager';
  SELECT e.id INTO v_emp FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() ORDER BY e.end_date NULLS FIRST LIMIT 1;
  IF v_emp IS NOT NULL THEN SELECT a.role_id INTO v_mine FROM hr.role_assignments(p_tenant) a WHERE a.employee_id = v_emp; END IF;
  v_id := coalesce(v_id, v_mine);
  IF v_id IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO r FROM hr.role_profiles WHERE id = v_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That role profile was not found'; END IF;
  IF NOT v_mgr AND (v_id IS DISTINCT FROM v_mine OR r.status <> 'active') THEN
    RAISE EXCEPTION 'You can only see your own role profile' USING ERRCODE = '42501';
  END IF;
  RETURN hr.role_json(r) || jsonb_build_object(
    'is_mine', v_id = v_mine,
    'training', hr.role_training(r),
    'direct_reports', coalesce((SELECT jsonb_agg(x.title ORDER BY lower(x.title)) FROM hr.role_profiles x
      WHERE x.reports_to_id = r.id AND x.status <> 'archived'), '[]'::jsonb),
    'headcount', (SELECT count(*) FROM hr.role_assignments(p_tenant) a JOIN hr.employees e ON e.id = a.employee_id
      WHERE a.role_id = r.id AND (e.end_date IS NULL OR e.end_date >= v_today)),
    'employees', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id,
        'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title, 'source', a.source,
        'left', e.end_date IS NOT NULL AND e.end_date < v_today) ORDER BY e.end_date IS NOT NULL AND e.end_date < v_today, e.first_name)
      FROM hr.role_assignments(p_tenant) a JOIN hr.employees e ON e.id = a.employee_id WHERE a.role_id = r.id), '[]'::jsonb) ELSE '[]'::jsonb END,
    'jobs', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'job_number', j.job_number, 'title', j.title,
        'status', j.status, 'openings', j.openings, 'linked', j.role_profile_id = r.id) ORDER BY j.created_at DESC)
      FROM hr.jobs j WHERE j.tenant_id = p_tenant
        AND (j.role_profile_id = r.id OR (j.role_profile_id IS NULL AND lower(btrim(j.title)) = lower(btrim(r.title))))), '[]'::jsonb) ELSE '[]'::jsonb END,
    'versions', CASE WHEN v_mgr THEN coalesce((SELECT jsonb_agg(jsonb_build_object('version', v.version, 'approved_at', v.approved_at,
        'approved_by', CASE WHEN v.approved_by IS NULL THEN NULL ELSE hr.member_name(v.approved_by) END, 'effective_date', v.effective_date)
      ORDER BY v.version DESC) FROM hr.role_profile_versions v WHERE v.role_id = r.id), '[]'::jsonb) ELSE '[]'::jsonb END,
    'posting', CASE WHEN v_mgr THEN hr.role_posting(r) ELSE NULL END
  );
END $$;

-- Add or change a profile. Editing an approved profile starts the next version, which needs approving again.
-- A new title carries the job title training requirements over; with rename_employees it also renames staff who
-- were matched by the old title.
CREATE OR REPLACE FUNCTION hr.role_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_title text := btrim(left(coalesce(p_data->>'title', ''), 120));
  v_dept uuid := nullif(p_data->>'department_id', '')::uuid; v_reports uuid := nullif(p_data->>'reports_to_id', '')::uuid;
  v_grade uuid := nullif(p_data->>'grade_id', '')::uuid; v_level uuid := nullif(p_data->>'level_id', '')::uuid;
  v_mode text := coalesce(nullif(p_data->>'work_mode', ''), 'on_site'); v_type text := coalesce(nullif(p_data->>'employment_type', ''), 'full_time');
  v_status text := coalesce(nullif(p_data->>'status', ''), 'draft'); v_hours numeric := nullif(p_data->>'hours_per_week', '')::numeric;
  v_comps jsonb; v_kpis jsonb; v_walk uuid; n int := 0; old hr.role_profiles; v_new hr.role_profiles; v_changed boolean;
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  IF v_title = '' THEN RAISE EXCEPTION 'Give the role a job title, for example Sales executive'; END IF;
  IF v_mode NOT IN ('on_site', 'hybrid', 'remote') THEN RAISE EXCEPTION 'Choose on site, hybrid or remote'; END IF;
  IF v_type NOT IN ('full_time', 'part_time', 'contractor') THEN RAISE EXCEPTION 'Choose full time, part time or contractor'; END IF;
  IF v_status NOT IN ('draft', 'active', 'archived') THEN RAISE EXCEPTION 'Choose draft, active or archived'; END IF;
  IF v_hours IS NOT NULL AND v_hours NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Hours a week must be between 0 and 100'; END IF;
  IF v_dept IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That department was not found'; END IF;
  IF v_grade IS NOT NULL AND NOT EXISTS (SELECT 1 FROM comp.grades WHERE id = v_grade AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That grade was not found'; END IF;
  IF v_level IS NOT NULL AND NOT EXISTS (SELECT 1 FROM comp.job_levels WHERE id = v_level AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That job level was not found'; END IF;
  IF v_reports IS NOT NULL THEN
    IF v_reports = v_id THEN RAISE EXCEPTION 'A role cannot report to itself'; END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.role_profiles WHERE id = v_reports AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'The reports-to role was not found'; END IF;
    v_walk := v_reports;
    WHILE v_walk IS NOT NULL AND n < 60 LOOP
      IF v_walk = v_id THEN RAISE EXCEPTION 'That would make a loop: % already reports up to this role', (SELECT title FROM hr.role_profiles WHERE id = v_reports); END IF;
      SELECT reports_to_id INTO v_walk FROM hr.role_profiles WHERE id = v_walk;
      n := n + 1;
    END LOOP;
  END IF;
  IF length(p_data->>'purpose') > 2000 OR length(p_data->>'notes') > 2000 OR length(p_data->>'location') > 120 OR length(p_data->>'working_hours') > 200 THEN
    RAISE EXCEPTION 'One of the fields is too long';
  END IF;
  -- Competencies: name and a level from 1 (basic) to 5 (expert)
  SELECT coalesce(jsonb_agg(jsonb_build_object('name', y.name, 'level', y.level) ORDER BY y.n), '[]'::jsonb) INTO v_comps FROM (
    SELECT x.* FROM (
      SELECT DISTINCT ON (lower(btrim(c->>'name'))) btrim(left(c->>'name', 120)) AS name,
        least(5, greatest(1, coalesce(nullif(c->>'level', '')::int, 3))) AS level, t.n
      FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_data->'competencies') = 'array' THEN p_data->'competencies' ELSE '[]'::jsonb END) WITH ORDINALITY t(c, n)
      WHERE jsonb_typeof(c) = 'object' AND btrim(coalesce(c->>'name', '')) <> '' ORDER BY lower(btrim(c->>'name')), t.n) x
    ORDER BY x.n LIMIT 30) y;
  SELECT coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'target', x.target) ORDER BY x.n), '[]'::jsonb) INTO v_kpis FROM (
    SELECT btrim(left(k->>'name', 200)) AS name, nullif(btrim(left(coalesce(k->>'target', ''), 200)), '') AS target, t.n
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_data->'kpis') = 'array' THEN p_data->'kpis' ELSE '[]'::jsonb END) WITH ORDINALITY t(k, n)
    WHERE jsonb_typeof(k) = 'object' AND btrim(coalesce(k->>'name', '')) <> '' ORDER BY t.n LIMIT 30) x;
  IF v_status <> 'archived' AND EXISTS (SELECT 1 FROM hr.role_profiles WHERE tenant_id = p_tenant AND status <> 'archived'
      AND lower(btrim(title)) = lower(v_title) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a role profile called %', v_title;
  END IF;

  IF v_id IS NULL THEN
    IF v_status = 'archived' THEN v_status := 'draft'; END IF;
    INSERT INTO hr.role_profiles (tenant_id, title, department_id, reports_to_id, grade_id, level_id, location, work_mode, employment_type,
        purpose, responsibilities, skills_required, skills_preferred, quals_required, quals_preferred, competencies, kpis,
        working_hours, hours_per_week, status, notes)
      VALUES (p_tenant, v_title, v_dept, v_reports, v_grade, v_level, nullif(btrim(p_data->>'location'), ''), v_mode, v_type,
        nullif(btrim(p_data->>'purpose'), ''), hr.role_text_list(p_data->'responsibilities'), hr.role_text_list(p_data->'skills_required'),
        hr.role_text_list(p_data->'skills_preferred'), hr.role_text_list(p_data->'quals_required'), hr.role_text_list(p_data->'quals_preferred'),
        v_comps, v_kpis, nullif(btrim(p_data->>'working_hours'), ''), v_hours, v_status, nullif(btrim(p_data->>'notes'), ''))
      RETURNING id INTO v_id;
  ELSE
    SELECT * INTO old FROM hr.role_profiles WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That role profile was not found'; END IF;
    UPDATE hr.role_profiles SET title = v_title, department_id = v_dept, reports_to_id = v_reports, grade_id = v_grade, level_id = v_level,
      location = nullif(btrim(p_data->>'location'), ''), work_mode = v_mode, employment_type = v_type,
      purpose = nullif(btrim(p_data->>'purpose'), ''), responsibilities = hr.role_text_list(p_data->'responsibilities'),
      skills_required = hr.role_text_list(p_data->'skills_required'), skills_preferred = hr.role_text_list(p_data->'skills_preferred'),
      quals_required = hr.role_text_list(p_data->'quals_required'), quals_preferred = hr.role_text_list(p_data->'quals_preferred'),
      competencies = v_comps, kpis = v_kpis, working_hours = nullif(btrim(p_data->>'working_hours'), ''), hours_per_week = v_hours,
      status = v_status, notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
      WHERE id = v_id RETURNING * INTO v_new;
    -- Did the job description itself change? Status and notes alone do not need a new version.
    v_changed := (hr.role_json(old) - ARRAY['status', 'notes', 'updated_at', 'approved', 'approved_by', 'approved_by_id', 'approved_at', 'effective_date', 'version'])
      IS DISTINCT FROM (hr.role_json(v_new) - ARRAY['status', 'notes', 'updated_at', 'approved', 'approved_by', 'approved_by_id', 'approved_at', 'effective_date', 'version']);
    IF v_changed AND old.approved_at IS NOT NULL THEN
      UPDATE hr.role_profiles SET version = old.version + 1, approved_by = NULL, approved_at = NULL, effective_date = NULL WHERE id = v_id;
    END IF;
    IF lower(btrim(old.title)) <> lower(v_title) THEN
      UPDATE learning.requirements SET job_title = v_title, updated_at = now()
        WHERE tenant_id = p_tenant AND applies_to = 'job_title' AND lower(btrim(job_title)) = lower(btrim(old.title))
          AND NOT EXISTS (SELECT 1 FROM learning.requirements q2 WHERE q2.tenant_id = p_tenant AND q2.applies_to = 'job_title'
            AND lower(btrim(q2.job_title)) = lower(v_title)
            AND learning.training_key(q2.course_id, q2.training_name) = learning.training_key(learning.requirements.course_id, learning.requirements.training_name));
      IF coalesce((p_data->>'rename_employees')::boolean, false) THEN
        UPDATE hr.employees e SET job_title = v_title, updated_at = now()
          WHERE e.tenant_id = p_tenant AND lower(btrim(e.job_title)) = lower(btrim(old.title))
            AND NOT EXISTS (SELECT 1 FROM hr.role_profile_links l WHERE l.employee_id = e.id);
      END IF;
    END IF;
  END IF;
  RETURN v_id;
END $$;

-- Approve the current version: who, when and from what date. Keeps a snapshot and makes a draft active.
CREATE OR REPLACE FUNCTION hr.role_approve(p_tenant uuid, p_id uuid, p_effective date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.role_profiles; v_on date := coalesce(p_effective, current_date);
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  SELECT * INTO r FROM hr.role_profiles WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That role profile was not found'; END IF;
  IF r.status = 'archived' THEN RAISE EXCEPTION 'This profile is archived. Make it active again first'; END IF;
  IF r.approved_at IS NOT NULL THEN RAISE EXCEPTION 'Version % is already approved', r.version; END IF;
  IF r.purpose IS NULL AND jsonb_array_length(r.responsibilities) = 0 THEN
    RAISE EXCEPTION 'Add the purpose or at least one key responsibility before approving';
  END IF;
  IF v_on < current_date - 366 OR v_on > current_date + 366 THEN RAISE EXCEPTION 'The effective date must be within a year of today'; END IF;
  UPDATE hr.role_profiles SET approved_by = auth.uid(), approved_at = now(), effective_date = v_on,
    status = 'active', updated_at = now() WHERE id = p_id RETURNING * INTO r;
  INSERT INTO hr.role_profile_versions (tenant_id, role_id, version, snapshot, approved_by, approved_at, effective_date)
    VALUES (p_tenant, p_id, r.version, hr.role_json(r) || jsonb_build_object('training', hr.role_training(r)), auth.uid(), now(), v_on)
    ON CONFLICT (role_id, version) DO UPDATE SET snapshot = excluded.snapshot, approved_by = excluded.approved_by,
      approved_at = excluded.approved_at, effective_date = excluded.effective_date;
  RETURN jsonb_build_object('version', r.version, 'effective_date', v_on);
END $$;

-- Delete a profile. Staff linked to it by override go back to matching on job title; postings keep their text.
CREATE OR REPLACE FUNCTION hr.role_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  PERFORM 1 FROM hr.role_profiles WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That role profile was not found'; END IF;
  DELETE FROM hr.role_profile_links WHERE role_id = p_id AND tenant_id = p_tenant;
  DELETE FROM hr.role_profiles WHERE id = p_id AND tenant_id = p_tenant;
  RETURN true;
END $$;

-- Put an employee on a profile. Mode 'auto' matches on job title again, 'role' sets p_role, 'none' means no profile.
CREATE OR REPLACE FUNCTION hr.role_set_employee(p_tenant uuid, p_employee uuid, p_mode text, p_role uuid DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That employee was not found'; END IF;
  IF p_mode = 'auto' THEN
    DELETE FROM hr.role_profile_links WHERE employee_id = p_employee AND tenant_id = p_tenant;
  ELSIF p_mode IN ('role', 'none') THEN
    IF p_mode = 'role' AND (p_role IS NULL OR NOT EXISTS (SELECT 1 FROM hr.role_profiles WHERE id = p_role AND tenant_id = p_tenant AND status <> 'archived')) THEN
      RAISE EXCEPTION 'Choose a role profile that is not archived';
    END IF;
    INSERT INTO hr.role_profile_links (employee_id, tenant_id, role_id, set_by, set_at)
      VALUES (p_employee, p_tenant, CASE WHEN p_mode = 'role' THEN p_role END, auth.uid(), now())
      ON CONFLICT (employee_id) DO UPDATE SET role_id = excluded.role_id, set_by = excluded.set_by, set_at = now();
  ELSE
    RAISE EXCEPTION 'Choose match on job title, a role profile, or no profile';
  END IF;
  RETURN true;
END $$;

-- "Use for a job posting": create the posting through the recruitment RPC hr.save_job and link it to the profile
CREATE OR REPLACE FUNCTION hr.role_post_job(p_tenant uuid, p_role uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_job json;
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.role_profiles WHERE id = p_role AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That role profile was not found'; END IF;
  v_job := hr.save_job(p_tenant, NULL, p_data);
  UPDATE hr.jobs SET role_profile_id = p_role WHERE id = (v_job->>'id')::uuid AND tenant_id = p_tenant;
  RETURN v_job;
END $$;

-- Optional starter: 15 common roles as drafts, each editable. Titles that already have a profile are skipped.
CREATE OR REPLACE FUNCTION hr.role_starter(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s record; n int := 0;
BEGIN
  PERFORM hr.require_roles_manager(p_tenant);
  FOR s IN SELECT * FROM (VALUES
    ('Managing director', NULL, 'Lead the company, set its direction and make sure it meets its targets safely and within the law.',
      '["Set the strategy, annual plan and budget with the board or owners","Lead the management team and hold them to agreed targets","Look after key customers, partners, lenders and regulators","Make sure the company meets its legal, tax and safety duties","Report results and risks to the owners every month"]',
      '["Leadership of a team of managers","Reading and acting on financial statements","Negotiation","Clear written and spoken communication"]',
      '["Experience in the company''s industry","Experience raising finance or selling a business"]',
      '["Degree or equivalent experience","At least 8 years in senior management"]', '["MBA or similar"]',
      '[{"name":"Leadership","level":5},{"name":"Commercial judgement","level":5},{"name":"Communication","level":4},{"name":"Decision making","level":5}]',
      '[{"name":"Revenue against plan","target":"100% of budget"},{"name":"Net profit margin","target":"Set each year"},{"name":"Staff turnover","target":"Under 15% a year"}]',
      'Full time, with travel and some evenings', 45),
    ('Operations manager', 'Managing director', 'Run day-to-day operations so customers get what they ordered on time, at the right quality and cost.',
      '["Plan staffing, rotas and workloads","Track delivery, quality and cost every week and act on problems","Improve processes and remove waste","Keep the workplace safe and compliant","Manage suppliers for operating services"]',
      '["People management","Planning and scheduling","Problem solving","Working with numbers and reports"]',
      '["Lean or continuous improvement methods","ERP experience"]',
      '["At least 4 years in an operations role, 2 managing people"]', '["Degree in business or engineering","Health and safety certificate"]',
      '[{"name":"Planning and organising","level":4},{"name":"Leadership","level":4},{"name":"Problem solving","level":4},{"name":"Health and safety awareness","level":3}]',
      '[{"name":"On-time delivery","target":"95% or better"},{"name":"Cost per order","target":"Within budget"},{"name":"Lost time incidents","target":"Zero"}]',
      'Monday to Friday, 08:00 to 17:00', 40),
    ('Finance manager', 'Managing director', 'Keep the books accurate, cash under control and the company compliant with tax and reporting rules.',
      '["Close the month and produce management accounts by day 7","Manage cash flow, payments and the bank","Prepare VAT, tax and statutory returns on time","Run the budget and forecast with managers","Work with the auditors and keep controls in place"]',
      '["Accounting and month-end close","Tax and VAT rules","Excel or spreadsheets","Attention to detail"]',
      '["Experience with an ERP","IFRS reporting"]',
      '["Qualified or part-qualified accountant (ACCA, CIMA, CA or equivalent)"]', '["At least 3 years managing a finance team"]',
      '[{"name":"Technical accounting","level":5},{"name":"Accuracy","level":5},{"name":"Commercial judgement","level":4},{"name":"Integrity","level":5}]',
      '[{"name":"Month-end close","target":"By working day 7"},{"name":"Tax returns filed on time","target":"100%"},{"name":"Debtor days","target":"Under 45"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('Accountant', 'Finance manager', 'Record transactions, reconcile accounts and help close the month accurately.',
      '["Post invoices, bills, payments and journals","Reconcile bank, supplier and customer accounts","Prepare VAT workings and support returns","Help with month-end and year-end close","Answer supplier and customer account queries"]',
      '["Double-entry bookkeeping","Reconciliations","Spreadsheets","Accuracy"]',
      '["Payroll experience","Experience with an ERP"]',
      '["Accounting qualification or studying towards one"]', '["At least 2 years in an accounts role"]',
      '[{"name":"Technical accounting","level":3},{"name":"Accuracy","level":4},{"name":"Time management","level":3},{"name":"Integrity","level":5}]',
      '[{"name":"Bank reconciled","target":"Weekly"},{"name":"Bills processed","target":"Within 3 days of receipt"},{"name":"Errors found at audit","target":"None material"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('HR manager', 'Managing director', 'Hire, look after and develop the company''s people and keep HR practice within employment law.',
      '["Run recruitment, onboarding and offboarding","Keep contracts, policies and staff records up to date","Advise managers on performance, absence and conduct cases","Run appraisals, training and the pay review","Make sure payroll inputs are correct and on time"]',
      '["Employment law","Handling difficult conversations","Recruitment","Confidentiality"]',
      '["HR system or ERP experience","Payroll knowledge"]',
      '["HR qualification (CIPD, SHRM or equivalent) or equivalent experience"]', '["At least 4 years in HR, 2 as a generalist lead"]',
      '[{"name":"Employee relations","level":4},{"name":"Communication","level":4},{"name":"Confidentiality","level":5},{"name":"Coaching","level":3}]',
      '[{"name":"Time to hire","target":"Under 30 days"},{"name":"Appraisals completed","target":"100% each cycle"},{"name":"Staff turnover","target":"Under 15% a year"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('HR officer', 'HR manager', 'Keep HR administration running smoothly and be the first point of contact for staff questions.',
      '["Keep staff records, documents and right to work checks up to date","Prepare contracts, letters and onboarding packs","Schedule interviews and help with recruitment","Track leave, absence and training records","Answer staff questions about policies and benefits"]',
      '["Organisation","Confidentiality","Spreadsheets and HR systems","Clear communication"]',
      '["Payroll experience","Recruitment experience"]',
      '["Good general education"]', '["HR certificate or studying towards one"]',
      '[{"name":"Organisation","level":4},{"name":"Confidentiality","level":5},{"name":"Customer focus","level":3},{"name":"Accuracy","level":4}]',
      '[{"name":"Records complete","target":"100% of staff files"},{"name":"Queries answered","target":"Within 2 working days"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('Sales manager', 'Managing director', 'Lead the sales team to win and keep customers and hit the revenue target.',
      '["Set targets and plans for the sales team","Coach the team and review the pipeline every week","Win and manage key accounts","Set prices and discounts within policy","Report forecasts and results to management"]',
      '["Sales leadership","Negotiation","Pipeline and CRM management","Presenting"]',
      '["Experience selling in this industry","Tender writing"]',
      '["At least 5 years in sales, 2 leading a team"]', '["Degree in business or marketing"]',
      '[{"name":"Leadership","level":4},{"name":"Negotiation","level":5},{"name":"Customer focus","level":4},{"name":"Commercial judgement","level":4}]',
      '[{"name":"Revenue against target","target":"100% or better"},{"name":"Forecast accuracy","target":"Within 10%"},{"name":"Customer retention","target":"90% or better"}]',
      'Monday to Friday, with travel to customers', 40),
    ('Sales executive', 'Sales manager', 'Find new customers, grow existing accounts and close sales to target.',
      '["Find and qualify new leads","Visit, call and present to prospects","Prepare quotes and follow up","Keep the CRM up to date","Pass orders cleanly to operations"]',
      '["Selling and closing","Phone and presentation skills","CRM use","Resilience"]',
      '["Experience in this industry","A driving licence"]',
      '["Good general education"]', '["Sales training or 1 year in a sales role"]',
      '[{"name":"Customer focus","level":4},{"name":"Communication","level":4},{"name":"Drive for results","level":4},{"name":"Negotiation","level":3}]',
      '[{"name":"Sales against target","target":"100% a month"},{"name":"New customers","target":"Set each quarter"},{"name":"Quote follow-up","target":"Within 2 days"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('Marketing executive', 'Sales manager', 'Plan and run marketing that brings in good leads and builds the brand.',
      '["Plan and run campaigns across email, social and the website","Write and design content","Run events and trade shows","Track leads, costs and results","Keep the brand consistent"]',
      '["Writing","Social media and email marketing","Basic design tools","Reading campaign numbers"]',
      '["Paid ads","Video editing","Website editing"]',
      '["Degree or diploma in marketing or communications, or equivalent experience"]', '["1 to 3 years in marketing"]',
      '[{"name":"Creativity","level":4},{"name":"Communication","level":4},{"name":"Planning and organising","level":3},{"name":"Analytical thinking","level":3}]',
      '[{"name":"Qualified leads","target":"Set each month"},{"name":"Cost per lead","target":"Within budget"},{"name":"Campaigns delivered on time","target":"100%"}]',
      'Monday to Friday, 09:00 to 17:30', 40),
    ('Customer service representative', 'Operations manager', 'Help customers quickly and politely by phone, email and chat and solve their problems first time.',
      '["Answer calls, emails and chats","Take orders and update customer records","Resolve complaints or pass them on with the full story","Track deliveries and returns","Log every contact in the system"]',
      '["Clear and polite communication","Patience","Typing and systems use","Problem solving"]',
      '["A second language","Product knowledge"]',
      '["Good general education"]', '["Experience in a contact centre or shop"]',
      '[{"name":"Customer focus","level":5},{"name":"Communication","level":4},{"name":"Problem solving","level":3},{"name":"Teamwork","level":3}]',
      '[{"name":"First contact resolution","target":"80% or better"},{"name":"Customer satisfaction","target":"4.5 out of 5"},{"name":"Response time","target":"Within 4 working hours"}]',
      'Shifts between 08:00 and 20:00, including some weekends', 40),
    ('Office administrator', 'Operations manager', 'Keep the office running so everyone else can do their job.',
      '["Greet visitors and answer the main phone and inbox","Order supplies and manage office suppliers","Book rooms, travel and meetings","Handle post and filing","Support managers with admin tasks"]',
      '["Organisation","Office software","Communication","Discretion"]',
      '["Basic bookkeeping","Event planning"]',
      '["Good general education"]', '["Office administration certificate"]',
      '[{"name":"Organisation","level":4},{"name":"Customer focus","level":3},{"name":"Accuracy","level":3},{"name":"Teamwork","level":3}]',
      '[{"name":"Requests completed","target":"Within 2 working days"},{"name":"Office costs","target":"Within budget"}]',
      'Monday to Friday, 08:30 to 17:00', 40),
    ('Warehouse supervisor', 'Operations manager', 'Run the warehouse shift so stock is received, stored and dispatched accurately and safely.',
      '["Plan the shift and give out work","Check goods in and goods out","Run stock counts and fix differences","Keep the warehouse clean, safe and tidy","Train and supervise warehouse operatives"]',
      '["Team supervision","Stock control","Warehouse systems and scanners","Health and safety"]',
      '["Forklift licence","First aid certificate"]',
      '["At least 2 years in a warehouse, 1 supervising"]', '["Health and safety certificate"]',
      '[{"name":"Leadership","level":3},{"name":"Accuracy","level":4},{"name":"Health and safety awareness","level":4},{"name":"Planning and organising","level":3}]',
      '[{"name":"Stock accuracy","target":"99% or better"},{"name":"Orders dispatched same day","target":"98% or better"},{"name":"Lost time incidents","target":"Zero"}]',
      'Shifts, 06:00 to 14:00 or 14:00 to 22:00', 45),
    ('Warehouse operative', 'Warehouse supervisor', 'Receive, pick, pack and dispatch goods accurately and safely.',
      '["Unload and check deliveries","Put stock away in the right place","Pick and pack orders","Load vehicles","Keep the work area clean and report damage"]',
      '["Accuracy","Physical fitness for lifting","Using a scanner","Following safety rules"]',
      '["Forklift licence"]',
      '[]', '["Manual handling certificate"]',
      '[{"name":"Accuracy","level":3},{"name":"Health and safety awareness","level":3},{"name":"Teamwork","level":3},{"name":"Reliability","level":4}]',
      '[{"name":"Pick accuracy","target":"99.5% or better"},{"name":"Lines picked an hour","target":"Set by the supervisor"}]',
      'Shifts, 06:00 to 14:00 or 14:00 to 22:00', 45),
    ('Driver', 'Operations manager', 'Deliver goods to customers safely, on time and in good condition.',
      '["Check the vehicle before every trip","Load and secure goods","Deliver on the planned route and get proof of delivery","Collect returns and payments where needed","Report accidents, damage and defects at once"]',
      '["Safe driving","Route planning","Customer manners","Basic paperwork"]',
      '["Knowledge of the local area","Experience with a delivery app"]',
      '["Valid driving licence for the vehicle class","Clean driving record"]', '["Defensive driving course"]',
      '[{"name":"Health and safety awareness","level":4},{"name":"Reliability","level":4},{"name":"Customer focus","level":3},{"name":"Time management","level":3}]',
      '[{"name":"On-time deliveries","target":"95% or better"},{"name":"Accidents","target":"Zero"},{"name":"Proof of delivery captured","target":"100%"}]',
      'Shifts, early starts, some weekends', 45),
    ('IT support technician', 'Operations manager', 'Keep computers, phones, accounts and systems working and secure for everyone.',
      '["Answer IT requests and fix problems","Set up laptops, phones and accounts for joiners and close them for leavers","Keep software updated and backups running","Look after the network, printers and Wi-Fi","Keep an asset list and follow security rules"]',
      '["Windows and Mac support","Microsoft 365 or Google Workspace admin","Networking basics","Clear explanations for non-technical people"]',
      '["Scripting","Cloud administration"]',
      '["IT support experience or qualification (CompTIA A+ or equivalent)"]', '["Security certificate"]',
      '[{"name":"Technical knowledge","level":4},{"name":"Problem solving","level":4},{"name":"Customer focus","level":3},{"name":"Integrity","level":4}]',
      '[{"name":"Requests resolved","target":"Within 1 working day"},{"name":"Backups checked","target":"Weekly"},{"name":"Joiners set up on day one","target":"100%"}]',
      'Monday to Friday, 08:30 to 17:00, on call by rota', 40)
  ) AS v(title, reports_to, purpose, resp, sk_req, sk_pref, q_req, q_pref, comps, kpis, hours, hpw)
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.role_profiles WHERE tenant_id = p_tenant AND status <> 'archived' AND lower(btrim(title)) = lower(s.title));
    INSERT INTO hr.role_profiles (tenant_id, title, purpose, responsibilities, skills_required, skills_preferred, quals_required, quals_preferred,
        competencies, kpis, working_hours, hours_per_week, status, notes)
      VALUES (p_tenant, s.title, s.purpose, s.resp::jsonb, s.sk_req::jsonb, s.sk_pref::jsonb, s.q_req::jsonb, s.q_pref::jsonb,
        s.comps::jsonb, s.kpis::jsonb, s.hours, s.hpw, 'draft', 'Starter profile. Check and edit it before approving.');
    n := n + 1;
  END LOOP;
  -- Reporting lines between starter roles, only where none is set yet
  UPDATE hr.role_profiles r SET reports_to_id = p.id
    FROM (VALUES ('Operations manager', 'Managing director'), ('Finance manager', 'Managing director'), ('Accountant', 'Finance manager'),
      ('HR manager', 'Managing director'), ('HR officer', 'HR manager'), ('Sales manager', 'Managing director'), ('Sales executive', 'Sales manager'),
      ('Marketing executive', 'Sales manager'), ('Customer service representative', 'Operations manager'), ('Office administrator', 'Operations manager'),
      ('Warehouse supervisor', 'Operations manager'), ('Warehouse operative', 'Warehouse supervisor'), ('Driver', 'Operations manager'),
      ('IT support technician', 'Operations manager')) AS link(child, parent)
    JOIN hr.role_profiles p ON p.tenant_id = p_tenant AND p.status <> 'archived' AND lower(p.title) = lower(link.parent)
    WHERE r.tenant_id = p_tenant AND r.status <> 'archived' AND lower(r.title) = lower(link.child) AND r.reports_to_id IS NULL
      AND r.notes = 'Starter profile. Check and edit it before approving.';
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION hr.roles_role(uuid), hr.require_roles_manager(uuid), hr.role_assignments(uuid), hr.role_text_list(jsonb, int, int),
  hr.role_json(hr.role_profiles), hr.role_training(hr.role_profiles), hr.role_posting(hr.role_profiles)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.roles_overview(uuid), hr.role_get(uuid, uuid), hr.role_save(uuid, jsonb), hr.role_approve(uuid, uuid, date),
  hr.role_delete(uuid, uuid), hr.role_set_employee(uuid, uuid, text, uuid), hr.role_post_job(uuid, uuid, jsonb), hr.role_starter(uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.roles_overview(uuid), hr.role_get(uuid, uuid), hr.role_save(uuid, jsonb), hr.role_approve(uuid, uuid, date),
  hr.role_delete(uuid, uuid), hr.role_set_employee(uuid, uuid, text, uuid), hr.role_post_job(uuid, uuid, jsonb), hr.role_starter(uuid)
  TO authenticated;
