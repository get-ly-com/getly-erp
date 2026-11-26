-- Migration: Layer 1 - DNA Discovery Engine
-- Creates comprehensive industry-country DNA library with performance profiles
-- Start date: 2026-11-26
-- Provides foundation for autonomous hiring across 1,350 industries x 189 countries

CREATE TABLE IF NOT EXISTS public.industry_dna_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  industry_code VARCHAR(50) NOT NULL,
  industry_name VARCHAR(255) NOT NULL,
  country_code VARCHAR(3) NOT NULL,
  country_name VARCHAR(100) NOT NULL,

  -- Performance Metrics
  revenue_p1_annual NUMERIC(15,2),
  revenue_p50_annual NUMERIC(15,2),
  revenue_p99_annual NUMERIC(15,2),
  margin_p50_pct NUMERIC(5,2),
  growth_rate_annual NUMERIC(5,2),
  customer_acquisition_cost NUMERIC(10,2),
  lifetime_value NUMERIC(10,2),

  -- Data provenance
  sample_size INT,
  last_updated_at TIMESTAMP DEFAULT NOW(),
  data_confidence_score NUMERIC(3,2),

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(tenant_id, industry_code, country_code)
);

CREATE TABLE IF NOT EXISTS public.industry_dna_team_structures (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Role Definition
  role_name VARCHAR(100) NOT NULL,
  role_tier INT, -- 1=Founder, 2=Core, 3=Support, 4=Specialist
  role_criticality INT, -- 1-10, how critical to success

  -- Ideal Candidate Profile
  required_skills JSONB, -- { "primary": ["X", "Y"], "secondary": ["A", "B"] }
  min_years_experience INT,
  preferred_education JSONB, -- { "degree": "MBA", "field": "Business" }

  -- Compensation
  base_salary_min NUMERIC(10,2),
  base_salary_max NUMERIC(10,2),
  total_comp_min NUMERIC(10,2),
  total_comp_max NUMERIC(10,2),

  -- Hiring Timing
  hire_week INT, -- 1=First week, 2=Second week, etc.
  time_to_productivity_days INT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.industry_dna_revenue_drivers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Revenue Lever
  lever_name VARCHAR(100) NOT NULL,
  lever_category VARCHAR(50), -- 'margin_optimization', 'growth', 'efficiency', etc.

  -- Impact Metrics
  revenue_impact_annual NUMERIC(15,2),
  revenue_impact_pct NUMERIC(5,2),
  owner_role VARCHAR(100), -- Which role owns this lever

  -- Execution
  execution_days INT,
  prerequisites TEXT,
  success_metrics JSONB,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.industry_dna_playbooks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Playbook Structure
  phase_name VARCHAR(100), -- '90-day', 'month-1', etc.
  phase_sequence INT,

  -- Playbook Steps
  steps JSONB NOT NULL, -- { "week": 1, "action": "", "owner": "", "kpis": [] }

  -- Tracking
  estimated_hours INT,
  success_rate_pct NUMERIC(5,2),

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.industry_dna_compliance_gates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Regulatory Requirements
  gate_name VARCHAR(150) NOT NULL,
  gate_category VARCHAR(50), -- 'legal', 'labor', 'financial', etc.
  country_specific BOOLEAN,

  -- Details
  description TEXT,
  url_reference VARCHAR(255),
  timeline_days INT,
  penalty_description TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.industry_dna_tech_stack (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Tech Requirements
  category VARCHAR(100), -- 'erp', 'crm', 'payment', etc.
  tool_name VARCHAR(100),
  integration_type VARCHAR(50), -- 'native', 'api', 'manual'

  -- Adoption
  adoption_rate_pct NUMERIC(5,2),
  setup_days INT,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.industry_dna_pricing_models (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Pricing Strategy
  model_type VARCHAR(50), -- 'value-based', 'hourly', 'subscription', 'unit-based'
  unit_or_metric VARCHAR(100), -- 'per-hour', 'per-project', 'per-user'

  -- Price Points
  min_price NUMERIC(10,2),
  avg_price NUMERIC(10,2),
  max_price NUMERIC(10,2),

  -- Margin Impact
  avg_margin_pct NUMERIC(5,2),
  revenue_per_unit NUMERIC(10,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- Indexes for fast queries
CREATE INDEX idx_industry_dna_profiles_lookup ON public.industry_dna_profiles(tenant_id, industry_code, country_code);
CREATE INDEX idx_industry_dna_team_lookup ON public.industry_dna_team_structures(dna_profile_id, role_tier);
CREATE INDEX idx_industry_dna_revenue_lookup ON public.industry_dna_revenue_drivers(dna_profile_id, role_varchar);
CREATE INDEX idx_industry_dna_playbook_phase ON public.industry_dna_playbooks(dna_profile_id, phase_sequence);

-- Enable RLS
ALTER TABLE public.industry_dna_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_team_structures ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_revenue_drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_playbooks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_compliance_gates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_tech_stack ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.industry_dna_pricing_models ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users see own DNA profiles" ON public.industry_dna_profiles
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own DNA team" ON public.industry_dna_team_structures
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own revenue drivers" ON public.industry_dna_revenue_drivers
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own playbooks" ON public.industry_dna_playbooks
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own compliance gates" ON public.industry_dna_compliance_gates
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own tech stack" ON public.industry_dna_tech_stack
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own pricing models" ON public.industry_dna_pricing_models
  FOR SELECT USING (
    dna_profile_id IN (
      SELECT id FROM public.industry_dna_profiles WHERE tenant_id = auth.uid()
    )
  );
