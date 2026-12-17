-- Budget management: rolling forecasts, budget vs actual vs forecast variance, zero-based budgeting
-- Migration 6330.
-- Reuses: accounting.budgets + accounting.budget_lines (supabase-migration-009, account x month 1-12
--   per fiscal year) as the budget; accounting.accounts (type revenue/expense) for the sign;
--   accounting.journal_lines / journal_entries as the actuals (closing entries left out, as in
--   accounting.budget_vs_actual); accounting.settings.lock_date as the default "closed through".
-- New: accounting.rolling_forecasts, rolling_forecast_items, rolling_forecast_lines,
--   budget_variance_explanations, budget_decision_packages, and accounting.rolling_budget_actuals().
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Rolling forecast header: the window, the default method and the materiality thresholds
CREATE TABLE IF NOT EXISTS accounting.rolling_forecasts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  -- Budget to keep / compare against. Budgets with the same name in other fiscal years cover the
  -- months of the window that fall in those years.
  budget_id UUID REFERENCES accounting.budgets(id) ON DELETE SET NULL,
  start_month DATE NOT NULL CHECK (extract(day FROM start_month) = 1),
  horizon_months INT NOT NULL DEFAULT 12 CHECK (horizon_months BETWEEN 1 AND 60),
  method TEXT NOT NULL DEFAULT 'keep_budget' CHECK (method IN ('keep_budget', 'run_rate', 'prior_year_growth', 'trend')),
  run_rate_months INT NOT NULL DEFAULT 3 CHECK (run_rate_months BETWEEN 1 AND 24),
  trend_months INT NOT NULL DEFAULT 6 CHECK (trend_months BETWEEN 2 AND 36),
  growth_pct NUMERIC(7, 2) NOT NULL DEFAULT 0 CHECK (growth_pct BETWEEN -100 AND 1000),
  closed_through DATE CHECK (closed_through IS NULL OR extract(day FROM closed_through) = 1),
  materiality_abs NUMERIC(14, 2) CHECK (materiality_abs IS NULL OR materiality_abs >= 0),
  materiality_pct NUMERIC(7, 2) CHECK (materiality_pct IS NULL OR materiality_pct >= 0),
  materiality_rule TEXT NOT NULL DEFAULT 'both' CHECK (materiality_rule IN ('both', 'either')),
  last_rolled_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX IF NOT EXISTS idx_rolling_forecasts_tenant ON accounting.rolling_forecasts (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_rolling_forecasts_budget ON accounting.rolling_forecasts (budget_id);

-- 2. What is forecast: one row per account, optionally per cost centre, with an optional own method
CREATE TABLE IF NOT EXISTS accounting.rolling_forecast_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  forecast_id UUID NOT NULL REFERENCES accounting.rolling_forecasts(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  method TEXT CHECK (method IS NULL OR method IN ('keep_budget', 'run_rate', 'prior_year_growth', 'trend')),
  growth_pct NUMERIC(7, 2) CHECK (growth_pct IS NULL OR growth_pct BETWEEN -100 AND 1000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE NULLS NOT DISTINCT (forecast_id, account_id, cost_center_id)
);
CREATE INDEX IF NOT EXISTS idx_rolling_forecast_items_tenant ON accounting.rolling_forecast_items (tenant_id);
CREATE INDEX IF NOT EXISTS idx_rolling_forecast_items_account ON accounting.rolling_forecast_items (account_id);
CREATE INDEX IF NOT EXISTS idx_rolling_forecast_items_cc ON accounting.rolling_forecast_items (cost_center_id);

-- 3. The saved forecast: closed months are locked to actuals, open months are projections
CREATE TABLE IF NOT EXISTS accounting.rolling_forecast_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  forecast_id UUID NOT NULL REFERENCES accounting.rolling_forecasts(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES accounting.rolling_forecast_items(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  amount NUMERIC(14, 2) NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('actual', 'forecast')),
  basis TEXT NOT NULL CHECK (basis IN ('actual', 'budget', 'run_rate', 'prior_year', 'trend')),
  locked BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (item_id, month),
  CHECK (locked = (source = 'actual'))
);
CREATE INDEX IF NOT EXISTS idx_rolling_forecast_lines_forecast ON accounting.rolling_forecast_lines (forecast_id, month);
CREATE INDEX IF NOT EXISTS idx_rolling_forecast_lines_tenant ON accounting.rolling_forecast_lines (tenant_id);

-- 4. Explanations for material variances (per account / cost centre, per month, year-to-date or full year)
CREATE TABLE IF NOT EXISTS accounting.budget_variance_explanations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  budget_id UUID NOT NULL REFERENCES accounting.budgets(id) ON DELETE CASCADE,
  forecast_id UUID REFERENCES accounting.rolling_forecasts(id) ON DELETE SET NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  scope TEXT NOT NULL CHECK (scope IN ('month', 'ytd', 'full_year')),
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  variance_amount NUMERIC(14, 2),
  variance_pct NUMERIC(9, 1),
  explanation TEXT NOT NULL CHECK (length(trim(explanation)) BETWEEN 1 AND 2000),
  status TEXT NOT NULL DEFAULT 'explained' CHECK (status IN ('open', 'explained', 'action')),
  owner_id UUID,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE NULLS NOT DISTINCT (budget_id, account_id, cost_center_id, scope, month)
);
CREATE INDEX IF NOT EXISTS idx_budget_variance_expl_tenant ON accounting.budget_variance_explanations (tenant_id, budget_id);
CREATE INDEX IF NOT EXISTS idx_budget_variance_expl_forecast ON accounting.budget_variance_explanations (forecast_id);
CREATE INDEX IF NOT EXISTS idx_budget_variance_expl_account ON accounting.budget_variance_explanations (account_id);
CREATE INDEX IF NOT EXISTS idx_budget_variance_expl_cc ON accounting.budget_variance_explanations (cost_center_id);

-- 5. Zero-based budgeting: decision packages for a budget line (account, optional cost centre).
--    budget_lines rows are deleted and re-inserted by accounting.save_budget, so packages key on
--    (budget, account, cost centre) instead of a budget_lines id.
CREATE TABLE IF NOT EXISTS accounting.budget_decision_packages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  budget_id UUID NOT NULL REFERENCES accounting.budgets(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  level TEXT NOT NULL CHECK (level IN ('base', 'incremental')),
  priority_rank INT NOT NULL CHECK (priority_rank BETWEEN 1 AND 100000),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  justification TEXT NOT NULL CHECK (length(trim(justification)) BETWEEN 1 AND 4000),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (budget_id, name)
);
-- One base package per budget line
CREATE UNIQUE INDEX IF NOT EXISTS budget_decision_packages_one_base
  ON accounting.budget_decision_packages (budget_id, account_id, cost_center_id) NULLS NOT DISTINCT WHERE level = 'base';
CREATE INDEX IF NOT EXISTS idx_budget_decision_packages_tenant ON accounting.budget_decision_packages (tenant_id, budget_id, priority_rank);
CREATE INDEX IF NOT EXISTS idx_budget_decision_packages_account ON accounting.budget_decision_packages (account_id);
CREATE INDEX IF NOT EXISTS idx_budget_decision_packages_cc ON accounting.budget_decision_packages (cost_center_id);

-- 6. Monthly actuals by account and cost centre, revenue and expense only, closing entries left out.
--    SECURITY INVOKER: the journal tables' own row level security keeps it to the caller's companies.
CREATE OR REPLACE FUNCTION accounting.rolling_budget_actuals(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (account_id UUID, cost_center_id UUID, month DATE, amount NUMERIC)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  SELECT l.account_id, l.cost_center_id, date_trunc('month', e.entry_date)::date AS month,
    sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END) AS amount
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id AND e.tenant_id = p_tenant
  JOIN accounting.accounts a ON a.id = l.account_id AND a.tenant_id = p_tenant
  WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND e.source_type <> 'closing'
    AND e.entry_date BETWEEN p_from AND p_to
  GROUP BY 1, 2, 3;
$$;
REVOKE ALL ON FUNCTION accounting.rolling_budget_actuals(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.rolling_budget_actuals(UUID, DATE, DATE) TO authenticated;

-- 7. Row level security (roles from public.tenant_members: owner, admin, accountant, viewer)
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['rolling_forecasts', 'rolling_forecast_items', 'rolling_forecast_lines',
    'budget_variance_explanations', 'budget_decision_packages'] LOOP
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
