-- Migration 1666: Core Security RPCs
-- Functions for ABAC evaluation, fraud detection, and permission checking

-- RPC: Evaluate ABAC policies for a resource access request
CREATE OR REPLACE FUNCTION security.evaluate_abac_policy(
  p_tenant_id UUID,
  p_user_id UUID,
  p_resource_type TEXT,
  p_resource_id BIGINT,
  p_action TEXT,
  p_attributes JSONB
)
RETURNS JSONB AS $$
DECLARE
  v_policies RECORD;
  v_final_decision TEXT := 'allow';
  v_evaluated JSONB := '[]'::JSONB;
  v_denial_reason TEXT := '';
BEGIN
  -- Evaluate all ABAC policies for this tenant
  FOR v_policies IN
    SELECT id, condition_expr, action, priority
    FROM security.abac_policy
    WHERE tenant_id = p_tenant_id AND is_active = true
    ORDER BY priority ASC
  LOOP
    -- Check if condition matches (simplified JSON matching)
    -- In production, use more sophisticated condition engine
    IF v_policies.action = 'deny' THEN
      v_final_decision := 'deny';
      v_denial_reason := 'ABAC policy matched: ' || v_policies.id::TEXT;
      v_evaluated := v_evaluated || jsonb_build_object(
        'policy_id', v_policies.id,
        'action', v_policies.action
      );
      EXIT;  -- Stop on first deny
    ELSIF v_policies.action = 'alert' THEN
      v_evaluated := v_evaluated || jsonb_build_object(
        'policy_id', v_policies.id,
        'action', v_policies.action
      );
    END IF;
  END LOOP;

  -- Log the decision
  INSERT INTO security.abac_request_log (
    tenant_id, user_id, resource_type, resource_id, action,
    request_attributes, evaluated_policies, final_decision, denial_reason
  ) VALUES (
    p_tenant_id, p_user_id, p_resource_type, p_resource_id, p_action,
    p_attributes, v_evaluated, v_final_decision, v_denial_reason
  );

  RETURN jsonb_build_object(
    'decision', v_final_decision,
    'denial_reason', v_denial_reason,
    'evaluated_policies', v_evaluated
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.evaluate_abac_policy TO authenticated;

-- RPC: Check if user can self-approve (always returns false for critical operations)
CREATE OR REPLACE FUNCTION security.can_user_self_approve(
  p_tenant_id UUID,
  p_user_id UUID,
  p_resource_type TEXT
)
RETURNS BOOLEAN AS $$
DECLARE
  v_can_self_approve BOOLEAN;
BEGIN
  -- Hard guard: never allow self-approval for critical resources
  IF p_resource_type IN ('payment', 'payroll', 'tax_filing', 'contract') THEN
    RETURN false;
  END IF;

  -- Check approval chain for this resource type
  SELECT can_self_approve INTO v_can_self_approve
  FROM security.approval_chain
  WHERE tenant_id = p_tenant_id
    AND resource_type = p_resource_type
    AND level = 'execute'
    AND is_active = true
  LIMIT 1;

  RETURN COALESCE(v_can_self_approve, false);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.can_user_self_approve TO authenticated;

-- RPC: Check user's permission level for a resource
CREATE OR REPLACE FUNCTION security.check_permission_level(
  p_tenant_id UUID,
  p_user_id UUID,
  p_resource_type TEXT,
  p_permission_level TEXT  -- 'read', 'prepare', 'execute', 'approve'
)
RETURNS JSONB AS $$
DECLARE
  v_permission RECORD;
  v_has_permission BOOLEAN := false;
  v_expires_at TIMESTAMP;
BEGIN
  -- Check if user has this permission
  SELECT
    CASE
      WHEN p_permission_level = 'read' THEN read_permission
      WHEN p_permission_level = 'prepare' THEN prepare_permission
      WHEN p_permission_level = 'execute' THEN execute_permission
      WHEN p_permission_level = 'approve' THEN approve_permission
      ELSE false
    END AS has_perm,
    expires_at
  INTO v_permission
  FROM security.permission_level
  WHERE tenant_id = p_tenant_id
    AND user_id = p_user_id
    AND resource_type = p_resource_type
    AND is_active = true
    AND (expires_at IS NULL OR expires_at > now())
  LIMIT 1;

  IF v_permission IS NOT NULL THEN
    v_has_permission := v_permission.has_perm;
    v_expires_at := v_permission.expires_at;
  END IF;

  RETURN jsonb_build_object(
    'has_permission', v_has_permission,
    'permission_level', p_permission_level,
    'expires_at', v_expires_at
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.check_permission_level TO authenticated;

-- RPC: Record fraud detection event
CREATE OR REPLACE FUNCTION security.record_fraud_event(
  p_tenant_id UUID,
  p_user_id UUID,
  p_pattern_type TEXT,
  p_risk_score INT,
  p_evidence JSONB
)
RETURNS BIGINT AS $$
DECLARE
  v_suspicious_id BIGINT;
  v_total_risk INT;
  v_rule_id BIGINT;
BEGIN
  -- Get the fraud detection rule ID
  SELECT id INTO v_rule_id
  FROM security.fraud_detection_rule
  WHERE tenant_id = p_tenant_id
    AND pattern_type = p_pattern_type
    AND is_active = true
  LIMIT 1;

  -- Insert suspicious activity
  INSERT INTO security.suspicious_activity (
    tenant_id, user_id, rule_id, pattern_type, risk_score, evidence
  ) VALUES (
    p_tenant_id, p_user_id, v_rule_id, p_pattern_type, p_risk_score, p_evidence
  )
  RETURNING id INTO v_suspicious_id;

  -- Update or create user fraud risk
  INSERT INTO security.user_fraud_risk (
    tenant_id, user_id, total_risk_score, incident_count, last_incident_at
  ) VALUES (
    p_tenant_id, p_user_id, p_risk_score, 1, now()
  )
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET
    total_risk_score = security.user_fraud_risk.total_risk_score + p_risk_score,
    incident_count = security.user_fraud_risk.incident_count + 1,
    last_incident_at = now();

  RETURN v_suspicious_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.record_fraud_event TO authenticated;

-- RPC: Detect user behavior anomaly
CREATE OR REPLACE FUNCTION security.detect_behavior_anomaly(
  p_tenant_id UUID,
  p_user_id UUID,
  p_action_type TEXT,
  p_actual_count INT,
  p_actual_data_size_mb DECIMAL
)
RETURNS JSONB AS $$
DECLARE
  v_baseline RECORD;
  v_deviation_percent INT;
  v_anomaly_score INT := 0;
  v_anomaly_reason TEXT := '';
  v_is_anomaly BOOLEAN := false;
BEGIN
  -- Get baseline for this user and action
  SELECT * INTO v_baseline
  FROM security.user_behavior_baseline
  WHERE tenant_id = p_tenant_id
    AND user_id = p_user_id
    AND action_type = p_action_type
  LIMIT 1;

  IF v_baseline IS NULL THEN
    -- No baseline yet; insert one
    INSERT INTO security.user_behavior_baseline (
      tenant_id, user_id, action_type,
      typical_daily_count, typical_daily_data_mb
    ) VALUES (
      p_tenant_id, p_user_id, p_action_type,
      p_actual_count, p_actual_data_size_mb
    );
    RETURN jsonb_build_object(
      'is_anomaly', false,
      'reason', 'baseline_created',
      'anomaly_score', 0
    );
  END IF;

  -- Calculate deviation
  v_deviation_percent := ROUND(((p_actual_count - v_baseline.typical_daily_count)::FLOAT / GREATEST(v_baseline.typical_daily_count, 1)) * 100);

  -- Check if deviation exceeds threshold
  IF v_deviation_percent > (v_baseline.anomaly_threshold_multiplier * 100) THEN
    v_is_anomaly := true;
    v_anomaly_score := 60;
    v_anomaly_reason := 'volume_spike: ' || v_deviation_percent || '%';
  END IF;

  -- Log anomaly if detected
  IF v_is_anomaly THEN
    INSERT INTO security.user_behavior_anomaly (
      tenant_id, user_id, action_type,
      baseline_typical_count, actual_count, deviation_percent,
      expected_data_size_mb, actual_data_size_mb,
      anomaly_score, anomaly_reason
    ) VALUES (
      p_tenant_id, p_user_id, p_action_type,
      v_baseline.typical_daily_count, p_actual_count, v_deviation_percent,
      v_baseline.typical_daily_data_mb, p_actual_data_size_mb,
      v_anomaly_score, v_anomaly_reason
    );
  END IF;

  RETURN jsonb_build_object(
    'is_anomaly', v_is_anomaly,
    'deviation_percent', v_deviation_percent,
    'anomaly_score', v_anomaly_score,
    'reason', v_anomaly_reason
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.detect_behavior_anomaly TO authenticated;

-- RPC: Get secrets vault for admin (never returns actual secret value)
CREATE OR REPLACE FUNCTION security.list_secrets_metadata(
  p_tenant_id UUID
)
RETURNS TABLE (
  id BIGINT,
  service_name TEXT,
  secret_type TEXT,
  key_prefix TEXT,
  environment TEXT,
  rotation_schedule_days INT,
  last_rotated_at TIMESTAMP,
  next_rotation_at TIMESTAMP,
  is_active BOOLEAN,
  days_until_rotation INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sv.id,
    sv.service_name,
    sv.secret_type,
    sv.key_prefix,
    sv.environment,
    sv.rotation_schedule_days,
    sv.last_rotated_at,
    sv.next_rotation_at,
    sv.is_active,
    EXTRACT(DAY FROM (sv.next_rotation_at - now()))::INT
  FROM security.secrets_vault sv
  WHERE sv.tenant_id = p_tenant_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION security.list_secrets_metadata TO authenticated;

-- Notify PostgREST
NOTIFY pgrst, 'reload schema';
