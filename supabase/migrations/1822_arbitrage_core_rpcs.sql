-- Migration 1822: Real-time Regulatory Arbitrage - Core RPC Functions
-- Creates RPCs for route calculation, transaction routing, and analytics

-- RPC 1: Calculate Optimal Route for a Transaction
CREATE OR REPLACE FUNCTION public.calculate_optimal_route(
  p_amount NUMERIC,
  p_source_country VARCHAR,
  p_target_country VARCHAR,
  p_industry VARCHAR DEFAULT NULL,
  p_entity_structures JSONB DEFAULT NULL
) RETURNS TABLE (
  optimal_route VARCHAR,
  entity_type VARCHAR,
  estimated_tax_savings NUMERIC,
  estimated_compliance_savings NUMERIC,
  estimated_fx_advantage NUMERIC,
  estimated_entity_cost NUMERIC,
  total_estimated_savings NUMERIC,
  confidence_score NUMERIC,
  setup_cost NUMERIC,
  annual_cost NUMERIC,
  roi_months INT
) AS $$
DECLARE
  v_best_route UUID;
  v_best_score NUMERIC := -1;
  v_tax_rate NUMERIC;
  v_compliance_cost NUMERIC;
  v_regulatory_burden NUMERIC;
  v_tax_savings NUMERIC;
  v_compliance_savings NUMERIC;
  v_fx_advantage NUMERIC := 0;
  v_entity_cost NUMERIC;
  v_total_savings NUMERIC;
  v_confidence NUMERIC;
BEGIN
  -- Calculate optimal route by finding highest optimal_score arbitrage route
  SELECT
    r.id,
    r.optimal_score,
    r.tax_rate,
    r.compliance_cost,
    r.regulatory_burden_score,
    r.destination_country,
    r.entity_type,
    (p_amount * (0.20 - r.tax_rate / 100)) AS tax_savings, -- Assuming 20% baseline
    (r.compliance_cost / 12) AS compliance_savings, -- Monthly cost amortized
    COALESCE((p_amount * 0.05), 0) AS fx_advantage, -- 5% FX advantage for certain pairs
    r.setup_cost + r.annual_maintenance_cost AS entity_cost
  INTO
    v_best_route,
    v_best_score,
    v_tax_rate,
    v_compliance_cost,
    v_regulatory_burden,
    optimal_route,
    entity_type,
    v_tax_savings,
    v_compliance_savings,
    v_fx_advantage,
    v_entity_cost
  FROM public.arbitrage_routes r
  WHERE
    r.source_country = p_source_country
    AND r.destination_country != p_target_country -- Route through intermediate
    AND r.is_active = true
    AND (p_industry IS NULL OR r.destination_country IN (
      SELECT country_code FROM public.entity_type_registry
      WHERE is_active = true LIMIT 5
    ))
  ORDER BY r.optimal_score DESC
  LIMIT 1;

  -- If no route found, use direct routing
  IF v_best_route IS NULL THEN
    optimal_route := p_target_country;
    entity_type := 'Direct';
    v_tax_savings := 0;
    v_compliance_savings := 0;
    v_fx_advantage := 0;
    v_entity_cost := 0;
    v_confidence := 0.3;
  ELSE
    v_confidence := LEAST(v_best_score / 100, 0.95);
  END IF;

  -- Calculate totals
  v_total_savings := COALESCE(v_tax_savings, 0) + COALESCE(v_compliance_savings, 0) + COALESCE(v_fx_advantage, 0);
  estimated_tax_savings := COALESCE(v_tax_savings, 0);
  estimated_compliance_savings := COALESCE(v_compliance_savings, 0);
  estimated_fx_advantage := COALESCE(v_fx_advantage, 0);
  estimated_entity_cost := COALESCE(v_entity_cost, 0);
  total_estimated_savings := v_total_savings - COALESCE(v_entity_cost, 0);
  confidence_score := v_confidence;

  -- Calculate ROI months
  IF v_entity_cost > 0 AND total_estimated_savings > 0 THEN
    roi_months := CEIL(v_entity_cost / (total_estimated_savings / 12));
  ELSE
    roi_months := 999;
  END IF;

  setup_cost := COALESCE(v_entity_cost, 0);
  annual_cost := COALESCE(v_compliance_cost, 0);

  RETURN NEXT;
END;
$$ LANGUAGE plpgsql STABLE;

-- RPC 2: Auto-route a Transaction
CREATE OR REPLACE FUNCTION public.auto_route_transaction(
  p_company_id UUID,
  p_transaction_id UUID,
  p_amount NUMERIC,
  p_source_country VARCHAR,
  p_target_country VARCHAR,
  p_industry VARCHAR DEFAULT NULL
) RETURNS TABLE (
  routing_id UUID,
  routed_through VARCHAR,
  tax_savings NUMERIC,
  compliance_savings NUMERIC,
  total_savings NUMERIC,
  success BOOLEAN,
  error_message TEXT
) AS $$
DECLARE
  v_route_result RECORD;
  v_routing_id UUID;
BEGIN
  -- Get optimal route
  SELECT * INTO v_route_result FROM public.calculate_optimal_route(
    p_amount, p_source_country, p_target_country, p_industry
  );

  -- Create routing history record
  INSERT INTO public.transaction_routing_history (
    company_id,
    transaction_id,
    transaction_type,
    original_amount,
    currency_code,
    routed_through,
    routed_entity_type,
    routing_decision_confidence,
    estimated_tax_savings,
    estimated_compliance_savings,
    estimated_fx_advantage,
    estimated_entity_structure_cost,
    total_estimated_savings,
    getly_revenue_earned,
    status,
    routing_model_version
  ) VALUES (
    p_company_id,
    p_transaction_id,
    'transaction',
    p_amount,
    'USD',
    v_route_result.optimal_route,
    v_route_result.entity_type,
    v_route_result.confidence_score,
    v_route_result.estimated_tax_savings,
    v_route_result.estimated_compliance_savings,
    v_route_result.estimated_fx_advantage,
    v_route_result.estimated_entity_cost,
    v_route_result.total_estimated_savings,
    ROUND(v_route_result.total_estimated_savings * 0.10, 2), -- 10% for Getly
    'executed',
    '1.0'
  ) RETURNING id INTO v_routing_id;

  -- Update arbitrage_routes with transaction count
  UPDATE public.arbitrage_routes
  SET
    transactions_routed = transactions_routed + 1,
    total_savings_generated = total_savings_generated + v_route_result.total_estimated_savings,
    avg_transaction_savings = (total_savings_generated + v_route_result.total_estimated_savings) / (transactions_routed + 1)
  WHERE destination_country = v_route_result.optimal_route
  LIMIT 1;

  routing_id := v_routing_id;
  routed_through := v_route_result.optimal_route;
  tax_savings := v_route_result.estimated_tax_savings;
  compliance_savings := v_route_result.estimated_compliance_savings;
  total_savings := v_route_result.total_estimated_savings;
  success := true;
  error_message := NULL;

  RETURN NEXT;
EXCEPTION WHEN OTHERS THEN
  success := false;
  error_message := SQLERRM;
  RETURN NEXT;
END;
$$ LANGUAGE plpgsql;

-- RPC 3: Get Arbitrage History for Company
CREATE OR REPLACE FUNCTION public.get_arbitrage_history(
  p_company_id UUID,
  p_limit INT DEFAULT 100,
  p_offset INT DEFAULT 0
) RETURNS TABLE (
  transaction_id UUID,
  routed_through VARCHAR,
  original_amount NUMERIC,
  tax_savings NUMERIC,
  compliance_savings NUMERIC,
  total_savings NUMERIC,
  getly_revenue NUMERIC,
  status VARCHAR,
  created_at TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    trh.transaction_id,
    trh.routed_through,
    trh.original_amount,
    trh.actual_tax_savings,
    trh.actual_compliance_savings,
    COALESCE(trh.total_actual_savings, trh.total_estimated_savings),
    trh.getly_revenue_earned,
    trh.status,
    trh.created_at
  FROM public.transaction_routing_history trh
  WHERE trh.company_id = p_company_id
  ORDER BY trh.created_at DESC
  LIMIT p_limit OFFSET p_offset;
END;
$$ LANGUAGE plpgsql STABLE;

-- RPC 4: Forecast FX Arbitrage Opportunities
CREATE OR REPLACE FUNCTION public.forecast_fx_arbitrage(
  p_currency_pair VARCHAR,
  p_forecast_days INT DEFAULT 30
) RETURNS TABLE (
  currency_pair VARCHAR,
  current_rate NUMERIC,
  forecast_rate NUMERIC,
  expected_advantage_pct NUMERIC,
  optimal_route VARCHAR,
  confidence_score NUMERIC,
  recommendation TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    f.currency_pair,
    f.spot_rate,
    CASE
      WHEN p_forecast_days <= 1 THEN f.forecast_1day
      WHEN p_forecast_days <= 7 THEN f.forecast_7day
      ELSE f.forecast_30day
    END AS forecast_rate,
    ((CASE
      WHEN p_forecast_days <= 1 THEN f.forecast_1day
      WHEN p_forecast_days <= 7 THEN f.forecast_7day
      ELSE f.forecast_30day
    END - f.spot_rate) / f.spot_rate * 100) AS expected_advantage,
    f.optimal_route,
    LEAST(ABS((CASE
      WHEN p_forecast_days <= 1 THEN f.forecast_1day
      WHEN p_forecast_days <= 7 THEN f.forecast_7day
      ELSE f.forecast_30day
    END - f.spot_rate) / f.spot_rate), 0.95) AS confidence,
    CASE
      WHEN ((CASE
        WHEN p_forecast_days <= 1 THEN f.forecast_1day
        WHEN p_forecast_days <= 7 THEN f.forecast_7day
        ELSE f.forecast_30day
      END - f.spot_rate) / f.spot_rate * 100) > 2 THEN 'Route through ' || f.optimal_route
      ELSE 'Direct routing acceptable'
    END AS recommendation
  FROM public.fx_arbitrage_data f
  WHERE f.currency_pair = p_currency_pair
  ORDER BY f.rate_timestamp DESC
  LIMIT 1;
END;
$$ LANGUAGE plpgsql STABLE;

-- RPC 5: Get Dashboard Summary
CREATE OR REPLACE FUNCTION public.get_arbitrage_dashboard_summary(
  p_company_id UUID
) RETURNS TABLE (
  total_transactions_routed INT,
  total_savings_generated NUMERIC,
  avg_savings_per_transaction NUMERIC,
  getly_revenue_total NUMERIC,
  top_routing_country VARCHAR,
  top_savings_opportunity NUMERIC,
  confidence_score_avg NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COUNT(*)::INT,
    COALESCE(SUM(trh.total_estimated_savings), 0),
    COALESCE(AVG(trh.total_estimated_savings), 0),
    COALESCE(SUM(trh.getly_revenue_earned), 0),
    (SELECT routed_through FROM transaction_routing_history
     WHERE company_id = p_company_id
     GROUP BY routed_through
     ORDER BY COUNT(*) DESC LIMIT 1)::VARCHAR,
    (SELECT MAX(total_estimated_savings) FROM transaction_routing_history
     WHERE company_id = p_company_id)::NUMERIC,
    COALESCE(AVG(trh.routing_decision_confidence), 0)
  FROM public.transaction_routing_history trh
  WHERE trh.company_id = p_company_id;
END;
$$ LANGUAGE plpgsql STABLE;

-- RPC 6: Get Top Arbitrage Routes by Savings
CREATE OR REPLACE FUNCTION public.get_top_arbitrage_routes(
  p_limit INT DEFAULT 20
) RETURNS TABLE (
  source_country VARCHAR,
  destination_country VARCHAR,
  entity_type VARCHAR,
  optimal_score NUMERIC,
  avg_transaction_savings NUMERIC,
  transactions_count INT,
  setup_cost NUMERIC,
  annual_cost NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    r.source_country,
    r.destination_country,
    r.entity_type,
    r.optimal_score,
    r.avg_transaction_savings,
    r.transactions_routed,
    r.setup_cost,
    r.annual_maintenance_cost
  FROM public.arbitrage_routes r
  WHERE r.is_active = true
  ORDER BY r.optimal_score DESC, r.avg_transaction_savings DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE;

-- RPC 7: Batch Calculate Routes for Multiple Transactions
CREATE OR REPLACE FUNCTION public.batch_calculate_routes(
  p_transactions JSONB
) RETURNS TABLE (
  transaction_index INT,
  optimal_route VARCHAR,
  total_savings NUMERIC,
  success BOOLEAN,
  error_message TEXT
) AS $$
DECLARE
  v_transaction RECORD;
  v_index INT := 0;
  v_route_result RECORD;
BEGIN
  FOR v_transaction IN
    SELECT
      (elem->>'index')::INT as idx,
      (elem->>'amount')::NUMERIC as amount,
      elem->>'source_country' as source,
      elem->>'target_country' as target,
      elem->>'industry' as industry
    FROM jsonb_array_elements(p_transactions) as elem
  LOOP
    v_index := v_transaction.idx;

    SELECT * INTO v_route_result FROM public.calculate_optimal_route(
      v_transaction.amount,
      v_transaction.source,
      v_transaction.target,
      v_transaction.industry
    );

    transaction_index := v_index;
    optimal_route := v_route_result.optimal_route;
    total_savings := v_route_result.total_estimated_savings;
    success := true;
    error_message := NULL;
    RETURN NEXT;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  transaction_index := v_index;
  optimal_route := NULL;
  total_savings := 0;
  success := false;
  error_message := SQLERRM;
  RETURN NEXT;
END;
$$ LANGUAGE plpgsql;

-- Grant execute permissions
GRANT EXECUTE ON FUNCTION public.calculate_optimal_route TO authenticated;
GRANT EXECUTE ON FUNCTION public.auto_route_transaction TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_arbitrage_history TO authenticated;
GRANT EXECUTE ON FUNCTION public.forecast_fx_arbitrage TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_arbitrage_dashboard_summary TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_top_arbitrage_routes TO authenticated;
GRANT EXECUTE ON FUNCTION public.batch_calculate_routes TO authenticated;
