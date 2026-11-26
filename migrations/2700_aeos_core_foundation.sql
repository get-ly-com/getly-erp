-- AEOS Phase 1-7 Foundation: Autonomous Economy Operating System
-- Migration 2700-2750: All core tables for all 7 phases built in parallel
-- Author: Godmode AEOS Build
-- Created: 2026-11-26

-- Enable extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_trgm";

-- ============================================================================
-- PHASE 1: DEAL DISCOVERY ENGINE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.deal_discovery_scans (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  scan_timestamp TIMESTAMPTZ DEFAULT now(),
  country_code VARCHAR(2),
  industry_code INT,
  supply_data JSONB NOT NULL DEFAULT '{}',
  demand_data JSONB NOT NULL DEFAULT '{}',
  arbitrage_opportunities INT DEFAULT 0,
  deals_proposed INT DEFAULT 0,
  confidence_score INT CHECK (confidence_score >= 0 AND confidence_score <= 100),
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'processing', 'completed', 'error'
  error_message TEXT,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS aeos.autonomous_deals (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  deal_number VARCHAR(50) UNIQUE NOT NULL,
  buyer_tenant_id UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  seller_tenant_id UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  deal_type VARCHAR(50) NOT NULL, -- 'standard', 'arbitrage', 'jv', 'compliance_route', 'growth'
  deal_value DECIMAL(18,2) NOT NULL,
  deal_currency VARCHAR(3) DEFAULT 'USD',
  ai_negotiated_price DECIMAL(18,2),
  original_proposed_price DECIMAL(18,2),
  margin_percent DECIMAL(5,2),
  getly_take DECIMAL(18,2),
  getly_take_percent DECIMAL(5,2) DEFAULT 20, -- 15-30%
  buyer_take DECIMAL(18,2),
  seller_take DECIMAL(18,2),
  status VARCHAR(50) DEFAULT 'discovered', -- 'discovered', 'proposed', 'negotiating', 'executing', 'completed', 'disputed', 'failed'
  confidence_score INT CHECK (confidence_score >= 0 AND confidence_score <= 100),
  ai_negotiator_model VARCHAR(100),
  negotiation_rounds INT DEFAULT 0,
  negotiation_time_seconds INT,
  contract_generated BOOLEAN DEFAULT FALSE,
  contract_signed_buyer BOOLEAN DEFAULT FALSE,
  contract_signed_seller BOOLEAN DEFAULT FALSE,
  contract_url TEXT,
  arbitrage_type VARCHAR(50), -- 'price', 'tax', 'regulatory', 'timing', NULL if none
  arbitrage_details JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ DEFAULT now(),
  executed_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  created_by VARCHAR(100) DEFAULT 'AI_DISCOVERY_ENGINE',
  updated_at TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- PHASE 2: AUTONOMOUS ARBITRAGE MARKETPLACE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.price_arbitrage_opportunities (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  deal_id UUID REFERENCES aeos.autonomous_deals(id) ON DELETE CASCADE,
  source_country VARCHAR(2),
  source_supplier_id UUID REFERENCES public.companies(id),
  source_price DECIMAL(18,2),
  source_tax_rate DECIMAL(5,2),
  source_currency VARCHAR(3),
  destination_country VARCHAR(2),
  destination_buyer_id UUID REFERENCES public.companies(id),
  destination_price DECIMAL(18,2),
  destination_tax_rate DECIMAL(5,2),
  destination_currency VARCHAR(3),
  profit_margin_percent DECIMAL(5,2),
  profit_amount DECIMAL(18,2),
  getly_cut DECIMAL(18,2),
  regulatory_risk_level VARCHAR(20), -- 'low', 'medium', 'high'
  legal_flags JSONB DEFAULT '[]',
  confidence_score INT,
  arbitrage_path JSONB NOT NULL DEFAULT '{}', -- {country_sequence, compliance_route, tax_strategy}
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS aeos.tax_arbitrage_routes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  deal_id UUID REFERENCES aeos.autonomous_deals(id) ON DELETE CASCADE,
  source_country VARCHAR(2),
  destination_country VARCHAR(2),
  intermediate_countries VARCHAR(500), -- comma-separated route
  tax_saved_amount DECIMAL(18,2),
  tax_saved_percent DECIMAL(5,2),
  getly_cut DECIMAL(18,2),
  filing_requirements JSONB DEFAULT '{}',
  filing_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'filed', 'completed', 'error'
  regulatory_compliance_score INT,
  legal_opinion TEXT,
  created_at TIMESTAMPTZ DEFAULT now(),
  executed_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ
);

-- ============================================================================
-- PHASE 3: PREDICTIVE DEAL CREATION (JV ENGINE)
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.cash_flow_predictions (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  prediction_date TIMESTAMPTZ,
  prediction_horizon_days INT,
  predicted_cash_position DECIMAL(18,2),
  confidence_score INT,
  risk_level VARCHAR(20), -- 'low', 'medium', 'high', 'critical'
  cash_flow_shortage_projected BOOLEAN,
  shortage_amount DECIMAL(18,2),
  shortage_start_date DATE,
  shortage_duration_days INT,
  recommended_actions JSONB DEFAULT '[]',
  jv_opportunities JSONB DEFAULT '[]',
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS aeos.autonomous_jv_partnerships (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  deal_id UUID REFERENCES aeos.autonomous_deals(id) ON DELETE CASCADE,
  company_a_id UUID REFERENCES public.companies(id),
  company_b_id UUID REFERENCES public.companies(id),
  company_a_role VARCHAR(50), -- 'lead', 'partner', 'operator'
  company_b_role VARCHAR(50),
  company_a_revenue_share_percent DECIMAL(5,2),
  company_b_revenue_share_percent DECIMAL(5,2),
  getly_take_percent DECIMAL(5,2) DEFAULT 15,
  jv_contract_value DECIMAL(18,2),
  jv_opportunity_description TEXT,
  predicted_revenue DECIMAL(18,2),
  predicted_margin_percent DECIMAL(5,2),
  status VARCHAR(50) DEFAULT 'proposed', -- 'proposed', 'negotiating', 'active', 'completed', 'disputed'
  jv_contract_url TEXT,
  signed_by_company_a BOOLEAN DEFAULT FALSE,
  signed_by_company_b BOOLEAN DEFAULT FALSE,
  co_bid_target_id UUID, -- Opportunity they're bidding on together
  co_bid_submission_status VARCHAR(50),
  co_bid_win_probability INT,
  created_at TIMESTAMPTZ DEFAULT now(),
  activated_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ
);

-- ============================================================================
-- PHASE 4: AUTONOMOUS SUPPLY CHAIN FULFILLMENT
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.supply_chain_orders (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  order_number VARCHAR(50) UNIQUE,
  buyer_tenant_id UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  buyer_order_id UUID, -- Link to original buyer's order
  product_code VARCHAR(100),
  product_description TEXT,
  quantity INT,
  unit_price DECIMAL(18,2),
  total_order_value DECIMAL(18,2),
  delivery_location_country VARCHAR(2),
  delivery_location_city VARCHAR(100),
  delivery_deadline DATE,
  priority_level VARCHAR(20), -- 'standard', 'high', 'urgent'
  optimization_criteria JSONB DEFAULT '{"cost": 40, "speed": 30, "compliance": 20, "quality": 10}',
  status VARCHAR(50) DEFAULT 'routing', -- 'routing', 'proposed', 'accepted', 'fulfilling', 'completed', 'failed'
  assigned_supplier_id UUID REFERENCES public.companies(id),
  assigned_supplier_price DECIMAL(18,2),
  routing_confidence_score INT,
  routing_evaluation_time_ms INT,
  getly_routing_fee DECIMAL(18,2),
  getly_take_percent DECIMAL(5,2) DEFAULT 2.5,
  created_at TIMESTAMPTZ DEFAULT now(),
  routed_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS aeos.supplier_routing_evaluation (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  order_id UUID REFERENCES aeos.supply_chain_orders(id) ON DELETE CASCADE,
  supplier_id UUID REFERENCES public.companies(id),
  supplier_name VARCHAR(255),
  supplier_rating DECIMAL(3,2),
  supplier_lead_time_days INT,
  supplier_price DECIMAL(18,2),
  supplier_quality_score INT,
  supplier_compliance_score INT,
  total_score DECIMAL(5,2),
  rank_position INT,
  selected BOOLEAN DEFAULT FALSE,
  evaluation_timestamp TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- PHASE 5: AUTONOMOUS TALENT & SERVICES MARKETPLACE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.service_requests (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  request_number VARCHAR(50) UNIQUE,
  requesting_tenant_id UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  service_type VARCHAR(100), -- 'consulting', 'freelance', 'contract_labor', 'professional_services'
  service_description TEXT,
  required_skills JSONB DEFAULT '[]',
  required_certifications JSONB DEFAULT '[]',
  budget_amount DECIMAL(18,2),
  budget_currency VARCHAR(3) DEFAULT 'USD',
  timeline_days INT,
  location_preference VARCHAR(50), -- 'remote', 'onsite', 'flexible'
  status VARCHAR(50) DEFAULT 'matching', -- 'matching', 'proposals_received', 'negotiating', 'assigned', 'active', 'completed'
  assigned_provider_id UUID REFERENCES public.companies(id),
  assigned_provider_price DECIMAL(18,2),
  assigned_provider_start_date DATE,
  assigned_provider_end_date DATE,
  getly_commission_percent DECIMAL(5,2) DEFAULT 25,
  getly_commission_amount DECIMAL(18,2),
  matching_confidence_score INT,
  created_at TIMESTAMPTZ DEFAULT now(),
  assigned_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS aeos.service_provider_profiles (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  provider_tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  skills JSONB DEFAULT '[]',
  certifications JSONB DEFAULT '[]',
  hourly_rate_min DECIMAL(10,2),
  hourly_rate_max DECIMAL(10,2),
  availability_percent INT, -- 0-100
  success_rate DECIMAL(5,2), -- 0-100
  total_projects_completed INT DEFAULT 0,
  total_revenue_generated DECIMAL(18,2) DEFAULT 0,
  average_client_rating DECIMAL(3,2),
  preferred_service_types JSONB DEFAULT '[]',
  preferred_locations JSONB DEFAULT '[]',
  created_at TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- PHASE 6: REGULATORY & COMPLIANCE ARBITRAGE ENGINE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.compliance_routes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  route_number VARCHAR(50) UNIQUE,
  original_country VARCHAR(2),
  destination_country VARCHAR(2),
  routing_through_countries VARCHAR(500), -- Intermediate routing
  deal_value DECIMAL(18,2),
  original_tax_rate DECIMAL(5,2),
  routed_tax_rate DECIMAL(5,2),
  tax_savings DECIMAL(18,2),
  getly_take_percent DECIMAL(5,2) DEFAULT 5, -- 2-5% of savings
  getly_take_amount DECIMAL(18,2),
  regulatory_risk_level VARCHAR(20), -- 'low', 'medium', 'high'
  compliance_score INT,
  legal_opinion TEXT,
  filing_requirements JSONB DEFAULT '{}',
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'filed', 'approved', 'active', 'completed'
  filing_deadline DATE,
  filed_date DATE,
  approval_date DATE,
  created_at TIMESTAMPTZ DEFAULT now(),
  activated_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS aeos.regulatory_mapping (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  country_code VARCHAR(2),
  industry_code INT,
  regulation_name VARCHAR(255),
  regulation_text TEXT,
  compliance_requirement TEXT,
  filing_frequency VARCHAR(50),
  filing_deadline_days INT,
  penalty_for_non_compliance DECIMAL(18,2),
  automation_possible BOOLEAN,
  automation_script_id UUID,
  last_updated TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- PHASE 7: AUTONOMOUS GROWTH HACKING ENGINE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.growth_experiments (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  experiment_name VARCHAR(255),
  industry_code INT,
  country_code VARCHAR(2),
  experiment_type VARCHAR(100), -- 'channel', 'messaging', 'pricing', 'feature', 'partnership'
  hypothesis TEXT,
  control_group_size INT,
  test_group_size INT,
  status VARCHAR(50) DEFAULT 'running', -- 'running', 'completed', 'failed', 'rolled_out'
  start_date TIMESTAMPTZ,
  end_date TIMESTAMPTZ,
  primary_metric VARCHAR(100),
  primary_metric_baseline DECIMAL(10,2),
  primary_metric_result DECIMAL(10,2),
  primary_metric_improvement_percent DECIMAL(5,2),
  statistical_significance INT, -- 0-100
  estimated_impact_revenue DECIMAL(18,2),
  getly_take_percent DECIMAL(5,2) DEFAULT 7.5, -- 5-10% of incremental revenue
  rollout_recommendation VARCHAR(50), -- 'rollout_all', 'rollout_partial', 'hold', 'terminate'
  rolled_out_to_percent INT DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  completed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS aeos.growth_rollout_tracking (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  experiment_id UUID REFERENCES aeos.growth_experiments(id) ON DELETE CASCADE,
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  industry_code INT,
  rollout_start_date DATE,
  rollout_end_date DATE,
  incremental_revenue_generated DECIMAL(18,2),
  getly_take_amount DECIMAL(18,2),
  status VARCHAR(50) DEFAULT 'active',
  created_at TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- UNIFIED EXECUTION & REVENUE TRACKING
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.autonomous_execution_ledger (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  execution_id VARCHAR(100) UNIQUE,
  deal_id UUID REFERENCES aeos.autonomous_deals(id) ON DELETE CASCADE,
  jv_id UUID REFERENCES aeos.autonomous_jv_partnerships(id) ON DELETE SET NULL,
  order_id UUID REFERENCES aeos.supply_chain_orders(id) ON DELETE SET NULL,
  service_request_id UUID REFERENCES aeos.service_requests(id) ON DELETE SET NULL,
  compliance_route_id UUID REFERENCES aeos.compliance_routes(id) ON DELETE SET NULL,
  experiment_id UUID REFERENCES aeos.growth_experiments(id) ON DELETE SET NULL,
  action_type VARCHAR(100), -- 'discover', 'negotiate', 'execute', 'route', 'comply', 'split_revenue', 'grow'
  executed_by VARCHAR(100), -- 'AI_DISCOVERY', 'AI_NEGOTIATOR', 'AI_ROUTER', 'AI_COMPLIANCE', 'AI_GROWTH'
  confidence_score INT,
  outcome VARCHAR(50), -- 'success', 'escalated', 'failed', 'pending_approval'
  execution_time_ms INT,
  execution_timestamp TIMESTAMPTZ DEFAULT now(),
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS aeos.revenue_attribution (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  execution_ledger_id UUID REFERENCES aeos.autonomous_execution_ledger(id) ON DELETE CASCADE,
  total_transaction_value DECIMAL(18,2),
  getly_take DECIMAL(18,2),
  getly_take_percent DECIMAL(5,2),
  company_a_take DECIMAL(18,2),
  company_b_take DECIMAL(18,2),
  insurance_pool_contribution DECIMAL(18,2),
  regulatory_compliance_fee DECIMAL(18,2),
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'completed', 'disputed', 'settled'
  settlement_date DATE,
  created_at TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- REAL-TIME ORCHESTRATION STATE
-- ============================================================================

CREATE TABLE IF NOT EXISTS aeos.orchestration_state (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  state_key VARCHAR(255) UNIQUE NOT NULL,
  state_value JSONB NOT NULL,
  namespace VARCHAR(100),
  version INT DEFAULT 1,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS aeos.autonomous_job_queue (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  job_type VARCHAR(100),
  job_payload JSONB NOT NULL,
  priority INT DEFAULT 50, -- 1-100
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'processing', 'completed', 'failed', 'retry'
  retry_count INT DEFAULT 0,
  max_retries INT DEFAULT 3,
  created_at TIMESTAMPTZ DEFAULT now(),
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  error_message TEXT
);

-- ============================================================================
-- INDEXES FOR PERFORMANCE
-- ============================================================================

CREATE INDEX idx_autonomous_deals_status ON aeos.autonomous_deals(status);
CREATE INDEX idx_autonomous_deals_buyer_seller ON aeos.autonomous_deals(buyer_tenant_id, seller_tenant_id);
CREATE INDEX idx_autonomous_deals_created ON aeos.autonomous_deals(created_at DESC);
CREATE INDEX idx_supply_chain_orders_status ON aeos.supply_chain_orders(status);
CREATE INDEX idx_supply_chain_orders_routing ON aeos.supply_chain_orders(routed_at DESC);
CREATE INDEX idx_service_requests_status ON aeos.service_requests(status);
CREATE INDEX idx_compliance_routes_status ON aeos.compliance_routes(status);
CREATE INDEX idx_growth_experiments_status ON aeos.growth_experiments(status);
CREATE INDEX idx_execution_ledger_deal ON aeos.autonomous_execution_ledger(deal_id);
CREATE INDEX idx_revenue_attribution_getly ON aeos.revenue_attribution(getly_take DESC);
CREATE INDEX idx_job_queue_status_priority ON aeos.autonomous_job_queue(status, priority DESC);

-- ============================================================================
-- RLS POLICIES (Row Level Security)
-- ============================================================================

ALTER TABLE aeos.autonomous_deals ENABLE ROW LEVEL SECURITY;
ALTER TABLE aeos.supply_chain_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE aeos.service_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE aeos.compliance_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE aeos.growth_experiments ENABLE ROW LEVEL SECURITY;

-- Allow companies to see their own deals
CREATE POLICY aeos_deals_access ON aeos.autonomous_deals
  FOR ALL USING (
    buyer_tenant_id = auth.uid() OR
    seller_tenant_id = auth.uid() OR
    EXISTS (SELECT 1 FROM public.companies WHERE id = auth.uid() AND role = 'admin')
  );

-- Allow companies to see their own orders
CREATE POLICY aeos_orders_access ON aeos.supply_chain_orders
  FOR ALL USING (
    buyer_tenant_id = auth.uid() OR
    assigned_supplier_id = auth.uid() OR
    EXISTS (SELECT 1 FROM public.companies WHERE id = auth.uid() AND role = 'admin')
  );

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT ALL ON SCHEMA aeos TO postgres;
GRANT ALL ON ALL TABLES IN SCHEMA aeos TO postgres;
GRANT ALL ON ALL SEQUENCES IN SCHEMA aeos TO postgres;

-- Allow authenticated users to query (filtered by RLS)
GRANT SELECT ON aeos.autonomous_deals TO authenticated;
GRANT SELECT ON aeos.supply_chain_orders TO authenticated;
GRANT SELECT ON aeos.service_requests TO authenticated;
GRANT SELECT ON aeos.compliance_routes TO authenticated;
GRANT SELECT ON aeos.growth_experiments TO authenticated;
