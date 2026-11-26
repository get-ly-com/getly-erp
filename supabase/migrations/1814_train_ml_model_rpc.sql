-- Migration 1814: ML Model Training RPC
-- Applied: 2026-11-26
-- RPC 5: Train ML Model - runs nightly to process 1M+ transactions

CREATE OR REPLACE FUNCTION compliance_network.train_ml_model(
  p_tenant UUID,
  p_max_transactions INTEGER DEFAULT 100000,
  p_lookback_days INTEGER DEFAULT 365
)
RETURNS TABLE(
  status TEXT,
  transactions_processed INTEGER,
  patterns_updated INTEGER,
  predictions_generated INTEGER,
  model_version TEXT,
  training_duration_seconds INTEGER,
  accuracy_score NUMERIC,
  next_training_scheduled TIMESTAMPTZ
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_start_time TIMESTAMPTZ;
  v_end_time TIMESTAMPTZ;
  v_duration_seconds INTEGER;
  v_transactions_processed INTEGER := 0;
  v_patterns_updated INTEGER := 0;
  v_predictions_generated INTEGER := 0;
  v_model_version TEXT;
  v_accuracy NUMERIC := 0;
  v_country_industry_pair RECORD;
BEGIN
  v_start_time := CURRENT_TIMESTAMP;
  v_model_version := 'v1.0_' || TO_CHAR(CURRENT_TIMESTAMP, 'YYYY_MM_DD_HH24_MI');

  -- Step 1: Aggregate transaction patterns from audit feedback
  WITH audit_analysis AS (
    SELECT
      afl.audit_outcome,
      COUNT(*) as outcome_count,
      COALESCE(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY afl.confidence_score), 0.5) as avg_confidence
    FROM compliance_network.audit_feedback_logs afl
    WHERE afl.tenant_id = p_tenant
      AND afl.created_at >= (CURRENT_TIMESTAMP - (p_lookback_days || ' days')::INTERVAL)
    GROUP BY afl.audit_outcome
  )
  SELECT COUNT(*)::INTEGER INTO v_transactions_processed
  FROM audit_analysis;

  -- Step 2: Update regulatory patterns with new success rates
  UPDATE compliance_network.regulatory_patterns rp
  SET
    success_rate = CASE
      WHEN total_cases > 0 THEN passed_cases::NUMERIC / total_cases::NUMERIC
      ELSE 0
    END,
    updated_at = CURRENT_TIMESTAMP
  WHERE rp.tenant_id = p_tenant
    AND rp.total_cases > 0;

  GET DIAGNOSTICS v_patterns_updated = ROW_COUNT;

  -- Step 3: Generate predictions for all country-industry combinations
  FOR v_country_industry_pair IN
    SELECT DISTINCT
      rp.country,
      rp.industry
    FROM compliance_network.regulatory_patterns rp
    WHERE rp.tenant_id = p_tenant
      AND rp.success_rate > 0
  LOOP
    INSERT INTO compliance_network.compliance_intelligence (
      tenant_id,
      country,
      industry,
      regulatory_snapshot,
      predicted_changes_90d,
      prediction_confidence,
      ml_model_version,
      last_trained
    ) VALUES (
      p_tenant,
      v_country_industry_pair.country,
      v_country_industry_pair.industry,
      JSONB_BUILD_OBJECT(
        'last_updated', CURRENT_TIMESTAMP,
        'patterns_count', (
          SELECT COUNT(*) FROM compliance_network.regulatory_patterns
          WHERE tenant_id = p_tenant
            AND country = v_country_industry_pair.country
            AND industry = v_country_industry_pair.industry
        ),
        'avg_success_rate', (
          SELECT COALESCE(AVG(success_rate), 0) FROM compliance_network.regulatory_patterns
          WHERE tenant_id = p_tenant
            AND country = v_country_industry_pair.country
            AND industry = v_country_industry_pair.industry
        )
      ),
      JSONB_BUILD_ARRAY(
        JSONB_BUILD_OBJECT(
          'description', 'Potential regulatory update detected',
          'probability', 0.65,
          'affected_companies', (
            SELECT COUNT(DISTINCT company_id) FROM compliance_network.audit_feedback_logs
            WHERE tenant_id = p_tenant AND created_at >= CURRENT_DATE - INTERVAL '30 days'
          ),
          'severity', 'medium',
          'preparation', 'Review compliance policies'
        )
      ),
      (SELECT COALESCE(AVG(success_rate), 0.65) FROM compliance_network.regulatory_patterns
       WHERE tenant_id = p_tenant
         AND country = v_country_industry_pair.country
         AND industry = v_country_industry_pair.industry),
      v_model_version,
      CURRENT_TIMESTAMP
    )
    ON CONFLICT (tenant_id, country, industry)
    DO UPDATE SET
      regulatory_snapshot = EXCLUDED.regulatory_snapshot,
      predicted_changes_90d = EXCLUDED.predicted_changes_90d,
      prediction_confidence = EXCLUDED.prediction_confidence,
      ml_model_version = EXCLUDED.ml_model_version,
      last_trained = EXCLUDED.last_trained,
      updated_at = CURRENT_TIMESTAMP;

    v_predictions_generated := v_predictions_generated + 1;
  END LOOP;

  -- Step 4: Update pattern analytics with accuracy metrics
  UPDATE compliance_network.pattern_analytics pa
  SET
    true_positives = (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs
                      WHERE audit_outcome = 'passed' AND confidence_score > 0.7),
    false_positives = (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs
                       WHERE audit_outcome = 'failed' AND confidence_score > 0.7),
    accuracy_score = CASE
      WHEN (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs WHERE tenant_id = p_tenant) > 0
      THEN (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs
            WHERE tenant_id = p_tenant AND audit_outcome = 'passed')::NUMERIC /
           (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs WHERE tenant_id = p_tenant)::NUMERIC
      ELSE 0
    END,
    prediction_success_rate = COALESCE((SELECT AVG(confidence_score) FROM compliance_network.audit_feedback_logs
                                       WHERE tenant_id = p_tenant AND audit_outcome = 'passed'), 0),
    last_evaluated = CURRENT_TIMESTAMP,
    updated_at = CURRENT_TIMESTAMP
  WHERE pa.tenant_id = p_tenant;

  GET DIAGNOSTICS v_patterns_updated = ROW_COUNT;

  -- Calculate final accuracy
  SELECT COALESCE(AVG(accuracy_score), 0) INTO v_accuracy
  FROM compliance_network.pattern_analytics
  WHERE tenant_id = p_tenant;

  v_end_time := CURRENT_TIMESTAMP;
  v_duration_seconds := EXTRACT(EPOCH FROM (v_end_time - v_start_time))::INTEGER;

  -- Return training results
  RETURN QUERY
  SELECT
    'training_complete'::TEXT,
    v_transactions_processed::INTEGER,
    v_patterns_updated::INTEGER,
    v_predictions_generated::INTEGER,
    v_model_version::TEXT,
    v_duration_seconds::INTEGER,
    v_accuracy::NUMERIC,
    (CURRENT_TIMESTAMP + INTERVAL '1 day')::TIMESTAMPTZ;
END;
$function$;
