-- Outcome-Based Pricing & Cross-Module Orchestration
-- Migration 1614: Pricing contracts, automated cross-module triggers, orchestration engine
-- Applied: 2026-11-26

-- ============================================================================
-- RPC: Calculate Outcome-Based Pricing
-- Generates custom pricing for a project based on success metrics
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.calculate_outcome_pricing(
  p_tenant_id UUID,
  p_project_id BIGINT
)
RETURNS JSONB AS $$
DECLARE
  v_project RECORD;
  v_industry_dna RECORD;
  v_base_price NUMERIC;
  v_success_bonus_pct NUMERIC;
  v_expected_savings NUMERIC;
  v_expected_getly_earning NUMERIC;
BEGIN
  -- Fetch project
  SELECT * INTO v_project FROM projects.projects
  WHERE id = p_project_id AND tenant_id = p_tenant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Project not found');
  END IF;

  -- Get industry benchmark
  SELECT metric_value INTO v_industry_dna
  FROM projects.industry_dna
  WHERE industry_id = v_project.industry_id
  AND country_id = v_project.country_id
  AND metric_name = 'avg_budget_overrun_pct'
  LIMIT 1;

  -- Calculate pricing
  -- Base price: 15% of project budget (traditional SaaS model equivalent)
  v_base_price := v_project.budget_amount * 0.15;

  -- Getly's success bonus: 15% of savings below industry average
  -- e.g., if industry avg is 23% overrun but we deliver at 10%, savings = 13%
  -- Getly takes 15% of that 13% savings
  v_success_bonus_pct := 0.15;

  -- Calculate expected savings
  -- Assuming Getly AI reduces overruns by half
  v_expected_savings := (v_project.budget_amount * 0.23) * 0.5; -- 23% avg overrun, reduce by 50%

  -- Getly's expected earning
  v_expected_getly_earning := v_expected_savings * v_success_bonus_pct;

  -- Create or update outcome contract
  INSERT INTO projects.outcome_contracts (
    tenant_id, project_id, contract_type,
    base_price, success_bonus_pct, failure_penalty_pct,
    target_budget, target_timeline_days, target_quality_defects_max,
    success_metrics
  ) VALUES (
    p_tenant_id, p_project_id, 'outcome_based',
    v_base_price, v_success_bonus_pct, 0.05,
    v_project.budget_amount,
    EXTRACT(DAY FROM (v_project.target_completion_date - v_project.start_date))::INT,
    5,
    jsonb_build_object(
      'budget', 'at_or_below_target',
      'timeline', 'within_7_days_of_target',
      'quality', 'fewer_than_5_critical_defects'
    )
  )
  ON CONFLICT DO NOTHING;

  RETURN jsonb_build_object(
    'pricing_model', 'outcome_based',
    'base_price', ROUND(v_base_price::NUMERIC, 2),
    'success_bonus_pct', v_success_bonus_pct,
    'expected_savings_if_successful', ROUND(v_expected_savings::NUMERIC, 2),
    'expected_getly_earning', ROUND(v_expected_getly_earning::NUMERIC, 2),
    'roi_multiple', ROUND((v_expected_getly_earning / v_base_price)::NUMERIC, 2),
    'pricing_type', 'outcome_based - Getly wins only if customer wins',
    'success_criteria', jsonb_build_object(
      'budget', v_project.budget_amount,
      'timeline', EXTRACT(DAY FROM (v_project.target_completion_date - v_project.start_date))::INT,
      'quality_defects_max', 5
    )
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Trigger Cross-Module Integration
-- Routes APE decisions to Supply Chain, HR, Finance modules
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.trigger_module_orchestration(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_type TEXT,
  p_recommendation JSONB
)
RETURNS JSONB AS $$
DECLARE
  v_integration RECORD;
  v_result JSONB := '{}'::JSONB;
  v_project RECORD;
BEGIN
  -- Get project & integration config
  SELECT * INTO v_project FROM projects.projects WHERE id = p_project_id;
  SELECT * INTO v_integration FROM projects.module_integrations
  WHERE project_id = p_project_id;

  IF NOT FOUND THEN
    INSERT INTO projects.module_integrations (tenant_id, project_id)
    VALUES (p_tenant_id, p_project_id);
  END IF;

  -- Route based on decision type
  CASE p_decision_type
    WHEN 'hire_contractor' THEN
      -- Trigger HR module: Create contractor job posting
      v_result := jsonb_build_object(
        'module', 'hr',
        'action', 'create_contractor_posting',
        'details', jsonb_build_object(
          'job_title', 'Project Contractor - ' || v_project.name,
          'description', 'Needed for ' || (p_recommendation ->> 'days_to_start') || ' days',
          'hourly_rate', (p_recommendation ->> 'hourly_rate'),
          'skills_required', p_recommendation -> 'required_skills',
          'start_date', p_recommendation ->> 'start_date'
        )
      );

    WHEN 'procure_item' THEN
      -- Trigger Supply Chain module: Create purchase order
      v_result := jsonb_build_object(
        'module', 'supply_chain',
        'action', 'create_purchase_order',
        'details', jsonb_build_object(
          'supplier', p_recommendation ->> 'preferred_supplier',
          'items', p_recommendation -> 'items',
          'delivery_date', p_recommendation ->> 'required_delivery',
          'budget', (p_recommendation ->> 'estimated_cost')::NUMERIC,
          'terms', 'Net 30, delivery by: ' || (p_recommendation ->> 'required_delivery')
        )
      );

    WHEN 'reallocate_budget_or_extend_timeline' THEN
      -- Trigger Finance module: Update project budget
      v_result := jsonb_build_object(
        'module', 'finance',
        'action', 'rebudget_project',
        'details', jsonb_build_object(
          'option_selected', p_recommendation ->> 'recommended_option',
          'budget_adjustment', (p_recommendation ->> 'budget_adjustment')::NUMERIC,
          'timeline_adjustment_days', (p_recommendation ->> 'days_to_add'),
          'reason', 'APE recommendation to maintain project success probability'
        )
      );

    WHEN 'escalate_risk' THEN
      -- Create escalation ticket for project manager
      v_result := jsonb_build_object(
        'module', 'alerts',
        'action', 'create_escalation',
        'details', jsonb_build_object(
          'severity', 'HIGH',
          'issue', p_recommendation ->> 'risk_description',
          'recommended_action', p_recommendation ->> 'recommended_action',
          'deadline_hours', 24
        )
      );

    ELSE
      v_result := jsonb_build_object('action', 'no_cross_module_trigger_needed');
  END CASE;

  -- Log the orchestration event
  INSERT INTO projects.ape_decisions (
    tenant_id, project_id, decision_type, ai_recommendation,
    confidence_score, auto_approved
  ) VALUES (
    p_tenant_id, p_project_id, 'module_orchestration_trigger',
    v_result, 0.95, TRUE
  );

  RETURN jsonb_build_object(
    'orchestration_triggered', TRUE,
    'module', v_result ->> 'module',
    'action', v_result ->> 'action',
    'details', v_result -> 'details'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Autonomous Project Autopilot
-- Main loop: check all APE-enabled projects for risks and trigger decisions
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.run_ape_autopilot_loop(
  p_tenant_id UUID
)
RETURNS TABLE(
  project_id BIGINT,
  decision_made BOOLEAN,
  decision_type TEXT,
  confidence NUMERIC,
  executed BOOLEAN
) AS $$
DECLARE
  v_project RECORD;
  v_recommendation JSONB;
  v_decision_id BIGINT;
  v_decision_record RECORD;
BEGIN
  FOR v_project IN
    SELECT * FROM projects.projects
    WHERE tenant_id = p_tenant_id
    AND ape_enabled = TRUE
    AND status = 'active'
    ORDER BY risk_score DESC
  LOOP
    -- Generate AI recommendation
    v_recommendation := projects.generate_ai_recommendation(p_tenant_id, v_project.id);

    -- Create decision (may auto-approve)
    INSERT INTO projects.ape_decisions (
      tenant_id, project_id, decision_type, ai_recommendation,
      confidence_score, auto_approved
    ) VALUES (
      p_tenant_id, v_project.id,
      v_recommendation ->> 'decision_type',
      v_recommendation -> 'ai_recommendation',
      (v_recommendation ->> 'confidence_score')::NUMERIC,
      (v_recommendation ->> 'confidence_score')::NUMERIC >= v_project.ape_confidence_threshold
    )
    RETURNING id INTO v_decision_id;

    -- Fetch the created decision
    SELECT * INTO v_decision_record FROM projects.ape_decisions WHERE id = v_decision_id;

    -- If auto-approved, execute it
    IF v_decision_record.auto_approved THEN
      PERFORM projects.execute_ape_decision(v_decision_id);
    END IF;

    RETURN QUERY SELECT
      v_project.id,
      TRUE,
      v_decision_record.decision_type,
      v_decision_record.confidence_score,
      v_decision_record.executed;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Get Outcome Pricing Proposal
-- Generates a pricing proposal for a prospect
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.get_outcome_pricing_proposal(
  p_industry_id INTEGER,
  p_country_id INTEGER,
  p_estimated_budget NUMERIC
)
RETURNS JSONB AS $$
DECLARE
  v_industry_dna RECORD;
  v_success_rate_pct NUMERIC;
  v_base_price NUMERIC;
  v_expected_savings NUMERIC;
  v_expected_earning NUMERIC;
BEGIN
  -- Get industry benchmarks
  SELECT metric_value INTO v_industry_dna
  FROM projects.industry_dna
  WHERE industry_id = p_industry_id
  AND country_id = p_country_id
  AND metric_name = 'avg_budget_overrun_pct'
  LIMIT 1;

  -- Calculate proposal
  v_base_price := p_estimated_budget * 0.15;
  v_expected_savings := p_estimated_budget * 0.12; -- expect 12% savings
  v_expected_earning := v_expected_savings * 0.15; -- Getly takes 15% of savings
  v_success_rate_pct := 85; -- industry benchmark

  RETURN jsonb_build_object(
    'pricing_model', 'outcome_based',
    'proposal', jsonb_build_object(
      'base_price', ROUND(v_base_price::NUMERIC, 2),
      'success_bonus_potential', ROUND(v_expected_earning::NUMERIC, 2),
      'total_potential_value', ROUND((v_base_price + v_expected_earning)::NUMERIC, 2),
      'roi_vs_traditional_tools', '8-12x'
    ),
    'success_metrics', jsonb_build_object(
      'target_budget', p_estimated_budget,
      'target_timeline', '90 days',
      'target_quality', 'Zero critical defects',
      'success_rate_confidence', v_success_rate_pct
    ),
    'savings_breakdown', jsonb_build_object(
      'industry_avg_overrun_pct', (v_industry_dna.metric_value ->> 'value')::NUMERIC,
      'getly_expected_reduction', '50%',
      'expected_net_savings', ROUND(v_expected_savings::NUMERIC, 2),
      'getly_takes_as_success_bonus', '15%'
    ),
    'why_outcome_based', 'Getly wins only if you win. We share the savings.',
    'next_steps', jsonb_build_array(
      'Sign outcome contract',
      'Set up APE autopilot',
      'Weekly success reviews'
    )
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Update Project with Actual Outcomes
-- Called when project completes to settle outcome-based pricing
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.settle_outcome_contract(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_actual_budget NUMERIC,
  p_actual_days INT,
  p_actual_defects INT
)
RETURNS JSONB AS $$
DECLARE
  v_contract RECORD;
  v_project RECORD;
  v_budget_savings NUMERIC;
  v_getly_earning NUMERIC;
  v_success BOOLEAN;
BEGIN
  SELECT * INTO v_project FROM projects.projects WHERE id = p_project_id;
  SELECT * INTO v_contract FROM projects.outcome_contracts WHERE project_id = p_project_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'No outcome contract found');
  END IF;

  -- Calculate actual savings
  v_budget_savings := GREATEST(0, v_contract.target_budget - p_actual_budget);
  v_getly_earning := v_budget_savings * v_contract.success_bonus_pct;

  -- Determine if project met success criteria
  v_success :=
    p_actual_budget <= v_contract.target_budget AND
    p_actual_days <= v_contract.target_timeline_days + 7 AND
    p_actual_defects <= v_contract.target_quality_defects_max;

  -- Update contract
  UPDATE projects.outcome_contracts SET
    actual_budget = p_actual_budget,
    actual_timeline_days = p_actual_days,
    actual_quality_defects = p_actual_defects,
    budget_savings = v_budget_savings,
    getly_earning = CASE WHEN v_success THEN v_getly_earning ELSE 0 END,
    status = CASE WHEN v_success THEN 'completed' ELSE 'disputed' END,
    updated_at = NOW()
  WHERE id = v_contract.id;

  -- Update project with actual completion data
  UPDATE projects.projects SET
    actual_completion_date = CURRENT_DATE,
    budget_spent = p_actual_budget,
    actual_hours = CASE WHEN p_actual_days > 0 THEN p_actual_days * 8 ELSE NULL END,
    status = 'completed',
    updated_at = NOW()
  WHERE id = p_project_id;

  RETURN jsonb_build_object(
    'outcome_settled', TRUE,
    'success', v_success,
    'actual_budget', p_actual_budget,
    'budget_savings', ROUND(v_budget_savings::NUMERIC, 2),
    'getly_earning', CASE WHEN v_success THEN ROUND(v_getly_earning::NUMERIC, 2) ELSE 0 END,
    'contract_status', CASE WHEN v_success THEN 'completed_success' ELSE 'completed_shortfall' END,
    'timeline_performance', jsonb_build_object(
      'target_days', v_contract.target_timeline_days,
      'actual_days', p_actual_days,
      'met_target', p_actual_days <= v_contract.target_timeline_days + 7
    ),
    'quality_performance', jsonb_build_object(
      'target_max_defects', v_contract.target_quality_defects_max,
      'actual_defects', p_actual_defects,
      'met_target', p_actual_defects <= v_contract.target_quality_defects_max
    )
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Batch Enable APE for All Projects in Industry
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.enable_ape_for_industry(
  p_tenant_id UUID,
  p_industry_id INTEGER,
  p_confidence_threshold NUMERIC DEFAULT 0.90
)
RETURNS TABLE(
  projects_enabled INT,
  status TEXT
) AS $$
BEGIN
  UPDATE projects.projects SET
    ape_enabled = TRUE,
    ape_confidence_threshold = p_confidence_threshold,
    updated_at = NOW()
  WHERE tenant_id = p_tenant_id
  AND industry_id = p_industry_id
  AND ape_enabled = FALSE;

  RETURN QUERY SELECT
    COUNT(*)::INT,
    'APE enabled for industry ' || p_industry_id::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION projects.calculate_outcome_pricing(UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.trigger_module_orchestration(UUID, BIGINT, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.run_ape_autopilot_loop(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.get_outcome_pricing_proposal(INT, INT, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.settle_outcome_contract(UUID, BIGINT, NUMERIC, INT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.enable_ape_for_industry(UUID, INT, NUMERIC) TO authenticated;

-- ============================================================================
-- 1614: OUTCOME PRICING & ORCHESTRATION COMPLETE
-- ============================================================================
-- Functions provide:
-- - Outcome-based pricing calculation & proposal generation
-- - Cross-module orchestration triggers (HR, Supply Chain, Finance)
-- - Autonomous autopilot loop execution
-- - Contract settlement & final payout calculation
-- - Batch APE enablement
-- Next: 1615-1620 - API endpoints, frontend, QA seed data, optimization
