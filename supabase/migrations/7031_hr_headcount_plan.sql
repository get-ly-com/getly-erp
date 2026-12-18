-- 7031: headcount plan (HR > Headcount plan, /dashboard/hr/headcount-plan)
--
-- HR types a planned headcount and a planned cost per department per quarter for a year, and sees
-- them next to what really happened:
--   people      active employees on the last day of the quarter (or today for the current quarter)
--   filled      seats in hr.positions (not closed) with someone in them, today (positions keep no history)
--   open        seats in hr.positions that are open (status active) and empty, today; the drill-down lists them
--   hires       employees whose start_date falls in the quarter
--   leavers     employees whose end_date falls in the quarter
--   cost        a quarter of the yearly pay (hr.pos_yearly_pay) of the people counted above
-- Future quarters have no actuals. The accounting planning page (accounting.*) keeps its own per-person
-- headcount driver for the budget; this plan is the HR view by department and is not linked to it.
--
-- Who sees what: only HR (hr.oo_is_hr) can see or change the plan. Actual cost is pay, so it is only
-- returned to people who can run payroll (hr.can_run_payroll), the same rule as Positions.

CREATE TABLE hr.headcount_plan_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_year INT NOT NULL CHECK (plan_year BETWEEN 2000 AND 2100),
  quarter INT NOT NULL CHECK (quarter BETWEEN 1 AND 4),
  department_id UUID REFERENCES hr.departments(id) ON DELETE CASCADE,
  planned_headcount NUMERIC(8,2) CHECK (planned_headcount >= 0 AND planned_headcount < 1e6),
  planned_cost NUMERIC(14,2) CHECK (planned_cost >= 0 AND planned_cost < 1e12),
  note TEXT CHECK (length(note) <= 500),
  updated_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX headcount_plan_lines_key ON hr.headcount_plan_lines
  (tenant_id, plan_year, quarter, coalesce(department_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX headcount_plan_lines_department ON hr.headcount_plan_lines (department_id);

-- Plan cost is pay: no direct table reads, everything goes through the functions below.
ALTER TABLE hr.headcount_plan_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.headcount_plan_lines FROM PUBLIC, anon, authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.headcount_plan_lines FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

CREATE FUNCTION hr.hc_plan_require_hr(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT hr.oo_is_hr(p_tenant) THEN RAISE EXCEPTION 'Only HR can see the headcount plan'; END IF;
END $$;

-- ============================================================ overview
CREATE FUNCTION hr.hc_plan_overview(p_tenant UUID, p_year INT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_pay BOOLEAN; v_rows JSON; v_now_q INT;
BEGIN
  PERFORM hr.hc_plan_require_hr(p_tenant);
  IF p_year IS NULL OR p_year < 2000 OR p_year > 2100 THEN RAISE EXCEPTION 'Choose a year between 2000 and 2100'; END IF;
  v_pay := hr.can_run_payroll(p_tenant);

  WITH q AS (
    SELECT n AS quarter, make_date(p_year, n * 3 - 2, 1) AS q_start,
      (make_date(p_year, n * 3 - 2, 1) + interval '3 months' - interval '1 day')::date AS q_end
    FROM generate_series(1, 4) n
  ), q2 AS (
    SELECT q.*, CASE WHEN q.q_start > current_date THEN NULL ELSE least(q.q_end, current_date) END AS as_of FROM q
  ), depts AS (
    SELECT d.id, d.name FROM hr.departments d WHERE d.tenant_id = p_tenant
    UNION ALL SELECT NULL::uuid, NULL::text
  ), cells AS (
    SELECT dp.id AS department_id, dp.name AS department, q2.quarter, q2.as_of,
      l.planned_headcount, l.planned_cost, l.note,
      CASE WHEN q2.as_of IS NOT NULL THEN (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant
        AND e.department_id IS NOT DISTINCT FROM dp.id AND (e.start_date IS NULL OR e.start_date <= q2.as_of)
        AND (e.end_date IS NULL OR e.end_date > q2.as_of)) END AS people,
      CASE WHEN q2.as_of IS NOT NULL THEN (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant
        AND e.department_id IS NOT DISTINCT FROM dp.id AND e.start_date BETWEEN q2.q_start AND q2.q_end) END AS hires,
      CASE WHEN q2.as_of IS NOT NULL THEN (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant
        AND e.department_id IS NOT DISTINCT FROM dp.id AND e.end_date BETWEEN q2.q_start AND q2.q_end) END AS leavers,
      CASE WHEN q2.as_of IS NOT NULL AND v_pay THEN (SELECT round(coalesce(sum(hr.pos_yearly_pay(e.id)), 0) / 4, 2) FROM hr.employees e
        WHERE e.tenant_id = p_tenant AND e.department_id IS NOT DISTINCT FROM dp.id
        AND (e.start_date IS NULL OR e.start_date <= q2.as_of) AND (e.end_date IS NULL OR e.end_date > q2.as_of)) END AS actual_cost
    FROM depts dp CROSS JOIN q2
    LEFT JOIN hr.headcount_plan_lines l ON l.tenant_id = p_tenant AND l.plan_year = p_year AND l.quarter = q2.quarter
      AND l.department_id IS NOT DISTINCT FROM dp.id
  ), seats AS (
    SELECT p.department_id,
      count(*) FILTER (WHERE p.employee_id IS NOT NULL) AS filled,
      count(*) FILTER (WHERE p.employee_id IS NULL AND p.status = 'active') AS open
    FROM hr.positions p WHERE p.tenant_id = p_tenant AND p.status <> 'closed' GROUP BY p.department_id
  ), per_dept AS (
    SELECT c.department_id, c.department,
      json_agg(json_build_object('quarter', c.quarter, 'planned_headcount', c.planned_headcount, 'planned_cost', c.planned_cost,
        'note', coalesce(c.note, ''), 'people', c.people, 'hires', c.hires, 'leavers', c.leavers, 'actual_cost', c.actual_cost,
        'has_actuals', c.as_of IS NOT NULL) ORDER BY c.quarter) AS quarters,
      bool_or(c.planned_headcount IS NOT NULL OR c.planned_cost IS NOT NULL OR coalesce(c.people, 0) > 0
        OR coalesce(c.hires, 0) > 0 OR coalesce(c.leavers, 0) > 0) AS has_data
    FROM cells c GROUP BY c.department_id, c.department
  )
  SELECT coalesce(json_agg(json_build_object('department_id', pd.department_id, 'department', pd.department,
      'filled', coalesce(s.filled, 0), 'open', coalesce(s.open, 0), 'quarters', pd.quarters)
      ORDER BY pd.department NULLS LAST), '[]'::json)
  INTO v_rows
  FROM per_dept pd LEFT JOIN seats s ON s.department_id IS NOT DISTINCT FROM pd.department_id
  WHERE pd.department_id IS NOT NULL OR pd.has_data OR coalesce(s.filled, 0) + coalesce(s.open, 0) > 0;

  v_now_q := CASE WHEN extract(year FROM current_date)::int = p_year THEN extract(quarter FROM current_date)::int END;
  RETURN json_build_object('year', p_year, 'current_quarter', v_now_q, 'can_see_pay', v_pay, 'departments', v_rows);
END $$;

-- ============================================================ save one cell
-- Both numbers empty and no note removes the line.
CREATE FUNCTION hr.hc_plan_save(p_tenant UUID, p_year INT, p_quarter INT, p_department UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_hc NUMERIC := nullif(btrim(coalesce(p_data->>'planned_headcount', '')), '')::numeric;
  v_cost NUMERIC := nullif(btrim(coalesce(p_data->>'planned_cost', '')), '')::numeric;
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM hr.hc_plan_require_hr(p_tenant);
  IF p_year IS NULL OR p_year < 2000 OR p_year > 2100 THEN RAISE EXCEPTION 'Choose a year between 2000 and 2100'; END IF;
  IF p_quarter IS NULL OR p_quarter NOT BETWEEN 1 AND 4 THEN RAISE EXCEPTION 'Choose a quarter from 1 to 4'; END IF;
  IF p_department IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = p_department AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Department not found';
  END IF;
  IF v_hc IS NOT NULL AND (v_hc < 0 OR v_hc >= 1e6) THEN RAISE EXCEPTION 'Headcount must be between 0 and 999,999'; END IF;
  IF v_cost IS NOT NULL AND (v_cost < 0 OR v_cost >= 1e12) THEN RAISE EXCEPTION 'Cost must be 0 or more'; END IF;
  IF length(v_note) > 500 THEN RAISE EXCEPTION 'The note is too long (500 characters at most)'; END IF;

  IF v_hc IS NULL AND v_cost IS NULL AND v_note IS NULL THEN
    DELETE FROM hr.headcount_plan_lines WHERE tenant_id = p_tenant AND plan_year = p_year AND quarter = p_quarter
      AND department_id IS NOT DISTINCT FROM p_department;
    RETURN;
  END IF;

  INSERT INTO hr.headcount_plan_lines (tenant_id, plan_year, quarter, department_id, planned_headcount, planned_cost, note)
  VALUES (p_tenant, p_year, p_quarter, p_department, v_hc, v_cost, v_note)
  ON CONFLICT (tenant_id, plan_year, quarter, coalesce(department_id, '00000000-0000-0000-0000-000000000000'::uuid))
  DO UPDATE SET planned_headcount = EXCLUDED.planned_headcount, planned_cost = EXCLUDED.planned_cost, note = EXCLUDED.note,
    updated_by = auth.uid(), updated_at = now();
END $$;

-- ============================================================ copy a quarter forward
-- Copies one quarter's lines into the later quarters of the same year, overwriting them.
CREATE FUNCTION hr.hc_plan_copy_forward(p_tenant UUID, p_year INT, p_quarter INT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_count INT;
BEGIN
  PERFORM hr.hc_plan_require_hr(p_tenant);
  IF p_quarter IS NULL OR p_quarter NOT BETWEEN 1 AND 3 THEN RAISE EXCEPTION 'Choose a quarter from 1 to 3'; END IF;
  INSERT INTO hr.headcount_plan_lines (tenant_id, plan_year, quarter, department_id, planned_headcount, planned_cost, note)
  SELECT l.tenant_id, l.plan_year, t.n, l.department_id, l.planned_headcount, l.planned_cost, l.note
  FROM hr.headcount_plan_lines l CROSS JOIN generate_series(p_quarter + 1, 4) t(n)
  WHERE l.tenant_id = p_tenant AND l.plan_year = p_year AND l.quarter = p_quarter
  ON CONFLICT (tenant_id, plan_year, quarter, coalesce(department_id, '00000000-0000-0000-0000-000000000000'::uuid))
  DO UPDATE SET planned_headcount = EXCLUDED.planned_headcount, planned_cost = EXCLUDED.planned_cost, note = EXCLUDED.note,
    updated_by = auth.uid(), updated_at = now();
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;

-- ============================================================ drill-down: open seats in a department
CREATE FUNCTION hr.hc_plan_open_seats(p_tenant UUID, p_department UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.hc_plan_require_hr(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', p.id, 'number', p.position_number, 'title', rp.title,
      'location', coalesce(p.location, ''), 'fte', p.fte, 'budget_amount', p.budget_amount, 'created_at', p.created_at::date,
      'open_req_number', req.req_number, 'open_req_status', req.status) ORDER BY p.position_number), '[]'::json)
    FROM hr.positions p
    JOIN hr.role_profiles rp ON rp.id = p.role_id
    LEFT JOIN LATERAL (SELECT r.req_number, r.status FROM hr.job_requisitions r
      WHERE r.position_id = p.id AND r.status IN ('draft', 'submitted', 'approved') ORDER BY r.created_at DESC LIMIT 1) req ON true
    WHERE p.tenant_id = p_tenant AND p.status = 'active' AND p.employee_id IS NULL
      AND p.department_id IS NOT DISTINCT FROM p_department);
END $$;

REVOKE EXECUTE ON FUNCTION hr.hc_plan_require_hr(UUID), hr.hc_plan_overview(UUID, INT), hr.hc_plan_save(UUID, INT, INT, UUID, JSONB),
  hr.hc_plan_copy_forward(UUID, INT, INT), hr.hc_plan_open_seats(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.hc_plan_overview(UUID, INT), hr.hc_plan_save(UUID, INT, INT, UUID, JSONB),
  hr.hc_plan_copy_forward(UUID, INT, INT), hr.hc_plan_open_seats(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
