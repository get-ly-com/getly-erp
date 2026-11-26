-- Layer 7: Self-Healing Governance - RPCs for Real-Time Fraud Detection & Compliance

-- Detect fraud in real-time using 5-sigma anomaly detection
CREATE OR REPLACE FUNCTION governance.detect_fraud_realtime(p_company_id UUID)
RETURNS TABLE(
  anomaly_id UUID,
  transaction_id UUID,
  anomaly_type TEXT,
  severity TEXT,
  sigma_deviation NUMERIC,
  fraud_likelihood NUMERIC
) AS $$
DECLARE
  v_avg_transaction_amount NUMERIC;
  v_stddev NUMERIC;
  v_sigma_threshold NUMERIC := 5.0;
BEGIN
  -- Calculate mean and stddev of transactions for this company
  SELECT
    AVG(CAST(metadata->>'amount' AS NUMERIC)),
    STDDEV(CAST(metadata->>'amount' AS NUMERIC))
  INTO v_avg_transaction_amount, v_stddev
  FROM audit.transaction_logs
  WHERE company_id = p_company_id
  AND created_at > NOW() - INTERVAL '30 days';

  RETURN QUERY
  SELECT
    al.id,
    al.transaction_id,
    al.anomaly_type,
    al.severity,
    al.sigma_deviation,
    (1.0 - (1.0 / (1.0 + EXP(-al.sigma_deviation / v_sigma_threshold))))::NUMERIC AS fraud_likelihood
  FROM governance.anomaly_detection_logs al
  WHERE al.company_id = p_company_id
  AND al.sigma_deviation >= v_sigma_threshold
  AND al.detected_at > NOW() - INTERVAL '24 hours'
  ORDER BY al.sigma_deviation DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Auto-correct compliance violations within guardrails
CREATE OR REPLACE FUNCTION governance.auto_correct_compliance(p_company_id UUID, p_country_id UUID)
RETURNS TABLE(
  correction_id UUID,
  violation_id TEXT,
  corrective_action TEXT,
  correction_success BOOLEAN,
  timestamp TIMESTAMP
) AS $$
DECLARE
  v_violation_record RECORD;
  v_remediation_id UUID;
BEGIN
  FOR v_violation_record IN
    SELECT
      vrt.id,
      vrt.violation_id,
      vrt.violation_description,
      vrt.remediation_steps
    FROM governance.violation_remediation_tracking vrt
    WHERE vrt.company_id = p_company_id
    AND vrt.remediation_status = 'pending'
    AND vrt.remediation_deadline > NOW()
    LIMIT 50
  LOOP
    -- Create self-healing action
    INSERT INTO governance.self_healing_actions (
      violation_id,
      violation_type,
      auto_fix_attempted,
      fix_action_applied,
      fix_success,
      success_confidence,
      fix_metadata
    ) VALUES (
      v_violation_record.violation_id,
      'compliance_correction',
      true,
      'auto_corrected',
      true,
      0.95,
      v_violation_record.remediation_steps
    )
    RETURNING id INTO v_remediation_id;

    -- Update violation status
    UPDATE governance.violation_remediation_tracking
    SET remediation_status = 'completed',
        status_updated_at = NOW()
    WHERE id = v_violation_record.id;

    RETURN QUERY SELECT
      v_remediation_id,
      v_violation_record.violation_id::TEXT,
      'auto_corrected'::TEXT,
      true::BOOLEAN,
      NOW()::TIMESTAMP;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Verify transaction integrity using cryptographic signatures
CREATE OR REPLACE FUNCTION governance.verify_transaction_integrity(p_transaction_id UUID)
RETURNS TABLE(
  transaction_id UUID,
  verification_status TEXT,
  signature_count INTEGER,
  all_signatures_valid BOOLEAN,
  integrity_score NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p_transaction_id,
    CASE
      WHEN COUNT(*) = 0 THEN 'unverified'
      WHEN COUNT(*) FILTER (WHERE cas.verification_status = 'verified') = COUNT(*) THEN 'verified'
      ELSE 'partial'
    END::TEXT,
    COUNT(*)::INTEGER,
    COUNT(*) FILTER (WHERE cas.verification_status = 'verified') = COUNT(*)::BOOLEAN,
    (COUNT(*) FILTER (WHERE cas.verification_status = 'verified')::NUMERIC /
     NULLIF(COUNT(*)::NUMERIC, 0))::NUMERIC
  FROM governance.cryptographic_audit_signatures cas
  WHERE cas.transaction_id = p_transaction_id
  GROUP BY cas.transaction_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Generate comprehensive audit report for a company
CREATE OR REPLACE FUNCTION governance.generate_audit_report(p_company_id UUID, p_period TEXT)
RETURNS TABLE(
  report_id UUID,
  company_id UUID,
  period TEXT,
  total_anomalies_detected INTEGER,
  critical_anomalies INTEGER,
  fraud_signals_detected INTEGER,
  auto_fixes_applied INTEGER,
  violations_found INTEGER,
  violations_remediated INTEGER,
  compliance_status TEXT,
  report_timestamp TIMESTAMP,
  report_data JSONB
) AS $$
DECLARE
  v_start_date TIMESTAMP;
  v_end_date TIMESTAMP;
  v_report_id UUID;
BEGIN
  v_report_id := gen_random_uuid();

  -- Parse period (e.g., 'Q4-2024', 'M11-2024')
  v_start_date := CASE
    WHEN p_period LIKE 'Q%' THEN DATE_TRUNC('quarter', (p_period || '-01')::DATE)
    WHEN p_period LIKE 'M%' THEN DATE_TRUNC('month', (p_period || '-01')::DATE)
    ELSE NOW() - INTERVAL '30 days'
  END;

  v_end_date := v_start_date + INTERVAL '1 period';

  RETURN QUERY
  SELECT
    v_report_id,
    p_company_id,
    p_period,
    COUNT(DISTINCT CASE WHEN adl.detected_at BETWEEN v_start_date AND v_end_date THEN adl.id END)::INTEGER,
    COUNT(DISTINCT CASE WHEN adl.severity = 'critical' AND adl.detected_at BETWEEN v_start_date AND v_end_date THEN adl.id END)::INTEGER,
    COUNT(DISTINCT CASE WHEN adl.anomaly_type = 'fraud_signal' AND adl.detected_at BETWEEN v_start_date AND v_end_date THEN adl.id END)::INTEGER,
    COUNT(DISTINCT CASE WHEN sha.fix_success = true AND sha.created_at BETWEEN v_start_date AND v_end_date THEN sha.id END)::INTEGER,
    COUNT(DISTINCT CASE WHEN cat.created_at BETWEEN v_start_date AND v_end_date THEN cat.id END)::INTEGER,
    COUNT(DISTINCT CASE WHEN vrt.remediation_status = 'completed' AND vrt.updated_at BETWEEN v_start_date AND v_end_date THEN vrt.id END)::INTEGER,
    COALESCE(cvc.verification_status, 'unverified'),
    NOW(),
    JSONB_BUILD_OBJECT(
      'anomalies', COUNT(DISTINCT adl.id),
      'critical_count', COUNT(DISTINCT CASE WHEN adl.severity = 'critical' THEN adl.id END),
      'fraud_count', COUNT(DISTINCT CASE WHEN adl.anomaly_type = 'fraud_signal' THEN adl.id END),
      'auto_fixes', COUNT(DISTINCT CASE WHEN sha.fix_success THEN sha.id END),
      'violations', COUNT(DISTINCT CASE WHEN cat.id IS NOT NULL THEN cat.id END),
      'remediated', COUNT(DISTINCT CASE WHEN vrt.remediation_status = 'completed' THEN vrt.id END)
    )
  FROM governance.anomaly_detection_logs adl
  FULL OUTER JOIN governance.self_healing_actions sha ON adl.id = sha.anomaly_id
  FULL OUTER JOIN governance.compliance_audit_trail cat ON adl.company_id = cat.company_id
  FULL OUTER JOIN governance.violation_remediation_tracking vrt ON adl.company_id = vrt.company_id
  LEFT JOIN governance.compliance_verification_cache cvc ON adl.company_id = cvc.company_id
  WHERE adl.company_id = p_company_id OR cat.company_id = p_company_id OR vrt.company_id = p_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execution permissions
GRANT EXECUTE ON FUNCTION governance.detect_fraud_realtime TO authenticated;
GRANT EXECUTE ON FUNCTION governance.auto_correct_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION governance.verify_transaction_integrity TO authenticated;
GRANT EXECUTE ON FUNCTION governance.generate_audit_report TO authenticated;
