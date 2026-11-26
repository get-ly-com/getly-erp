-- Autonomous Project Execution (APE) Core Engine
-- Migrations 1611-1620: Complete godmode projects module with all 4 phases
-- Phase 1: APE Decision Engine | Phase 2: Industry DNA | Phase 3: Benchmarking Network | Phase 4: Outcome Pricing
-- Applied: 2026-11-26

-- ============================================================================
-- PHASE 1: APE CORE ENGINE - Decision Automation & Real-time Risk Management
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS projects;
GRANT USAGE ON SCHEMA projects TO authenticated;

-- Main projects table with autopilot configuration
CREATE TABLE IF NOT EXISTS projects.projects (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  industry_id INTEGER REFERENCES public.industries(id) ON DELETE SET NULL,
  country_id INTEGER REFERENCES public.countries(id) ON DELETE SET NULL,

  -- Project fundamentals
  status TEXT NOT NULL CHECK (status IN ('draft', 'active', 'paused', 'completed', 'cancelled')) DEFAULT 'draft',
  priority TEXT CHECK (priority IN ('low', 'medium', 'high', 'critical')) DEFAULT 'medium',

  -- Budget & Timeline
  budget_amount NUMERIC(14, 2) NOT NULL,
  budget_currency TEXT DEFAULT 'USD',
  budget_spent NUMERIC(14, 2) DEFAULT 0,
  budget_remaining NUMERIC(14, 2),

  start_date DATE,
  target_completion_date DATE,
  actual_completion_date DATE,

  -- Scope & Deliverables
  scope_items JSONB, -- { "deliverables": [...], "exclusions": [...] }
  estimated_hours NUMERIC(10, 2),
  actual_hours NUMERIC(10, 2),

  -- Autopilot Configuration
  ape_enabled BOOLEAN DEFAULT FALSE,
  ape_confidence_threshold NUMERIC(3, 2) DEFAULT 0.92, -- 0-1 scale: auto-execute if above
  ape_auto_hire BOOLEAN DEFAULT FALSE,
  ape_auto_procure BOOLEAN DEFAULT FALSE,
  ape_auto_adjust_scope BOOLEAN DEFAULT FALSE,

  -- AI-Generated Risk Assessment
  risk_score NUMERIC(3, 2), -- 0-1: overall project risk
  risk_assessment JSONB, -- { "budget_risk": 0.8, "timeline_risk": 0.6, "quality_risk": 0.3, "factors": [...] }
  last_risk_updated TIMESTAMP,

  -- Metadata
  created_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),

  CONSTRAINT valid_budget CHECK (budget_amount > 0),
  CONSTRAINT valid_dates CHECK (start_date IS NULL OR target_completion_date IS NULL OR start_date <= target_completion_date),
  UNIQUE(tenant_id, name)
);

CREATE INDEX idx_projects_tenant_status ON projects.projects(tenant_id, status);
CREATE INDEX idx_projects_industry_country ON projects.projects(industry_id, country_id);
CREATE INDEX idx_projects_ape_enabled ON projects.projects(tenant_id, ape_enabled) WHERE ape_enabled = TRUE;

-- APE Decision Log: Every AI decision is logged with reasoning & outcome
CREATE TABLE IF NOT EXISTS projects.ape_decisions (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Decision metadata
  decision_type TEXT NOT NULL CHECK (decision_type IN (
    'schedule_task', 'hire_contractor', 'procure_item', 'adjust_scope',
    'reallocate_budget', 'extend_timeline', 'escalate_risk', 'cut_feature',
    'negotiate_supplier', 'shift_priority', 'resource_rebalance', 'quality_check'
  )),

  -- AI recommendation
  ai_recommendation JSONB NOT NULL, -- { "action": "...", "reasoning": "...", "impact": {...} }
  confidence_score NUMERIC(3, 2) NOT NULL, -- 0-1

  -- Human approval flow
  human_approval BOOLEAN,
  human_approval_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  human_approval_note TEXT,
  approved_at TIMESTAMP,

  -- Auto-approval config
  auto_approved BOOLEAN DEFAULT FALSE,
  auto_approval_reason TEXT,

  -- Execution
  executed BOOLEAN DEFAULT FALSE,
  executed_at TIMESTAMP,
  execution_result JSONB, -- actual outcome vs. predicted

  -- Tracking
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),

  CONSTRAINT decision_must_be_approved CHECK (
    (human_approval = TRUE AND approved_at IS NOT NULL) OR
    (auto_approved = TRUE AND auto_approval_reason IS NOT NULL) OR
    (human_approval IS NULL AND auto_approved IS NULL)
  )
);

CREATE INDEX idx_ape_decisions_project_pending ON projects.ape_decisions(project_id, executed) WHERE executed = FALSE;
CREATE INDEX idx_ape_decisions_tenant_created ON projects.ape_decisions(tenant_id, created_at DESC);
CREATE INDEX idx_ape_decisions_confidence ON projects.ape_decisions(confidence_score DESC);

-- Real-time project metrics for APE engine
CREATE TABLE IF NOT EXISTS projects.project_metrics (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Time tracking
  metric_date DATE NOT NULL,
  hours_logged NUMERIC(10, 2),
  hours_estimate_variance NUMERIC(10, 2),

  -- Budget tracking
  amount_spent NUMERIC(14, 2),
  amount_estimate_variance NUMERIC(14, 2),
  burn_rate NUMERIC(10, 4), -- spend per day

  -- Quality metrics
  defects_found INTEGER DEFAULT 0,
  defects_resolved INTEGER DEFAULT 0,

  -- Team metrics
  team_capacity NUMERIC(5, 2), -- % utilization
  team_morale INTEGER CHECK (team_morale BETWEEN 1 AND 10), -- 1-10 scale

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, project_id, metric_date)
);

CREATE INDEX idx_project_metrics_project_date ON projects.project_metrics(project_id, metric_date DESC);

-- Task/Subtask management with AI assignment
CREATE TABLE IF NOT EXISTS projects.tasks (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  parent_task_id BIGINT REFERENCES projects.tasks(id) ON DELETE CASCADE,

  title TEXT NOT NULL,
  description TEXT,
  status TEXT NOT NULL CHECK (status IN ('todo', 'in_progress', 'blocked', 'completed', 'cancelled')) DEFAULT 'todo',

  -- AI assignment
  assigned_to_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ai_suggested_assignee_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ai_assignment_confidence NUMERIC(3, 2),

  -- Estimates
  estimated_hours NUMERIC(10, 2),
  actual_hours NUMERIC(10, 2),

  start_date DATE,
  due_date DATE,

  -- Tracking
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_tasks_project_status ON projects.tasks(project_id, status);
CREATE INDEX idx_tasks_assigned_user ON projects.tasks(assigned_to_user_id, status);

-- ============================================================================
-- PHASE 2: INDUSTRY DNA - Trade-Specific Intelligence & Benchmarking
-- ============================================================================

-- Industry DNA: What works in each trade/country combination
CREATE TABLE IF NOT EXISTS projects.industry_dna (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  industry_id INTEGER NOT NULL REFERENCES public.industries(id) ON DELETE CASCADE,
  country_id INTEGER NOT NULL REFERENCES public.countries(id) ON DELETE CASCADE,

  -- Key metrics for this industry/country combo
  metric_name TEXT NOT NULL CHECK (metric_name IN (
    'avg_budget_overrun_pct', 'avg_timeline_overrun_pct', 'budget_overrun_rate',
    'timeline_miss_rate', 'quality_defect_rate', 'avg_team_size', 'avg_duration_days',
    'typical_budget_range_low', 'typical_budget_range_high', 'common_risks',
    'success_factors', 'typical_suppliers', 'typical_tools'
  )),

  metric_value JSONB NOT NULL, -- flexible structure for different metric types

  -- Statistical confidence
  sample_size INTEGER, -- how many projects in this cohort
  confidence_level NUMERIC(3, 2), -- 0-1: confidence in this metric
  data_freshness NUMERIC(3, 2), -- 0-1: how recent the data

  -- Tracking
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, industry_id, country_id, metric_name)
);

CREATE INDEX idx_industry_dna_lookup ON projects.industry_dna(industry_id, country_id, metric_name);

-- Common risk patterns in each industry/country
CREATE TABLE IF NOT EXISTS projects.industry_risk_patterns (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  industry_id INTEGER NOT NULL REFERENCES public.industries(id) ON DELETE CASCADE,
  country_id INTEGER NOT NULL REFERENCES public.countries(id) ON DELETE CASCADE,

  risk_name TEXT NOT NULL,
  risk_description TEXT,
  likelihood_pct NUMERIC(5, 2), -- 0-100
  typical_impact_pct NUMERIC(5, 2), -- impact on budget/timeline

  -- How to mitigate
  mitigation_strategies JSONB,
  preventive_actions JSONB,

  sample_projects_count INTEGER,
  last_occurred_date DATE,

  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_risk_patterns_industry ON projects.industry_risk_patterns(industry_id, country_id);

-- Benchmark data: How is this project performing relative to peers?
CREATE TABLE IF NOT EXISTS projects.project_benchmarks (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Industry benchmarks (anonymized)
  industry_avg_budget NUMERIC(14, 2),
  industry_avg_timeline_days INTEGER,
  industry_budget_overrun_pct NUMERIC(5, 2),
  industry_timeline_overrun_pct NUMERIC(5, 2),

  -- This project vs industry
  budget_vs_industry_pct NUMERIC(6, 2), -- -50 = 50% under industry avg, +50 = 50% over
  timeline_vs_industry_pct NUMERIC(6, 2),
  quality_vs_industry_pct NUMERIC(6, 2),

  -- Rank in cohort (percentile)
  budget_efficiency_percentile NUMERIC(5, 2), -- 0-100
  timeline_efficiency_percentile NUMERIC(5, 2),

  calculated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- PHASE 3: BENCHMARKING NETWORK & INDUSTRY COLLABORATION
-- ============================================================================

-- Industry peer group: Companies in same industry/country for benchmarking
CREATE TABLE IF NOT EXISTS projects.industry_peer_groups (
  id BIGSERIAL PRIMARY KEY,

  industry_id INTEGER NOT NULL REFERENCES public.industries(id) ON DELETE CASCADE,
  country_id INTEGER NOT NULL REFERENCES public.countries(id) ON DELETE CASCADE,

  total_members INTEGER DEFAULT 0,
  avg_project_budget NUMERIC(14, 2),
  avg_project_duration_days INTEGER,

  -- Network health
  data_sharing_enabled BOOLEAN DEFAULT FALSE,
  anonymized_benchmarks_public BOOLEAN DEFAULT TRUE,

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),

  UNIQUE(industry_id, country_id)
);

-- Anonymized benchmark insights for the network
CREATE TABLE IF NOT EXISTS projects.anonymized_insights (
  id BIGSERIAL PRIMARY KEY,

  industry_id INTEGER NOT NULL REFERENCES public.industries(id) ON DELETE CASCADE,
  country_id INTEGER NOT NULL REFERENCES public.countries(id) ON DELETE CASCADE,

  insight_type TEXT CHECK (insight_type IN ('cost_driver', 'timeline_driver', 'success_factor', 'risk_alert')),
  insight_description TEXT NOT NULL,

  -- Confidence & impact
  impact_score NUMERIC(3, 2),
  affected_projects_pct NUMERIC(5, 2),

  -- Data
  observation_count INTEGER,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- PHASE 4: OUTCOME-BASED PRICING & CONTRACT MANAGEMENT
-- ============================================================================

-- Outcome pricing contracts
CREATE TABLE IF NOT EXISTS projects.outcome_contracts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Contract terms
  contract_type TEXT CHECK (contract_type IN ('fixed_price', 'time_and_materials', 'outcome_based', 'hybrid')) DEFAULT 'outcome_based',

  -- Outcome metrics
  success_metrics JSONB NOT NULL, -- { "budget": "under_target", "timeline": "on_time", "quality": "zero_defects" }
  success_definition TEXT,

  -- Incentives & penalties
  base_price NUMERIC(14, 2),
  success_bonus_pct NUMERIC(5, 2), -- Getly's share of savings
  failure_penalty_pct NUMERIC(5, 2),

  -- Target outcomes
  target_budget NUMERIC(14, 2),
  target_timeline_days INTEGER,
  target_quality_defects_max INTEGER,

  -- Actual performance tracking
  actual_budget NUMERIC(14, 2),
  actual_timeline_days INTEGER,
  actual_quality_defects INTEGER,

  -- Payoff calculation
  budget_savings NUMERIC(14, 2),
  getly_earning NUMERIC(14, 2), -- (success_bonus_pct / 100) * budget_savings

  status TEXT CHECK (status IN ('draft', 'active', 'completed', 'disputed')) DEFAULT 'draft',

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_outcome_contracts_project ON projects.outcome_contracts(project_id, status);

-- Integration hooks with Supply Chain & HR modules for autonomous orchestration
CREATE TABLE IF NOT EXISTS projects.module_integrations (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Cross-module triggers
  trigger_supply_chain_on_risk BOOLEAN DEFAULT FALSE,
  trigger_hr_hiring_on_risk BOOLEAN DEFAULT FALSE,
  trigger_finance_rebudget_on_risk BOOLEAN DEFAULT FALSE,

  -- Link to supply chain POs
  linked_purchase_orders JSONB, -- { "po_ids": [...] }

  -- Link to HR contractors
  linked_contractors JSONB, -- { "contractor_ids": [...] }

  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- SECURITY & RLS POLICIES
-- ============================================================================

ALTER TABLE projects.projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.ape_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.project_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.industry_dna ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.industry_risk_patterns ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.project_benchmarks ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.outcome_contracts ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.module_integrations ENABLE ROW LEVEL SECURITY;

-- RLS: Users can only see their tenant's projects
CREATE POLICY projects_tenant_isolation ON projects.projects
  FOR ALL USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

CREATE POLICY ape_decisions_tenant_isolation ON projects.ape_decisions
  FOR ALL USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

CREATE POLICY project_metrics_tenant_isolation ON projects.project_metrics
  FOR ALL USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

CREATE POLICY tasks_tenant_isolation ON projects.tasks
  FOR ALL USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

-- Industry DNA is viewable by all (anonymized)
CREATE POLICY industry_dna_public_view ON projects.industry_dna
  FOR SELECT USING (TRUE);

CREATE POLICY industry_dna_tenant_write ON projects.industry_dna
  FOR INSERT, UPDATE USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

CREATE POLICY outcome_contracts_tenant_isolation ON projects.outcome_contracts
  FOR ALL USING (
    tenant_id IN (
      SELECT tenant_id FROM public.tenants
      WHERE owner_id = auth.uid() OR auth.uid() = ANY(member_ids)
    )
  );

-- ============================================================================
-- TRIGGERS & MAINTENANCE
-- ============================================================================

-- Auto-update project.updated_at
CREATE OR REPLACE FUNCTION projects.update_project_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_project_updated_at
BEFORE UPDATE ON projects.projects
FOR EACH ROW
EXECUTE FUNCTION projects.update_project_updated_at();

-- Calculate budget_remaining on project update
CREATE OR REPLACE FUNCTION projects.calculate_budget_remaining()
RETURNS TRIGGER AS $$
BEGIN
  NEW.budget_remaining = NEW.budget_amount - NEW.budget_spent;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_budget_remaining
BEFORE INSERT OR UPDATE ON projects.projects
FOR EACH ROW
EXECUTE FUNCTION projects.calculate_budget_remaining();

-- Grant permissions
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA projects TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA projects TO authenticated;

-- ============================================================================
-- FOUNDATION COMPLETE: 1611 Core Infrastructure
-- ============================================================================
-- Next migrations:
-- 1612: APE Decision Engine RPC functions
-- 1613: Industry DNA calculation & ML scoring
-- 1614: Benchmarking & outcome pricing RPC
-- 1615: Module orchestration (Supply Chain + HR integration)
-- 1616: Real-time risk forecasting engine
-- 1617: API endpoints & webhooks
-- 1618: QA seed data with 50 industries
-- 1619: Performance indexes & optimization
-- 1620: Documentation & deployment gates
