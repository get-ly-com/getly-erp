-- Phase 5: Supply Chain Industry DNA - RPCs for blueprint queries and operations

-- 1. Get complete supply chain blueprint for a given industry
CREATE OR REPLACE FUNCTION supply_chain.get_industry_supply_chain_blueprint(
  p_industry_code text
) RETURNS jsonb AS $$
DECLARE
  v_blueprint jsonb;
  v_blueprint_id uuid;
BEGIN
  -- Get industry template and blueprint
  SELECT bp.id INTO v_blueprint_id
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code
  LIMIT 1;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Blueprint not found for industry: ' || p_industry_code
    );
  END IF;

  -- Build comprehensive blueprint response
  SELECT jsonb_build_object(
    'blueprint', (
      SELECT jsonb_build_object(
        'id', bp.id,
        'industry_code', bp.industry_code,
        'industry_name', bp.industry_name,
        'description', bp.description,
        'typical_tier_count', bp.typical_tier_count,
        'typical_lead_time_days', bp.typical_lead_time_days,
        'complexity_score', bp.complexity_score,
        'industry_type', bp.industry_type,
        'typical_roles', bp.typical_roles,
        'high_risk_areas', bp.high_risk_areas,
        'regulatory_requirements', bp.regulatory_requirements
      )
      FROM supply_chain.blueprints bp
      WHERE bp.id = v_blueprint_id
    ),
    'tier_structures', (
      SELECT jsonb_agg(
        jsonb_build_object(
          'tier_level', ts.tier_level,
          'tier_name', ts.tier_name,
          'alternative_names', ts.alternative_names,
          'typical_roles', ts.typical_roles,
          'lead_time_to_next_tier_days', ts.lead_time_to_next_tier_days,
          'quality_metrics', ts.quality_metrics,
          'required_certifications', ts.required_certifications,
          'risk_factors', ts.risk_factors,
          'typical_supplier_concentration', ts.typical_supplier_concentration,
          'multi_sourcing_common', ts.multi_sourcing_common
        )
      )
      FROM supply_chain.tier_structures ts
      WHERE ts.blueprint_id = v_blueprint_id
      ORDER BY ts.tier_level
    ),
    'critical_paths', (
      SELECT jsonb_agg(
        jsonb_build_object(
          'path_name', cp.path_name,
          'description', cp.description,
          'tier_sequence', cp.tier_sequence,
          'total_lead_time_days', cp.total_lead_time_days,
          'milestones', cp.milestones,
          'dependencies', cp.dependencies,
          'failure_modes', cp.failure_modes,
          'recovery_strategies', cp.recovery_strategies,
          'quality_gates', cp.quality_gates,
          'risk_level', cp.risk_level
        )
      )
      FROM supply_chain.critical_paths cp
      WHERE cp.blueprint_id = v_blueprint_id
    )
  ) INTO v_blueprint;

  RETURN jsonb_build_object(
    'success', true,
    'data', v_blueprint
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 2. List all available supply chain blueprints
CREATE OR REPLACE FUNCTION supply_chain.list_supply_chain_blueprints(
  p_industry_type text DEFAULT NULL,
  p_status text DEFAULT 'active'
) RETURNS jsonb AS $$
BEGIN
  RETURN jsonb_build_object(
    'success', true,
    'data', (
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', b.id,
          'industry_code', b.industry_code,
          'industry_name', b.industry_name,
          'industry_type', b.industry_type,
          'typical_tier_count', b.typical_tier_count,
          'complexity_score', b.complexity_score,
          'typical_lead_time_days', b.typical_lead_time_days
        )
      )
      FROM supply_chain.blueprints b
      WHERE (p_industry_type IS NULL OR b.industry_type = p_industry_type)
        AND b.status = p_status
      ORDER BY b.industry_name
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 3. Get tier structure for specific industry and tier level
CREATE OR REPLACE FUNCTION supply_chain.get_tier_structure(
  p_industry_code text,
  p_tier_level integer
) RETURNS jsonb AS $$
DECLARE
  v_blueprint_id uuid;
BEGIN
  SELECT bp.id INTO v_blueprint_id
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Industry not found');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'data', (
      SELECT jsonb_build_object(
        'tier_level', ts.tier_level,
        'tier_name', ts.tier_name,
        'alternative_names', ts.alternative_names,
        'typical_roles', ts.typical_roles,
        'lead_time_to_next_tier_days', ts.lead_time_to_next_tier_days,
        'typical_order_volume_units', ts.typical_order_volume_units,
        'average_cost_index', ts.average_cost_index,
        'quality_metrics', ts.quality_metrics,
        'required_certifications', ts.required_certifications,
        'risk_factors', ts.risk_factors,
        'typical_supplier_concentration', ts.typical_supplier_concentration
      )
      FROM supply_chain.tier_structures ts
      WHERE ts.blueprint_id = v_blueprint_id
        AND ts.tier_level = p_tier_level
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 4. Get critical path analysis for an industry
CREATE OR REPLACE FUNCTION supply_chain.get_critical_path_analysis(
  p_industry_code text,
  p_path_name text DEFAULT NULL
) RETURNS jsonb AS $$
DECLARE
  v_blueprint_id uuid;
BEGIN
  SELECT bp.id INTO v_blueprint_id
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Industry not found');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'data', (
      SELECT jsonb_agg(
        jsonb_build_object(
          'path_name', cp.path_name,
          'description', cp.description,
          'tier_sequence', cp.tier_sequence,
          'total_lead_time_days', cp.total_lead_time_days,
          'milestones', cp.milestones,
          'dependencies', cp.dependencies,
          'failure_modes', cp.failure_modes,
          'recovery_strategies', cp.recovery_strategies,
          'quality_gates', cp.quality_gates,
          'risk_level', cp.risk_level,
          'alternate_paths', cp.alternate_paths
        )
      )
      FROM supply_chain.critical_paths cp
      WHERE cp.blueprint_id = v_blueprint_id
        AND (p_path_name IS NULL OR cp.path_name = p_path_name)
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 5. Get industry template with customizations
CREATE OR REPLACE FUNCTION supply_chain.get_industry_template(
  p_industry_code text
) RETURNS jsonb AS $$
BEGIN
  RETURN jsonb_build_object(
    'success', true,
    'data', (
      SELECT jsonb_build_object(
        'industry_code', it.industry_code,
        'industry_name', it.industry_name,
        'blueprint_id', it.blueprint_id,
        'specific_roles', it.specific_roles,
        'specific_certifications', it.specific_certifications,
        'country_regulations', it.country_regulations,
        'typical_supplier_count', it.typical_supplier_count,
        'typical_contract_duration_months', it.typical_contract_duration_months,
        'typical_payment_terms', it.typical_payment_terms,
        'typical_incoterms', it.typical_incoterms,
        'required_documents', it.required_documents,
        'typical_forecast_accuracy_pct', it.typical_forecast_accuracy_pct,
        'typical_stock_turn_ratio', it.typical_stock_turn_ratio,
        'seasonality_patterns', it.seasonality_patterns,
        'customizations', it.customizations
      )
      FROM supply_chain.industry_templates it
      WHERE it.industry_code = p_industry_code
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 6. Find optimal tier suppliers for a given requirement
CREATE OR REPLACE FUNCTION supply_chain.find_suppliers_by_tier_requirements(
  p_industry_code text,
  p_tier_level integer,
  p_min_quality_score numeric DEFAULT 70,
  p_max_lead_time_days integer DEFAULT NULL
) RETURNS jsonb AS $$
DECLARE
  v_blueprint_id uuid;
  v_typical_lead_time integer;
BEGIN
  SELECT bp.id INTO v_blueprint_id
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Industry not found');
  END IF;

  -- Get tier structure info
  SELECT ts.lead_time_to_next_tier_days INTO v_typical_lead_time
  FROM supply_chain.tier_structures ts
  WHERE ts.blueprint_id = v_blueprint_id
    AND ts.tier_level = p_tier_level;

  RETURN jsonb_build_object(
    'success', true,
    'data', jsonb_build_object(
      'tier_level', p_tier_level,
      'required_quality_score', p_min_quality_score,
      'max_lead_time_days', COALESCE(p_max_lead_time_days, v_typical_lead_time),
      'typical_lead_time_days', v_typical_lead_time,
      'criteria', jsonb_build_object(
        'quality_minimum', p_min_quality_score,
        'lead_time_maximum', COALESCE(p_max_lead_time_days, v_typical_lead_time),
        'industry_code', p_industry_code
      )
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 7. Get supply chain risk assessment for industry
CREATE OR REPLACE FUNCTION supply_chain.assess_industry_supply_chain_risk(
  p_industry_code text
) RETURNS jsonb AS $$
DECLARE
  v_blueprint_id uuid;
  v_avg_complexity numeric;
  v_avg_path_risk numeric;
  v_high_risk_tiers integer;
BEGIN
  SELECT bp.id INTO v_blueprint_id
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Industry not found');
  END IF;

  -- Get complexity score
  SELECT bp.complexity_score INTO v_avg_complexity
  FROM supply_chain.blueprints bp
  WHERE bp.id = v_blueprint_id;

  -- Get average critical path risk
  SELECT AVG(cp.risk_level) INTO v_avg_path_risk
  FROM supply_chain.critical_paths cp
  WHERE cp.blueprint_id = v_blueprint_id;

  -- Count high-risk tiers
  SELECT COUNT(*) INTO v_high_risk_tiers
  FROM supply_chain.tier_structures ts
  WHERE ts.blueprint_id = v_blueprint_id
    AND array_length(ts.risk_factors, 1) > 0;

  RETURN jsonb_build_object(
    'success', true,
    'data', jsonb_build_object(
      'industry_code', p_industry_code,
      'complexity_score', v_avg_complexity,
      'average_critical_path_risk', ROUND(v_avg_path_risk::numeric, 2),
      'high_risk_tier_count', v_high_risk_tiers,
      'overall_risk_level', CASE
        WHEN COALESCE(v_avg_path_risk, 0) > 7 OR v_avg_complexity > 8 THEN 'High'
        WHEN COALESCE(v_avg_path_risk, 0) > 5 OR v_avg_complexity > 6 THEN 'Medium'
        ELSE 'Low'
      END
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- 8. Get recommended network configuration for industry
CREATE OR REPLACE FUNCTION supply_chain.get_recommended_network_config(
  p_industry_code text
) RETURNS jsonb AS $$
DECLARE
  v_blueprint_id uuid;
  v_tier_count integer;
  v_complexity integer;
  v_lead_time integer;
BEGIN
  SELECT bp.id, bp.typical_tier_count, bp.complexity_score, bp.typical_lead_time_days
  INTO v_blueprint_id, v_tier_count, v_complexity, v_lead_time
  FROM supply_chain.blueprints bp
  WHERE bp.industry_code = p_industry_code;

  IF v_blueprint_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Industry not found');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'data', jsonb_build_object(
      'industry_code', p_industry_code,
      'recommended_tier_depth', v_tier_count,
      'recommended_lead_time_buffer_pct', CASE
        WHEN v_complexity >= 8 THEN 50
        WHEN v_complexity >= 6 THEN 30
        ELSE 15
      END,
      'recommended_supplier_count', CASE
        WHEN v_complexity >= 8 THEN '5-10'
        WHEN v_complexity >= 6 THEN '3-7'
        ELSE '1-3'
      END,
      'recommended_forecast_horizon_days', CASE
        WHEN v_lead_time >= 60 THEN 90
        WHEN v_lead_time >= 30 THEN 60
        ELSE 30
      END,
      'recommended_safety_stock_pct', CASE
        WHEN v_complexity >= 8 THEN 25
        WHEN v_complexity >= 6 THEN 15
        ELSE 10
      END,
      'recommended_monitoring_frequency', CASE
        WHEN v_complexity >= 8 THEN 'Daily'
        WHEN v_complexity >= 6 THEN 'Weekly'
        ELSE 'Monthly'
      END
    )
  );
END;
$$ LANGUAGE plpgsql STABLE;

-- Set proper permissions
REVOKE ALL ON FUNCTION supply_chain.get_industry_supply_chain_blueprint(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.list_supply_chain_blueprints(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.get_tier_structure(text, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.get_critical_path_analysis(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.get_industry_template(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.find_suppliers_by_tier_requirements(text, integer, numeric, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.assess_industry_supply_chain_risk(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION supply_chain.get_recommended_network_config(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION supply_chain.get_industry_supply_chain_blueprint(text) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.list_supply_chain_blueprints(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_tier_structure(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_critical_path_analysis(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_industry_template(text) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.find_suppliers_by_tier_requirements(text, integer, numeric, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.assess_industry_supply_chain_risk(text) TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_recommended_network_config(text) TO authenticated;
