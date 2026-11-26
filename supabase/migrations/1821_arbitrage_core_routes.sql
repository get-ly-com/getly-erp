-- Migration 1821: Real-time Regulatory Arbitrage - Core Routes & Decision Tables
-- Creates arbitrage routing tables for tax/compliance optimization across 189 countries
-- Part of Phase 3: Real-time Regulatory Arbitrage (Autonomous Compliance)

-- Core Arbitrage Routes Table
CREATE TABLE IF NOT EXISTS public.arbitrage_routes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Route Definition
  source_country VARCHAR(3) NOT NULL,
  destination_country VARCHAR(3) NOT NULL,
  entity_type VARCHAR(100) NOT NULL, -- LLC, GmbH, SAU, SPV, etc.

  -- Tax & Compliance Metrics
  tax_rate NUMERIC(5,2) NOT NULL, -- % tax rate
  compliance_cost NUMERIC(15,2) NOT NULL, -- Annual compliance cost in USD
  regulatory_burden_score NUMERIC(3,2) NOT NULL, -- 0.0-1.0 (1.0 = highest burden)
  foresee_risk NUMERIC(3,2) NOT NULL, -- 0.0-1.0 risk of regulatory change

  -- Optimization Score
  optimal_score NUMERIC(5,2) NOT NULL, -- Calculated: (1 - tax_rate) * (1 - regulatory_burden) * (1 - foresee_risk)

  -- Route Metadata
  setup_cost NUMERIC(15,2), -- One-time setup cost
  annual_maintenance_cost NUMERIC(15,2),
  setup_time_days INT, -- Days to establish entity

  -- Performance Tracking
  transactions_routed INT DEFAULT 0,
  total_savings_generated NUMERIC(15,2) DEFAULT 0,
  avg_transaction_savings NUMERIC(15,2) DEFAULT 0,

  -- Activation & Validity
  is_active BOOLEAN DEFAULT true,
  valid_from TIMESTAMP DEFAULT NOW(),
  valid_until TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),

  UNIQUE(source_country, destination_country, entity_type)
);

-- Transaction Routing History
CREATE TABLE IF NOT EXISTS public.transaction_routing_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Transaction Reference
  transaction_id UUID NOT NULL,
  transaction_type VARCHAR(50), -- invoice, payment, transfer, etc.
  original_amount NUMERIC(15,2) NOT NULL,
  currency_code VARCHAR(3) NOT NULL,

  -- Routing Decision
  routed_through VARCHAR(3) NOT NULL, -- Country code of routing jurisdiction
  routed_entity_type VARCHAR(100),
  routing_decision_confidence NUMERIC(3,2), -- 0.0-1.0

  -- Financial Impact
  estimated_tax_savings NUMERIC(15,2) NOT NULL,
  estimated_compliance_savings NUMERIC(15,2) DEFAULT 0,
  estimated_fx_advantage NUMERIC(15,2) DEFAULT 0,
  estimated_entity_structure_cost NUMERIC(15,2) DEFAULT 0,
  total_estimated_savings NUMERIC(15,2) NOT NULL,

  -- Actual Results (populated post-settlement)
  actual_tax_savings NUMERIC(15,2),
  actual_compliance_savings NUMERIC(15,2),
  actual_fx_advantage NUMERIC(15,2),
  actual_entity_structure_cost NUMERIC(15,2),
  total_actual_savings NUMERIC(15,2),

  -- Getly Revenue (10% of savings)
  getly_revenue_earned NUMERIC(15,2),

  -- Routing Metadata
  routing_model_version VARCHAR(20),
  ml_confidence_score NUMERIC(3,2),

  -- Status
  status VARCHAR(50) DEFAULT 'pending', -- pending, executed, settled, error
  error_message TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  executed_at TIMESTAMP,
  settled_at TIMESTAMP,
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Jurisdiction Ratings Table
CREATE TABLE IF NOT EXISTS public.jurisdiction_ratings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Jurisdiction
  country_code VARCHAR(3) NOT NULL,
  country_name VARCHAR(100),
  industry_code VARCHAR(10), -- NULL = general, or specific industry code

  -- Efficiency Scores (0.0-1.0)
  tax_efficiency_score NUMERIC(3,2) NOT NULL, -- Lower is better
  regulatory_burden_score NUMERIC(3,2) NOT NULL,
  ease_of_doing_business NUMERIC(3,2) NOT NULL,

  -- Composite Ratings
  overall_rank INT, -- 1 (best) to 189 (worst)
  regional_rank INT,

  -- Supporting Data
  latest_tax_changes JSONB, -- {date, changes: [{type, impact}]}
  regulatory_trends JSONB, -- {trend_name, direction, severity}

  -- Data Quality
  data_confidence NUMERIC(3,2), -- 0.0-1.0
  last_verified TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),

  UNIQUE(country_code, COALESCE(industry_code, 'general'))
);

-- Entity Type Registry
CREATE TABLE IF NOT EXISTS public.entity_type_registry (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Entity Details
  country_code VARCHAR(3) NOT NULL,
  entity_type_code VARCHAR(50) NOT NULL,
  entity_type_name VARCHAR(100), -- LLC, GmbH, UAB, SAU, etc.

  -- Tax & Compliance
  tax_rate NUMERIC(5,2) NOT NULL,
  corporate_tax_rate NUMERIC(5,2),
  dividend_tax_rate NUMERIC(5,2),
  capital_gains_tax_rate NUMERIC(5,2),

  -- Compliance Requirements
  compliance_requirements JSONB, -- {annual_filing, quarterly_reports, audit_required, etc.}
  setup_cost NUMERIC(15,2) NOT NULL,
  annual_cost NUMERIC(15,2) NOT NULL,
  setup_time_days INT,

  -- Eligibility & Restrictions
  min_shareholders INT,
  max_shareholders INT,
  foreign_ownership_allowed BOOLEAN,
  foreign_ownership_restrictions TEXT,

  -- Operational Details
  jurisdiction_restrictions JSONB, -- {allowed_industries, prohibited_activities}
  reporting_language_options JSONB,

  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),

  UNIQUE(country_code, entity_type_code)
);

-- FX Arbitrage Data
CREATE TABLE IF NOT EXISTS public.fx_arbitrage_data (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Currency Pair
  currency_pair VARCHAR(6) NOT NULL, -- EURUSD, GBPUSD, etc.
  base_currency VARCHAR(3) NOT NULL,
  quote_currency VARCHAR(3) NOT NULL,

  -- Rate & Timing
  spot_rate NUMERIC(15,8) NOT NULL,
  bid_rate NUMERIC(15,8),
  ask_rate NUMERIC(15,8),
  rate_timestamp TIMESTAMP NOT NULL,

  -- Tax Implications
  tax_implications JSONB, -- {jurisdiction_advantages, timing_impact}
  withholding_tax_rate NUMERIC(5,2),

  -- Optimal Routing
  optimal_route VARCHAR(3), -- Preferred jurisdiction for this pair
  route_advantage_pct NUMERIC(5,2), -- % advantage vs direct route

  -- Forecast Data
  forecast_1day NUMERIC(15,8),
  forecast_7day NUMERIC(15,8),
  forecast_30day NUMERIC(15,8),

  -- Volatility Metrics
  volatility_pct NUMERIC(5,2),
  trend VARCHAR(10), -- up, down, stable

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes for Performance
CREATE INDEX idx_arbitrage_routes_source_dest ON public.arbitrage_routes(source_country, destination_country);
CREATE INDEX idx_arbitrage_routes_optimal_score ON public.arbitrage_routes(optimal_score DESC);
CREATE INDEX idx_transaction_routing_company ON public.transaction_routing_history(company_id);
CREATE INDEX idx_transaction_routing_status ON public.transaction_routing_history(status);
CREATE INDEX idx_transaction_routing_created ON public.transaction_routing_history(created_at DESC);
CREATE INDEX idx_jurisdiction_country ON public.jurisdiction_ratings(country_code);
CREATE INDEX idx_jurisdiction_overall_rank ON public.jurisdiction_ratings(overall_rank);
CREATE INDEX idx_entity_registry_country_type ON public.entity_type_registry(country_code, entity_type_code);
CREATE INDEX idx_fx_arbitrage_pair ON public.fx_arbitrage_data(currency_pair);
CREATE INDEX idx_fx_arbitrage_timestamp ON public.fx_arbitrage_data(rate_timestamp DESC);

-- Enable RLS
ALTER TABLE public.arbitrage_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transaction_routing_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jurisdiction_ratings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.entity_type_registry ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_arbitrage_data ENABLE ROW LEVEL SECURITY;

-- RLS Policies - arbitrage_routes (read all, write admin)
CREATE POLICY "arbitrage_routes_read" ON public.arbitrage_routes
  FOR SELECT USING (TRUE);
CREATE POLICY "arbitrage_routes_write" ON public.arbitrage_routes
  FOR ALL USING (tenant_id = auth.uid());

-- RLS Policies - transaction_routing_history (users see own company)
CREATE POLICY "transaction_routing_read" ON public.transaction_routing_history
  FOR SELECT USING (company_id = auth.uid());
CREATE POLICY "transaction_routing_write" ON public.transaction_routing_history
  FOR ALL USING (company_id = auth.uid());

-- RLS Policies - jurisdiction_ratings (read all)
CREATE POLICY "jurisdiction_ratings_read" ON public.jurisdiction_ratings
  FOR SELECT USING (TRUE);

-- RLS Policies - entity_registry (read all)
CREATE POLICY "entity_registry_read" ON public.entity_type_registry
  FOR SELECT USING (TRUE);

-- RLS Policies - fx_arbitrage_data (read all)
CREATE POLICY "fx_arbitrage_read" ON public.fx_arbitrage_data
  FOR SELECT USING (TRUE);

-- Grant permissions
GRANT SELECT ON public.arbitrage_routes TO authenticated;
GRANT SELECT ON public.transaction_routing_history TO authenticated;
GRANT INSERT ON public.transaction_routing_history TO authenticated;
GRANT UPDATE ON public.transaction_routing_history TO authenticated;
GRANT SELECT ON public.jurisdiction_ratings TO authenticated;
GRANT SELECT ON public.entity_type_registry TO authenticated;
GRANT SELECT ON public.fx_arbitrage_data TO authenticated;
