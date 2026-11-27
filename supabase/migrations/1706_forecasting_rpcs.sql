-- Migration 1706: Revenue Forecasting & Quota RPCs
-- Applied: 2026-11-27

-- Generate revenue forecast
CREATE OR REPLACE FUNCTION revenue_intelligence.generate_forecast(
  p_tenant UUID,
  p_forecast_period TEXT,
  p_forecast_type TEXT DEFAULT 'likely'
)
  RETURNS TABLE(
    forecast_id UUID,
    total_forecast NUMERIC,
    confidence_score NUMERIC,
    deal_count INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_base_forecast NUMERIC;
  v_pipeline_forecast NUMERIC;
  v_confidence NUMERIC;
  v_deal_count INT;
  v_avg_deal_size NUMERIC;
  v_win_rate NUMERIC;
BEGIN
  -- Calculate base forecast from historical revenue
  SELECT COALESCE(SUM(co.final_value), 0) / NULLIF(COUNT(*), 0)
  INTO v_base_forecast
  FROM revenue_intelligence.deal_outcomes co
  WHERE co.tenant_id = p_tenant AND co.outcome = 'won'
    AND co.close_date >= CURRENT_DATE - INTERVAL '90 days';

  -- Calculate pipeline forecast
  SELECT
    COALESCE(SUM(o.value * ds.overall_win_probability), 0),
    COALESCE(AVG(ds.overall_win_probability), 0),
    COUNT(*)
  INTO v_pipeline_forecast, v_confidence, v_deal_count
  FROM revenue_intelligence.opportunities o
  LEFT JOIN revenue_intelligence.deal_scores ds ON o.id = ds.opportunity_id
  WHERE o.tenant_id = p_tenant
    AND o.stage IN ('proposal', 'negotiation')
    AND o.expected_close_date <= CURRENT_DATE + INTERVAL '90 days';

  INSERT INTO revenue_intelligence.revenue_forecasts (
    tenant_id, forecast_period, forecast_type, base_forecast,
    pipeline_forecast, confidence_score, win_rate_assumption, deal_count_forecast
  ) VALUES (
    p_tenant, p_forecast_period, p_forecast_type,
    v_base_forecast, COALESCE(v_pipeline_forecast, 0),
    COALESCE(v_confidence, 0.5), COALESCE(v_confidence, 0.5),
    COALESCE(v_deal_count, 0)
  )
  RETURNING id, total_forecast, confidence_score, deal_count_forecast;
END;
$function$;

-- Auto-recommend quota adjustments
CREATE OR REPLACE FUNCTION revenue_intelligence.recommend_quota_adjustments(p_tenant UUID)
  RETURNS TABLE(
    recommendation_id UUID,
    sales_rep_id UUID,
    current_quota NUMERIC,
    recommended_quota NUMERIC,
    adjustment_percent NUMERIC,
    confidence_score NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  WITH rep_performance AS (
    SELECT
      sq.sales_rep_id,
      sq.quota_amount,
      COALESCE(SUM(co.final_value), 0) as actual_revenue,
      COALESCE(AVG(ds.overall_win_probability), 0) as avg_win_prob,
      COUNT(DISTINCT o.id) as deal_count
    FROM revenue_intelligence.sales_quotas sq
    LEFT JOIN revenue_intelligence.opportunities o ON sq.sales_rep_id = o.owner_id
    LEFT JOIN revenue_intelligence.deal_scores ds ON o.id = ds.opportunity_id
    LEFT JOIN revenue_intelligence.deal_outcomes co ON o.id = co.opportunity_id AND co.outcome = 'won'
    WHERE sq.tenant_id = p_tenant
    GROUP BY sq.sales_rep_id, sq.quota_amount
  )
  INSERT INTO revenue_intelligence.quota_recommendations (
    tenant_id, sales_rep_id, current_quota, recommended_quota,
    adjustment_percent, reasoning, confidence_score
  )
  SELECT
    p_tenant,
    rp.sales_rep_id,
    rp.quota_amount,
    CASE
      WHEN (rp.actual_revenue / NULLIF(rp.quota_amount, 0)) > 1.2 THEN rp.quota_amount * 1.15
      WHEN (rp.actual_revenue / NULLIF(rp.quota_amount, 0)) < 0.8 THEN rp.quota_amount * 0.9
      ELSE rp.quota_amount
    END,
    CASE
      WHEN (rp.actual_revenue / NULLIF(rp.quota_amount, 0)) > 1.2 THEN 15
      WHEN (rp.actual_revenue / NULLIF(rp.quota_amount, 0)) < 0.8 THEN -10
      ELSE 0
    END,
    'Based on ' || rp.deal_count || ' deals and ' || (rp.avg_win_prob * 100)::INT || '% win rate',
    0.85
  FROM rep_performance rp
  RETURNING id, sales_rep_id, current_quota, recommended_quota, adjustment_percent, confidence_score;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION revenue_intelligence.generate_forecast(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.recommend_quota_adjustments(UUID) TO authenticated;
