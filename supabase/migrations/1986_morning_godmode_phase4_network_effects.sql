-- Phase 4: Network Effects - Peer benchmarking, reverse matching, shared intelligence
-- Migrations 1986-2000

-- 1986: Peer benchmarking data aggregation (anonymized)
CREATE TABLE IF NOT EXISTS core.peer_benchmarking (
  id BIGSERIAL PRIMARY KEY,
  metric_type VARCHAR(100) NOT NULL, -- 'margin_pct', 'inventory_turnover', 'pricing_power', 'revenue_per_sku', 'payment_terms_days'
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  sample_size INT NOT NULL, -- number of companies in benchmark
  metric_p10 NUMERIC, -- 10th percentile
  metric_p25 NUMERIC, -- 25th percentile
  metric_p50 NUMERIC, -- median (50th percentile)
  metric_p75 NUMERIC, -- 75th percentile
  metric_p90 NUMERIC, -- 90th percentile
  metric_p95 NUMERIC, -- 95th percentile
  metric_mean NUMERIC,
  metric_stddev NUMERIC,
  top_performers_average NUMERIC, -- avg of top 10%
  performance_trend VARCHAR(50), -- 'improving', 'declining', 'stable'
  trend_slope NUMERIC, -- month-over-month change
  data_window_months INT DEFAULT 12,
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(metric_type, industry_code, country_code, updated_at::DATE)
);

CREATE INDEX idx_benchmarking_lookup ON core.peer_benchmarking(industry_code, country_code, metric_type);

-- 1987: Your company vs peer benchmark insights
CREATE TABLE IF NOT EXISTS core.benchmark_vs_peer_insights (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  metric_type VARCHAR(100) NOT NULL,
  your_metric_value NUMERIC NOT NULL,
  peer_p50_value NUMERIC,
  peer_p75_value NUMERIC,
  peer_p90_value NUMERIC,
  performance_vs_median NUMERIC CHECK (performance_vs_median >= -100 AND performance_vs_median <= 100), -- % difference
  performance_percentile INT CHECK (performance_percentile >= 0 AND performance_percentile <= 100),
  improvement_opportunity NUMERIC, -- gap to top performers
  recommended_action TEXT,
  estimated_revenue_lift NUMERIC, -- if you match top 25%
  created_at TIMESTAMPTZ DEFAULT NOW(),
  actioned BOOLEAN DEFAULT FALSE,
  actioned_at TIMESTAMPTZ,
  UNIQUE(tenant_id, metric_type, created_at::DATE)
);

CREATE INDEX idx_benchmark_insights ON core.benchmark_vs_peer_insights(tenant_id, performance_percentile, estimated_revenue_lift DESC);

-- 1988: Reverse matching (find YOUR best customers for THEIR problems)
CREATE TABLE IF NOT EXISTS core.reverse_matching_opportunities (
  id BIGSERIAL PRIMARY KEY,
  initiating_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  initiating_company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  target_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  target_company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  opportunity_type VARCHAR(100) NOT NULL, -- 'spare_capacity_lease', 'inventory_clearance', 'service_offering', 'payment_term_match'
  opportunity_description TEXT,
  estimated_value_to_target NUMERIC,
  estimated_commission_to_initiator NUMERIC,
  match_confidence NUMERIC CHECK (match_confidence >= 0 AND match_confidence <= 1),
  initiated_at TIMESTAMPTZ DEFAULT NOW(),
  target_notified BOOLEAN DEFAULT FALSE,
  target_notified_at TIMESTAMPTZ,
  deal_accepted BOOLEAN DEFAULT FALSE,
  deal_completed BOOLEAN DEFAULT FALSE,
  actual_value_delivered NUMERIC,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(initiating_company_id, target_company_id, opportunity_type, initiated_at::DATE)
);

CREATE INDEX idx_reverse_matching_pending ON core.reverse_matching_opportunities(target_tenant_id, target_notified, deal_accepted)
WHERE target_notified = TRUE AND deal_accepted = FALSE;

-- 1989: Network pricing power (collective bargaining)
CREATE TABLE IF NOT EXISTS core.network_collective_bargaining (
  id BIGSERIAL PRIMARY KEY,
  supplier_name VARCHAR(255) NOT NULL,
  product_category VARCHAR(100) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  participating_companies INT NOT NULL,
  participating_volume NUMERIC NOT NULL, -- total annual volume across all
  standard_market_price NUMERIC,
  negotiated_network_price NUMERIC,
  discount_negotiated_pct NUMERIC,
  getly_commission_rate_pct NUMERIC DEFAULT 1.5,
  estimated_annual_savings NUMERIC,
  estimated_getly_commission NUMERIC,
  bargaining_active BOOLEAN DEFAULT FALSE,
  bargaining_started_at TIMESTAMPTZ,
  deal_closed_at TIMESTAMPTZ,
  deal_start_date DATE,
  deal_end_date DATE,
  companies_opted_in JSONB, -- [{company_id: '', volume: 0}, ...]
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(supplier_name, product_category, country_code, deal_start_date)
);

CREATE INDEX idx_collective_bargaining_active ON core.network_collective_bargaining(country_code, bargaining_active, deal_closed_at DESC);

-- 1990: Cross-company learning triggers
CREATE TABLE IF NOT EXISTS core.peer_learning_insights (
  id BIGSERIAL PRIMARY KEY,
  subscriber_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  insight_type VARCHAR(100) NOT NULL, -- 'best_pricing_strategy', 'inventory_optimization', 'customer_retention', 'revenue_optimization'
  insight_title VARCHAR(255) NOT NULL,
  insight_description TEXT NOT NULL,
  top_performers_implementing INT, -- # of top performers doing this
  revenue_impact_range JSONB, -- {min: 0, max: 0, avg: 0}
  implementation_ease VARCHAR(50), -- 'easy', 'moderate', 'complex'
  time_to_implement_days INT,
  recommended_next_steps JSONB,
  applicable_to_you BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  subscriber_acted BOOLEAN DEFAULT FALSE,
  subscriber_acted_at TIMESTAMPTZ,
  UNIQUE(subscriber_tenant_id, insight_type, created_at::DATE)
);

CREATE INDEX idx_learning_insights ON core.peer_learning_insights(subscriber_tenant_id, insight_type, created_at DESC);

-- 1991: Morning godmode dashboard cache (pre-computed for fast loading)
CREATE TABLE IF NOT EXISTS core.morning_godmode_dashboard_cache (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  cache_date DATE NOT NULL,
  cache_time TIMESTAMPTZ NOT NULL,
  total_opportunities INT,
  total_revenue_opportunity NUMERIC,
  total_risk_items INT,
  alerts_critical INT,
  alerts_high INT,
  alerts_medium INT,
  key_metrics JSONB, -- {overnight_deals: 0, revenue_earned: 0, pricing_adjustments: 0, ...}
  dashboard_data JSONB, -- full dashboard structure for rendering
  cache_valid_until TIMESTAMPTZ,
  UNIQUE(tenant_id, cache_date, cache_time)
);

CREATE INDEX idx_dashboard_cache_latest ON core.morning_godmode_dashboard_cache(tenant_id, cache_date DESC);

-- 1992: Autonomous action staging (all 4 phases orchestrated)
CREATE TABLE IF NOT EXISTS core.morning_godmode_actions_staged (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  action_type VARCHAR(100) NOT NULL, -- 'market_positioning', 'revenue_matching', 'pricing_adjustment', 'compliance_filing', 'competitive_response'
  action_phase INT, -- 1, 2, 3, or 4
  action_title VARCHAR(255) NOT NULL,
  action_description TEXT,
  required_steps JSONB, -- [{step: '', sequence: 1, status: 'pending'}, ...]
  estimated_impact JSONB, -- {revenue: 0, margin: 0, risk: 0}
  approval_required BOOLEAN DEFAULT FALSE,
  ceo_approved BOOLEAN DEFAULT FALSE,
  ceo_approved_at TIMESTAMPTZ,
  approval_ttl_minutes INT DEFAULT 480, -- 8 hour window
  execution_scheduled BOOLEAN DEFAULT FALSE,
  execution_started_at TIMESTAMPTZ,
  execution_completed_at TIMESTAMPTZ,
  execution_result JSONB,
  reversible UNTIL TIMESTAMPTZ DEFAULT (NOW() + INTERVAL '2 hours'),
  undo_requested BOOLEAN DEFAULT FALSE,
  undone_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, action_title, created_at::DATE)
);

CREATE INDEX idx_staged_actions_pending ON core.morning_godmode_actions_staged(tenant_id, ceo_approved, execution_completed_at DESC)
WHERE execution_completed_at IS NULL;

-- 1993: Real-time dashboard activity stream
CREATE TABLE IF NOT EXISTS core.morning_godmode_activity_stream (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  event_type VARCHAR(100) NOT NULL, -- 'deal_matched', 'revenue_earned', 'price_adjusted', 'alert_created', 'action_executed'
  event_title VARCHAR(255) NOT NULL,
  event_magnitude VARCHAR(50), -- 'small', 'medium', 'large'
  revenue_impact NUMERIC,
  event_data JSONB,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  read_by_ceo BOOLEAN DEFAULT FALSE
);

CREATE INDEX idx_activity_stream_unread ON core.morning_godmode_activity_stream(tenant_id, read_by_ceo, created_at DESC)
WHERE read_by_ceo = FALSE;

-- 1994: Comparison mode (see what competitors are doing)
CREATE TABLE IF NOT EXISTS core.competitive_landscape_snapshot (
  id BIGSERIAL PRIMARY KEY,
  snapshot_date DATE NOT NULL,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  total_companies_tracked INT,
  avg_pricing NUMERIC,
  avg_margin NUMERIC,
  pricing_aggression_index NUMERIC CHECK (pricing_aggression_index >= 0 AND pricing_aggression_index <= 100),
  market_leader_name VARCHAR(255),
  market_leader_pricing_strategy VARCHAR(100),
  emerging_threats JSONB,
  market_opportunities JSONB,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(snapshot_date, industry_code, country_code)
);

-- Enable RLS
ALTER TABLE core.peer_benchmarking ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.benchmark_vs_peer_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.reverse_matching_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.network_collective_bargaining ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.peer_learning_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.morning_godmode_dashboard_cache ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.morning_godmode_actions_staged ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.morning_godmode_activity_stream ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.competitive_landscape_snapshot ENABLE ROW LEVEL SECURITY;

-- RLS policies
CREATE POLICY "benchmarking_read" ON core.peer_benchmarking FOR SELECT USING (TRUE); -- Public benchmarks
CREATE POLICY "insights_isolation" ON core.benchmark_vs_peer_insights FOR ALL USING (auth.tenant_id() = tenant_id);
CREATE POLICY "reverse_matching_isolation" ON core.reverse_matching_opportunities FOR ALL USING (auth.tenant_id() = initiating_tenant_id OR auth.tenant_id() = target_tenant_id);
CREATE POLICY "collective_bargaining_read" ON core.network_collective_bargaining FOR SELECT USING (TRUE);
CREATE POLICY "learning_isolation" ON core.peer_learning_insights FOR ALL USING (auth.tenant_id() = subscriber_tenant_id);
CREATE POLICY "dashboard_cache_isolation" ON core.morning_godmode_dashboard_cache FOR ALL USING (auth.tenant_id() = tenant_id);
CREATE POLICY "actions_staged_isolation" ON core.morning_godmode_actions_staged FOR ALL USING (auth.tenant_id() = tenant_id);
CREATE POLICY "activity_stream_isolation" ON core.morning_godmode_activity_stream FOR ALL USING (auth.tenant_id() = tenant_id);
CREATE POLICY "landscape_read" ON core.competitive_landscape_snapshot FOR SELECT USING (TRUE);
