-- Phase 10: Supply Chain Revenue Flywheel - RPCs and Business Logic
-- Revenue calculation and aggregation functions

-- RPC 1: Calculate procurement fees (0.5%)
CREATE OR REPLACE FUNCTION supply_chain.calculate_procurement_fees(
  p_network_id uuid,
  p_transaction_id uuid,
  p_fee_percentage numeric DEFAULT 0.5
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_id uuid;
  v_transaction supply_chain.transactions;
  v_fee_amount numeric;
BEGIN
  -- Get transaction details
  SELECT * INTO v_transaction
  FROM supply_chain.transactions
  WHERE id = p_transaction_id AND network_id = p_network_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  -- Calculate fee
  v_fee_amount := v_transaction.total_amount * (p_fee_percentage / 100);

  -- Insert revenue tracking record
  INSERT INTO supply_chain.revenue_tracking_by_type (
    tenant_id, network_id, transaction_id, buyer_id,
    revenue_type, base_transaction_amount, fee_percentage, revenue_amount,
    currency, supplier_node_id, edge_id, procurement_tier_level,
    transaction_date, status
  )
  SELECT
    t.tenant_id, p_network_id, p_transaction_id, v_transaction.buyer_node_id,
    'procurement_fee', v_transaction.total_amount, p_fee_percentage, v_fee_amount,
    v_transaction.currency, v_transaction.supplier_node_id, v_transaction.edge_id,
    sn.tier_level, v_transaction.order_date, 'confirmed'
  FROM supply_chain.networks t
  JOIN supply_chain.nodes sn ON sn.id = v_transaction.supplier_node_id
  WHERE t.id = p_network_id
  RETURNING revenue_tracking_by_type.id INTO v_revenue_id;

  RETURN v_revenue_id;
END;
$$;

-- RPC 2: Calculate financing fees (1-2% based on payment terms)
CREATE OR REPLACE FUNCTION supply_chain.calculate_financing_fees(
  p_network_id uuid,
  p_transaction_id uuid,
  p_financing_term_days integer DEFAULT 30
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_id uuid;
  v_transaction supply_chain.transactions;
  v_fee_percentage numeric;
  v_fee_amount numeric;
BEGIN
  SELECT * INTO v_transaction
  FROM supply_chain.transactions
  WHERE id = p_transaction_id AND network_id = p_network_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  -- Fee percentage scales with financing term
  v_fee_percentage := CASE
    WHEN p_financing_term_days <= 30 THEN 1.0
    WHEN p_financing_term_days <= 60 THEN 1.5
    ELSE 2.0
  END;

  v_fee_amount := v_transaction.total_amount * (v_fee_percentage / 100);

  INSERT INTO supply_chain.revenue_tracking_by_type (
    tenant_id, network_id, transaction_id, buyer_id,
    revenue_type, base_transaction_amount, fee_percentage, revenue_amount,
    currency, supplier_node_id, edge_id, financing_term_days,
    transaction_date, status
  )
  SELECT
    t.tenant_id, p_network_id, p_transaction_id, v_transaction.buyer_node_id,
    'financing_fee', v_transaction.total_amount, v_fee_percentage, v_fee_amount,
    v_transaction.currency, v_transaction.supplier_node_id, v_transaction.edge_id,
    p_financing_term_days, v_transaction.order_date, 'confirmed'
  FROM supply_chain.networks t
  WHERE t.id = p_network_id
  RETURNING revenue_tracking_by_type.id INTO v_revenue_id;

  RETURN v_revenue_id;
END;
$$;

-- RPC 3: Calculate marketplace fees (2-3%)
CREATE OR REPLACE FUNCTION supply_chain.calculate_marketplace_fees(
  p_network_id uuid,
  p_transaction_id uuid,
  p_marketplace_category text DEFAULT 'general',
  p_fee_percentage numeric DEFAULT 2.5
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_id uuid;
  v_transaction supply_chain.transactions;
  v_fee_amount numeric;
BEGIN
  SELECT * INTO v_transaction
  FROM supply_chain.transactions
  WHERE id = p_transaction_id AND network_id = p_network_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  v_fee_amount := v_transaction.total_amount * (p_fee_percentage / 100);

  INSERT INTO supply_chain.revenue_tracking_by_type (
    tenant_id, network_id, transaction_id, buyer_id,
    revenue_type, base_transaction_amount, fee_percentage, revenue_amount,
    currency, supplier_node_id, edge_id, marketplace_category,
    transaction_date, status
  )
  SELECT
    t.tenant_id, p_network_id, p_transaction_id, v_transaction.buyer_node_id,
    'marketplace_fee', v_transaction.total_amount, p_fee_percentage, v_fee_amount,
    v_transaction.currency, v_transaction.supplier_node_id, v_transaction.edge_id,
    p_marketplace_category, v_transaction.order_date, 'confirmed'
  FROM supply_chain.networks t
  WHERE t.id = p_network_id
  RETURNING revenue_tracking_by_type.id INTO v_revenue_id;

  RETURN v_revenue_id;
END;
$$;

-- RPC 4: Calculate tariff savings share (% of tariff reductions achieved)
CREATE OR REPLACE FUNCTION supply_chain.calculate_tariff_savings(
  p_network_id uuid,
  p_transaction_id uuid,
  p_tariff_code text,
  p_savings_percentage numeric DEFAULT 5.0
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_id uuid;
  v_transaction supply_chain.transactions;
  v_savings_amount numeric;
BEGIN
  SELECT * INTO v_transaction
  FROM supply_chain.transactions
  WHERE id = p_transaction_id AND network_id = p_network_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  -- Tariff savings is typically 10-20% of transaction value, we capture 10% of that
  v_savings_amount := v_transaction.total_amount * (p_savings_percentage / 100) * 0.1;

  INSERT INTO supply_chain.revenue_tracking_by_type (
    tenant_id, network_id, transaction_id, buyer_id,
    revenue_type, base_transaction_amount, fee_percentage, revenue_amount,
    currency, supplier_node_id, edge_id, tariff_code,
    transaction_date, status
  )
  SELECT
    t.tenant_id, p_network_id, p_transaction_id, v_transaction.buyer_node_id,
    'tariff_savings', v_transaction.total_amount, p_savings_percentage * 0.1, v_savings_amount,
    v_transaction.currency, v_transaction.supplier_node_id, v_transaction.edge_id,
    p_tariff_code, v_transaction.order_date, 'confirmed'
  FROM supply_chain.networks t
  WHERE t.id = p_network_id
  RETURNING revenue_tracking_by_type.id INTO v_revenue_id;

  RETURN v_revenue_id;
END;
$$;

-- RPC 5: Calculate logistics savings share (% of shipping cost reductions)
CREATE OR REPLACE FUNCTION supply_chain.calculate_logistics_savings(
  p_network_id uuid,
  p_transaction_id uuid,
  p_logistics_route text,
  p_savings_percentage numeric DEFAULT 3.0
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_id uuid;
  v_transaction supply_chain.transactions;
  v_savings_amount numeric;
BEGIN
  SELECT * INTO v_transaction
  FROM supply_chain.transactions
  WHERE id = p_transaction_id AND network_id = p_network_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  -- Logistics savings captured from optimized routes and consolidation
  v_savings_amount := v_transaction.total_amount * (p_savings_percentage / 100);

  INSERT INTO supply_chain.revenue_tracking_by_type (
    tenant_id, network_id, transaction_id, buyer_id,
    revenue_type, base_transaction_amount, fee_percentage, revenue_amount,
    currency, supplier_node_id, edge_id, logistics_route,
    transaction_date, status
  )
  SELECT
    t.tenant_id, p_network_id, p_transaction_id, v_transaction.buyer_node_id,
    'logistics_savings', v_transaction.total_amount, p_savings_percentage, v_savings_amount,
    v_transaction.currency, v_transaction.supplier_node_id, v_transaction.edge_id,
    p_logistics_route, v_transaction.order_date, 'confirmed'
  FROM supply_chain.networks t
  WHERE t.id = p_network_id
  RETURNING revenue_tracking_by_type.id INTO v_revenue_id;

  RETURN v_revenue_id;
END;
$$;

-- RPC 6: Aggregate flywheel metrics for a period
CREATE OR REPLACE FUNCTION supply_chain.aggregate_flywheel_metrics(
  p_network_id uuid,
  p_buyer_id uuid,
  p_metric_period date DEFAULT CURRENT_DATE
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_metrics_id uuid;
  v_tenant_id uuid;
  v_start_date date;
  v_end_date date;
  v_total_procurement numeric;
  v_total_financing numeric;
  v_total_marketplace numeric;
  v_total_tariff numeric;
  v_total_logistics numeric;
  v_total_revenue numeric;
  v_transaction_count integer;
  v_total_value numeric;
  v_active_suppliers integer;
  v_avg_tier_depth numeric;
  v_avg_days_to_payment integer;
BEGIN
  -- Get tenant from network
  SELECT tenant_id INTO v_tenant_id
  FROM supply_chain.networks
  WHERE id = p_network_id;

  -- Calculate start and end of month
  v_start_date := date_trunc('month', p_metric_period)::date;
  v_end_date := (date_trunc('month', p_metric_period) + interval '1 month' - interval '1 day')::date;

  -- Aggregate revenue by type
  SELECT
    COALESCE(SUM(CASE WHEN revenue_type = 'procurement_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'financing_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'marketplace_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'tariff_savings' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'logistics_savings' THEN revenue_amount ELSE 0 END), 0)
  INTO v_total_procurement, v_total_financing, v_total_marketplace, v_total_tariff, v_total_logistics
  FROM supply_chain.revenue_tracking_by_type
  WHERE network_id = p_network_id
    AND buyer_id = p_buyer_id
    AND transaction_date BETWEEN v_start_date AND v_end_date
    AND status IN ('confirmed', 'paid');

  v_total_revenue := COALESCE(v_total_procurement, 0) + COALESCE(v_total_financing, 0) +
                     COALESCE(v_total_marketplace, 0) + COALESCE(v_total_tariff, 0) +
                     COALESCE(v_total_logistics, 0);

  -- Get transaction metrics
  SELECT
    COUNT(DISTINCT id),
    COALESCE(SUM(total_amount), 0),
    COUNT(DISTINCT supplier_node_id)
  INTO v_transaction_count, v_total_value, v_active_suppliers
  FROM supply_chain.transactions
  WHERE network_id = p_network_id
    AND buyer_node_id IN (SELECT id FROM supply_chain.nodes WHERE network_id = p_network_id AND supplier_id = p_buyer_id)
    AND order_date BETWEEN v_start_date AND v_end_date;

  -- Calculate average tier depth
  SELECT AVG(tier_level)
  INTO v_avg_tier_depth
  FROM supply_chain.nodes
  WHERE network_id = p_network_id;

  -- Calculate average days to payment
  SELECT AVG(EXTRACT(day FROM (actual_delivery_date - order_date)))
  INTO v_avg_days_to_payment
  FROM supply_chain.transactions
  WHERE network_id = p_network_id
    AND buyer_node_id IN (SELECT id FROM supply_chain.nodes WHERE network_id = p_network_id AND supplier_id = p_buyer_id)
    AND actual_delivery_date IS NOT NULL;

  -- Insert or update flywheel metrics
  INSERT INTO supply_chain.revenue_flywheel_metrics (
    tenant_id, network_id, buyer_id,
    metric_period, period_type,
    total_procurement_fees, total_financing_fees, total_marketplace_fees,
    total_tariff_savings, total_logistics_savings, total_revenue,
    transaction_count, total_transaction_value,
    active_suppliers, supply_chain_tier_depth,
    average_days_to_payment, status
  )
  VALUES (
    v_tenant_id, p_network_id, p_buyer_id,
    p_metric_period, 'monthly',
    v_total_procurement, v_total_financing, v_total_marketplace,
    v_total_tariff, v_total_logistics, v_total_revenue,
    v_transaction_count, v_total_value,
    v_active_suppliers, COALESCE(v_avg_tier_depth, 1)::integer,
    COALESCE(v_avg_days_to_payment, 0)::integer, 'confirmed'
  )
  ON CONFLICT (tenant_id, network_id, buyer_id, metric_period, period_type)
  DO UPDATE SET
    total_procurement_fees = v_total_procurement,
    total_financing_fees = v_total_financing,
    total_marketplace_fees = v_total_marketplace,
    total_tariff_savings = v_total_tariff,
    total_logistics_savings = v_total_logistics,
    total_revenue = v_total_revenue,
    transaction_count = v_transaction_count,
    total_transaction_value = v_total_value,
    active_suppliers = v_active_suppliers,
    supply_chain_tier_depth = COALESCE(v_avg_tier_depth, 1)::integer,
    average_days_to_payment = COALESCE(v_avg_days_to_payment, 0)::integer
  RETURNING id INTO v_metrics_id;

  RETURN v_metrics_id;
END;
$$;

-- RPC 7: Calculate annual ROI for a customer
CREATE OR REPLACE FUNCTION supply_chain.calculate_annual_roi(
  p_buyer_id uuid,
  p_fiscal_year integer DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_roi_id uuid;
  v_tenant_id uuid;
  v_total_procurement numeric;
  v_total_financing numeric;
  v_total_marketplace numeric;
  v_total_tariff numeric;
  v_total_logistics numeric;
  v_total_revenue numeric;
  v_total_value numeric;
  v_transaction_count integer;
BEGIN
  -- Get tenant from buyer company
  SELECT tenant_id INTO v_tenant_id
  FROM crm.companies
  WHERE id = p_buyer_id;

  -- Aggregate annual revenue
  SELECT
    COALESCE(SUM(CASE WHEN revenue_type = 'procurement_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'financing_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'marketplace_fee' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'tariff_savings' THEN revenue_amount ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN revenue_type = 'logistics_savings' THEN revenue_amount ELSE 0 END), 0)
  INTO v_total_procurement, v_total_financing, v_total_marketplace, v_total_tariff, v_total_logistics
  FROM supply_chain.revenue_tracking_by_type
  WHERE buyer_id = p_buyer_id
    AND EXTRACT(YEAR FROM transaction_date) = p_fiscal_year
    AND status IN ('confirmed', 'paid');

  v_total_revenue := v_total_procurement + v_total_financing + v_total_marketplace + v_total_tariff + v_total_logistics;

  -- Get transaction metrics for the year
  SELECT
    COALESCE(SUM(total_amount), 0),
    COUNT(*)
  INTO v_total_value, v_transaction_count
  FROM supply_chain.transactions t
  WHERE t.buyer_node_id IN (SELECT id FROM supply_chain.nodes WHERE supplier_id = p_buyer_id)
    AND EXTRACT(YEAR FROM t.order_date) = p_fiscal_year;

  -- Insert or update ROI analytics
  INSERT INTO supply_chain.customer_roi_analytics (
    tenant_id, buyer_id,
    fiscal_year, fiscal_period_start, fiscal_period_end,
    total_procurement_value, total_transactions,
    procurement_fees_earned, financing_fees_earned, marketplace_fees_earned,
    tariff_savings_share, logistics_savings_share, total_revenue_earned,
    platform_operational_cost, network_support_cost, technology_cost, total_cost,
    roi_percentage, status
  )
  SELECT
    v_tenant_id, p_buyer_id,
    p_fiscal_year,
    DATE_TRUNC('year', CURRENT_DATE)::date,
    (DATE_TRUNC('year', CURRENT_DATE) + INTERVAL '1 year' - INTERVAL '1 day')::date,
    v_total_value, v_transaction_count,
    v_total_procurement, v_total_financing, v_total_marketplace,
    v_total_tariff, v_total_logistics, v_total_revenue,
    LEAST(v_total_revenue * 0.15, 10000), -- Operational cost: 15% of revenue, max $10k
    LEAST(v_total_revenue * 0.05, 5000),  -- Network support: 5% of revenue, max $5k
    LEAST(v_total_revenue * 0.05, 5000),  -- Technology cost: 5% of revenue, max $5k
    LEAST(v_total_revenue * 0.25, 20000), -- Total cost: max 25% of revenue
    CASE
      WHEN v_total_revenue > 0 THEN ((v_total_revenue - LEAST(v_total_revenue * 0.25, 20000)) / v_total_revenue * 100)
      ELSE 0
    END,
    'confirmed'
  WHERE NOT EXISTS (
    SELECT 1 FROM supply_chain.customer_roi_analytics
    WHERE tenant_id = v_tenant_id AND buyer_id = p_buyer_id AND fiscal_year = p_fiscal_year
  )
  RETURNING id INTO v_roi_id;

  IF v_roi_id IS NULL THEN
    SELECT id INTO v_roi_id
    FROM supply_chain.customer_roi_analytics
    WHERE tenant_id = v_tenant_id AND buyer_id = p_buyer_id AND fiscal_year = p_fiscal_year;
  END IF;

  RETURN v_roi_id;
END;
$$;

GRANT EXECUTE ON FUNCTION supply_chain.calculate_procurement_fees TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_financing_fees TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_marketplace_fees TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_tariff_savings TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_logistics_savings TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.aggregate_flywheel_metrics TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_annual_roi TO authenticated;
