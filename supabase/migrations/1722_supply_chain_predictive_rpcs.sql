-- Phase 4: Supply Chain Predictive Intelligence RPCs
-- 11 RPCs for risk detection, health scoring, and forecasting

-- 1. Scan for supplier bankruptcy risk
CREATE OR REPLACE FUNCTION supply_chain.scan_supplier_bankruptcy_risk(
  p_network_id uuid,
  p_node_id uuid DEFAULT NULL
)
RETURNS TABLE (
  node_id uuid,
  supplier_name text,
  bankruptcy_risk_score numeric,
  risk_level text,
  key_indicators jsonb,
  recommended_action text,
  signal_id uuid
) AS $$
DECLARE
  v_node supply_chain.nodes;
  v_latest_metrics supply_chain.supplier_health_metrics;
  v_risk_score numeric;
  v_signal_id uuid;
  v_supplier_name text;
BEGIN
  FOR v_node IN
    SELECT n.* FROM supply_chain.nodes n
    WHERE n.network_id = p_network_id
      AND (p_node_id IS NULL OR n.id = p_node_id)
      AND n.status = 'active'
  LOOP
    -- Get latest health metrics
    SELECT * INTO v_latest_metrics
    FROM supply_chain.supplier_health_metrics
    WHERE node_id = v_node.id
    ORDER BY metric_date DESC
    LIMIT 1;

    -- Get supplier name
    SELECT name INTO v_supplier_name
    FROM crm.companies
    WHERE id = v_node.supplier_id;

    -- Calculate bankruptcy risk
    IF v_latest_metrics IS NOT NULL THEN
      v_risk_score := (
        COALESCE(v_latest_metrics.bankruptcy_risk_score, 0) * 0.4 +
        (100 - COALESCE(v_latest_metrics.financial_health_score, 50)) * 0.3 +
        (100 - COALESCE(v_latest_metrics.operational_health_score, 50)) * 0.2 +
        (COALESCE(v_latest_metrics.score_change_30d, 0) * -1) * 0.1
      );
    ELSE
      v_risk_score := 50;
    END IF;

    -- Create risk signal if high risk
    IF v_risk_score >= 60 THEN
      INSERT INTO supply_chain.risk_signals (
        network_id, node_id, risk_type, severity, estimated_impact_value,
        confidence_score, source_data, tenant_id
      ) VALUES (
        p_network_id, v_node.id, 'supplier_bankruptcy',
        CASE WHEN v_risk_score >= 80 THEN 'critical'
             WHEN v_risk_score >= 70 THEN 'high'
             ELSE 'medium' END,
        NULL,
        (v_risk_score / 100.0),
        jsonb_build_object(
          'financial_health', COALESCE(v_latest_metrics.financial_health_score, 0),
          'debt_to_equity', COALESCE(v_latest_metrics.debt_to_equity_ratio, 0),
          'trend', COALESCE(v_latest_metrics.health_trend, 'unknown')
        ),
        (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
      )
      RETURNING id INTO v_signal_id;
    END IF;

    RETURN QUERY
    SELECT
      v_node.id,
      v_supplier_name,
      v_risk_score,
      CASE WHEN v_risk_score >= 80 THEN 'critical'
           WHEN v_risk_score >= 70 THEN 'high'
           WHEN v_risk_score >= 50 THEN 'medium'
           ELSE 'low' END,
      jsonb_build_object(
        'financial_health', COALESCE(v_latest_metrics.financial_health_score, 0),
        'operational_health', COALESCE(v_latest_metrics.operational_health_score, 0),
        'debt_to_equity', COALESCE(v_latest_metrics.debt_to_equity_ratio, 0),
        'trend', COALESCE(v_latest_metrics.health_trend, 'unknown')
      ),
      CASE WHEN v_risk_score >= 80 THEN 'Diversify suppliers immediately'
           WHEN v_risk_score >= 70 THEN 'Increase monitoring frequency'
           WHEN v_risk_score >= 60 THEN 'Develop contingency plans'
           ELSE 'No immediate action required' END,
      v_signal_id;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 2. Detect price spikes
CREATE OR REPLACE FUNCTION supply_chain.detect_price_spikes(
  p_network_id uuid,
  p_spike_threshold_percent numeric DEFAULT 15
)
RETURNS TABLE (
  product_category text,
  current_price numeric,
  avg_price_30d numeric,
  spike_percent numeric,
  spike_severity text,
  affected_node_count integer,
  signal_id uuid
) AS $$
DECLARE
  v_forecast record;
  v_spike_percent numeric;
  v_signal_id uuid;
BEGIN
  FOR v_forecast IN
    SELECT
      product_category,
      current_price,
      AVG(current_price) OVER (
        PARTITION BY product_category
        ORDER BY forecast_date DESC
        ROWS BETWEEN 29 PRECEDING AND CURRENT ROW
      ) as avg_30d,
      (SELECT COUNT(*) FROM supply_chain.nodes
       WHERE network_id = p_network_id
       AND status = 'active') as node_count
    FROM supply_chain.market_price_forecasts
    WHERE network_id = p_network_id
      AND forecast_date >= CURRENT_DATE - INTERVAL '30 days'
    ORDER BY forecast_date DESC
  LOOP
    v_spike_percent := ((v_forecast.current_price - v_forecast.avg_30d) / v_forecast.avg_30d) * 100;

    IF ABS(v_spike_percent) >= p_spike_threshold_percent THEN
      INSERT INTO supply_chain.risk_signals (
        network_id, risk_type, severity, estimated_impact_value,
        confidence_score, source_data, tenant_id
      ) VALUES (
        p_network_id, 'price_spike',
        CASE WHEN ABS(v_spike_percent) >= 30 THEN 'critical'
             WHEN ABS(v_spike_percent) >= 20 THEN 'high'
             ELSE 'medium' END,
        NULL,
        0.75,
        jsonb_build_object(
          'spike_percent', v_spike_percent,
          'current_price', v_forecast.current_price,
          'avg_30d_price', v_forecast.avg_30d
        ),
        (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
      )
      RETURNING id INTO v_signal_id;

      RETURN QUERY
      SELECT
        v_forecast.product_category,
        v_forecast.current_price,
        v_forecast.avg_30d,
        v_spike_percent,
        CASE WHEN ABS(v_spike_percent) >= 30 THEN 'critical'
             WHEN ABS(v_spike_percent) >= 20 THEN 'high'
             ELSE 'medium' END,
        v_forecast.node_count,
        v_signal_id;
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. Analyze tariff changes
CREATE OR REPLACE FUNCTION supply_chain.analyze_tariff_changes(
  p_network_id uuid
)
RETURNS TABLE (
  country_code text,
  affected_industries text[],
  tariff_change_description text,
  impact_severity text,
  expected_cost_increase_percent numeric,
  signal_id uuid
) AS $$
DECLARE
  v_risk record;
  v_signal_id uuid;
BEGIN
  FOR v_risk IN
    SELECT
      country_code,
      affected_industries,
      risk_description,
      expected_impact,
      tariff_changes
    FROM supply_chain.geopolitical_risk_index
    WHERE country_code IN (
      SELECT DISTINCT n.country_code
      FROM supply_chain.nodes n
      WHERE n.network_id = p_network_id AND n.status = 'active'
    )
      AND risk_category = 'trade'
      AND valid_until >= CURRENT_DATE
  LOOP
    INSERT INTO supply_chain.risk_signals (
      network_id, risk_type, severity, source_data, tenant_id
    ) VALUES (
      p_network_id, 'tariff_change',
      CASE v_risk.expected_impact
        WHEN 'critical' THEN 'critical'
        WHEN 'high' THEN 'high'
        WHEN 'medium' THEN 'medium'
        ELSE 'low' END,
      v_risk.tariff_changes,
      (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
    )
    RETURNING id INTO v_signal_id;

    RETURN QUERY
    SELECT
      v_risk.country_code,
      v_risk.affected_industries,
      v_risk.risk_description,
      v_risk.expected_impact,
      (v_risk.tariff_changes->>'estimated_increase_percent')::numeric,
      v_signal_id;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. Monitor port congestion
CREATE OR REPLACE FUNCTION supply_chain.monitor_port_congestion(
  p_network_id uuid,
  p_days_ahead integer DEFAULT 60
)
RETURNS TABLE (
  port_code text,
  port_name text,
  congestion_level text,
  expected_wait_days numeric,
  affected_shipments integer,
  impact_severity text,
  signal_id uuid
) AS $$
DECLARE
  v_port record;
  v_signal_id uuid;
BEGIN
  FOR v_port IN
    SELECT
      port_code,
      port_name,
      congestion_level,
      expected_wait_days,
      (SELECT COUNT(*) FROM supply_chain.nodes
       WHERE network_id = p_network_id
       AND status = 'active') as affected_count
    FROM supply_chain.port_congestion_index
    WHERE congestion_date >= CURRENT_DATE - INTERVAL '7 days'
      AND congestion_date <= CURRENT_DATE + (p_days_ahead || ' days')::INTERVAL
      AND congestion_level IN ('high', 'severe')
    ORDER BY congestion_date DESC
  LOOP
    INSERT INTO supply_chain.risk_signals (
      network_id, risk_type, severity, estimated_impact_value,
      confidence_score, source_data, tenant_id
    ) VALUES (
      p_network_id, 'port_congestion',
      CASE v_port.congestion_level
        WHEN 'severe' THEN 'critical'
        WHEN 'high' THEN 'high'
        ELSE 'medium' END,
      COALESCE(v_port.expected_wait_days * 1000, 0),
      0.8,
      jsonb_build_object(
        'port_code', v_port.port_code,
        'congestion_level', v_port.congestion_level,
        'expected_wait_days', v_port.expected_wait_days
      ),
      (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
    )
    RETURNING id INTO v_signal_id;

    RETURN QUERY
    SELECT
      v_port.port_code,
      v_port.port_name,
      v_port.congestion_level,
      v_port.expected_wait_days,
      v_port.affected_count,
      CASE WHEN v_port.expected_wait_days > 15 THEN 'critical'
           WHEN v_port.expected_wait_days > 7 THEN 'high'
           ELSE 'medium' END,
      v_signal_id;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. Assess currency volatility
CREATE OR REPLACE FUNCTION supply_chain.assess_currency_volatility(
  p_network_id uuid
)
RETURNS TABLE (
  currency_pair text,
  current_rate numeric,
  volatility_30d numeric,
  risk_level text,
  affected_nodes integer,
  signal_id uuid
) AS $$
DECLARE
  v_pair record;
  v_signal_id uuid;
BEGIN
  FOR v_pair IN
    SELECT
      currency_pair,
      current_rate,
      volatility_30d,
      (SELECT COUNT(*) FROM supply_chain.nodes
       WHERE network_id = p_network_id
       AND status = 'active') as node_count
    FROM supply_chain.currency_volatility_index
    WHERE record_date >= CURRENT_DATE - INTERVAL '30 days'
      AND volatility_30d > 0.05
    ORDER BY record_date DESC
  LOOP
    IF v_pair.volatility_30d > 0.1 THEN
      INSERT INTO supply_chain.risk_signals (
        network_id, risk_type, severity, confidence_score, source_data, tenant_id
      ) VALUES (
        p_network_id, 'currency_volatility',
        CASE WHEN v_pair.volatility_30d > 0.15 THEN 'high'
             ELSE 'medium' END,
        0.7,
        jsonb_build_object(
          'currency_pair', v_pair.currency_pair,
          'volatility_30d', v_pair.volatility_30d,
          'current_rate', v_pair.current_rate
        ),
        (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
      )
      RETURNING id INTO v_signal_id;

      RETURN QUERY
      SELECT
        v_pair.currency_pair,
        v_pair.current_rate,
        v_pair.volatility_30d,
        CASE WHEN v_pair.volatility_30d > 0.15 THEN 'high'
             ELSE 'medium' END,
        v_pair.node_count,
        v_signal_id;
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 6. Evaluate geopolitical risk
CREATE OR REPLACE FUNCTION supply_chain.evaluate_geopolitical_risk(
  p_network_id uuid
)
RETURNS TABLE (
  country_code text,
  country_name text,
  risk_score numeric,
  risk_category text,
  affected_industries text[],
  mitigation_steps text,
  signal_id uuid
) AS $$
DECLARE
  v_risk record;
  v_signal_id uuid;
BEGIN
  FOR v_risk IN
    SELECT
      country_code,
      country_name,
      current_risk_score,
      risk_category,
      affected_industries,
      risk_description
    FROM supply_chain.geopolitical_risk_index
    WHERE country_code IN (
      SELECT DISTINCT n.country_code
      FROM supply_chain.nodes n
      WHERE n.network_id = p_network_id AND n.status = 'active'
    )
      AND valid_until >= CURRENT_DATE
      AND current_risk_score > 50
  LOOP
    INSERT INTO supply_chain.risk_signals (
      network_id, risk_type, severity, confidence_score, source_data, tenant_id
    ) VALUES (
      p_network_id, 'geopolitical_risk',
      CASE WHEN v_risk.current_risk_score >= 80 THEN 'critical'
           WHEN v_risk.current_risk_score >= 65 THEN 'high'
           ELSE 'medium' END,
      0.75,
      jsonb_build_object(
        'country', v_risk.country_name,
        'risk_category', v_risk.risk_category,
        'risk_score', v_risk.current_risk_score
      ),
      (SELECT tenant_id FROM supply_chain.networks WHERE id = p_network_id)
    )
    RETURNING id INTO v_signal_id;

    RETURN QUERY
    SELECT
      v_risk.country_code,
      v_risk.country_name,
      v_risk.current_risk_score,
      v_risk.risk_category,
      v_risk.affected_industries,
      'Monitor situation. Consider alternative suppliers in lower-risk regions.',
      v_signal_id;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 7. Calculate supplier health score
CREATE OR REPLACE FUNCTION supply_chain.calculate_supplier_health_score(
  p_node_id uuid
)
RETURNS numeric AS $$
DECLARE
  v_latest_metrics supply_chain.supplier_health_metrics;
  v_health_score numeric;
BEGIN
  SELECT * INTO v_latest_metrics
  FROM supply_chain.supplier_health_metrics
  WHERE node_id = p_node_id
  ORDER BY metric_date DESC
  LIMIT 1;

  IF v_latest_metrics IS NULL THEN
    RETURN 50;
  END IF;

  v_health_score := (
    COALESCE(v_latest_metrics.financial_health_score, 50) * 0.3 +
    COALESCE(v_latest_metrics.operational_health_score, 50) * 0.3 +
    COALESCE(v_latest_metrics.regulatory_compliance_score, 50) * 0.2 +
    COALESCE(v_latest_metrics.environmental_score, 50) * 0.1 +
    (100 - COALESCE(v_latest_metrics.bankruptcy_risk_score, 50)) * 0.1
  );

  RETURN ROUND(v_health_score, 2);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 8. Forecast market prices
CREATE OR REPLACE FUNCTION supply_chain.forecast_market_prices(
  p_network_id uuid,
  p_product_category text
)
RETURNS TABLE (
  current_price numeric,
  forecast_30d numeric,
  forecast_60d numeric,
  forecast_90d numeric,
  confidence_score numeric,
  risk_factors text[]
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    f.current_price,
    f.forecast_30d_price,
    f.forecast_60d_price,
    f.forecast_90d_price,
    f.confidence_score,
    ARRAY[
      CASE WHEN (f.external_factors->>'tariff_impact')::numeric > 0 THEN 'Tariff increases' ELSE NULL END,
      CASE WHEN f.demand_indicator = 'rising' THEN 'Rising demand' ELSE NULL END,
      CASE WHEN f.supply_indicator = 'falling' THEN 'Falling supply' ELSE NULL END,
      CASE WHEN f.volatility_30d > 10 THEN 'High volatility' ELSE NULL END
    ] FILTER (WHERE 1=1)
  FROM supply_chain.market_price_forecasts f
  WHERE f.network_id = p_network_id
    AND f.product_category = p_product_category
    AND f.forecast_date = CURRENT_DATE
  LIMIT 1;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 9. Generate 30-day warnings
CREATE OR REPLACE FUNCTION supply_chain.generate_30day_warnings(
  p_network_id uuid
)
RETURNS TABLE (
  alert_id uuid,
  alert_type text,
  severity text,
  affected_nodes text[],
  recommendation text,
  created_at timestamptz
) AS $$
DECLARE
  v_new_alert_id uuid;
BEGIN
  INSERT INTO supply_chain.alert_history (
    network_id, alert_type, time_horizon, severity, alert_message, tenant_id
  )
  SELECT
    p_network_id,
    risk_type,
    '30d',
    severity,
    'Early warning: ' || risk_type || ' detected with ' || severity || ' severity',
    tenant_id
  FROM supply_chain.risk_signals
  WHERE network_id = p_network_id
    AND status = 'active'
    AND detected_at >= CURRENT_DATE - INTERVAL '30 days'
    AND (impact_start_date IS NULL OR impact_start_date <= CURRENT_DATE + INTERVAL '30 days')
  RETURNING id INTO v_new_alert_id;

  RETURN QUERY
  SELECT
    ah.id,
    ah.alert_type,
    ah.severity,
    ah.affected_nodes,
    ah.recommendation,
    ah.created_at
  FROM supply_chain.alert_history ah
  WHERE ah.id = v_new_alert_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 10. Generate 60-day warnings
CREATE OR REPLACE FUNCTION supply_chain.generate_60day_warnings(
  p_network_id uuid
)
RETURNS TABLE (
  alert_id uuid,
  alert_type text,
  severity text,
  affected_nodes text[],
  recommendation text,
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ah.id,
    ah.alert_type,
    ah.severity,
    ah.affected_nodes,
    ah.recommendation,
    ah.created_at
  FROM supply_chain.alert_history ah
  WHERE ah.network_id = p_network_id
    AND ah.time_horizon = '60d'
    AND ah.created_at >= CURRENT_DATE - INTERVAL '60 days';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 11. Generate 90-day warnings
CREATE OR REPLACE FUNCTION supply_chain.generate_90day_warnings(
  p_network_id uuid
)
RETURNS TABLE (
  alert_id uuid,
  alert_type text,
  severity text,
  affected_nodes text[],
  recommendation text,
  created_at timestamptz
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ah.id,
    ah.alert_type,
    ah.severity,
    ah.affected_nodes,
    ah.recommendation,
    ah.created_at
  FROM supply_chain.alert_history ah
  WHERE ah.network_id = p_network_id
    AND ah.time_horizon = '90d'
    AND ah.created_at >= CURRENT_DATE - INTERVAL '90 days';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant access to RPCs
GRANT EXECUTE ON FUNCTION supply_chain.scan_supplier_bankruptcy_risk TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.detect_price_spikes TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.analyze_tariff_changes TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.monitor_port_congestion TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.assess_currency_volatility TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.evaluate_geopolitical_risk TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_supplier_health_score TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.forecast_market_prices TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_30day_warnings TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_60day_warnings TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.generate_90day_warnings TO authenticated;
