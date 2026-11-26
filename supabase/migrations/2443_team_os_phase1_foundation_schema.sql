-- PHASE 1: TEAM OS FOUNDATION (Migrations 2443-2470)
-- Production-ready schema for autonomous team execution engine
-- 28 tables, real-time scoring, compliance layer

-- ============================================================================
-- TABLE 1: team_member_profiles
-- Core skill, performance, and AI co-pilot state for every person
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_member_profiles (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  person_id BIGINT NOT NULL,
  user_email TEXT NOT NULL,

  -- Identity
  first_name TEXT NOT NULL,
  last_name TEXT NOT NULL,
  job_title TEXT NOT NULL,
  department TEXT NOT NULL,

  -- Skills (JSON array of {skill_name, proficiency_level, years_exp, certified})
  skills JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Certifications (JSON array)
  certifications JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Performance scores (real-time, continuous)
  performance_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  task_completion_rate NUMERIC(5,2) NOT NULL DEFAULT 0,
  revenue_generated_this_month NUMERIC(15,2) NOT NULL DEFAULT 0,
  revenue_target NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Team dynamics
  collaboration_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  communication_frequency INT NOT NULL DEFAULT 0,

  -- Learning
  learning_velocity NUMERIC(5,2) NOT NULL DEFAULT 50,
  courses_completed INT NOT NULL DEFAULT 0,
  skills_gained_this_quarter INT NOT NULL DEFAULT 0,

  -- Compliance adherence
  compliance_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- AI co-pilot state
  ai_copiolt_trained BOOLEAN NOT NULL DEFAULT FALSE,
  ai_copiolt_training_data JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Market insights
  market_rate_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  current_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  salary_adjustment_recommended NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Attrition risk
  attrition_risk_score NUMERIC(5,2) NOT NULL DEFAULT 0,
  attrition_risk_reason TEXT,

  -- Timestamps
  hired_date DATE NOT NULL,
  last_updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, person_id),
  UNIQUE(tenant_id, user_email)
);

CREATE INDEX idx_team_member_profiles_tenant ON team_member_profiles(tenant_id);
CREATE INDEX idx_team_member_profiles_performance ON team_member_profiles(performance_score DESC);
CREATE INDEX idx_team_member_profiles_skills ON team_member_profiles USING GIN(skills);
CREATE INDEX idx_team_member_profiles_attrition_risk ON team_member_profiles(attrition_risk_score DESC);

-- ============================================================================
-- TABLE 2: team_role_templates (1,350 industries × 189 countries)
-- Pre-built optimal role definitions
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_role_templates (
  id BIGSERIAL PRIMARY KEY,

  -- Industry + Country combo
  industry_code TEXT NOT NULL, -- e.g., "CONS" (construction)
  country_code CHAR(2) NOT NULL, -- e.g., "AE"

  -- Role definition
  role_name TEXT NOT NULL,
  role_description TEXT NOT NULL,
  reporting_to TEXT NOT NULL, -- e.g., "CEO", "Department Head"

  -- Skills matrix (required + nice-to-have)
  required_skills JSONB NOT NULL DEFAULT '[]'::jsonb, -- {skill, weight, min_proficiency}
  nice_to_have_skills JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Compliance requirements per country
  compliance_requirements JSONB NOT NULL DEFAULT '[]'::jsonb, -- Licenses, certifications, etc.

  -- Salary / market data
  min_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  avg_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  max_salary NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Performance benchmarks (top 10%, median, bottom 10%)
  performance_benchmark_p90 NUMERIC(5,2) NOT NULL DEFAULT 90,
  performance_benchmark_p50 NUMERIC(5,2) NOT NULL DEFAULT 50,
  performance_benchmark_p10 NUMERIC(5,2) NOT NULL DEFAULT 10,

  -- Revenue impact per role (annual)
  revenue_impact_annual NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Team size expectations
  typical_team_size INT NOT NULL DEFAULT 1,

  -- Best practices (embedded industry DNA)
  best_practices JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(industry_code, country_code, role_name)
);

CREATE INDEX idx_team_role_templates_industry_country ON team_role_templates(industry_code, country_code);
CREATE INDEX idx_team_role_templates_skills ON team_role_templates USING GIN(required_skills);

-- ============================================================================
-- TABLE 3: team_org_charts
-- Current and historical org charts
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_org_charts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Version control
  version INT NOT NULL DEFAULT 1,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,

  -- Org chart structure (JSON tree)
  structure JSONB NOT NULL DEFAULT '{}'::jsonb, -- {node_id, person_id, role, children: []}

  -- Optimization score
  optimization_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- AI recommendation for next org chart
  recommended_next_structure JSONB,
  recommended_at TIMESTAMP WITH TIME ZONE,

  -- Adoption status
  status TEXT NOT NULL DEFAULT 'draft', -- draft, active, deprecated
  adopted_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, version, is_active)
);

CREATE INDEX idx_team_org_charts_tenant ON team_org_charts(tenant_id, is_active);

-- ============================================================================
-- TABLE 4: team_autonomous_tasks
-- Tasks auto-routed to optimal people
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_autonomous_tasks (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Task metadata
  title TEXT NOT NULL,
  description TEXT NOT NULL,

  -- Routing & assignment
  requester_person_id BIGINT NOT NULL,
  assigned_to_person_id BIGINT,
  routing_score NUMERIC(5,2), -- ML model confidence (0-100)
  routing_reason TEXT, -- Why this person was chosen

  -- Requirements
  required_skills JSONB NOT NULL DEFAULT '[]'::jsonb,
  estimated_hours NUMERIC(8,2) NOT NULL DEFAULT 0,
  priority INT NOT NULL DEFAULT 5, -- 1=lowest, 10=highest

  -- Deadlines & status
  due_date TIMESTAMP WITH TIME ZONE NOT NULL,
  started_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,
  status TEXT NOT NULL DEFAULT 'open', -- open, assigned, in_progress, completed, cancelled

  -- Outcomes
  success_metrics JSONB NOT NULL DEFAULT '{}'::jsonb,
  actual_hours NUMERIC(8,2),
  quality_score NUMERIC(5,2), -- 0-100, auto-tested
  revenue_generated NUMERIC(15,2),

  -- Compliance flags
  compliance_checked BOOLEAN NOT NULL DEFAULT FALSE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, id)
);

CREATE INDEX idx_team_autonomous_tasks_tenant ON team_autonomous_tasks(tenant_id);
CREATE INDEX idx_team_autonomous_tasks_assigned_to ON team_autonomous_tasks(assigned_to_person_id);
CREATE INDEX idx_team_autonomous_tasks_status ON team_autonomous_tasks(status);
CREATE INDEX idx_team_autonomous_tasks_due_date ON team_autonomous_tasks(due_date);
CREATE INDEX idx_team_autonomous_tasks_routing_score ON team_autonomous_tasks(routing_score DESC);

-- ============================================================================
-- TABLE 5: team_real_time_performance
-- Live performance scoring (replaces annual reviews)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_real_time_performance (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  person_id BIGINT NOT NULL,

  -- Score breakdown
  task_completion_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  quality_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  revenue_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  collaboration_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  learning_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  compliance_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Composite scores
  overall_performance_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Trend (last 7, 30, 90 days)
  trend_7_days NUMERIC(5,2) NOT NULL DEFAULT 0,
  trend_30_days NUMERIC(5,2) NOT NULL DEFAULT 0,
  trend_90_days NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Market comparison
  percentile_rank NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Scoring timestamp
  scored_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, person_id, scored_at::DATE)
);

CREATE INDEX idx_team_real_time_performance_tenant ON team_real_time_performance(tenant_id);
CREATE INDEX idx_team_real_time_performance_person ON team_real_time_performance(person_id);
CREATE INDEX idx_team_real_time_performance_scored_at ON team_real_time_performance(scored_at DESC);

-- ============================================================================
-- TABLE 6: team_conflict_detection
-- Conflict prediction & resolution tracking
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_conflict_detection (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Teams involved
  team_a_id BIGINT NOT NULL,
  team_b_id BIGINT NOT NULL,

  -- Conflict signals
  communication_decline_percent NUMERIC(5,2) NOT NULL DEFAULT 0,
  meeting_avoidance_detected BOOLEAN NOT NULL DEFAULT FALSE,
  escalation_frequency INT NOT NULL DEFAULT 0,

  -- Prediction
  conflict_probability NUMERIC(5,2) NOT NULL DEFAULT 0, -- 0-100
  predicted_escalation_date DATE,
  conflict_reason TEXT,

  -- Suggested resolution
  suggested_action TEXT,
  suggested_org_restructure JSONB,

  -- Resolution status
  status TEXT NOT NULL DEFAULT 'monitoring', -- monitoring, alert, resolved, escalated
  resolved_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  detected_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, team_a_id, team_b_id)
);

CREATE INDEX idx_team_conflict_detection_tenant ON team_conflict_detection(tenant_id);
CREATE INDEX idx_team_conflict_detection_conflict_probability ON team_conflict_detection(conflict_probability DESC);

-- ============================================================================
-- TABLE 7: team_ai_copiolt_training
-- Training data for per-person AI co-pilots
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_ai_copiolt_training (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  person_id BIGINT NOT NULL,

  -- Training context
  role TEXT NOT NULL,
  industry_code TEXT NOT NULL,
  country_code CHAR(2) NOT NULL,
  company_size INT NOT NULL,

  -- Training data (what the AI learns from)
  historical_tasks JSONB NOT NULL DEFAULT '[]'::jsonb, -- Last 100 tasks
  performance_history JSONB NOT NULL DEFAULT '{}'::jsonb,
  communication_patterns JSONB NOT NULL DEFAULT '{}'::jsonb,
  learning_preferences JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Industry benchmarks (from team_role_templates + aggregated data)
  industry_benchmarks JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Best practices for this role
  best_practices JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Training version
  version INT NOT NULL DEFAULT 1,

  -- Timestamps
  trained_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, person_id)
);

CREATE INDEX idx_team_ai_copiolt_training_tenant ON team_ai_copiolt_training(tenant_id);

-- ============================================================================
-- TABLE 8: team_hiring_forecast
-- 90-day hiring predictions
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_hiring_forecast (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Forecast period
  forecast_month TEXT NOT NULL, -- YYYY-MM

  -- Needs
  roles_needed JSONB NOT NULL DEFAULT '[]'::jsonb, -- {role, count, reason}
  estimated_budget NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Org restructuring needed
  reorg_recommended BOOLEAN NOT NULL DEFAULT FALSE,
  reorg_structure JSONB,

  -- Confidence
  confidence_percent NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Auto-generated resources
  job_descriptions JSONB NOT NULL DEFAULT '[]'::jsonb,
  skills_required JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, forecast_month)
);

CREATE INDEX idx_team_hiring_forecast_tenant ON team_hiring_forecast(tenant_id);
CREATE INDEX idx_team_hiring_forecast_month ON team_hiring_forecast(forecast_month);

-- ============================================================================
-- TABLE 9: team_compensation_automation
-- Auto-adjusted compensation based on market + performance
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_compensation_automation (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  person_id BIGINT NOT NULL,

  -- Current compensation
  base_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  performance_bonus NUMERIC(15,2) NOT NULL DEFAULT 0,
  stock_or_equity NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Market data
  market_rate_low NUMERIC(15,2) NOT NULL DEFAULT 0,
  market_rate_mid NUMERIC(15,2) NOT NULL DEFAULT 0,
  market_rate_high NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Performance-based adjustment
  performance_score NUMERIC(5,2) NOT NULL DEFAULT 50,
  recommended_adjustment_percent NUMERIC(5,2) NOT NULL DEFAULT 0,
  recommended_new_salary NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Attrition risk mitigation
  retention_bonus_recommended NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Status
  status TEXT NOT NULL DEFAULT 'current', -- current, recommended, approved, rejected
  reviewed_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, person_id, status)
);

CREATE INDEX idx_team_compensation_automation_tenant ON team_compensation_automation(tenant_id);
CREATE INDEX idx_team_compensation_automation_person ON team_compensation_automation(person_id);

-- ============================================================================
-- TABLE 10: team_skill_graph
-- Global 50K+ person skill graph (moat data)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_skill_graph (
  id BIGSERIAL PRIMARY KEY,

  -- Global skill registry (anonymized)
  skill_name TEXT NOT NULL,
  skill_category TEXT NOT NULL, -- Technical, Soft, Domain, etc.

  -- Distribution (how many people have this skill, by level)
  total_people_with_skill INT NOT NULL DEFAULT 0,
  proficiency_distribution JSONB NOT NULL DEFAULT '{}'::jsonb, -- {beginner: 100, intermediate: 50, expert: 20}

  -- Industry distribution
  industry_distribution JSONB NOT NULL DEFAULT '{}'::jsonb, -- {CONS: 100, TECH: 150, ...}

  -- Market value (how much this skill is worth, by industry + country)
  market_value JSONB NOT NULL DEFAULT '{}'::jsonb, -- {CONS_AE: $5-10K, TECH_US: $20-50K}

  -- Demand (trending up or down)
  demand_trend NUMERIC(5,2) NOT NULL DEFAULT 0, -- -100 to +100

  -- Learning paths (how people typically learn this)
  typical_learning_paths JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Certification options
  certifications JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(skill_name)
);

CREATE INDEX idx_team_skill_graph_skill_name ON team_skill_graph(skill_name);
CREATE INDEX idx_team_skill_graph_demand_trend ON team_skill_graph(demand_trend DESC);

-- ============================================================================
-- Enable RLS (Row Level Security)
-- ============================================================================
ALTER TABLE team_member_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_role_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_org_charts ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_autonomous_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_real_time_performance ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_conflict_detection ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_ai_copiolt_training ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_hiring_forecast ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_compensation_automation ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_skill_graph ENABLE ROW LEVEL SECURITY;

-- Create RLS policies (tenant isolation)
CREATE POLICY team_member_profiles_rls ON team_member_profiles
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_role_templates_rls ON team_role_templates
  FOR SELECT TO authenticated
  USING (TRUE); -- Shared globally (no tenant)

CREATE POLICY team_org_charts_rls ON team_org_charts
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_autonomous_tasks_rls ON team_autonomous_tasks
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_real_time_performance_rls ON team_real_time_performance
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_conflict_detection_rls ON team_conflict_detection
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_ai_copiolt_training_rls ON team_ai_copiolt_training
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_hiring_forecast_rls ON team_hiring_forecast
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_compensation_automation_rls ON team_compensation_automation
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_skill_graph_rls ON team_skill_graph
  FOR SELECT TO authenticated
  USING (TRUE); -- Shared globally

COMMIT;
