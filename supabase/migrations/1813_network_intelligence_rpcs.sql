-- Migration 1813: Network Intelligence RPCs - Core Functions
-- Applied: 2026-11-26
-- RPC 1: Analyze Transaction Pattern

CREATE OR REPLACE FUNCTION compliance_network.analyze_transaction_pattern(
  p_tenant UUID,
  p_transaction_id TEXT,
  p_country TEXT,
  p_industry TEXT,
  p_transaction_data JSONB DEFAULT '{}'::JSONB
)
RETURNS TABLE(
  pattern_id UUID,
  pattern_match TEXT,
  confidence_score NUMERIC,
  jurisdiction_route TEXT,
  tax_impact NUMERIC,
  compliance_risk NUMERIC,
  recommended_action TEXT,
  similar_cases INTEGER
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_pattern_hash TEXT;
  v_matched_pattern UUID;
  v_confidence NUMERIC;
  v_similar_count INTEGER;
BEGIN
  -- Generate pattern hash from transaction
  v_pattern_hash := encode(
    digest(
      COALESCE(p_transaction_data->>'transaction_type', 'unknown') ||
      COALESCE(p_transaction_data->>'amount', '0') ||
      COALESCE(p_transaction_data->>'party_type', 'unknown'),
      'sha256'
    ),
    'hex'
  );

  -- Find matching pattern in network
  SELECT tp.id, tp.ai_confidence, COUNT(*)
  INTO v_matched_pattern, v_confidence, v_similar_count
  FROM compliance_network.transaction_patterns tp
  WHERE tp.tenant_id = p_tenant
    AND tp.pattern_hash = v_pattern_hash
  GROUP BY tp.id, tp.ai_confidence
  LIMIT 1;

  -- If pattern exists, return it; otherwise create baseline
  IF v_matched_pattern IS NOT NULL THEN
    RETURN QUERY
    SELECT
      v_matched_pattern,
      'High Match'::TEXT,
      v_confidence,
      (SELECT jurisdiction_route FROM compliance_network.transaction_patterns WHERE id = v_matched_pattern),
      (SELECT tax_impact FROM compliance_network.transaction_patterns WHERE id = v_matched_pattern),
      (SELECT compliance_risk FROM compliance_network.transaction_patterns WHERE id = v_matched_pattern),
      CASE
        WHEN (SELECT compliance_risk FROM compliance_network.transaction_patterns WHERE id = v_matched_pattern) > 0.7 THEN 'Review required'
        WHEN (SELECT compliance_risk FROM compliance_network.transaction_patterns WHERE id = v_matched_pattern) > 0.4 THEN 'Monitor closely'
        ELSE 'Proceed with standard controls'
      END::TEXT,
      v_similar_count;
  ELSE
    -- Create new pattern entry
    INSERT INTO compliance_network.transaction_patterns (
      tenant_id,
      pattern_hash,
      pattern_name,
      jurisdiction_route,
      tax_impact,
      compliance_risk,
      frequency,
      ai_confidence,
      sample_transactions
    ) VALUES (
      p_tenant,
      v_pattern_hash,
      'Pattern_' || substring(v_pattern_hash, 1, 8),
      p_country,
      COALESCE((p_transaction_data->>'amount')::NUMERIC, 0),
      0.5,
      1,
      0.3,
      JSONB_BUILD_ARRAY(p_transaction_data)
    )
    RETURNING id INTO v_matched_pattern;

    RETURN QUERY
    SELECT
      v_matched_pattern,
      'New Pattern'::TEXT,
      0.3::NUMERIC,
      p_country::TEXT,
      COALESCE((p_transaction_data->>'amount')::NUMERIC, 0),
      0.5::NUMERIC,
      'Requires network validation'::TEXT,
      0::INTEGER;
  END IF;
END;
$function$;

-- RPC 2: Predict Regulatory Changes
CREATE OR REPLACE FUNCTION compliance_network.predict_regulatory_change(
  p_tenant UUID,
  p_country TEXT,
  p_days_ahead INTEGER DEFAULT 90
)
RETURNS TABLE(
  country TEXT,
  predicted_change TEXT,
  probability NUMERIC,
  affected_companies INTEGER,
  impact_severity TEXT,
  recommended_preparation TEXT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_predictions JSONB;
BEGIN
  -- Get latest compliance intelligence for country
  SELECT ci.predicted_changes_90d INTO v_predictions
  FROM compliance_network.compliance_intelligence ci
  WHERE ci.tenant_id = p_tenant
    AND ci.country = p_country
  ORDER BY ci.updated_at DESC
  LIMIT 1;

  -- If no predictions exist, return empty
  IF v_predictions IS NULL THEN
    v_predictions := '[]'::JSONB;
  END IF;

  -- Return predictions
  RETURN QUERY
  SELECT
    p_country::TEXT,
    (elem->>'description')::TEXT,
    ((elem->>'probability')::NUMERIC)::NUMERIC,
    ((elem->>'affected_companies')::INTEGER)::INTEGER,
    (elem->>'severity')::TEXT,
    (elem->>'preparation')::TEXT
  FROM jsonb_array_elements(v_predictions) elem;
END;
$function$;

-- RPC 3: Get Network Insights
CREATE OR REPLACE FUNCTION compliance_network.get_network_insights(
  p_tenant UUID,
  p_company_id UUID,
  p_limit INTEGER DEFAULT 10
)
RETURNS TABLE(
  pattern_id UUID,
  pattern_type TEXT,
  country TEXT,
  industry TEXT,
  success_rate NUMERIC,
  total_cases INTEGER,
  audit_history JSONB,
  similar_companies_count INTEGER
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  RETURN QUERY
  SELECT
    rp.id,
    rp.pattern_type,
    rp.country,
    rp.industry,
    rp.success_rate,
    rp.total_cases,
    rp.audit_history,
    COUNT(DISTINCT afl.company_id)::INTEGER
  FROM compliance_network.regulatory_patterns rp
  LEFT JOIN compliance_network.audit_feedback_logs afl
    ON rp.id::TEXT LIKE '%' || afl.company_id::TEXT || '%'
  WHERE rp.tenant_id = p_tenant
    AND rp.success_rate > 0.6
  GROUP BY rp.id, rp.pattern_type, rp.country, rp.industry, rp.success_rate, rp.total_cases, rp.audit_history
  ORDER BY rp.success_rate DESC, rp.total_cases DESC
  LIMIT p_limit;
END;
$function$;

-- RPC 4: Get Audit Success Rate
CREATE OR REPLACE FUNCTION compliance_network.get_audit_success_rate(
  p_tenant UUID,
  p_country TEXT,
  p_industry TEXT
)
RETURNS TABLE(
  country TEXT,
  industry TEXT,
  success_rate NUMERIC,
  total_audits INTEGER,
  passed_audits INTEGER,
  failed_audits INTEGER,
  pending_audits INTEGER
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  RETURN QUERY
  SELECT
    p_country::TEXT,
    p_industry::TEXT,
    COALESCE(rp.success_rate, 0)::NUMERIC,
    rp.total_cases::INTEGER,
    rp.passed_cases::INTEGER,
    (rp.total_cases - rp.passed_cases)::INTEGER,
    (SELECT COUNT(*) FROM compliance_network.audit_feedback_logs
     WHERE tenant_id = p_tenant AND audit_outcome = 'pending_resolution')::INTEGER
  FROM compliance_network.regulatory_patterns rp
  WHERE rp.tenant_id = p_tenant
    AND rp.country = p_country
    AND rp.industry = p_industry
    AND rp.pattern_type IN ('audit_response', 'tax_filing')
  ORDER BY rp.success_rate DESC
  LIMIT 1;
END;
$function$;
