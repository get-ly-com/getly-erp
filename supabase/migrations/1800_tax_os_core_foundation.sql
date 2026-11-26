-- TAX OS GODMODE - CORE FOUNDATION (Pillar 1 & 2)
-- Autonomous Tax Strategy Engine + Tax Intelligence Network
-- 189 countries × 1,350 industries × real-time optimization

CREATE SCHEMA tax_os;

-- ============================================================================
-- PILLAR 1: AUTONOMOUS STRATEGY ENGINE - Core Tables
-- ============================================================================

-- Tax structures (entity types, jurisdictions, compliance rules)
CREATE TABLE tax_os.tax_structures (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT,
  jurisdiction TEXT NOT NULL, -- e.g., "US-CA", "AE-DXB", "GB-ENG"
  structure_type TEXT NOT NULL, -- "sole_proprietor", "llc", "corp", "partnership", "jv", "pte_ltd", "gmbh"
  entity_layer TEXT, -- "holding", "operating", "ip", "trading", "service"
  compliance_tier TEXT, -- "simple", "standard", "complex", "enterprise"

  -- Tax attributes
  corporate_tax_rate NUMERIC(5,2), -- e.g., 21.00
  vat_rate NUMERIC(5,2),
  withholding_rate NUMERIC(5,2),
  min_capital_requirement NUMERIC(15,2),
  filing_frequency TEXT, -- "monthly", "quarterly", "annual"

  -- Risk & compliance
  audit_frequency_months INTEGER,
  audit_risk_score NUMERIC(3,2), -- 0.00-1.00
  compliance_complexity INTEGER, -- 1-10

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Industry-specific tax rules (1,350 industries × tax structures)
CREATE TABLE tax_os.industry_tax_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  industry_code TEXT NOT NULL, -- e.g., "ind_001_accounting"
  jurisdiction TEXT NOT NULL,
  structure_id UUID REFERENCES tax_os.tax_structures(id),

  -- Deductibility rules
  deductible_expenses JSONB, -- {"salary": true, "rent": true, "research": false, ...}
  non_deductible_expenses JSONB,

  -- Income classification
  ordinary_income_rate NUMERIC(5,2),
  capital_gains_rate NUMERIC(5,2),
  dividend_rate NUMERIC(5,2),
  royalty_rate NUMERIC(5,2),

  -- Thresholds & triggers
  turnover_threshold NUMERIC(15,2),
  employee_threshold INTEGER,
  transfer_pricing_trigger BOOLEAN,
  permanent_establishment_risk BOOLEAN,

  -- Filing requirements
  required_filings TEXT[], -- ["corporate_return", "vat_return", "payroll_tax", ...]
  audit_exposure_areas TEXT[], -- High-risk areas

  verified BOOLEAN DEFAULT false,
  verification_source TEXT, -- "direct_research", "tax_authority", "practitioner", "industry_body"
  verification_date DATE,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Autonomous strategy recommendations (AI engine output)
CREATE TABLE tax_os.strategy_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Recommendation metadata
  strategy_type TEXT NOT NULL, -- "structure_change", "entity_routing", "timing_shift", "cost_routing", "transfer_pricing"
  priority INTEGER, -- 1-10 (10 = highest savings)

  -- Financial impact
  estimated_annual_savings NUMERIC(15,2),
  implementation_cost NUMERIC(15,2),
  payback_months INTEGER,
  roi_percent NUMERIC(5,2),

  -- Compliance & risk
  compliance_risk_score NUMERIC(3,2), -- 0.00-1.00 (1.00 = high risk)
  audit_probability_percent NUMERIC(5,2),
  legal_precedent_exists BOOLEAN,
  precedent_links TEXT[],

  -- Recommendation details
  current_state JSONB,
  recommended_state JSONB,
  implementation_steps TEXT[],

  -- Status tracking
  status TEXT DEFAULT 'proposed', -- "proposed", "accepted", "in_progress", "executed", "rejected", "expired"
  accepted_at TIMESTAMP,
  executed_at TIMESTAMP,
  expected_roi_vs_actual NUMERIC(5,2), -- After execution

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Strategy execution log (audit trail)
CREATE TABLE tax_os.strategy_execution_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  recommendation_id UUID REFERENCES tax_os.strategy_recommendations(id),

  action_type TEXT NOT NULL, -- "structure_created", "entity_registered", "document_filed", "transfer_executed"
  entity_id UUID,
  implementation_step TEXT,

  -- Execution details
  scheduled_date DATE,
  executed_date DATE,
  executed_by TEXT, -- "autonomous", "user", "advisor"

  -- Outcome
  actual_savings NUMERIC(15,2),
  issues JSONB, -- Any problems during execution

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- PILLAR 2: TAX INTELLIGENCE NETWORK - Pattern & Benchmark Engine
-- ============================================================================

-- Industry benchmarks (anonymized pattern data: "92% of your trade use structure X")
CREATE TABLE tax_os.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,

  -- Company profile
  company_size_range TEXT, -- "0-10", "10-50", "50-250", "250+"
  revenue_range TEXT, -- "0-1M", "1M-10M", "10M-100M", "100M+"

  -- Tax metrics
  median_effective_tax_rate NUMERIC(5,2),
  median_vat_rate NUMERIC(5,2),
  median_payroll_tax_percent NUMERIC(5,2),

  -- Structure prevalence
  structure_prevalence JSONB, -- {"llc": 0.45, "corp": 0.35, "partnership": 0.20}
  top_3_structures TEXT[],

  -- Deduction patterns
  avg_expense_ratio NUMERIC(5,2),
  common_deductions TEXT[],

  -- Optimization patterns
  common_optimizations TEXT[],
  avg_tax_savings_percent NUMERIC(5,2),
  top_performers_tax_rate NUMERIC(5,2),

  sample_size INTEGER, -- How many companies in this benchmark
  confidence_score NUMERIC(3,2), -- 0.00-1.00

  updated_at TIMESTAMP DEFAULT now()
);

-- Audit risk profiles (compliance hotspots per industry/jurisdiction)
CREATE TABLE tax_os.audit_risk_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,

  -- Audit frequency
  avg_audit_frequency_months INTEGER,
  audit_probability_percent NUMERIC(5,2),
  audit_severity TEXT, -- "minimal", "moderate", "severe"

  -- Common audit areas
  high_risk_areas TEXT[], -- ["transfer_pricing", "expense_timing", "deduction_classification"]
  audit_rate_by_area JSONB, -- {"transfer_pricing": 0.65, "deduction": 0.45}

  -- Common findings
  most_common_findings TEXT[],
  avg_adjustment_amount NUMERIC(15,2),
  penalties_average_percent NUMERIC(5,2),

  -- Compliance success factors
  low_audit_risk_factors TEXT[],
  high_audit_risk_factors TEXT[],

  updated_at TIMESTAMP DEFAULT now()
);

-- Company tax profiles (continuous learning)
CREATE TABLE tax_os.company_tax_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Current state
  current_structure_id UUID REFERENCES tax_os.tax_structures(id),
  current_effective_tax_rate NUMERIC(5,2),
  industry_code TEXT,
  jurisdiction_primary TEXT,
  jurisdictions_active TEXT[],

  -- Benchmarking
  benchmark_comparison JSONB, -- {"vs_industry_median": -0.05, "vs_top_10_percent": 0.08}
  peer_percentile INTEGER, -- Where they fall (0-100)

  -- Risk profile
  audit_risk_score NUMERIC(3,2),
  compliance_gaps TEXT[],

  -- Optimization opportunities
  identified_savings NUMERIC(15,2),
  optimization_tier TEXT, -- "basic", "intermediate", "advanced"

  updated_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES & CONSTRAINTS
-- ============================================================================

CREATE INDEX idx_tax_structures_tenant_jurisdiction ON tax_os.tax_structures(tenant_id, jurisdiction);
CREATE INDEX idx_industry_rules_industry_jurisdiction ON tax_os.industry_tax_rules(industry_code, jurisdiction);
CREATE INDEX idx_strategy_recommendations_status ON tax_os.strategy_recommendations(tenant_id, status);
CREATE INDEX idx_benchmarks_industry_jurisdiction ON tax_os.industry_benchmarks(industry_code, jurisdiction);
CREATE INDEX idx_audit_risk_industry ON tax_os.audit_risk_profiles(industry_code, jurisdiction);
CREATE INDEX idx_company_tax_profiles_tenant ON tax_os.company_tax_profiles(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.tax_structures ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.industry_tax_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.strategy_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.strategy_execution_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.industry_benchmarks ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.audit_risk_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.company_tax_profiles ENABLE ROW LEVEL SECURITY;

-- RLS Policies (simplistic for now - will be tightened)
CREATE POLICY tax_structures_tenant_isolation ON tax_os.tax_structures
  FOR ALL USING (tenant_id = auth.uid());

CREATE POLICY strategy_recommendations_tenant_isolation ON tax_os.strategy_recommendations
  FOR ALL USING (tenant_id = auth.uid());

CREATE POLICY company_profiles_tenant_isolation ON tax_os.company_tax_profiles
  FOR ALL USING (tenant_id = auth.uid());

COMMENT ON SCHEMA tax_os IS 'Tax OS Godmode - Autonomous tax strategy engine for 189 countries × 1,350 industries';
