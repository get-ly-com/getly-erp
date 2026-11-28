-- Migration 1670: Automation Executions and Error Handling
-- Logs of every workflow execution, results, errors, and retry behavior

CREATE TYPE automation.execution_status AS ENUM (
  'triggered',
  'in_progress',
  'completed_success',
  'completed_partial',
  'failed',
  'failed_retrying',
  'failed_max_retries',
  'cancelled',
  'paused_for_approval'
);

CREATE TYPE automation.execution_error_type AS ENUM (
  'condition_check_failed',
  'action_execution_failed',
  'approval_denied',
  'approval_timeout',
  'rate_limit_exceeded',
  'timeout',
  'invalid_data',
  'recipient_invalid',
  'template_not_found',
  'external_service_error',
  'unknown_error'
);

-- Automation Executions: logs of every workflow execution
CREATE TABLE automation.automation_executions (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  workflow_id BIGINT NOT NULL REFERENCES automation.automation_workflows(id) ON DELETE CASCADE,

  -- Trigger that caused this execution
  trigger_event automation.trigger_event_type NOT NULL,
  triggered_by UUID REFERENCES auth.users(id) ON DELETE SET NULL, -- NULL if system-triggered
  triggered_at TIMESTAMP DEFAULT now(),

  -- Data that triggered the workflow
  trigger_data_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  -- {invoice_id: 123, days_overdue: 35, customer_id: 456, ...}

  -- Execution tracking
  status automation.execution_status DEFAULT 'triggered',
  started_at TIMESTAMP,
  completed_at TIMESTAMP,
  total_duration_ms INT,

  -- Condition evaluation
  conditions_met BOOLEAN,
  condition_check_started_at TIMESTAMP,
  condition_check_completed_at TIMESTAMP,
  condition_check_details_json JSONB DEFAULT '{}'::jsonb,

  -- Actions executed (array of action execution records)
  actions_executed_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- [{action_index: 0, type: 'send_email', status: 'success', result: {...}, duration_ms: 500}, ...]
  actions_succeeded INT DEFAULT 0,
  actions_failed INT DEFAULT 0,

  -- Approval tracking (if approval was required)
  requires_approval BOOLEAN DEFAULT false,
  approval_requested_at TIMESTAMP,
  approval_path TEXT[],
  approval_status TEXT, -- 'pending', 'approved', 'denied'
  approved_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  approved_at TIMESTAMP,
  approval_timeout_at TIMESTAMP,

  -- Error tracking and retry logic
  error_occurred BOOLEAN DEFAULT false,
  error_type automation.execution_error_type,
  error_message TEXT,
  error_details_json JSONB,

  -- Retry information
  retry_count INT DEFAULT 0,
  max_retries INT DEFAULT 3,
  next_retry_at TIMESTAMP,
  retry_errors_json JSONB DEFAULT '[]'::jsonb,
  -- [{retry_num: 1, error: '...', attempted_at: '...'}, ...]

  -- Rollback information
  rollback_executed BOOLEAN DEFAULT false,
  rollback_started_at TIMESTAMP,
  rollback_completed_at TIMESTAMP,
  rollback_details_json JSONB,

  -- Related entity IDs
  invoice_id BIGINT,
  payment_id BIGINT,
  order_id BIGINT,
  customer_id BIGINT,
  entity_reference TEXT, -- For other entity types

  -- Idempotency
  idempotency_key TEXT UNIQUE,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_executions_workflow_id ON automation.automation_executions(workflow_id);
CREATE INDEX idx_executions_tenant_id ON automation.automation_executions(tenant_id);
CREATE INDEX idx_executions_status ON automation.automation_executions(tenant_id, status);
CREATE INDEX idx_executions_triggered_at ON automation.automation_executions(tenant_id, triggered_at DESC);
CREATE INDEX idx_executions_error_occurred ON automation.automation_executions(tenant_id, error_occurred)
  WHERE error_occurred = true;
CREATE INDEX idx_executions_requires_retry ON automation.automation_executions(workflow_id, next_retry_at)
  WHERE next_retry_at IS NOT NULL AND next_retry_at <= now();

-- Enable RLS
ALTER TABLE automation.automation_executions ENABLE ROW LEVEL SECURITY;

-- Policies: users can only see their own tenant's executions
CREATE POLICY "executions_tenant_isolation" ON automation.automation_executions
  FOR SELECT USING (tenant_id = auth.jwt() ->> 'tenant_id'::text OR auth.jwt() ->> 'role'::text = 'admin');

-- Grant permissions
GRANT SELECT ON automation.automation_executions TO authenticated;

-- Function to record execution start
CREATE OR REPLACE FUNCTION automation.start_execution(
  p_workflow_id BIGINT,
  p_trigger_event automation.trigger_event_type,
  p_trigger_data JSONB,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS BIGINT AS $$
DECLARE
  v_execution_id BIGINT;
  v_requires_approval BOOLEAN;
BEGIN
  -- Get workflow approval requirement
  SELECT approval_required INTO v_requires_approval
  FROM automation.automation_workflows
  WHERE id = p_workflow_id;

  INSERT INTO automation.automation_executions (
    tenant_id,
    workflow_id,
    trigger_event,
    triggered_by,
    trigger_data_json,
    status,
    started_at,
    requires_approval,
    approval_status,
    idempotency_key
  )
  SELECT
    w.tenant_id,
    p_workflow_id,
    p_trigger_event,
    auth.uid(),
    p_trigger_data,
    'in_progress'::automation.execution_status,
    now(),
    v_requires_approval,
    CASE WHEN v_requires_approval THEN 'pending' ELSE 'not_required' END,
    p_idempotency_key
  FROM automation.automation_workflows w
  WHERE w.id = p_workflow_id
  RETURNING id INTO v_execution_id;

  RETURN v_execution_id;
END;
$$ LANGUAGE plpgsql;

-- Function to record execution completion
CREATE OR REPLACE FUNCTION automation.complete_execution(
  p_execution_id BIGINT,
  p_actions_executed JSONB,
  p_error_type automation.execution_error_type DEFAULT NULL,
  p_error_msg TEXT DEFAULT NULL
)
RETURNS VOID AS $$
DECLARE
  v_success BOOLEAN;
BEGIN
  v_success := p_error_type IS NULL;

  UPDATE automation.automation_executions
  SET
    status = CASE
      WHEN v_success THEN 'completed_success'::automation.execution_status
      ELSE 'failed'::automation.execution_status
    END,
    completed_at = now(),
    total_duration_ms = EXTRACT(EPOCH FROM (now() - started_at))::INT * 1000,
    actions_executed_json = p_actions_executed,
    error_occurred = NOT v_success,
    error_type = p_error_type,
    error_message = p_error_msg,
    updated_at = now()
  WHERE id = p_execution_id;
END;
$$ LANGUAGE plpgsql;

-- Function to schedule retry
CREATE OR REPLACE FUNCTION automation.schedule_retry(
  p_execution_id BIGINT,
  p_retry_delay_seconds INT DEFAULT 300,
  p_error_msg TEXT DEFAULT NULL
)
RETURNS VOID AS $$
DECLARE
  v_max_retries INT;
  v_current_retry_count INT;
BEGIN
  SELECT max_retries, retry_count
  INTO v_max_retries, v_current_retry_count
  FROM automation.automation_executions
  WHERE id = p_execution_id;

  IF v_current_retry_count >= v_max_retries THEN
    -- Max retries exceeded
    UPDATE automation.automation_executions
    SET
      status = 'failed_max_retries'::automation.execution_status,
      updated_at = now()
    WHERE id = p_execution_id;
  ELSE
    -- Schedule next retry
    UPDATE automation.automation_executions
    SET
      status = 'failed_retrying'::automation.execution_status,
      retry_count = retry_count + 1,
      next_retry_at = now() + (p_retry_delay_seconds || ' seconds')::INTERVAL,
      retry_errors_json = retry_errors_json || jsonb_build_array(
        jsonb_build_object(
          'retry_num', retry_count + 1,
          'error', p_error_msg,
          'attempted_at', now()
        )
      ),
      updated_at = now()
    WHERE id = p_execution_id;
  END IF;
END;
$$ LANGUAGE plpgsql;

-- Function to get execution statistics for a workflow
CREATE OR REPLACE FUNCTION automation.get_execution_stats(
  p_workflow_id BIGINT,
  p_days_back INT DEFAULT 30
)
RETURNS TABLE (
  total_executions INT,
  successful_executions INT,
  failed_executions INT,
  partial_executions INT,
  success_rate NUMERIC,
  avg_duration_ms INT,
  errors_last_24h INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COUNT(*)::INT,
    COUNT(*) FILTER (WHERE status = 'completed_success')::INT,
    COUNT(*) FILTER (WHERE status = 'failed' OR status = 'failed_max_retries')::INT,
    COUNT(*) FILTER (WHERE status = 'completed_partial')::INT,
    (COUNT(*) FILTER (WHERE status = 'completed_success')::NUMERIC /
     NULLIF(COUNT(*), 0))::NUMERIC,
    AVG(total_duration_ms)::INT,
    COUNT(*) FILTER (WHERE error_occurred = true
                   AND triggered_at > now() - '24 hours'::INTERVAL)::INT
  FROM automation.automation_executions
  WHERE workflow_id = p_workflow_id
    AND triggered_at > now() - (p_days_back || ' days')::INTERVAL;
END;
$$ LANGUAGE plpgsql;

-- Function to handle execution failures and alerts
CREATE OR REPLACE FUNCTION automation.handle_execution_failure(
  p_execution_id BIGINT,
  p_error_type automation.execution_error_type,
  p_error_msg TEXT
)
RETURNS VOID AS $$
DECLARE
  v_max_retries INT;
  v_retry_count INT;
  v_workflow_id BIGINT;
BEGIN
  SELECT workflow_id, max_retries, retry_count
  INTO v_workflow_id, v_max_retries, v_retry_count
  FROM automation.automation_executions
  WHERE id = p_execution_id;

  -- Try retry if under max
  IF v_retry_count < v_max_retries THEN
    PERFORM automation.schedule_retry(p_execution_id, 300, p_error_msg);
  ELSE
    -- Mark as failed
    UPDATE automation.automation_executions
    SET
      status = 'failed_max_retries'::automation.execution_status,
      error_type = p_error_type,
      error_message = p_error_msg,
      updated_at = now()
    WHERE id = p_execution_id;

    -- Audit the failure
    PERFORM automation.audit_workflow_change(
      v_workflow_id,
      auth.uid(),
      'execution_failed'::automation.audit_change_type,
      'error_type',
      NULL,
      to_jsonb(p_error_type),
      p_error_msg
    );
  END IF;
END;
$$ LANGUAGE plpgsql;

-- Add foreign key constraint from audit table to executions
ALTER TABLE automation.automation_audit
  ADD CONSTRAINT fk_audit_execution
  FOREIGN KEY (related_execution_id)
  REFERENCES automation.automation_executions(id) ON DELETE SET NULL;

-- Comment on table
COMMENT ON TABLE automation.automation_executions IS 'Log of every workflow execution: triggers, actions executed, results, errors, and retry behavior. Complete audit trail of automation activity.';
COMMENT ON COLUMN automation.automation_executions.trigger_data_json IS 'Data from the trigger event: invoice_id, days_overdue, customer info, etc.';
COMMENT ON COLUMN automation.automation_executions.actions_executed_json IS 'Array of actions that executed: [{index, type, status, result, duration_ms}, ...].';
COMMENT ON COLUMN automation.automation_executions.idempotency_key IS 'Prevents duplicate execution if same trigger fires multiple times.';
