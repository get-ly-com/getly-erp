-- Revenue Intelligence Phase 2: Revenue Forecasting + Quota Automation
-- Migration 1701: Forecasting and quota management tables
-- Applied: 2026-11-27

-- Revenue forecasts by period
CREATE TABLE IF NOT EXISTS revenue_intelligence.revenue_forecasts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  forecast_period TEXT NOT NULL (e.g. '2026-Q4', '2026-12'),
  forecast_type TEXT CHECK (forecast_type IN ('conservative', 'likely', 'optimistic')) DEFAULT 'likely',
  base_forecast NUMERIC(14, 2) NOT NULL,
  pipeline_forecast NUMERIC(14, 2) NOT NULL,
  total_forecast NUMERIC(14, 2) GENERATED ALWAYS AS (base_forecast + pipeline_forecast) STORED,
  confidence_score NUMERIC(3, 2),
  win_rate_assumption NUMERIC(5, 2),
  avg_deal_size NUMERIC(14, 2),
  deal_count_forecast INT,
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, forecast_period, forecast_type)
);

-- Sales quotas and targets
CREATE TABLE IF NOT EXISTS revenue_intelligence.sales_quotas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sales_rep_id UUID NOT NULL,
  sales_rep_name TEXT NOT NULL,
  quota_period TEXT NOT NULL,
  quota_amount NUMERIC(14, 2) NOT NULL,
  actual_revenue NUMERIC(14, 2) DEFAULT 0,
  percentage_of_quota NUMERIC(5, 2) GENERATED ALWAYS AS (
    CASE WHEN quota_amount > 0 THEN (actual_revenue / quota_amount * 100) ELSE 0 END
  ) STORED,
  deals_closed INT DEFAULT 0,
  pipeline_value NUMERIC(14, 2) DEFAULT 0,
  pacing_vs_target NUMERIC(5, 2),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, sales_rep_id, quota_period)
);

-- Autonomous quota recommendations
CREATE TABLE IF NOT EXISTS revenue_intelligence.quota_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sales_rep_id UUID NOT NULL,
  current_quota NUMERIC(14, 2),
  recommended_quota NUMERIC(14, 2),
  adjustment_percent NUMERIC(5, 2),
  reasoning TEXT,
  confidence_score NUMERIC(3, 2),
  status TEXT CHECK (status IN ('pending', 'approved', 'rejected', 'implemented')) DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE revenue_intelligence.revenue_forecasts ENABLE ROW LEVEL SECURITY;
CREATE POLICY forecasts_view ON revenue_intelligence.revenue_forecasts FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.sales_quotas ENABLE ROW LEVEL SECURITY;
CREATE POLICY quotas_view ON revenue_intelligence.sales_quotas FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY quotas_update ON revenue_intelligence.sales_quotas FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE revenue_intelligence.quota_recommendations ENABLE ROW LEVEL SECURITY;
CREATE POLICY quota_recs_view ON revenue_intelligence.quota_recommendations FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Indexes
CREATE INDEX idx_forecasts_period ON revenue_intelligence.revenue_forecasts(forecast_period);
CREATE INDEX idx_quotas_rep ON revenue_intelligence.sales_quotas(sales_rep_id);
CREATE INDEX idx_quotas_period ON revenue_intelligence.sales_quotas(quota_period);
CREATE INDEX idx_quota_recs_rep ON revenue_intelligence.quota_recommendations(sales_rep_id);

-- Grants
GRANT SELECT ON revenue_intelligence.revenue_forecasts TO authenticated;
GRANT SELECT, UPDATE ON revenue_intelligence.sales_quotas TO authenticated;
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.quota_recommendations TO authenticated;
