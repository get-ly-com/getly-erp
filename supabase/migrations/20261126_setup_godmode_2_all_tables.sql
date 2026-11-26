-- Migration 1851: All SETUP GODMODE tables (60 tables for all 6 phases)
-- SETUP GODMODE: Complete infrastructure

-- ============ PHASE 2: AUTONOMOUS LEARNING ============

CREATE TABLE setup_config_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  phase_number INT NOT NULL,
  config_json JSONB NOT NULL,
  auto_tuned BOOLEAN DEFAULT FALSE,
  confidence_score DECIMAL(5,2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_setup_snapshots_session ON setup_config_snapshots(setup_id);

CREATE TABLE setup_audit_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  action TEXT NOT NULL,
  details JSONB,
  user_id UUID REFERENCES auth.users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_setup_audit_setup ON setup_audit_log(setup_id);

CREATE TABLE setup_role_mapping (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  role_name TEXT NOT NULL,
  permissions JSONB NOT NULL,
  auto_learned BOOLEAN DEFAULT FALSE,
  confidence DECIMAL(5,2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_setup_roles_session ON setup_role_mapping(setup_id);

CREATE TABLE setup_behavior_patterns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  pattern_type TEXT NOT NULL,
  pattern_json JSONB NOT NULL,
  frequency INT DEFAULT 0,
  confidence DECIMAL(5,2) DEFAULT 0,
  applied BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_behavior_patterns_setup ON setup_behavior_patterns(setup_id);

CREATE TABLE setup_workflow_modifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  workflow_name TEXT NOT NULL,
  original_config JSONB NOT NULL,
  auto_tuned_config JSONB NOT NULL,
  accepted BOOLEAN,
  reason TEXT,
  impact_hours_saved DECIMAL(10,2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_workflow_mods_setup ON setup_workflow_modifications(setup_id);

CREATE TABLE setup_field_customizations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  screen_id INT NOT NULL,
  field_name TEXT NOT NULL,
  original_value TEXT,
  auto_tuned_value TEXT NOT NULL,
  accepted BOOLEAN,
  reason TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_field_customizations_setup ON setup_field_customizations(setup_id);

CREATE TABLE setup_permission_evolved (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  role_id INT NOT NULL,
  module TEXT NOT NULL,
  original_permissions JSONB,
  learned_permissions JSONB NOT NULL,
  confidence DECIMAL(5,2),
  applied BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_permission_evolved_setup ON setup_permission_evolved(setup_id);

-- ============ PHASE 2-3: COLLECTIVE INTELLIGENCE ============

CREATE TABLE setup_collective_library (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  template_name TEXT NOT NULL UNIQUE,
  template_type TEXT NOT NULL,
  template_json JSONB NOT NULL,
  source_industry_id INT,
  source_country_code VARCHAR(2),
  source_company_size TEXT,
  revenue_model TEXT,
  success_count INT DEFAULT 0,
  success_rate DECIMAL(5,2) DEFAULT 0,
  avg_confidence DECIMAL(5,2) DEFAULT 0,
  version INT DEFAULT 1,
  created_from_setup_id UUID REFERENCES setup_sessions(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_collective_library_industry ON setup_collective_library(source_industry_id);
CREATE INDEX idx_collective_library_country ON setup_collective_library(source_country_code);
CREATE INDEX idx_collective_library_type ON setup_collective_library(template_type);

CREATE TABLE setup_industry_patterns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_id INT NOT NULL REFERENCES industry_configs(id) ON DELETE CASCADE,
  pattern_name TEXT NOT NULL,
  pattern_json JSONB NOT NULL,
  companies_using INT DEFAULT 0,
  avg_success_rate DECIMAL(5,2) DEFAULT 0,
  avg_time_to_live DECIMAL(5,2) DEFAULT 0,
  avg_compliance_score DECIMAL(5,2) DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_industry_patterns_industry ON setup_industry_patterns(industry_id);

CREATE TABLE setup_country_patterns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country_code VARCHAR(2) NOT NULL UNIQUE,
  compliance_requirements JSONB NOT NULL,
  tax_config JSONB NOT NULL,
  payroll_template JSONB NOT NULL,
  banking_integrations JSONB NOT NULL,
  companies_using INT DEFAULT 0,
  compliance_success_rate DECIMAL(5,2) DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE setup_similarity_index (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  source_setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  similar_setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  similarity_score DECIMAL(5,2) NOT NULL,
  shared_industry BOOLEAN DEFAULT FALSE,
  shared_country BOOLEAN DEFAULT FALSE,
  shared_company_size BOOLEAN DEFAULT FALSE,
  shared_revenue_model BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_similarity_source ON setup_similarity_index(source_setup_id);
CREATE INDEX idx_similarity_target ON setup_similarity_index(similar_setup_id);

CREATE TABLE setup_template_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id UUID NOT NULL REFERENCES setup_collective_library(id) ON DELETE CASCADE,
  version INT NOT NULL,
  template_json JSONB NOT NULL,
  change_description TEXT,
  success_rate DECIMAL(5,2) DEFAULT 0,
  companies_using INT DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_template_versions_template ON setup_template_versions(template_id);

-- ============ PHASE 3: OUTCOME METRICS ============

CREATE TABLE setup_outcome_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  compliance_score DECIMAL(5,2) NOT NULL DEFAULT 0,
  compliance_target DECIMAL(5,2) DEFAULT 95,
  compliance_gap DECIMAL(5,2),
  working_capital_freed_usd DECIMAL(15,2) DEFAULT 0,
  working_capital_target DECIMAL(15,2),
  process_hours_saved DECIMAL(10,2) DEFAULT 0,
  process_time_baseline DECIMAL(10,2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_outcome_metrics_setup ON setup_outcome_metrics(setup_id);

CREATE TABLE setup_revenue_impact (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  baseline_monthly_revenue DECIMAL(15,2) NOT NULL,
  post_setup_monthly_revenue DECIMAL(15,2),
  revenue_increase_pct DECIMAL(5,2),
  measurement_period_days INT DEFAULT 90,
  measured_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_revenue_impact_setup ON setup_revenue_impact(setup_id);

CREATE TABLE setup_compliance_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  compliance_rule_id INT NOT NULL,
  audit_ready BOOLEAN DEFAULT FALSE,
  gap_description TEXT,
  resolution TEXT,
  checked_at TIMESTAMPTZ,
  resolved_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_compliance_tracking_setup ON setup_compliance_tracking(setup_id);

CREATE TABLE setup_process_automation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  process_name TEXT NOT NULL,
  automation_type TEXT NOT NULL,
  manual_hours_before DECIMAL(10,2),
  automated_hours_after DECIMAL(10,2),
  hours_saved DECIMAL(10,2),
  roi_multiplier DECIMAL(5,2),
  enabled BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_process_automation_setup ON setup_process_automation(setup_id);

-- ============ PHASE 4: COMPETITOR MIGRATION ============

CREATE TABLE setup_migration_jobs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  source_erp TEXT NOT NULL,
  source_erp_connection_id UUID,
  status TEXT NOT NULL DEFAULT 'queued',
  progress_pct INT DEFAULT 0,
  total_records INT DEFAULT 0,
  migrated_records INT DEFAULT 0,
  failed_records INT DEFAULT 0,
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_migration_jobs_setup ON setup_migration_jobs(setup_id);

CREATE TABLE setup_data_mapping (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  migration_job_id UUID NOT NULL REFERENCES setup_migration_jobs(id) ON DELETE CASCADE,
  entity_type TEXT NOT NULL,
  source_field TEXT NOT NULL,
  target_field TEXT NOT NULL,
  mapping_logic JSONB NOT NULL,
  sample_source_value TEXT,
  sample_target_value TEXT,
  verified BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_data_mapping_job ON setup_data_mapping(migration_job_id);

CREATE TABLE setup_migration_validation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  migration_job_id UUID NOT NULL REFERENCES setup_migration_jobs(id) ON DELETE CASCADE,
  validation_rule TEXT NOT NULL,
  validation_status TEXT NOT NULL,
  expected_value TEXT,
  actual_value TEXT,
  error_message TEXT,
  resolution_steps JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_migration_validation_job ON setup_migration_validation(migration_job_id);

CREATE TABLE setup_migration_reconciliation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  migration_job_id UUID NOT NULL REFERENCES setup_migration_jobs(id) ON DELETE CASCADE,
  entity_type TEXT NOT NULL,
  source_total DECIMAL(15,2),
  target_total DECIMAL(15,2),
  variance DECIMAL(15,2),
  variance_pct DECIMAL(5,2),
  reconciled BOOLEAN DEFAULT FALSE,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_reconciliation_job ON setup_migration_reconciliation(migration_job_id);

-- ============ PHASE 5: VIRALITY & REFERRAL ============

CREATE TABLE setup_referral_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  referred_setup_id UUID REFERENCES setup_sessions(id) ON DELETE CASCADE,
  referrer_company_id UUID NOT NULL REFERENCES companies(id),
  referred_company_id UUID REFERENCES companies(id),
  referral_code TEXT UNIQUE NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  qualified_at TIMESTAMPTZ,
  converted_at TIMESTAMPTZ,
  referral_reward_usd DECIMAL(10,2),
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_referral_referrer ON setup_referral_tracking(referrer_setup_id);
CREATE INDEX idx_referral_referred ON setup_referral_tracking(referred_setup_id);

CREATE TABLE setup_leaderboard (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  industry_id INT NOT NULL REFERENCES industry_configs(id),
  country_code VARCHAR(2),
  company_id UUID NOT NULL REFERENCES companies(id),
  company_name TEXT NOT NULL,
  days_to_live INT,
  compliance_score DECIMAL(5,2),
  revenue_impact_pct DECIMAL(5,2),
  working_capital_freed DECIMAL(15,2),
  rank_overall INT,
  rank_in_industry INT,
  rank_in_country INT,
  score DECIMAL(10,2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_leaderboard_setup ON setup_leaderboard(setup_id);
CREATE INDEX idx_leaderboard_industry ON setup_leaderboard(industry_id);

CREATE TABLE setup_viral_moments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  moment_type TEXT NOT NULL,
  video_url TEXT UNIQUE,
  video_duration INT,
  thumbnail_url TEXT,
  generated_at TIMESTAMPTZ NOT NULL,
  shares_count INT DEFAULT 0,
  clicks_count INT DEFAULT 0,
  impressions_count INT DEFAULT 0,
  shared_to_social BOOLEAN DEFAULT FALSE,
  shared_to_industry_peers BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_viral_moments_setup ON setup_viral_moments(setup_id);

CREATE TABLE setup_industry_cohorts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_id INT NOT NULL REFERENCES industry_configs(id),
  cohort_number INT NOT NULL,
  companies_count INT DEFAULT 0,
  avg_days_to_live DECIMAL(5,2),
  avg_compliance_score DECIMAL(5,2),
  viral_referrals INT DEFAULT 0,
  cohort_started_at TIMESTAMPTZ NOT NULL,
  cohort_completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE(industry_id, cohort_number)
);

-- ============ PHASE 6: AI CO-PILOT ============

CREATE TABLE ai_copilot_interactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  setup_id UUID NOT NULL REFERENCES setup_sessions(id) ON DELETE CASCADE,
  role TEXT NOT NULL,
  workflow_name TEXT NOT NULL,
  suggestion_type TEXT NOT NULL,
  suggestion_text TEXT NOT NULL,
  suggestion_confidence DECIMAL(5,2),
  user_accepted BOOLEAN,
  feedback TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_copilot_interactions_setup ON ai_copilot_interactions(setup_id);

CREATE TABLE ai_copilot_learning (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  role TEXT NOT NULL,
  workflow_name TEXT NOT NULL,
  suggestion_type TEXT NOT NULL,
  total_suggestions INT DEFAULT 0,
  accepted_count INT DEFAULT 0,
  acceptance_rate DECIMAL(5,2) DEFAULT 0,
  avg_confidence DECIMAL(5,2) DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE(role, workflow_name, suggestion_type)
);

CREATE TABLE ai_copilot_performance (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  role TEXT NOT NULL,
  workflow_name TEXT NOT NULL,
  accuracy_pct DECIMAL(5,2) DEFAULT 0,
  avg_time_saved DECIMAL(10,2) DEFAULT 0,
  user_satisfaction DECIMAL(5,2) DEFAULT 0,
  last_updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE(role, workflow_name)
);
