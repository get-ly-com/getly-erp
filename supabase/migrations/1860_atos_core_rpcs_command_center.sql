-- ATOS Phase 1: Core RPC Functions
-- Migration 1860: Command Center, Decision Creation, Execution Engine

-- RPC 1: Get Autonomous Command Center (Mobile Dashboard)
CREATE OR REPLACE FUNCTION core.atos_get_command_center(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_today_decisions int;
  v_today_auto_executed int;
  v_pending_approval int;
  v_failed_decisions int;
  v_revenue_generated numeric;
  v_cost_saved numeric;
  v_categories jsonb;
  v_recent_decisions jsonb;
  v_summary jsonb;
BEGIN
  -- Get today's statistics
  SELECT COUNT(*) INTO v_today_decisions
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND DATE(created_at) = CURRENT_DATE;

  SELECT COUNT(*) INTO v_today_auto_executed
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND status = 'executed' AND DATE(created_at) = CURRENT_DATE;

  SELECT COUNT(*) INTO v_pending_approval
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND status = 'pending';

  SELECT COUNT(*) INTO v_failed_decisions
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND status = 'failed' AND DATE(created_at) = CURRENT_DATE;

  SELECT COALESCE(SUM(revenue_impact), 0) INTO v_revenue_generated
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND status = 'executed' AND DATE(created_at) = CURRENT_DATE;

  SELECT COALESCE(SUM(cost_impact), 0) INTO v_cost_saved
  FROM core.atos_autonomous_decisions
  WHERE tenant_id = p_tenant_id AND status = 'executed' AND DATE(created_at) = CURRENT_DATE;

  -- Categories breakdown
  SELECT jsonb_object_agg(category, count)
  INTO v_categories
  FROM (
    SELECT
      decision_category as category,
      COUNT(*) as count
    FROM core.atos_autonomous_decisions
    WHERE tenant_id = p_tenant_id AND DATE(created_at) = CURRENT_DATE
    GROUP BY decision_category
  ) categories;

  -- Recent decisions
  SELECT jsonb_agg(jsonb_build_object(
    'id', id,
    'type', decision_type,
    'category', decision_category,
    'confidence', confidence_score,
    'status', status,
    'reasoning', reasoning,
    'revenue_impact', revenue_impact,
    'cost_impact', cost_impact,
    'created_at', created_at
  ))
  INTO v_recent_decisions
  FROM (
    SELECT *
    FROM core.atos_autonomous_decisions
    WHERE tenant_id = p_tenant_id
    ORDER BY created_at DESC
    LIMIT 10
  ) recent;

  -- Build response
  v_summary := jsonb_build_object(
    'today_decisions', v_today_decisions,
    'today_auto_executed', v_today_auto_executed,
    'pending_approval', v_pending_approval,
    'failed_decisions', v_failed_decisions,
    'revenue_generated_today', v_revenue_generated,
    'cost_saved_today', v_cost_saved,
    'categories', COALESCE(v_categories, '{}'::jsonb),
    'recent_decisions', COALESCE(v_recent_decisions, '[]'::jsonb),
    'generated_at', NOW()
  );

  RETURN v_summary;
END;
$$;

COMMENT ON FUNCTION core.atos_get_command_center(uuid) IS 'Mobile dashboard: Today''s autonomous decisions summary (revenue, cost saved, pending approvals, by category).';


-- RPC 2: Create Autonomous Decision
CREATE OR REPLACE FUNCTION core.atos_create_decision(
  p_tenant_id uuid,
  p_trade_id int,
  p_decision_type text,
  p_decision_category text,
  p_decision_json jsonb,
  p_confidence_score numeric,
  p_reasoning text,
  p_revenue_impact numeric DEFAULT 0,
  p_cost_impact numeric DEFAULT 0,
  p_created_by text DEFAULT 'ai_copilot'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_decision_id uuid;
  v_template_auto_execute numeric;
  v_template_max_amount numeric;
  v_will_auto_execute bool;
  v_needs_owner_approval bool;
  v_decision_status text;
BEGIN
  -- Validate inputs
  IF p_confidence_score < 0 OR p_confidence_score > 1 THEN
    RAISE EXCEPTION 'Confidence score must be between 0 and 1';
  END IF;

  -- Get decision template settings
  SELECT auto_execute_threshold, max_auto_execute_amount
  INTO v_template_auto_execute, v_template_max_amount
  FROM core.atos_decision_templates
  WHERE trade_id = p_trade_id AND decision_type = p_decision_type AND is_active = true;

  -- Determine if this will auto-execute
  v_will_auto_execute := p_confidence_score >= COALESCE(v_template_auto_execute, 0.95)
    AND (v_template_max_amount IS NULL OR (p_decision_json->>'amount')::numeric <= v_template_max_amount);

  -- Determine status
  v_decision_status := CASE
    WHEN v_will_auto_execute THEN 'approved'
    WHEN p_confidence_score >= 0.80 THEN 'pending'
    ELSE 'pending'
  END;

  -- Create decision record
  INSERT INTO core.atos_autonomous_decisions (
    tenant_id, trade_id, decision_type, decision_category,
    decision_json, confidence_score, reasoning, status,
    created_by, revenue_impact, cost_impact
  ) VALUES (
    p_tenant_id, p_trade_id, p_decision_type, p_decision_category,
    p_decision_json, p_confidence_score, p_reasoning,
    v_decision_status, p_created_by, p_revenue_impact, p_cost_impact
  )
  RETURNING id INTO v_decision_id;

  RETURN jsonb_build_object(
    'decision_id', v_decision_id,
    'status', v_decision_status,
    'will_auto_execute', v_will_auto_execute,
    'confidence_score', p_confidence_score,
    'decision_type', p_decision_type,
    'created_at', NOW()
  );
END;
$$;

COMMENT ON FUNCTION core.atos_create_decision(uuid, int, text, text, jsonb, numeric, text, numeric, numeric, text) IS 'Create an autonomous decision. Returns decision ID and execution status.';


-- RPC 3: Execute Pending Decisions
CREATE OR REPLACE FUNCTION core.atos_execute_pending_decisions(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_decision RECORD;
  v_executed_count int := 0;
  v_failed_count int := 0;
  v_total_revenue numeric := 0;
  v_total_cost_saved numeric := 0;
BEGIN
  -- Execute all approved high-confidence decisions
  FOR v_decision IN
    SELECT id, decision_type, decision_json, decision_category, revenue_impact, cost_impact
    FROM core.atos_autonomous_decisions
    WHERE tenant_id = p_tenant_id
      AND status = 'approved'
      AND confidence_score >= 0.95
      AND created_at > NOW() - INTERVAL '24 hours'
    ORDER BY created_at ASC
  LOOP
    BEGIN
      -- Update status to executed
      UPDATE core.atos_autonomous_decisions
      SET status = 'executed', executed_at = NOW()
      WHERE id = v_decision.id;

      v_executed_count := v_executed_count + 1;
      v_total_revenue := v_total_revenue + COALESCE(v_decision.revenue_impact, 0);
      v_total_cost_saved := v_total_cost_saved + COALESCE(v_decision.cost_impact, 0);

    EXCEPTION WHEN OTHERS THEN
      -- Mark as failed on exception
      UPDATE core.atos_autonomous_decisions
      SET status = 'failed'
      WHERE id = v_decision.id;
      v_failed_count := v_failed_count + 1;
    END;
  END LOOP;

  RETURN jsonb_build_object(
    'executed_count', v_executed_count,
    'failed_count', v_failed_count,
    'total_revenue_generated', v_total_revenue,
    'total_cost_saved', v_total_cost_saved,
    'executed_at', NOW()
  );
END;
$$;

COMMENT ON FUNCTION core.atos_execute_pending_decisions(uuid) IS 'Execute all pending approved decisions for a tenant. Called by background job every 5 minutes.';


-- RPC 4: Owner Approve/Reject Decision
CREATE OR REPLACE FUNCTION core.atos_owner_decision_action(
  p_decision_id uuid,
  p_action text, -- 'approve' or 'reject'
  p_override_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_decision RECORD;
  v_new_status text;
BEGIN
  -- Validate action
  IF p_action NOT IN ('approve', 'reject', 'override_approve', 'override_reject') THEN
    RAISE EXCEPTION 'Invalid action: %', p_action;
  END IF;

  -- Get decision
  SELECT * INTO v_decision
  FROM core.atos_autonomous_decisions
  WHERE id = p_decision_id AND tenant_id = auth.jwt_claim('tenant_id')::uuid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Decision not found or access denied';
  END IF;

  -- Update status
  v_new_status := CASE p_action
    WHEN 'approve' THEN 'approved'
    WHEN 'reject' THEN 'rejected'
    WHEN 'override_approve' THEN 'approved'
    WHEN 'override_reject' THEN 'rejected'
  END;

  UPDATE core.atos_autonomous_decisions
  SET
    status = v_new_status,
    owner_override_at = NOW(),
    owner_override_reason = p_override_reason
  WHERE id = p_decision_id;

  RETURN jsonb_build_object(
    'decision_id', p_decision_id,
    'new_status', v_new_status,
    'action', p_action,
    'actioned_at', NOW()
  );
END;
$$;

COMMENT ON FUNCTION core.atos_owner_decision_action(uuid, text, text) IS 'Owner approves or rejects a pending autonomous decision.';
