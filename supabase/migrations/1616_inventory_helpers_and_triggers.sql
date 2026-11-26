-- Migration 1616: Helper Functions & Automated Triggers
-- Applied: 2026-11-26

-- Auto-detect stockouts and trigger replacement search
CREATE OR REPLACE FUNCTION inventory_godmode.detect_and_alert_stockout()
  RETURNS TABLE(
    item_id UUID,
    sku TEXT,
    alert_type TEXT,
    action_required TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    ii.id,
    ii.sku,
    'STOCKOUT_RISK'::TEXT,
    'Find replacement suppliers'::TEXT
  FROM inventory_godmode.inventory_items ii
  WHERE ii.quantity_available <= ii.reorder_point
    AND ii.status = 'active';
END;
$function$;

-- Batch update inventory valuations (runs nightly)
CREATE OR REPLACE FUNCTION inventory_godmode.batch_update_valuations(p_tenant UUID)
  RETURNS TABLE(
    items_updated INT,
    high_risk_count INT,
    total_value NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_count INT := 0;
  v_high_risk INT := 0;
  v_total NUMERIC := 0;
  v_item_id UUID;
BEGIN
  FOR v_item_id IN
    SELECT id FROM inventory_godmode.inventory_items WHERE tenant_id = p_tenant AND status = 'active'
  LOOP
    PERFORM inventory_godmode.calculate_inventory_valuation(p_tenant, v_item_id);
    v_count := v_count + 1;
  END LOOP;

  SELECT COUNT(*), COALESCE(SUM(total_value), 0)
  INTO v_high_risk, v_total
  FROM inventory_godmode.inventory_valuation
  WHERE tenant_id = p_tenant AND demand_risk_score > 0.7;

  RETURN QUERY SELECT v_count, v_high_risk, v_total;
END;
$function$;

-- Calculate daily revenue impact of stockouts
CREATE OR REPLACE FUNCTION inventory_godmode.calculate_stockout_impact(
  p_tenant UUID,
  p_days INT DEFAULT 1
)
  RETURNS TABLE(
    estimated_lost_sales NUMERIC,
    estimated_lost_profit NUMERIC,
    affected_items INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_avg_daily_sales NUMERIC;
  v_margin_percent NUMERIC := 0.35;
BEGIN
  SELECT COALESCE(SUM(ds.value), 0) INTO v_avg_daily_sales
  FROM inventory_godmode.demand_signals ds
  JOIN inventory_godmode.inventory_items ii ON ds.inventory_item_id = ii.id
  WHERE ii.tenant_id = p_tenant
    AND ds.signal_date >= CURRENT_DATE - (p_days::TEXT || ' days')::INTERVAL
    AND ds.signal_type = 'sales'
    AND ii.quantity_available <= ii.reorder_point;

  RETURN QUERY
  SELECT
    v_avg_daily_sales * p_days,
    v_avg_daily_sales * p_days * v_margin_percent,
    (SELECT COUNT(*) FROM inventory_godmode.inventory_items WHERE tenant_id = p_tenant AND quantity_available <= reorder_point)::INT;
END;
$function$;

-- Generate monthly insurance pool report
CREATE OR REPLACE FUNCTION inventory_analytics.generate_pool_report(p_period DATE)
  RETURNS TABLE(
    report_date DATE,
    total_premiums_collected NUMERIC,
    total_claims_filed NUMERIC,
    total_claims_paid NUMERIC,
    pool_efficiency_ratio NUMERIC,
    recommended_action TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_premiums NUMERIC;
  v_claims_filed NUMERIC;
  v_claims_paid NUMERIC;
  v_efficiency NUMERIC;
BEGIN
  SELECT
    COALESCE(SUM(annual_premium / 12), 0),
    COALESCE(COUNT(*), 0),
    COALESCE(SUM(reimbursement_amount), 0)
  INTO v_premiums, v_claims_filed, v_claims_paid
  FROM inventory_analytics.stockout_insurance si
  LEFT JOIN inventory_analytics.insurance_claims ic ON si.id = ic.insurance_id
  WHERE DATE_TRUNC('month', si.enrollment_date) = DATE_TRUNC('month', p_period);

  v_efficiency := CASE
    WHEN v_premiums > 0 THEN (v_premiums - v_claims_paid) / v_premiums
    ELSE 1.0
  END;

  RETURN QUERY
  SELECT
    p_period,
    v_premiums,
    v_claims_filed,
    v_claims_paid,
    v_efficiency,
    CASE
      WHEN v_efficiency < 0.2 THEN 'CRITICAL: Rebalance pool'
      WHEN v_efficiency < 0.5 THEN 'WARNING: Review claim patterns'
      ELSE 'HEALTHY: Continue monitoring'
    END;
END;
$function$;

-- Auto-match network transfers based on distance and price
CREATE OR REPLACE FUNCTION supplier_network.auto_match_network_transfers()
  RETURNS TABLE(
    matches_created INT,
    total_commission NUMERIC,
    total_transferred_value NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_count INT := 0;
  v_commission NUMERIC := 0;
  v_value NUMERIC := 0;
BEGIN
  -- Find proposed transfers and match with available inventory from other network members
  WITH source_transfers AS (
    SELECT DISTINCT
      nim.source_tenant_id,
      nim.target_tenant_id,
      nim.sku,
      nim.quantity,
      nim.source_price
    FROM supplier_network.network_inventory_mesh nim
    WHERE nim.status = 'proposed'
  )
  INSERT INTO supplier_network.network_transactions (
    source_tenant_id,
    target_tenant_id,
    sku,
    quantity,
    unit_price,
    total_amount,
    getly_commission,
    status
  )
  SELECT
    st.source_tenant_id,
    st.target_tenant_id,
    st.sku,
    st.quantity,
    st.source_price,
    st.quantity * st.source_price,
    (st.quantity * st.source_price * 0.01),
    'confirmed'::TEXT
  FROM source_transfers st
  WHERE EXISTS (
    SELECT 1 FROM inventory_godmode.inventory_items ii
    WHERE ii.tenant_id = st.target_tenant_id
      AND ii.sku = st.sku
      AND ii.status = 'active'
      AND ii.quantity_available >= st.quantity
  )
  RETURNING source_tenant_id INTO v_count;

  v_count := COALESCE(v_count, 0);

  RETURN QUERY SELECT v_count, v_commission, v_value;
END;
$function$;

-- Grant execution rights on new functions
GRANT EXECUTE ON FUNCTION inventory_godmode.detect_and_alert_stockout() TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_godmode.batch_update_valuations(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_godmode.calculate_stockout_impact(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_analytics.generate_pool_report(DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION supplier_network.auto_match_network_transfers() TO authenticated;
