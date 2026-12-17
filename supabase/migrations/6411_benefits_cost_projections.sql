-- Benefits Management gap register (category 16): benefits cost projections.
-- Migration 6411.
-- CHECKED LIVE FIRST (project tgnlwebvbuppafytztym) before writing anything here:
--   - comp.benefit_plans, comp.benefit_waivers, comp.coverage_tiers, comp.enrollment_windows,
--     comp.enrollments, comp.enrollment_dependants, comp.dependants, comp.dependant_checks already
--     exist LIVE, with comp.my_benefits / comp.enrolment_* / comp.bn8113_advise / comp.bn8115_check /
--     comp.bn8116_compliance / comp.save_benefit_plan already live too (a sibling wave-12 agent's
--     "decision tree enrollment" work, already applied - not by us, and not represented by any
--     migration file in this worktree's history, which is itself worth the orchestrator's attention).
--   - comp.bn8114_projection is ALSO already live and already does the company-wide budget
--     projection half of this task (sums comp.enrollments forward by month, broken down by plan,
--     with an optional yearly rise%). It gates on comp.require_hr (owner/admin only).
--   - There is no payroll "pay frequency" field anywhere (checked payroll.tax_filings/
--     filing_calendar - those model filing periods, not pay runs); every cost column across
--     comp.benefit_plans/comp.coverage_tiers/comp.enrollments is a flat monthly amount. So "per
--     paycheck" here is a pure months-per-year conversion the caller chooses (12/24/26/52), not a
--     stored per-employee fact.
--   - public.tenant_members.role is confirmed owner/admin/accountant/viewer only (tenant_members_role_check).
-- What THIS migration adds, narrowly, on top of what already exists:
--   1. comp.benefit_plans / comp.coverage_tiers created IF NOT EXISTS, matching the live shape, as a
--      safe no-op here and a safety net on any environment where the sibling's migration has not
--      landed yet (reconciled at merge time by the orchestrator, not by this branch).
--   2. comp.benefits_cost_projection(p_tenant, p_months, p_include_pending) - a budget-planning
--      projection in its own right, open to owner/admin/accountant (comp.bn8114_projection is
--      owner/admin only; accountants need this for budget planning per this task's spec, so this is
--      additive, not a replacement for comp.bn8114_projection).
--   3. comp.benefit_cost_preview(p_tenant, p_employee, p_plan, p_tier, p_periods_per_year,
--      p_dependants) - pure arithmetic, no persistence: what a candidate plan/tier choice (not yet
--      enrolled) would cost per pay period, for the employee themselves or owner/admin/accountant.
-- Deterministic only - no AI/ML anywhere in this migration.
-- RLS roles: owner, admin, accountant can call the projection; owner, admin, accountant or the
-- employee themselves can call the preview; a plain viewer gets neither (projections and previews
-- are budget/financial data, same bar as comp.market_data_sources' write roles) - viewer still reads
-- plan definitions via comp.benefit_plans' existing access_view/member_rows SELECT policies, untouched
-- here.
-- NOT APPLIED. Live database apply needs the founder's yes. Additive only.

-- ---------------------------------------------------------------------------
-- 1. Safety-net tables (no-op where the sibling's migration already created them).
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comp.benefit_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  kind TEXT NOT NULL,
  provider TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  cost_basis TEXT NOT NULL DEFAULT 'fixed',
  employee_cost NUMERIC NOT NULL DEFAULT 0,
  employer_cost NUMERIC NOT NULL DEFAULT 0,
  dependant_employee_cost NUMERIC NOT NULL DEFAULT 0,
  dependant_employer_cost NUMERIC NOT NULL DEFAULT 0,
  max_dependants INTEGER NOT NULL DEFAULT 0,
  eligible_types TEXT[] NOT NULL DEFAULT ARRAY['full_time', 'part_time'],
  min_tenure_months INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS comp.coverage_tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES comp.benefit_plans(id) ON DELETE CASCADE,
  tier TEXT NOT NULL,
  employee_cost NUMERIC NOT NULL DEFAULT 0,
  employer_cost NUMERIC NOT NULL DEFAULT 0
);

ALTER TABLE comp.benefit_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE comp.coverage_tiers ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'comp' AND tablename = 'benefit_plans' AND policyname = 'member_rows') THEN
    CREATE POLICY member_rows ON comp.benefit_plans FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT hr.my_tenant_ids()));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'comp' AND tablename = 'coverage_tiers' AND policyname = 'member_rows') THEN
    CREATE POLICY member_rows ON comp.coverage_tiers FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT hr.my_tenant_ids()));
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 2. Company-wide budget projection, open to accountants as well as owner/admin.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION comp.benefits_cost_projection(p_tenant UUID, p_months INTEGER DEFAULT 12, p_include_pending BOOLEAN DEFAULT false)
RETURNS JSONB
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_months INT := LEAST(GREATEST(COALESCE(p_months, 12), 1), 36);
  v_staff NUMERIC; v_employer NUMERIC; v_by_plan JSONB; v_series JSONB;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role = ANY (ARRAY['owner', 'admin', 'accountant'])
  ) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can view benefits cost projections' USING ERRCODE = '42501';
  END IF;

  WITH e AS (
    SELECT en.plan_id, en.tier, en.status, COALESCE(en.employee_cost, 0) ec, COALESCE(en.employer_cost, 0) rc
      FROM comp.enrollments en
     WHERE en.tenant_id = p_tenant AND en.cost_basis = 'fixed'
       AND (en.status = 'approved' OR (p_include_pending AND en.status = 'pending'))
       AND (en.coverage_end IS NULL OR en.coverage_end >= current_date)
  )
  SELECT COALESCE(SUM(e.ec), 0), COALESCE(SUM(e.rc), 0),
         COALESCE((
           SELECT jsonb_agg(jsonb_build_object(
                     'plan', b.name, 'kind', b.kind, 'tier', g.tier, 'people', g.n, 'pending', g.pend,
                     'staff_monthly', g.ec, 'employer_monthly', g.rc, 'total_monthly', g.ec + g.rc
                   ) ORDER BY g.ec + g.rc DESC)
             FROM (
               SELECT e2.plan_id, e2.tier, count(*) n, count(*) FILTER (WHERE e2.status = 'pending') pend,
                      sum(e2.ec) ec, sum(e2.rc) rc
                 FROM e e2 GROUP BY e2.plan_id, e2.tier
             ) g
             JOIN comp.benefit_plans b ON b.id = g.plan_id
         ), '[]'::jsonb)
    INTO v_staff, v_employer, v_by_plan
    FROM e;

  SELECT jsonb_agg(jsonb_build_object(
           'month', to_char(date_trunc('month', current_date) + make_interval(months => m), 'YYYY-MM'),
           'staff', round(v_staff, 2), 'employer', round(v_employer, 2), 'total', round(v_staff + v_employer, 2)
         ) ORDER BY m)
    INTO v_series
    FROM generate_series(0, v_months - 1) m;

  RETURN jsonb_build_object(
    'months', v_months, 'include_pending', COALESCE(p_include_pending, false),
    'staff_monthly', round(v_staff, 2), 'employer_monthly', round(v_employer, 2),
    'total_monthly', round(v_staff + v_employer, 2),
    'period_total', round((v_staff + v_employer) * v_months, 2),
    'period_employer_total', round(v_employer * v_months, 2),
    'by_plan', v_by_plan, 'series', COALESCE(v_series, '[]'::jsonb)
  );
END;
$function$;

-- ---------------------------------------------------------------------------
-- 3. Per-employee, per-paycheck cost preview for a candidate (not-yet-enrolled) choice.
--    Pure arithmetic, no persistence.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION comp.benefit_cost_preview(
  p_tenant UUID, p_employee UUID, p_plan UUID, p_tier TEXT DEFAULT NULL,
  p_periods_per_year INTEGER DEFAULT 12, p_dependants INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_plan comp.benefit_plans;
  v_tier comp.coverage_tiers;
  v_dependants INT := GREATEST(COALESCE(p_dependants, 0), 0);
  v_employee_monthly NUMERIC; v_employer_monthly NUMERIC;
BEGIN
  IF p_periods_per_year NOT IN (12, 24, 26, 52) THEN
    RAISE EXCEPTION 'Choose a pay frequency of 12 (monthly), 24 (semimonthly), 26 (biweekly) or 52 (weekly) periods a year';
  END IF;

  IF NOT (
    comp.is_self(p_tenant, p_employee)
    OR EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role = ANY (ARRAY['owner', 'admin', 'accountant'])
    )
  ) THEN
    RAISE EXCEPTION 'Not found' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_plan FROM comp.benefit_plans WHERE id = p_plan AND tenant_id = p_tenant AND is_active;
  IF v_plan.id IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;

  v_dependants := LEAST(v_dependants, v_plan.max_dependants);

  IF p_tier IS NOT NULL THEN
    SELECT * INTO v_tier FROM comp.coverage_tiers WHERE plan_id = p_plan AND tier = p_tier;
    IF v_tier.id IS NULL THEN
      RAISE EXCEPTION 'Choose a valid cover tier for this plan';
    END IF;
    v_employee_monthly := v_tier.employee_cost;
    v_employer_monthly := v_tier.employer_cost;
  ELSIF EXISTS (SELECT 1 FROM comp.coverage_tiers t WHERE t.plan_id = p_plan) THEN
    RAISE EXCEPTION 'This plan has cover tiers - choose one';
  ELSE
    -- Plan priced flat, no tiers: base cost plus a flat per-dependant add-on.
    v_employee_monthly := v_plan.employee_cost + v_dependants * v_plan.dependant_employee_cost;
    v_employer_monthly := v_plan.employer_cost + v_dependants * v_plan.dependant_employer_cost;
  END IF;

  RETURN jsonb_build_object(
    'plan', v_plan.name, 'kind', v_plan.kind, 'tier', p_tier, 'dependants', v_dependants,
    'periods_per_year', p_periods_per_year,
    'period_label', CASE p_periods_per_year WHEN 12 THEN 'monthly' WHEN 24 THEN 'semimonthly' WHEN 26 THEN 'biweekly' ELSE 'weekly' END,
    'employee_monthly', round(v_employee_monthly, 2), 'employer_monthly', round(v_employer_monthly, 2),
    'employee_per_period', round(v_employee_monthly * 12 / p_periods_per_year, 2),
    'employer_per_period', round(v_employer_monthly * 12 / p_periods_per_year, 2),
    'employee_annual', round(v_employee_monthly * 12, 2), 'employer_annual', round(v_employer_monthly * 12, 2)
  );
END;
$function$;
