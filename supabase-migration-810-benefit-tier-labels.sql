-- 810: Payslip lines showed the raw tier code (e.g. "employee_spouse"); show plain words instead.
CREATE OR REPLACE FUNCTION hr.benefit_costs(p_tenant UUID, p_employee UUID, p_start DATE, p_end DATE, p_gross NUMERIC)
RETURNS TABLE (plan_name TEXT, tier TEXT, employee_amount NUMERIC, employer_amount NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT b.name,
    CASE e.tier WHEN 'employee' THEN 'employee only' WHEN 'employee_spouse' THEN 'with spouse or partner'
      WHEN 'employee_children' THEN 'with children' WHEN 'family' THEN 'family' ELSE NULL END,
    round(CASE WHEN e.cost_basis = 'percent' THEN coalesce(p_gross, 0) * coalesce(e.employee_cost, 0) / 100 ELSE coalesce(e.employee_cost, 0) END, 2),
    round(CASE WHEN e.cost_basis = 'percent' THEN coalesce(p_gross, 0) * coalesce(e.employer_cost, 0) / 100 ELSE coalesce(e.employer_cost, 0) END, 2)
  FROM comp.enrollments e JOIN comp.benefit_plans b ON b.id = e.plan_id
  WHERE e.tenant_id = p_tenant AND e.employee_id = p_employee AND e.status = 'approved'
    AND coalesce(e.coverage_start, p_start) <= p_end AND (e.coverage_end IS NULL OR e.coverage_end >= p_start)
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION hr.benefit_costs(UUID, UUID, DATE, DATE, NUMERIC) FROM PUBLIC, anon, authenticated;
