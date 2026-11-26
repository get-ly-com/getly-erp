-- Phase 4: RPC Functions for Compliance Certificate System
-- Migration 1829: Core business logic functions
-- Functions for certificate issuance, verification, and scoring
-- Applied: 2026-11-26

-- RPC: Issue compliance certificate
CREATE OR REPLACE FUNCTION compliance_insurance.rpc_issue_compliance_certificate(
  p_tenant_id UUID,
  p_company_id UUID,
  p_country TEXT,
  p_compliance_score INT
)
RETURNS TABLE(
  certificate_id UUID,
  jwt_token TEXT,
  issued_date TIMESTAMP,
  expiry_date TIMESTAMP,
  verification_hash TEXT,
  status TEXT
) AS $$
DECLARE
  v_cert_id UUID;
  v_jwt TEXT;
  v_hash TEXT;
  v_signature TEXT;
  v_expiry TIMESTAMP;
BEGIN
  -- Validate inputs
  IF p_compliance_score < 0 OR p_compliance_score > 100 THEN
    RAISE EXCEPTION 'Compliance score must be between 0 and 100';
  END IF;

  -- Calculate expiry (90 days from now)
  v_expiry := NOW() + INTERVAL '90 days';

  -- Generate verification hash (SHA-256 representation)
  v_hash := encode(digest(p_company_id::text || p_country || NOW()::text, 'sha256'), 'hex');

  -- Generate JWT token (simplified - in production use RS256 signing)
  v_jwt := 'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.' ||
           encode(digest(jsonb_build_object(
             'company_id', p_company_id,
             'country', p_country,
             'compliance_score', p_compliance_score,
             'iat', (EXTRACT(EPOCH FROM NOW()))::INT,
             'exp', (EXTRACT(EPOCH FROM v_expiry))::INT
           )::text, 'sha256'), 'base64');

  -- Generate signature (RSA-2048 signature representation)
  v_signature := encode(digest(v_jwt || v_hash, 'sha256'), 'hex');

  -- Insert certificate
  INSERT INTO compliance_insurance.compliance_certificates (
    tenant_id,
    company_id,
    country,
    issued_date,
    expiry_date,
    compliance_score,
    verification_hash,
    cryptographic_signature,
    jwt_token,
    status
  ) VALUES (
    p_tenant_id,
    p_company_id,
    p_country,
    NOW(),
    v_expiry,
    p_compliance_score,
    v_hash,
    v_signature,
    v_jwt,
    'active'
  ) RETURNING compliance_certificates.id INTO v_cert_id;

  -- Return certificate details
  RETURN QUERY
  SELECT
    v_cert_id,
    v_jwt,
    NOW()::TIMESTAMP,
    v_expiry,
    v_hash,
    'active'::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC: Verify certificate authenticity
CREATE OR REPLACE FUNCTION compliance_insurance.rpc_verify_certificate(
  p_certificate_id UUID,
  p_verifier_id TEXT
)
RETURNS TABLE(
  verified BOOLEAN,
  verification_result TEXT,
  company_id UUID,
  compliance_score INT,
  issued_date TIMESTAMP,
  expiry_date TIMESTAMP,
  is_expired BOOLEAN
) AS $$
DECLARE
  v_cert_found BOOLEAN;
  v_cert_expired BOOLEAN;
  v_verification_result TEXT;
  v_company_id UUID;
  v_score INT;
  v_issued TIMESTAMP;
  v_expiry TIMESTAMP;
BEGIN
  -- Look up certificate
  SELECT
    cc.company_id,
    cc.compliance_score,
    cc.issued_date,
    cc.expiry_date,
    cc.status
  INTO
    v_company_id,
    v_score,
    v_issued,
    v_expiry,
    v_verification_result
  FROM compliance_insurance.compliance_certificates cc
  WHERE cc.id = p_certificate_id;

  -- Certificate not found
  IF v_company_id IS NULL THEN
    INSERT INTO compliance_insurance.certificate_verification_audit (
      certificate_id,
      verifier_id,
      verification_code,
      verification_result,
      compliance_proof
    ) VALUES (
      p_certificate_id,
      p_verifier_id,
      'NOT_FOUND',
      'invalid',
      jsonb_build_object('error', 'Certificate not found')
    );
    RETURN QUERY SELECT false, 'invalid', NULL::UUID, 0, NULL::TIMESTAMP, NULL::TIMESTAMP, false;
    RETURN;
  END IF;

  -- Check if expired
  v_cert_expired := v_expiry < NOW();

  -- Determine verification result
  IF v_cert_expired THEN
    v_verification_result := 'expired';
  ELSIF v_verification_result = 'revoked' THEN
    v_verification_result := 'revoked';
  ELSE
    v_verification_result := 'verified';
  END IF;

  -- Log verification audit
  INSERT INTO compliance_insurance.certificate_verification_audit (
    certificate_id,
    verifier_id,
    verification_code,
    verification_result,
    compliance_proof
  ) VALUES (
    p_certificate_id,
    p_verifier_id,
    encode(digest(p_certificate_id::text || NOW()::text, 'sha256'), 'hex'),
    v_verification_result,
    jsonb_build_object(
      'score', v_score,
      'issued_date', v_issued,
      'expiry_date', v_expiry
    )
  );

  -- Return verification result
  RETURN QUERY
  SELECT
    v_verification_result = 'verified',
    v_verification_result,
    v_company_id,
    v_score,
    v_issued,
    v_expiry,
    v_cert_expired;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC: Get compliance score for company and country
CREATE OR REPLACE FUNCTION compliance_insurance.rpc_get_compliance_score(
  p_company_id UUID,
  p_country TEXT
)
RETURNS TABLE(
  compliance_score INT,
  score_date DATE,
  regulatory_compliance INT,
  audit_history INT,
  financial_stability INT,
  operational_risk INT,
  market_behavior INT
) AS $$
BEGIN
  -- Get latest compliance score from history
  RETURN QUERY
  SELECT
    csh.score,
    csh.audit_date,
    (csh.score_components->>'regulatory_compliance')::INT,
    (csh.score_components->>'audit_history')::INT,
    (csh.score_components->>'financial_stability')::INT,
    (csh.score_components->>'operational_risk')::INT,
    (csh.score_components->>'market_behavior')::INT
  FROM compliance_insurance.compliance_score_history csh
  WHERE csh.company_id = p_company_id
  ORDER BY csh.audit_date DESC
  LIMIT 1;

  -- If no score found, return default 0
  IF NOT FOUND THEN
    RETURN QUERY SELECT
      0, CURRENT_DATE,
      0, 0, 0, 0, 0;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC: Generate compliance report for lender
CREATE OR REPLACE FUNCTION compliance_insurance.rpc_generate_compliance_report_for_lender(
  p_company_id UUID
)
RETURNS TABLE(
  company_id UUID,
  compliance_summary JSONB,
  audit_history JSONB,
  risk_assessment JSONB,
  report_date TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    cc.company_id,
    jsonb_build_object(
      'current_score', (SELECT compliance_score FROM compliance_insurance.rpc_get_compliance_score(cc.company_id, cc.country) LIMIT 1),
      'certificate_id', cc.id,
      'issued_date', cc.issued_date,
      'expiry_date', cc.expiry_date,
      'status', cc.status,
      'country', cc.country
    ),
    jsonb_agg(jsonb_build_object(
      'audit_date', csh.audit_date,
      'score', csh.score,
      'factors', csh.factors_json
    )) FILTER (WHERE csh.company_id = cc.company_id),
    jsonb_build_object(
      'verification_count', (SELECT COUNT(*) FROM compliance_insurance.certificate_verification_audit WHERE certificate_id = cc.id),
      'audit_count', (SELECT COUNT(*) FROM compliance_insurance.compliance_score_history WHERE company_id = cc.company_id)
    ),
    NOW()
  FROM compliance_insurance.compliance_certificates cc
  LEFT JOIN compliance_insurance.compliance_score_history csh ON csh.company_id = cc.company_id
  WHERE cc.company_id = p_company_id
  GROUP BY cc.id, cc.company_id, cc.country;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant RPC permissions
GRANT EXECUTE ON FUNCTION compliance_insurance.rpc_issue_compliance_certificate(UUID, UUID, TEXT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance_insurance.rpc_verify_certificate(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance_insurance.rpc_get_compliance_score(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION compliance_insurance.rpc_generate_compliance_report_for_lender(UUID) TO authenticated;
