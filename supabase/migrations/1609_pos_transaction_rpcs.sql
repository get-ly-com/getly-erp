-- Godmode POS: Transaction Processing RPCs
-- Core functions that power the universal POS across all 189 countries + 1,350 trades

BEGIN;

-- Main: Process POS Transaction (called by API)
CREATE OR REPLACE FUNCTION commerce.process_pos_transaction(
  p_tenant_id UUID,
  p_location_id UUID,
  p_customer_id UUID,
  p_payment_method TEXT,
  p_payment_provider TEXT,
  p_amount DECIMAL,
  p_currency_code VARCHAR(3),
  p_country_id VARCHAR(2),
  p_industry_code VARCHAR(10),
  p_line_items JSONB[], -- [{description, qty, unit_price, sku, cost_price}]
  p_sales_rep_id UUID DEFAULT NULL,
  p_created_by UUID DEFAULT NULL,
  p_device_id TEXT DEFAULT NULL,
  p_offline BOOLEAN DEFAULT FALSE
) RETURNS TABLE (
  transaction_id UUID,
  status TEXT,
  gross_amount DECIMAL,
  tax_amount DECIMAL,
  net_amount DECIMAL,
  commission_breakdown JSONB,
  settlement_route TEXT,
  receipt_data JSONB,
  error_msg TEXT
) AS $$
DECLARE
  v_transaction_id UUID;
  v_tax_code TEXT;
  v_tax_rate DECIMAL;
  v_tax_amount DECIMAL;
  v_net_amount DECIMAL;
  v_commission commerce.commission_accruals%ROWTYPE;
  v_settlement_route TEXT;
  v_receipt JSONB;
  v_line_item JSONB;
  v_line_item_id UUID;
  v_commission_breakdown JSONB := '{}'::jsonb;
  v_sales_rep_commission DECIMAL;
  v_manager_commission DECIMAL;
  v_franchise_royalty DECIMAL;
  v_platform_fee DECIMAL;
  v_net_to_ar DECIMAL;
  v_i INT := 1;
  v_ar_link_id UUID;
BEGIN

  -- Validate payment method for country
  IF NOT commerce.is_payment_method_allowed(p_country_id, p_payment_method) THEN
    RAISE EXCEPTION 'Payment method % not allowed in country %', p_payment_method, p_country_id;
  END IF;

  -- Calculate tax
  v_tax_code := commerce.get_tax_code(p_country_id, NULL);
  v_tax_rate := COALESCE(
    (SELECT default_tax_rate FROM commerce.country_pos_config WHERE country_id = p_country_id),
    15.0
  );
  v_tax_amount := commerce.calculate_transaction_tax(p_tenant_id, p_country_id, p_amount);
  v_net_amount := p_amount - v_tax_amount;

  -- Create main transaction
  INSERT INTO commerce.transactions (
    tenant_id, type, source_module, currency_code, amount_local, amount_home,
    fx_rate, customer_id, location_id, industry_code, payment_method, payment_provider,
    country_id, tax_code, tax_rate, tax_amount, gross_amount, net_amount,
    offline_uuid, offline_created_at, sync_status, created_by, created_by_role,
    device_id, payment_status, discount_amount
  ) VALUES (
    p_tenant_id, 'card_present', 'pos', p_currency_code, p_amount, p_amount,
    1.0, p_customer_id, p_location_id, p_industry_code, p_payment_method, p_payment_provider,
    p_country_id, v_tax_code, v_tax_rate, v_tax_amount, p_amount, v_net_amount,
    CASE WHEN p_offline THEN gen_random_uuid() ELSE NULL END,
    CASE WHEN p_offline THEN NOW() ELSE NULL END,
    CASE WHEN p_offline THEN 'pending_sync' ELSE 'synced' END,
    COALESCE(p_created_by, auth.uid()), 'staff', p_device_id, 'approved', 0
  ) RETURNING id INTO v_transaction_id;

  -- Add line items
  FOREACH v_line_item IN ARRAY p_line_items
  LOOP
    INSERT INTO commerce.transaction_line_items (
      transaction_id, seq, description, quantity, unit_price, line_amount,
      line_net, cost_price, margin_percent, margin_amount, sku
    ) VALUES (
      v_transaction_id, v_i,
      v_line_item ->> 'description',
      (v_line_item ->> 'qty')::DECIMAL,
      (v_line_item ->> 'unit_price')::DECIMAL,
      ((v_line_item ->> 'qty')::DECIMAL * (v_line_item ->> 'unit_price')::DECIMAL),
      ((v_line_item ->> 'qty')::DECIMAL * (v_line_item ->> 'unit_price')::DECIMAL),
      (v_line_item ->> 'cost_price')::DECIMAL,
      (((v_line_item ->> 'unit_price')::DECIMAL - (v_line_item ->> 'cost_price')::DECIMAL)
       / NULLIF((v_line_item ->> 'unit_price')::DECIMAL, 0)) * 100,
      ((v_line_item ->> 'qty')::DECIMAL * (v_line_item ->> 'unit_price')::DECIMAL
       - (v_line_item ->> 'qty')::DECIMAL * (v_line_item ->> 'cost_price')::DECIMAL),
      v_line_item ->> 'sku'
    ) RETURNING id INTO v_line_item_id;

    v_i := v_i + 1;
  END LOOP;

  -- Calculate commissions
  SELECT
    sales_rep_commission_amount,
    manager_commission_amount,
    franchise_royalty_amount,
    platform_fee_amount,
    net_to_ar
  INTO
    v_sales_rep_commission,
    v_manager_commission,
    v_franchise_royalty,
    v_platform_fee,
    v_net_to_ar
  FROM commerce.calculate_transaction_commissions(v_transaction_id, p_location_id, p_sales_rep_id);

  -- Update transaction with commission amounts
  UPDATE commerce.transactions SET
    platform_fee_amount = v_platform_fee,
    franchise_fee_amount = v_franchise_royalty
  WHERE id = v_transaction_id;

  -- Accrue commissions
  IF v_sales_rep_commission > 0 AND p_sales_rep_id IS NOT NULL THEN
    INSERT INTO commerce.commission_accruals (tenant_id, transaction_id, staff_id, amount, percentage)
    VALUES (p_tenant_id, v_transaction_id, p_sales_rep_id, v_sales_rep_commission,
            (v_sales_rep_commission / v_net_amount * 100));
  END IF;

  -- Build commission breakdown
  v_commission_breakdown := jsonb_build_object(
    'sales_rep_commission', v_sales_rep_commission,
    'manager_commission', v_manager_commission,
    'franchise_royalty', v_franchise_royalty,
    'platform_fee', v_platform_fee,
    'net_to_ar', v_net_to_ar
  );

  -- Determine settlement route
  v_settlement_route := commerce.route_transaction_settlement(v_transaction_id);

  -- Generate receipt
  v_receipt := commerce.format_pos_receipt(v_transaction_id);

  -- Auto-post to AR if applicable
  IF commerce.should_post_to_ar(p_country_id, p_customer_id, v_net_to_ar) THEN
    INSERT INTO accounting.ar (tenant_id, customer_id, amount, description, source_type, source_id, due_date)
    VALUES (p_tenant_id, p_customer_id, v_net_to_ar, 'POS Transaction', 'pos_transaction', v_transaction_id,
            CURRENT_DATE + 30)
    RETURNING id INTO v_ar_link_id;

    UPDATE commerce.transactions SET ar_link_id = v_ar_link_id WHERE id = v_transaction_id;
  END IF;

  RETURN QUERY SELECT
    v_transaction_id,
    'approved'::TEXT,
    p_amount,
    v_tax_amount,
    v_net_amount,
    v_commission_breakdown,
    v_settlement_route,
    v_receipt,
    NULL::TEXT;

EXCEPTION WHEN OTHERS THEN
  RETURN QUERY SELECT
    NULL::UUID,
    'error'::TEXT,
    NULL::DECIMAL,
    NULL::DECIMAL,
    NULL::DECIMAL,
    NULL::JSONB,
    NULL::TEXT,
    NULL::JSONB,
    SQLERRM;
END;
$$ LANGUAGE plpgsql;

-- Get Customer 360 at Register (shows context for smart decisions)
CREATE OR REPLACE FUNCTION commerce.get_customer_360(
  p_tenant_id UUID,
  p_customer_id UUID
) RETURNS JSONB AS $$
DECLARE
  v_result JSONB;
  v_customer core.customers%ROWTYPE;
  v_ar_balance DECIMAL;
  v_lifetime_value DECIMAL;
  v_avg_transaction DECIMAL;
  v_payment_history JSONB;
  v_support_tickets INT;
BEGIN
  SELECT * INTO v_customer FROM core.customers WHERE id = p_customer_id AND tenant_id = p_tenant_id;

  -- AR Balance
  SELECT COALESCE(SUM(amount), 0) INTO v_ar_balance
  FROM accounting.ar WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id;

  -- Lifetime Value
  SELECT COALESCE(SUM(net_amount), 0) INTO v_lifetime_value
  FROM commerce.transactions WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id;

  -- Avg Transaction
  SELECT COALESCE(AVG(net_amount), 0) INTO v_avg_transaction
  FROM commerce.transactions WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id;

  -- Recent Payment History
  SELECT jsonb_agg(jsonb_build_object(
    'date', created_at,
    'amount', net_amount,
    'method', payment_method
  )) INTO v_payment_history
  FROM commerce.transactions WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id
  ORDER BY created_at DESC LIMIT 5;

  -- Support Tickets
  SELECT COUNT(*) INTO v_support_tickets FROM core.support_tickets
  WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id AND status != 'closed';

  v_result := jsonb_build_object(
    'customer_id', p_customer_id,
    'name', v_customer.name,
    'tier', v_customer.tier,
    'ar_balance', v_ar_balance,
    'lifetime_value', v_lifetime_value,
    'avg_transaction_value', v_avg_transaction,
    'transaction_count', (SELECT COUNT(*) FROM commerce.transactions WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id),
    'payment_history', COALESCE(v_payment_history, '[]'::jsonb),
    'open_support_tickets', v_support_tickets,
    'can_extend_credit', (v_ar_balance + 1000) < 50000, -- example rule
    'margin_contribution', (SELECT COALESCE(SUM(net_amount) * 0.35, 0) FROM commerce.transactions WHERE customer_id = p_customer_id AND tenant_id = p_tenant_id)
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql;

-- Get Location Benchmarks (shows "your margin 32%, peers 38%")
CREATE OR REPLACE FUNCTION commerce.get_location_benchmarks(
  p_tenant_id UUID,
  p_location_id UUID,
  p_days INT DEFAULT 7
) RETURNS JSONB AS $$
DECLARE
  v_result JSONB;
  v_location_metrics JSONB;
  v_peer_metrics JSONB;
BEGIN
  -- This location's metrics
  SELECT jsonb_build_object(
    'revenue', COALESCE(SUM(net_amount), 0),
    'transaction_count', COUNT(*),
    'avg_transaction', COALESCE(AVG(net_amount), 0),
    'margin_percent', COALESCE(AVG((SELECT AVG(margin_percent) FROM commerce.transaction_line_items tli WHERE tli.transaction_id = commerce.transactions.id)), 0)
  ) INTO v_location_metrics
  FROM commerce.transactions
  WHERE location_id = p_location_id AND tenant_id = p_tenant_id
    AND created_at >= CURRENT_DATE - (p_days || ' days')::INTERVAL;

  -- Peer metrics (same country + industry average)
  SELECT jsonb_build_object(
    'avg_margin_percent', COALESCE(AVG((SELECT AVG(margin_percent) FROM commerce.transaction_line_items tli WHERE tli.transaction_id = commerce.transactions.id)), 0),
    'avg_transaction', COALESCE(AVG(net_amount), 0),
    'location_count', COUNT(DISTINCT location_id)
  ) INTO v_peer_metrics
  FROM commerce.transactions t
  WHERE tenant_id != p_tenant_id
    AND country_id = (SELECT country_id FROM core.locations WHERE id = p_location_id)
    AND created_at >= CURRENT_DATE - (p_days || ' days')::INTERVAL;

  v_result := jsonb_build_object(
    'location_id', p_location_id,
    'period_days', p_days,
    'your_metrics', v_location_metrics,
    'peer_metrics', v_peer_metrics,
    'margin_vs_peers_percent', (v_location_metrics ->> 'margin_percent')::DECIMAL - (v_peer_metrics ->> 'avg_margin_percent')::DECIMAL
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql;

-- Settlement Report (daily reconciliation)
CREATE OR REPLACE FUNCTION commerce.get_settlement_report(
  p_tenant_id UUID,
  p_settlement_date DATE
) RETURNS TABLE (
  batch_id UUID,
  batch_number TEXT,
  transaction_count INT,
  gross_total DECIMAL,
  tax_total DECIMAL,
  net_total DECIMAL,
  platform_fee_total DECIMAL,
  franchise_fee_total DECIMAL,
  by_payment_method JSONB,
  status TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sb.id,
    sb.batch_number,
    sb.transaction_count,
    sb.gross_total,
    sb.tax_total,
    sb.net_total,
    sb.platform_fee_total,
    sb.franchise_fee_total,
    sb.by_payment_method,
    sb.status
  FROM commerce.settlement_batches sb
  WHERE sb.tenant_id = p_tenant_id AND sb.settlement_date = p_settlement_date
  ORDER BY sb.created_at;
END;
$$ LANGUAGE plpgsql;

COMMIT;
