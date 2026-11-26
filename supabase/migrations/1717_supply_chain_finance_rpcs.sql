-- Phase 3: Supply Chain Financing RPCs
-- Migration 1717: Core financing engine RPCs (10 functions)
-- Applied: 2026-11-26

-- 1. Submit invoice for financing consideration
CREATE OR REPLACE FUNCTION supply_chain.submit_invoice_for_financing(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_network_id uuid DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_invoice RECORD;
  v_network_id uuid;
  v_response jsonb;
BEGIN
  -- Get invoice details
  SELECT * INTO v_invoice FROM supply_chain.invoices WHERE id = p_invoice_id AND tenant_id = p_tenant_id;

  IF v_invoice IS NULL THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  v_network_id := COALESCE(p_network_id, v_invoice.network_id);

  -- Update invoice status
  UPDATE supply_chain.invoices
  SET status = 'submitted', updated_at = now()
  WHERE id = p_invoice_id;

  v_response := jsonb_build_object(
    'success', true,
    'invoice_id', p_invoice_id,
    'status', 'submitted',
    'amount', v_invoice.net_amount,
    'submitted_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 2. Approve invoice for financing (after compliance check)
CREATE OR REPLACE FUNCTION supply_chain.approve_invoice_financing(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_finance_pool_id uuid,
  p_approval_notes text DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_invoice RECORD;
  v_pool RECORD;
  v_response jsonb;
BEGIN
  SELECT * INTO v_invoice FROM supply_chain.invoices WHERE id = p_invoice_id AND tenant_id = p_tenant_id;
  SELECT * INTO v_pool FROM supply_chain.invoice_finance_pools WHERE id = p_finance_pool_id AND tenant_id = p_tenant_id;

  IF v_invoice IS NULL OR v_pool IS NULL THEN
    RAISE EXCEPTION 'Invoice or pool not found';
  END IF;

  IF v_pool.available_balance < v_invoice.net_amount THEN
    RAISE EXCEPTION 'Insufficient pool balance';
  END IF;

  -- Update invoice
  UPDATE supply_chain.invoices
  SET
    status = 'approved',
    finance_pool_id = p_finance_pool_id,
    finance_approved_amount = net_amount,
    updated_at = now()
  WHERE id = p_invoice_id;

  v_response := jsonb_build_object(
    'success', true,
    'invoice_id', p_invoice_id,
    'pool_id', p_finance_pool_id,
    'status', 'approved',
    'approved_amount', v_invoice.net_amount,
    'approved_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 3. Finance invoice - disburse funds with discount
CREATE OR REPLACE FUNCTION supply_chain.finance_invoice(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_discount_rate numeric DEFAULT 1.5
)
RETURNS jsonb AS $$
DECLARE
  v_invoice RECORD;
  v_pool RECORD;
  v_discount_amount money;
  v_final_amount money;
  v_response jsonb;
BEGIN
  SELECT * INTO v_invoice FROM supply_chain.invoices
  WHERE id = p_invoice_id AND tenant_id = p_tenant_id AND status = 'approved';

  IF v_invoice IS NULL THEN
    RAISE EXCEPTION 'Invoice not approved for financing';
  END IF;

  SELECT * INTO v_pool FROM supply_chain.invoice_finance_pools WHERE id = v_invoice.finance_pool_id;

  -- Calculate discount
  v_discount_amount := v_invoice.net_amount * (p_discount_rate / 100);
  v_final_amount := v_invoice.net_amount - v_discount_amount;

  -- Update invoice
  UPDATE supply_chain.invoices
  SET
    status = 'financed',
    finance_discount_rate = p_discount_rate,
    discount_applied = v_discount_amount,
    financed_at = now(),
    updated_at = now()
  WHERE id = p_invoice_id;

  -- Update pool balances
  UPDATE supply_chain.invoice_finance_pools
  SET
    available_balance = available_balance - v_final_amount,
    allocated_balance = allocated_balance + v_final_amount,
    utilized_balance = utilized_balance + v_final_amount,
    total_financed = total_financed + v_invoice.net_amount,
    updated_at = now()
  WHERE id = v_invoice.finance_pool_id;

  -- Create transaction record
  INSERT INTO supply_chain.financing_transactions (
    tenant_id, invoice_id, finance_pool_id, transaction_type,
    amount, balance_before, balance_after, discount_rate, discount_amount,
    initiated_by_name, status
  ) VALUES (
    p_tenant_id, p_invoice_id, v_invoice.finance_pool_id, 'funds_disbursed',
    v_final_amount, v_pool.available_balance, (v_pool.available_balance - v_final_amount),
    p_discount_rate, v_discount_amount,
    'system', 'completed'
  );

  v_response := jsonb_build_object(
    'success', true,
    'invoice_id', p_invoice_id,
    'status', 'financed',
    'original_amount', v_invoice.net_amount,
    'discount_rate', p_discount_rate,
    'discount_amount', v_discount_amount,
    'amount_disbursed', v_final_amount,
    'financed_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 4. Create payment schedule for all tiers
CREATE OR REPLACE FUNCTION supply_chain.create_payment_schedule(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_tier_suppliers uuid[],
  p_tier_amounts money[]
)
RETURNS jsonb AS $$
DECLARE
  v_invoice RECORD;
  v_tier_level integer := 1;
  v_i integer;
  v_schedule_ids uuid[] := '{}';
  v_response jsonb;
BEGIN
  SELECT * INTO v_invoice FROM supply_chain.invoices WHERE id = p_invoice_id AND tenant_id = p_tenant_id;

  IF v_invoice IS NULL THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  -- Create payment schedule for each tier
  FOR v_i IN 1..array_length(p_tier_suppliers, 1) LOOP
    INSERT INTO supply_chain.payment_schedules (
      tenant_id, network_id, invoice_id, tier_level,
      current_supplier_id, original_due_date, accelerated_due_date,
      total_amount, final_amount, remaining_amount, status
    ) VALUES (
      p_tenant_id, v_invoice.network_id, p_invoice_id, v_tier_level,
      p_tier_suppliers[v_i], v_invoice.due_date, current_date + 2,
      p_tier_amounts[v_i], p_tier_amounts[v_i], p_tier_amounts[v_i], 'pending'
    )
    RETURNING id INTO v_schedule_ids[v_tier_level];

    v_tier_level := v_tier_level + 1;
  END LOOP;

  v_response := jsonb_build_object(
    'success', true,
    'invoice_id', p_invoice_id,
    'schedules_created', array_length(v_schedule_ids, 1),
    'schedule_ids', v_schedule_ids,
    'created_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 5. Trigger payment cascade through tiers
CREATE OR REPLACE FUNCTION supply_chain.trigger_payment_cascade(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_network_id uuid,
  p_tier_count integer
)
RETURNS jsonb AS $$
DECLARE
  v_cascade_id uuid;
  v_total_amount money;
  v_response jsonb;
BEGIN
  -- Create cascade record
  SELECT SUM(net_amount) INTO v_total_amount FROM supply_chain.invoices
  WHERE id = p_invoice_id;

  INSERT INTO supply_chain.payment_cascades (
    tenant_id, network_id, invoice_id, cascade_name, cascade_stage,
    total_tiers, total_cascade_amount
  ) VALUES (
    p_tenant_id, p_network_id, p_invoice_id,
    'Cascade-' || p_invoice_id::text,
    'initiated',
    p_tier_count,
    v_total_amount
  )
  RETURNING id INTO v_cascade_id;

  -- Update payment schedules to reference cascade
  UPDATE supply_chain.payment_schedules
  SET cascade_triggered_at = now(), status = 'scheduled'
  WHERE invoice_id = p_invoice_id AND tenant_id = p_tenant_id;

  v_response := jsonb_build_object(
    'success', true,
    'cascade_id', v_cascade_id,
    'invoice_id', p_invoice_id,
    'cascade_stage', 'initiated',
    'total_tiers', p_tier_count,
    'total_amount', v_total_amount,
    'triggered_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 6. Process a tier payment in the cascade
CREATE OR REPLACE FUNCTION supply_chain.process_tier_payment(
  p_tenant_id uuid,
  p_payment_schedule_id uuid,
  p_payment_method text DEFAULT 'wire'
)
RETURNS jsonb AS $$
DECLARE
  v_schedule RECORD;
  v_response jsonb;
BEGIN
  SELECT * INTO v_schedule FROM supply_chain.payment_schedules
  WHERE id = p_payment_schedule_id AND tenant_id = p_tenant_id;

  IF v_schedule IS NULL THEN
    RAISE EXCEPTION 'Payment schedule not found';
  END IF;

  -- Mark as processing
  UPDATE supply_chain.payment_schedules
  SET status = 'processing', payment_method = p_payment_method, updated_at = now()
  WHERE id = p_payment_schedule_id;

  -- Simulate payment completion
  UPDATE supply_chain.payment_schedules
  SET
    status = 'completed',
    paid_amount = final_amount,
    remaining_amount = 0,
    actual_payment_date = current_date,
    cascade_completed_at = now(),
    updated_at = now()
  WHERE id = p_payment_schedule_id;

  -- Update cascade
  UPDATE supply_chain.payment_cascades
  SET completed_tiers = completed_tiers + 1
  WHERE id IN (SELECT cascade_id FROM supply_chain.payment_cascades
               WHERE invoice_id = v_schedule.invoice_id);

  v_response := jsonb_build_object(
    'success', true,
    'payment_schedule_id', p_payment_schedule_id,
    'status', 'completed',
    'amount_paid', v_schedule.final_amount,
    'payment_date', current_date,
    'days_saved', v_schedule.original_due_date - v_schedule.accelerated_due_date
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 7. Record payment received for invoice
CREATE OR REPLACE FUNCTION supply_chain.record_invoice_payment(
  p_tenant_id uuid,
  p_invoice_id uuid,
  p_amount money,
  p_payment_method text,
  p_reference text DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_invoice RECORD;
  v_new_status text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_invoice FROM supply_chain.invoices
  WHERE id = p_invoice_id AND tenant_id = p_tenant_id;

  IF v_invoice IS NULL THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  -- Determine status based on payment amount
  v_new_status := CASE
    WHEN (v_invoice.paid_amount + p_amount) >= v_invoice.net_amount THEN 'paid'
    ELSE 'partially_paid'
  END;

  -- Update invoice
  UPDATE supply_chain.invoices
  SET
    paid_amount = paid_amount + p_amount,
    status = v_new_status,
    paid_at = now(),
    payment_method = p_payment_method,
    updated_at = now()
  WHERE id = p_invoice_id;

  -- Record transaction
  INSERT INTO supply_chain.financing_transactions (
    tenant_id, invoice_id, finance_pool_id, transaction_type,
    amount, balance_before, balance_after, payment_method, reference_number,
    status, initiated_by_name
  ) VALUES (
    p_tenant_id, p_invoice_id, v_invoice.finance_pool_id, 'payment_received',
    p_amount, v_invoice.paid_amount, (v_invoice.paid_amount + p_amount),
    p_payment_method, p_reference, 'completed', 'system'
  );

  -- Update pool balance if financed
  IF v_invoice.finance_pool_id IS NOT NULL THEN
    UPDATE supply_chain.invoice_finance_pools
    SET
      total_paid_back = total_paid_back + p_amount,
      available_balance = available_balance + p_amount,
      allocated_balance = GREATEST(0, allocated_balance - p_amount),
      updated_at = now()
    WHERE id = v_invoice.finance_pool_id;
  END IF;

  v_response := jsonb_build_object(
    'success', true,
    'invoice_id', p_invoice_id,
    'amount_paid', p_amount,
    'total_paid', v_invoice.paid_amount + p_amount,
    'status', v_new_status,
    'payment_date', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 8. Create new financing pool for buyer
CREATE OR REPLACE FUNCTION supply_chain.create_financing_pool(
  p_tenant_id uuid,
  p_network_id uuid,
  p_buyer_id uuid,
  p_name text,
  p_total_capacity money,
  p_base_discount_rate numeric DEFAULT 1.5
)
RETURNS jsonb AS $$
DECLARE
  v_pool_id uuid;
  v_response jsonb;
BEGIN
  INSERT INTO supply_chain.invoice_finance_pools (
    tenant_id, network_id, buyer_id, name,
    total_capacity, available_balance, base_discount_rate,
    status
  ) VALUES (
    p_tenant_id, p_network_id, p_buyer_id, p_name,
    p_total_capacity, p_total_capacity, p_base_discount_rate,
    'active'
  )
  RETURNING id INTO v_pool_id;

  v_response := jsonb_build_object(
    'success', true,
    'pool_id', v_pool_id,
    'name', p_name,
    'total_capacity', p_total_capacity,
    'available_balance', p_total_capacity,
    'discount_rate', p_base_discount_rate,
    'status', 'active',
    'created_at', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- 9. Get working capital summary and impact
CREATE OR REPLACE FUNCTION supply_chain.get_working_capital_summary(
  p_tenant_id uuid,
  p_network_id uuid DEFAULT NULL
)
RETURNS TABLE(
  metric_name text,
  metric_value numeric,
  impact_description text
) AS $$
BEGIN
  -- Total invoices financed
  RETURN QUERY SELECT
    'Total Invoices Financed'::text,
    COUNT(*)::numeric,
    'Number of invoices with financing'::text
  FROM supply_chain.invoices
  WHERE tenant_id = p_tenant_id
    AND (p_network_id IS NULL OR network_id = p_network_id)
    AND status = 'financed';

  -- Total amount financed
  RETURN QUERY SELECT
    'Total Capital Unlocked'::text,
    COALESCE(SUM((net_amount)::numeric), 0),
    'Total monetary value of financed invoices'::text
  FROM supply_chain.invoices
  WHERE tenant_id = p_tenant_id
    AND (p_network_id IS NULL OR network_id = p_network_id)
    AND status IN ('financed', 'paid');

  -- Average time saved per invoice (in days)
  RETURN QUERY SELECT
    'Avg Days Saved Per Tier'::text,
    COALESCE(AVG((original_due_date - accelerated_due_date)::numeric), 0),
    'Days accelerated from original 60 day terms to 2 days'::text
  FROM supply_chain.payment_schedules
  WHERE tenant_id = p_tenant_id
    AND (p_network_id IS NULL OR network_id = p_network_id);

  -- Total working capital freed
  RETURN QUERY SELECT
    'Working Capital Freed'::text,
    COALESCE(SUM((total_amount * (original_due_date - accelerated_due_date)::numeric / 365)::numeric), 0),
    'Estimated working capital acceleration across payment schedule'::text
  FROM supply_chain.payment_schedules
  WHERE tenant_id = p_tenant_id
    AND (p_network_id IS NULL OR network_id = p_network_id);

  -- Default rate across all pools
  RETURN QUERY SELECT
    'Portfolio Default Rate'::text,
    COALESCE(AVG(default_rate), 0),
    'Percentage of defaults across all financing pools'::text
  FROM supply_chain.invoice_finance_pools
  WHERE tenant_id = p_tenant_id
    AND (p_network_id IS NULL OR network_id = p_network_id);
END;
$$ LANGUAGE plpgsql;

-- 10. Auto-match and allocate invoices to pools based on eligibility
CREATE OR REPLACE FUNCTION supply_chain.auto_match_invoices_to_pool(
  p_tenant_id uuid,
  p_network_id uuid,
  p_finance_pool_id uuid DEFAULT NULL
)
RETURNS jsonb AS $$
DECLARE
  v_matched_count integer := 0;
  v_total_matched_amount money := 0;
  v_pool RECORD;
  v_response jsonb;
BEGIN
  -- Get pool to match invoices to
  IF p_finance_pool_id IS NOT NULL THEN
    SELECT * INTO v_pool FROM supply_chain.invoice_finance_pools WHERE id = p_finance_pool_id;
  ELSE
    SELECT * INTO v_pool FROM supply_chain.invoice_finance_pools
    WHERE tenant_id = p_tenant_id AND network_id = p_network_id AND status = 'active'
    LIMIT 1;
  END IF;

  IF v_pool IS NULL THEN
    RAISE EXCEPTION 'No active financing pool found';
  END IF;

  -- Match and approve eligible invoices
  UPDATE supply_chain.invoices i
  SET
    finance_pool_id = v_pool.id,
    status = 'approved',
    finance_approved_amount = net_amount,
    updated_at = now()
  WHERE i.tenant_id = p_tenant_id
    AND i.network_id = p_network_id
    AND i.status = 'submitted'
    AND i.net_amount >= v_pool.min_invoice_amount
    AND i.net_amount <= COALESCE(v_pool.max_invoice_amount, i.net_amount)
    AND (i.due_date - current_date) BETWEEN v_pool.min_days_to_maturity AND v_pool.max_days_to_maturity;

  GET DIAGNOSTICS v_matched_count = ROW_COUNT;

  -- Calculate total matched
  SELECT COALESCE(SUM(net_amount), 0) INTO v_total_matched_amount
  FROM supply_chain.invoices
  WHERE finance_pool_id = v_pool.id AND status = 'approved' AND tenant_id = p_tenant_id;

  v_response := jsonb_build_object(
    'success', true,
    'pool_id', v_pool.id,
    'matched_invoices', v_matched_count,
    'total_matched_amount', v_total_matched_amount,
    'available_pool_balance', v_pool.available_balance,
    'timestamp', now()
  );

  RETURN v_response;
END;
$$ LANGUAGE plpgsql;

-- Grant execute permissions
GRANT EXECUTE ON FUNCTION supply_chain.submit_invoice_for_financing TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.approve_invoice_financing TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.finance_invoice TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.create_payment_schedule TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.trigger_payment_cascade TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.process_tier_payment TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.record_invoice_payment TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.create_financing_pool TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_working_capital_summary TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.auto_match_invoices_to_pool TO authenticated;
