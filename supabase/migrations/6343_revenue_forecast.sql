-- Revenue forecasting (AR / sales revenue), gap register item "Revenue forecasting" (AR, HIGH).
-- Migration 6343.
--
-- Not the same gap as inventory.demand_forecast_runs/_results (migration 6230): that forecasts
-- units of product demand. This forecasts money - future revenue and, separately, how much of the
-- open AR book is actually likely to be collected and when. It also is not accounting.rolling_forecasts
-- (migration 6330): that is a general ledger account/budget forecast (any account, revenue or
-- expense); this is a dedicated AR revenue forecast that blends three AR-specific signals: contracted/
-- deferred revenue already on the books, the recent revenue run-rate, and aging-weighted open AR.
--
-- Reuses: accounting.revenue_schedules + revenue_lines (deferred revenue recognition schedule,
--   migration 011) for the "scheduled" component; accounting.invoices for open AR; the same overdue
--   day-bucket risk weighting ar-credit-calc.js uses for its collections queue, for the "projected
--   collections" component; the rolling-budget-calc.js month arithmetic, for consistency with
--   accounting.rolling_forecasts.
-- New: accounting.revenue_forecasts (header), accounting.revenue_forecast_lines (monthly output),
--   accounting.revenue_forecast_actuals() (historical monthly revenue, for the run-rate baseline).
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Forecast header: when it was run, the window, and the run-rate settings
CREATE TABLE IF NOT EXISTS accounting.revenue_forecasts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  as_of DATE NOT NULL,
  horizon_months INT NOT NULL DEFAULT 12 CHECK (horizon_months BETWEEN 1 AND 36),
  run_rate_months INT NOT NULL DEFAULT 3 CHECK (run_rate_months BETWEEN 1 AND 24),
  growth_pct NUMERIC(7, 2) NOT NULL DEFAULT 0 CHECK (growth_pct BETWEEN -100 AND 1000),
  run_rate_baseline NUMERIC(14, 2),
  last_run_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX IF NOT EXISTS idx_revenue_forecasts_tenant ON accounting.revenue_forecasts (tenant_id, created_at DESC);

-- 2. The saved monthly breakdown: contracted/scheduled revenue, run-rate revenue, their sum, and the
--    aging-weighted projection of what open AR due in that month will actually collect.
CREATE TABLE IF NOT EXISTS accounting.revenue_forecast_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  forecast_id UUID NOT NULL REFERENCES accounting.revenue_forecasts(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  scheduled_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  run_rate_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  forecast_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  open_balance_due NUMERIC(14, 2) NOT NULL DEFAULT 0,
  projected_collections NUMERIC(14, 2) NOT NULL DEFAULT 0,
  collection_rate NUMERIC(5, 3),
  UNIQUE (forecast_id, month)
);
CREATE INDEX IF NOT EXISTS idx_revenue_forecast_lines_forecast ON accounting.revenue_forecast_lines (forecast_id, month);
CREATE INDEX IF NOT EXISTS idx_revenue_forecast_lines_tenant ON accounting.revenue_forecast_lines (tenant_id);

-- 3. Historical monthly revenue for the run-rate baseline: accounting.invoices booked in the period,
--    excluding voided invoices. SECURITY INVOKER: accounting.invoices' own row level security keeps
--    this to the caller's tenant.
CREATE OR REPLACE FUNCTION accounting.revenue_forecast_actuals(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (month DATE, amount NUMERIC)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  SELECT date_trunc('month', i.invoice_date)::date AS month, sum(i.amount) AS amount
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status <> 'void'
    AND i.invoice_date BETWEEN p_from AND p_to
  GROUP BY 1;
$$;
REVOKE ALL ON FUNCTION accounting.revenue_forecast_actuals(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.revenue_forecast_actuals(UUID, DATE, DATE) TO authenticated;

-- 4. Row level security (roles from public.tenant_members: owner, admin, accountant, viewer)
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['revenue_forecasts', 'revenue_forecast_lines'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_view', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR SELECT TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'', ''viewer'')))',
      target || '_view', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_insert', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR INSERT TO authenticated
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_insert', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_update', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR UPDATE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_update', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_delete', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR DELETE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_delete', target);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.%I TO authenticated', target);
  END LOOP;
END;
$$;
