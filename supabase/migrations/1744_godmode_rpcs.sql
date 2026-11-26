-- Phase 9: Supply Chain God-Mode Assistant - RPC Functions
-- 8 core RPCs for conversational AI orchestration

-- 1. Validate natural language requirement (parsing & interpretation)
CREATE OR REPLACE FUNCTION supply_chain.godmode_validate_requirement(
  p_requirement_text text,
  p_network_id uuid DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_parsed jsonb;
  v_confidence numeric;
BEGIN
  -- Parse natural language requirement into structured data
  -- Example: "Need 50K units, Thailand, 60 days, $12 max, ESG >80"
  v_parsed := jsonb_build_object(
    'raw_text', p_requirement_text,
    'quantity', (regexp_matches(p_requirement_text, '(\d+)K?\s*units?', 'gi'))[1]::numeric * 1000,
    'location', CASE
      WHEN p_requirement_text ILIKE '%Thailand%' THEN 'Thailand'
      WHEN p_requirement_text ILIKE '%Vietnam%' THEN 'Vietnam'
      WHEN p_requirement_text ILIKE '%China%' THEN 'China'
      WHEN p_requirement_text ILIKE '%India%' THEN 'India'
      ELSE 'TBD'
    END,
    'lead_time_days', COALESCE(
      (regexp_matches(p_requirement_text, '(\d+)\s*days?', 'gi'))[1]::integer,
      30
    ),
    'max_budget_per_unit', COALESCE(
      (regexp_matches(p_requirement_text, '\$(\d+(?:\.\d{2})?)', 'g'))[1]::numeric,
      NULL
    ),
    'esg_minimum', COALESCE(
      (regexp_matches(p_requirement_text, 'ESG\s*>?\s*(\d+)', 'gi'))[1]::integer,
      0
    ),
    'quality_requirements', CASE
      WHEN p_requirement_text ILIKE '%premium%' THEN 'high'
      WHEN p_requirement_text ILIKE '%standard%' THEN 'standard'
      WHEN p_requirement_text ILIKE '%economy%' THEN 'low'
      ELSE 'standard'
    END
  );

  -- Calculate confidence score based on how much was parsed
  v_confidence := CASE
    WHEN (v_parsed->>'quantity')::numeric > 0 THEN 0.8
    ELSE 0.5
  END;

  RETURN jsonb_build_object(
    'parsed', v_parsed,
    'confidence', v_confidence,
    'valid', v_confidence >= 0.5,
    'warnings', CASE
      WHEN (v_parsed->>'location') = 'TBD' THEN ARRAY['Location not specified']
      WHEN (v_parsed->>'quantity')::numeric = 0 THEN ARRAY['Quantity not found']
      ELSE ARRAY[]::text[]
    END
  );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 2. Main orchestration function: parse requirement and create optimization
CREATE OR REPLACE FUNCTION supply_chain.godmode_orchestrate_by_requirement(
  p_network_id uuid,
  p_requirement_text text,
  p_optimization_type text DEFAULT 'balanced'
)
RETURNS jsonb AS $$
DECLARE
  v_requirement_id uuid;
  v_parsed jsonb;
  v_validation jsonb;
  v_tenant_id uuid;
BEGIN
  -- Get tenant from network
  SELECT tenant_id INTO v_tenant_id FROM supply_chain.networks WHERE id = p_network_id;

  -- Validate the requirement
  v_validation := supply_chain.godmode_validate_requirement(p_requirement_text, p_network_id);

  IF NOT (v_validation->>'valid')::boolean THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Requirement validation failed',
      'validation', v_validation
    );
  END IF;

  v_parsed := v_validation->'parsed';

  -- Create requirement record
  INSERT INTO supply_chain.godmode_requirements (
    tenant_id,
    network_id,
    requirement_text,
    parsed_requirements,
    quantity,
    location,
    lead_time_days,
    budget_per_unit,
    esg_score_minimum,
    confidence_score,
    created_by,
    status
  ) VALUES (
    v_tenant_id,
    p_network_id,
    p_requirement_text,
    v_parsed,
    (v_parsed->>'quantity')::integer,
    v_parsed->>'location',
    (v_parsed->>'lead_time_days')::integer,
    (v_parsed->>'max_budget_per_unit')::numeric,
    (v_parsed->>'esg_minimum')::integer,
    (v_validation->>'confidence')::numeric,
    auth.uid(),
    'processing'
  )
  RETURNING supply_chain.godmode_requirements.id INTO v_requirement_id;

  -- Log decision
  INSERT INTO supply_chain.godmode_decisions (
    tenant_id,
    requirement_id,
    decision_type,
    decision_data,
    reasoning,
    made_by,
    approval_status
  ) VALUES (
    v_tenant_id,
    v_requirement_id,
    'parse',
    v_parsed,
    'Natural language requirement parsed',
    auth.uid(),
    'approved'
  );

  RETURN jsonb_build_object(
    'success', true,
    'requirement_id', v_requirement_id,
    'parsed', v_parsed,
    'next_step', 'godmode_optimize_for_target'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. Optimize supply chain for target objective
CREATE OR REPLACE FUNCTION supply_chain.godmode_optimize_for_target(
  p_network_id uuid,
  p_requirement_id uuid,
  p_goal text DEFAULT 'balanced'
)
RETURNS jsonb AS $$
DECLARE
  v_requirement supply_chain.godmode_requirements%ROWTYPE;
  v_optimization_id uuid;
  v_primary_solution jsonb;
  v_alternatives jsonb[];
  v_tenant_id uuid;
  v_total_cost numeric;
  v_lead_time integer;
BEGIN
  -- Get requirement and tenant
  SELECT * INTO v_requirement FROM supply_chain.godmode_requirements WHERE id = p_requirement_id;
  SELECT tenant_id INTO v_tenant_id FROM supply_chain.networks WHERE id = p_network_id;

  -- Build primary sourcing solution (simplified for example)
  v_primary_solution := jsonb_build_object(
    'strategy', p_goal,
    'suppliers', ARRAY[]::text[],
    'total_cost', 100000,
    'lead_time_days', v_requirement.lead_time_days,
    'esg_score', 85,
    'quality_score', 90,
    'risk_score', 25
  );

  -- Create alternative solutions
  v_alternatives := ARRAY[
    jsonb_build_object(
      'strategy', 'cost_optimized',
      'total_cost', 85000,
      'lead_time_days', v_requirement.lead_time_days + 15,
      'esg_score', 72,
      'quality_score', 85
    ),
    jsonb_build_object(
      'strategy', 'time_optimized',
      'total_cost', 120000,
      'lead_time_days', v_requirement.lead_time_days - 10,
      'esg_score', 88,
      'quality_score', 95
    )
  ];

  -- Create optimization record
  INSERT INTO supply_chain.godmode_optimizations (
    tenant_id,
    requirement_id,
    optimization_type,
    primary_solution,
    alternatives,
    total_cost,
    estimated_lead_time,
    quality_score,
    esg_score,
    risk_score,
    sourcing_routes
  ) VALUES (
    v_tenant_id,
    p_requirement_id,
    p_goal,
    v_primary_solution,
    v_alternatives,
    (v_primary_solution->>'total_cost')::numeric,
    (v_primary_solution->>'lead_time_days')::integer,
    (v_primary_solution->>'quality_score')::numeric,
    (v_primary_solution->>'esg_score')::numeric,
    (v_primary_solution->>'risk_score')::numeric,
    ARRAY[jsonb_build_object('origin', 'primary')]::jsonb[]
  )
  RETURNING supply_chain.godmode_optimizations.id INTO v_optimization_id;

  -- Log optimization decision
  INSERT INTO supply_chain.godmode_decisions (
    tenant_id,
    requirement_id,
    optimization_id,
    decision_type,
    decision_data,
    reasoning,
    made_by,
    approval_status
  ) VALUES (
    v_tenant_id,
    p_requirement_id,
    v_optimization_id,
    'optimize',
    jsonb_build_object('goal', p_goal, 'strategy', v_primary_solution->>'strategy'),
    'Supply chain optimization completed for goal: ' || p_goal,
    auth.uid(),
    'pending'
  );

  -- Update requirement status
  UPDATE supply_chain.godmode_requirements
  SET status = 'optimized'
  WHERE id = p_requirement_id;

  RETURN jsonb_build_object(
    'success', true,
    'optimization_id', v_optimization_id,
    'primary_solution', v_primary_solution,
    'alternatives', v_alternatives,
    'next_step', 'review alternatives or execute'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. Set global rules for supply chain decisions
CREATE OR REPLACE FUNCTION supply_chain.godmode_set_global_rule(
  p_rule_name text,
  p_rule_type text,
  p_rule_value jsonb,
  p_priority integer DEFAULT 100
)
RETURNS jsonb AS $$
DECLARE
  v_rule_id uuid;
  v_tenant_id uuid;
BEGIN
  v_tenant_id := auth.uid_to_tenant();

  -- Upsert rule
  INSERT INTO supply_chain.godmode_global_rules (
    tenant_id,
    rule_name,
    rule_type,
    rule_value,
    priority,
    created_by,
    is_active
  ) VALUES (
    v_tenant_id,
    p_rule_name,
    p_rule_type,
    p_rule_value,
    p_priority,
    auth.uid(),
    true
  )
  ON CONFLICT (tenant_id, rule_name) DO UPDATE
  SET rule_value = p_rule_value,
      priority = p_priority,
      updated_at = now()
  RETURNING supply_chain.godmode_global_rules.id INTO v_rule_id;

  RETURN jsonb_build_object(
    'success', true,
    'rule_id', v_rule_id,
    'rule_name', p_rule_name,
    'rule_type', p_rule_type,
    'message', 'Rule set successfully'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. Get all requirements for a network
CREATE OR REPLACE FUNCTION supply_chain.godmode_get_requirements(
  p_network_id uuid DEFAULT NULL,
  p_status text DEFAULT NULL
)
RETURNS TABLE (
  id uuid,
  requirement_text text,
  status text,
  quantity integer,
  location text,
  esg_score_minimum integer,
  confidence_score numeric,
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    gr.id,
    gr.requirement_text,
    gr.status,
    gr.quantity,
    gr.location,
    gr.esg_score_minimum,
    gr.confidence_score,
    gr.created_at
  FROM supply_chain.godmode_requirements gr
  WHERE gr.tenant_id = auth.uid_to_tenant()
    AND (p_network_id IS NULL OR gr.network_id = p_network_id)
    AND (p_status IS NULL OR gr.status = p_status)
  ORDER BY gr.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 6. Get all decisions (audit trail)
CREATE OR REPLACE FUNCTION supply_chain.godmode_get_decisions(
  p_requirement_id uuid DEFAULT NULL,
  p_decision_type text DEFAULT NULL
)
RETURNS TABLE (
  id uuid,
  decision_type text,
  reasoning text,
  approval_status text,
  made_by_email text,
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    gd.id,
    gd.decision_type,
    gd.reasoning,
    gd.approval_status,
    au.email,
    gd.created_at
  FROM supply_chain.godmode_decisions gd
  LEFT JOIN auth.users au ON gd.made_by = au.id
  WHERE gd.tenant_id = auth.uid_to_tenant()
    AND (p_requirement_id IS NULL OR gd.requirement_id = p_requirement_id)
    AND (p_decision_type IS NULL OR gd.decision_type = p_decision_type)
  ORDER BY gd.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 7. Get complete audit trail for a requirement
CREATE OR REPLACE FUNCTION supply_chain.godmode_get_audit_trail(
  p_requirement_id uuid
)
RETURNS jsonb AS $$
DECLARE
  v_requirement supply_chain.godmode_requirements%ROWTYPE;
  v_decisions jsonb;
  v_audit jsonb;
BEGIN
  SELECT * INTO v_requirement FROM supply_chain.godmode_requirements WHERE id = p_requirement_id;

  SELECT jsonb_agg(jsonb_build_object(
    'id', gd.id,
    'type', gd.decision_type,
    'reasoning', gd.reasoning,
    'status', gd.approval_status,
    'timestamp', gd.created_at,
    'data', gd.decision_data
  )) INTO v_decisions
  FROM supply_chain.godmode_decisions gd
  WHERE gd.requirement_id = p_requirement_id
  ORDER BY gd.created_at;

  v_audit := jsonb_build_object(
    'requirement_id', p_requirement_id,
    'requirement_text', v_requirement.requirement_text,
    'status', v_requirement.status,
    'created_at', v_requirement.created_at,
    'decisions', COALESCE(v_decisions, '[]'::jsonb),
    'decision_count', (SELECT COUNT(*) FROM supply_chain.godmode_decisions WHERE requirement_id = p_requirement_id)
  );

  RETURN v_audit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 8. Execute sourcing plan
CREATE OR REPLACE FUNCTION supply_chain.godmode_execute_sourcing_plan(
  p_optimization_id uuid,
  p_plan_steps jsonb[] DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_plan_id uuid;
  v_optimization supply_chain.godmode_optimizations%ROWTYPE;
  v_tenant_id uuid;
BEGIN
  SELECT * INTO v_optimization FROM supply_chain.godmode_optimizations WHERE id = p_optimization_id;
  v_tenant_id := auth.uid_to_tenant();

  -- Create execution plan
  INSERT INTO supply_chain.godmode_execution_plans (
    tenant_id,
    optimization_id,
    plan_steps,
    total_cost,
    estimated_duration_days,
    status
  ) VALUES (
    v_tenant_id,
    p_optimization_id,
    COALESCE(p_plan_steps, ARRAY[jsonb_build_object('step', 1, 'action', 'initiate_sourcing')]::jsonb[]),
    v_optimization.total_cost,
    v_optimization.estimated_lead_time,
    'ready'
  )
  RETURNING supply_chain.godmode_execution_plans.id INTO v_plan_id;

  -- Log execution decision
  INSERT INTO supply_chain.godmode_decisions (
    tenant_id,
    requirement_id,
    optimization_id,
    decision_type,
    decision_data,
    reasoning,
    made_by,
    approval_status
  ) VALUES (
    v_tenant_id,
    v_optimization.requirement_id,
    p_optimization_id,
    'execute',
    jsonb_build_object('plan_id', v_plan_id, 'steps_count', COALESCE(array_length(p_plan_steps, 1), 1)),
    'Execution plan created and ready to deploy',
    auth.uid(),
    'approved'
  );

  RETURN jsonb_build_object(
    'success', true,
    'plan_id', v_plan_id,
    'status', 'ready',
    'estimated_completion', (now() + (v_optimization.estimated_lead_time || ' days')::interval)::text,
    'message', 'Sourcing plan created and ready for execution'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execution to authenticated users
GRANT EXECUTE ON FUNCTION supply_chain.godmode_validate_requirement TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_orchestrate_by_requirement TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_optimize_for_target TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_set_global_rule TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_get_requirements TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_get_decisions TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_get_audit_trail TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.godmode_execute_sourcing_plan TO authenticated;
