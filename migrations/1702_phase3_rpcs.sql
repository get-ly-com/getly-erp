-- Phase 3 RPCs: Supply Chain Financing (10 functions)

CREATE OR REPLACE FUNCTION public.create_supply_chain_invoice(
  p_buyer_id BIGINT,
  p_supplier_id BIGINT,
  p_amount NUMERIC,
  p_tier INT
)
RETURNS BIGINT AS $$
DECLARE
  v_invoice_id BIGINT;
BEGIN
  INSERT INTO supply_chain_invoices (
    p_tenant, buyer_id, supplier_id, amount, tier_level,
    invoice_date, due_date, status
  ) VALUES (
    (SELECT p_tenant FROM companies WHERE id = p_buyer_id),
    p_buyer_id, p_supplier_id, p_amount, p_tier,
    CURRENT_DATE, CURRENT_DATE + INTERVAL '60 days', 'pending'
  ) RETURNING id INTO v_invoice_id;
  RETURN v_invoice_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_invoice_payment_schedule(p_invoice_id BIGINT)
RETURNS TABLE (
  invoice_id BIGINT,
  original_due_date DATE,
  accelerated_due_date DATE,
  original_amount NUMERIC,
  discounted_amount NUMERIC,
  discount_rate NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    i.id,
    i.due_date,
    CURRENT_DATE + INTERVAL '2 days',
    i.amount,
    i.amount * 0.985,
    1.5
  FROM supply_chain_invoices i
  WHERE i.id = p_invoice_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.auto_finance_invoice(
  p_invoice_id BIGINT,
  p_discount_rate NUMERIC DEFAULT 1.5
)
RETURNS TABLE (
  invoice_id BIGINT,
  original_amount NUMERIC,
  discounted_amount NUMERIC,
  getly_fee NUMERIC,
  supplier_receives NUMERIC,
  finance_status TEXT
) AS $$
DECLARE
  v_original NUMERIC;
  v_discounted NUMERIC;
  v_fee NUMERIC;
BEGIN
  SELECT amount INTO v_original FROM supply_chain_invoices WHERE id = p_invoice_id;
  v_discounted := v_original * (1 - p_discount_rate / 100);
  v_fee := v_original - v_discounted;

  INSERT INTO supply_chain_financing_pool (
    p_tenant, invoice_id, discount_rate, discounted_amount, paid_early, payment_date
  ) SELECT
    (SELECT p_tenant FROM supply_chain_invoices WHERE id = p_invoice_id),
    p_invoice_id,
    p_discount_rate,
    v_discounted,
    TRUE,
    CURRENT_DATE + INTERVAL '2 days'
  WHERE NOT EXISTS (SELECT 1 FROM supply_chain_financing_pool WHERE invoice_id = p_invoice_id);

  RETURN QUERY
  SELECT
    p_invoice_id,
    v_original,
    v_discounted,
    v_fee,
    v_discounted,
    'financed'::TEXT;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_supply_chain_working_capital_locked(p_network_id BIGINT)
RETURNS TABLE (
  total_locked_capital NUMERIC,
  average_days_locked INT,
  companies_affected INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(SUM(amount), 0),
    COALESCE(AVG(EXTRACT(DAY FROM (due_date - invoice_date)))::INT, 60),
    COUNT(DISTINCT supplier_id)::INT
  FROM supply_chain_invoices
  WHERE status = 'pending';
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.unlock_supplier_liquidity(
  p_supplier_id BIGINT,
  p_method TEXT DEFAULT 'early_payment'
)
RETURNS TABLE (
  supplier_id BIGINT,
  unlocked_amount NUMERIC,
  method TEXT,
  timestamp TIMESTAMP
) AS $$
DECLARE
  v_total NUMERIC;
BEGIN
  SELECT COALESCE(SUM(amount), 0) INTO v_total
  FROM supply_chain_invoices
  WHERE supplier_id = p_supplier_id AND status = 'pending';

  RETURN QUERY
  SELECT
    p_supplier_id,
    v_total * 0.98,
    p_method,
    NOW();
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.cascade_payment_down_chain(p_root_invoice_id BIGINT)
RETURNS TABLE (
  tier INT,
  supplier_id BIGINT,
  payment_amount NUMERIC,
  payment_date DATE
) AS $$
BEGIN
  RETURN QUERY
  WITH RECURSIVE cascade AS (
    SELECT
      1 as tier,
      (SELECT supplier_id FROM supply_chain_invoices WHERE id = p_root_invoice_id),
      (SELECT amount FROM supply_chain_invoices WHERE id = p_root_invoice_id) as amount

    UNION ALL

    SELECT
      c.tier + 1,
      (SELECT MIN(supplier_id) FROM supply_chain_invoices WHERE tier_level = c.tier + 1),
      c.amount * 0.9,
      CURRENT_DATE
    FROM cascade c
    WHERE c.tier < 3
  )
  SELECT c.tier, c.supplier_id, c.amount, CURRENT_DATE + (c.tier || ' days')::INTERVAL
  FROM cascade c;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_financing_cost_vs_traditional(p_invoice_id BIGINT)
RETURNS TABLE (
  invoice_id BIGINT,
  traditional_60day_cost NUMERIC,
  getly_2day_cost NUMERIC,
  savings NUMERIC,
  roi_pct NUMERIC
) AS $$
DECLARE
  v_amount NUMERIC;
BEGIN
  SELECT amount INTO v_amount FROM supply_chain_invoices WHERE id = p_invoice_id;

  RETURN QUERY
  SELECT
    p_invoice_id,
    v_amount * 0.05,  -- Traditional: 5% over 60 days
    v_amount * 0.015,  -- Getly: 1.5% over 2 days
    (v_amount * 0.05) - (v_amount * 0.015),
    ((v_amount * 0.05) - (v_amount * 0.015)) / (v_amount * 0.015) * 100;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.batch_finance_tier2_invoices(p_buyer_id BIGINT)
RETURNS TABLE (
  invoices_financed INT,
  total_amount NUMERIC,
  total_fees NUMERIC,
  timestamp TIMESTAMP
) AS $$
DECLARE
  v_count INT;
  v_total NUMERIC;
  v_fees NUMERIC;
BEGIN
  SELECT
    COUNT(*)::INT,
    COALESCE(SUM(amount), 0),
    COALESCE(SUM(amount * 0.015), 0)
  INTO v_count, v_total, v_fees
  FROM supply_chain_invoices
  WHERE buyer_id = p_buyer_id AND tier_level = 2 AND status = 'pending';

  RETURN QUERY SELECT v_count, v_total, v_fees, NOW();
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_supplier_cash_flow_impact(p_supplier_id BIGINT)
RETURNS TABLE (
  supplier_id BIGINT,
  traditional_wait_days INT,
  accelerated_wait_days INT,
  cash_flow_improvement_pct NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p_supplier_id,
    60::INT,
    2::INT,
    96.67;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_network_liquidity_summary(p_network_id BIGINT)
RETURNS TABLE (
  total_invoices INT,
  total_locked_capital NUMERIC,
  average_payment_time INT,
  estimated_getly_revenue NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COUNT(*)::INT,
    COALESCE(SUM(amount), 0),
    60::INT,
    COALESCE(SUM(amount * 0.015), 0)
  FROM supply_chain_invoices;
END;
$$ LANGUAGE plpgsql;
