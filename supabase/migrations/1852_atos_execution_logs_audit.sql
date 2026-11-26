-- ATOS Phase 1: Execution Logs & Audit Trail
-- Migration 1852: Detailed logging of every autonomous action execution

CREATE TABLE IF NOT EXISTS core.atos_execution_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,
  decision_id uuid NOT NULL REFERENCES core.atos_autonomous_decisions(id) ON DELETE CASCADE,

  -- Execution Details
  execution_type text NOT NULL,
  target_system text NOT NULL,

  CONSTRAINT valid_execution_type CHECK (execution_type IN (
    'api_call', 'db_insert', 'db_update', 'email_send', 'sms_send',
    'webhook_trigger', 'third_party_api', 'file_creation', 'approval_workflow'
  )),

  CONSTRAINT valid_target_system CHECK (target_system IN (
    'supabase', 'stripe', 'twilio', 'sendgrid', 'slack', 'external_api',
    'crm', 'accounting', 'payroll', 'email_service', 'sms_service'
  )),

  -- Request/Response
  request_data jsonb,
  response_data jsonb,

  -- Status
  status text NOT NULL DEFAULT 'pending',
  error_message text,
  error_code text,

  CONSTRAINT valid_exec_status CHECK (status IN (
    'success', 'failed', 'retry', 'pending', 'timeout', 'cancelled'
  )),

  -- Retry Logic
  retry_count int DEFAULT 0,
  max_retries int DEFAULT 3,
  next_retry_at timestamp WITH TIME ZONE,

  -- Timing
  request_sent_at timestamp WITH TIME ZONE,
  response_received_at timestamp WITH TIME ZONE,
  execution_duration_ms int,

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_execution_logs_decision
  ON core.atos_execution_logs(decision_id);

CREATE INDEX IF NOT EXISTS idx_execution_logs_status
  ON core.atos_execution_logs(status)
  WHERE status IN ('failed', 'retry', 'pending');

CREATE INDEX IF NOT EXISTS idx_execution_logs_tenant_created
  ON core.atos_execution_logs(tenant_id, created_at DESC);

ALTER TABLE core.atos_execution_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY execution_logs_tenant_isolation
  ON core.atos_execution_logs
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_execution_logs IS 'ATOS execution audit log: Every API call, database operation, email, webhook triggered by autonomous decisions is logged here.';


-- AI Reasoning & Decision Logic Log
CREATE TABLE IF NOT EXISTS core.atos_ai_reasoning_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  decision_id uuid NOT NULL REFERENCES core.atos_autonomous_decisions(id) ON DELETE CASCADE,

  -- AI Model Info
  model_version text NOT NULL,
  model_type text NOT NULL,

  CONSTRAINT valid_model_type CHECK (model_type IN ('rule_engine', 'ml_model', 'llm', 'hybrid')),

  -- Reasoning Chain
  model_reasoning text NOT NULL,
  thinking_process jsonb,

  -- Facts & Rules Used
  facts_used jsonb,
  rules_applied jsonb,
  constraints_checked jsonb,

  -- Alternative Options Considered
  alternatives_json jsonb, -- [{option, reasoning, score, why_rejected}]

  -- Confidence Breakdown
  confidence_factors jsonb, -- {"data_quality": 0.95, "rule_certainty": 0.90, ...}

  -- Metadata
  created_at timestamp WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_reasoning_logs_decision
  ON core.atos_ai_reasoning_logs(decision_id);

ALTER TABLE core.atos_ai_reasoning_logs ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_ai_reasoning_logs IS 'ATOS AI reasoning transparency: Full chain-of-thought for every autonomous decision, for auditability and "why?" queries.';
