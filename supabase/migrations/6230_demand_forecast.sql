-- Demand forecasting
-- Migration 6230: inventory.demand_forecast_runs (one forecast run) and inventory.demand_forecast_results (one row per item per run).
-- The maths lives in backend/services/inventory-service/demand-forecast-calc.js. Nothing here changes stock or orders.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

CREATE TABLE IF NOT EXISTS inventory.demand_forecast_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period TEXT NOT NULL CHECK (period IN ('month', 'week')),
  horizon INTEGER NOT NULL CHECK (horizon BETWEEN 1 AND 104),
  season_length INTEGER NOT NULL CHECK (season_length BETWEEN 2 AND 52),
  lookback INTEGER CHECK (lookback IS NULL OR lookback >= 1),
  source TEXT NOT NULL CHECK (source IN ('movements', 'history')),
  item_count INTEGER NOT NULL CHECK (item_count >= 0),
  flagged_count INTEGER NOT NULL CHECK (flagged_count >= 0),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory.demand_forecast_results (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id UUID NOT NULL REFERENCES inventory.demand_forecast_runs(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  model TEXT NOT NULL CHECK (model IN ('none', 'moving_average', 'exponential_smoothing', 'holt', 'holt_winters')),
  params JSONB NOT NULL DEFAULT '{}'::jsonb,
  history JSONB NOT NULL DEFAULT '{}'::jsonb,
  forecast JSONB NOT NULL DEFAULT '[]'::jsonb,
  mae NUMERIC CHECK (mae IS NULL OR mae >= 0),
  mape NUMERIC CHECK (mape IS NULL OR mape >= 0),
  holdout_periods INTEGER CHECK (holdout_periods IS NULL OR holdout_periods >= 1),
  tracking_signal NUMERIC,
  biased BOOLEAN NOT NULL DEFAULT false,
  bias_direction TEXT NOT NULL DEFAULT 'none' CHECK (bias_direction IN ('none', 'under_forecast', 'over_forecast')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (run_id, item_id)
);

CREATE INDEX IF NOT EXISTS inventory_demand_forecast_runs_tenant_idx
  ON inventory.demand_forecast_runs (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_demand_forecast_results_item_idx
  ON inventory.demand_forecast_results (tenant_id, item_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_demand_forecast_results_latest_idx
  ON inventory.demand_forecast_results (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_demand_forecast_results_run_idx
  ON inventory.demand_forecast_results (run_id);

ALTER TABLE inventory.demand_forecast_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_demand_forecast_runs_view ON inventory.demand_forecast_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_demand_forecast_runs_insert ON inventory.demand_forecast_runs FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_demand_forecast_runs_delete ON inventory.demand_forecast_runs FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE inventory.demand_forecast_results ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_demand_forecast_results_view ON inventory.demand_forecast_results FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_demand_forecast_results_insert ON inventory.demand_forecast_results FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_demand_forecast_results_delete ON inventory.demand_forecast_results FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, DELETE ON inventory.demand_forecast_runs TO authenticated;
GRANT SELECT, INSERT, DELETE ON inventory.demand_forecast_results TO authenticated;
