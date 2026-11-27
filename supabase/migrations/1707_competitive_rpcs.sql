-- Migration 1707: Win/Loss & Price Optimization RPCs
-- Applied: 2026-11-27

-- Analyze win/loss patterns
CREATE OR REPLACE FUNCTION revenue_intelligence.analyze_win_loss(p_tenant UUID)
  RETURNS TABLE(
    win_rate NUMERIC,
    avg_deal_size NUMERIC,
    top_competitor TEXT,
    competitor_win_rate NUMERIC,
    top_loss_reason TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    (COUNT(CASE WHEN do.outcome = 'won' THEN 1 END)::NUMERIC /
     NULLIF(COUNT(*), 0)) * 100 as win_rate,
    AVG(do.final_value),
    MODE() WITHIN GROUP (ORDER BY do.competitor_won_against),
    COUNT(CASE WHEN do.outcome = 'lost' AND do.competitor_won_against = MODE() WITHIN GROUP (ORDER BY do.competitor_won_against) THEN 1 END)::NUMERIC /
    NULLIF(COUNT(CASE WHEN do.outcome = 'lost' THEN 1 END), 0) * 100,
    MODE() WITHIN GROUP (ORDER BY do.loss_reason)
  FROM revenue_intelligence.deal_outcomes do
  WHERE do.tenant_id = p_tenant;
END;
$function$;

-- Optimize pricing recommendations
CREATE OR REPLACE FUNCTION revenue_intelligence.optimize_pricing(p_tenant UUID, p_product_sku TEXT)
  RETURNS TABLE(
    opt_id UUID,
    current_price NUMERIC,
    recommended_price NUMERIC,
    revenue_impact_percent NUMERIC,
    recommendation_reason TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_current_price NUMERIC;
  v_win_rate NUMERIC;
  v_market_demand TEXT;
  v_competitor_avg NUMERIC;
BEGIN
  -- Get current price
  SELECT current_price INTO v_current_price
  FROM revenue_intelligence.price_optimization
  WHERE tenant_id = p_tenant AND product_sku = p_product_sku
  LIMIT 1;

  -- Calculate win rate at current price
  SELECT (COUNT(CASE WHEN do.outcome = 'won' THEN 1 END)::NUMERIC /
          NULLIF(COUNT(*), 0))
  INTO v_win_rate
  FROM revenue_intelligence.deal_outcomes do
  WHERE do.tenant_id = p_tenant AND do.close_date >= CURRENT_DATE - INTERVAL '90 days';

  INSERT INTO revenue_intelligence.price_optimization (
    tenant_id, product_sku, current_price, recommended_price,
    revenue_impact_percent, win_rate_at_price, recommendation_reason
  ) VALUES (
    p_tenant, p_product_sku, v_current_price,
    CASE WHEN v_win_rate < 0.5 THEN v_current_price * 0.9 ELSE v_current_price * 1.1 END,
    CASE WHEN v_win_rate < 0.5 THEN 15 ELSE -5 END,
    v_win_rate,
    CASE WHEN v_win_rate < 0.5 THEN 'Reduce price to improve win rate' ELSE 'Increase price to optimize margin' END
  )
  RETURNING id, current_price, recommended_price, revenue_impact_percent, recommendation_reason;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION revenue_intelligence.analyze_win_loss(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.optimize_pricing(UUID, TEXT) TO authenticated;
