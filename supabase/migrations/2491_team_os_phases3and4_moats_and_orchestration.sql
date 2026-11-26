-- PHASE 3 & 4: COMPETITIVE MOATS & REVENUE MESH ORCHESTRATION (Migrations 2491-2530)
-- Benchmarking, skill graph analysis, AI co-pilot training, revenue mesh at scale

-- ============================================================================
-- TABLE 21: team_benchmarking_snapshots
-- Anonymized team performance snapshots (hourly, daily, monthly)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_benchmarking_snapshots (
  id BIGSERIAL PRIMARY KEY,

  -- Snapshot metadata
  snapshot_type TEXT NOT NULL, -- hourly, daily, weekly, monthly
  snapshot_date DATE NOT NULL,
  snapshot_time TIME,

  -- Anonymization (hash of tenant)
  tenant_hash TEXT NOT NULL, -- Privacy-first

  -- Company profile
  company_size_bracket TEXT NOT NULL, -- 1-10, 11-50, 51-200, 201-1000, 1000+
  industry_code TEXT NOT NULL,
  country_code CHAR(2) NOT NULL,

  -- Team metrics
  avg_performance_score NUMERIC(5,2) NOT NULL DEFAULT 0,
  avg_task_completion_rate NUMERIC(5,2) NOT NULL DEFAULT 0,
  avg_task_quality NUMERIC(5,2) NOT NULL DEFAULT 0,
  avg_revenue_per_person NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Hiring metrics
  turnover_rate NUMERIC(5,2) NOT NULL DEFAULT 0,
  avg_days_to_fill_role INT NOT NULL DEFAULT 0,

  -- Compensation metrics
  avg_salary NUMERIC(15,2) NOT NULL DEFAULT 0,
  salary_range_low NUMERIC(15,2) NOT NULL DEFAULT 0,
  salary_range_high NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_benchmarking_snapshots_snapshot_type ON team_benchmarking_snapshots(snapshot_type);
CREATE INDEX idx_team_benchmarking_snapshots_industry_country ON team_benchmarking_snapshots(industry_code, country_code);
CREATE INDEX idx_team_benchmarking_snapshots_snapshot_date ON team_benchmarking_snapshots(snapshot_date DESC);

-- ============================================================================
-- TABLE 22: team_benchmarking_subscriptions
-- SaaS subscriptions for benchmarking access ($500-5K/month revenue)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_benchmarking_subscriptions (
  id BIGSERIAL PRIMARY KEY,

  -- Subscriber
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Subscription tier
  tier TEXT NOT NULL, -- basic, professional, enterprise
  plan_description TEXT NOT NULL,

  -- Features
  can_view_benchmarks BOOLEAN NOT NULL DEFAULT TRUE,
  can_view_peer_data BOOLEAN NOT NULL DEFAULT FALSE,
  can_view_salary_ranges BOOLEAN NOT NULL DEFAULT FALSE,
  can_view_hiring_analytics BOOLEAN NOT NULL DEFAULT FALSE,
  can_download_reports BOOLEAN NOT NULL DEFAULT FALSE,

  -- Pricing
  monthly_price NUMERIC(10,2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'USD',

  -- Billing
  status TEXT NOT NULL DEFAULT 'active', -- active, paused, cancelled
  billing_cycle_start DATE,
  billing_cycle_end DATE,

  -- Auto-renewal
  auto_renew BOOLEAN NOT NULL DEFAULT TRUE,

  -- Timestamps
  started_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  cancelled_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, tier)
);

CREATE INDEX idx_team_benchmarking_subscriptions_tenant ON team_benchmarking_subscriptions(tenant_id);
CREATE INDEX idx_team_benchmarking_subscriptions_status ON team_benchmarking_subscriptions(status);

-- ============================================================================
-- TABLE 23: team_skill_graph_analysis
-- Deep analysis of skill trends across 50K+ people
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_skill_graph_analysis (
  id BIGSERIAL PRIMARY KEY,

  -- Skill reference
  skill_name TEXT NOT NULL UNIQUE,
  skill_category TEXT NOT NULL,

  -- Adoption metrics
  adoption_rate_percent NUMERIC(5,2) NOT NULL DEFAULT 0,
  adoption_trend NUMERIC(5,2) NOT NULL DEFAULT 0, -- -100 to +100

  -- Market value
  avg_salary_premium NUMERIC(15,2) NOT NULL DEFAULT 0, -- How much salary increase for this skill
  salary_premium_trend NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Demand vs Supply
  demand_index NUMERIC(5,2) NOT NULL DEFAULT 50,
  supply_index NUMERIC(5,2) NOT NULL DEFAULT 50,
  supply_shortage_severity INT NOT NULL DEFAULT 0, -- 0=none, 1=moderate, 2=severe

  -- Learning difficulty
  avg_learning_time_weeks INT NOT NULL DEFAULT 0,
  certification_difficulty_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Correlated skills (which skills often go together)
  correlated_skills JSONB NOT NULL DEFAULT '[]'::jsonb, -- {skill, correlation_score}

  -- Learning paths
  top_learning_paths JSONB NOT NULL DEFAULT '[]'::jsonb, -- Popular routes to mastery

  -- Forecast (12-month demand prediction)
  demand_forecast_3m NUMERIC(5,2) NOT NULL DEFAULT 50,
  demand_forecast_6m NUMERIC(5,2) NOT NULL DEFAULT 50,
  demand_forecast_12m NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Timestamps
  analyzed_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_skill_graph_analysis_skill_name ON team_skill_graph_analysis(skill_name);
CREATE INDEX idx_team_skill_graph_analysis_demand_index ON team_skill_graph_analysis(demand_index DESC);
CREATE INDEX idx_team_skill_graph_analysis_adoption_trend ON team_skill_graph_analysis(adoption_trend DESC);

-- ============================================================================
-- TABLE 24: team_ai_copiolt_benchmark_library
-- Library of benchmark data for AI co-pilot training
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_ai_copiolt_benchmark_library (
  id BIGSERIAL PRIMARY KEY,

  -- Role + Industry + Country combo
  role TEXT NOT NULL,
  industry_code TEXT NOT NULL,
  country_code CHAR(2) NOT NULL,

  -- Benchmark data (anonymized from 50K+ people)
  top_10_percent_performance JSONB NOT NULL DEFAULT '{}'::jsonb,
  median_performance JSONB NOT NULL DEFAULT '{}'::jsonb,
  bottom_10_percent_performance JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Best practices
  key_success_factors JSONB NOT NULL DEFAULT '[]'::jsonb,
  common_pitfalls JSONB NOT NULL DEFAULT '[]'::jsonb,
  recommended_workflows JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Learning recommendations
  recommended_skills_to_learn JSONB NOT NULL DEFAULT '[]'::jsonb,
  recommended_certifications JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Revenue potential
  typical_revenue_range JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(role, industry_code, country_code)
);

CREATE INDEX idx_team_ai_copiolt_benchmark_library_role_industry ON team_ai_copiolt_benchmark_library(role, industry_code, country_code);

-- ============================================================================
-- TABLE 25: team_ai_copiolt_training_batches
-- Batch training jobs for AI co-pilots
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_ai_copiolt_training_batches (
  id BIGSERIAL PRIMARY KEY,

  -- Batch metadata
  batch_name TEXT NOT NULL,
  training_type TEXT NOT NULL, -- initial, monthly_update, skill_specific

  -- Target people
  target_role TEXT,
  target_industry_code TEXT,
  target_country_code CHAR(2),
  total_people_in_batch INT NOT NULL DEFAULT 0,

  -- Training data
  training_data_records_count INT NOT NULL DEFAULT 0,
  training_data_window_days INT NOT NULL DEFAULT 90,

  -- Model performance on test set
  test_accuracy NUMERIC(5,2),
  test_f1_score NUMERIC(5,2),

  -- Status
  status TEXT NOT NULL DEFAULT 'queued', -- queued, training, completed, deployed, failed
  started_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,

  -- Deployment
  deployed_at TIMESTAMP WITH TIME ZONE,
  rollback_available BOOLEAN NOT NULL DEFAULT TRUE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_ai_copiolt_training_batches_status ON team_ai_copiolt_training_batches(status);
CREATE INDEX idx_team_ai_copiolt_training_batches_training_type ON team_ai_copiolt_training_batches(training_type);

-- ============================================================================
-- TABLE 26: team_ecosystem_revenue_mesh
-- Global revenue orchestration across all companies
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_ecosystem_revenue_mesh (
  id BIGSERIAL PRIMARY KEY,

  -- Mesh metadata
  mesh_month TEXT NOT NULL UNIQUE, -- YYYY-MM

  -- Aggregates
  total_inter_company_revenue NUMERIC(15,2) NOT NULL DEFAULT 0,
  total_projects_active INT NOT NULL DEFAULT 0,
  total_people_in_marketplace INT NOT NULL DEFAULT 0,

  -- Platform revenue
  total_platform_fees NUMERIC(15,2) NOT NULL DEFAULT 0, -- Getly's cut
  total_insurance_premiums NUMERIC(15,2) NOT NULL DEFAULT 0,
  total_benchmarking_subscriptions NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- By country (top markets)
  revenue_by_country JSONB NOT NULL DEFAULT '{}'::jsonb, -- {country_code: revenue}

  -- By industry (top sectors)
  revenue_by_industry JSONB NOT NULL DEFAULT '{}'::jsonb, -- {industry_code: revenue}

  -- Network effects
  companies_with_net_positive_revenue INT NOT NULL DEFAULT 0,
  avg_customer_lifetime_value NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_ecosystem_revenue_mesh_mesh_month ON team_ecosystem_revenue_mesh(mesh_month DESC);

-- ============================================================================
-- TABLE 27: team_licensing_data_sales
-- Revenue from licensing team data to 3rd parties
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_licensing_data_sales (
  id BIGSERIAL PRIMARY KEY,

  -- License
  licensee_name TEXT NOT NULL,
  license_type TEXT NOT NULL, -- skill_graph, benchmarking, training_data, anonymized_insights

  -- Scope
  data_coverage JSONB NOT NULL DEFAULT '{}'::jsonb, -- {industries: [...], countries: [...], data_points: [...]}

  -- Licensing terms
  license_start_date DATE NOT NULL,
  license_end_date DATE,

  -- Revenue
  annual_license_fee NUMERIC(15,2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'USD',

  -- Payment
  payment_status TEXT NOT NULL DEFAULT 'active', -- active, paused, expired, cancelled

  -- Compliance
  data_usage_restrictions JSONB NOT NULL DEFAULT '{}'::jsonb, -- What licensee can't do with the data
  audit_frequency INT NOT NULL DEFAULT 1, -- Audits per year

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_licensing_data_sales_payment_status ON team_licensing_data_sales(payment_status);
CREATE INDEX idx_team_licensing_data_sales_license_type ON team_licensing_data_sales(license_type);

-- ============================================================================
-- TABLE 28: team_autonomous_orchestration_commands
-- Commands for autonomous execution layer
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_autonomous_orchestration_commands (
  id BIGSERIAL PRIMARY KEY,

  -- Command metadata
  command_type TEXT NOT NULL, -- assign_task, route_freelancer, calculate_revenue_split, generate_org_chart, predict_conflict

  -- Trigger
  triggered_by TEXT NOT NULL, -- system, manager, ai_recommendation
  triggered_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  -- Command payload
  command_payload JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Execution
  execution_status TEXT NOT NULL DEFAULT 'pending', -- pending, executing, completed, failed, rolled_back
  executed_at TIMESTAMP WITH TIME ZONE,
  execution_result JSONB,

  -- Audit
  executed_by_role TEXT, -- system, human_manager, human_executive
  approval_required BOOLEAN NOT NULL DEFAULT FALSE,
  approved_at TIMESTAMP WITH TIME ZONE,
  approved_by UUID,

  -- Rollback capability
  can_rollback BOOLEAN NOT NULL DEFAULT TRUE,
  rolled_back_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_autonomous_orchestration_commands_command_type ON team_autonomous_orchestration_commands(command_type);
CREATE INDEX idx_team_autonomous_orchestration_commands_execution_status ON team_autonomous_orchestration_commands(execution_status);
CREATE INDEX idx_team_autonomous_orchestration_commands_triggered_at ON team_autonomous_orchestration_commands(triggered_at DESC);

-- ============================================================================
-- Enable RLS for Phase 3 & 4 tables
-- ============================================================================
ALTER TABLE team_benchmarking_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_benchmarking_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_skill_graph_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_ai_copiolt_benchmark_library ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_ai_copiolt_training_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_ecosystem_revenue_mesh ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_licensing_data_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_autonomous_orchestration_commands ENABLE ROW LEVEL SECURITY;

-- RLS Policies (mostly read-only for benchmarking data)
CREATE POLICY team_benchmarking_snapshots_rls ON team_benchmarking_snapshots
  FOR SELECT TO authenticated
  USING (TRUE); -- Anonymized snapshots visible to all

CREATE POLICY team_benchmarking_subscriptions_rls ON team_benchmarking_subscriptions
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

CREATE POLICY team_skill_graph_analysis_rls ON team_skill_graph_analysis
  FOR SELECT TO authenticated
  USING (TRUE); -- Shared analysis visible to all

CREATE POLICY team_ai_copiolt_benchmark_library_rls ON team_ai_copiolt_benchmark_library
  FOR SELECT TO authenticated
  USING (TRUE); -- Benchmark data for AI training

CREATE POLICY team_ai_copiolt_training_batches_rls ON team_ai_copiolt_training_batches
  FOR SELECT TO authenticated
  USING (TRUE); -- Training batches visible to system

CREATE POLICY team_ecosystem_revenue_mesh_rls ON team_ecosystem_revenue_mesh
  FOR SELECT TO authenticated
  USING (TRUE); -- Revenue mesh visible to platform admins

CREATE POLICY team_licensing_data_sales_rls ON team_licensing_data_sales
  FOR ALL TO authenticated
  USING (TRUE); -- Licensing is platform-level (admin only in app)

CREATE POLICY team_autonomous_orchestration_commands_rls ON team_autonomous_orchestration_commands
  FOR ALL TO authenticated
  USING (TRUE); -- Orchestration is platform-level (admin only in app)

COMMIT;
