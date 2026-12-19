-- 4606: Test Scenarios & Example Workflows
-- Demonstrates autonomous approval engine usage with realistic examples.
-- For testing and documentation purposes.

-- Test utility: Create a test tenant with sample data (for QA environments only)
CREATE OR REPLACE FUNCTION core_automation.setup_test_environment()
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_test_tenant_id uuid;
  v_policy_id uuid;
  v_msg text;
BEGIN
  -- This should only run in non-production environments
  -- In production, this will log a warning and do nothing
  v_msg := 'Test environment setup: This function is for QA only.';

  RETURN jsonb_build_object(
    'status', 'skipped',
    'reason', 'Test setup disabled in this environment',
    'message', v_msg
  );
END;
$$;

-- Scenario 1: Check if order is eligible for instant approval
-- Input: tenant_id, order_id
-- Output: { eligible: bool, reason: str, estimated_time: "0s" | "< 1 hour" | "> 1 hour" }
CREATE OR REPLACE FUNCTION core_automation.check_instant_approval_eligibility(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy RECORD;
  v_order RECORD;
  v_eligible boolean := false;
  v_reason text := '';
  v_estimated_time text := '';
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  -- Fetch order
  SELECT * INTO v_order FROM commerce.orders
   WHERE id = p_order_id AND tenant_id = p_tenant_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'Order not found');
  END IF;

  -- Check if tenant has automation enabled
  SELECT * INTO v_policy FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY created_at DESC LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'Approval automation not enabled');
  END IF;

  -- Check eligibility against default rules
  IF v_order.total <= (v_policy.rules->>'auto_approve_under_amount')::numeric THEN
    v_eligible := true;
    v_reason := 'Order meets amount threshold for instant approval';
    v_estimated_time := '< 1 second';
  ELSIF v_order.total <= ((v_policy.rules->>'auto_approve_under_amount')::numeric * 2) THEN
    v_eligible := false;
    v_reason := 'Order requires manager review (amount exceeds instant approval limit)';
    v_estimated_time := '< 1 hour';
  ELSE
    v_eligible := false;
    v_reason := 'Order requires executive approval (high value)';
    v_estimated_time := '< 24 hours';
  END IF;

  RETURN jsonb_build_object(
    'eligible', v_eligible,
    'reason', v_reason,
    'estimated_processing_time', v_estimated_time,
    'order_amount', v_order.total,
    'order_country', v_order.country
  );
END;
$$;

-- Scenario 2: Explain why an order was approved/rejected
-- Input: decision_id
-- Output: { decision, reason, rule_applied, evaluation }
CREATE OR REPLACE FUNCTION core_automation.explain_approval_decision(
  p_decision_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_decision RECORD;
  v_rule RECORD;
  v_result jsonb;
BEGIN
  SELECT * INTO v_decision FROM core_automation.order_decisions
   WHERE id = p_decision_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Decision not found');
  END IF;

  PERFORM accounting.require_member(v_decision.tenant_id);

  -- Get rule details
  SELECT * INTO v_rule FROM core_automation.approval_rules
   WHERE id = v_decision.rule_id;

  v_result := jsonb_build_object(
    'decision', v_decision.decision,
    'reason', v_decision.decision_reason,
    'rule_applied', v_decision.rule_name,
    'rule_condition', CASE WHEN v_rule.condition IS NOT NULL THEN v_rule.condition ELSE NULL END,
    'rule_action', CASE WHEN v_rule.action IS NOT NULL THEN v_rule.action ELSE NULL END,
    'evaluation_data', v_decision.evaluated_data,
    'decision_time', v_decision.decision_time,
    'is_appealable', v_decision.can_appeal
  );

  RETURN v_result;
END;
$$;

-- Scenario 3: List pending exceptions (manual review queue)
-- Input: tenant_id, limit, severity_filter
-- Output: [ { id, order_id, type, severity, details, assigned_to, priority_at } ]
CREATE OR REPLACE FUNCTION core_automation.list_pending_exceptions(
  p_tenant_id uuid,
  p_limit integer DEFAULT 50,
  p_severity_filter text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_exceptions jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  SELECT coalesce(jsonb_agg(row_to_json(eq)::jsonb ORDER BY eq.priority_at ASC NULLS LAST, eq.created_at ASC), '[]'::jsonb)
    INTO v_exceptions
   FROM core_automation.exception_queue eq
   WHERE eq.tenant_id = p_tenant_id
     AND eq.status IN ('pending', 'in_review')
     AND (p_severity_filter IS NULL OR eq.severity = p_severity_filter)
   LIMIT p_limit;

  RETURN jsonb_build_object(
    'count', jsonb_array_length(v_exceptions),
    'exceptions', v_exceptions
  );
END;
$$;

-- Scenario 4: Resolve an exception (approve/reject/escalate)
-- Input: exception_id, resolution, notes
-- Output: { resolved: bool, resolution, resolved_by }
CREATE OR REPLACE FUNCTION core_automation.resolve_exception(
  p_exception_id uuid,
  p_resolution text,
  p_notes text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_exception RECORD;
  v_order_id uuid;
  v_decision_id uuid;
BEGIN
  SELECT * INTO v_exception FROM core_automation.exception_queue
   WHERE id = p_exception_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Exception not found');
  END IF;

  PERFORM accounting.require_member(v_exception.tenant_id);

  -- Update exception
  UPDATE core_automation.exception_queue
    SET status = 'resolved',
        resolution = p_resolution,
        resolution_notes = p_notes,
        resolved_by = auth.uid(),
        resolved_at = now()
   WHERE id = p_exception_id;

  -- If approved, create/finalize invoice
  IF p_resolution = 'approved' THEN
    -- TODO: Call accounting.create_invoice_from_order(v_exception.tenant_id, v_exception.order_id);
    RAISE NOTICE 'Order % approved for invoicing', v_exception.order_id;
  END IF;

  RETURN jsonb_build_object(
    'resolved', true,
    'resolution', p_resolution,
    'exception_id', p_exception_id,
    'resolved_by', auth.uid(),
    'resolved_at', now()
  );
END;
$$;

-- Monitoring: Real-time approval throughput
CREATE OR REPLACE FUNCTION core_automation.get_approval_throughput(
  p_tenant_id uuid,
  p_minutes integer DEFAULT 60
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_throughput jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  SELECT jsonb_build_object(
    'period_minutes', p_minutes,
    'decisions_in_period', (
      SELECT count(*) FROM core_automation.order_decisions
       WHERE tenant_id = p_tenant_id AND decision_time > now() - (p_minutes::text || ' minutes')::interval
    ),
    'decisions_per_minute', round(
      (SELECT count(*)::numeric / p_minutes FROM core_automation.order_decisions
       WHERE tenant_id = p_tenant_id AND decision_time > now() - (p_minutes::text || ' minutes')::interval),
      2
    ),
    'exceptions_created', (
      SELECT count(*) FROM core_automation.exception_queue
       WHERE tenant_id = p_tenant_id AND created_at > now() - (p_minutes::text || ' minutes')::interval
    ),
    'decisions_by_type', (
      SELECT jsonb_object_agg(decision, cnt)
       FROM (
        SELECT decision, count(*) as cnt
         FROM core_automation.order_decisions
        WHERE tenant_id = p_tenant_id AND decision_time > now() - (p_minutes::text || ' minutes')::interval
        GROUP BY decision
       ) x
    )
  ) INTO v_throughput;

  RETURN v_throughput;
END;
$$;

COMMENT ON FUNCTION core_automation.check_instant_approval_eligibility IS 'Check if an order is eligible for instant (< 1s) approval without human review.';
COMMENT ON FUNCTION core_automation.explain_approval_decision IS 'Explain why an order was approved/rejected: rule applied, evaluation data, conditions checked.';
COMMENT ON FUNCTION core_automation.list_pending_exceptions IS 'List pending manual review tasks; sorted by SLA priority.';
COMMENT ON FUNCTION core_automation.resolve_exception IS 'Resolve an exception: approve, reject, or escalate the order.';
COMMENT ON FUNCTION core_automation.get_approval_throughput IS 'Real-time monitoring: decisions per minute, exception rates, decision type breakdown.';
