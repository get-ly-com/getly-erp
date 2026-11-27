-- Migration 1709: Sales Coaching & Churn Prevention RPCs
-- Applied: 2026-11-27

-- Generate AI coaching recommendations
CREATE OR REPLACE FUNCTION revenue_intelligence.generate_coaching(p_tenant UUID, p_sales_rep_id UUID)
  RETURNS TABLE(
    coaching_id UUID,
    coaching_type TEXT,
    recommendation TEXT,
    priority INT,
    expected_impact_percent NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  WITH rep_metrics AS (
    SELECT
      COUNT(CASE WHEN ds.overall_win_probability < 0.3 THEN 1 END) as deals_at_risk,
      AVG(ds.overall_win_probability) as avg_win_prob,
      COUNT(DISTINCT o.id) as total_deals,
      COUNT(DISTINCT CASE WHEN o.stage = 'closed_won' THEN 1 END) as closed_deals
    FROM revenue_intelligence.opportunities o
    LEFT JOIN revenue_intelligence.deal_scores ds ON o.id = ds.opportunity_id
    WHERE o.tenant_id = p_tenant AND o.owner_id = p_sales_rep_id
  )
  INSERT INTO revenue_intelligence.sales_coaching (
    tenant_id, sales_rep_id, coaching_type, recommendation,
    priority, expected_impact_percent
  )
  SELECT
    p_tenant, p_sales_rep_id,
    CASE
      WHEN rm.avg_win_prob < 0.4 THEN 'deal_strategy'
      WHEN rm.deals_at_risk > 3 THEN 'objection_handling'
      ELSE 'pipeline'
    END,
    CASE
      WHEN rm.avg_win_prob < 0.4 THEN 'Focus on deal qualification and pipeline health'
      WHEN rm.deals_at_risk > 3 THEN 'Improve objection handling techniques'
      ELSE 'Build more pipeline'
    END,
    CASE WHEN rm.deals_at_risk > 3 THEN 5 ELSE 3 END,
    15
  FROM rep_metrics rm
  RETURNING id, coaching_type, recommendation, priority, expected_impact_percent;
END;
$function$;

-- Predict customer churn
CREATE OR REPLACE FUNCTION revenue_intelligence.predict_churn(p_tenant UUID, p_account_id TEXT)
  RETURNS TABLE(
    prediction_id UUID,
    churn_risk_score NUMERIC,
    risk_level TEXT,
    predicted_churn_date DATE,
    primary_risk_factor TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_risk_score NUMERIC := 0;
  v_primary_factor TEXT;
BEGIN
  -- Calculate risk based on health metrics
  SELECT CASE
    WHEN ch.overall_health_score < 0.4 THEN 0.9
    WHEN ch.overall_health_score < 0.6 THEN 0.7
    WHEN ch.overall_health_score < 0.8 THEN 0.4
    ELSE 0.1
  END INTO v_risk_score
  FROM revenue_intelligence.customer_health ch
  WHERE ch.tenant_id = p_tenant AND ch.account_id = p_account_id;

  v_primary_factor := CASE
    WHEN v_risk_score > 0.7 THEN 'Poor product adoption'
    WHEN v_risk_score > 0.5 THEN 'Support dissatisfaction'
    ELSE 'Expansion opportunity'
  END;

  INSERT INTO revenue_intelligence.churn_prediction (
    tenant_id, account_id, churn_risk_score,
    predicted_churn_date, primary_risk_factor
  ) VALUES (
    p_tenant, p_account_id, v_risk_score,
    CASE WHEN v_risk_score > 0.7 THEN CURRENT_DATE + INTERVAL '30 days' ELSE NULL END,
    v_primary_factor
  )
  RETURNING id, churn_risk_score, risk_level, predicted_churn_date, primary_risk_factor;
END;
$function$;

-- Schedule retention actions
CREATE OR REPLACE FUNCTION revenue_intelligence.schedule_retention_action(
  p_tenant UUID,
  p_account_id TEXT,
  p_action_type TEXT,
  p_owner_id UUID
)
  RETURNS TABLE(
    action_id UUID,
    action_type TEXT,
    due_date DATE,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  INSERT INTO revenue_intelligence.retention_actions (
    tenant_id, account_id, action_type, assigned_owner_id,
    action_description, expected_impact_percent, due_date
  ) VALUES (
    p_tenant, p_account_id, p_action_type, p_owner_id,
    'Automated retention action: ' || p_action_type,
    20,
    CURRENT_DATE + INTERVAL '7 days'
  )
  RETURNING id, action_type, due_date, status;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION revenue_intelligence.generate_coaching(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.predict_churn(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.schedule_retention_action(UUID, TEXT, TEXT, UUID) TO authenticated;
