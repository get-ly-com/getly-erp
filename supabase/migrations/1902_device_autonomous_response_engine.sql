-- MIGRATION 1902: Autonomous Response Engine
-- Zero-touch workflow triggers based on device intelligence

CREATE TABLE device_intelligence.response_rule (
  id SERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  -- Rule identity
  rule_name TEXT NOT NULL,
  rule_description TEXT,
  trade_id SMALLINT NOT NULL,
  tenant_id UUID,

  -- Trigger condition
  trigger_event TEXT NOT NULL, -- 'shrink_detected', 'fraud_detected', 'downtime_predicted', 'compliance_gap'
  trigger_threshold NUMERIC(15,2), -- e.g., shrink > $500
  confidence_min NUMERIC(5,2) DEFAULT 85.0,

  -- Response actions (array of sequential steps)
  response_actions JSONB NOT NULL, -- e.g., [{action: 'create_case', type: 'investigation'}, {action: 'notify_user'}]

  -- Escalation rules
  escalation_step_1_hours INT DEFAULT 24,
  escalation_step_2_hours INT DEFAULT 72,
  escalation_to_role TEXT, -- 'manager', 'director', 'cfo'

  -- Status & control
  is_enabled BOOLEAN DEFAULT TRUE,
  is_automatic BOOLEAN DEFAULT TRUE, -- if FALSE, requires manual approval

  -- Revenue tracking
  expected_recovery_rate NUMERIC(5,2),
  platform_commission_percent NUMERIC(5,2),

  CONSTRAINT response_rule_commission CHECK (platform_commission_percent >= 5 AND platform_commission_percent <= 25)
);

CREATE INDEX idx_response_rule_trade ON device_intelligence.response_rule(trade_id) WHERE is_enabled = TRUE;
CREATE INDEX idx_response_rule_trigger ON device_intelligence.response_rule(trigger_event);

-- Executed responses (audit trail of actions taken)
CREATE TABLE device_intelligence.executed_response (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,

  -- Which rule triggered
  response_rule_id INT REFERENCES device_intelligence.response_rule(id),
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),

  -- Execution details
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,

  -- Actions taken
  actions_executed JSONB NOT NULL, -- [{action: 'create_case', case_id: '...', status: 'success'}, ...]

  -- Outcomes
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'failed', 'escalated'
  success_count INT DEFAULT 0,
  failed_count INT DEFAULT 0,
  error_messages TEXT[],

  -- Cross-module integration
  external_case_id TEXT, -- e.g., insurance claim ID, investigation case ID
  external_reference JSONB, -- links to other modules

  -- Timing
  completed_at TIMESTAMP WITH TIME ZONE,
  escalated_at TIMESTAMP WITH TIME ZONE,

  -- Recovery tracking
  value_recovered NUMERIC(15,2),
  recovery_verified_at TIMESTAMP WITH TIME ZONE
);

CREATE INDEX idx_executed_response_tenant ON device_intelligence.executed_response(tenant_id, created_at DESC);
CREATE INDEX idx_executed_response_status ON device_intelligence.executed_response(status) WHERE status IN ('pending', 'in_progress', 'escalated');
CREATE INDEX idx_executed_response_device_event ON device_intelligence.executed_response(device_event_id);

-- Action queue (pending async actions)
CREATE TABLE device_intelligence.response_action_queue (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  -- Relationship
  executed_response_id BIGINT REFERENCES device_intelligence.executed_response(id),
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),

  -- Action to execute
  action_type TEXT NOT NULL, -- 'create_investigation_case', 'file_insurance_claim', 'notify_field_service', 'update_inventory'
  action_params JSONB NOT NULL,

  -- Timing
  scheduled_for TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  attempted_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,

  -- Retry logic
  retry_count INT DEFAULT 0,
  max_retries INT DEFAULT 3,
  next_retry_at TIMESTAMP WITH TIME ZONE,

  -- Status & errors
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'failed', 'failed_max_retries'
  error_message TEXT,

  -- Result
  result_external_id TEXT, -- e.g., case_id, claim_id, order_id
  result_data JSONB,

  CONSTRAINT queue_max_retries_check CHECK (retry_count <= max_retries)
);

CREATE INDEX idx_response_action_queue_status ON device_intelligence.response_action_queue(status) WHERE status IN ('pending', 'in_progress');
CREATE INDEX idx_response_action_queue_scheduled ON device_intelligence.response_action_queue(scheduled_for) WHERE status = 'pending';
CREATE INDEX idx_response_action_queue_executed_response ON device_intelligence.executed_response_id;

-- ============================================================================
-- DEFAULT RESPONSE RULES (Template configurations)
-- ============================================================================

CREATE TABLE device_intelligence.response_rule_templates (
  id SERIAL PRIMARY KEY,

  -- Which industries use this
  applicable_trades SMALLINT[] NOT NULL,

  -- Rule template
  trigger_event TEXT NOT NULL,
  trigger_threshold NUMERIC(15,2),
  response_actions JSONB NOT NULL,

  -- Metadata
  rule_name TEXT,
  description TEXT,
  platform_commission_percent NUMERIC(5,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- ============================================================================
-- ESCALATION TRACKING
-- ============================================================================

CREATE TABLE device_intelligence.response_escalation (
  id SERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  -- Which response is escalated
  executed_response_id BIGINT REFERENCES device_intelligence.executed_response(id),

  -- Escalation path
  current_level INT DEFAULT 1, -- 1 = manager, 2 = director, 3 = cfo
  escalated_to_user_id UUID,
  escalated_to_role TEXT,

  -- Deadline
  resolution_deadline TIMESTAMP WITH TIME ZONE,

  -- Resolution
  resolved_at TIMESTAMP WITH TIME ZONE,
  resolution_notes TEXT,

  -- Status
  status TEXT DEFAULT 'pending' -- 'pending', 'acknowledged', 'resolved'
);

CREATE INDEX idx_escalation_status ON device_intelligence.response_escalation(status) WHERE status = 'pending';

-- ============================================================================
-- RPC: Execute Response (called by background job)
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.execute_response_rule(
  p_rule_id INT,
  p_device_event_id BIGINT
)
RETURNS TABLE(
  executed_response_id BIGINT,
  actions_queued INT,
  status TEXT
) AS $$
DECLARE
  v_executed_response_id BIGINT;
  v_rule RECORD;
  v_actions JSONB;
  v_action_count INT := 0;
BEGIN
  -- Get rule configuration
  SELECT * INTO v_rule FROM device_intelligence.response_rule WHERE id = p_rule_id;
  IF NOT FOUND THEN
    RETURN QUERY SELECT NULL::BIGINT, 0, 'Rule not found'::TEXT;
    RETURN;
  END IF;

  -- Create executed response record
  INSERT INTO device_intelligence.executed_response(
    response_rule_id,
    device_event_id,
    tenant_id,
    trade_id,
    actions_executed,
    status
  ) SELECT
    p_rule_id,
    p_device_event_id,
    de.tenant_id,
    de.trade_id,
    v_rule.response_actions,
    'in_progress'
  FROM device_intelligence.device_events de
  WHERE de.id = p_device_event_id
  RETURNING id INTO v_executed_response_id;

  -- Queue each action
  v_actions := v_rule.response_actions;
  FOR i IN 0..jsonb_array_length(v_actions) - 1 LOOP
    INSERT INTO device_intelligence.response_action_queue(
      executed_response_id,
      device_event_id,
      action_type,
      action_params,
      status
    ) VALUES (
      v_executed_response_id,
      p_device_event_id,
      v_actions->i->>'action',
      v_actions->i->'params',
      'pending'
    );
    v_action_count := v_action_count + 1;
  END LOOP;

  RETURN QUERY SELECT v_executed_response_id, v_action_count, 'queued'::TEXT;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- REALTIME SUBSCRIPTIONS
-- ============================================================================

ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.executed_response;
ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.response_action_queue;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT SELECT ON device_intelligence.response_rule TO authenticated;
GRANT SELECT ON device_intelligence.executed_response TO authenticated;
GRANT SELECT ON device_intelligence.response_escalation TO authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA device_intelligence TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA device_intelligence TO service_role;

COMMENT ON TABLE device_intelligence.response_rule IS 'Zero-touch automation rules - trigger workflows based on device events';
COMMENT ON TABLE device_intelligence.executed_response IS 'Audit trail of all automated responses executed';
COMMENT ON TABLE device_intelligence.response_action_queue IS 'Async action queue - cross-module workflow triggers';
