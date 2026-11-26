-- ============================================================================
-- HCOS: Human Capital Operating System - Core Foundation
-- Migration 2800: Base schema for all 5 phases
-- Author: Godmode HCOS
-- Purpose: Become the unfireable nervous system of organizational capability
-- ============================================================================

-- Create HCOS schema
CREATE SCHEMA IF NOT EXISTS hcos;
GRANT USAGE ON SCHEMA hcos TO authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA hcos GRANT SELECT ON TABLES TO authenticated;

-- ============================================================================
-- PHASE 1: Capability as Currency (Skill Tokens, Organizational Equity)
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.capability_domains (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  domain_name VARCHAR(255) NOT NULL,
  description TEXT,
  industry_code VARCHAR(10),
  country_code VARCHAR(2),
  total_capability_score INT DEFAULT 0,
  total_tokens_issued DECIMAL(18,2) DEFAULT 0,
  revenue_impact_ytd DECIMAL(18,2) DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(tenant_id, domain_name)
);

CREATE TABLE IF NOT EXISTS hcos.capability_tokens (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  token_type VARCHAR(50), -- 'base', 'earned', 'traded', 'awarded'
  skill_name VARCHAR(255) NOT NULL,
  skill_category VARCHAR(100),
  proficiency_level INT CHECK (proficiency_level BETWEEN 1 AND 5), -- 1=novice, 5=master
  token_value DECIMAL(10,4), -- How much this skill is worth in revenue
  total_tokens DECIMAL(18,2) DEFAULT 1.0,
  available_tokens DECIMAL(18,2) DEFAULT 1.0,
  locked_tokens DECIMAL(18,2) DEFAULT 0, -- In training/trading
  owner_person_id UUID REFERENCES public.people(id),
  certifications TEXT[], -- Array of certification IDs
  verified_by UUID, -- Person who verified
  verified_at TIMESTAMPTZ,
  confidence_score INT DEFAULT 0, -- 0-100, AI confidence in token validity
  revenue_attributed DECIMAL(18,2) DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id),
  INDEX (owner_person_id),
  INDEX (proficiency_level)
);

CREATE TABLE IF NOT EXISTS hcos.organizational_equity (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  person_id UUID NOT NULL REFERENCES public.people(id),
  equity_score DECIMAL(10,4) DEFAULT 0, -- Their % of org's capability value
  capability_tokens_owned DECIMAL(18,2) DEFAULT 0,
  revenue_attributed DECIMAL(18,2) DEFAULT 0, -- $$ they directly generated
  advancement_potential INT DEFAULT 0, -- 0-100 score
  retention_risk INT DEFAULT 0, -- 0-100, burnout/flight risk
  advancement_path JSONB, -- Predicted next 3 roles + timeline
  mentoring_capacity INT DEFAULT 0, -- Can they teach N more people?
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(tenant_id, person_id)
);

CREATE TABLE IF NOT EXISTS hcos.capability_trades (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  from_team_id UUID, -- Department/team losing capability
  to_team_id UUID, -- Department/team gaining capability
  from_person_id UUID NOT NULL REFERENCES public.people(id),
  to_person_id UUID NOT NULL REFERENCES public.people(id),
  capability_token_id UUID NOT NULL REFERENCES hcos.capability_tokens(id),
  tokens_traded DECIMAL(18,2) NOT NULL,
  value_traded DECIMAL(18,2) NOT NULL,
  revenue_share_pct DECIMAL(5,2), -- % of future revenue goes to from_person
  status VARCHAR(50) DEFAULT 'pending', -- pending, approved, executing, completed
  executed_at TIMESTAMPTZ,
  roi_realized DECIMAL(18,2) DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, status)
);

-- ============================================================================
-- PHASE 2: Learning ROI & Business Driver
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.training_programs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  program_name VARCHAR(255) NOT NULL,
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  description TEXT,
  industry_code VARCHAR(10),
  training_type VARCHAR(50), -- 'compliance', 'upskilling', 'strategic', 'remedial'
  duration_hours DECIMAL(8,2) NOT NULL,
  cost_per_person DECIMAL(10,2) NOT NULL,
  capacity INT DEFAULT 50,
  enrolled_count INT DEFAULT 0,
  status VARCHAR(50) DEFAULT 'draft', -- draft, approved, active, completed
  expected_roi DECIMAL(10,2), -- Revenue multiplier (e.g., 3.5x)
  confidence_score INT DEFAULT 0, -- 0-100
  created_by UUID NOT NULL REFERENCES public.people(id),
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, status)
);

CREATE TABLE IF NOT EXISTS hcos.training_enrollments (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  program_id UUID NOT NULL REFERENCES hcos.training_programs(id),
  person_id UUID NOT NULL REFERENCES public.people(id),
  enrollment_date TIMESTAMPTZ DEFAULT now(),
  completion_date TIMESTAMPTZ,
  status VARCHAR(50) DEFAULT 'enrolled', -- enrolled, in_progress, completed, failed
  performance_score INT, -- 0-100
  revenue_before DECIMAL(18,2), -- Baseline revenue from this person
  revenue_after DECIMAL(18,2), -- After training
  revenue_lift DECIMAL(18,2), -- Difference
  roi_multiple DECIMAL(10,2), -- How many X cost was recovered
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, program_id, person_id)
);

CREATE TABLE IF NOT EXISTS hcos.roi_tracking (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  training_program_id UUID NOT NULL REFERENCES hcos.training_programs(id),
  enrollment_id UUID NOT NULL REFERENCES hcos.training_enrollments(id),
  metric_name VARCHAR(255), -- 'deal_win_rate', 'efficiency_gain', 'error_reduction', etc.
  baseline_value DECIMAL(18,4),
  current_value DECIMAL(18,4),
  improvement_pct DECIMAL(10,4),
  revenue_impact DECIMAL(18,2), -- Dollar value of improvement
  get_ly_share_pct DECIMAL(5,2) DEFAULT 20, -- Get-ly takes this % of improvement
  get_ly_revenue DECIMAL(18,2), -- Calculated revenue for Get-ly
  attribution_confidence INT DEFAULT 0, -- 0-100, how sure this was training
  tracked_days INT DEFAULT 0,
  measurement_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, training_program_id)
);

-- ============================================================================
-- PHASE 3: Industry Benchmarks & Competitive Positioning
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2),
  role_title VARCHAR(255),
  skill_name VARCHAR(255),
  avg_proficiency_level DECIMAL(5,2),
  top_10_pct_proficiency DECIMAL(5,2),
  revenue_per_person DECIMAL(18,2),
  avg_training_hours_annual INT,
  avg_cert_renewals INT,
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(industry_code, country_code, role_title, skill_name)
);

CREATE TABLE IF NOT EXISTS hcos.capability_benchmarks (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  benchmark_id UUID NOT NULL REFERENCES hcos.industry_benchmarks(id),
  your_avg_proficiency DECIMAL(5,2),
  your_top_10_pct_proficiency DECIMAL(5,2),
  your_revenue_per_person DECIMAL(18,2),
  gap_proficiency DECIMAL(5,2),
  gap_revenue DECIMAL(18,2), -- How much you're leaving on table
  gap_training_hours DECIMAL(10,2), -- Hours to close gap
  recommended_training_id UUID REFERENCES hcos.training_programs(id),
  priority_score INT, -- 0-100, should you close this gap?
  roi_to_close_gap DECIMAL(10,2), -- Revenue multiplier
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(tenant_id, benchmark_id)
);

-- ============================================================================
-- PHASE 4: Autonomous Orchestration & God Mode
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.capability_demand (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  skill_name VARCHAR(255),
  current_demand INT DEFAULT 0, -- How many people need this now
  predicted_demand_30d INT DEFAULT 0, -- Forecast
  predicted_demand_90d INT DEFAULT 0,
  predicted_demand_180d INT DEFAULT 0,
  supply_available INT DEFAULT 0, -- How many trained people we have
  supply_shortage INT DEFAULT 0, -- Demand - Supply
  shortage_severity VARCHAR(50), -- 'critical', 'high', 'medium', 'low'
  revenue_at_risk DECIMAL(18,2) DEFAULT 0, -- $$ lost if not addressed
  suggested_training_plan_id UUID REFERENCES hcos.training_programs(id),
  predicted_at TIMESTAMPTZ DEFAULT now(),
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, shortage_severity)
);

CREATE TABLE IF NOT EXISTS hcos.godmode_orchestration_plans (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  plan_name VARCHAR(255),
  plan_period VARCHAR(50), -- 'monthly', 'quarterly', 'annual'
  plan_month INT,
  plan_year INT,
  status VARCHAR(50) DEFAULT 'draft', -- draft, proposed, approved, executing, completed
  strategy_rationale TEXT, -- Why this plan maximizes org value
  total_training_budget DECIMAL(18,2),
  expected_total_roi DECIMAL(18,2),
  expected_total_revenue_lift DECIMAL(18,2),
  get_ly_revenue_share DECIMAL(18,2),
  generated_by_ai BOOLEAN DEFAULT true,
  generated_at TIMESTAMPTZ,
  approved_by UUID REFERENCES public.people(id),
  approved_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, status)
);

CREATE TABLE IF NOT EXISTS hcos.godmode_plan_items (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  plan_id UUID NOT NULL REFERENCES hcos.godmode_orchestration_plans(id),
  training_program_id UUID NOT NULL REFERENCES hcos.training_programs(id),
  priority INT, -- 1-100, execution order
  num_enrollees INT,
  total_cost DECIMAL(18,2),
  expected_roi DECIMAL(10,2),
  expected_revenue_lift DECIMAL(18,2),
  get_ly_revenue_share DECIMAL(18,2),
  status VARCHAR(50) DEFAULT 'pending',
  executed_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (plan_id, status)
);

-- ============================================================================
-- PHASE 5: Instructor Marketplace & Network Effects
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.instructor_profiles (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  person_id UUID NOT NULL REFERENCES public.people(id),
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  skills_teaching TEXT[], -- Array of skills they teach
  proficiency_average DECIMAL(5,2),
  students_trained_count INT DEFAULT 0,
  total_revenue_generated DECIMAL(18,2) DEFAULT 0,
  rating_average DECIMAL(3,1) DEFAULT 0, -- 1-5 stars
  revenue_this_month DECIMAL(18,2) DEFAULT 0,
  revenue_this_quarter DECIMAL(18,2) DEFAULT 0,
  revenue_this_year DECIMAL(18,2) DEFAULT 0,
  get_ly_takes_pct DECIMAL(5,2) DEFAULT 20, -- Get-ly commission
  next_payment_date TIMESTAMPTZ,
  total_earned_to_payment DECIMAL(18,2) DEFAULT 0,
  verified_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(tenant_id, person_id, domain_id)
);

CREATE TABLE IF NOT EXISTS hcos.instructor_classes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  instructor_id UUID NOT NULL REFERENCES hcos.instructor_profiles(id),
  class_name VARCHAR(255) NOT NULL,
  skill_name VARCHAR(255),
  description TEXT,
  capacity INT DEFAULT 20,
  enrolled_count INT DEFAULT 0,
  scheduled_date TIMESTAMPTZ,
  duration_hours DECIMAL(8,2),
  price_per_student DECIMAL(10,2),
  total_revenue DECIMAL(18,2) DEFAULT 0,
  get_ly_revenue DECIMAL(18,2) DEFAULT 0, -- Get-ly's cut
  status VARCHAR(50) DEFAULT 'scheduled', -- scheduled, in_progress, completed, cancelled
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (instructor_id, status)
);

CREATE TABLE IF NOT EXISTS hcos.instructor_ratings (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  instructor_id UUID NOT NULL REFERENCES hcos.instructor_profiles(id),
  student_id UUID NOT NULL REFERENCES public.people(id),
  class_id UUID NOT NULL REFERENCES hcos.instructor_classes(id),
  rating INT CHECK (rating BETWEEN 1 AND 5),
  feedback TEXT,
  would_recommend BOOLEAN,
  skill_improvement INT, -- 0-100
  created_at TIMESTAMPTZ DEFAULT now()
);

-- ============================================================================
-- PHASE 5B: Skills Futures Market & Insurance
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.skills_futures_contracts (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  industry_code VARCHAR(10),
  country_code VARCHAR(2),
  skill_name VARCHAR(255),
  contract_type VARCHAR(50), -- 'forward_supply', 'forward_demand', 'insurance'
  current_price DECIMAL(10,4), -- Price per capability token
  supply_available INT,
  demand_volume INT,
  supply_region VARCHAR(100), -- Where supply comes from
  demand_region VARCHAR(100), -- Where demand is
  starts_at TIMESTAMPTZ,
  expires_at TIMESTAMPTZ,
  status VARCHAR(50) DEFAULT 'active',
  total_notional_value DECIMAL(18,2),
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (industry_code, skill_name)
);

CREATE TABLE IF NOT EXISTS hcos.capability_insurance (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  domain_id UUID NOT NULL REFERENCES hcos.capability_domains(id),
  insurance_type VARCHAR(50), -- 'talent_flight', 'skill_shortage', 'compliance_breach'
  coverage_description TEXT,
  insured_people_count INT,
  monthly_premium DECIMAL(10,2),
  annual_premium DECIMAL(18,2),
  coverage_limit DECIMAL(18,2), -- Max payout
  replacement_guarantee INT DEFAULT 90, -- Days to replace
  status VARCHAR(50) DEFAULT 'active',
  claimed_amount DECIMAL(18,2) DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(tenant_id, domain_id, insurance_type)
);

CREATE TABLE IF NOT EXISTS hcos.insurance_claims (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  insurance_id UUID NOT NULL REFERENCES hcos.capability_insurance(id),
  claim_type VARCHAR(50), -- 'talent_loss', 'skill_gap', 'compliance_violation'
  claim_amount DECIMAL(18,2),
  claim_description TEXT,
  status VARCHAR(50) DEFAULT 'pending', -- pending, approved, paid, denied
  approved_by UUID REFERENCES public.people(id),
  approved_at TIMESTAMPTZ,
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (insurance_id, status)
);

-- ============================================================================
-- Supporting Tables for Integration
-- ============================================================================

CREATE TABLE IF NOT EXISTS hcos.capability_demand_signals (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES public.companies(id),
  signal_source VARCHAR(100), -- 'supply_chain', 'payroll', 'hr', 'sales', 'tax_os'
  signal_type VARCHAR(255), -- 'shortage', 'inefficiency', 'compliance_risk', 'revenue_opportunity'
  skill_gap VARCHAR(255),
  severity_score INT DEFAULT 0, -- 0-100
  revenue_impact DECIMAL(18,2) DEFAULT 0,
  recommended_training_id UUID REFERENCES hcos.training_programs(id),
  signal_data JSONB,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  INDEX (tenant_id, signal_source)
);

-- ============================================================================
-- RLS Policies
-- ============================================================================

ALTER TABLE hcos.capability_domains ENABLE ROW LEVEL SECURITY;
ALTER TABLE hcos.capability_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE hcos.organizational_equity ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can see their tenant's capability domains"
  ON hcos.capability_domains FOR SELECT
  USING (tenant_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.uid()));

-- ============================================================================
-- Indexes for Performance
-- ============================================================================

CREATE INDEX idx_hcos_capability_tokens_tenant_proficiency ON hcos.capability_tokens(tenant_id, proficiency_level);
CREATE INDEX idx_hcos_capability_tokens_owner ON hcos.capability_tokens(owner_person_id);
CREATE INDEX idx_hcos_training_enrollments_completion ON hcos.training_enrollments(tenant_id, completion_date);
CREATE INDEX idx_hcos_roi_tracking_program ON hcos.roi_tracking(training_program_id);
CREATE INDEX idx_hcos_capability_demand_shortage ON hcos.capability_demand(tenant_id, shortage_severity);
CREATE INDEX idx_hcos_instructor_classes_scheduled ON hcos.instructor_classes(instructor_id, scheduled_date);

-- Success message
DO $$
BEGIN
  RAISE NOTICE 'HCOS 2800: Foundation schema created successfully. Ready for 5-phase parallel build.';
END $$;
