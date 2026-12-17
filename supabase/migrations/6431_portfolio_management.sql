-- Portfolio management: resource utilization and project profitability. Migration 6430.
-- Gap register category 37 "Portfolio Management" was entirely unbuilt. A prior audit found two
-- genuinely useful reports in a retired, unwired, single-tenant seed draft: workspace.resource_utilization
-- (hours_available/billable/internal/unbilled, utilization_percentage, revenue_per_hour) and
-- workspace.project_profitability (total_revenue, total_labor_cost, total_material_cost, total_overhead,
-- gross_profit, profit_margin_percentage, utilization_rate_percentage, status_health). That schema has
-- exactly 6 rows per table, no migration history, and is retired -- nothing here reads from it or depends
-- on it at runtime.
--
-- What already exists and is reused as-is: projects.time_entries (hours, rate, billable, invoice_id,
-- entry_date, user_id, project_id), projects.people (tenant_id, user_id, bill_rate, cost_rate,
-- weekly_hours), projects.milestones (amount, reached_at), and accounting.purchase_orders (amount,
-- project_id, status). projects.allocations has 0 rows and is not used as a data source.
--
-- New here: two read-only SECURITY DEFINER functions that aggregate raw numbers only. Every derived
-- figure (hours_available, utilization %, gross profit, margin %, status_health) is computed in the
-- accounting service (./portfolio-calc.js) instead of here, so the business rule stays one small,
-- tested, pure function rather than logic duplicated in SQL. No new table: a computed read is enough,
-- since projects.allocations (the obvious place for a stored rollup) has no rows to keep in sync.
--
-- projects.projects has no direct table grant (see migration 6320's note); these functions reach it,
-- and projects.people (which has its own narrower "manager_rows" RLS policy), the same way
-- projects.schedule_source() and projects.resource_match_task_source() already do: an explicit
-- role check against public.tenant_members before reading anything, then a SECURITY DEFINER read that
-- bypasses each table's own RLS. Financial data: owner, admin and accountant only -- viewer is excluded,
-- matching this codebase's convention for budget and financial reports (e.g. accounting.audit_log).
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Resource utilization: one row per (user, year, month) that has any time logged, aggregated from
--    projects.time_entries, with each person's weekly_hours baseline from projects.people alongside it
--    (NULL when that person has no projects.people row at all, so the caller never mistakes "no data"
--    for "zero capacity"). p_year/p_month/p_user each narrow the result; NULL means "every value".
CREATE OR REPLACE FUNCTION projects.resource_utilization_raw(p_tenant UUID, p_year INT DEFAULT NULL, p_month INT DEFAULT NULL, p_user UUID DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                  WHERE m.tenant_id = p_tenant AND m.user_id = (select auth.uid())
                    AND m.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'You don''t have access to that' USING ERRCODE = '42501';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'user_id', t.user_id, 'year', t.year, 'month', t.month,
             'hours_billable', t.hours_billable, 'hours_internal', t.hours_internal,
             'hours_unbilled', t.hours_unbilled, 'billed_revenue', t.billed_revenue,
             'weekly_hours', p.weekly_hours)
           ORDER BY t.year DESC, t.month DESC, t.user_id)
      FROM (
        SELECT
          e.user_id,
          extract(year FROM e.entry_date)::INT AS year,
          extract(month FROM e.entry_date)::INT AS month,
          sum(e.hours) FILTER (WHERE e.billable) AS hours_billable,
          sum(e.hours) FILTER (WHERE NOT e.billable) AS hours_internal,
          sum(e.hours) FILTER (WHERE e.billable AND e.invoice_id IS NULL) AS hours_unbilled,
          sum(e.hours * e.rate) FILTER (WHERE e.billable) AS billed_revenue
        FROM projects.time_entries e
       WHERE e.tenant_id = p_tenant
         AND (p_year IS NULL OR extract(year FROM e.entry_date)::INT = p_year)
         AND (p_month IS NULL OR extract(month FROM e.entry_date)::INT = p_month)
         AND (p_user IS NULL OR e.user_id = p_user)
       GROUP BY e.user_id, extract(year FROM e.entry_date), extract(month FROM e.entry_date)
      ) t
      LEFT JOIN projects.people p ON p.tenant_id = p_tenant AND p.user_id = t.user_id
    ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION projects.resource_utilization_raw(UUID, INT, INT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.resource_utilization_raw(UUID, INT, INT, UUID) TO authenticated;

-- 2. Project profitability: one project's revenue, labor cost and material cost, aggregated raw.
--    time_revenue: billable projects.time_entries (hours * rate). milestone_revenue: reached
--    projects.milestones.amount (covers fixed-price projects billed by milestone, not just time and
--    materials). labor_cost: time_entries.hours * that entry's own user's projects.people.cost_rate
--    (0 when the person has no people row, so a missing cost rate under-costs rather than erroring).
--    material_cost: accounting.purchase_orders.amount for this project, approved or billed only
--    (draft/pending/rejected purchase orders are not a committed cost yet). billable_hours/total_hours
--    feed utilization_rate_percentage in the accounting service. Returns NULL when the project is not
--    found in this tenant, the same NULL-if-not-found shape as projects.schedule_source().
CREATE OR REPLACE FUNCTION projects.project_profitability_raw(p_tenant UUID, p_project UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_time_revenue NUMERIC;
  v_labor_cost NUMERIC;
  v_billable_hours NUMERIC;
  v_total_hours NUMERIC;
  v_milestone_revenue NUMERIC;
  v_material_cost NUMERIC;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                  WHERE m.tenant_id = p_tenant AND m.user_id = (select auth.uid())
                    AND m.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'You don''t have access to that' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM projects.projects pr WHERE pr.id = p_project AND pr.tenant_id = p_tenant) THEN
    RETURN NULL;
  END IF;

  SELECT
    coalesce(sum(e.hours * e.rate) FILTER (WHERE e.billable), 0),
    coalesce(sum(e.hours * coalesce(p.cost_rate, 0)), 0),
    coalesce(sum(e.hours) FILTER (WHERE e.billable), 0),
    coalesce(sum(e.hours), 0)
    INTO v_time_revenue, v_labor_cost, v_billable_hours, v_total_hours
    FROM projects.time_entries e
    LEFT JOIN projects.people p ON p.tenant_id = p_tenant AND p.user_id = e.user_id
   WHERE e.tenant_id = p_tenant AND e.project_id = p_project;

  SELECT coalesce(sum(m.amount), 0) INTO v_milestone_revenue
    FROM projects.milestones m
   WHERE m.tenant_id = p_tenant AND m.project_id = p_project AND m.reached_at IS NOT NULL;

  SELECT coalesce(sum(po.amount), 0) INTO v_material_cost
    FROM accounting.purchase_orders po
   WHERE po.tenant_id = p_tenant AND po.project_id = p_project AND po.status IN ('approved', 'billed');

  RETURN jsonb_build_object(
    'project_id', p_project,
    'time_revenue', v_time_revenue,
    'milestone_revenue', v_milestone_revenue,
    'labor_cost', v_labor_cost,
    'material_cost', v_material_cost,
    'billable_hours', v_billable_hours,
    'total_hours', v_total_hours);
END;
$$;

REVOKE ALL ON FUNCTION projects.project_profitability_raw(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.project_profitability_raw(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
