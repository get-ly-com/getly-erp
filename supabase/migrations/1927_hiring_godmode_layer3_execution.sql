-- Migration: Layer 3 - Autonomous Execution & Decision Making
-- Creates business execution tracking, decisions, recommendations, and performance monitoring
-- Connections: 1926 dna_matches, 1925 industry_dna_profiles

CREATE TABLE IF NOT EXISTS public.business_dna_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  dna_match_id UUID NOT NULL REFERENCES public.dna_matches(id) ON DELETE CASCADE,

  -- Business Setup
  business_name VARCHAR(255),
  business_id UUID, -- Link to actual business in ERP

  -- Execution Timeline
  launch_date DATE,
  current_phase VARCHAR(50), -- '30-day', '60-day', '90-day', 'operation'

  -- Team Status
  team_hired BOOLEAN DEFAULT FALSE,
  team_size INT,

  -- Financial Status
  initial_capital_deployed NUMERIC(15,2),
  current_burn_rate NUMERIC(15,2),
  runway_months INT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_execution_playbook_progress (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Playbook Step
  phase_name VARCHAR(100),
  week_number INT,

  -- Step Details
  action_name VARCHAR(255),
  owner_role VARCHAR(100),

  -- Execution Status
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'blocked', 'skipped'
  start_date TIMESTAMP,
  completion_date TIMESTAMP,

  -- Outcomes
  success BOOLEAN,
  output_notes TEXT,
  kpis_achieved JSONB, -- { "kpi_name": value }

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_execution_weekly_audits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Audit Info
  audit_week INT,
  audit_date TIMESTAMP DEFAULT NOW(),

  -- Performance vs DNA
  revenue_actual NUMERIC(15,2),
  revenue_forecast NUMERIC(15,2),
  revenue_variance_pct NUMERIC(5,2),

  margin_actual NUMERIC(5,2),
  margin_forecast NUMERIC(5,2),

  -- Key Metrics
  metrics JSONB, -- { "customer_count": INT, "avg_order": NUMERIC, "churn": NUMERIC }

  -- vs Top 1%
  rank_vs_peers VARCHAR(50), -- 'top_10%', 'top_25%', 'median', 'bottom_25%'
  performance_gap_pct NUMERIC(5,2),

  -- Recommendations
  recommendations JSONB, -- [{ "lever": "", "impact": NUMERIC, "priority": INT }]

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.autonomous_decisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Decision Context
  decision_category VARCHAR(50), -- 'pricing', 'hiring', 'product', 'market', 'strategy'
  decision_type VARCHAR(100),

  -- The Decision
  recommended_action VARCHAR(500),
  reasoning JSONB, -- { "data_points": [], "industry_precedent": "", "financial_impact": NUMERIC }

  -- Execution
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'approved', 'executing', 'completed', 'rejected'
  owner_role VARCHAR(100),

  -- Impact
  expected_impact_12m NUMERIC(15,2),
  actual_impact NUMERIC(15,2),

  -- Tracking
  created_at TIMESTAMP DEFAULT NOW(),
  decision_made_at TIMESTAMP,
  implementation_date TIMESTAMP
);

CREATE TABLE IF NOT EXISTS public.dna_pricing_optimizations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Current State
  current_price NUMERIC(10,2),
  current_volume INT,
  current_revenue NUMERIC(15,2),
  current_margin_pct NUMERIC(5,2),

  -- Recommended
  recommended_price NUMERIC(10,2),
  recommended_volume INT,
  recommended_revenue NUMERIC(15,2),
  recommended_margin_pct NUMERIC(5,2),

  -- Analysis
  analysis JSONB, -- { "elasticity": NUMERIC, "competitor_prices": [], "customer_perception": "" }

  -- Status
  status VARCHAR(50) DEFAULT 'recommended', -- 'recommended', 'tested', 'implemented'
  implementation_date TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_supply_chain_optimizations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Current State
  current_suppliers INT,
  current_lead_time_days INT,
  current_cogs_pct NUMERIC(5,2),

  -- Recommended
  recommended_suppliers INT,
  recommended_lead_time_days INT,
  recommended_cogs_pct NUMERIC(5,2),
  cogs_reduction_amount NUMERIC(15,2),

  -- Supplier Network
  recommended_suppliers_list JSONB, -- [{ "name": "", "region": "", "reliability": NUMERIC }]

  -- Status
  status VARCHAR(50) DEFAULT 'recommended',
  implementation_date TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_team_performance_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,
  employee_id UUID, -- Link to actual employee in HR module

  -- Role Info
  role_name VARCHAR(100),
  hire_date TIMESTAMP,

  -- Performance vs DNA Expected
  performance_score NUMERIC(3,2), -- vs top 1% performer in this role
  productivity_index NUMERIC(5,2),

  -- Key Metrics
  revenue_generated NUMERIC(15,2),
  cost_per_hire NUMERIC(10,2),
  roi_12m NUMERIC(5,2),

  -- Churn Risk
  churn_risk_score NUMERIC(3,2),
  churn_probability_12m NUMERIC(3,2),

  -- Recommendations
  recommendations JSONB, -- [{ "type": "coaching", "detail": "" }]

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_expansion_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Opportunity Type
  expansion_type VARCHAR(50), -- 'adjacent_country', 'adjacent_industry', 'scale', 'product_line'

  -- Opportunity Details
  target_market VARCHAR(255),
  target_industry_code VARCHAR(50),
  target_country_code VARCHAR(3),

  -- Potential
  revenue_potential_12m NUMERIC(15,2),
  success_probability NUMERIC(3,2),
  required_capital NUMERIC(15,2),

  -- Team Requirement
  additional_team_required JSONB, -- [{ "role": "", "count": INT }]

  -- Status
  status VARCHAR(50) DEFAULT 'identified', -- 'identified', 'researched', 'pilot', 'launched'

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_compliance_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  execution_id UUID NOT NULL REFERENCES public.business_dna_executions(id) ON DELETE CASCADE,

  -- Compliance Gate
  gate_name VARCHAR(150),
  gate_category VARCHAR(50),

  -- Status
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'failed'

  -- Tracking
  due_date DATE,
  completion_date DATE,
  penalty_risk VARCHAR(255),

  -- Evidence
  evidence_url VARCHAR(255),
  verification_notes TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_executions_lookup ON public.business_dna_executions(dna_match_id, current_phase);
CREATE INDEX idx_playbook_progress_lookup ON public.dna_execution_playbook_progress(execution_id, phase_name);
CREATE INDEX idx_weekly_audits_lookup ON public.dna_execution_weekly_audits(execution_id, audit_week);
CREATE INDEX idx_decisions_lookup ON public.autonomous_decisions(execution_id, status);
CREATE INDEX idx_pricing_lookup ON public.dna_pricing_optimizations(execution_id, status);
CREATE INDEX idx_supply_chain_lookup ON public.dna_supply_chain_optimizations(execution_id, status);
CREATE INDEX idx_team_performance_lookup ON public.dna_team_performance_tracking(execution_id, churn_risk_score);
CREATE INDEX idx_expansion_opportunities_lookup ON public.dna_expansion_opportunities(execution_id, status);
CREATE INDEX idx_compliance_tracking_lookup ON public.dna_compliance_tracking(execution_id, status);

-- Enable RLS
ALTER TABLE public.business_dna_executions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_execution_playbook_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_execution_weekly_audits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.autonomous_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_pricing_optimizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_supply_chain_optimizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_team_performance_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_expansion_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_compliance_tracking ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users see own executions" ON public.business_dna_executions
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own playbook progress" ON public.dna_execution_playbook_progress
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own audits" ON public.dna_execution_weekly_audits
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own decisions" ON public.autonomous_decisions
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own pricing opts" ON public.dna_pricing_optimizations
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own supply chain" ON public.dna_supply_chain_optimizations
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own team performance" ON public.dna_team_performance_tracking
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own expansion opps" ON public.dna_expansion_opportunities
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own compliance" ON public.dna_compliance_tracking
  FOR SELECT USING (
    execution_id IN (
      SELECT id FROM public.business_dna_executions WHERE tenant_id = auth.uid()
    )
  );
