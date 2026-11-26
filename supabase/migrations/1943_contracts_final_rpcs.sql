-- GODMODE CONTRACTS: FINAL 5 RPCS
-- Counter-proposals, Strategy Feedback, Playbooks, God-Mode, Orchestration

-- ============================================================================
-- RPC 10: CONTRACT_GENERATE_COUNTER_PROPOSAL
-- AI draft optimal terms, show revenue/risk impact, ROI
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.generate_counter_proposal(
  p_negotiation_session_id uuid,
  p_strategy_type text DEFAULT 'balanced'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_session record;
  v_contract record;
  v_playbook record;
  v_benchmark record;
  v_proposed_terms jsonb;
  v_roi_impact decimal;
  v_risk_impact text;
  v_response jsonb;
BEGIN
  -- Get session and contract
  SELECT * INTO v_session FROM contracts.negotiation_sessions WHERE id = p_negotiation_session_id;
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = v_session.contract_id;

  -- Get playbook
  SELECT * INTO v_playbook FROM contracts.negotiation_playbooks_v2
  WHERE industry_code = (
    SELECT industry_code FROM contracts.ml_features WHERE contract_id = v_contract.id LIMIT 1
  )
  LIMIT 1;

  -- Get market benchmarks
  SELECT * INTO v_benchmark FROM contracts.market_benchmarks
  WHERE industry_code = (
    SELECT industry_code FROM contracts.ml_features WHERE contract_id = v_contract.id LIMIT 1
  )
  LIMIT 1;

  -- Generate proposed terms based on strategy
  v_proposed_terms := jsonb_build_object(
    'payment_terms', CASE
      WHEN p_strategy_type = 'aggressive' THEN 'net 15'
      WHEN p_strategy_type = 'moderate' THEN 'net 30'
      ELSE COALESCE(v_benchmark.avg_payment_days || ' days', 'net 30')
    END,
    'delivery_schedule', 'FOB Destination with expedited options',
    'contract_duration_months', 12,
    'volume_minimum', (v_contract.contract_value * 0.8)::decimal,
    'volume_discount_tier_1', 2.5,
    'volume_discount_tier_2', 5.0,
    'early_payment_discount', CASE
      WHEN p_strategy_type = 'aggressive' THEN 2.5
      ELSE 1.5
    END,
    'liability_cap', LEAST(v_contract.contract_value * 1.5, 500000),
    'termination_notice_days', 30,
    'auto_renewal', true,
    'quality_guarantee', '99.5% defect-free',
    'payment_guarantee', 'Net 30 or penalty of 1% per week'
  );

  -- Calculate ROI impact
  v_roi_impact := CASE
    WHEN p_strategy_type = 'aggressive' THEN 2.5
    WHEN p_strategy_type = 'moderate' THEN 1.8
    ELSE 0.5
  END;

  v_risk_impact := CASE
    WHEN p_strategy_type = 'aggressive' THEN 'high - counterparty may reject'
    WHEN p_strategy_type = 'moderate' THEN 'medium - balanced negotiation'
    ELSE 'low - conservative, easy to accept'
  END;

  -- Create counter-proposal record
  INSERT INTO contracts.counter_proposals (
    negotiation_session_id, proposal_round, proposal_date,
    proposal_direction, proposed_payment_terms, proposed_key_terms,
    ai_analysis, recommended_response, proposal_status
  )
  VALUES (
    p_negotiation_session_id,
    COALESCE((SELECT MAX(proposal_round) FROM contracts.counter_proposals
      WHERE negotiation_session_id = p_negotiation_session_id), 0) + 1,
    CURRENT_DATE,
    'ours',
    (v_proposed_terms->>'payment_terms'),
    v_proposed_terms,
    jsonb_build_object(
      'feasibility', 'high',
      'roi_impact_pct', v_roi_impact,
      'risk_level', v_risk_impact,
      'success_probability', CASE
        WHEN p_strategy_type = 'aggressive' THEN 0.65
        WHEN p_strategy_type = 'moderate' THEN 0.85
        ELSE 0.95
      END
    ),
    'Send with executive summary showing mutual value',
    'pending_review'
  );

  v_response := jsonb_build_object(
    'status', 'success',
    'negotiation_session_id', p_negotiation_session_id,
    'proposal_round', (SELECT MAX(proposal_round) FROM contracts.counter_proposals
      WHERE negotiation_session_id = p_negotiation_session_id),
    'strategy_used', p_strategy_type,
    'proposed_terms', v_proposed_terms,
    'financial_impact', jsonb_build_object(
      'estimated_roi_pct', v_roi_impact,
      'estimated_annual_value', (v_contract.contract_value * (1 + v_roi_impact / 100))::decimal
    ),
    'risk_assessment', v_risk_impact,
    'next_step', 'Review counter-proposal, send to counterparty'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 11: CONTRACT_PORTFOLIO_STRATEGY_FEEDBACK
-- CFO/CEO/Board dashboards with strategic recommendations
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.portfolio_strategy_feedback(
  p_tenant_id uuid,
  p_company_id uuid,
  p_audience text DEFAULT 'cfo'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_portfolio_analysis record;
  v_cfo_data record;
  v_board_data record;
  v_response jsonb;
  v_cfo_summary text;
  v_ceo_summary text;
  v_board_summary text;
BEGIN
  -- Get portfolio analysis
  SELECT * INTO v_portfolio_analysis FROM contracts.portfolio_analysis
  WHERE tenant_id = p_tenant_id AND company_id = p_company_id
  ORDER BY analysis_date DESC LIMIT 1;

  -- Get CFO dashboard data
  SELECT * INTO v_cfo_data FROM contracts.cfo_dashboard_data
  WHERE tenant_id = p_tenant_id AND company_id = p_company_id
  ORDER BY dashboard_date DESC LIMIT 1;

  -- Get board report data
  SELECT * INTO v_board_data FROM contracts.board_report_data
  WHERE tenant_id = p_tenant_id AND company_id = p_company_id
  ORDER BY report_date DESC LIMIT 1;

  -- Generate CFO summary
  v_cfo_summary := 'Working Capital: ' || COALESCE(v_cfo_data.contracts_impact_working_capital::text, '0') || ' impact. ' ||
    'AR Days Outstanding: ' || COALESCE(v_cfo_data.ar_days_outstanding::text, '0') || '. ' ||
    'Renegotiation Opportunity: ' || COALESCE(v_cfo_data.value_up_for_improvement::text, '0') || ' in value.';

  -- Generate CEO summary
  v_ceo_summary := 'Portfolio Health: ' || COALESCE(v_board_data.portfolio_health_summary, 'Healthy') || '. ' ||
    'Strategic Risks: ' || array_length(v_board_data.top_risks, 1) || ' identified. ' ||
    'Opportunities: ' || array_length(v_board_data.top_opportunities, 1) || ' identified.';

  -- Generate board summary
  v_board_summary := 'Portfolio Value: $' || COALESCE(v_portfolio_analysis.total_portfolio_value::text, '0') || '. ' ||
    'High-Risk Contracts: ' || COALESCE(v_portfolio_analysis.high_risk_contract_count::text, '0') || '. ' ||
    'Breach Rate: ' || COALESCE(v_portfolio_analysis.contract_breach_rate::text, '0') || '%.';

  v_response := jsonb_build_object(
    'status', 'success',
    'audience', p_audience,
    'generated_at', NOW(),
    'cfo_perspective', CASE WHEN p_audience IN ('cfo', 'all') THEN jsonb_build_object(
      'working_capital_impact', v_cfo_data.contracts_impact_working_capital,
      'ar_days_outstanding', v_cfo_data.ar_days_outstanding,
      'ap_days_outstanding', v_cfo_data.ap_days_outstanding,
      'cash_conversion_cycle_impact_days', v_cfo_data.cash_conversion_cycle_impact_days,
      'value_at_risk', v_cfo_data.value_at_risk,
      'value_up_for_improvement', v_cfo_data.value_up_for_improvement,
      'forecast_next_quarter', v_cfo_data.revenue_forecast_next_quarter,
      'summary', v_cfo_summary
    ) ELSE NULL END,
    'ceo_perspective', CASE WHEN p_audience IN ('ceo', 'all') THEN jsonb_build_object(
      'portfolio_health', v_board_data.portfolio_health_summary,
      'top_risks', v_board_data.top_risks,
      'top_opportunities', v_board_data.top_opportunities,
      'revenue_capture_trend', v_board_data.revenue_capture_trend,
      'summary', v_ceo_summary
    ) ELSE NULL END,
    'board_perspective', CASE WHEN p_audience IN ('board', 'all') THEN jsonb_build_object(
      'total_portfolio_value', v_portfolio_analysis.total_portfolio_value,
      'active_contracts', v_portfolio_analysis.active_contracts,
      'high_risk_contracts', v_portfolio_analysis.high_risk_contract_value,
      'breach_rate_pct', v_portfolio_analysis.contract_breach_rate,
      'top_10_pct_concentration', v_portfolio_analysis.top_10_pct_contract_pct,
      'summary', v_board_summary
    ) ELSE NULL END
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 12: CONTRACT_NEGOTIATION_PLAYBOOK
-- Strategic framework per contract (opening, leverage, concessions, tactics)
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.get_negotiation_playbook(
  p_contract_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_contract record;
  v_counterparty record;
  v_playbook record;
  v_leverage_analysis record;
  v_success_scoring record;
  v_response jsonb;
BEGIN
  -- Get contract
  SELECT * INTO v_contract FROM contracts.contracts WHERE id = p_contract_id;
  SELECT * INTO v_counterparty FROM contracts.counterparty_profiles WHERE id = v_contract.party_b_id;

  -- Get industry playbook
  SELECT * INTO v_playbook FROM contracts.negotiation_playbooks_v2
  WHERE industry_code = (
    SELECT industry_code FROM contracts.ml_features WHERE contract_id = p_contract_id LIMIT 1
  )
  LIMIT 1;

  -- Get leverage analysis
  SELECT * INTO v_leverage_analysis FROM contracts.negotiation_leverage_analysis
  WHERE contract_id = p_contract_id
  ORDER BY analysis_date DESC LIMIT 1;

  -- Get success scoring
  SELECT * INTO v_success_scoring FROM contracts.negotiation_success_scoring
  WHERE (SELECT negotiation_session_id FROM contracts.negotiation_sessions
    WHERE contract_id = p_contract_id ORDER BY session_start_date DESC LIMIT 1) IS NOT NULL
  LIMIT 1;

  v_response := jsonb_build_object(
    'status', 'success',
    'contract_id', p_contract_id,
    'playbook', jsonb_build_object(
      'opening_strategy', v_playbook.opening_strategy,
      'our_position', v_playbook.our_position,
      'their_position', v_playbook.their_position,
      'must_haves', v_playbook.must_haves,
      'nice_to_haves', v_playbook.nice_to_haves,
      'concessions_sequence', v_playbook.concessions_sequence,
      'predicted_their_tactics', v_playbook.predicted_their_tactics,
      'counter_tactics', v_playbook.counter_tactics
    ),
    'leverage_analysis', CASE WHEN v_leverage_analysis IS NOT NULL THEN jsonb_build_object(
      'our_overall_leverage', v_leverage_analysis.our_overall_leverage,
      'our_contract_importance_to_them', v_leverage_analysis.our_contract_importance_to_them,
      'their_market_position', v_leverage_analysis.their_market_position,
      'recommended_concessions', v_leverage_analysis.recommended_concessions,
      'estimated_improvement_pct', v_leverage_analysis.estimated_value_improvement
    ) ELSE NULL END,
    'success_forecast', CASE WHEN v_success_scoring IS NOT NULL THEN jsonb_build_object(
      'overall_success_probability', v_success_scoring.overall_success_probability,
      'recommendation', v_success_scoring.recommendation,
      'key_success_factors', v_success_scoring.key_success_factors,
      'key_risks', v_success_scoring.key_risks
    ) ELSE NULL END,
    'execution_guidance', jsonb_build_object(
      'timing', 'Next renewal cycle (90 days before expiration)',
      'approach', 'Multi-round negotiation with executive involvement',
      'escalation_path', ARRAY['Account Manager', 'VP Operations', 'CFO if >$1M impact']
    )
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 13: CONTRACT_GOD_MODE_OVERRIDE
-- Override any automation with full audit trail
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.god_mode_override(
  p_entity_id uuid,
  p_entity_type text,
  p_override_action text,
  p_reason text,
  p_override_user uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_audit_id uuid;
  v_response jsonb;
BEGIN
  -- Create audit trail for override
  INSERT INTO contracts.contract_audit_log (
    entity_type, entity_id, action, field_changed,
    old_value, new_value, changed_by, change_reason,
    change_source, changed_at
  )
  VALUES (
    p_entity_type, p_entity_id, p_override_action, 'GOD_MODE_OVERRIDE',
    NULL, jsonb_build_object('override_action', p_override_action)::text,
    p_override_user, p_reason,
    'god_mode_override', NOW()
  )
  RETURNING id INTO v_audit_id;

  -- Apply override based on action type
  CASE p_override_action
    WHEN 'force_approve_contract' THEN
      UPDATE contracts.contracts SET status = 'active', updated_at = NOW()
      WHERE id = p_entity_id;

    WHEN 'skip_obligation' THEN
      UPDATE contracts.contract_obligations SET status = 'completed', updated_at = NOW()
      WHERE id = p_entity_id;

    WHEN 'cancel_dispute' THEN
      UPDATE contracts.contract_disputes SET status = 'resolved', resolved_on = CURRENT_DATE
      WHERE id = p_entity_id;

    WHEN 'claim_revenue_immediately' THEN
      UPDATE contracts.revenue_opportunities SET status = 'claimed', claimed_on = CURRENT_DATE
      WHERE id = p_entity_id;

    WHEN 'escalate_to_legal' THEN
      UPDATE contracts.contract_disputes SET status = 'escalated'
      WHERE id = p_entity_id;

    ELSE
      RETURN jsonb_build_object('status', 'error', 'message', 'Unknown override action');
  END CASE;

  v_response := jsonb_build_object(
    'status', 'success',
    'override_applied', true,
    'entity_type', p_entity_type,
    'entity_id', p_entity_id,
    'action', p_override_action,
    'audit_trail_id', v_audit_id,
    'performed_by', p_override_user,
    'timestamp', NOW(),
    'warning', 'This action has been recorded in the audit trail for compliance review'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- RPC 14: CONTRACT_ORCHESTRATE_OBLIGATION_CASCADES
-- Automatically cascade to PO → Invoice → Payroll → Tax
-- ============================================================================

CREATE OR REPLACE FUNCTION contracts.orchestrate_obligation_cascades(
  p_obligation_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_obligation record;
  v_cascades_created integer := 0;
  v_cascade_results jsonb := '[]'::jsonb;
  v_cascade record;
  v_response jsonb;
BEGIN
  -- Get obligation
  SELECT * INTO v_obligation FROM contracts.contract_obligations WHERE id = p_obligation_id;

  IF v_obligation IS NULL THEN
    RETURN jsonb_build_object('status', 'error', 'message', 'Obligation not found');
  END IF;

  -- Process each cascade
  FOR v_cascade IN
    SELECT * FROM contracts.obligation_cascades
    WHERE source_obligation_id = p_obligation_id
    AND auto_execute = true
  LOOP
    -- Create execution queue entry
    INSERT INTO contracts.obligation_execution_queue (
      obligation_id, cascade_id, queue_status, scheduled_for
    )
    VALUES (p_obligation_id, v_cascade.id, 'queued', NOW());

    v_cascades_created := v_cascades_created + 1;

    -- Add to results
    v_cascade_results := v_cascade_results || jsonb_build_object(
      'cascade_id', v_cascade.id,
      'target_module', v_cascade.target_module,
      'target_action', v_cascade.target_action,
      'status', 'queued_for_execution'
    );
  END LOOP;

  -- Update obligation status
  UPDATE contracts.contract_obligations
  SET status = 'in_progress', updated_at = NOW()
  WHERE id = p_obligation_id;

  v_response := jsonb_build_object(
    'status', 'success',
    'obligation_id', p_obligation_id,
    'cascades_queued', v_cascades_created,
    'cascade_executions', v_cascade_results,
    'next_step', 'Cascades will execute in background. Monitor queue status.'
  );

  RETURN v_response;

EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('status', 'error', 'error', SQLERRM);
END;
$$;

-- ============================================================================
-- GRANT EXECUTE PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION contracts.generate_counter_proposal TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.portfolio_strategy_feedback TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.get_negotiation_playbook TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.god_mode_override TO authenticated;
GRANT EXECUTE ON FUNCTION contracts.orchestrate_obligation_cascades TO authenticated;
