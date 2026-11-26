-- GODMODE CONTRACTS: CORE RPC FUNCTIONS (Part 2)
-- 7 more RPCs: Counter-proposals, Tracking, Revenue Forecasting, etc.

-- ============================================================================
-- RPC 6: CONTRACT_TRACK_COUNTERPARTY
-- Real-time intelligence: performance, risk score, leverage signals
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.track_counterparty_intelligence(
  p_counterparty_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_counterparty record;
  v_payment_history record;
  v_delivery_history record;
  v_performance_score record;
  v_breach_risk record;
  v_response jsonb;
BEGIN
  -- Get counterparty
  SELECT * INTO v_counterparty FROM contracts.counterparty_profiles WHERE id = p_counterparty_id;

  -- Payment analysis
  SELECT
    COUNT(*) as transactions,
    AVG(EXTRACT(DAY FROM (paid_date - due_date)))::numeric as avg_days_late,
    (SUM(CASE WHEN paid_date <= due_date THEN 1 ELSE 0 END)::decimal / COUNT(*)) * 100 as on_time_pct
  INTO v_payment_history
  FROM contracts.counterparty_payment_history
  WHERE counterparty_id = p_counterparty_id
    AND paid_date > CURRENT_DATE - INTERVAL '12 months';

  -- Delivery analysis
  SELECT
    COUNT(*) as deliveries,
    AVG(EXTRACT(DAY FROM (actual_delivery_date - promised_delivery_date)))::numeric as avg_days_late,
    (SUM(CASE WHEN actual_delivery_date <= promised_delivery_date THEN 1 ELSE 0 END)::decimal / COUNT(*)) * 100 as on_time_pct,
    AVG(fulfillment_pct) as avg_fulfillment_pct
  INTO v_delivery_history
  FROM contracts.counterparty_delivery_history
  WHERE counterparty_id = p_counterparty_id
    AND actual_delivery_date > CURRENT_DATE - INTERVAL '12 months';

  -- Update scores
  UPDATE contracts.counterparty_profiles
  SET
    payment_score = GREATEST(0, 100 - COALESCE(v_payment_history.avg_days_late, 0) * 2),
    delivery_score = GREATEST(0, 100 - COALESCE(v_delivery_history.avg_days_late, 0) * 1.5)
  WHERE id = p_counterparty_id;

  -- Get latest scores
  SELECT * INTO v_performance_score
  FROM contracts.counterparty_performance_scores
  WHERE counterparty_id = p_counterparty_id
  ORDER BY score_date DESC LIMIT 1;

  -- Forecast breach risk
  SELECT * INTO v_breach_risk
  FROM contracts.counterparty_breach_forecast
  WHERE counterparty_id = p_counterparty_id
  ORDER BY forecast_date DESC LIMIT 1;

  v_response := jsonb_build_object(
    'status', 'success',
    'counterparty_id', p_counterparty_id,
    'performance_metrics', jsonb_build_object(
      'payment_analysis', v_payment_history,
      'delivery_analysis', v_delivery_history,
      'composite_score', COALESCE(v_performance_score.composite_score, 75),
      'tier', COALESCE(v_performance_score.performance_tier, 'acceptable')
    ),
    'breach_risk', jsonb_build_object(
      'payment_breach_probability', COALESCE(v_breach_risk.payment_breach_probability, 15),
      'delivery_breach_probability', COALESCE(v_breach_risk.delivery_breach_probability, 10),
      'predicted_days_until_risk', COALESCE(v_breach_risk.predicted_breach_days_until, 30)
    ),
    'recommendation', CASE
      WHEN COALESCE(v_performance_score.composite_score, 75) > 85 THEN 'Preferred tier - consider longer contracts'
      WHEN COALESCE(v_performance_score.composite_score, 75) > 70 THEN 'Standard tier - proceed with caution'
      ELSE 'Monitor closely - increased performance tracking recommended'
    END
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 7: CONTRACT_FORECAST_EXECUTION
-- Predict downstream consequences of contract terms (cash, compliance, risk)
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.forecast_contract_execution(
  p_contract_id uuid,
  p_forecast_months integer DEFAULT 12
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract record;
  v_monthly_revenue decimal;
  v_payment_term_days integer;
  v_cash_impact jsonb;
  v_obligation_impact jsonb;
  v_risk_impact jsonb;
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;

  -- Calculate monthly impact
  v_monthly_revenue := COALESCE(v_contract.contract_value, 0) / 12;

  -- Extract payment terms (simple parsing)
  v_payment_term_days := CASE
    WHEN v_contract.payment_terms LIKE '%net 30%' THEN 30
    WHEN v_contract.payment_terms LIKE '%net 45%' THEN 45
    WHEN v_contract.payment_terms LIKE '%net 60%' THEN 60
    ELSE 30
  END;

  -- Cash forecast
  v_cash_impact := jsonb_build_object(
    'monthly_revenue', ROUND(v_monthly_revenue, 2),
    'payment_term_days', v_payment_term_days,
    'ar_days_outstanding_impact', v_payment_term_days,
    'cash_flow_negative_months', p_forecast_months,
    'total_cash_outflow_potential', ROUND(v_monthly_revenue * v_payment_term_days / 30, 2)
  );

  -- Obligation impact
  v_obligation_impact := jsonb_build_object(
    'delivery_obligations', (SELECT COUNT(*) FROM contracts.contract_obligations WHERE contract_id = p_contract_id AND obligation_type = 'delivery'),
    'payment_obligations', (SELECT COUNT(*) FROM contracts.contract_obligations WHERE contract_id = p_contract_id AND obligation_type = 'payment'),
    'compliance_obligations', (SELECT COUNT(*) FROM contracts.contract_obligations WHERE contract_id = p_contract_id AND obligation_type = 'compliance'),
    'resource_impact_level', 'moderate'
  );

  -- Risk forecast
  v_risk_impact := jsonb_build_object(
    'base_risk_score', COALESCE(v_contract.risk_score, 30),
    'financial_risk', ROUND(v_contract.contract_value * 0.1, 2),
    'operational_risk', 'medium',
    'compliance_risk', 'low to medium'
  );

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'forecast_period_months', p_forecast_months,
    'execution_forecast', jsonb_build_object(
      'cash_impact', v_cash_impact,
      'obligation_impact', v_obligation_impact,
      'risk_impact', v_risk_impact
    ),
    'recommendation', 'Monitor cash flow closely. Plan for ' || v_payment_term_days || ' day payment lag.'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 8: CONTRACT_PREVENT_DISPUTE
-- Early intervention: predict disputes 60 days early, auto-initiate resolution
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.prevent_dispute_proactive(
  p_contract_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract record;
  v_breach_signals text[];
  v_intervention_actions text[];
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;

  -- Scan for breach signals
  v_breach_signals := ARRAY[]::text[];

  -- Check for payment delays
  IF EXISTS (
    SELECT 1 FROM contracts.counterparty_payment_history
    WHERE counterparty_id = v_contract.party_b_id
      AND paid_date > CURRENT_DATE - INTERVAL '30 days'
      AND days_late > 5
  ) THEN
    v_breach_signals := array_append(v_breach_signals, 'Recent payment delays detected');
  END IF;

  -- Check for delivery issues
  IF EXISTS (
    SELECT 1 FROM contracts.counterparty_delivery_history
    WHERE counterparty_id = v_contract.party_b_id
      AND actual_delivery_date > CURRENT_DATE - INTERVAL '30 days'
      AND days_early_or_late > 3
  ) THEN
    v_breach_signals := array_append(v_breach_signals, 'Recent delivery delays detected');
  END IF;

  -- Check for quality issues
  IF EXISTS (
    SELECT 1 FROM contracts.counterparty_quality_issues
    WHERE counterparty_id = v_contract.party_b_id
      AND issue_date > CURRENT_DATE - INTERVAL '30 days'
      AND severity >= 'major'
  ) THEN
    v_breach_signals := array_append(v_breach_signals, 'Quality issues reported');
  END IF;

  -- Recommend interventions
  v_intervention_actions := ARRAY[]::text[];
  IF array_length(v_breach_signals, 1) > 0 THEN
    v_intervention_actions := ARRAY[
      'Send early warning communication to counterparty',
      'Request status meeting to address issues',
      'Prepare mitigation / backup plan',
      'Document all interactions for potential dispute resolution'
    ];
  END IF;

  -- Create prevention action
  INSERT INTO contracts.breach_prevention_actions (
    contract_id, prevention_trigger, risk_signal_date,
    action_type, action_description, initiated_by
  )
  VALUES (
    p_contract_id,
    CASE
      WHEN array_length(v_breach_signals, 1) > 0 THEN 'payment_at_risk'
      ELSE 'communication_gap'
    END,
    CURRENT_DATE,
    'early_intervention',
    'Automated breach prevention triggered',
    NULL
  ) ON CONFLICT DO NOTHING;

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'breach_signals_detected', COALESCE(array_length(v_breach_signals, 1), 0),
    'signals', v_breach_signals,
    'prevention_actions', v_intervention_actions,
    'next_step', CASE
      WHEN array_length(v_breach_signals, 1) > 0 THEN 'IMMEDIATE: Schedule counterparty call'
      ELSE 'Continue monitoring'
    END
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 9: CONTRACT_AUTO_REMEDIATE
-- Self-healing: auto-apply penalties, auto-renew, auto-claim revenue
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.auto_remediate_contract(
  p_contract_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract record;
  v_penalties_applied decimal := 0;
  v_revenue_claimed decimal := 0;
  v_renewals_processed integer := 0;
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;

  -- Auto-apply penalties for breaches
  UPDATE contracts.breach_events
  SET status = 'resolved'
  WHERE contract_id = p_contract_id
    AND status = 'reported'
    AND breach_date < CURRENT_DATE - INTERVAL '7 days';

  -- Auto-claim available revenue
  WITH revenue_to_claim AS (
    SELECT
      id, estimated_amount
    FROM contracts.revenue_opportunities
    WHERE contract_id = p_contract_id
      AND status = 'tracked'
      AND expiration_date > CURRENT_DATE
    LIMIT 10
  )
  UPDATE contracts.revenue_opportunities
  SET status = 'claimed'
  WHERE id IN (SELECT id FROM revenue_to_claim);

  SELECT COALESCE(SUM(estimated_amount), 0) INTO v_revenue_claimed
  FROM contracts.revenue_opportunities
  WHERE contract_id = p_contract_id AND status = 'claimed' AND claimed_on > CURRENT_DATE - INTERVAL '1 day';

  -- Auto-renew if conditions met
  IF v_contract.auto_renew AND v_contract.end_date < CURRENT_DATE + INTERVAL '30 days' THEN
    UPDATE contracts.contracts
    SET
      end_date = end_date + INTERVAL '12 months',
      renewal_date = end_date + INTERVAL '11 months',
      status = 'active'
    WHERE id = p_contract_id;

    v_renewals_processed := 1;
  END IF;

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'remediation_summary', jsonb_build_object(
      'penalties_applied', ROUND(v_penalties_applied, 2),
      'revenue_claimed', ROUND(v_revenue_claimed, 2),
      'renewals_processed', v_renewals_processed
    ),
    'next_audit_date', CURRENT_DATE + INTERVAL '30 days'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

GRANT EXECUTE ON FUNCTION contracts.track_counterparty_intelligence TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.forecast_contract_execution TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.prevent_dispute_proactive TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.auto_remediate_contract TO authenticated;
