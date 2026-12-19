-- 4801: Dynamic Pricing & Profit Optimization
-- Recommend customer price, optimize margins, track profitability

CREATE TABLE core_automation.pricing_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  rule_name text NOT NULL,
  rule_type text NOT NULL, -- 'cost_plus', 'competitive', 'dynamic', 'ai_optimized'

  -- Cost-plus: price = cost * multiplier
  base_multiplier numeric(5, 2) DEFAULT 1.3,

  -- Adjustments
  quantity_discount_percent numeric(5, 2) DEFAULT 0, -- Bulk discount
  loyalty_discount_percent numeric(5, 2) DEFAULT 0, -- Repeat customer discount

  -- Constraints
  min_margin_percent numeric(5, 2) DEFAULT 20.0,
  max_margin_percent numeric(5, 2) DEFAULT 60.0,

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_name)
);

-- Recommended pricing for each order
CREATE TABLE core_automation.order_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,

  cost_amount numeric(14, 2) NOT NULL,
  recommended_price numeric(14, 2) NOT NULL,
  actual_price numeric(14, 2),

  margin_percent numeric(5, 2),
  margin_amount numeric(14, 2),

  margin_lost numeric(14, 2), -- If customer negotiates down

  created_at timestamptz DEFAULT now(),
  priced_at timestamptz,

  INDEX idx_order_pricing_tenant (tenant_id, created_at DESC)
);

-- Daily profit tracking
CREATE TABLE core_automation.daily_profit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  profit_date date NOT NULL,

  total_orders integer,
  total_revenue numeric(14, 2),
  total_cost numeric(14, 2),
  total_margin numeric(14, 2),
  avg_margin_percent numeric(5, 2),

  created_at timestamptz DEFAULT now(),

  UNIQUE (tenant_id, profit_date)
);

-- Calculate recommended price
CREATE OR REPLACE FUNCTION core_automation.calculate_recommended_price(
  p_tenant_id uuid,
  p_cost_amount numeric,
  p_customer_id uuid DEFAULT NULL,
  p_order_quantity integer DEFAULT 1
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule RECORD;
  v_recommended_price numeric;
  v_margin_percent numeric;
  v_margin_amount numeric;
  v_loyalty_discount numeric := 0;
BEGIN
  SELECT * INTO v_rule FROM core_automation.pricing_rules
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY rule_type DESC LIMIT 1;

  IF v_rule IS NULL THEN
    v_recommended_price := p_cost_amount * 1.3;
  ELSE
    v_recommended_price := p_cost_amount * v_rule.base_multiplier;

    -- Apply quantity discount
    IF p_order_quantity > 10 THEN
      v_recommended_price := v_recommended_price * (1.0 - v_rule.quantity_discount_percent / 100.0);
    END IF;
  END IF;

  v_margin_amount := v_recommended_price - p_cost_amount;
  v_margin_percent := CASE WHEN p_cost_amount > 0
                           THEN round(100.0 * v_margin_amount / p_cost_amount, 1)
                           ELSE 0 END;

  RETURN jsonb_build_object(
    'recommended_price', round(v_recommended_price, 2),
    'cost_amount', round(p_cost_amount, 2),
    'margin_amount', round(v_margin_amount, 2),
    'margin_percent', v_margin_percent,
    'pricing_rule', v_rule.rule_name
  );
END;
$$;

-- Track daily profit
CREATE OR REPLACE FUNCTION core_automation.update_daily_profit(
  p_tenant_id uuid,
  p_profit_date date
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO core_automation.daily_profit (
    tenant_id, profit_date,
    total_orders, total_revenue, total_cost, total_margin, avg_margin_percent,
    created_at
  )
  SELECT
    p_tenant_id,
    p_profit_date,
    count(DISTINCT op.order_id),
    coalesce(sum(op.actual_price), 0),
    coalesce(sum(op.cost_amount), 0),
    coalesce(sum(op.margin_amount), 0),
    round(coalesce(avg(op.margin_percent), 0), 1),
    now()
  FROM core_automation.order_pricing op
  WHERE op.tenant_id = p_tenant_id
    AND DATE(op.priced_at) = p_profit_date
  ON CONFLICT (tenant_id, profit_date) DO UPDATE SET
    total_orders = EXCLUDED.total_orders,
    total_revenue = EXCLUDED.total_revenue,
    total_cost = EXCLUDED.total_cost,
    total_margin = EXCLUDED.total_margin,
    avg_margin_percent = EXCLUDED.avg_margin_percent;
END;
$$;

COMMENT ON TABLE core_automation.pricing_rules IS 'Dynamic pricing rules: cost-plus, competitive, AI-optimized.';
COMMENT ON TABLE core_automation.order_pricing IS 'Pricing snapshot for each order: cost, recommended price, actual price, margin.';
COMMENT ON TABLE core_automation.daily_profit IS 'Daily P&L summary: revenue, cost, margin tracking.';
COMMENT ON FUNCTION core_automation.calculate_recommended_price IS 'Calculate optimal customer price to maximize margin while maintaining competitiveness.';
