-- GODMODE ABOS PHASE 4: GLOBAL MARKET CAPTURE & SCALING
-- Production deployment: 2026-11-26

CREATE SCHEMA IF NOT EXISTS abos_market;

CREATE TABLE abos_market.industry_market_segments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_code VARCHAR,
  industry_name VARCHAR,
  country_code VARCHAR,
  total_addressable_market NUMERIC,
  serviceable_addressable_market NUMERIC,
  market_maturity VARCHAR,
  priority_tier INT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.customer_acquisition (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  acquisition_channel VARCHAR,
  acquisition_cost NUMERIC,
  industry_code VARCHAR,
  country_code VARCHAR,
  estimated_arr NUMERIC,
  feature_adoption_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.network_effect_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_date DATE,
  total_active_customers INT,
  customers_by_industry JSONB,
  peer_benchmark_datapoints INT,
  system_intelligence_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.retention_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cohort_month VARCHAR,
  initial_customers INT,
  month_1_retention NUMERIC,
  month_3_retention NUMERIC,
  month_6_retention NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.revenue_stacking_outcomes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  original_arr NUMERIC,
  arr_after_30_days NUMERIC,
  arr_growth_pct NUMERIC,
  stacking_moves_count INT,
  satisfaction_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.expansion_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  opportunity_type VARCHAR,
  target_country VARCHAR,
  target_industry VARCHAR,
  market_size_estimate NUMERIC,
  priority_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.competitive_intelligence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  competitor_name VARCHAR,
  industry_code VARCHAR,
  move_type VARCHAR,
  our_advantage TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_market.market_health_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_date DATE,
  new_customers_this_month INT,
  arr_this_month NUMERIC,
  arr_growth_mom NUMERIC,
  customer_satisfaction_nps INT,
  created_at TIMESTAMP DEFAULT now()
);

GRANT ALL ON abos_market.* TO authenticated;
