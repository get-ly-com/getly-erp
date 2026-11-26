-- Migration 1613: Inventory Valuation RPCs - Phase 1
-- Applied: 2026-11-26

-- Calculate real-time inventory value with risk scoring
CREATE OR REPLACE FUNCTION inventory_godmode.calculate_inventory_valuation(
  p_tenant UUID,
  p_inventory_item_id UUID
)
  RETURNS TABLE(
    id UUID,
    total_value NUMERIC,
    carrying_cost_monthly NUMERIC,
    demand_risk_score NUMERIC,
    turnover_efficiency NUMERIC,
    liquidity_score NUMERIC,
    dead_stock_probability NUMERIC,
    recommended_action TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_item inventory_godmode.inventory_items%ROWTYPE;
  v_avg_daily_sales NUMERIC;
  v_demand_signal_score NUMERIC;
  v_age_days INT;
  v_risk_score NUMERIC;
  v_turnover_ratio NUMERIC;
  v_efficiency NUMERIC;
  v_dead_stock_prob NUMERIC;
  v_recommended TEXT;
BEGIN
  SELECT * INTO v_item FROM inventory_godmode.inventory_items
  WHERE id = p_inventory_item_id AND tenant_id = p_tenant;

  IF v_item.id IS NULL THEN
    RAISE EXCEPTION 'Inventory item not found';
  END IF;

  -- Calculate average daily sales from demand signals
  SELECT COALESCE(AVG(value), 0) INTO v_avg_daily_sales
  FROM inventory_godmode.demand_signals
  WHERE inventory_item_id = p_inventory_item_id
    AND signal_date >= CURRENT_DATE - INTERVAL '30 days'
    AND signal_type = 'sales';

  -- Get demand signal score
  SELECT COALESCE(AVG(confidence_score), 0.5) INTO v_demand_signal_score
  FROM inventory_godmode.demand_signals
  WHERE inventory_item_id = p_inventory_item_id
    AND signal_date >= CURRENT_DATE - INTERVAL '7 days';

  -- Calculate age in days
  v_age_days := EXTRACT(DAY FROM (CURRENT_DATE - v_item.last_sale_date))::INT;

  -- Risk scoring (0-1, higher = riskier)
  v_risk_score := CASE
    WHEN v_age_days > 90 THEN 0.9
    WHEN v_age_days > 60 THEN 0.7
    WHEN v_age_days > 30 THEN 0.5
    ELSE (1.0 - v_demand_signal_score) * 0.3
  END;

  -- Turnover efficiency
  v_turnover_ratio := CASE
    WHEN v_item.inventory_turns_target > 0 THEN
      LEAST(v_avg_daily_sales / (v_item.quantity_on_hand::NUMERIC / 30), v_item.inventory_turns_target) / v_item.inventory_turns_target
    ELSE 0.5
  END;

  -- Liquidity score (inverse of risk)
  v_efficiency := 1.0 - v_risk_score;

  -- Dead stock probability
  v_dead_stock_prob := CASE
    WHEN v_risk_score > 0.8 THEN 0.9
    WHEN v_risk_score > 0.6 THEN 0.6
    ELSE v_risk_score
  END;

  -- Recommended action
  v_recommended := CASE
    WHEN v_dead_stock_prob > 0.8 THEN 'URGENT: Liquidate or write off'
    WHEN v_dead_stock_prob > 0.6 THEN 'Consider discount sale'
    WHEN v_avg_daily_sales < 1 AND v_item.quantity_on_hand > v_item.reorder_point * 5 THEN 'Reduce reorder quantity'
    WHEN v_efficiency > 0.8 AND v_avg_daily_sales > 5 THEN 'Increase safety stock'
    ELSE 'Normal management'
  END;

  INSERT INTO inventory_godmode.inventory_valuation (
    tenant_id,
    inventory_item_id,
    total_value,
    carrying_cost_monthly,
    demand_risk_score,
    turnover_efficiency,
    liquidity_score,
    age_days,
    dead_stock_probability,
    recommended_action,
    calculated_at
  ) VALUES (
    p_tenant,
    p_inventory_item_id,
    v_item.quantity_on_hand::NUMERIC * v_item.cost_price,
    v_item.quantity_on_hand::NUMERIC * v_item.cost_price * v_item.holding_cost_percent / 12,
    v_risk_score,
    v_turnover_ratio,
    v_efficiency,
    v_age_days,
    v_dead_stock_prob,
    v_recommended,
    NOW()
  );

  RETURN QUERY
  SELECT
    inventory_godmode.inventory_valuation.id,
    inventory_godmode.inventory_valuation.total_value,
    inventory_godmode.inventory_valuation.carrying_cost_monthly,
    inventory_godmode.inventory_valuation.demand_risk_score,
    inventory_godmode.inventory_valuation.turnover_efficiency,
    inventory_godmode.inventory_valuation.liquidity_score,
    inventory_godmode.inventory_valuation.dead_stock_probability,
    inventory_godmode.inventory_valuation.recommended_action
  FROM inventory_godmode.inventory_valuation
  WHERE tenant_id = p_tenant AND inventory_item_id = p_inventory_item_id
  ORDER BY calculated_at DESC LIMIT 1;
END;
$function$;

-- Get total inventory valuation for tenant
CREATE OR REPLACE FUNCTION inventory_godmode.get_total_inventory_value(p_tenant UUID)
  RETURNS TABLE(
    total_value NUMERIC,
    total_carrying_cost_monthly NUMERIC,
    items_count INT,
    high_risk_items INT,
    dead_stock_items INT,
    avg_risk_score NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(SUM(iv.total_value), 0),
    COALESCE(SUM(iv.carrying_cost_monthly), 0),
    COUNT(DISTINCT ii.id)::INT,
    COUNT(CASE WHEN iv.demand_risk_score > 0.7 THEN 1 END)::INT,
    COUNT(CASE WHEN iv.dead_stock_probability > 0.8 THEN 1 END)::INT,
    COALESCE(AVG(iv.demand_risk_score), 0)
  FROM inventory_godmode.inventory_items ii
  LEFT JOIN (
    SELECT * FROM inventory_godmode.inventory_valuation
    WHERE calculated_at = (
      SELECT MAX(calculated_at) FROM inventory_godmode.inventory_valuation
      WHERE inventory_item_id = ii.id
    )
  ) iv ON ii.id = iv.inventory_item_id
  WHERE ii.tenant_id = p_tenant AND ii.status = 'active';
END;
$function$;

-- Request liquidity (convert inventory to cash)
CREATE OR REPLACE FUNCTION inventory_godmode.request_liquidity(
  p_tenant UUID,
  p_percentage NUMERIC,
  p_partner TEXT DEFAULT 'stripe_capital'
)
  RETURNS TABLE(
    offer_id UUID,
    inventory_value NUMERIC,
    amount_to_receive NUMERIC,
    getly_fee NUMERIC,
    discount_percent NUMERIC,
    expiry_date TIMESTAMP,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_total_value NUMERIC;
  v_discount_percent NUMERIC;
  v_offer_id UUID;
BEGIN
  -- Get total inventory value
  SELECT total_value INTO v_total_value
  FROM inventory_godmode.get_total_inventory_value(p_tenant);

  -- Calculate discount (Getly negotiated rates)
  v_discount_percent := CASE p_partner
    WHEN 'stripe_capital' THEN 0.98  -- 2% discount
    WHEN 'factoring_partner' THEN 0.97  -- 3% discount
    ELSE 0.96  -- 4% default
  END;

  -- Create offer
  INSERT INTO inventory_godmode.liquidity_offers (
    tenant_id,
    offer_type,
    inventory_value,
    percentage_discount,
    amount_to_receive,
    partner,
    expiry_date,
    status
  ) VALUES (
    p_tenant,
    'inventory_financing',
    v_total_value * (p_percentage / 100),
    (1 - v_discount_percent) * 100,
    v_total_value * (p_percentage / 100) * v_discount_percent,
    p_partner,
    NOW() + INTERVAL '7 days',
    'pending'
  )
  RETURNING id INTO v_offer_id;

  RETURN QUERY
  SELECT
    v_offer_id,
    inventory_value,
    amount_to_receive,
    getly_fee_amount,
    percentage_discount,
    expiry_date,
    status
  FROM inventory_godmode.liquidity_offers
  WHERE id = v_offer_id;
END;
$function$;

-- Accept liquidity offer and create transaction
CREATE OR REPLACE FUNCTION inventory_godmode.accept_liquidity_offer(
  p_tenant UUID,
  p_offer_id UUID
)
  RETURNS TABLE(
    transaction_id TEXT,
    amount NUMERIC,
    getly_commission NUMERIC,
    settlement_date TIMESTAMP,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_offer inventory_godmode.liquidity_offers%ROWTYPE;
  v_transaction_id TEXT;
BEGIN
  SELECT * INTO v_offer FROM inventory_godmode.liquidity_offers
  WHERE id = p_offer_id AND tenant_id = p_tenant;

  IF v_offer.id IS NULL THEN
    RAISE EXCEPTION 'Liquidity offer not found';
  END IF;

  IF v_offer.status != 'pending' THEN
    RAISE EXCEPTION 'Offer is not pending';
  END IF;

  v_transaction_id := 'TXN-' || gen_random_uuid()::TEXT;

  INSERT INTO inventory_godmode.liquidity_transactions (
    tenant_id,
    liquidity_offer_id,
    transaction_id,
    amount,
    getly_commission,
    settlement_date,
    status
  ) VALUES (
    p_tenant,
    p_offer_id,
    v_transaction_id,
    v_offer.amount_to_receive,
    v_offer.getly_fee_amount,
    NOW() + INTERVAL '2 hours',
    'pending'
  );

  UPDATE inventory_godmode.liquidity_offers
  SET status = 'approved', updated_at = NOW()
  WHERE id = p_offer_id;

  RETURN QUERY
  SELECT
    v_transaction_id,
    v_offer.amount_to_receive,
    v_offer.getly_fee_amount,
    NOW() + INTERVAL '2 hours',
    'pending'::TEXT;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION inventory_godmode.calculate_inventory_valuation(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_godmode.get_total_inventory_value(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_godmode.request_liquidity(UUID, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory_godmode.accept_liquidity_offer(UUID, UUID) TO authenticated;
