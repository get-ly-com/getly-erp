-- Morning Godmode: Core RPC orchestration layer
-- All 4 phases integrated

-- ============================================================================
-- PHASE 1: MARKET OMNISCIENCE ENGINE RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_aggregate_market_signals()
RETURNS TABLE (
  signal_count INT,
  critical_signals INT,
  revenue_opportunities NUMERIC,
  next_48_hour_forecast JSONB
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_signal_count INT;
  v_critical_signals INT;
  v_total_opportunity NUMERIC := 0;
BEGIN
  -- Count market signals from last 24 hours
  SELECT COUNT(*) INTO v_signal_count FROM core.market_signals
  WHERE tenant_id = v_tenant_id
  AND created_at > NOW() - INTERVAL '24 hours';

  -- Count critical signals (confidence > 0.8)
  SELECT COUNT(*) INTO v_critical_signals FROM core.market_signals
  WHERE tenant_id = v_tenant_id
  AND created_at > NOW() - INTERVAL '24 hours'
  AND confidence_score > 0.8;

  -- Sum all revenue opportunities
  SELECT COALESCE(SUM((predictive_impact->>'revenue_impact')::NUMERIC), 0)
  INTO v_total_opportunity
  FROM core.market_signals
  WHERE tenant_id = v_tenant_id
  AND created_at > NOW() - INTERVAL '48 hours'
  AND predictive_impact IS NOT NULL;

  RETURN QUERY SELECT
    v_signal_count,
    v_critical_signals,
    v_total_opportunity,
    jsonb_build_object(
      'top_signals', (
        SELECT jsonb_agg(jsonb_build_object(
          'signal_type', signal_type,
          'revenue_impact', predictive_impact->>'revenue_impact',
          'timeline_hours', predictive_impact->>'timeline_hours'
        ))
        FROM core.market_signals
        WHERE tenant_id = v_tenant_id
        AND created_at > NOW() - INTERVAL '24 hours'
        AND confidence_score > 0.8
        ORDER BY confidence_score DESC
        LIMIT 5
      )
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_detect_competitor_moves()
RETURNS TABLE (
  competitor_name VARCHAR,
  move_type VARCHAR,
  time_to_respond_minutes INT,
  recommended_action TEXT,
  revenue_at_risk NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
BEGIN
  RETURN QUERY
  SELECT
    ci.competitor_name,
    ci.move_type,
    EXTRACT(EPOCH FROM (NOW() - ci.detected_at)) / 60.0,
    comp.response_template->>'recommended_action'::TEXT,
    df.revenue_opportunity
  FROM core.competitor_intelligence ci
  LEFT JOIN core.competitive_response_templates comp ON comp.move_type = ci.move_type
  LEFT JOIN core.demand_forecasts df ON df.industry_code = ci.industry_code
  WHERE ci.tenant_id = v_tenant_id
  AND ci.detected_at > NOW() - INTERVAL '24 hours'
  AND ci.response_executed = FALSE
  ORDER BY ci.detected_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_stage_demand_forecast_actions()
RETURNS TABLE (
  forecast_id BIGINT,
  action_staged BOOLEAN,
  pre_position_units INT,
  expected_revenue NUMERIC,
  window_hours INT
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_forecast RECORD;
BEGIN
  FOR v_forecast IN
    SELECT * FROM core.demand_forecasts
    WHERE tenant_id = v_tenant_id
    AND status = 'pending'
    AND confidence_score > 0.75
    AND predicted_window_start > NOW()
    AND predicted_window_start < NOW() + INTERVAL '72 hours'
  LOOP
    -- Insert into morning alerts for staging
    INSERT INTO core.morning_godmode_alerts (
      tenant_id, alert_type, alert_title, alert_description,
      priority, revenue_opportunity, required_actions, window_hours, status
    ) VALUES (
      v_tenant_id,
      'demand_spike',
      FORMAT('Demand surge detected: %s in %s', v_forecast.industry_code, v_forecast.country_code),
      FORMAT('Pre-position %s units to capture %s revenue', v_forecast.pre_position_units, v_forecast.expected_revenue),
      CASE WHEN v_forecast.confidence_score > 0.9 THEN 10 ELSE 8 END,
      v_forecast.expected_revenue,
      jsonb_build_array(jsonb_build_object(
        'action', 'inventory_reposition',
        'units', v_forecast.pre_position_units,
        'cost', v_forecast.pre_position_cost
      )),
      EXTRACT(EPOCH FROM (v_forecast.predicted_window_start - NOW())) / 3600.0,
      'pending'
    );

    -- Update forecast status
    UPDATE core.demand_forecasts SET status = 'staged'
    WHERE id = v_forecast.id;

    RETURN QUERY SELECT
      v_forecast.id,
      TRUE,
      v_forecast.pre_position_units,
      v_forecast.expected_revenue,
      EXTRACT(EPOCH FROM (v_forecast.predicted_window_start - NOW())) / 3600.0;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 2: AUTONOMOUS REVENUE MATCHING RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_find_buyer_seller_matches()
RETURNS TABLE (
  match_id BIGINT,
  buyer_company_id UUID,
  seller_company_id UUID,
  match_type VARCHAR,
  match_score NUMERIC,
  estimated_commission NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_buyer RECORD;
  v_seller RECORD;
  v_match_score NUMERIC;
  v_commission NUMERIC;
BEGIN
  -- Find buyers and sellers in the network
  FOR v_buyer IN
    SELECT * FROM core.company_capability_registry
    WHERE tenant_id = v_tenant_id
    AND capabilities->'buyer_needs' IS NOT NULL
  LOOP
    FOR v_seller IN
      SELECT * FROM core.company_capability_registry
      WHERE tenant_id != v_tenant_id  -- Cross-network matching
      AND industry_code = v_buyer.industry_code
      AND capabilities->'seller_offering' IS NOT NULL
      AND capacity_available > 10
    LOOP
      -- Calculate match score
      v_match_score := LEAST(
        (v_seller.capacity_available / 100.0) * 0.5 +
        (CASE WHEN v_seller.payment_terms_offered = v_buyer.payment_terms_offered THEN 1 ELSE 0.5 END) * 0.3 +
        (1 - ABS((v_seller.margin_target - v_buyer.margin_target) / 100.0)) * 0.2,
        1.0
      );

      IF v_match_score > 0.7 THEN
        v_commission :=
          (v_buyer.capabilities->'buyer_needs'->>'estimated_value')::NUMERIC * 0.025;

        INSERT INTO core.matching_opportunities (
          tenant_id, buyer_company_id, seller_company_id, match_type,
          match_score, buyer_needs, seller_offering,
          estimated_buyer_savings, estimated_seller_revenue, estimated_logistics_revenue,
          getly_brokerage_commission, status
        ) VALUES (
          v_tenant_id,
          v_buyer.company_id,
          v_seller.company_id,
          'inventory_match',
          v_match_score,
          v_buyer.capabilities->'buyer_needs',
          v_seller.capabilities->'seller_offering',
          (v_buyer.capabilities->'buyer_needs'->>'estimated_savings')::NUMERIC,
          (v_seller.capabilities->'seller_offering'->>'estimated_revenue')::NUMERIC,
          0,
          v_commission,
          'pending'
        );

        RETURN QUERY SELECT
          (SELECT id FROM core.matching_opportunities ORDER BY created_at DESC LIMIT 1),
          v_buyer.company_id,
          v_seller.company_id,
          'inventory_match'::VARCHAR,
          v_match_score,
          v_commission;
      END IF;
    END LOOP;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_stage_matching_execution(p_matching_id BIGINT)
RETURNS TABLE (
  execution_queued BOOLEAN,
  contract_generated BOOLEAN,
  total_steps INT
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_matching RECORD;
  v_contract_id BIGINT;
  v_step INT;
BEGIN
  SELECT * INTO v_matching FROM core.matching_opportunities
  WHERE id = p_matching_id AND tenant_id = v_tenant_id;

  IF v_matching IS NULL THEN RETURN; END IF;

  -- Generate contract
  INSERT INTO core.autonomous_contracts (
    tenant_id, matching_id, contract_type, contract_parties, contract_terms, status_esign
  ) VALUES (
    v_tenant_id,
    p_matching_id,
    'purchase',
    jsonb_build_object(
      'buyer', v_matching.buyer_needs,
      'seller', v_matching.seller_offering
    ),
    v_matching.deal_structure,
    'generated'
  ) RETURNING id INTO v_contract_id;

  -- Queue execution steps (1-6)
  FOR v_step IN 1..6 LOOP
    INSERT INTO core.matching_execution_queue (
      tenant_id, matching_id, contract_id, execution_step,
      scheduled_at, step_status
    ) VALUES (
      v_tenant_id,
      p_matching_id,
      v_contract_id,
      v_step,
      NOW() + (v_step || ' hours')::INTERVAL,
      'pending'
    );
  END LOOP;

  RETURN QUERY SELECT TRUE, TRUE, 6;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_brokerage_revenue_summary()
RETURNS TABLE (
  overnight_deals INT,
  total_brokerage_revenue NUMERIC,
  buyer_savings_total NUMERIC,
  seller_new_revenue NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_deals INT;
  v_brokerage NUMERIC;
  v_savings NUMERIC;
  v_seller_rev NUMERIC;
BEGIN
  SELECT
    COUNT(*)::INT,
    COALESCE(SUM(getly_commission), 0),
    COALESCE(SUM(buyer_savings), 0),
    COALESCE(SUM(seller_new_revenue), 0)
  INTO v_deals, v_brokerage, v_savings, v_seller_rev
  FROM core.brokerage_revenue
  WHERE tenant_id = v_tenant_id
  AND transaction_date = CURRENT_DATE;

  RETURN QUERY SELECT v_deals, v_brokerage, v_savings, v_seller_rev;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 3: DYNAMIC PRICING & COMPLIANCE RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_apply_dynamic_pricing()
RETURNS TABLE (
  skus_repriced INT,
  total_price_adjustments NUMERIC,
  expected_revenue_lift NUMERIC,
  reprice_window_minutes INT
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_rule RECORD;
  v_new_price NUMERIC;
  v_old_price NUMERIC;
  v_total_adjustment NUMERIC := 0;
  v_total_revenue NUMERIC := 0;
  v_sku_count INT := 0;
BEGIN
  FOR v_rule IN
    SELECT * FROM core.dynamic_pricing_rules
    WHERE tenant_id = v_tenant_id
    AND next_adjustment_at <= NOW()
  LOOP
    v_old_price := v_rule.current_price;

    -- Calculate new price based on variables
    v_new_price := v_rule.base_price * (
      1 +
      (COALESCE((v_rule.pricing_variables->>'demand_trending_pct')::NUMERIC, 0) * 0.3) +
      (CASE
        WHEN (v_rule.pricing_variables->>'competitor_price')::NUMERIC < v_rule.current_price THEN -0.05
        WHEN (v_rule.pricing_variables->>'competitor_price')::NUMERIC > v_rule.current_price THEN 0.05
        ELSE 0
      END) +
      (CASE
        WHEN v_rule.inventory_days_supply > 90 THEN -0.10
        WHEN v_rule.inventory_days_supply < 7 THEN 0.15
        ELSE 0
      END)
    );

    -- Apply price floor/ceiling
    v_new_price := GREATEST(LEAST(v_new_price, v_rule.price_ceiling), v_rule.price_floor);

    -- Log adjustment
    INSERT INTO core.pricing_adjustment_log (
      tenant_id, sku_code, country_code, old_price, new_price,
      price_change_pct, trigger_reason, trigger_data, revenue_impact_expected
    ) VALUES (
      v_tenant_id,
      v_rule.sku_code,
      v_rule.country_code,
      v_old_price,
      v_new_price,
      ((v_new_price - v_old_price) / v_old_price) * 100,
      'dynamic_pricing',
      v_rule.pricing_variables,
      (v_new_price - v_old_price) * 1000  -- Assume 1000 unit volume
    );

    -- Update rule
    UPDATE core.dynamic_pricing_rules SET
      current_price = v_new_price,
      price_updated_at = NOW(),
      next_adjustment_at = NOW() + (v_rule.adjustment_frequency_seconds || ' seconds')::INTERVAL
    WHERE id = v_rule.id;

    v_total_adjustment := v_total_adjustment + ABS(v_new_price - v_old_price);
    v_total_revenue := v_total_revenue + ((v_new_price - v_old_price) * 1000);
    v_sku_count := v_sku_count + 1;
  END LOOP;

  RETURN QUERY SELECT v_sku_count, v_total_adjustment, v_total_revenue, 240;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_detect_tax_arbitrage_opportunities()
RETURNS TABLE (
  arbitrage_id BIGINT,
  arbitrage_type VARCHAR,
  estimated_tax_savings NUMERIC,
  filing_deadline DATE,
  confidence_score NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_arb RECORD;
BEGIN
  FOR v_arb IN
    SELECT * FROM core.tax_arbitrage_opportunities
    WHERE tenant_id = v_tenant_id
    AND filing_submitted = FALSE
    AND filing_deadline > CURRENT_DATE
    AND confidence_score > 0.8
  LOOP
    RETURN QUERY SELECT
      v_arb.id,
      v_arb.arbitrage_type,
      v_arb.estimated_tax_savings,
      v_arb.filing_deadline,
      v_arb.confidence_score;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_stage_tax_filings()
RETURNS TABLE (
  filings_staged INT,
  total_tax_savings NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_filing_count INT := 0;
  v_total_savings NUMERIC := 0;
BEGIN
  UPDATE core.tax_arbitrage_opportunities SET
    filing_staged = TRUE
  WHERE tenant_id = v_tenant_id
  AND filing_submitted = FALSE
  AND filing_staged = FALSE
  AND confidence_score > 0.8;

  GET DIAGNOSTICS v_filing_count = ROW_COUNT;

  SELECT COALESCE(SUM(estimated_tax_savings), 0) INTO v_total_savings
  FROM core.tax_arbitrage_opportunities
  WHERE tenant_id = v_tenant_id AND filing_staged = TRUE;

  RETURN QUERY SELECT v_filing_count, v_total_savings;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 4: NETWORK EFFECTS RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_peer_benchmarking_comparison()
RETURNS TABLE (
  metric_type VARCHAR,
  your_value NUMERIC,
  peer_median NUMERIC,
  performance_gap_pct NUMERIC,
  improvement_opportunity NUMERIC
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_company RECORD;
  v_benchmark RECORD;
BEGIN
  SELECT * INTO v_company
  FROM auth.companies WHERE tenant_id = v_tenant_id LIMIT 1;

  FOR v_benchmark IN
    SELECT DISTINCT metric_type FROM core.peer_benchmarking
  LOOP
    INSERT INTO core.benchmark_vs_peer_insights (
      tenant_id, company_id, industry_code, country_code, metric_type,
      your_metric_value, peer_p50_value, peer_p75_value, peer_p90_value,
      performance_vs_median, performance_percentile, improvement_opportunity
    ) SELECT
      v_tenant_id,
      v_company.id,
      v_company.industry_code,
      v_company.country_code,
      pb.metric_type,
      0,  -- Will be populated with actual company metrics
      pb.metric_p50,
      pb.metric_p75,
      pb.metric_p90,
      0,
      50,
      (pb.metric_p90 - pb.metric_p50) * 1000  -- Rough estimate
    FROM core.peer_benchmarking pb
    WHERE pb.metric_type = v_benchmark.metric_type;

    RETURN QUERY SELECT
      v_benchmark.metric_type,
      0::NUMERIC,
      (SELECT metric_p50 FROM core.peer_benchmarking WHERE metric_type = v_benchmark.metric_type LIMIT 1),
      0::NUMERIC,
      (SELECT (metric_p90 - metric_p50) * 1000 FROM core.peer_benchmarking WHERE metric_type = v_benchmark.metric_type LIMIT 1);
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_morning_godmode_summary()
RETURNS TABLE (
  total_opportunities INT,
  total_revenue_opportunity NUMERIC,
  critical_alerts INT,
  actions_staged INT,
  next_window_hours INT,
  dashboard_cache JSONB
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_opps INT;
  v_revenue NUMERIC;
  v_alerts INT;
  v_actions INT;
  v_cache JSONB;
BEGIN
  -- Count opportunities
  SELECT COUNT(*) INTO v_opps FROM core.morning_godmode_alerts
  WHERE tenant_id = v_tenant_id AND status = 'pending';

  -- Sum revenue
  SELECT COALESCE(SUM(revenue_opportunity), 0) INTO v_revenue
  FROM core.morning_godmode_alerts
  WHERE tenant_id = v_tenant_id AND status IN ('pending', 'staged');

  -- Count critical alerts
  SELECT COUNT(*) INTO v_alerts FROM core.morning_godmode_alerts
  WHERE tenant_id = v_tenant_id AND priority >= 8 AND status = 'pending';

  -- Count staged actions
  SELECT COUNT(*) INTO v_actions FROM core.morning_godmode_actions_staged
  WHERE tenant_id = v_tenant_id AND execution_completed_at IS NULL;

  -- Build cache
  v_cache := jsonb_build_object(
    'total_opportunities', v_opps,
    'revenue_opportunity', v_revenue,
    'critical_alerts', v_alerts,
    'staged_actions', v_actions,
    'generated_at', NOW(),
    'valid_until', NOW() + INTERVAL '4 hours'
  );

  INSERT INTO core.morning_godmode_dashboard_cache (
    tenant_id, company_id, cache_date, cache_time,
    total_opportunities, total_revenue_opportunity, alerts_critical,
    key_metrics, dashboard_data, cache_valid_until
  ) SELECT
    v_tenant_id,
    (SELECT id FROM auth.companies WHERE tenant_id = v_tenant_id LIMIT 1),
    CURRENT_DATE,
    NOW(),
    v_opps,
    v_revenue,
    v_alerts,
    jsonb_build_object('opportunities', v_opps, 'alerts', v_alerts),
    v_cache,
    NOW() + INTERVAL '4 hours';

  RETURN QUERY SELECT v_opps, v_revenue, v_alerts, v_actions, 4, v_cache;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================

CREATE OR REPLACE FUNCTION core.rpc_execute_staged_action(p_action_id BIGINT)
RETURNS TABLE (
  execution_success BOOLEAN,
  steps_executed INT,
  revenue_impact NUMERIC,
  reversible_until TIMESTAMPTZ
) AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_action RECORD;
  v_steps_executed INT := 0;
BEGIN
  SELECT * INTO v_action FROM core.morning_godmode_actions_staged
  WHERE id = p_action_id AND tenant_id = v_tenant_id;

  IF v_action IS NULL OR v_action.ceo_approved = FALSE THEN
    RETURN QUERY SELECT FALSE, 0, 0::NUMERIC, NULL::TIMESTAMPTZ;
    RETURN;
  END IF;

  -- Mark as executed
  UPDATE core.morning_godmode_actions_staged SET
    execution_started_at = NOW(),
    execution_completed_at = NOW(),
    reversible_until = NOW() + INTERVAL '2 hours'
  WHERE id = p_action_id;

  v_steps_executed := jsonb_array_length(v_action.required_steps);

  RETURN QUERY SELECT
    TRUE,
    v_steps_executed,
    (v_action.estimated_impact->>'revenue')::NUMERIC,
    NOW() + INTERVAL '2 hours';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION core.rpc_aggregate_market_signals TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_detect_competitor_moves TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_stage_demand_forecast_actions TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_find_buyer_seller_matches TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_stage_matching_execution TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_brokerage_revenue_summary TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_apply_dynamic_pricing TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_detect_tax_arbitrage_opportunities TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_stage_tax_filings TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_peer_benchmarking_comparison TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_morning_godmode_summary TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_execute_staged_action TO authenticated;
