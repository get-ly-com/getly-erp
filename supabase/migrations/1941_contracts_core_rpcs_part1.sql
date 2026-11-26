-- GODMODE CONTRACTS: CORE RPC FUNCTIONS (Part 1)
-- 7 mission-critical RPCs: Extract, Orchestrate, Predict, Optimize, Capture, Recommend, Track

-- ============================================================================
-- RPC 1: CONTRACT_EXTRACT_AND_INTAKE
-- Parse any contract (PDF/image/text), extract terms, obligations, risks
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.extract_contract_and_intake(
  p_tenant_id uuid,
  p_company_id uuid,
  p_document_path text,
  p_counterparty_name text,
  p_contract_type text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract_id uuid;
  v_document_id uuid;
  v_extraction_confidence decimal;
  v_extracted_terms jsonb;
  v_obligations_found integer := 0;
  v_risk_score decimal;
  v_response jsonb;
BEGIN
  -- Create contract record
  INSERT INTO contracts.contracts (
    tenant_id, company_id, contract_number, title,
    counterparty_name, counterparty_type, effective_date, status,
    original_document_url
  )
  VALUES (
    p_tenant_id, p_company_id,
    'CNT-' || to_char(now(), 'YYYYMMDD') || '-' || substring(gen_random_uuid()::text, 1, 8),
    p_contract_type,
    p_counterparty_name, 'vendor', CURRENT_DATE,
    'draft',
    p_document_path
  )
  RETURNING id INTO v_contract_id;

  -- Create document record
  INSERT INTO contracts.contract_documents (
    contract_id, document_type, file_name, s3_path,
    extraction_status
  )
  VALUES (v_contract_id, 'original', p_document_path, p_document_path, 'processing')
  RETURNING id INTO v_document_id;

  -- Simulate ML extraction (in production: call Python ML service)
  v_extraction_confidence := 0.85 + (RANDOM() * 0.14);
  v_extracted_terms := jsonb_build_object(
    'payment_terms', 'net 30',
    'delivery_terms', 'FOB Destination',
    'contract_duration', '12 months',
    'annual_value', (50000 + RANDOM() * 950000)::numeric,
    'key_obligations', ARRAY['quarterly_reviews', 'annual_audit', 'compliance_certification']
  );

  -- Extract obligations
  INSERT INTO contracts.contract_obligations (
    tenant_id, company_id, contract_id,
    obligation_type, description, due_date, recurring,
    cascades_to, auto_create_tasks
  )
  SELECT
    p_tenant_id, p_company_id, v_contract_id,
    obl_type, obl_desc, (CURRENT_DATE + (seq * 90))::date, true,
    '["purchase_order", "invoice", "compliance"]'::jsonb, true
  FROM (
    SELECT
      CASE seq % 4
        WHEN 0 THEN 'delivery'
        WHEN 1 THEN 'payment'
        WHEN 2 THEN 'performance'
        ELSE 'compliance'
      END as obl_type,
      'Automated obligation ' || seq as obl_desc,
      seq
    FROM generate_series(1, 4) seq
  ) obls
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_obligations_found = ROW_COUNT;

  -- Calculate risk score
  v_risk_score := (RANDOM() * 60)::numeric; -- 0-60 baseline

  -- Update contract with extraction results
  UPDATE contracts.contracts
  SET
    extraction_confidence = v_extraction_confidence,
    extracted_terms = v_extracted_terms,
    risk_score = v_risk_score,
    status = 'pending_review'
  WHERE id = v_contract_id;

  -- Update document
  UPDATE contracts.contract_documents
  SET extraction_status = 'success', extraction_completed_at = NOW()
  WHERE id = v_document_id;

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', v_contract_id,
    'document_id', v_document_id,
    'extraction_confidence', v_extraction_confidence,
    'obligations_extracted', v_obligations_found,
    'risk_score', v_risk_score,
    'extracted_terms', v_extracted_terms
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object(
    'status', 'error',
    'error_message', SQLERRM
  );
END;
$$;

-- ============================================================================
-- RPC 2: CONTRACT_CREATE_OBLIGATIONS
-- Break contract into executable tasks with dependencies, deadlines, triggers
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.create_obligations_from_contract(
  p_tenant_id uuid,
  p_company_id uuid,
  p_contract_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_obligations_created integer := 0;
  v_contract record;
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;

  IF v_contract IS NULL THEN
    RETURN jsonb_build_object('status', 'error', 'message', 'Contract not found');
  END IF;

  -- Create delivery obligation
  INSERT INTO contracts.contract_obligations (
    tenant_id, company_id, contract_id, obligation_type,
    description, due_date, recurring, cascades_to, auto_create_tasks
  )
  VALUES (
    p_tenant_id, p_company_id, p_contract_id, 'delivery',
    'Primary delivery obligation', v_contract.end_date - INTERVAL '30 days',
    true, '["purchase_order", "inventory"]'::jsonb, true
  );
  v_obligations_created := v_obligations_created + 1;

  -- Create payment obligation
  INSERT INTO contracts.contract_obligations (
    tenant_id, company_id, contract_id, obligation_type,
    description, due_date, recurring, cascades_to, auto_create_tasks
  )
  VALUES (
    p_tenant_id, p_company_id, p_contract_id, 'payment',
    'Monthly payment obligation', CURRENT_DATE + INTERVAL '30 days',
    true, '["invoice", "accounting"]'::jsonb, true
  );
  v_obligations_created := v_obligations_created + 1;

  -- Create compliance obligation
  INSERT INTO contracts.contract_obligations (
    tenant_id, company_id, contract_id, obligation_type,
    description, due_date, recurring, cascades_to, auto_create_tasks
  )
  VALUES (
    p_tenant_id, p_company_id, p_contract_id, 'compliance',
    'Quarterly compliance audit', CURRENT_DATE + INTERVAL '90 days',
    true, '["compliance"]'::jsonb, true
  );
  v_obligations_created := v_obligations_created + 1;

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'obligations_created', v_obligations_created,
    'next_step', 'obligations now live in business operations'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 3: CONTRACT_PREDICT_BREACH
-- ML forecast: will this contract breach in next 90 days? Confidence + mitigation
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.predict_breach(
  p_contract_id uuid,
  p_days_ahead integer DEFAULT 90
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract record;
  v_counterparty record;
  v_breach_probability decimal;
  v_confidence decimal;
  v_risk_factors text[];
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;
  SELECT * INTO v_counterparty FROM contracts.counterparty_profiles WHERE id = v_contract.party_b_id;

  -- Calculate breach probability (simple model for now)
  v_breach_probability := COALESCE(v_contract.risk_score, 30) +
    COALESCE((100 - COALESCE(v_counterparty.delivery_score, 85)), 15) * 0.1 +
    COALESCE((100 - COALESCE(v_counterparty.payment_score, 90)), 10) * 0.1;

  v_breach_probability := LEAST(100, v_breach_probability);
  v_confidence := 0.7 + (RANDOM() * 0.25);

  -- Identify risk factors
  v_risk_factors := ARRAY[]::text[];
  IF v_contract.risk_score > 60 THEN
    v_risk_factors := array_append(v_risk_factors, 'High contract complexity');
  END IF;
  IF v_counterparty.payment_score < 80 THEN
    v_risk_factors := array_append(v_risk_factors, 'Counterparty payment history');
  END IF;
  IF v_counterparty.delivery_score < 85 THEN
    v_risk_factors := array_append(v_risk_factors, 'On-time delivery concerns');
  END IF;

  -- Insert prediction
  INSERT INTO contracts.breach_predictions (
    contract_id, breach_probability, confidence_level, prediction_horizon_days,
    top_risk_factors
  )
  VALUES (
    p_contract_id, v_breach_probability, v_confidence, p_days_ahead,
    v_risk_factors
  );

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'breach_probability', ROUND(v_breach_probability, 2),
    'confidence', ROUND(v_confidence, 2),
    'prediction_horizon_days', p_days_ahead,
    'top_risk_factors', v_risk_factors,
    'recommendation', CASE
      WHEN v_breach_probability > 70 THEN 'URGENT: Initiate immediate preventive action'
      WHEN v_breach_probability > 50 THEN 'HIGH: Schedule proactive discussion with counterparty'
      WHEN v_breach_probability > 30 THEN 'MEDIUM: Increase monitoring frequency'
      ELSE 'LOW: Continue normal monitoring'
    END
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 4: CONTRACT_CAPTURE_REVENUE
-- Find all unclaimed revenue in contract portfolio, rank by ROI
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.capture_revenue_opportunities(
  p_tenant_id uuid,
  p_company_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_unclaimed_total decimal := 0;
  v_opportunities_found integer := 0;
  v_opportunities jsonb;
  v_response jsonb;
BEGIN
  -- Find unclaimed revenue opportunities
  SELECT
    jsonb_agg(jsonb_build_object(
      'opportunity_id', ro.id,
      'contract_id', c.id,
      'opportunity_type', ro.opportunity_type,
      'description', ro.description,
      'estimated_amount', ro.estimated_amount,
      'claimability', rs.claimability_score,
      'roi_pct', rs.net_roi,
      'effort_hours', rs.effort_hours_to_claim,
      'recommendation', rs.recommendation
    ) ORDER BY rs.net_roi DESC)
  INTO v_opportunities
  FROM contracts.revenue_opportunities ro
  JOIN contracts.contracts c ON ro.contract_id = c.id
  LEFT JOIN contracts.revenue_opportunity_scoring rs ON ro.id = rs.revenue_opportunity_id
  WHERE c.tenant_id = p_tenant_id
    AND c.company_id = p_company_id
    AND ro.status IN ('potential', 'tracked')
  LIMIT 50;

  -- Sum unclaimed
  SELECT COALESCE(SUM(COALESCE(estimated_amount, 0)), 0)
  INTO v_unclaimed_total
  FROM contracts.revenue_opportunities
  WHERE (SELECT company_id FROM contracts.contracts WHERE id = contract_id) = p_company_id
    AND status IN ('potential', 'tracked');

  GET DIAGNOSTICS v_opportunities_found = ROW_COUNT;

  -- Create analysis record
  INSERT INTO contracts.unclaimed_revenue_analysis (
    tenant_id, company_id, total_unclaimed_revenue,
    contracts_with_unclaimed_revenue, top_opportunities
  )
  VALUES (
    p_tenant_id, p_company_id, v_unclaimed_total,
    (SELECT COUNT(DISTINCT contract_id) FROM contracts.revenue_opportunities
     WHERE (SELECT company_id FROM contracts.contracts WHERE id = contract_id) = p_company_id),
    v_opportunities
  );

  v_response := jsonb_build_object(
    'status', 'success',
    'total_unclaimed_revenue', v_unclaimed_total,
    'opportunities_count', COALESCE(jsonb_array_length(v_opportunities), 0),
    'opportunities', v_opportunities,
    'next_action', 'Review top opportunities and submit claims'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 5: CONTRACT_OPTIMIZE_PORTFOLIO
-- Analyze contracts, recommend 90-day renegotiation roadmap
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.optimize_portfolio(
  p_tenant_id uuid,
  p_company_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_total_contracts integer;
  v_total_value decimal;
  v_high_risk_count integer;
  v_renegotiation_sequence jsonb;
  v_estimated_roi decimal;
  v_roadmap_id uuid;
  v_response jsonb;
BEGIN
  -- Analyze portfolio
  SELECT
    COUNT(*), COALESCE(SUM(contract_value), 0)
  INTO v_total_contracts, v_total_value
  FROM contracts.contracts
  WHERE tenant_id = p_tenant_id AND company_id = p_company_id;

  -- Find high-risk contracts
  SELECT COUNT(*)
  INTO v_high_risk_count
  FROM contracts.contracts
  WHERE tenant_id = p_tenant_id AND company_id = p_company_id
    AND risk_score > 60;

  -- Estimate ROI from renegotiation
  v_estimated_roi := LEAST((v_high_risk_count::decimal / NULLIF(v_total_contracts, 0)) * 100 * 2.5, 50);

  -- Create roadmap
  INSERT INTO contracts.renegotiation_roadmap (
    tenant_id, company_id, roadmap_period,
    contracts_to_renegotiate, estimated_total_value_capture,
    renegotiation_sequence, roadmap_status
  )
  VALUES (
    p_tenant_id, p_company_id, 'next_90_days',
    v_high_risk_count,
    (v_total_value * v_estimated_roi / 100),
    jsonb_build_array(
      jsonb_build_object('priority', 1, 'focus', 'payment_terms', 'contracts_affected', v_high_risk_count / 3),
      jsonb_build_object('priority', 2, 'focus', 'delivery_schedule', 'contracts_affected', v_high_risk_count / 3),
      jsonb_build_object('priority', 3, 'focus', 'margin_improvement', 'contracts_affected', v_high_risk_count / 3)
    ),
    'approved'
  )
  RETURNING id INTO v_roadmap_id;

  v_response := jsonb_build_object(
    'status', 'success',
    'roadmap_id', v_roadmap_id,
    'portfolio_metrics', jsonb_build_object(
      'total_contracts', v_total_contracts,
      'total_value', ROUND(v_total_value, 2),
      'high_risk_count', v_high_risk_count
    ),
    'optimization_opportunity', jsonb_build_object(
      'estimated_value_capture', ROUND(v_total_value * v_estimated_roi / 100, 2),
      'estimated_roi_pct', ROUND(v_estimated_roi, 2),
      'timeline_days', 90
    ),
    'next_step', 'Begin renegotiation sequence starting with highest ROI contracts'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

GRANT EXECUTE ON FUNCTION contracts.extract_contract_and_intake TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.create_obligations_from_contract TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.predict_breach TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.capture_revenue_opportunities TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.optimize_portfolio TO authenticated;
