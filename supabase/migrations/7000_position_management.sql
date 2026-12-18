-- 7000: position management (HR > Positions, /saas/hr/positions)
--
-- Plan the company by seats, not by people. A position is one seat in the org: a role profile
-- (hr.role_profiles, from HR > Roles, which already carries the grade/level from Compensation)
-- in a department, reporting to another position, with a yearly budget and FTE. It is vacant until
-- an employee fills it. HR can freeze it (keep it, don't hire) or close it.
-- Job architecture is NOT redefined here: families, levels, grades and pay bands stay in comp.*.
-- From a vacant seat, anyone who can edit starts a draft hiring request (922a) linked to it.
--
-- Who sees what:
--   every member: the structure (which seats exist, who sits where, vacant or not)
--   HR (hr.oo_is_hr): budgets, notes, and can change anything here
--   payroll (hr.can_run_payroll, same rule as Compensation): each person's pay and whether it is inside the band

CREATE TABLE hr.positions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  position_number INT NOT NULL,
  role_id UUID NOT NULL REFERENCES hr.role_profiles(id) ON DELETE RESTRICT,
  department_id UUID REFERENCES hr.departments(id) ON DELETE SET NULL,
  reports_to_id UUID REFERENCES hr.positions(id) ON DELETE SET NULL,
  location TEXT CHECK (length(location) <= 120),
  fte NUMERIC(4,2) NOT NULL DEFAULT 1 CHECK (fte > 0 AND fte <= 1),
  budget_amount NUMERIC(14,2) CHECK (budget_amount >= 0 AND budget_amount < 1e10),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'frozen', 'closed')),
  employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  filled_at DATE,
  notes TEXT CHECK (length(notes) <= 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, position_number),
  CHECK (reports_to_id IS NULL OR reports_to_id <> id),
  CHECK (status <> 'closed' OR employee_id IS NULL)
);
CREATE UNIQUE INDEX positions_one_seat_per_person ON hr.positions (employee_id) WHERE employee_id IS NOT NULL;
CREATE INDEX positions_tenant ON hr.positions (tenant_id, status);
CREATE INDEX positions_role ON hr.positions (role_id);
CREATE INDEX positions_department ON hr.positions (department_id);
CREATE INDEX positions_reports_to ON hr.positions (reports_to_id);

ALTER TABLE hr.job_requisitions ADD COLUMN position_id UUID REFERENCES hr.positions(id) ON DELETE SET NULL;
CREATE INDEX job_requisitions_position ON hr.job_requisitions (position_id);

-- Budgets are pay: no direct table reads; everyone goes through positions_overview.
ALTER TABLE hr.positions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.positions FROM PUBLIC, anon, authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.positions FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

CREATE FUNCTION hr.pos_require_hr(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT hr.oo_is_hr(p_tenant) THEN RAISE EXCEPTION 'Only HR can change positions'; END IF;
END $$;

-- Yearly pay for an employee, in the same unit as pay bands (hourly turned into a year at 52 weeks).
CREATE FUNCTION hr.pos_yearly_pay(p_employee UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN c.pay_type = 'hourly' THEN round(c.amount * c.hours_per_week * 52, 2) ELSE c.amount END
  FROM hr.compensation c WHERE c.employee_id = p_employee AND c.amount > 0;
$$;

-- ============================================================ overview
CREATE FUNCTION hr.positions_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_pay BOOLEAN; v_positions JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  v_pay := hr.can_run_payroll(p_tenant);

  WITH p AS (
    SELECT p.*, rp.title, rp.grade_id, g.code AS grade, g.rank AS grade_rank, b.min_amount AS band_min, b.max_amount AS band_max,
      b.currency AS band_currency, d.name AS department,
      e.first_name || CASE WHEN e.last_name <> '' THEN ' ' || e.last_name ELSE '' END AS employee, e.end_date AS employee_end,
      CASE WHEN p.employee_id IS NOT NULL AND v_pay THEN hr.pos_yearly_pay(p.employee_id) END AS pay,
      up.position_number AS reports_to_number, urp.title AS reports_to_title,
      req.id AS open_req_id, req.status AS open_req_status, req.req_number AS open_req_number
    FROM hr.positions p
    JOIN hr.role_profiles rp ON rp.id = p.role_id
    LEFT JOIN comp.grades g ON g.id = rp.grade_id
    LEFT JOIN LATERAL (SELECT * FROM comp.bands b WHERE b.grade_id = rp.grade_id ORDER BY b.published DESC LIMIT 1) b ON true
    LEFT JOIN hr.departments d ON d.id = p.department_id
    LEFT JOIN hr.employees e ON e.id = p.employee_id
    LEFT JOIN hr.positions up ON up.id = p.reports_to_id
    LEFT JOIN hr.role_profiles urp ON urp.id = up.role_id
    LEFT JOIN LATERAL (SELECT r.id, r.status, r.req_number FROM hr.job_requisitions r
      WHERE r.position_id = p.id AND r.status IN ('draft', 'submitted', 'approved') ORDER BY r.created_at DESC LIMIT 1) req ON true
    WHERE p.tenant_id = p_tenant
  )
  SELECT coalesce(json_agg(json_build_object(
      'id', id, 'number', position_number, 'title', title, 'role_id', role_id, 'grade', grade, 'grade_rank', grade_rank,
      'department_id', department_id, 'department', department, 'location', coalesce(location, ''),
      'reports_to_id', reports_to_id, 'reports_to', CASE WHEN reports_to_id IS NOT NULL THEN 'P-' || reports_to_number || ' ' || reports_to_title END,
      'fte', fte, 'status', status,
      'state', CASE WHEN status = 'closed' THEN 'closed' WHEN status = 'frozen' THEN 'frozen' WHEN employee_id IS NULL THEN 'vacant' ELSE 'filled' END,
      'employee_id', employee_id, 'employee', employee, 'filled_at', filled_at, 'leaving_on', employee_end,
      'notes', CASE WHEN v_hr THEN coalesce(notes, '') ELSE '' END,
      'budget_amount', CASE WHEN v_hr THEN budget_amount END,
      'pay', pay,
      'band', CASE WHEN v_pay AND (band_min IS NOT NULL OR band_max IS NOT NULL)
                   THEN json_build_object('min', band_min, 'max', band_max, 'currency', band_currency) END,
      'pay_band', CASE WHEN pay IS NULL THEN NULL
                       WHEN band_min IS NOT NULL AND pay < band_min THEN 'below'
                       WHEN band_max IS NOT NULL AND pay > band_max THEN 'above'
                       WHEN band_min IS NULL AND band_max IS NULL THEN NULL ELSE 'inside' END,
      'open_req_id', open_req_id, 'open_req_status', open_req_status, 'open_req_number', open_req_number
    ) ORDER BY department NULLS LAST, grade_rank DESC NULLS LAST, position_number), '[]'::json)
  INTO v_positions FROM p;

  RETURN json_build_object(
    'can_manage', v_hr,
    'can_see_pay', v_pay,
    'positions', v_positions,
    'roles', (SELECT coalesce(json_agg(json_build_object('id', rp.id, 'title', rp.title, 'grade', g.code,
        'department_id', rp.department_id, 'location', coalesce(rp.location, ''),
        'fte', CASE WHEN rp.employment_type = 'part_time' THEN 0.5 ELSE 1 END) ORDER BY rp.title), '[]'::json)
      FROM hr.role_profiles rp LEFT JOIN comp.grades g ON g.id = rp.grade_id
      WHERE rp.tenant_id = p_tenant AND rp.status = 'active'),
    'departments', (SELECT coalesce(json_agg(json_build_object('id', id, 'name', name) ORDER BY name), '[]'::json) FROM hr.departments WHERE tenant_id = p_tenant),
    'employees', CASE WHEN v_hr THEN (SELECT coalesce(json_agg(json_build_object('id', e.id,
        'name', e.first_name || CASE WHEN e.last_name <> '' THEN ' ' || e.last_name ELSE '' END,
        'job_title', coalesce(e.job_title, ''),
        'position', (SELECT 'P-' || x.position_number FROM hr.positions x WHERE x.employee_id = e.id))
        ORDER BY e.first_name, e.last_name), '[]'::json)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)) ELSE '[]'::json END,
    'stats', (SELECT json_build_object(
        'open', count(*) FILTER (WHERE status <> 'closed'),
        'filled', count(*) FILTER (WHERE status = 'active' AND employee_id IS NOT NULL),
        'vacant', count(*) FILTER (WHERE status = 'active' AND employee_id IS NULL),
        'frozen', count(*) FILTER (WHERE status = 'frozen'),
        'fte', coalesce(sum(fte) FILTER (WHERE status <> 'closed'), 0),
        'budget', CASE WHEN v_hr THEN coalesce(sum(budget_amount) FILTER (WHERE status = 'active'), 0) END,
        'vacant_budget', CASE WHEN v_hr THEN coalesce(sum(budget_amount) FILTER (WHERE status = 'active' AND employee_id IS NULL), 0) END,
        'people_without_position', (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
            AND NOT EXISTS (SELECT 1 FROM hr.positions x WHERE x.employee_id = e.id)))
      FROM hr.positions WHERE tenant_id = p_tenant));
END $$;

-- ============================================================ save
CREATE FUNCTION hr.position_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := p_id;
  v_role UUID := nullif(p_data->>'role_id', '')::uuid;
  v_department UUID := nullif(p_data->>'department_id', '')::uuid;
  v_reports UUID := nullif(p_data->>'reports_to_id', '')::uuid;
  v_fte NUMERIC := coalesce(nullif(p_data->>'fte', '')::numeric, 1);
  v_budget NUMERIC := nullif(p_data->>'budget_amount', '')::numeric;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_next INT;
  v_walk UUID;
  v_steps INT := 0;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  IF v_role IS NULL OR NOT EXISTS (SELECT 1 FROM hr.role_profiles WHERE id = v_role AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the role for this position';
  END IF;
  IF v_department IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_department AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Department not found'; END IF;
  IF v_fte <= 0 OR v_fte > 1 THEN RAISE EXCEPTION 'FTE must be more than 0 and at most 1 (1 = full time)'; END IF;
  IF v_budget IS NOT NULL AND (v_budget < 0 OR v_budget >= 1e10) THEN RAISE EXCEPTION 'Budget must be between 0 and 9,999,999,999'; END IF;
  IF v_status NOT IN ('active', 'frozen', 'closed') THEN RAISE EXCEPTION 'Choose open, frozen or closed'; END IF;
  IF length(p_data->>'location') > 120 OR length(p_data->>'notes') > 2000 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF v_reports IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM hr.positions WHERE id = v_reports AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'The manager position was not found'; END IF;
    IF v_reports = v_id THEN RAISE EXCEPTION 'A position can''t report to itself'; END IF;
    v_walk := v_reports;
    WHILE v_walk IS NOT NULL AND v_steps < 500 LOOP
      IF v_walk = v_id THEN RAISE EXCEPTION 'That would make a reporting loop'; END IF;
      SELECT reports_to_id INTO v_walk FROM hr.positions WHERE id = v_walk;
      v_steps := v_steps + 1;
    END LOOP;
  END IF;

  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7000));
    SELECT coalesce(max(position_number), 0) + 1 INTO v_next FROM hr.positions WHERE tenant_id = p_tenant;
    INSERT INTO hr.positions (tenant_id, position_number, role_id) VALUES (p_tenant, v_next, v_role) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM hr.positions WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Position not found';
  END IF;

  UPDATE hr.positions SET role_id = v_role, department_id = v_department, reports_to_id = v_reports,
    location = nullif(btrim(p_data->>'location'), ''), fte = v_fte, budget_amount = v_budget, status = v_status,
    employee_id = CASE WHEN v_status = 'closed' THEN NULL ELSE employee_id END,
    filled_at = CASE WHEN v_status = 'closed' THEN NULL ELSE filled_at END,
    notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant;
  RETURN v_id;
END $$;

-- Put a person in a seat (p_employee NULL = make it vacant). A person sits in one seat at a time:
-- filling a seat moves them out of any other. Their record takes the role title and department,
-- and their role profile link is set to this role.
CREATE FUNCTION hr.position_fill(p_tenant UUID, p_id UUID, p_employee UUID, p_from DATE DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.positions; v_title TEXT;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  SELECT * INTO r FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Position not found'; END IF;
  IF p_employee IS NULL THEN
    UPDATE hr.positions SET employee_id = NULL, filled_at = NULL, updated_at = now() WHERE id = p_id;
    RETURN;
  END IF;
  IF r.status <> 'active' THEN RAISE EXCEPTION 'Reopen the position before filling it'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant AND (end_date IS NULL OR end_date >= current_date)) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  UPDATE hr.positions SET employee_id = NULL, filled_at = NULL, updated_at = now()
  WHERE tenant_id = p_tenant AND employee_id = p_employee AND id <> p_id;
  UPDATE hr.positions SET employee_id = p_employee, filled_at = coalesce(p_from, current_date), updated_at = now() WHERE id = p_id;
  SELECT title INTO v_title FROM hr.role_profiles WHERE id = r.role_id;
  UPDATE hr.employees SET job_title = left(v_title, 100), department_id = coalesce(r.department_id, department_id), updated_at = now()
  WHERE id = p_employee AND tenant_id = p_tenant;
  INSERT INTO hr.role_profile_links (employee_id, tenant_id, role_id, set_by, set_at)
  VALUES (p_employee, p_tenant, r.role_id, auth.uid(), now())
  ON CONFLICT (employee_id) DO UPDATE SET role_id = EXCLUDED.role_id, set_by = EXCLUDED.set_by, set_at = EXCLUDED.set_at;
END $$;

CREATE FUNCTION hr.position_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  IF EXISTS (SELECT 1 FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant AND employee_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Someone sits in this position. Make it vacant or close it first.';
  END IF;
  DELETE FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Position not found'; END IF;
END $$;

-- From a vacant seat, start a draft hiring request (922a) filled in from the position.
CREATE FUNCTION hr.position_request_hire(p_tenant UUID, p_id UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.positions; v_role hr.role_profiles; v_req UUID;
BEGIN
  PERFORM hr.req_require_member(p_tenant);
  SELECT * INTO r FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Position not found'; END IF;
  IF r.status <> 'active' OR r.employee_id IS NOT NULL THEN RAISE EXCEPTION 'Only an open, vacant position can be hired for'; END IF;
  IF EXISTS (SELECT 1 FROM hr.job_requisitions WHERE position_id = p_id AND status IN ('draft', 'submitted', 'approved')) THEN
    RAISE EXCEPTION 'There is already a hiring request for this position';
  END IF;
  SELECT * INTO v_role FROM hr.role_profiles WHERE id = r.role_id;
  v_req := hr.requisition_save(p_tenant, NULL, jsonb_build_object(
    'title', left(v_role.title, 120), 'department_id', r.department_id, 'location', coalesce(r.location, v_role.location), 'openings', 1,
    'employment_type', CASE WHEN r.fte < 1 THEN 'part_time' ELSE coalesce(v_role.employment_type, 'full_time') END,
    'work_mode', coalesce(v_role.work_mode, 'on_site'),
    'reason', 'new_role', 'justification', format('Fills position P-%s.', r.position_number)), false);
  UPDATE hr.job_requisitions SET position_id = p_id WHERE id = v_req;
  RETURN v_req;
END $$;

REVOKE EXECUTE ON FUNCTION hr.pos_require_hr(UUID), hr.pos_yearly_pay(UUID), hr.positions_overview(UUID),
  hr.position_save(UUID, UUID, JSONB), hr.position_fill(UUID, UUID, UUID, DATE),
  hr.position_delete(UUID, UUID), hr.position_request_hire(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.positions_overview(UUID), hr.position_save(UUID, UUID, JSONB), hr.position_fill(UUID, UUID, UUID, DATE),
  hr.position_delete(UUID, UUID), hr.position_request_hire(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
