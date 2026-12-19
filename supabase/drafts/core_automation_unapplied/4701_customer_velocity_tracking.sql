-- 4701: Customer Velocity Tracking
-- Track order frequency, amounts, and patterns per customer
-- Foundation for velocity-based approval rules

CREATE TABLE core_automation.customer_velocity (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,

  -- Time window metrics (rolling 24h, 7d, 30d)
  orders_24h integer NOT NULL DEFAULT 0,
  orders_7d integer NOT NULL DEFAULT 0,
  orders_30d integer NOT NULL DEFAULT 0,

  total_amount_24h numeric(18, 2) NOT NULL DEFAULT 0,
  total_amount_7d numeric(18, 2) NOT NULL DEFAULT 0,
  total_amount_30d numeric(18, 2) NOT NULL DEFAULT 0,

  avg_order_amount_24h numeric(18, 2),
  avg_order_amount_7d numeric(18, 2),

  -- Pattern detection
  min_time_between_orders_hours numeric(10, 2), -- Fastest order frequency
  avg_time_between_orders_hours numeric(10, 2),

  -- Risk indicators
  is_accelerating boolean DEFAULT false, -- Orders increasing frequency
  velocity_risk_score numeric(5, 2) DEFAULT 0, -- 0-100

  -- Last activity
  last_order_at timestamptz,
  last_order_amount numeric(18, 2),

  -- Tracking
  calculated_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_risk_score CHECK (velocity_risk_score >= 0 AND velocity_risk_score <= 100),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX idx_customer_velocity_tenant ON core_automation.customer_velocity(tenant_id, velocity_risk_score DESC);
CREATE INDEX idx_customer_velocity_customer ON core_automation.customer_velocity(tenant_id, customer_id);
CREATE INDEX idx_customer_velocity_accelerating ON core_automation.customer_velocity(tenant_id) WHERE is_accelerating;

-- RLS
ALTER TABLE core_automation.customer_velocity ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Customer velocity: member read" ON core_automation.customer_velocity
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Customer velocity: service key read/write" ON core_automation.customer_velocity
  FOR ALL USING (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.customer_velocity TO authenticated;

-- Function to update velocity metrics (called after each order)
CREATE OR REPLACE FUNCTION core_automation.update_customer_velocity(
  p_tenant_id uuid,
  p_customer_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_now timestamptz := now();
  v_24h_ago timestamptz := v_now - '24 hours'::interval;
  v_7d_ago timestamptz := v_now - '7 days'::interval;
  v_30d_ago timestamptz := v_now - '30 days'::interval;

  v_orders_24h integer;
  v_orders_7d integer;
  v_orders_30d integer;
  v_total_24h numeric;
  v_total_7d numeric;
  v_total_30d numeric;
  v_avg_24h numeric;
  v_avg_7d numeric;
  v_min_time_between numeric;
  v_avg_time_between numeric;
  v_risk_score numeric;
  v_is_accelerating boolean;
BEGIN
  -- Count orders in each window
  SELECT
    COUNT(*) FILTER (WHERE decision_time > v_24h_ago),
    COUNT(*) FILTER (WHERE decision_time > v_7d_ago),
    COUNT(*) FILTER (WHERE decision_time > v_30d_ago),
    COALESCE(SUM((evaluated_data->>'amount')::numeric) FILTER (WHERE decision_time > v_24h_ago), 0),
    COALESCE(SUM((evaluated_data->>'amount')::numeric) FILTER (WHERE decision_time > v_7d_ago), 0),
    COALESCE(SUM((evaluated_data->>'amount')::numeric) FILTER (WHERE decision_time > v_30d_ago), 0)
  INTO v_orders_24h, v_orders_7d, v_orders_30d, v_total_24h, v_total_7d, v_total_30d
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id
    AND evaluated_data->>'customer_id' = p_customer_id::text;

  -- Calculate averages
  v_avg_24h := CASE WHEN v_orders_24h > 0 THEN v_total_24h / v_orders_24h ELSE NULL END;
  v_avg_7d := CASE WHEN v_orders_7d > 0 THEN v_total_7d / v_orders_7d ELSE NULL END;

  -- Calculate time between orders (from order_decisions)
  WITH order_times AS (
    SELECT decision_time
    FROM core_automation.order_decisions
    WHERE tenant_id = p_tenant_id
      AND evaluated_data->>'customer_id' = p_customer_id::text
      AND decision_time > v_7d_ago
    ORDER BY decision_time DESC
    LIMIT 50
  ),
  intervals AS (
    SELECT
      EXTRACT(EPOCH FROM (LAG(decision_time) OVER (ORDER BY decision_time DESC) - decision_time)) / 3600 AS hours_between
    FROM order_times
  )
  SELECT
    MIN(hours_between),
    AVG(hours_between)
  INTO v_min_time_between, v_avg_time_between
  FROM intervals
  WHERE hours_between > 0;

  -- Calculate risk score (0-100)
  v_risk_score :=
    (v_orders_24h * 10)::numeric +
    (CASE WHEN v_min_time_between < 1 THEN 20 ELSE 0 END) +
    (CASE WHEN v_orders_24h > 5 THEN 30 ELSE 0 END);
  v_risk_score := LEAST(100, v_risk_score);

  -- Check if accelerating (orders increasing)
  v_is_accelerating := (v_orders_24h > 2 OR (v_orders_24h * 7) > v_orders_7d);

  -- Upsert velocity record
  INSERT INTO core_automation.customer_velocity (
    tenant_id, customer_id,
    orders_24h, orders_7d, orders_30d,
    total_amount_24h, total_amount_7d, total_amount_30d,
    avg_order_amount_24h, avg_order_amount_7d,
    min_time_between_orders_hours, avg_time_between_orders_hours,
    is_accelerating, velocity_risk_score,
    calculated_at, updated_at
  ) VALUES (
    p_tenant_id, p_customer_id,
    v_orders_24h, v_orders_7d, v_orders_30d,
    v_total_24h, v_total_7d, v_total_30d,
    v_avg_24h, v_avg_7d,
    v_min_time_between, v_avg_time_between,
    v_is_accelerating, v_risk_score,
    v_now, v_now
  )
  ON CONFLICT (tenant_id, customer_id) DO UPDATE SET
    orders_24h = v_orders_24h,
    orders_7d = v_orders_7d,
    orders_30d = v_orders_30d,
    total_amount_24h = v_total_24h,
    total_amount_7d = v_total_7d,
    total_amount_30d = v_total_30d,
    avg_order_amount_24h = v_avg_24h,
    avg_order_amount_7d = v_avg_7d,
    min_time_between_orders_hours = v_min_time_between,
    avg_time_between_orders_hours = v_avg_time_between,
    is_accelerating = v_is_accelerating,
    velocity_risk_score = v_risk_score,
    updated_at = v_now;
END;
$$;

COMMENT ON TABLE core_automation.customer_velocity IS 'Real-time customer velocity metrics: order frequency, amounts, patterns. Updated after each order decision.';
COMMENT ON FUNCTION core_automation.update_customer_velocity IS 'Recalculate customer velocity metrics for 24h, 7d, 30d windows. Called post-decision.';
