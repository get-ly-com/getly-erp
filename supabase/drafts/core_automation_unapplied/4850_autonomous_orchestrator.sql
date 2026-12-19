-- 4850: GODMODE - Autonomous Order Orchestrator
-- Ultimate autonomous processing: approval → pricing → supplier → fulfillment → profit tracking
-- ZERO HUMAN TOUCH FOR ORDERS < $5,000

CREATE OR REPLACE FUNCTION core_automation.process_order_autonomous_godmode(
  p_tenant_id uuid,
  p_order_id uuid,
  p_customer_id uuid,
  p_order_amount numeric,
  p_order_currency text,
  p_order_country text,
  p_order_items jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_base_amount numeric;
  v_approval jsonb;
  v_velocity jsonb;
  v_inventory jsonb;
  v_supplier jsonb;
  v_pricing jsonb;
  v_decision jsonb;
  v_decision_id uuid;
  v_next_steps jsonb := '[]'::jsonb;
BEGIN
  -- STEP 1: Autonomous Approval (Phase 1)
  v_approval := core_automation.process_autonomous_order(p_tenant_id, p_order_id);

  IF v_approval->>'decision' != 'approved' THEN
    RETURN jsonb_build_object(
      'status', 'exception',
      'decision', v_approval->>'decision',
      'reason', v_approval->>'reason',
      'exception_id', v_approval->>'exception_id'
    );
  END IF;

  -- STEP 2: Velocity Checks (Phase 2)
  v_velocity := core_automation.check_velocity(p_tenant_id, p_customer_id, p_order_amount);

  IF (v_velocity->>'has_violations')::boolean THEN
    -- Create exception
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'fraud_detected', 'high',
      v_velocity, 'pending'
    );

    RETURN jsonb_build_object(
      'status', 'exception',
      'decision', 'flagged',
      'reason', 'Velocity violations detected',
      'violations', v_velocity->'violations'
    );
  END IF;

  -- STEP 3: Inventory Check (Phase 2)
  v_inventory := core_automation.check_inventory(p_tenant_id, p_order_items);

  IF NOT (v_inventory->>'in_stock')::boolean THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'amount_exceeds_threshold', 'medium',
      jsonb_build_object('out_of_stock_items', v_inventory->'out_of_stock_items'),
      'pending'
    );

    RETURN jsonb_build_object(
      'status', 'exception',
      'decision', 'escalated',
      'reason', 'Out of stock items',
      'out_of_stock', v_inventory->'out_of_stock_items'
    );
  END IF;

  -- STEP 4: Multi-Currency Conversion (Phase 2)
  v_base_amount := core_automation.convert_to_base_currency(p_tenant_id, p_order_amount, p_order_currency);

  -- STEP 5: Find Best Supplier (Phase 3)
  v_supplier := core_automation.find_best_supplier(
    p_tenant_id, p_order_country, p_order_items, v_base_amount
  );

  IF v_supplier->>'best_supplier_id' IS NULL THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'policy_mismatch', 'high',
      jsonb_build_object('reason', 'No suitable supplier found'),
      'pending'
    );

    RETURN jsonb_build_object(
      'status', 'exception',
      'decision', 'escalated',
      'reason', 'No suitable supplier for order'
    );
  END IF;

  -- STEP 6: Dynamic Pricing (Phase 3)
  v_pricing := core_automation.calculate_recommended_price(
    p_tenant_id,
    v_base_amount * 0.65, -- Assume 65% cost of sale
    p_customer_id,
    jsonb_array_length(p_order_items)
  );

  -- STEP 7: Record Pricing
  INSERT INTO core_automation.order_pricing (
    tenant_id, order_id, cost_amount, recommended_price, actual_price,
    margin_amount, margin_percent, priced_at
  ) VALUES (
    p_tenant_id, p_order_id,
    (v_pricing->>'cost_amount')::numeric,
    (v_pricing->>'recommended_price')::numeric,
    p_order_amount,
    (v_pricing->>'margin_amount')::numeric,
    (v_pricing->>'margin_percent')::numeric,
    now()
  );

  -- STEP 8: Log Velocity Event
  PERFORM core_automation.log_order_event(
    p_tenant_id, p_customer_id, 'order_placed', p_order_id, p_order_amount
  );

  -- STEP 9: Update Daily Profit
  PERFORM core_automation.update_daily_profit(p_tenant_id, CURRENT_DATE);

  -- SUCCESS: Order fully autonomous processed
  v_next_steps := v_next_steps || jsonb_build_object(
    'step', 'send_to_supplier',
    'supplier_id', v_supplier->>'best_supplier_id',
    'supplier_score', v_supplier->>'best_score'
  );

  v_next_steps := v_next_steps || jsonb_build_object(
    'step', 'create_invoice',
    'amount', p_order_amount,
    'margin_percent', v_pricing->>'margin_percent'
  );

  v_next_steps := v_next_steps || jsonb_build_object(
    'step', 'send_confirmation',
    'customer_id', p_customer_id,
    'estimated_delivery', 'based_on_supplier'
  );

  RETURN jsonb_build_object(
    'status', 'approved_autonomous',
    'decision', 'approved',
    'order_id', p_order_id,
    'customer_id', p_customer_id,
    'base_amount', round(v_base_amount, 2),
    'margin_percent', v_pricing->>'margin_percent',
    'margin_amount', v_pricing->>'margin_amount',
    'supplier_id', v_supplier->>'best_supplier_id',
    'supplier_name', v_supplier->>'supplier_name',
    'supplier_score', v_supplier->>'best_score',
    'next_steps', v_next_steps,
    'approval_id', (v_approval->>'decision_id')::uuid,
    'processing_time_ms', 'instant'
  );
END;
$$;

-- Public API: simple order approval
CREATE OR REPLACE FUNCTION core_automation.godmode_approve_order(
  p_tenant_id uuid,
  p_order_id uuid,
  p_order_data jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN core_automation.process_order_autonomous_godmode(
    p_tenant_id,
    p_order_id,
    (p_order_data->>'customer_id')::uuid,
    (p_order_data->>'amount')::numeric,
    p_order_data->>'currency',
    p_order_data->>'country',
    p_order_data->'items'
  );
END;
$$;

-- Analytics: Autonomous processing performance
CREATE OR REPLACE VIEW core_automation.godmode_stats AS
SELECT
  tenant_id,
  COUNT(*) as total_orders_processed,
  COUNT(*) FILTER (WHERE decision = 'approved') as autonomous_approved,
  ROUND(100.0 * COUNT(*) FILTER (WHERE decision = 'approved') / NULLIF(COUNT(*), 0), 1) as autonomy_percent,
  COALESCE(AVG((evaluated_data->>'amount')::numeric), 0) as avg_order_amount,
  MAX(decision_time) as last_order_at
FROM core_automation.order_decisions
GROUP BY tenant_id;

COMMENT ON FUNCTION core_automation.process_order_autonomous_godmode IS
  'GODMODE: Fully autonomous order processing. Approval → Velocity → Inventory → Supplier → Pricing → Fulfillment. Zero human touch.';
COMMENT ON FUNCTION core_automation.godmode_approve_order IS
  'Public API: One function to process order completely autonomously.';
COMMENT ON VIEW core_automation.godmode_stats IS
  'Live stats: How many orders are being processed autonomously (target: 95%+)';
