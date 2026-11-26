-- 804: Succession planning. HR admins (and line managers, for roles held by people in their own reporting
-- line) mark key roles, name successors with readiness, flight risk, potential and a development note,
-- and see a 9-box (performance x potential). Performance comes from the person's latest completed appraisal
-- (hr.appraisals, migration 721) unless a manager sets it by hand. Nothing here is visible to the successors
-- themselves: it is private HR data. (Note: another migration also uses the number 804, hr-rota; this one is
-- recorded as 804_hr_succession.)

CREATE TABLE IF NOT EXISTS hr.key_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (length(title) BETWEEN 1 AND 120),
  incumbent_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  criticality text NOT NULL DEFAULT 'high' CHECK (criticality IN ('high', 'medium', 'low')),
  incumbent_flight_risk text CHECK (incumbent_flight_risk IN ('low', 'medium', 'high')),
  notes text CHECK (length(notes) <= 2000),
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS key_roles_tenant_idx ON hr.key_roles (tenant_id);
CREATE INDEX IF NOT EXISTS key_roles_incumbent_idx ON hr.key_roles (incumbent_id);

CREATE TABLE IF NOT EXISTS hr.successors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  role_id uuid NOT NULL REFERENCES hr.key_roles(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  readiness text NOT NULL DEFAULT '1_2_years' CHECK (readiness IN ('now', '1_2_years', '3_plus_years')),
  flight_risk text NOT NULL DEFAULT 'low' CHECK (flight_risk IN ('low', 'medium', 'high')),
  performance int CHECK (performance BETWEEN 1 AND 3),
  potential int NOT NULL DEFAULT 2 CHECK (potential BETWEEN 1 AND 3),
  development_note text CHECK (length(development_note) <= 3000),
  created_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (role_id, employee_id)
);
CREATE INDEX IF NOT EXISTS successors_tenant_idx ON hr.successors (tenant_id);
CREATE INDEX IF NOT EXISTS successors_employee_idx ON hr.successors (employee_id);

ALTER TABLE hr.key_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.successors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.key_roles, hr.successors FROM anon, authenticated;

-- Latest completed appraisal rating (1-5) mapped to the 9-box performance axis (1 low, 2 solid, 3 high)
CREATE OR REPLACE FUNCTION hr.succession_appraisal_rating(p_tenant uuid, p_employee uuid)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT a.manager_rating FROM hr.appraisals a
  WHERE a.tenant_id = p_tenant AND a.employee_id = p_employee AND a.status = 'completed' AND a.manager_rating IS NOT NULL
  ORDER BY a.manager_submitted_at DESC NULLS LAST LIMIT 1;
$$;
REVOKE ALL ON FUNCTION hr.succession_appraisal_rating(uuid, uuid) FROM public, anon, authenticated;

-- May the caller plan succession for this role? Admins always; a line manager when the incumbent reports into them
CREATE OR REPLACE FUNCTION hr.succession_can_edit(p_tenant uuid, p_role uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant) OR EXISTS (
    SELECT 1 FROM hr.key_roles r WHERE r.id = p_role AND r.tenant_id = p_tenant
      AND (r.created_by = auth.uid() OR (r.incumbent_id IS NOT NULL AND comp.in_chain(p_tenant, r.incumbent_id))));
$$;
REVOKE ALL ON FUNCTION hr.succession_can_edit(uuid, uuid) FROM public, anon, authenticated;

-- Does the caller manage anyone? (managers may use the page for their own reporting line)
CREATE OR REPLACE FUNCTION hr.succession_is_line_manager(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM hr.employees m JOIN hr.employees e ON e.manager_id = m.id
    WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND (e.end_date IS NULL OR e.end_date >= current_date));
$$;
REVOKE ALL ON FUNCTION hr.succession_is_line_manager(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.succession_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_admin := hr.is_manager(p_tenant);
  PERFORM access.check(p_tenant, true, v_admin OR hr.succession_is_line_manager(p_tenant),
    'Succession plans are for managers and HR admins only');
  RETURN jsonb_build_object(
    'is_admin', v_admin,
    'roles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'incumbent_id', r.incumbent_id,
        'incumbent', hr.person_name(r.incumbent_id), 'incumbent_job', (SELECT job_title FROM hr.employees WHERE id = r.incumbent_id),
        'criticality', r.criticality, 'incumbent_flight_risk', r.incumbent_flight_risk, 'notes', r.notes, 'is_active', r.is_active,
        'can_edit', hr.succession_can_edit(p_tenant, r.id),
        'successors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'employee_id', s.employee_id,
            'name', hr.person_name(s.employee_id), 'job_title', e.job_title, 'readiness', s.readiness, 'flight_risk', s.flight_risk,
            'performance', s.performance, 'potential', s.potential, 'development_note', s.development_note,
            'appraisal_rating', hr.succession_appraisal_rating(p_tenant, s.employee_id))
          ORDER BY CASE s.readiness WHEN 'now' THEN 1 WHEN '1_2_years' THEN 2 ELSE 3 END, e.first_name)
          FROM hr.successors s JOIN hr.employees e ON e.id = s.employee_id WHERE s.role_id = r.id), '[]'::jsonb))
      ORDER BY r.is_active DESC, CASE r.criticality WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END, r.title)
      FROM hr.key_roles r WHERE r.tenant_id = p_tenant
        AND (v_admin OR r.created_by = auth.uid() OR (r.incumbent_id IS NOT NULL AND comp.in_chain(p_tenant, r.incumbent_id)))), '[]'::jsonb),
    -- people the caller may name: everyone for admins, their own reporting line for managers
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id), 'job_title', e.job_title,
        'appraisal_rating', hr.succession_appraisal_rating(p_tenant, e.id)) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
        AND (v_admin OR comp.in_chain(p_tenant, e.id))), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION hr.key_role_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_title text := btrim(left(coalesce(p_data->>'title', ''), 120));
  v_inc uuid := nullif(p_data->>'incumbent_id', '')::uuid; v_admin boolean := hr.is_manager(p_tenant);
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, true, v_admin OR hr.succession_is_line_manager(p_tenant), 'Only managers and HR admins plan succession');
  IF v_title = '' THEN RAISE EXCEPTION 'Name the role'; END IF;
  IF v_inc IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_inc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That person was not found'; END IF;
    IF NOT v_admin AND NOT comp.in_chain(p_tenant, v_inc) THEN RAISE EXCEPTION 'You can only plan for roles in your own reporting line' USING ERRCODE = '42501'; END IF;
  ELSIF NOT v_admin THEN
    RAISE EXCEPTION 'Choose who holds the role now' ;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.key_roles (tenant_id, title, incumbent_id, criticality, incumbent_flight_risk, notes)
      VALUES (p_tenant, v_title, v_inc, coalesce(nullif(p_data->>'criticality', ''), 'high'),
        nullif(p_data->>'incumbent_flight_risk', ''), nullif(btrim(left(p_data->>'notes', 2000)), '')) RETURNING id INTO v_id;
  ELSE
    IF NOT hr.succession_can_edit(p_tenant, v_id) THEN RAISE EXCEPTION 'You cannot change this role' USING ERRCODE = '42501'; END IF;
    UPDATE hr.key_roles SET title = v_title, incumbent_id = v_inc, criticality = coalesce(nullif(p_data->>'criticality', ''), 'high'),
      incumbent_flight_risk = nullif(p_data->>'incumbent_flight_risk', ''), notes = nullif(btrim(left(p_data->>'notes', 2000)), ''),
      is_active = coalesce((p_data->>'is_active')::boolean, is_active), updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That role was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION hr.successor_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role uuid := nullif(p_data->>'role_id', '')::uuid; v_emp uuid := nullif(p_data->>'employee_id', '')::uuid; v_id uuid;
  v_perf int := nullif(p_data->>'performance', '')::int;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, true, hr.succession_can_edit(p_tenant, v_role), 'Only managers and HR admins plan succession');
  IF NOT EXISTS (SELECT 1 FROM hr.key_roles WHERE id = v_role AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'That role was not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a successor'; END IF;
  IF NOT hr.is_manager(p_tenant) AND NOT comp.in_chain(p_tenant, v_emp) THEN RAISE EXCEPTION 'You can only name people in your own reporting line' USING ERRCODE = '42501'; END IF;
  IF v_emp = (SELECT incumbent_id FROM hr.key_roles WHERE id = v_role) THEN RAISE EXCEPTION 'The person who holds the role cannot be their own successor'; END IF;
  INSERT INTO hr.successors (tenant_id, role_id, employee_id, readiness, flight_risk, performance, potential, development_note)
    VALUES (p_tenant, v_role, v_emp, coalesce(nullif(p_data->>'readiness', ''), '1_2_years'), coalesce(nullif(p_data->>'flight_risk', ''), 'low'),
      v_perf, coalesce(nullif(p_data->>'potential', '')::int, 2), nullif(btrim(left(p_data->>'development_note', 3000)), ''))
    ON CONFLICT (role_id, employee_id) DO UPDATE SET readiness = excluded.readiness, flight_risk = excluded.flight_risk,
      performance = excluded.performance, potential = excluded.potential, development_note = excluded.development_note, updated_at = now()
    RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION hr.successor_remove(p_tenant uuid, p_successor uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role uuid;
BEGIN
  SELECT role_id INTO v_role FROM hr.successors WHERE id = p_successor AND tenant_id = p_tenant;
  IF v_role IS NULL THEN RAISE EXCEPTION 'That successor was not found'; END IF;
  PERFORM access.check(p_tenant, true, hr.succession_can_edit(p_tenant, v_role), 'Only managers and HR admins plan succession');
  DELETE FROM hr.successors WHERE id = p_successor;
END $$;

REVOKE ALL ON FUNCTION hr.succession_overview(uuid), hr.key_role_save(uuid, jsonb), hr.successor_save(uuid, jsonb),
  hr.successor_remove(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.succession_overview(uuid), hr.key_role_save(uuid, jsonb), hr.successor_save(uuid, jsonb),
  hr.successor_remove(uuid, uuid) TO authenticated;
