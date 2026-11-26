-- Migration 2412: Autonomous Execution RPCs
-- Layer 2: Autonomous Execution (Public RPC functions)
-- Creates 5 public functions for autonomous action orchestration

-- ============================================================================
-- RPC 1: Queue Autonomous Action
-- Purpose: Queue a new autonomous action for execution
-- Only queues if confidence >= 85%
-- ============================================================================
CREATE OR REPLACE FUNCTION autonomous_execution.queue_autonomous_action(
  p_tenant_id UUID,
  p_action_type TEXT,
  p_confidence INT,
  p_expected_impact NUMERIC DEFAULT NULL,
  p_job_description TEXT DEFAULT NULL
)
RETURNS TABLE (
  status TEXT,
  job_id UUID,
  queued_at TIMESTAMPTZ,
  confidence_score INT,
  message TEXT
) AS $$
DECLARE
  v_job_id UUID;
  v_confidence_threshold INT := 85;
BEGIN
  -- Validate inputs
  IF p_confidence < 0 OR p_confidence > 100 THEN
    RETURN QUERY SELECT
      'REJECTED'::TEXT,
      NULL::UUID,
      now(),
      p_confidence,
      'Invalid confidence score: must be 0-100'::TEXT;
    RETURN;
  END IF;

  -- Check if action type is valid
  IF p_action_type NOT IN (
    'pricing_optimization',
    'inventory_reorder',
    'payroll_calc',
    'compliance_filing',
    'marketing_campaign'
  ) THEN
    RETURN QUERY SELECT
      'REJECTED'::TEXT,
      NULL::UUID,
      now(),
      p_confidence,
      'Invalid action type: ' || p_action_type::TEXT;
    RETURN;
  END IF;

  -- Check confidence threshold
  IF p_confidence < v_confidence_threshold THEN
    RETURN QUERY SELECT
      'REJECTED'::TEXT,
      NULL::UUID,
      now(),
      p_confidence,
      'Confidence below threshold (' || v_confidence_threshold || '%): ' || p_confidence || '%'::TEXT;
    RETURN;
  END IF;

  -- Create job record
  INSERT INTO autonomous_execution.execution_jobs (
    tenant_id,
    job_type,
    confidence_score,
    status,
    expected_cash_impact,
    expected_arr_impact,
    scheduled_at
  ) VALUES (
    p_tenant_id,
    p_action_type,
    p_confidence,
    'pending',
    p_expected_impact,
    p_expected_impact * 0.3,  -- Rough 30% ARR multiplier
    now()
  )
  RETURNING job_id INTO v_job_id;

  -- Create auto action
  INSERT INTO autonomous_execution.auto_actions (
    tenant_id,
    job_id,
    action_type,
    action_description,
    confidence_score,
    auto_approved
  ) VALUES (
    p_tenant_id,
    v_job_id,
    p_action_type,
    COALESCE(p_job_description, 'Autonomous ' || p_action_type || ' queued'),
    p_confidence,
    CASE WHEN p_confidence >= 95 THEN TRUE ELSE FALSE END
  );

  -- Return success
  RETURN QUERY SELECT
    'QUEUED'::TEXT,
    v_job_id,
    now(),
    p_confidence,
    'Action queued for execution'::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC 2: Execute Approved Actions
-- Purpose: Execute all approved autonomous actions for all tenants
-- Called by pg_cron jobs
-- ============================================================================
CREATE OR REPLACE FUNCTION autonomous_execution.execute_approved_actions()
RETURNS TABLE (
  total_executed INTEGER,
  total_cash_impact NUMERIC,
  total_arr_impact NUMERIC,
  success_count INTEGER,
  failure_count INTEGER,
  execution_time_ms INTEGER
) AS $$
DECLARE
  v_start_time TIMESTAMPTZ := now();
  v_total_executed INT := 0;
  v_success_count INT := 0;
  v_failure_count INT := 0;
  v_total_cash NUMERIC := 0;
  v_total_arr NUMERIC := 0;
  v_action_id UUID;
  v_job_id UUID;
  v_tenant_id UUID;
  v_action_type TEXT;
  v_action_payload JSONB;
  v_duration_ms INTEGER;
BEGIN
  -- Get all auto-approved actions that haven't been executed
  FOR v_action_id, v_job_id, v_tenant_id, v_action_type, v_action_payload IN
    SELECT
      aa.action_id,
      aa.job_id,
      aa.tenant_id,
      aa.action_type,
      aa.action_payload
    FROM autonomous_execution.auto_actions aa
    WHERE aa.auto_approved = TRUE
      AND aa.executed = FALSE
      AND aa.job_id IN (
        SELECT job_id FROM autonomous_execution.execution_jobs
        WHERE status = 'pending'
      )
    ORDER BY aa.created_at ASC
    LIMIT 1000
  LOOP
    BEGIN
      -- Update action as being executed
      UPDATE autonomous_execution.auto_actions
      SET executed = TRUE, executed_at = now()
      WHERE action_id = v_action_id;

      -- Update job status to executing
      UPDATE autonomous_execution.execution_jobs
      SET status = 'executing'
      WHERE job_id = v_job_id;

      -- Execute based on action type (application-layer would handle actual execution)
      -- For now, we just mark as completed
      UPDATE autonomous_execution.execution_jobs
      SET
        status = 'completed',
        executed_at = now()
      WHERE job_id = v_job_id;

      v_total_executed := v_total_executed + 1;
      v_success_count := v_success_count + 1;

      -- Accumulate impacts (would be calculated by actual execution)
      v_total_cash := v_total_cash + COALESCE((v_action_payload->>'expected_cash_impact')::NUMERIC, 0);
      v_total_arr := v_total_arr + COALESCE((v_action_payload->>'expected_arr_impact')::NUMERIC, 0);

    EXCEPTION WHEN OTHERS THEN
      v_failure_count := v_failure_count + 1;

      -- Update job with error
      UPDATE autonomous_execution.execution_jobs
      SET
        status = 'failed',
        error_message = SQLSTATE || ': ' || SQLERRM
      WHERE job_id = v_job_id;
    END;
  END LOOP;

  -- Calculate execution time
  v_duration_ms := EXTRACT(EPOCH FROM (now() - v_start_time))::INTEGER * 1000;

  RETURN QUERY SELECT
    v_total_executed,
    v_total_cash,
    v_total_arr,
    v_success_count,
    v_failure_count,
    v_duration_ms;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC 3: Get Execution Audit Trail
-- Purpose: Retrieve detailed audit trail of all actions taken
-- ============================================================================
CREATE OR REPLACE FUNCTION autonomous_execution.get_execution_audit_trail(
  p_tenant_id UUID,
  p_days_back INT DEFAULT 30,
  p_job_type TEXT DEFAULT NULL,
  p_limit INT DEFAULT 100
)
RETURNS TABLE (
  history_id UUID,
  job_id UUID,
  action_description TEXT,
  action_category TEXT,
  cash_impact NUMERIC,
  arr_impact NUMERIC,
  result_status TEXT,
  executed_at TIMESTAMPTZ,
  unit_impact INTEGER,
  affected_records_count INTEGER
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    eh.history_id,
    eh.job_id,
    eh.action_description,
    eh.action_category,
    eh.cash_impact,
    eh.arr_impact,
    eh.result_status,
    eh.executed_at,
    eh.unit_impact,
    eh.affected_records_count
  FROM autonomous_execution.execution_history eh
  WHERE eh.tenant_id = p_tenant_id
    AND eh.executed_at >= now() - (p_days_back || ' days')::INTERVAL
    AND (p_job_type IS NULL OR eh.action_category = p_job_type)
  ORDER BY eh.executed_at DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC 4: Predict Action Impact
-- Purpose: Predict potential impact of an autonomous action
-- Uses industry consensus + historical success rates
-- ============================================================================
CREATE OR REPLACE FUNCTION autonomous_execution.predict_action_impact(
  p_tenant_id UUID,
  p_action_type TEXT
)
RETURNS TABLE (
  predicted_cash_impact NUMERIC,
  predicted_arr_impact NUMERIC,
  confidence_pct NUMERIC,
  success_rate_pct NUMERIC,
  false_positive_pct NUMERIC,
  risk_score NUMERIC,
  recommendation TEXT
) AS $$
DECLARE
  v_industry_code TEXT;
  v_avg_confidence NUMERIC;
  v_success_rate NUMERIC;
  v_false_positive_rate NUMERIC;
  v_avg_cash_impact NUMERIC;
  v_avg_arr_impact NUMERIC;
  v_risk_score NUMERIC;
  v_recommendation TEXT;
BEGIN
  -- Get company industry
  SELECT ind.industry_code
  INTO v_industry_code
  FROM public.companies c
  LEFT JOIN public.industries ind ON c.industry_id = ind.id
  WHERE c.tenant_id = p_tenant_id
  LIMIT 1;

  -- Get decision confidence metrics for this industry + action type
  SELECT
    avg_confidence,
    success_rate,
    false_positive_rate,
    avg_cash_impact,
    avg_arr_impact
  INTO
    v_avg_confidence,
    v_success_rate,
    v_false_positive_rate,
    v_avg_cash_impact,
    v_avg_arr_impact
  FROM autonomous_execution.decision_confidence
  WHERE job_type = p_action_type
    AND industry_code = COALESCE(v_industry_code, 'GENERIC');

  -- Handle missing data
  v_avg_confidence := COALESCE(v_avg_confidence, 75.00);
  v_success_rate := COALESCE(v_success_rate, 70.00);
  v_false_positive_rate := COALESCE(v_false_positive_rate, 5.00);
  v_avg_cash_impact := COALESCE(v_avg_cash_impact, 5000.00);
  v_avg_arr_impact := COALESCE(v_avg_arr_impact, 15000.00);

  -- Calculate risk score (0-100)
  v_risk_score := 100 - v_success_rate + (v_false_positive_rate / 2);
  v_risk_score := LEAST(100, GREATEST(0, v_risk_score));

  -- Generate recommendation
  IF v_avg_confidence >= 90 AND v_success_rate >= 85 THEN
    v_recommendation := 'HIGH CONFIDENCE: Recommend execution with auto-approval';
  ELSIF v_avg_confidence >= 80 AND v_success_rate >= 75 THEN
    v_recommendation := 'MODERATE CONFIDENCE: Recommend execution with review';
  ELSIF v_avg_confidence >= 70 THEN
    v_recommendation := 'LOW CONFIDENCE: Recommend manual review before execution';
  ELSE
    v_recommendation := 'VERY LOW CONFIDENCE: Not recommended at this time';
  END IF;

  RETURN QUERY SELECT
    v_avg_cash_impact,
    v_avg_arr_impact,
    v_avg_confidence,
    v_success_rate,
    v_false_positive_rate,
    v_risk_score,
    v_recommendation;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC 5: Override Autonomous Decision
-- Purpose: User can veto a decision before it executes
-- ============================================================================
CREATE OR REPLACE FUNCTION autonomous_execution.override_autonomous_decision(
  p_tenant_id UUID,
  p_job_id UUID,
  p_reason TEXT
)
RETURNS TABLE (
  status TEXT,
  override_id UUID,
  job_id UUID,
  overridden_at TIMESTAMPTZ,
  message TEXT
) AS $$
DECLARE
  v_job_exists BOOLEAN;
  v_job_status TEXT;
  v_override_id UUID;
  v_current_user_id UUID;
BEGIN
  -- Get current user
  v_current_user_id := auth.uid();

  -- Check if job exists and belongs to this tenant
  SELECT EXISTS (
    SELECT 1 FROM autonomous_execution.execution_jobs
    WHERE job_id = p_job_id
      AND tenant_id = p_tenant_id
  ) INTO v_job_exists;

  IF NOT v_job_exists THEN
    RETURN QUERY SELECT
      'FAILED'::TEXT,
      NULL::UUID,
      p_job_id,
      now(),
      'Job not found or access denied'::TEXT;
    RETURN;
  END IF;

  -- Get current job status
  SELECT status INTO v_job_status
  FROM autonomous_execution.execution_jobs
  WHERE job_id = p_job_id;

  -- Check if job can be overridden (not already completed or failed)
  IF v_job_status NOT IN ('pending', 'executing') THEN
    RETURN QUERY SELECT
      'FAILED'::TEXT,
      NULL::UUID,
      p_job_id,
      now(),
      'Cannot override job in ' || v_job_status || ' status'::TEXT;
    RETURN;
  END IF;

  -- Update job to overridden status
  UPDATE autonomous_execution.execution_jobs
  SET status = 'overridden', error_message = p_reason
  WHERE job_id = p_job_id;

  -- Update associated actions
  UPDATE autonomous_execution.auto_actions
  SET
    override_reason = p_reason,
    overridden_by_user_id = v_current_user_id,
    auto_approved = FALSE
  WHERE job_id = p_job_id;

  -- Insert override audit log
  INSERT INTO autonomous_execution.execution_history (
    tenant_id,
    job_id,
    action_description,
    action_category,
    result_status,
    executed_at
  ) VALUES (
    p_tenant_id,
    p_job_id,
    'Override: ' || p_reason,
    'override',
    'success',
    now()
  )
  RETURNING history_id INTO v_override_id;

  RETURN QUERY SELECT
    'SUCCESS'::TEXT,
    v_override_id,
    p_job_id,
    now(),
    'Autonomous decision overridden and logged'::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- Additional Utility RPCs
-- ============================================================================

-- RPC 6: Get Execution Metrics Summary
CREATE OR REPLACE FUNCTION autonomous_execution.get_execution_metrics(
  p_tenant_id UUID,
  p_days_back INT DEFAULT 30
)
RETURNS TABLE (
  total_jobs_queued BIGINT,
  total_jobs_executed BIGINT,
  total_jobs_failed BIGINT,
  success_rate_pct NUMERIC,
  total_cash_impact NUMERIC,
  total_arr_impact NUMERIC,
  avg_job_confidence NUMERIC,
  job_types_active INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COUNT(*)::BIGINT as total_jobs,
    COUNT(*) FILTER (WHERE ej.status = 'completed')::BIGINT as jobs_executed,
    COUNT(*) FILTER (WHERE ej.status = 'failed')::BIGINT as jobs_failed,
    ROUND(100.0 * COUNT(*) FILTER (WHERE ej.status = 'completed')::NUMERIC / NULLIF(COUNT(*), 0), 2) as success_rate,
    COALESCE(SUM(eh.cash_impact), 0) as total_cash,
    COALESCE(SUM(eh.arr_impact), 0) as total_arr,
    ROUND(AVG(ej.confidence_score), 2) as avg_confidence,
    COUNT(DISTINCT ej.job_type)::INT as job_types
  FROM autonomous_execution.execution_jobs ej
  LEFT JOIN autonomous_execution.execution_history eh ON ej.job_id = eh.job_id
  WHERE ej.tenant_id = p_tenant_id
    AND ej.created_at >= now() - (p_days_back || ' days')::INTERVAL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC 7: Get Pending Actions
CREATE OR REPLACE FUNCTION autonomous_execution.get_pending_actions(
  p_tenant_id UUID
)
RETURNS TABLE (
  job_id UUID,
  action_type TEXT,
  confidence_score INT,
  created_at TIMESTAMPTZ,
  auto_approved BOOLEAN,
  expected_cash_impact NUMERIC,
  expected_arr_impact NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ej.job_id,
    ej.job_type,
    ej.confidence_score,
    ej.created_at,
    aa.auto_approved,
    ej.expected_cash_impact,
    ej.expected_arr_impact
  FROM autonomous_execution.execution_jobs ej
  LEFT JOIN autonomous_execution.auto_actions aa ON ej.job_id = aa.job_id
  WHERE ej.tenant_id = p_tenant_id
    AND ej.status IN ('pending', 'executing')
  ORDER BY ej.confidence_score DESC, ej.created_at ASC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- Grants for authenticated users
-- ============================================================================
GRANT EXECUTE ON FUNCTION autonomous_execution.queue_autonomous_action(UUID, TEXT, INT, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION autonomous_execution.execute_approved_actions() TO service_role;
GRANT EXECUTE ON FUNCTION autonomous_execution.get_execution_audit_trail(UUID, INT, TEXT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION autonomous_execution.predict_action_impact(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION autonomous_execution.override_autonomous_decision(UUID, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION autonomous_execution.get_execution_metrics(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION autonomous_execution.get_pending_actions(UUID) TO authenticated;

COMMIT;
