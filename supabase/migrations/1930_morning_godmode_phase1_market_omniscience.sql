-- Phase 1: Market Omniscience Engine - Real-time predictive market intelligence
-- Migrations 1930-1935

-- 1930: Core market signal aggregation tables
CREATE TABLE IF NOT EXISTS core.market_signals (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  signal_type VARCHAR(50) NOT NULL, -- 'inventory_velocity', 'pricing_shift', 'hiring_spike', 'payment_anomaly', 'demand_surge'
  signal_value NUMERIC NOT NULL,
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  source_data JSONB NOT NULL,
  predictive_impact JSONB, -- {affected_industries: [], revenue_impact: 0, timeline_hours: 0}
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, industry_code, country_code, signal_type, created_at::DATE)
);

CREATE INDEX idx_market_signals_tenant_signal ON core.market_signals(tenant_id, signal_type, created_at DESC);
CREATE INDEX idx_market_signals_prediction ON core.market_signals(predictive_impact) USING GIN;

-- 1931: Real-time competitor tracking
CREATE TABLE IF NOT EXISTS core.competitor_intelligence (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  competitor_name VARCHAR(255) NOT NULL,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  price_current NUMERIC,
  price_previous NUMERIC,
  price_change_pct NUMERIC,
  product_launch_detected BOOLEAN DEFAULT FALSE,
  marketing_campaign_detected BOOLEAN DEFAULT FALSE,
  hiring_activity_level INT, -- 0-100
  website_changes JSONB,
  detected_at TIMESTAMPTZ DEFAULT NOW(),
  response_staged BOOLEAN DEFAULT FALSE,
  response_executed BOOLEAN DEFAULT FALSE,
  executed_at TIMESTAMPTZ,
  UNIQUE(tenant_id, competitor_name, industry_code, detected_at::DATE)
);

CREATE INDEX idx_competitor_tracking ON core.competitor_intelligence(tenant_id, response_staged, executed_at DESC);

-- 1932: Demand forecasting predictions (48-72 hour window)
CREATE TABLE IF NOT EXISTS core.demand_forecasts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  forecast_type VARCHAR(50) NOT NULL, -- 'inventory_shortage', 'price_spike', 'demand_surge', 'supply_disruption'
  predicted_demand_lift NUMERIC, -- percentage increase expected
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  predicted_window_start TIMESTAMPTZ,
  predicted_window_end TIMESTAMPTZ,
  recommended_action TEXT,
  revenue_opportunity NUMERIC,
  pre_position_units INT,
  pre_position_cost NUMERIC,
  expected_roi NUMERIC,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'staged', 'executed', 'completed'
  UNIQUE(tenant_id, industry_code, country_code, forecast_type, predicted_window_start::DATE)
);

CREATE INDEX idx_demand_forecasts_active ON core.demand_forecasts(tenant_id, status, predicted_window_end DESC)
WHERE status IN ('staged', 'executed');

-- 1933: Price elasticity tracking (real-time)
CREATE TABLE IF NOT EXISTS core.price_elasticity_data (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  sku_code VARCHAR(50) NOT NULL,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  current_price NUMERIC NOT NULL,
  price_30d_avg NUMERIC,
  elasticity_coefficient NUMERIC, -- price_change / demand_change ratio
  competitor_price NUMERIC,
  inventory_days_supply INT,
  demand_velocity NUMERIC, -- units/hour trending
  optimal_price NUMERIC,
  price_recommendation VARCHAR(50), -- 'raise', 'lower', 'hold', 'surge'
  confidence_pct INT,
  last_updated TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, sku_code, country_code)
);

CREATE INDEX idx_elasticity_recommendations ON core.price_elasticity_data(tenant_id, price_recommendation, last_updated DESC);

-- 1934: Autonomous alert queue (real-time processing)
CREATE TABLE IF NOT EXISTS core.morning_godmode_alerts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  alert_type VARCHAR(100) NOT NULL, -- 'market_arbitrage', 'competitor_move', 'demand_spike', 'supply_opportunity'
  alert_title VARCHAR(255) NOT NULL,
  alert_description TEXT NOT NULL,
  priority INT CHECK (priority >= 1 AND priority <= 10), -- 1-10, higher = more urgent
  revenue_opportunity NUMERIC,
  required_actions JSONB, -- [{action: 'pricing', params: {...}}, ...]
  window_hours INT, -- time available to act
  created_at TIMESTAMPTZ DEFAULT NOW(),
  processed_at TIMESTAMPTZ,
  executed_at TIMESTAMPTZ,
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'approved', 'staged', 'executed', 'expired'
  execution_result JSONB,
  UNIQUE(tenant_id, alert_type, created_at::DATE, alert_title)
);

CREATE INDEX idx_alerts_urgent ON core.morning_godmode_alerts(tenant_id, priority DESC, status)
WHERE status IN ('pending', 'staged');

-- 1935: Market opportunity window (predictive timing)
CREATE TABLE IF NOT EXISTS core.market_opportunity_windows (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  opportunity_type VARCHAR(100) NOT NULL,
  industry_code VARCHAR(10),
  country_code VARCHAR(2),
  window_opens TIMESTAMPTZ NOT NULL,
  window_closes TIMESTAMPTZ NOT NULL,
  predicted_revenue_impact NUMERIC,
  recommended_strategy JSONB,
  competitor_awareness_hours INT, -- how long before competitors notice
  market_saturation_risk NUMERIC CHECK (market_saturation_risk >= 0 AND market_saturation_risk <= 1),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  status VARCHAR(50) DEFAULT 'pending',
  executed_at TIMESTAMPTZ,
  actual_revenue NUMERIC,
  UNIQUE(tenant_id, opportunity_type, window_opens)
);

CREATE INDEX idx_opportunity_windows_active ON core.market_opportunity_windows(tenant_id, status, window_opens DESC)
WHERE status = 'pending' AND window_opens > NOW();

-- Enable RLS on all tables
ALTER TABLE core.market_signals ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.competitor_intelligence ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.demand_forecasts ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.price_elasticity_data ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.morning_godmode_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.market_opportunity_windows ENABLE ROW LEVEL SECURITY;

-- RLS policies - tenant isolation
CREATE POLICY "market_signals_tenant_isolation" ON core.market_signals
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "competitor_intelligence_tenant_isolation" ON core.competitor_intelligence
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "demand_forecasts_tenant_isolation" ON core.demand_forecasts
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "price_elasticity_tenant_isolation" ON core.price_elasticity_data
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "alerts_tenant_isolation" ON core.morning_godmode_alerts
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "opportunity_windows_tenant_isolation" ON core.market_opportunity_windows
  FOR ALL USING (auth.tenant_id() = tenant_id);
