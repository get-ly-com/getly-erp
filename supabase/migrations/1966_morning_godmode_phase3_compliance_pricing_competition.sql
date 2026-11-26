-- Phase 3: Predictive Compliance + Dynamic Pricing + Competitor Cloning
-- Migrations 1966-1985

-- 1966: Tax arbitrage detection & filing automation
CREATE TABLE IF NOT EXISTS core.tax_arbitrage_opportunities (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  country_code VARCHAR(2) NOT NULL,
  arbitrage_type VARCHAR(100) NOT NULL, -- 'transfer_pricing', 'r_and_d_credit', 'loss_carryforward', 'tax_deferral', 'treaty_optimization'
  rule_change_date DATE NOT NULL,
  rule_name VARCHAR(255) NOT NULL,
  estimated_tax_savings NUMERIC NOT NULL,
  filing_deadline DATE NOT NULL,
  filing_complexity VARCHAR(50), -- 'simple', 'moderate', 'complex'
  documentation_required JSONB, -- list of docs to gather
  recommended_action TEXT,
  filing_staged BOOLEAN DEFAULT FALSE,
  filing_submitted BOOLEAN DEFAULT FALSE,
  filing_submitted_at TIMESTAMPTZ,
  filing_ref VARCHAR(255),
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  audit_risk NUMERIC CHECK (audit_risk >= 0 AND audit_risk <= 1),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, country_code, arbitrage_type, rule_change_date)
);

CREATE INDEX idx_tax_arb_opportunities ON core.tax_arbitrage_opportunities(tenant_id, filing_deadline, filing_staged)
WHERE filing_submitted = FALSE;

-- 1967: Real-time dynamic pricing engine
CREATE TABLE IF NOT EXISTS core.dynamic_pricing_rules (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  sku_code VARCHAR(50) NOT NULL,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  base_price NUMERIC NOT NULL,
  current_price NUMERIC NOT NULL,
  price_updated_at TIMESTAMPTZ DEFAULT NOW(),
  pricing_variables JSONB NOT NULL, -- {competitor_price: 0, inventory_age_days: 0, demand_velocity: 0, margin_target: 0.2, ...}
  elasticity_coefficient NUMERIC,
  price_floor NUMERIC, -- minimum allowed price
  price_ceiling NUMERIC, -- maximum allowed price
  adjustment_frequency_seconds INT DEFAULT 240, -- repricing every 4 minutes
  price_change_pct_since_base NUMERIC,
  inventory_days_supply INT,
  demand_trending VARCHAR(50), -- 'up', 'down', 'stable'
  next_adjustment_at TIMESTAMPTZ,
  adjustment_rule_applied VARCHAR(255),
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  UNIQUE(tenant_id, sku_code, country_code)
);

CREATE INDEX idx_dynamic_pricing_next_adjustment ON core.dynamic_pricing_rules(tenant_id, next_adjustment_at)
WHERE next_adjustment_at <= NOW();

-- 1968: Dynamic pricing adjustment log (audit trail)
CREATE TABLE IF NOT EXISTS core.pricing_adjustment_log (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  sku_code VARCHAR(50) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  old_price NUMERIC NOT NULL,
  new_price NUMERIC NOT NULL,
  price_change_pct NUMERIC NOT NULL,
  trigger_reason VARCHAR(100) NOT NULL, -- 'competitor_match', 'inventory_pressure', 'demand_surge', 'margin_optimization', 'seasonal_adjustment'
  trigger_data JSONB,
  revenue_impact_expected NUMERIC,
  volume_impact_expected INT,
  margin_impact_expected NUMERIC,
  actual_revenue_impact NUMERIC,
  actual_volume_impact INT,
  actual_margin_impact NUMERIC,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  measurement_window_days INT DEFAULT 7,
  measured_at TIMESTAMPTZ
);

CREATE INDEX idx_pricing_log_impact ON core.pricing_adjustment_log(tenant_id, revenue_impact_expected DESC, created_at DESC);

-- 1969: Competitor move detection & auto-response
CREATE TABLE IF NOT EXISTS core.competitor_move_detection (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  competitor_name VARCHAR(255) NOT NULL,
  move_type VARCHAR(100) NOT NULL, -- 'product_launch', 'price_drop', 'feature_add', 'campaign_launch', 'market_entry'
  move_detected_at TIMESTAMPTZ DEFAULT NOW(),
  move_description TEXT,
  affected_sku VARCHAR(50),
  affected_market VARCHAR(100),
  competitor_first_mover_advantage_hours INT,
  getly_response_recommendation TEXT,
  response_possible BOOLEAN DEFAULT TRUE,
  response_staged BOOLEAN DEFAULT FALSE,
  response_executed BOOLEAN DEFAULT FALSE,
  response_executed_at TIMESTAMPTZ,
  response_speed_minutes INT, -- how fast we responded
  time_to_market_advantage INT, -- hours ahead of next fastest competitor
  revenue_protection_impact NUMERIC,
  market_share_impact_pct NUMERIC,
  UNIQUE(tenant_id, competitor_name, move_type, move_detected_at::DATE)
);

CREATE INDEX idx_competitor_moves_staged ON core.competitor_move_detection(tenant_id, response_staged, move_detected_at DESC)
WHERE response_executed = FALSE;

-- 1970: Auto-response execution templates
CREATE TABLE IF NOT EXISTS core.competitive_response_templates (
  id BIGSERIAL PRIMARY KEY,
  move_type VARCHAR(100) NOT NULL, -- 'product_launch', 'price_drop', etc
  industry_code VARCHAR(10),
  response_template JSONB NOT NULL, -- {actions: [{type: 'pricing', params: {...}}, ...]}
  approval_required BOOLEAN DEFAULT FALSE,
  min_confidence_to_auto_execute NUMERIC DEFAULT 0.85,
  max_execution_time_minutes INT,
  success_rate_pct NUMERIC,
  revenue_protection_avg NUMERIC,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(move_type, industry_code)
);

-- 1971: Compliance pre-positioning (predict regulatory violations)
CREATE TABLE IF NOT EXISTS core.compliance_prediction_engine (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  country_code VARCHAR(2) NOT NULL,
  regulation_code VARCHAR(50) NOT NULL,
  regulation_name VARCHAR(255) NOT NULL,
  current_compliance_status VARCHAR(50), -- 'compliant', 'at_risk', 'violation_predicted'
  hours_until_violation INT,
  violation_probability NUMERIC CHECK (violation_probability >= 0 AND violation_probability <= 1),
  recommended_pre_positioning JSONB,
  evidence_to_gather JSONB,
  audit_proof_staged BOOLEAN DEFAULT FALSE,
  pre_filing_submitted BOOLEAN DEFAULT FALSE,
  pre_filing_submitted_at TIMESTAMPTZ,
  violation_avoided BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, country_code, regulation_code, created_at::DATE)
);

CREATE INDEX idx_compliance_risk ON core.compliance_prediction_engine(tenant_id, country_code, violation_probability DESC)
WHERE current_compliance_status IN ('at_risk', 'violation_predicted');

-- 1972: Pricing surge window detection
CREATE TABLE IF NOT EXISTS core.surge_pricing_windows (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  sku_code VARCHAR(50) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  window_start TIMESTAMPTZ NOT NULL,
  window_end TIMESTAMPTZ NOT NULL,
  surge_trigger_signal VARCHAR(100) NOT NULL, -- 'inventory_shortage', 'competitor_limited_stock', 'seasonal_peak', 'event_based'
  base_price NUMERIC,
  recommended_surge_price NUMERIC,
  recommended_surge_premium_pct NUMERIC CHECK (recommended_surge_premium_pct >= 10 AND recommended_surge_premium_pct <= 50),
  price_elasticity NUMERIC,
  estimated_demand_at_surge NUMERIC,
  estimated_revenue_at_surge NUMERIC,
  estimated_volume_at_surge INT,
  executed BOOLEAN DEFAULT FALSE,
  executed_at TIMESTAMPTZ,
  actual_revenue NUMERIC,
  actual_volume INT,
  volume_drop_pct NUMERIC, -- elasticity measurement
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, sku_code, country_code, window_start)
);

CREATE INDEX idx_surge_windows_active ON core.surge_pricing_windows(tenant_id, window_start, executed)
WHERE executed = FALSE AND window_start <= NOW() + INTERVAL '24 hours';

-- 1973: Market timing intelligence
CREATE TABLE IF NOT EXISTS core.market_timing_signals (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  signal_type VARCHAR(100) NOT NULL, -- 'best_time_to_raise_prices', 'best_time_to_clear_inventory', 'best_time_to_launch'
  industry_code VARCHAR(10),
  country_code VARCHAR(2),
  signal_strength NUMERIC CHECK (signal_strength >= 0 AND signal_strength <= 1),
  recommended_action VARCHAR(255),
  time_window_start TIMESTAMPTZ,
  time_window_end TIMESTAMPTZ,
  hours_until_optimal_time INT,
  competitive_advantage_hours INT, -- hours before competitors see this
  recommended_pricing_or_volume JSONB,
  revenue_opportunity NUMERIC,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  actioned BOOLEAN DEFAULT FALSE,
  actioned_at TIMESTAMPTZ
);

CREATE INDEX idx_timing_signals_active ON core.market_timing_signals(tenant_id, time_window_start, actioned)
WHERE actioned = FALSE AND time_window_start <= NOW() + INTERVAL '48 hours';

-- Enable RLS
ALTER TABLE core.tax_arbitrage_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.dynamic_pricing_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.pricing_adjustment_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.competitor_move_detection ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.competitive_response_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.compliance_prediction_engine ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.surge_pricing_windows ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.market_timing_signals ENABLE ROW LEVEL SECURITY;

-- RLS policies
CREATE POLICY "tax_arb_isolation" ON core.tax_arbitrage_opportunities
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "dynamic_pricing_isolation" ON core.dynamic_pricing_rules
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "pricing_log_isolation" ON core.pricing_adjustment_log
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "competitor_moves_isolation" ON core.competitor_move_detection
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "compliance_isolation" ON core.compliance_prediction_engine
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "surge_pricing_isolation" ON core.surge_pricing_windows
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "timing_signals_isolation" ON core.market_timing_signals
  FOR ALL USING (auth.tenant_id() = tenant_id);
