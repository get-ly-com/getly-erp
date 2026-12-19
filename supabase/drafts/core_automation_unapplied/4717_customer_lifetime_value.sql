-- 4717: Customer Lifetime Value (CLV) Calculation
-- Score customers based on historical revenue and profitability

CREATE TABLE core_automation.customer_clv (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,

  -- Historical metrics
  total_orders integer NOT NULL DEFAULT 0,
  total_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  total_profit numeric(18, 2) NOT NULL DEFAULT 0,
  avg_order_value numeric(18, 2),

  -- Time-based segments
  revenue_30d numeric(18, 2) DEFAULT 0,
  revenue_90d numeric(18, 2) DEFAULT 0,
  revenue_lifetime numeric(18, 2) DEFAULT 0,

  -- Quality metrics
  approval_rate numeric(5, 2) DEFAULT 0, -- % of orders approved (0-100)
  return_rate numeric(5, 2) DEFAULT 0, -- % of orders returned (0-100)
  chargeback_rate numeric(5, 2) DEFAULT 0, -- % with chargebacks (0-100)
  payment_success_rate numeric(5, 2) DEFAULT 100, -- % of successful payments (0-100)

  -- CLV scoring
  clv_score numeric(10, 2) NOT NULL DEFAULT 0, -- 0-10000
  clv_tier text DEFAULT 'standard', -- 'vip', 'standard', 'at_risk', 'churned'

  -- Trend analysis
  is_growing boolean DEFAULT false, -- Revenue increasing quarter-over-quarter
  is_at_risk boolean DEFAULT false, -- Declining revenue or high returns

  -- Flags
  preferred_customer boolean DEFAULT false, -- Manual override flag

  calculated_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_clv_score CHECK (clv_score >= 0),
  CONSTRAINT valid_rate CHECK (approval_rate >= 0 AND approval_rate <= 100),
  CONSTRAINT valid_clv_tier CHECK (clv_tier IN ('vip', 'standard', 'at_risk', 'churned')),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX idx_customer_clv_tenant ON core_automation.customer_clv(tenant_id, clv_score DESC);
CREATE INDEX idx_customer_clv_tier ON core_automation.customer_clv(tenant_id, clv_tier);
CREATE INDEX idx_customer_clv_at_risk ON core_automation.customer_clv(tenant_id) WHERE is_at_risk;

ALTER TABLE core_automation.customer_clv ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Customer CLV: member read" ON core_automation.customer_clv
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Customer CLV: service key write" ON core_automation.customer_clv
  FOR ALL USING (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.customer_clv TO authenticated;

-- Function to calculate CLV score
CREATE OR REPLACE FUNCTION core_automation.calculate_clv_score(
  p_tenant_id uuid,
  p_customer_id uuid
) RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_total_revenue numeric;
  v_total_profit numeric;
  v_total_orders integer;
  v_approval_rate numeric;
  v_return_rate numeric;
  v_chargeback_rate numeric;
  v_avg_order_value numeric;
  v_clv_score numeric;
  v_days_as_customer integer;
  v_revenue_velocity numeric;
BEGIN
  -- Get historical data from order_decisions
  SELECT
    COUNT(*),
    COALESCE(SUM((evaluated_data->>'amount')::numeric), 0),
    COALESCE(SUM((evaluated_data->>'profit')::numeric), 0),
    COALESCE(AVG((evaluated_data->>'amount')::numeric), 0),
    COUNT(*) FILTER (WHERE decision = 'approved')::numeric / COUNT(*) * 100
  INTO
    v_total_orders,
    v_total_revenue,
    v_total_profit,
    v_avg_order_value,
    v_approval_rate
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id
    AND evaluated_data->>'customer_id' = p_customer_id::text;

  -- Default values if no history
  v_approval_rate := COALESCE(v_approval_rate, 100);
  v_return_rate := 0; -- Would come from order fulfillment data
  v_chargeback_rate := 0; -- Would come from payment data

  -- Calculate days as customer
  v_days_as_customer := COALESCE(
    (SELECT EXTRACT(DAY FROM now() - MIN(decision_time))::integer
     FROM core_automation.order_decisions
     WHERE tenant_id = p_tenant_id
       AND evaluated_data->>'customer_id' = p_customer_id::text),
    1
  );

  -- Calculate revenue velocity (revenue per day as customer)
  v_revenue_velocity := CASE
    WHEN v_days_as_customer > 0 THEN v_total_revenue / v_days_as_customer
    ELSE 0
  END;

  -- CLV Score formula: (Revenue * Approval Rate * Quality) / (1 + Return Rate + Chargeback Rate)
  -- Higher score = better customer
  v_clv_score := ROUND(
    (v_total_revenue * (v_approval_rate / 100) * (100 - v_return_rate - v_chargeback_rate) / 100) +
    (v_revenue_velocity * 100) +
    (v_total_orders * 50)
  );

  -- Upsert CLV record
  INSERT INTO core_automation.customer_clv (
    tenant_id, customer_id,
    total_orders, total_revenue, total_profit, avg_order_value,
    approval_rate, return_rate, chargeback_rate,
    clv_score, clv_tier,
    calculated_at, updated_at
  ) VALUES (
    p_tenant_id, p_customer_id,
    v_total_orders, v_total_revenue, v_total_profit, v_avg_order_value,
    v_approval_rate, v_return_rate, v_chargeback_rate,
    v_clv_score,
    CASE
      WHEN v_clv_score >= 5000 THEN 'vip'
      WHEN v_clv_score >= 1000 THEN 'standard'
      WHEN v_clv_score >= 100 THEN 'at_risk'
      ELSE 'churned'
    END,
    now(), now()
  )
  ON CONFLICT (tenant_id, customer_id) DO UPDATE SET
    total_orders = v_total_orders,
    total_revenue = v_total_revenue,
    total_profit = v_total_profit,
    avg_order_value = v_avg_order_value,
    approval_rate = v_approval_rate,
    clv_score = v_clv_score,
    clv_tier = CASE
      WHEN v_clv_score >= 5000 THEN 'vip'
      WHEN v_clv_score >= 1000 THEN 'standard'
      WHEN v_clv_score >= 100 THEN 'at_risk'
      ELSE 'churned'
    END,
    updated_at = now();

  RETURN v_clv_score;
END;
$$;

COMMENT ON TABLE core_automation.customer_clv IS 'Customer Lifetime Value calculation. Used to prioritize high-value customers in approvals and resource allocation.';
COMMENT ON FUNCTION core_automation.calculate_clv_score IS 'Calculate CLV score for customer based on revenue, profitability, and quality metrics.';
