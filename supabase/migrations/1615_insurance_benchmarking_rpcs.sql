-- Migration 1615: Insurance & Benchmarking RPCs - Phase 3
-- Applied: 2026-11-26

-- Enroll in zero-stockout insurance
CREATE OR REPLACE FUNCTION inventory_analytics.enroll_insurance(
  p_tenant UUID,
  p_inventory_item_id UUID,
  p_avg_inventory_value NUMERIC
)
  RETURNS TABLE(
    insurance_id UUID,
    annual_premium NUMERIC,
    coverage_type TEXT,
    enrollment_date DATE,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_insurance_id UUID;
BEGIN
  INSERT INTO inventory_analytics.stockout_insurance (
    tenant_id,
    inventory_item_id,
    avg_inventory_value,
    annual_premium_percent,
    coverage_type,
    status,
    enrollment_date
  ) VALUES (
    p_tenant,
    p_inventory_item_id,
    p_avg_inventory_value,
    2.5,
    'full_item',
    'active',
    CURRENT_DATE
  )
  RETURNING id INTO v_insurance_id;

  RETURN QUERY
  SELECT
    v_insurance_id,
    si.annual_premium,
    si.coverage_type,
    si.enrollment_date,
    si.status
  FROM inventory_analytics.stockout_insurance si
  WHERE id = v_insurance_id;
END;
$function$;

-- File insurance claim
CREATE OR REPLACE FUNCTION inventory_analytics.file_insurance_claim(
  p_tenant UUID,
  p_insurance_id UUID,
  p_lost_sales NUMERIC,
  p_lost_profit NUMERIC,
  p_description TEXT
)
  RETURNS TABLE(
    claim_id UUID,
    claim_number TEXT,
    estimated_reimbursement NUMERIC,
    status TEXT,
    created_at TIMESTAMP
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_claim_id UUID;
  v_claim_number TEXT;
BEGIN
  v_claim_number := 'CLM-' || gen_random_uuid()::TEXT;

  INSERT INTO inventory_analytics.insurance_claims (
    tenant_id,
    insurance_id,
    incident_date,
    estimated_lost_sales,
    lost_profit,
    evidence_description,
    claim_number,
    status
  ) VALUES (
    p_tenant,
    p_insurance_id,
    NOW(),
    p_lost_sales,
    p_lost_profit,
    p_description,
    v_claim_number,
    'filed'
  )
  RETURNING id INTO v_claim_id;

  RETURN QUERY
  SELECT
    v_claim_id,
    v_claim_number,
    p_lost_profit * 0.5,
    'filed'::TEXT,
    NOW();
END;
$function$;

-- Calculate performance comparison vs. competitors
CREATE OR REPLACE FUNCTION inventory_analytics.calculate_benchmark_comparison(
  p_tenant UUID,
  p_trade_id INT,
  p_region TEXT
)
  RETURNS TABLE(
    comparison_id UUID,
    your_inventory_days INT,
    benchmark_days INT,
    gap_days INT,
    opportunity_loss NUMERIC,
    improvement_recommendation TEXT,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_your_days INT;
  v_benchmark_days INT;
  v_opportunity_loss NUMERIC;
  v_comparison_id UUID;
  v_avg_daily_cost NUMERIC;
BEGIN
  -- Calculate your inventory days
  SELECT COALESCE(AVG(EXTRACT(DAY FROM (CURRENT_DATE - last_sale_date))), 30)::INT
  INTO v_your_days
  FROM inventory_godmode.inventory_items
  WHERE tenant_id = p_tenant AND trade_id = p_trade_id AND status = 'active';

  -- Get benchmark for trade/region
  SELECT COALESCE(avg_inventory_days, 30) INTO v_benchmark_days
  FROM inventory_analytics.inventory_benchmarks
  WHERE trade_id = p_trade_id AND region = p_region
  ORDER BY benchmark_period DESC LIMIT 1;

  -- Calculate daily cost (avg carrying cost)
  SELECT COALESCE(SUM(carrying_cost_monthly) / 30, 1000)::NUMERIC
  INTO v_avg_daily_cost
  FROM inventory_godmode.inventory_valuation
  WHERE tenant_id = p_tenant;

  v_opportunity_loss := (v_your_days - v_benchmark_days) * v_avg_daily_cost * 365;

  INSERT INTO inventory_analytics.inventory_performance_comparison (
    tenant_id,
    trade_id,
    region,
    your_inventory_days,
    benchmark_avg_days,
    opportunity_cost_per_day,
    calculated_at
  ) VALUES (
    p_tenant,
    p_trade_id,
    p_region,
    v_your_days,
    v_benchmark_days,
    v_avg_daily_cost,
    NOW()
  )
  RETURNING id INTO v_comparison_id;

  RETURN QUERY
  SELECT
    v_comparison_id,
    v_your_days,
    v_benchmark_days,
    v_your_days - v_benchmark_days,
    v_opportunity_loss,
    CASE
      WHEN v_your_days - v_benchmark_days > 20 THEN 'URGENT: Implement AI reorder system'
      WHEN v_your_days - v_benchmark_days > 10 THEN 'High priority: Review stock levels'
      ELSE 'Monitor performance'
    END,
    'calculated'::TEXT;
END;
$function$;

-- Detect demand trend signals and suggest arbitrage
CREATE OR REPLACE FUNCTION inventory_analytics.detect_demand_trends(
  p_source_tenant UUID,
  p_trade_id INT
)
  RETURNS TABLE(
    trend_id UUID,
    signal_type TEXT,
    sku TEXT,
    signal_strength NUMERIC,
    target_regions TEXT[],
    predicted_demand INT,
    days_to_effect INT,
    potential_profit NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_trend_id UUID;
BEGIN
  -- Detect surge in demand signals (social, sales, trend)
  INSERT INTO inventory_analytics.demand_arbitrage (
    source_tenant_id,
    source_region,
    source_signal_sku,
    signal_type,
    signal_strength,
    time_to_effect_days,
    predicted_demand,
    target_regions,
    status
  )
  SELECT
    p_source_tenant,
    'primary',
    ii.sku,
    'trend',
    0.8,
    7,
    COUNT(ds.id)::INT,
    ARRAY['secondary_1', 'secondary_2'],
    'detected'
  FROM inventory_godmode.inventory_items ii
  LEFT JOIN inventory_godmode.demand_signals ds ON ii.id = ds.inventory_item_id
  WHERE ii.tenant_id = p_source_tenant
    AND ii.trade_id = p_trade_id
    AND ds.signal_date >= CURRENT_DATE - INTERVAL '7 days'
    AND ds.signal_type IN ('sales', 'social', 'trend')
  GROUP BY ii.sku
  HAVING COUNT(ds.id) > 5
  RETURNING id INTO v_trend_id;

  RETURN QUERY
  SELECT
    v_trend_id,
    'trend'::TEXT,
    da.source_signal_sku,
    da.signal_strength,
    da.target_regions,
    da.predicted_demand,
    da.time_to_effect_days,
    (da.predicted_demand * 50)::NUMERIC  -- Rough profit estimate
  FROM inventory_analytics.demand_arbitrage da
  WHERE id = v_trend_id;
END;
$function$;

-- Get insurance pool health
CREATE OR REPLACE FUNCTION inventory_analytics.get_insurance_pool_health(p_tenant UUID)
  RETURNS TABLE(
    total_premium_annual NUMERIC,
    total_coverage_limit NUMERIC,
    active_policies INT,
    claims_filed INT,
    claims_paid NUMERIC,
    pool_solvency_ratio NUMERIC,
    recommendation TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_total_premium NUMERIC;
  v_total_coverage NUMERIC;
  v_claims_paid NUMERIC;
BEGIN
  SELECT
    COALESCE(SUM(annual_premium), 0),
    COALESCE(SUM(COALESCE(coverage_limit, avg_inventory_value)), 0)
  INTO v_total_premium, v_total_coverage
  FROM inventory_analytics.stockout_insurance
  WHERE tenant_id = p_tenant AND status = 'active';

  SELECT COALESCE(SUM(reimbursement_amount), 0)
  INTO v_claims_paid
  FROM inventory_analytics.insurance_claims
  WHERE tenant_id = p_tenant AND status IN ('approved', 'paid');

  RETURN QUERY
  SELECT
    v_total_premium,
    v_total_coverage,
    (SELECT COUNT(*) FROM inventory_analytics.stockout_insurance WHERE tenant_id = p_tenant AND status = 'active')::INT,
    (SELECT COUNT(*) FROM inventory_analytics.insurance_claims WHERE tenant_id = p_tenant)::INT,
    v_claims_paid,
    CASE
      WHEN v_total_premium > 0 THEN (v_total_premium - v_claims_paid) / v_total_premium
      ELSE 1.0
    END,
    CASE
      WHEN v_total_premium <= v_claims_paid THEN 'Review coverage levels'
      WHEN (v_total_premium - v_claims_paid) / v_total_premium < 0.2 THEN 'Monitor claims trend'
      ELSE 'Healthy pool'
    END;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION inventory_analytics.enroll_insurance(UUID, UUID, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_analytics.file_insurance_claim(UUID, UUID, NUMERIC, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_analytics.calculate_benchmark_comparison(UUID, INT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_analytics.detect_demand_trends(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_analytics.get_insurance_pool_health(UUID) TO authenticated;
