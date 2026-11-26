-- GODMODE GOVERNANCE PHASE 2: ECOSYSTEM RPC FUNCTIONS (2301)
-- Core business logic for partner onboarding, compliance scoring, tokenization, verification

-- ============================================================================
-- RPC: Onboard ecosystem partner
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_onboard_ecosystem_partner(
  p_tenant_id UUID,
  p_partner_id VARCHAR,
  p_partner_name VARCHAR,
  p_partner_type VARCHAR,
  p_industry_code VARCHAR,
  p_industry_name VARCHAR,
  p_country_code VARCHAR,
  p_governance_tier VARCHAR DEFAULT 'standard',
  p_min_compliance_threshold NUMERIC DEFAULT 75
)
RETURNS TABLE(
  success BOOLEAN,
  partner_uuid UUID,
  message TEXT
) AS $$
DECLARE
  v_partner_uuid UUID;
BEGIN
  -- Insert partner
  INSERT INTO governance_ecosystem.ecosystem_partners (
    tenant_id, partner_id, partner_name, partner_type,
    industry_code, industry_name, country_code,
    governance_tier, min_compliance_threshold
  ) VALUES (
    p_tenant_id, p_partner_id, p_partner_name, p_partner_type,
    p_industry_code, p_industry_name, p_country_code,
    p_governance_tier, p_min_compliance_threshold
  )
  ON CONFLICT (tenant_id, partner_id) DO UPDATE SET
    updated_at = now(),
    is_active = TRUE
  RETURNING id INTO v_partner_uuid;

  -- Create compliance score record
  INSERT INTO governance_ecosystem.partner_compliance_scores (partner_id)
  VALUES (v_partner_uuid)
  ON CONFLICT (partner_id) DO NOTHING;

  RETURN QUERY SELECT
    TRUE,
    v_partner_uuid,
    'Partner onboarded successfully: ' || p_partner_name;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: Calculate partner compliance score (real-time)
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_calculate_partner_compliance_score(
  p_partner_id UUID
)
RETURNS TABLE(
  compliance_score NUMERIC,
  score_calculated_at TIMESTAMP,
  rank_in_industry INT,
  percentile_in_industry NUMERIC,
  violations_90days INT,
  regulatory_compliance NUMERIC,
  control_effectiveness NUMERIC,
  audit_readiness NUMERIC
) AS $$
DECLARE
  v_regulatory_score NUMERIC;
  v_control_score NUMERIC;
  v_audit_score NUMERIC;
  v_violation_score NUMERIC;
  v_final_score NUMERIC;
  v_violations INT;
  v_industry_code VARCHAR;
  v_partner_data RECORD;
  v_rank INT;
  v_percentile NUMERIC;
BEGIN
  -- Get partner info
  SELECT p.industry_code INTO v_industry_code
  FROM governance_ecosystem.ecosystem_partners p
  WHERE p.id = p_partner_id;

  -- Calculate regulatory compliance (from violations, audit trails)
  v_regulatory_score := LEAST(100, GREATEST(0, 100 - (
    COALESCE((
      SELECT COUNT(*) * 10 FROM governance_ecosystem.transaction_verification
      WHERE transaction_verified = FALSE AND verified_at > now() - interval '90 days'
    ), 0)
  )))::NUMERIC;

  -- Calculate control effectiveness (from compliance tokens issued & verified)
  v_control_score := COALESCE((
    SELECT AVG(COALESCE(verification_count, 0) * 5)
    FROM governance_ecosystem.compliance_tokens
    WHERE issuer_tenant_id = (SELECT tenant_id FROM governance_ecosystem.ecosystem_partners WHERE id = p_partner_id)
      AND issued_at > now() - interval '90 days'
  ), 50)::NUMERIC;
  v_control_score := LEAST(100, v_control_score);

  -- Calculate audit readiness (from token freshness, verification success)
  v_audit_score := COALESCE((
    SELECT AVG(CASE
      WHEN is_revoked THEN 50
      WHEN expires_at > now() THEN 100
      ELSE 0
    END)
    FROM governance_ecosystem.compliance_tokens
    WHERE issuer_tenant_id = (SELECT tenant_id FROM governance_ecosystem.ecosystem_partners WHERE id = p_partner_id)
  ), 50)::NUMERIC;

  -- Violation history score (fewer violations = higher score)
  v_violations := COALESCE((
    SELECT COUNT(*) FROM governance_ecosystem.transaction_verification
    WHERE token_verified = FALSE AND verified_at > now() - interval '90 days'
  ), 0);
  v_violation_score := LEAST(100, GREATEST(0, 100 - (v_violations * 5)))::NUMERIC;

  -- Final score (weighted average)
  v_final_score := ROUND((
    v_regulatory_score * 0.3 +
    v_control_score * 0.3 +
    v_audit_score * 0.2 +
    v_violation_score * 0.2
  ), 2);

  -- Calculate rank and percentile
  WITH ranked_partners AS (
    SELECT
      p_partner_id as partner_id,
      ROW_NUMBER() OVER (ORDER BY v_final_score DESC) as rank,
      PERCENT_RANK() OVER (ORDER BY v_final_score DESC) * 100 as percentile
    FROM governance_ecosystem.ecosystem_partners ep
    WHERE ep.industry_code = v_industry_code
  )
  SELECT rank, percentile INTO v_rank, v_percentile
  FROM ranked_partners WHERE partner_id = p_partner_id;

  -- Update score record
  UPDATE governance_ecosystem.partner_compliance_scores
  SET
    compliance_score = v_final_score,
    regulatory_compliance = v_regulatory_score,
    control_effectiveness = v_control_score,
    audit_readiness = v_audit_score,
    violation_history_score = v_violation_score,
    violations_90days = v_violations,
    rank_in_industry = v_rank,
    percentile_in_industry = v_percentile,
    score_calculated_at = now(),
    updated_at = now()
  WHERE partner_id = p_partner_id;

  RETURN QUERY SELECT
    v_final_score,
    now(),
    v_rank,
    v_percentile,
    v_violations,
    v_regulatory_score,
    v_control_score,
    v_audit_score;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: Generate cryptographic compliance token
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_generate_compliance_token(
  p_issuer_tenant_id UUID,
  p_issuer_name VARCHAR,
  p_token_type VARCHAR,
  p_verification_target VARCHAR,
  p_verification_data JSONB,
  p_expires_in_days INT DEFAULT 365
)
RETURNS TABLE(
  token_id UUID,
  token_value VARCHAR,
  token_public_key VARCHAR,
  expires_at TIMESTAMP,
  message TEXT
) AS $$
DECLARE
  v_token_id UUID;
  v_token_value VARCHAR;
  v_public_key VARCHAR;
  v_signature VARCHAR;
  v_expires_at TIMESTAMP;
BEGIN
  -- Generate token hash (simulated crypto)
  v_token_value := 'token_' || encode(gen_random_bytes(32), 'hex');
  v_public_key := encode(gen_random_bytes(16), 'hex');
  v_signature := encode(gen_random_bytes(64), 'hex');
  v_expires_at := now() + (p_expires_in_days || ' days')::interval;

  -- Insert token
  INSERT INTO governance_ecosystem.compliance_tokens (
    issuer_tenant_id, issuer_name, token_type, token_value,
    token_public_key, token_signature, verification_target,
    verification_data, expires_at
  ) VALUES (
    p_issuer_tenant_id, p_issuer_name, p_token_type, v_token_value,
    v_public_key, v_signature, p_verification_target,
    p_verification_data, v_expires_at
  )
  RETURNING id INTO v_token_id;

  RETURN QUERY SELECT
    v_token_id,
    v_token_value,
    v_public_key,
    v_expires_at,
    'Compliance token generated: ' || p_token_type;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: Verify transaction with compliance token
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_verify_transaction_with_token(
  p_transaction_id VARCHAR,
  p_transaction_type VARCHAR,
  p_tenant_id UUID,
  p_token_id UUID
)
RETURNS TABLE(
  verification_id UUID,
  token_verified BOOLEAN,
  verification_status VARCHAR,
  can_proceed BOOLEAN,
  block_reason TEXT,
  message TEXT
) AS $$
DECLARE
  v_verification_id UUID;
  v_token_valid BOOLEAN;
  v_verification_status VARCHAR;
  v_can_proceed BOOLEAN;
  v_block_reason TEXT;
  v_token_expired BOOLEAN;
  v_token_revoked BOOLEAN;
BEGIN
  -- Check token validity
  SELECT
    is_revoked,
    expires_at < now()
  INTO v_token_revoked, v_token_expired
  FROM governance_ecosystem.compliance_tokens
  WHERE id = p_token_id;

  v_token_valid := NOT v_token_revoked AND NOT v_token_expired;

  -- Determine verification status
  IF v_token_revoked THEN
    v_verification_status := 'failed';
    v_block_reason := 'Token has been revoked';
    v_can_proceed := FALSE;
  ELSIF v_token_expired THEN
    v_verification_status := 'expired';
    v_block_reason := 'Token has expired';
    v_can_proceed := FALSE;
  ELSE
    v_verification_status := 'verified';
    v_block_reason := NULL;
    v_can_proceed := TRUE;
  END IF;

  -- Record verification
  INSERT INTO governance_ecosystem.transaction_verification (
    transaction_id, transaction_type, tenant_id,
    token_id, token_verified, verification_status,
    verified_at, can_proceed, block_reason
  ) VALUES (
    p_transaction_id, p_transaction_type, p_tenant_id,
    p_token_id, v_token_valid, v_verification_status,
    now(), v_can_proceed, v_block_reason
  )
  RETURNING id INTO v_verification_id;

  -- Increment token verification count
  UPDATE governance_ecosystem.compliance_tokens
  SET
    verification_count = verification_count + 1,
    last_verified_at = now()
  WHERE id = p_token_id;

  RETURN QUERY SELECT
    v_verification_id,
    v_token_valid,
    v_verification_status,
    v_can_proceed,
    v_block_reason,
    'Transaction verification: ' || v_verification_status;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: Rank ecosystem by compliance (leaderboard)
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_rank_ecosystem_by_compliance(
  p_tenant_id UUID,
  p_industry_code VARCHAR DEFAULT NULL,
  p_country_code VARCHAR DEFAULT NULL,
  p_limit INT DEFAULT 50
)
RETURNS TABLE(
  rank INT,
  partner_name VARCHAR,
  partner_id VARCHAR,
  compliance_score NUMERIC,
  percentile_in_industry NUMERIC,
  violations_90days INT,
  governance_tier VARCHAR,
  score_calculated_at TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ROW_NUMBER() OVER (ORDER BY pcs.compliance_score DESC) as rank,
    ep.partner_name,
    ep.partner_id,
    pcs.compliance_score,
    pcs.percentile_in_industry,
    pcs.violations_90days,
    ep.governance_tier,
    pcs.score_calculated_at
  FROM governance_ecosystem.ecosystem_partners ep
  JOIN governance_ecosystem.partner_compliance_scores pcs ON ep.id = pcs.partner_id
  WHERE ep.tenant_id = p_tenant_id
    AND ep.is_active = TRUE
    AND (p_industry_code IS NULL OR ep.industry_code = p_industry_code)
    AND (p_country_code IS NULL OR ep.country_code = p_country_code)
  ORDER BY pcs.compliance_score DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: Get industry benchmarks
-- ============================================================================

CREATE OR REPLACE FUNCTION governance_ecosystem.rpc_get_industry_benchmarks(
  p_industry_code VARCHAR,
  p_country_code VARCHAR DEFAULT NULL
)
RETURNS TABLE(
  benchmark_date DATE,
  total_companies_ranked INT,
  avg_compliance_score NUMERIC,
  median_compliance_score NUMERIC,
  percentile_90_score NUMERIC,
  percentile_50_score NUMERIC,
  percentile_10_score NUMERIC,
  score_improvement_percentage NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ib.benchmark_date,
    ib.total_companies_ranked,
    ib.avg_compliance_score,
    ib.median_compliance_score,
    ib.percentile_90_score,
    ib.percentile_50_score,
    ib.percentile_10_score,
    ib.score_improvement_percentage
  FROM governance_ecosystem.industry_benchmarks ib
  WHERE ib.industry_code = p_industry_code
    AND (p_country_code IS NULL OR ib.country_code = p_country_code)
  ORDER BY ib.benchmark_date DESC
  LIMIT 1;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_onboard_ecosystem_partner TO authenticated;
GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_calculate_partner_compliance_score TO authenticated;
GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_generate_compliance_token TO authenticated;
GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_verify_transaction_with_token TO authenticated;
GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_rank_ecosystem_by_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION governance_ecosystem.rpc_get_industry_benchmarks TO authenticated;
