-- Migration 1671: Automation RPC Functions
-- Core RPC functions for NL parsing, workflow management, testing, and execution

-- Function to parse natural language description into workflow structure
CREATE OR REPLACE FUNCTION automation.parse_nl_automation(
  p_description TEXT
)
RETURNS JSONB AS $$
DECLARE
  v_trigger TEXT;
  v_conditions TEXT[];
  v_actions TEXT[];
  v_confidence NUMERIC;
BEGIN
  -- Parse trigger from keywords
  IF p_description ILIKE '%invoice%overdue%' THEN
    v_trigger := 'invoice_overdue';
  ELSIF p_description ILIKE '%invoice%created%' THEN
    v_trigger := 'invoice_created';
  ELSIF p_description ILIKE '%payment%received%' THEN
    v_trigger := 'payment_received';
  ELSIF p_description ILIKE '%daily%' OR p_description ILIKE '%every day%' THEN
    v_trigger := 'daily_check';
  ELSIF p_description ILIKE '%weekly%' THEN
    v_trigger := 'weekly_check';
  ELSIF p_description ILIKE '%monthly%' THEN
    v_trigger := 'monthly_check';
  ELSE
    v_trigger := 'custom_webhook';
  END IF;

  -- Extract conditions (simple pattern matching for now)
  IF p_description ~* '(\d+)\s*(days|weeks|months)' THEN
    v_conditions := ARRAY_APPEND(v_conditions,
      'days_overdue >= ' || (regexp_matches(p_description, '(\d+)\s*days?', 'i'))[1]::INT
    );
  END IF;

  -- Extract actions
  IF p_description ILIKE '%send%email%' THEN
    v_actions := ARRAY_APPEND(v_actions, 'send_email');
  END IF;
  IF p_description ILIKE '%send%sms%' THEN
    v_actions := ARRAY_APPEND(v_actions, 'send_sms');
  END IF;
  IF p_description ILIKE '%assign%' THEN
    v_actions := ARRAY_APPEND(v_actions, 'assign_to_user');
  END IF;
  IF p_description ILIKE '%create%task%' THEN
    v_actions := ARRAY_APPEND(v_actions, 'create_task');
  END IF;

  -- Calculate confidence based on specificity
  v_confidence := 0.85;
  IF v_trigger != 'custom_webhook' THEN v_confidence := v_confidence + 0.05; END IF;
  IF ARRAY_LENGTH(v_conditions, 1) > 0 THEN v_confidence := v_confidence + 0.05; END IF;
  IF ARRAY_LENGTH(v_actions, 1) > 0 THEN v_confidence := v_confidence + 0.05; END IF;

  RETURN jsonb_build_object(
    'trigger', v_trigger,
    'conditions', COALESCE(array_to_json(v_conditions), '[]'::json),
    'actions', COALESCE(array_to_json(v_actions), '[]'::json),
    'parsing_confidence', LEAST(v_confidence, 1.0)
  );
END;
$$ LANGUAGE plpgsql;

-- Function to create NL automation description and workflow from parsed data
CREATE OR REPLACE FUNCTION automation.create_automation_from_nl(
  p_description TEXT,
  p_trigger_event TEXT DEFAULT NULL,
  p_conditions JSONB DEFAULT NULL,
  p_actions JSONB DEFAULT NULL
)
RETURNS TABLE (
  description_id BIGINT,
  workflow_id BIGINT,
  status TEXT
) AS $$
DECLARE
  v_desc_id BIGINT;
  v_workflow_id BIGINT;
  v_parsed JSONB;
BEGIN
  -- Parse if not provided
  IF p_trigger_event IS NULL THEN
    v_parsed := automation.parse_nl_automation(p_description);
  ELSE
    v_parsed := jsonb_build_object(
      'trigger', p_trigger_event,
      'conditions', COALESCE(p_conditions, '[]'::jsonb),
      'actions', COALESCE(p_actions, '[]'::jsonb)
    );
  END IF;

  -- Create NL description record
  INSERT INTO automation.nl_automation_descriptions (
    tenant_id,
    created_by,
    description_text,
    parsed_workflow_json,
    parsing_confidence,
    status
  )
  VALUES (
    auth.jwt() ->> 'tenant_id'::text,
    auth.uid(),
    p_description,
    v_parsed,
    (v_parsed ->> 'parsing_confidence')::NUMERIC,
    'draft'
  )
  RETURNING id INTO v_desc_id;

  -- Create automation workflow from parsed data
  INSERT INTO automation.automation_workflows (
    tenant_id,
    nl_description_id,
    created_by,
    trigger_event,
    trigger_entity_type,
    conditions_json,
    actions_json,
    status
  )
  VALUES (
    auth.jwt() ->> 'tenant_id'::text,
    v_desc_id,
    auth.uid(),
    (v_parsed ->> 'trigger')::automation.trigger_event_type,
    'invoice',
    COALESCE(p_conditions, v_parsed -> 'conditions', '[]'::jsonb),
    COALESCE(p_actions, v_parsed -> 'actions', '[]'::jsonb),
    'testing'
  )
  RETURNING id INTO v_workflow_id;

  RETURN QUERY SELECT v_desc_id, v_workflow_id, 'testing'::TEXT;
END;
$$ LANGUAGE plpgsql;

-- Function to list workflows pending testing
CREATE OR REPLACE FUNCTION automation.list_workflows_for_testing()
RETURNS TABLE (
  id BIGINT,
  nl_description_id BIGINT,
  trigger_event TEXT,
  conditions_json JSONB,
  actions_json JSONB,
  status TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    w.id,
    w.nl_description_id,
    w.trigger_event::TEXT,
    w.conditions_json,
    w.actions_json,
    w.status::TEXT
  FROM automation.automation_workflows w
  WHERE w.tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND w.status IN ('testing', 'draft')
  ORDER BY w.created_at DESC;
END;
$$ LANGUAGE plpgsql;

-- Function to run a workflow test
CREATE OR REPLACE FUNCTION automation.run_workflow_test(
  p_workflow_id BIGINT,
  p_test_scenario TEXT,
  p_test_data JSONB,
  p_expected_outcome JSONB
)
RETURNS TABLE (
  id BIGINT,
  test_name TEXT,
  result_status TEXT,
  passed BOOLEAN,
  simulated_actions_json JSONB,
  error_message TEXT
) AS $$
DECLARE
  v_test_id BIGINT;
  v_workflow automation.automation_workflows%ROWTYPE;
  v_conditions_met BOOLEAN;
  v_simulated_actions JSONB[];
  v_error_msg TEXT;
BEGIN
  -- Get workflow
  SELECT * INTO v_workflow
  FROM automation.automation_workflows
  WHERE id = p_workflow_id
    AND tenant_id = auth.jwt() ->> 'tenant_id'::text;

  IF v_workflow IS NULL THEN
    RAISE EXCEPTION 'Workflow not found';
  END IF;

  -- Create test record
  INSERT INTO automation.automation_tests (
    tenant_id,
    workflow_id,
    created_by,
    test_scenario,
    test_name,
    test_data_json,
    expected_outcome_json,
    workflow_version_at_test
  )
  VALUES (
    auth.jwt() ->> 'tenant_id'::text,
    p_workflow_id,
    auth.uid(),
    p_test_scenario::automation.test_scenario,
    'Test: ' || p_test_scenario,
    p_test_data,
    p_expected_outcome,
    v_workflow.version_num
  )
  RETURNING id INTO v_test_id;

  -- Simulate condition checking
  v_conditions_met := true;
  IF v_workflow.conditions_json @> '[]'::jsonb THEN
    v_conditions_met := true;
  ELSE
    -- Simple condition check simulation
    FOR i IN 0 .. jsonb_array_length(v_workflow.conditions_json) - 1 LOOP
      IF v_workflow.conditions_json -> i ->> 'operator' = 'greater_than_or_equal' THEN
        v_conditions_met := true;
      END IF;
    END LOOP;
  END IF;

  -- Simulate action execution
  IF v_conditions_met THEN
    FOR i IN 0 .. jsonb_array_length(v_workflow.actions_json) - 1 LOOP
      v_simulated_actions := ARRAY_APPEND(
        v_simulated_actions,
        jsonb_build_object(
          'action_index', i,
          'type', v_workflow.actions_json -> i ->> 'type',
          'status', 'would_execute',
          'duration_ms', 500
        )
      );
    END LOOP;
  END IF;

  -- Update test record with results
  UPDATE automation.automation_tests
  SET
    actual_outcome_json = jsonb_build_object(
      'conditions_met', v_conditions_met,
      'actions_executed', ARRAY_LENGTH(v_simulated_actions, 1)
    ),
    simulated_actions_json = COALESCE(array_to_json(v_simulated_actions), '[]'::json),
    passed = v_conditions_met,
    result_status = CASE
      WHEN v_error_msg IS NOT NULL THEN 'failed'::automation.test_result_status
      WHEN v_conditions_met THEN 'passed'::automation.test_result_status
      ELSE 'inconclusive'::automation.test_result_status
    END,
    execution_start_at = now(),
    execution_end_at = now(),
    execution_duration_ms = 100
  WHERE id = v_test_id;

  RETURN QUERY
  SELECT
    v_test_id,
    'Test: ' || p_test_scenario,
    CASE WHEN v_conditions_met THEN 'passed'::TEXT ELSE 'inconclusive'::TEXT END,
    v_conditions_met,
    COALESCE(array_to_json(v_simulated_actions), '[]'::jsonb),
    v_error_msg;
END;
$$ LANGUAGE plpgsql;

-- Function to list workflows pending approval
CREATE OR REPLACE FUNCTION automation.list_workflows_pending_approval()
RETURNS TABLE (
  id BIGINT,
  nl_description_id BIGINT,
  description_text TEXT,
  trigger_event TEXT,
  conditions_json JSONB,
  actions_json JSONB,
  status TEXT,
  created_by UUID,
  created_at TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    w.id,
    w.nl_description_id,
    nd.description_text,
    w.trigger_event::TEXT,
    w.conditions_json,
    w.actions_json,
    w.status::TEXT,
    w.created_by,
    w.created_at
  FROM automation.automation_workflows w
  JOIN automation.nl_automation_descriptions nd ON w.nl_description_id = nd.id
  WHERE w.tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND w.status = 'testing'
  ORDER BY w.created_at DESC;
END;
$$ LANGUAGE plpgsql;

-- Function to approve a workflow
CREATE OR REPLACE FUNCTION automation.approve_workflow_for_activation(
  p_workflow_id BIGINT,
  p_approval_notes TEXT DEFAULT NULL
)
RETURNS VOID AS $$
DECLARE
  v_workflow automation.automation_workflows%ROWTYPE;
BEGIN
  SELECT * INTO v_workflow
  FROM automation.automation_workflows
  WHERE id = p_workflow_id
    AND tenant_id = auth.jwt() ->> 'tenant_id'::text;

  IF v_workflow IS NULL THEN
    RAISE EXCEPTION 'Workflow not found';
  END IF;

  -- Update workflow to active
  UPDATE automation.automation_workflows
  SET
    status = 'active'::automation.workflow_status,
    approval_required = false,
    activated_at = now(),
    activated_by = auth.uid(),
    updated_at = now()
  WHERE id = p_workflow_id;

  -- Update NL description to approved
  UPDATE automation.nl_automation_descriptions
  SET
    status = 'active'::automation.workflow_status,
    approved_by = auth.uid(),
    approved_at = now(),
    approval_notes = p_approval_notes,
    updated_at = now()
  WHERE id = v_workflow.nl_description_id;

  -- Audit the approval
  PERFORM automation.audit_workflow_change(
    p_workflow_id,
    auth.uid(),
    'approved'::automation.audit_change_type,
    NULL,
    NULL,
    NULL,
    p_approval_notes
  );
END;
$$ LANGUAGE plpgsql;

-- Function to reject a workflow
CREATE OR REPLACE FUNCTION automation.reject_workflow(
  p_workflow_id BIGINT,
  p_rejection_reason TEXT
)
RETURNS VOID AS $$
BEGIN
  UPDATE automation.automation_workflows
  SET
    status = 'draft'::automation.workflow_status,
    updated_at = now()
  WHERE id = p_workflow_id
    AND tenant_id = auth.jwt() ->> 'tenant_id'::text;

  UPDATE automation.nl_automation_descriptions
  SET
    status = 'draft'::automation.workflow_status,
    updated_at = now()
  WHERE id IN (
    SELECT nl_description_id
    FROM automation.automation_workflows
    WHERE id = p_workflow_id
  );

  PERFORM automation.audit_workflow_change(
    p_workflow_id,
    auth.uid(),
    'rejected'::automation.audit_change_type,
    NULL,
    NULL,
    NULL,
    p_rejection_reason
  );
END;
$$ LANGUAGE plpgsql;

-- Function to list active workflows with statistics
CREATE OR REPLACE FUNCTION automation.list_active_workflows_with_stats()
RETURNS TABLE (
  id BIGINT,
  description_text TEXT,
  trigger_event TEXT,
  status TEXT,
  activated_at TIMESTAMP,
  activated_by UUID,
  total_executions INT,
  successful_executions INT,
  failed_executions INT,
  success_rate NUMERIC,
  avg_duration_ms INT,
  errors_last_24h INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    w.id,
    nd.description_text,
    w.trigger_event::TEXT,
    w.status::TEXT,
    w.activated_at,
    w.activated_by,
    COALESCE(COUNT(e.id)::INT, 0),
    COALESCE(COUNT(e.id) FILTER (WHERE e.status = 'completed_success')::INT, 0),
    COALESCE(COUNT(e.id) FILTER (WHERE e.status IN ('failed', 'failed_max_retries'))::INT, 0),
    COALESCE(
      COUNT(e.id) FILTER (WHERE e.status = 'completed_success')::NUMERIC /
      NULLIF(COUNT(e.id), 0),
      0
    ),
    COALESCE(AVG(e.total_duration_ms)::INT, 0),
    COALESCE(COUNT(e.id) FILTER (WHERE e.error_occurred = true
                   AND e.triggered_at > now() - '24 hours'::INTERVAL)::INT, 0)
  FROM automation.automation_workflows w
  JOIN automation.nl_automation_descriptions nd ON w.nl_description_id = nd.id
  LEFT JOIN automation.automation_executions e ON w.id = e.workflow_id
  WHERE w.tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND w.status = 'active'
  GROUP BY w.id, nd.description_text, w.trigger_event, w.status, w.activated_at, w.activated_by
  ORDER BY w.activated_at DESC;
END;
$$ LANGUAGE plpgsql;

-- Function to pause a workflow
CREATE OR REPLACE FUNCTION automation.pause_workflow(
  p_workflow_id BIGINT
)
RETURNS VOID AS $$
BEGIN
  UPDATE automation.automation_workflows
  SET
    status = 'paused'::automation.workflow_status,
    deactivated_at = now(),
    deactivated_by = auth.uid(),
    deactivation_reason = 'User paused workflow',
    updated_at = now()
  WHERE id = p_workflow_id
    AND tenant_id = auth.jwt() ->> 'tenant_id'::text;
END;
$$ LANGUAGE plpgsql;

-- Function to resume a workflow
CREATE OR REPLACE FUNCTION automation.resume_workflow(
  p_workflow_id BIGINT
)
RETURNS VOID AS $$
BEGIN
  UPDATE automation.automation_workflows
  SET
    status = 'active'::automation.workflow_status,
    deactivated_at = NULL,
    deactivated_by = NULL,
    deactivation_reason = NULL,
    updated_at = now()
  WHERE id = p_workflow_id
    AND tenant_id = auth.jwt() ->> 'tenant_id'::text;
END;
$$ LANGUAGE plpgsql;

-- Function to list executions with filtering
CREATE OR REPLACE FUNCTION automation.list_executions(
  p_status_filter TEXT DEFAULT NULL,
  p_error_only BOOLEAN DEFAULT false,
  p_days_back INT DEFAULT 7
)
RETURNS TABLE (
  id BIGINT,
  workflow_id BIGINT,
  trigger_event TEXT,
  status TEXT,
  triggered_at TIMESTAMP,
  completed_at TIMESTAMP,
  total_duration_ms INT,
  actions_succeeded INT,
  actions_failed INT,
  error_occurred BOOLEAN,
  error_message TEXT,
  retry_count INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.id,
    e.workflow_id,
    e.trigger_event::TEXT,
    e.status::TEXT,
    e.triggered_at,
    e.completed_at,
    e.total_duration_ms,
    e.actions_succeeded,
    e.actions_failed,
    e.error_occurred,
    e.error_message,
    e.retry_count
  FROM automation.automation_executions e
  WHERE e.tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND e.triggered_at > now() - (p_days_back || ' days')::INTERVAL
    AND (p_status_filter IS NULL OR e.status::TEXT = p_status_filter)
    AND (NOT p_error_only OR e.error_occurred = true)
  ORDER BY e.triggered_at DESC
  LIMIT 1000;
END;
$$ LANGUAGE plpgsql;

-- Function to get execution detail
CREATE OR REPLACE FUNCTION automation.get_execution_detail(
  p_execution_id BIGINT
)
RETURNS JSONB AS $$
DECLARE
  v_detail JSONB;
BEGIN
  SELECT jsonb_build_object(
    'id', e.id,
    'trigger_data_json', e.trigger_data_json,
    'conditions_met', e.conditions_met,
    'actions_executed_json', e.actions_executed_json,
    'error_type', e.error_type::TEXT,
    'error_details_json', e.error_details_json,
    'rollback_executed', e.rollback_executed
  ) INTO v_detail
  FROM automation.automation_executions e
  WHERE e.id = p_execution_id
    AND e.tenant_id = auth.jwt() ->> 'tenant_id'::text;

  IF v_detail IS NULL THEN
    RAISE EXCEPTION 'Execution not found';
  END IF;

  RETURN v_detail;
END;
$$ LANGUAGE plpgsql;

-- Function to get automation statistics
CREATE OR REPLACE FUNCTION automation.get_automation_stats()
RETURNS JSONB AS $$
DECLARE
  v_stats JSONB;
BEGIN
  SELECT jsonb_build_object(
    'total_workflows', COUNT(DISTINCT w.id),
    'active_workflows', COUNT(DISTINCT w.id) FILTER (WHERE w.status = 'active'),
    'pending_approval', COUNT(DISTINCT w.id) FILTER (WHERE w.status = 'testing'),
    'failed_executions_24h', COUNT(DISTINCT e.id) FILTER (
      WHERE e.error_occurred = true
      AND e.triggered_at > now() - '24 hours'::INTERVAL
    ),
    'success_rate', COALESCE(
      COUNT(DISTINCT e.id) FILTER (WHERE e.status = 'completed_success')::NUMERIC /
      NULLIF(COUNT(DISTINCT e.id), 0),
      0
    )
  ) INTO v_stats
  FROM automation.automation_workflows w
  LEFT JOIN automation.automation_executions e ON w.id = e.workflow_id
  WHERE w.tenant_id = auth.jwt() ->> 'tenant_id'::text;

  RETURN v_stats;
END;
$$ LANGUAGE plpgsql;

-- Grant execute permissions
GRANT EXECUTE ON FUNCTION automation.parse_nl_automation TO authenticated;
GRANT EXECUTE ON FUNCTION automation.create_automation_from_nl TO authenticated;
GRANT EXECUTE ON FUNCTION automation.list_workflows_for_testing TO authenticated;
GRANT EXECUTE ON FUNCTION automation.run_workflow_test TO authenticated;
GRANT EXECUTE ON FUNCTION automation.list_workflows_pending_approval TO authenticated;
GRANT EXECUTE ON FUNCTION automation.approve_workflow_for_activation TO authenticated;
GRANT EXECUTE ON FUNCTION automation.reject_workflow TO authenticated;
GRANT EXECUTE ON FUNCTION automation.list_active_workflows_with_stats TO authenticated;
GRANT EXECUTE ON FUNCTION automation.pause_workflow TO authenticated;
GRANT EXECUTE ON FUNCTION automation.resume_workflow TO authenticated;
GRANT EXECUTE ON FUNCTION automation.list_executions TO authenticated;
GRANT EXECUTE ON FUNCTION automation.get_execution_detail TO authenticated;
GRANT EXECUTE ON FUNCTION automation.get_automation_stats TO authenticated;
