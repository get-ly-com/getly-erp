-- Migration 2410: Autonomous Execution Core Schema
-- Layer 2: Autonomous Execution (AI agents for pricing, inventory, payroll, compliance, marketing)
-- Creates core tables and infrastructure for autonomous decision-making

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_cron";

-- Create autonomous_execution schema
CREATE SCHEMA IF NOT EXISTS autonomous_execution;

-- ============================================================================
-- Table 1: execution_jobs
-- Tracks all autonomous execution jobs queued and executed
-- ============================================================================
CREATE TABLE autonomous_execution.execution_jobs (
  job_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_type TEXT NOT NULL CHECK (job_type IN (
    'pricing_optimization',
    'inventory_reorder',
    'payroll_calc',
    'compliance_filing',
    'marketing_campaign'
  )),
  confidence_score INTEGER NOT NULL CHECK (confidence_score >= 0 AND confidence_score <= 100),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'executing', 'completed', 'failed', 'rejected', 'overridden')),
  scheduled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  executed_at TIMESTAMPTZ,
  error_message TEXT,
  expected_cash_impact NUMERIC(15, 2),
  expected_arr_impact NUMERIC(15, 2),
  actual_cash_impact NUMERIC(15, 2),
  actual_arr_impact NUMERIC(15, 2),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Indexes for execution_jobs
CREATE INDEX idx_execution_jobs_tenant_id ON autonomous_execution.execution_jobs(tenant_id);
CREATE INDEX idx_execution_jobs_job_type ON autonomous_execution.execution_jobs(job_type);
CREATE INDEX idx_execution_jobs_status ON autonomous_execution.execution_jobs(status);
CREATE INDEX idx_execution_jobs_tenant_job_type ON autonomous_execution.execution_jobs(tenant_id, job_type);
CREATE INDEX idx_execution_jobs_tenant_status ON autonomous_execution.execution_jobs(tenant_id, status);
CREATE INDEX idx_execution_jobs_scheduled_at ON autonomous_execution.execution_jobs(scheduled_at);
CREATE INDEX idx_execution_jobs_confidence ON autonomous_execution.execution_jobs(confidence_score DESC);

-- ============================================================================
-- Table 2: execution_history
-- Detailed audit trail of all executed actions with impacts
-- ============================================================================
CREATE TABLE autonomous_execution.execution_history (
  history_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_id UUID NOT NULL REFERENCES autonomous_execution.execution_jobs(job_id) ON DELETE CASCADE,
  action_description TEXT NOT NULL,
  action_category TEXT NOT NULL,
  cash_impact NUMERIC(15, 2) NOT NULL DEFAULT 0,
  arr_impact NUMERIC(15, 2) NOT NULL DEFAULT 0,
  unit_impact INTEGER,
  result_status TEXT NOT NULL CHECK (result_status IN ('success', 'partial_success', 'failure')),
  executed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  execution_duration_ms INTEGER,
  affected_records_count INTEGER,
  rollback_available BOOLEAN DEFAULT TRUE,
  rollback_function_name TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Indexes for execution_history
CREATE INDEX idx_execution_history_tenant_id ON autonomous_execution.execution_history(tenant_id);
CREATE INDEX idx_execution_history_job_id ON autonomous_execution.execution_history(job_id);
CREATE INDEX idx_execution_history_executed_at ON autonomous_execution.execution_history(executed_at DESC);
CREATE INDEX idx_execution_history_tenant_executed ON autonomous_execution.execution_history(tenant_id, executed_at DESC);
CREATE INDEX idx_execution_history_action_category ON autonomous_execution.execution_history(action_category);

-- ============================================================================
-- Table 3: decision_confidence
-- Industry/job-type confidence metrics for autonomous decisions
-- ============================================================================
CREATE TABLE autonomous_execution.decision_confidence (
  confidence_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  job_type TEXT NOT NULL CHECK (job_type IN (
    'pricing_optimization',
    'inventory_reorder',
    'payroll_calc',
    'compliance_filing',
    'marketing_campaign'
  )),
  industry_code TEXT NOT NULL,
  total_executions INTEGER NOT NULL DEFAULT 0,
  successful_executions INTEGER NOT NULL DEFAULT 0,
  failed_executions INTEGER NOT NULL DEFAULT 0,
  avg_confidence NUMERIC(5, 2) NOT NULL DEFAULT 0.00 CHECK (avg_confidence >= 0 AND avg_confidence <= 100),
  success_rate NUMERIC(5, 2) NOT NULL DEFAULT 0.00 CHECK (success_rate >= 0 AND success_rate <= 100),
  false_positive_rate NUMERIC(5, 2) NOT NULL DEFAULT 0.00 CHECK (false_positive_rate >= 0 AND false_positive_rate <= 100),
  avg_cash_impact NUMERIC(15, 2),
  avg_arr_impact NUMERIC(15, 2),
  min_confidence_threshold INTEGER DEFAULT 85,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(job_type, industry_code)
);

-- Indexes for decision_confidence
CREATE INDEX idx_decision_confidence_job_type ON autonomous_execution.decision_confidence(job_type);
CREATE INDEX idx_decision_confidence_industry ON autonomous_execution.decision_confidence(industry_code);
CREATE INDEX idx_decision_confidence_success_rate ON autonomous_execution.decision_confidence(success_rate DESC);

-- ============================================================================
-- Table 4: auto_actions
-- Pending autonomous actions awaiting execution or override
-- ============================================================================
CREATE TABLE autonomous_execution.auto_actions (
  action_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_id UUID NOT NULL REFERENCES autonomous_execution.execution_jobs(job_id) ON DELETE CASCADE,
  action_type TEXT NOT NULL,
  action_description TEXT NOT NULL,
  action_payload JSONB,
  confidence_score INTEGER NOT NULL CHECK (confidence_score >= 0 AND confidence_score <= 100),
  auto_approved BOOLEAN NOT NULL DEFAULT FALSE,
  executed BOOLEAN NOT NULL DEFAULT FALSE,
  override_reason TEXT,
  overridden_by_user_id UUID,
  executed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Indexes for auto_actions
CREATE INDEX idx_auto_actions_tenant_id ON autonomous_execution.auto_actions(tenant_id);
CREATE INDEX idx_auto_actions_job_id ON autonomous_execution.auto_actions(job_id);
CREATE INDEX idx_auto_actions_auto_approved ON autonomous_execution.auto_actions(auto_approved);
CREATE INDEX idx_auto_actions_executed ON autonomous_execution.auto_actions(executed);
CREATE INDEX idx_auto_actions_tenant_executed ON autonomous_execution.auto_actions(tenant_id, executed);
CREATE INDEX idx_auto_actions_created_at ON autonomous_execution.auto_actions(created_at DESC);

-- ============================================================================
-- Table 5: execution_metrics (supporting)
-- Real-time metrics dashboard for autonomous execution performance
-- ============================================================================
CREATE TABLE autonomous_execution.execution_metrics (
  metric_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_type TEXT NOT NULL,
  metric_date DATE NOT NULL DEFAULT CURRENT_DATE,
  jobs_queued INTEGER DEFAULT 0,
  jobs_executed INTEGER DEFAULT 0,
  jobs_failed INTEGER DEFAULT 0,
  total_cash_impact NUMERIC(15, 2) DEFAULT 0,
  total_arr_impact NUMERIC(15, 2) DEFAULT 0,
  avg_execution_time_ms INTEGER,
  success_rate_pct NUMERIC(5, 2),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, job_type, metric_date)
);

-- Indexes for execution_metrics
CREATE INDEX idx_execution_metrics_tenant_id ON autonomous_execution.execution_metrics(tenant_id);
CREATE INDEX idx_execution_metrics_job_type ON autonomous_execution.execution_metrics(job_type);
CREATE INDEX idx_execution_metrics_metric_date ON autonomous_execution.execution_metrics(metric_date DESC);

-- ============================================================================
-- RLS Policies
-- ============================================================================
ALTER TABLE autonomous_execution.execution_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_execution.execution_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_execution.decision_confidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_execution.auto_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_execution.execution_metrics ENABLE ROW LEVEL SECURITY;

-- Policy: Users can only see their tenant's data
CREATE POLICY rls_execution_jobs_tenant ON autonomous_execution.execution_jobs
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (
    SELECT tenant_id FROM public.user_roles WHERE user_id = auth.uid()
  ));

CREATE POLICY rls_execution_history_tenant ON autonomous_execution.execution_history
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (
    SELECT tenant_id FROM public.user_roles WHERE user_id = auth.uid()
  ));

CREATE POLICY rls_auto_actions_tenant ON autonomous_execution.auto_actions
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (
    SELECT tenant_id FROM public.user_roles WHERE user_id = auth.uid()
  ));

CREATE POLICY rls_execution_metrics_tenant ON autonomous_execution.execution_metrics
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (
    SELECT tenant_id FROM public.user_roles WHERE user_id = auth.uid()
  ));

-- ============================================================================
-- Triggers
-- ============================================================================

-- Update updated_at timestamp
CREATE OR REPLACE FUNCTION autonomous_execution.update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_execution_jobs_updated_at
  BEFORE UPDATE ON autonomous_execution.execution_jobs
  FOR EACH ROW
  EXECUTE FUNCTION autonomous_execution.update_updated_at();

CREATE TRIGGER trigger_auto_actions_updated_at
  BEFORE UPDATE ON autonomous_execution.auto_actions
  FOR EACH ROW
  EXECUTE FUNCTION autonomous_execution.update_updated_at();

-- ============================================================================
-- Grants
-- ============================================================================
GRANT USAGE ON SCHEMA autonomous_execution TO authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA autonomous_execution TO authenticated;
GRANT INSERT, UPDATE ON autonomous_execution.auto_actions TO authenticated;
GRANT INSERT ON autonomous_execution.execution_jobs TO authenticated;

-- Service role (for pg_cron jobs)
GRANT ALL ON SCHEMA autonomous_execution TO service_role;
GRANT ALL ON ALL TABLES IN SCHEMA autonomous_execution TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA autonomous_execution TO service_role;

COMMIT;
