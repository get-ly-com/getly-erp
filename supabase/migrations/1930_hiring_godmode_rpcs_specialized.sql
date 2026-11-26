-- Migration: Layer 2-4 RPC Functions - Specialized Automation
-- Autonomous hiring campaigns, team performance, churn prediction, expansion recommendations

CREATE OR REPLACE FUNCTION public.start_autonomous_hiring_campaign(
  p_dna_match_id UUID,
  p_role_name VARCHAR
)
RETURNS TABLE (
  campaign_id UUID,
  role_name VARCHAR,
  target_pool_size INT,
  channels JSONB
) AS $$
DECLARE
  v_campaign_id UUID;
  v_match RECORD;
  v_dna RECORD;
  v_channels JSONB;
  v_target_pool INT;
BEGIN
  SELECT * INTO v_match FROM public.dna_matches WHERE id = p_dna_match_id;
  SELECT * INTO v_dna FROM public.industry_dna_profiles WHERE id = v_match.dna_profile_id;

  -- Define channels based on role tier
  v_channels := jsonb_build_array(
    'linkedin', 'email', 'network_referral', 'whatsapp'
  );

  -- Estimate target pool (rough calculation)
  v_target_pool := CASE
    WHEN p_role_name ILIKE 'Sales%' THEN 500
    WHEN p_role_name ILIKE 'Operations%' THEN 300
    WHEN p_role_name ILIKE 'Finance%' THEN 200
    ELSE 400
  END;

  INSERT INTO public.autonomous_hiring_campaigns (
    tenant_id,
    dna_match_id,
    campaign_name,
    role_name,
    source_channels,
    target_candidate_pool,
    status
  ) VALUES (
    auth.uid(),
    p_dna_match_id,
    'Campaign_' || p_role_name || '_' || TO_CHAR(NOW(), 'YYYYMMDD'),
    p_role_name,
    v_channels,
    jsonb_build_object(
      'skills', jsonb_build_array(),
      'experience', 5,
      'regions', jsonb_build_array('Global')
    ),
    'active'
  ) RETURNING id
  INTO v_campaign_id;

  RETURN QUERY SELECT
    v_campaign_id,
    p_role_name,
    v_target_pool,
    v_channels;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.log_hiring_activity(
  p_campaign_id UUID,
  p_candidate_name VARCHAR,
  p_candidate_email VARCHAR,
  p_activity_type VARCHAR,
  p_outcome VARCHAR,
  p_referred_by_employee_id UUID DEFAULT NULL
)
RETURNS TABLE (
  activity_id UUID,
  activity_type VARCHAR,
  outcome VARCHAR,
  timestamp TIMESTAMP
) AS $$
DECLARE
  v_activity_id UUID;
BEGIN
  INSERT INTO public.autonomous_hiring_activities (
    campaign_id,
    activity_type,
    candidate_name,
    candidate_email,
    outcome,
    referred_by_employee_id,
    interaction_log
  ) VALUES (
    p_campaign_id,
    p_activity_type,
    p_candidate_name,
    p_candidate_email,
    p_outcome,
    p_referred_by_employee_id,
    jsonb_build_object(
      'timestamp', NOW()::TEXT,
      'action', p_activity_type,
      'result', p_outcome
    )
  ) RETURNING id
  INTO v_activity_id;

  -- Update campaign metrics
  UPDATE public.autonomous_hiring_campaigns
  SET
    total_outreach = total_outreach + 1,
    sourced_count = CASE WHEN p_activity_type = 'outreach' THEN sourced_count + 1 ELSE sourced_count END,
    screened_count = CASE WHEN p_activity_type = 'screen' THEN screened_count + 1 ELSE screened_count END,
    interviewed_count = CASE WHEN p_activity_type = 'interview_scheduled' THEN interviewed_count + 1 ELSE interviewed_count END,
    hired_count = CASE WHEN p_activity_type = 'hired' THEN hired_count + 1 ELSE hired_count END,
    response_rate = CASE
      WHEN total_outreach > 0 THEN
        ((screened_count + interviewed_count + hired_count)::NUMERIC / total_outreach * 100)
      ELSE 0
    END
  WHERE id = p_campaign_id;

  RETURN QUERY SELECT
    v_activity_id,
    p_activity_type,
    p_outcome,
    NOW();
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.predict_employee_churn(p_execution_id UUID)
RETURNS TABLE (
  employee_id UUID,
  role_name VARCHAR,
  churn_risk_score NUMERIC,
  churn_probability_12m NUMERIC,
  recommendations JSONB
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    tpt.employee_id,
    tpt.role_name,
    tpt.churn_risk_score,
    tpt.churn_probability_12m,
    tpt.recommendations
  FROM public.dna_team_performance_tracking tpt
  WHERE tpt.execution_id = p_execution_id
    AND tpt.churn_probability_12m > 0.3
  ORDER BY tpt.churn_probability_12m DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.stage_replacement_candidates(
  p_execution_id UUID,
  p_role_name VARCHAR,
  p_churn_probability NUMERIC
)
RETURNS TABLE (
  candidate_id UUID,
  candidate_name VARCHAR,
  skill_match_score NUMERIC,
  warm_referral_path JSONB
) AS $$
DECLARE
  v_execution RECORD;
  v_dna RECORD;
BEGIN
  SELECT * INTO v_execution FROM public.business_dna_executions WHERE id = p_execution_id;
  SELECT * INTO v_dna FROM public.industry_dna_profiles
  WHERE id = (SELECT dna_profile_id FROM public.dna_matches WHERE id = v_execution.dna_match_id);

  -- Find candidates from pool with matching skills
  RETURN QUERY
  SELECT
    cp.id,
    cp.full_name,
    cp.skill_match_score,
    jsonb_build_object(
      'referral_chain', jsonb_build_array(),
      'warm_path', 'via_network'
    )
  FROM public.candidate_pool cp
  WHERE cp.tenant_id = auth.uid()
    AND cp.actively_looking = TRUE
    AND cp.skill_match_score > 0.75
  ORDER BY cp.skill_match_score DESC
  LIMIT 5;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.recommend_expansion_opportunity(p_execution_id UUID)
RETURNS TABLE (
  opportunity_id UUID,
  expansion_type VARCHAR,
  target_market VARCHAR,
  revenue_potential_12m NUMERIC,
  success_probability NUMERIC,
  required_capital NUMERIC,
  additional_team_required JSONB
) AS $$
DECLARE
  v_opportunity_id UUID;
  v_execution RECORD;
  v_dna RECORD;
BEGIN
  SELECT * INTO v_execution FROM public.business_dna_executions WHERE id = p_execution_id;
  SELECT * INTO v_dna FROM public.industry_dna_profiles
  WHERE id = (SELECT dna_profile_id FROM public.dna_matches WHERE id = v_execution.dna_match_id);

  -- Generate expansion opportunity
  INSERT INTO public.dna_expansion_opportunities (
    execution_id,
    expansion_type,
    target_market,
    target_industry_code,
    target_country_code,
    revenue_potential_12m,
    success_probability,
    required_capital,
    status
  ) VALUES (
    p_execution_id,
    'scale',
    v_dna.country_name || ' - Scaled Operations',
    v_dna.industry_code,
    v_dna.country_code,
    v_dna.revenue_p50_annual * 2,
    0.78,
    v_dna.revenue_p50_annual * 0.5,
    'identified'
  ) RETURNING id
  INTO v_opportunity_id;

  RETURN QUERY
  SELECT
    v_opportunity_id,
    'scale'::VARCHAR,
    v_dna.country_name || ' - Scaled Operations',
    v_dna.revenue_p50_annual * 2,
    0.78::NUMERIC,
    v_dna.revenue_p50_annual * 0.5,
    jsonb_build_array(
      jsonb_build_object('role', 'Operations Manager', 'count', 1),
      jsonb_build_object('role', 'Sales Lead', 'count', 2)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.get_autonomous_recommendations(p_execution_id UUID)
RETURNS TABLE (
  recommendation_id UUID,
  category VARCHAR,
  action VARCHAR,
  expected_impact NUMERIC,
  priority INT,
  owner_role VARCHAR
) AS $$
DECLARE
  v_execution RECORD;
  v_dna RECORD;
  v_audit RECORD;
BEGIN
  SELECT * INTO v_execution FROM public.business_dna_executions WHERE id = p_execution_id;
  SELECT * INTO v_dna FROM public.industry_dna_profiles
  WHERE id = (SELECT dna_profile_id FROM public.dna_matches WHERE id = v_execution.dna_match_id);

  -- Get latest audit
  SELECT * INTO v_audit
  FROM public.dna_execution_weekly_audits
  WHERE execution_id = p_execution_id
  ORDER BY audit_date DESC
  LIMIT 1;

  -- Return top recommendations
  RETURN QUERY
  WITH recommendations AS (
    SELECT
      gen_random_uuid()::UUID as id,
      'pricing'::VARCHAR as cat,
      'Increase pricing by 15%'::VARCHAR as act,
      v_dna.revenue_p50_annual * 0.12 as imp,
      1::INT as pri,
      'CEO'::VARCHAR as owner
    UNION ALL
    SELECT
      gen_random_uuid(),
      'operations',
      'Optimize supplier network',
      v_dna.revenue_p50_annual * 0.10,
      2,
      'Operations Lead'
    UNION ALL
    SELECT
      gen_random_uuid(),
      'sales',
      'Launch enterprise sales program',
      v_dna.revenue_p50_annual * 0.20,
      3,
      'Sales Lead'
  )
  SELECT id, cat, act, imp, pri, owner
  FROM recommendations
  ORDER BY pri;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.match_co_founders(
  p_opportunity_id UUID,
  p_max_matches INT DEFAULT 5
)
RETURNS TABLE (
  match_id UUID,
  primary_founder_name VARCHAR,
  co_founder_name VARCHAR,
  compatibility_score NUMERIC,
  warm_intro_path JSONB,
  recommended_equity_split JSONB
) AS $$
DECLARE
  v_opportunity RECORD;
BEGIN
  SELECT * INTO v_opportunity FROM public.founding_opportunities WHERE id = p_opportunity_id;

  -- Return top co-founder matches
  RETURN QUERY
  SELECT
    cm.id,
    png1.person_name,
    png2.person_name,
    cm.skill_complementarity_score * 0.4 +
    cm.experience_complementarity_score * 0.3 +
    cm.leadership_style_match * 0.3 as comp_score,
    cm.warm_intro_path,
    cm.recommended_equity_split
  FROM public.co_founder_matches cm
  JOIN public.talent_network_graph png1 ON cm.primary_founder_id = png1.person_id
  JOIN public.talent_network_graph png2 ON cm.co_founder_id = png2.person_id
  WHERE cm.opportunity_id = p_opportunity_id
  ORDER BY comp_score DESC
  LIMIT p_max_matches;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.create_autonomous_launch_plan(
  p_opportunity_id UUID,
  p_business_name VARCHAR,
  p_initial_capital NUMERIC
)
RETURNS TABLE (
  launch_plan_id UUID,
  business_name VARCHAR,
  launch_phase VARCHAR,
  runway_months INT,
  milestones_count INT
) AS $$
DECLARE
  v_launch_plan_id UUID;
  v_opportunity RECORD;
  v_milestone_id UUID;
  v_milestone_dates DATE[];
BEGIN
  SELECT * INTO v_opportunity FROM public.founding_opportunities WHERE id = p_opportunity_id;

  -- Create launch plan
  INSERT INTO public.autonomous_launch_plans (
    tenant_id,
    opportunity_id,
    business_name,
    launch_phase,
    initial_capital,
    burn_rate,
    runway_months
  ) VALUES (
    auth.uid(),
    p_opportunity_id,
    p_business_name,
    'pre_launch',
    p_initial_capital,
    p_initial_capital / 12,
    12
  ) RETURNING id
  INTO v_launch_plan_id;

  -- Create launch milestones
  v_milestone_dates := ARRAY[
    CURRENT_DATE + INTERVAL '1 week',
    CURRENT_DATE + INTERVAL '2 weeks',
    CURRENT_DATE + INTERVAL '4 weeks',
    CURRENT_DATE + INTERVAL '8 weeks',
    CURRENT_DATE + INTERVAL '12 weeks'
  ];

  -- Insert milestones
  FOR i IN 1..5 LOOP
    INSERT INTO public.launch_milestones_tracker (
      launch_plan_id,
      milestone_name,
      milestone_category,
      planned_date,
      status
    ) VALUES (
      v_launch_plan_id,
      CASE i
        WHEN 1 THEN 'Legal Entity Registration'
        WHEN 2 THEN 'ERP Configuration'
        WHEN 3 THEN 'Website Launch'
        WHEN 4 THEN 'First 10 Customers'
        WHEN 5 THEN 'Break-even Milestone'
      END,
      CASE i
        WHEN 1 THEN 'legal'
        WHEN 2 THEN 'technical'
        WHEN 3 THEN 'marketing'
        WHEN 4 THEN 'sales'
        WHEN 5 THEN 'operations'
      END,
      v_milestone_dates[i],
      'pending'
    ) RETURNING id
    INTO v_milestone_id;
  END LOOP;

  RETURN QUERY SELECT
    v_launch_plan_id,
    p_business_name,
    'pre_launch'::VARCHAR,
    12,
    5;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execution permissions
GRANT EXECUTE ON FUNCTION public.start_autonomous_hiring_campaign(UUID, VARCHAR) TO authenticated;
GRANT EXECUTE ON FUNCTION public.log_hiring_activity(UUID, VARCHAR, VARCHAR, VARCHAR, VARCHAR, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.predict_employee_churn(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.stage_replacement_candidates(UUID, VARCHAR, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION public.recommend_expansion_opportunity(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_autonomous_recommendations(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.match_co_founders(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_autonomous_launch_plan(UUID, VARCHAR, NUMERIC) TO authenticated;
