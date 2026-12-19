-- 4603: Core Approval Engine Functions
-- RPC functions that implement the autonomous approval logic.

-- Helper: Compute checksum for audit trail (tamper detection)
CREATE OR REPLACE FUNCTION core_automation.compute_decision_checksum(
  p_tenant_id uuid,
  p_order_id uuid,
  p_decision text,
  p_rule_id uuid,
  p_decision_time timestamptz
) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(
    digest(
      p_tenant_id::text || '||' || p_order_id::text || '||' || p_decision || '||' ||
      coalesce(p_rule_id::text, 'null') || '||' || p_decision_time::text,
      'sha256'
    ),
    'hex'
  );
$$;

-- Validate order readiness for approval (data completeness, no duplicates, etc.)
CREATE OR REPLACE FUNCTION core_automation.validate_order_for_approval(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_order RECORD;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_data jsonb := '{}';
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  -- Fetch order details (assume commerce.orders exists from prior migrations)
  SELECT * INTO v_order FROM commerce.orders
   WHERE id = p_order_id AND tenant_id = p_tenant_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'valid', false,
      'errors', '["Order not found"]'::jsonb,
      'data', '{}'
    );
  END IF;

  -- Validation checks
  IF v_order.customer_id IS NULL THEN
    v_errors := v_errors || '"Missing customer"'::jsonb;
  END IF;

  IF v_order.total IS NULL OR v_order.total <= 0 THEN
    v_errors := v_errors || '"Invalid total amount"'::jsonb;
  END IF;

  IF v_order.country IS NULL OR v_order.country = '' THEN
    v_errors := v_errors || '"Missing country"'::jsonb;
  END IF;

  -- Collect evaluation data for policy matching
  v_data := jsonb_build_object(
    'order_id', v_order.id,
    'amount', v_order.total,
    'currency', v_order.currency,
    'country', v_order.country,
    'customer_id', v_order.customer_id,
    'created_at', v_order.created_at,
    'status', v_order.status
  );

  RETURN jsonb_build_object(
    'valid', jsonb_array_length(v_errors) = 0,
    'errors', v_errors,
    'warnings', v_warnings,
    'data', v_data
  );
END;
$$;

-- Determine which approval rule applies (if any)
CREATE OR REPLACE FUNCTION core_automation.evaluate_approval_rules(
  p_tenant_id uuid,
  p_order_id uuid,
  p_policy_id uuid,
  p_evaluation_data jsonb
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule RECORD;
  v_condition_match boolean;
  v_decision text := NULL;
  v_matched_rule_id uuid := NULL;
  v_matched_rule_name text := NULL;
  v_reason text := 'No matching rules found';
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  -- Iterate rules in priority order (lowest priority = evaluated first)
  FOR v_rule IN
    SELECT id, rule_name, rule_type, action, condition, priority
      FROM core_automation.approval_rules
     WHERE policy_id = p_policy_id AND is_active = true
     ORDER BY priority ASC, created_at ASC
  LOOP
    -- Evaluate condition: simple checks (more complex logic can be added)
    v_condition_match := true;

    -- Amount threshold
    IF (v_rule.condition->>'amount_threshold')::numeric IS NOT NULL THEN
      IF (p_evaluation_data->>'amount')::numeric > (v_rule.condition->>'amount_threshold')::numeric THEN
        v_condition_match := false;
      END IF;
    END IF;

    -- Country whitelist
    IF v_rule.condition->'countries' IS NOT NULL AND v_condition_match THEN
      IF NOT (p_evaluation_data->>'country' = ANY(jsonb_array_elements_text(v_rule.condition->'countries'))) THEN
        v_condition_match := false;
      END IF;
    END IF;

    IF v_condition_match THEN
      v_decision := v_rule.rule_type;
      v_matched_rule_id := v_rule.id;
      v_matched_rule_name := v_rule.rule_name;

      CASE v_rule.rule_type
        WHEN 'auto_approve' THEN
          v_reason := 'Auto-approved by rule: ' || v_rule.rule_name;
        WHEN 'auto_reject' THEN
          v_reason := 'Auto-rejected by rule: ' || v_rule.rule_name;
        WHEN 'escalate' THEN
          v_reason := 'Escalated by rule: ' || v_rule.rule_name;
        WHEN 'flag' THEN
          v_reason := 'Flagged by rule: ' || v_rule.rule_name;
      END CASE;

      EXIT; -- Stop at first matching rule
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'decision', v_decision,
    'matched_rule_id', v_matched_rule_id,
    'matched_rule_name', v_matched_rule_name,
    'reason', v_reason
  );
END;
$$;

-- Make final approval decision and log it
CREATE OR REPLACE FUNCTION core_automation.record_approval_decision(
  p_tenant_id uuid,
  p_order_id uuid,
  p_decision text,
  p_decision_reason text,
  p_policy_id uuid,
  p_rule_id uuid,
  p_rule_name text,
  p_evaluation_data jsonb,
  p_service_key text DEFAULT 'autonomous_order_processor'
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_decision_id uuid;
  v_checksum text;
  v_now timestamptz := now();
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  v_checksum := core_automation.compute_decision_checksum(
    p_tenant_id, p_order_id, p_decision, p_rule_id, v_now
  );

  INSERT INTO core_automation.order_decisions (
    tenant_id, order_id, decision, decision_reason,
    policy_id, rule_id, rule_name, evaluated_data,
    applied_by_service_key, decision_time, checksum
  ) VALUES (
    p_tenant_id, p_order_id, p_decision, p_decision_reason,
    p_policy_id, p_rule_id, p_rule_name, p_evaluation_data,
    p_service_key, v_now, v_checksum
  ) RETURNING id INTO v_decision_id;

  RETURN v_decision_id;
END;
$$;

-- Main orchestrator: Process order through approval engine
CREATE OR REPLACE FUNCTION core_automation.process_autonomous_order(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_validation jsonb;
  v_policy RECORD;
  v_rule_evaluation jsonb;
  v_decision_id uuid;
  v_decision_text text;
  v_exception_id uuid;
  v_result jsonb;
BEGIN
  -- Step 1: Validate order
  v_validation := core_automation.validate_order_for_approval(p_tenant_id, p_order_id);

  IF NOT (v_validation->>'valid')::boolean THEN
    -- Create exception for invalid order
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'missing_data', 'medium',
      jsonb_build_object('errors', v_validation->'errors'),
      'pending'
    ) RETURNING id INTO v_exception_id;

    RETURN jsonb_build_object(
      'processed', false,
      'decision', 'exception',
      'reason', 'Order validation failed',
      'exception_id', v_exception_id,
      'errors', v_validation->'errors'
    );
  END IF;

  -- Step 2: Get active policy for tenant (use most recent)
  SELECT * INTO v_policy FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY created_at DESC LIMIT 1;

  IF NOT FOUND THEN
    -- No policy = exception
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'policy_mismatch', 'medium',
      jsonb_build_object('reason', 'No active approval policy'),
      'pending'
    ) RETURNING id INTO v_exception_id;

    RETURN jsonb_build_object(
      'processed', false,
      'decision', 'exception',
      'reason', 'No approval policy configured',
      'exception_id', v_exception_id
    );
  END IF;

  -- Step 3: Evaluate rules
  v_rule_evaluation := core_automation.evaluate_approval_rules(
    p_tenant_id, p_order_id, v_policy.id, v_validation->'data'
  );

  -- Step 4: Determine decision
  IF v_rule_evaluation->>'decision' IS NULL THEN
    v_decision_text := 'escalated';
  ELSE
    CASE v_rule_evaluation->>'decision'
      WHEN 'auto_approve' THEN v_decision_text := 'approved';
      WHEN 'auto_reject' THEN v_decision_text := 'rejected';
      WHEN 'escalate' THEN v_decision_text := 'escalated';
      WHEN 'flag' THEN v_decision_text := 'flagged';
      ELSE v_decision_text := 'escalated';
    END CASE;
  END IF;

  -- Step 5: Record decision
  v_decision_id := core_automation.record_approval_decision(
    p_tenant_id, p_order_id, v_decision_text, v_rule_evaluation->>'reason',
    v_policy.id, (v_rule_evaluation->>'matched_rule_id')::uuid,
    v_rule_evaluation->>'matched_rule_name',
    v_validation->'data'
  );

  -- Step 6: Create exception if needed (escalate/flag/reject)
  IF v_decision_text IN ('escalated', 'flagged', 'rejected') THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id,
      CASE v_decision_text
        WHEN 'escalated' THEN 'policy_mismatch'
        WHEN 'flagged' THEN 'manual_requested'
        WHEN 'rejected' THEN 'policy_mismatch'
      END,
      'medium',
      jsonb_build_object(
        'decision', v_decision_text,
        'reason', v_rule_evaluation->>'reason',
        'evaluation', v_validation->'data'
      ),
      'pending'
    ) RETURNING id INTO v_exception_id;
  END IF;

  v_result := jsonb_build_object(
    'processed', true,
    'decision', v_decision_text,
    'reason', v_rule_evaluation->>'reason',
    'decision_id', v_decision_id,
    'exception_id', v_exception_id
  );

  RETURN v_result;
END;
$$;

COMMENT ON FUNCTION core_automation.validate_order_for_approval IS 'Validates order data completeness before approval processing.';
COMMENT ON FUNCTION core_automation.evaluate_approval_rules IS 'Evaluates all active approval rules; returns first matching rule or NULL.';
COMMENT ON FUNCTION core_automation.record_approval_decision IS 'Records approval decision with tamper-evident checksum in immutable log.';
COMMENT ON FUNCTION core_automation.process_autonomous_order IS 'Main orchestrator: validates order, evaluates policy, makes decision, creates exceptions if needed.';
