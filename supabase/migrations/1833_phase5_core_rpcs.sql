-- Migration 1833: Phase 5 Core RPCs - Market Disruption & Network Effects
-- Core functions for market disruption tracking, network effects, and deployment orchestration
-- Part of Phase 5: Deployment Orchestration & Market Disruption

-- Get Market Disruption Score (0-100 representing competitive advantage)
CREATE OR REPLACE FUNCTION public.get_market_disruption_score()
RETURNS NUMERIC AS $$
DECLARE
  v_avg_advantage NUMERIC;
BEGIN
  SELECT AVG(getly_advantage_percent)
  INTO v_avg_advantage
  FROM public.market_disruption_metrics
  WHERE is_featured = true;

  -- Calculate score: cap at 100, minimum 0
  RETURN LEAST(100, COALESCE(v_avg_advantage / 100, 0));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Get Network Effects Score (how strong is the moat?)
CREATE OR REPLACE FUNCTION public.get_network_effects_score()
RETURNS TABLE(
  score NUMERIC,
  companies_joined INT,
  transactions_processed BIGINT,
  ai_accuracy NUMERIC,
  network_moat_strength NUMERIC,
  forecast_90_days NUMERIC,
  forecast_1_year NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(SUM(improvement_percent) / COUNT(*)::NUMERIC, 0) as score,
    (SELECT companies_joined FROM public.network_effects_tracker WHERE metric_name = 'companies_joined' LIMIT 1)::INT,
    (SELECT transactions_processed FROM public.network_effects_tracker WHERE metric_name = 'transactions_processed' LIMIT 1)::BIGINT,
    (SELECT ai_accuracy_percent FROM public.network_effects_tracker WHERE metric_name = 'ai_accuracy' LIMIT 1),
    (SELECT moat_strength_percent FROM public.network_effects_tracker WHERE metric_name = 'network_moat' LIMIT 1),
    (SELECT forecast_90_days FROM public.network_effects_tracker WHERE metric_name = 'network_moat' LIMIT 1),
    (SELECT forecast_1_year FROM public.network_effects_tracker WHERE metric_name = 'network_moat' LIMIT 1)
  FROM public.network_effects_tracker;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Forecast Network Advantage (how far ahead will we be in X months?)
CREATE OR REPLACE FUNCTION public.forecast_network_advantage(p_months_ahead INT DEFAULT 12)
RETURNS TABLE(
  projection_month INT,
  companies_projected INT,
  transactions_projected BIGINT,
  ai_accuracy_projected NUMERIC,
  moat_strength_projected NUMERIC,
  competitive_gap_advantage_multiplier NUMERIC
) AS $$
DECLARE
  v_current_companies INT;
  v_current_transactions BIGINT;
  v_current_accuracy NUMERIC;
  v_current_moat NUMERIC;
  v_monthly_company_growth NUMERIC;
  v_monthly_transaction_growth NUMERIC;
  v_monthly_accuracy_improvement NUMERIC;
  v_monthly_moat_improvement NUMERIC;
  i INT;
BEGIN
  -- Get current values
  SELECT companies_joined, transactions_processed, ai_accuracy_percent, moat_strength_percent
  INTO v_current_companies, v_current_transactions, v_current_accuracy, v_current_moat
  FROM public.network_effects_tracker
  WHERE metric_name = 'companies_joined' LIMIT 1;

  -- Get growth rates from compound_rate_percent for each metric
  SELECT compounding_rate_percent INTO v_monthly_company_growth
  FROM public.network_effects_tracker WHERE metric_name = 'companies_joined' LIMIT 1;

  SELECT compounding_rate_percent INTO v_monthly_transaction_growth
  FROM public.network_effects_tracker WHERE metric_name = 'transactions_processed' LIMIT 1;

  SELECT compounding_rate_percent INTO v_monthly_accuracy_improvement
  FROM public.network_effects_tracker WHERE metric_name = 'ai_accuracy' LIMIT 1;

  SELECT compounding_rate_percent INTO v_monthly_moat_improvement
  FROM public.network_effects_tracker WHERE metric_name = 'network_moat' LIMIT 1;

  -- Forecast for each month
  FOR i IN 1..p_months_ahead LOOP
    RETURN QUERY
    SELECT
      i,
      (v_current_companies * POWER(1 + v_monthly_company_growth / 100, i))::INT,
      (v_current_transactions * POWER(1 + v_monthly_transaction_growth / 100, i))::BIGINT,
      LEAST(100, v_current_accuracy + (v_monthly_accuracy_improvement * i)),
      LEAST(100, v_current_moat + (v_monthly_moat_improvement * i)),
      POWER(1.5, i / 6) -- Competitive gap grows exponentially
    ;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Get Competitive Response Status (what are competitors doing?)
CREATE OR REPLACE FUNCTION public.get_competitive_response()
RETURNS TABLE(
  competitor_name VARCHAR,
  features_launched INT,
  avg_months_behind NUMERIC,
  threat_level VARCHAR,
  getly_advantage_summary TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ci.competitor_name,
    COUNT(*)::INT as features_launched,
    AVG(ci.advantage_window_months)::NUMERIC,
    ci.threat_level,
    'Getly ' || ci.advantage_window_months || ' months ahead on ' || ci.feature_name || '; ' ||
    'Speed: ' || ci.speed_comparison::VARCHAR || 'x; ' ||
    'Cost: ' || ci.cost_comparison::VARCHAR || 'x'
  FROM public.competitive_intelligence ci
  GROUP BY ci.competitor_name, ci.threat_level
  ORDER BY ci.threat_level DESC, AVG(ci.advantage_window_months) DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Update Deployment Status
CREATE OR REPLACE FUNCTION public.update_deployment_status(
  p_phase INT,
  p_component_name VARCHAR,
  p_status VARCHAR,
  p_deployment_notes TEXT DEFAULT NULL
)
RETURNS uuid AS $$
DECLARE
  v_deployment_id UUID;
BEGIN
  UPDATE public.deployment_status
  SET
    status = p_status,
    updated_at = NOW(),
    deployment_timestamp = CASE WHEN p_status = 'completed' THEN NOW() ELSE deployment_timestamp END,
    deployment_notes = COALESCE(p_deployment_notes, deployment_notes)
  WHERE phase = p_phase AND component_name = p_component_name
  RETURNING id INTO v_deployment_id;

  RETURN v_deployment_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Verify All Deployments Complete
CREATE OR REPLACE FUNCTION public.verify_all_deployments_complete()
RETURNS TABLE(
  all_complete BOOLEAN,
  total_components INT,
  completed_components INT,
  failed_components INT,
  pending_components INT,
  completion_percent NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    (COUNT(*) FILTER (WHERE status = 'completed') = COUNT(*))::BOOLEAN,
    COUNT(*)::INT,
    COUNT(*) FILTER (WHERE status = 'completed')::INT,
    COUNT(*) FILTER (WHERE status = 'failed')::INT,
    COUNT(*) FILTER (WHERE status = 'pending')::INT,
    ROUND(100.0 * COUNT(*) FILTER (WHERE status = 'completed') / COUNT(*)::NUMERIC, 2)
  FROM public.deployment_status;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Enable Feature Rollout
CREATE OR REPLACE FUNCTION public.enable_feature_rollout(
  p_feature_name VARCHAR,
  p_rollout_percent NUMERIC
)
RETURNS uuid AS $$
DECLARE
  v_feature_id UUID;
BEGIN
  UPDATE public.feature_rollout_tracker
  SET
    rollout_percent = p_rollout_percent,
    users_enabled = CASE
      WHEN total_users > 0 THEN (total_users * p_rollout_percent / 100)::INT
      ELSE users_enabled
    END,
    updated_at = NOW(),
    rollout_start_date = CASE WHEN rollout_start_date IS NULL THEN NOW() ELSE rollout_start_date END
  WHERE feature_name = p_feature_name
  RETURNING id INTO v_feature_id;

  RETURN v_feature_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Get Phase Health (all systems operational?)
CREATE OR REPLACE FUNCTION public.get_phase_health()
RETURNS TABLE(
  phase INT,
  phase_name VARCHAR,
  health_percent NUMERIC,
  components_total INT,
  components_working INT,
  components_failed INT,
  critical_issues INT,
  status VARCHAR
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ds.phase,
    ds.phase_name,
    ROUND(100.0 * COUNT(*) FILTER (WHERE ds.status = 'completed') / COUNT(*)::NUMERIC, 2),
    COUNT(*)::INT,
    COUNT(*) FILTER (WHERE ds.status = 'completed')::INT,
    COUNT(*) FILTER (WHERE ds.status = 'failed')::INT,
    0::INT, -- Will be populated by monitoring
    CASE
      WHEN COUNT(*) FILTER (WHERE ds.status = 'failed') > 0 THEN 'CRITICAL'
      WHEN COUNT(*) FILTER (WHERE ds.status = 'completed') = COUNT(*) THEN 'HEALTHY'
      ELSE 'IN_PROGRESS'
    END
  FROM public.deployment_status ds
  GROUP BY ds.phase, ds.phase_name
  ORDER BY ds.phase;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Get Competitive Advantage Summary (dashboard view)
CREATE OR REPLACE FUNCTION public.get_competitive_advantage_summary()
RETURNS TABLE(
  metric_name VARCHAR,
  baseline_competitor VARCHAR,
  baseline_value NUMERIC,
  current_value NUMERIC,
  advantage_text VARCHAR,
  impact_annual_revenue NUMERIC,
  confidence_level NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    mdm.metric_name,
    mdm.baseline_competitor,
    mdm.baseline_value,
    mdm.current_value,
    mdm.getly_advantage_percent::VARCHAR || 'x ' || mdm.advantage_type,
    mdm.impact_on_revenue,
    mdm.data_confidence
  FROM public.market_disruption_metrics mdm
  WHERE mdm.display_on_dashboard = true
  ORDER BY mdm.display_priority;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Publish Go-Live Announcement
CREATE OR REPLACE FUNCTION public.publish_golive_announcement(p_announcement_id UUID)
RETURNS uuid AS $$
DECLARE
  v_announcement_id UUID;
BEGIN
  UPDATE public.golive_announcements
  SET
    is_published = true,
    published_date = NOW(),
    updated_at = NOW()
  WHERE id = p_announcement_id
  RETURNING id INTO v_announcement_id;

  RETURN v_announcement_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execute permissions
GRANT EXECUTE ON FUNCTION public.get_market_disruption_score() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_network_effects_score() TO authenticated;
GRANT EXECUTE ON FUNCTION public.forecast_network_advantage(INT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_competitive_response() TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_deployment_status(INT, VARCHAR, VARCHAR, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.verify_all_deployments_complete() TO authenticated;
GRANT EXECUTE ON FUNCTION public.enable_feature_rollout(VARCHAR, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_phase_health() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_competitive_advantage_summary() TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_golive_announcement(UUID) TO authenticated;
