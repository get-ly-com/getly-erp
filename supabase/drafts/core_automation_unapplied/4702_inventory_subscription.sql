-- 4702: Inventory & Subscription Eligibility
-- Auto-reject if out of stock, check subscription status

CREATE TABLE core_automation.inventory_checks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  rule_name text NOT NULL,
  enabled boolean DEFAULT true,

  -- If order contains items out of stock, what to do?
  action_if_out_of_stock text NOT NULL DEFAULT 'auto_reject', -- 'auto_reject', 'escalate', 'backorder'

  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_name)
);

CREATE TABLE core_automation.subscription_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  rule_name text NOT NULL,
  enabled boolean DEFAULT true,

  -- Subscription eligibility criteria
  min_customer_age_days integer DEFAULT 0,
  max_chargeback_rate numeric(5, 2) DEFAULT 2.0,
  require_billing_address boolean DEFAULT true,

  -- New customers: require manual review or auto-reject?
  new_customer_action text NOT NULL DEFAULT 'escalate', -- 'auto_approve', 'escalate', 'auto_reject'

  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_name)
);

-- Check if order items are in stock
CREATE OR REPLACE FUNCTION core_automation.check_inventory(
  p_tenant_id uuid,
  p_order_items jsonb
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_out_of_stock jsonb := '[]'::jsonb;
  v_item RECORD;
BEGIN
  -- Parse order items: [{"sku": "ABC123", "qty": 5}, ...]
  FOR v_item IN
    SELECT jsonb_array_elements(p_order_items)->>'sku' AS sku,
           (jsonb_array_elements(p_order_items)->>'qty')::integer AS qty
  LOOP
    -- TODO: Query inventory system for stock status
    -- For now, assume all items are in stock (real integration needed)
    NULL;
  END LOOP;

  RETURN jsonb_build_object(
    'in_stock', jsonb_array_length(v_out_of_stock) = 0,
    'out_of_stock_items', v_out_of_stock
  );
END;
$$;

-- Check subscription eligibility
CREATE OR REPLACE FUNCTION core_automation.check_subscription_eligibility(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_subscription_plan text
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule RECORD;
  v_customer_age_days integer;
  v_chargebacks integer;
  v_issues jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_rule FROM core_automation.subscription_rules
   WHERE tenant_id = p_tenant_id AND enabled = true
   LIMIT 1;

  IF v_rule IS NULL THEN
    RETURN jsonb_build_object('eligible', true, 'issues', v_issues);
  END IF;

  -- Check customer age
  v_customer_age_days := 0; -- TODO: Calculate from customer.created_at

  IF v_customer_age_days < v_rule.min_customer_age_days THEN
    v_issues := v_issues || jsonb_build_object(
      'issue', 'Customer too new',
      'days_old', v_customer_age_days,
      'required_days', v_rule.min_customer_age_days
    );
  END IF;

  -- Check chargebacks
  v_chargebacks := 0; -- TODO: Count from payment history

  IF v_chargebacks > 0 THEN
    v_issues := v_issues || jsonb_build_object(
      'issue', 'Customer has chargebacks',
      'count', v_chargebacks
    );
  END IF;

  RETURN jsonb_build_object(
    'eligible', jsonb_array_length(v_issues) = 0,
    'issues', v_issues,
    'recommended_action', CASE
      WHEN jsonb_array_length(v_issues) > 0 THEN 'escalate'
      ELSE 'approve'
    END
  );
END;
$$;

COMMENT ON TABLE core_automation.inventory_checks IS 'Rules for inventory-based order rejection (out of stock items).';
COMMENT ON TABLE core_automation.subscription_rules IS 'Rules for subscription eligibility: customer age, chargeback history, etc.';
COMMENT ON FUNCTION core_automation.check_inventory IS 'Check if all order items are in stock. Returns list of out-of-stock SKUs.';
COMMENT ON FUNCTION core_automation.check_subscription_eligibility IS 'Check if customer is eligible for subscription product. Returns eligibility and blockers.';
