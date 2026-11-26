-- Migration 1815: Network Intelligence Views & Helper Functions
-- Applied: 2026-11-26

-- View 1: Network Pattern Dashboard View
CREATE OR REPLACE VIEW compliance_network.pattern_dashboard AS
SELECT
  rp.id,
  rp.country,
  rp.industry,
  rp.pattern_type,
  rp.compliance_outcome,
  rp.success_rate,
  rp.total_cases,
  rp.passed_cases,
  COUNT(DISTINCT afl.company_id) as companies_using_pattern,
  COUNT(DISTINCT afl.id) as total_audit_outcomes,
  rp.created_at,
  rp.updated_at
FROM compliance_network.regulatory_patterns rp
LEFT JOIN compliance_network.audit_feedback_logs afl
  ON rp.country = afl.id::TEXT
GROUP BY rp.id, rp.country, rp.industry, rp.pattern_type, rp.compliance_outcome,
         rp.success_rate, rp.total_cases, rp.passed_cases, rp.created_at, rp.updated_at;

-- View 2: Company Peer Patterns View
CREATE OR REPLACE VIEW compliance_network.company_peer_patterns AS
SELECT DISTINCT
  rp.country,
  rp.industry,
  rp.pattern_type,
  rp.success_rate,
  rp.total_cases,
  rp.compliance_outcome,
  rp.json_metadata
FROM compliance_network.regulatory_patterns rp
WHERE rp.success_rate > 0.5
ORDER BY rp.success_rate DESC, rp.total_cases DESC;

-- View 3: Predictive Alerts View
CREATE OR REPLACE VIEW compliance_network.predictive_alerts AS
SELECT
  ci.country,
  ci.industry,
  ci.prediction_confidence,
  jsonb_array_elements(ci.predicted_changes_90d)->>'description' as change_description,
  (jsonb_array_elements(ci.predicted_changes_90d)->>'probability')::numeric as probability,
  (jsonb_array_elements(ci.predicted_changes_90d)->>'affected_companies')::integer as affected_companies,
  jsonb_array_elements(ci.predicted_changes_90d)->>'severity' as severity,
  jsonb_array_elements(ci.predicted_changes_90d)->>'preparation' as preparation,
  ci.last_trained,
  ci.ml_model_version
FROM compliance_network.compliance_intelligence ci
WHERE ci.prediction_confidence > 0.5;

-- Helper Function 1: Get Top Patterns for Company
CREATE OR REPLACE FUNCTION compliance_network.get_top_patterns_for_company(
  p_tenant UUID,
  p_country TEXT,
  p_industry TEXT,
  p_limit INTEGER DEFAULT 10
)
RETURNS TABLE(
  pattern_id UUID,
  pattern_type TEXT,
  success_rate NUMERIC,
  total_cases INTEGER,
  companies_using INTEGER,
  recommended BOOLEAN
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  RETURN QUERY
  SELECT
    rp.id,
    rp.pattern_type,
    rp.success_rate,
    rp.total_cases,
    COUNT(DISTINCT afl.company_id)::INTEGER,
    (rp.success_rate > 0.75)::BOOLEAN
  FROM compliance_network.regulatory_patterns rp
  LEFT JOIN compliance_network.audit_feedback_logs afl ON TRUE
  WHERE rp.tenant_id = p_tenant
    AND rp.country = p_country
    AND rp.industry = p_industry
  GROUP BY rp.id, rp.pattern_type, rp.success_rate, rp.total_cases
  ORDER BY rp.success_rate DESC, rp.total_cases DESC
  LIMIT p_limit;
END;
$function$;

-- Helper Function 2: Log Audit Outcome to Network
CREATE OR REPLACE FUNCTION compliance_network.log_audit_outcome(
  p_tenant UUID,
  p_company_id UUID,
  p_transaction_id TEXT,
  p_audit_outcome TEXT,
  p_resolution TEXT,
  p_confidence NUMERIC DEFAULT 0.5
)
RETURNS TABLE(
  logged BOOLEAN,
  pattern_updated BOOLEAN,
  network_improvement NUMERIC
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_logged BOOLEAN := FALSE;
  v_updated BOOLEAN := FALSE;
  v_improvement NUMERIC := 0;
BEGIN
  -- Insert audit feedback
  INSERT INTO compliance_network.audit_feedback_logs (
    tenant_id,
    company_id,
    transaction_id,
    audit_outcome,
    resolution,
    confidence_score
  ) VALUES (
    p_tenant,
    p_company_id,
    p_transaction_id,
    p_audit_outcome,
    p_resolution,
    p_confidence
  );

  v_logged := TRUE;

  -- Update patterns if outcome is 'passed'
  IF p_audit_outcome = 'passed' THEN
    UPDATE compliance_network.regulatory_patterns
    SET
      passed_cases = passed_cases + 1,
      total_cases = total_cases + 1,
      success_rate = (passed_cases + 1)::NUMERIC / (total_cases + 1)::NUMERIC
    WHERE tenant_id = p_tenant
      AND total_cases > 0;

    GET DIAGNOSTICS v_updated = ROW_COUNT;

    SELECT MAX(success_rate) - 0.5 INTO v_improvement
    FROM compliance_network.regulatory_patterns
    WHERE tenant_id = p_tenant;
  ELSE
    UPDATE compliance_network.regulatory_patterns
    SET total_cases = total_cases + 1
    WHERE tenant_id = p_tenant;
  END IF;

  RETURN QUERY SELECT v_logged, v_updated, COALESCE(v_improvement, 0);
END;
$function$;

-- Helper Function 3: Get Network Statistics
CREATE OR REPLACE FUNCTION compliance_network.get_network_statistics(
  p_tenant UUID
)
RETURNS TABLE(
  total_patterns INTEGER,
  total_audit_logs INTEGER,
  average_success_rate NUMERIC,
  countries_covered INTEGER,
  industries_covered INTEGER,
  model_version TEXT,
  last_training TIMESTAMPTZ
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  RETURN QUERY
  SELECT
    (SELECT COUNT(*) FROM compliance_network.regulatory_patterns WHERE tenant_id = p_tenant)::INTEGER,
    (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs WHERE tenant_id = p_tenant)::INTEGER,
    (SELECT COALESCE(AVG(success_rate), 0) FROM compliance_network.regulatory_patterns WHERE tenant_id = p_tenant)::NUMERIC,
    (SELECT COUNT(DISTINCT country) FROM compliance_network.regulatory_patterns WHERE tenant_id = p_tenant)::INTEGER,
    (SELECT COUNT(DISTINCT industry) FROM compliance_network.regulatory_patterns WHERE tenant_id = p_tenant)::INTEGER,
    (SELECT ml_model_version FROM compliance_network.compliance_intelligence WHERE tenant_id = p_tenant ORDER BY last_trained DESC LIMIT 1)::TEXT,
    (SELECT MAX(last_trained) FROM compliance_network.compliance_intelligence WHERE tenant_id = p_tenant)::TIMESTAMPTZ;
END;
$function$;
