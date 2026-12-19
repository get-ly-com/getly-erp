-- 4718: Customer Behavior Scoring
-- Payment history, chargeback rate, return patterns

CREATE TABLE core_automation.customer_behavior_score (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,

  -- Payment history
  total_transactions integer DEFAULT 0,
  successful_payments integer DEFAULT 0,
  failed_payments integer DEFAULT 0,
  payment_success_rate numeric(5, 2) DEFAULT 100,

  chargebacks integer DEFAULT 0,
  chargeback_rate numeric(5, 2) DEFAULT 0, -- 0-100

  disputes integer DEFAULT 0,
  dispute_rate numeric(5, 2) DEFAULT 0,

  -- Return history
  returns integer DEFAULT 0,
  return_rate numeric(5, 2) DEFAULT 0,

  -- Contact responsiveness
  avg_response_time_hours numeric(10, 2),
  communication_score numeric(5, 2) DEFAULT 5, -- 1-5 stars

  -- Overall behavior score
  behavior_score numeric(10, 2) NOT NULL DEFAULT 0, -- 0-1000
  behavior_tier text DEFAULT 'standard', -- 'trusted', 'standard', 'cautious', 'risky'

  calculated_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_behavior_tier CHECK (behavior_tier IN ('trusted', 'standard', 'cautious', 'risky')),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX idx_customer_behavior_tenant ON core_automation.customer_behavior_score(tenant_id, behavior_score DESC);
CREATE INDEX idx_customer_behavior_tier ON core_automation.customer_behavior_score(tenant_id, behavior_tier);
CREATE INDEX idx_customer_behavior_risky ON core_automation.customer_behavior_score(tenant_id) WHERE behavior_tier = 'risky';

ALTER TABLE core_automation.customer_behavior_score ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Customer behavior: member read" ON core_automation.customer_behavior_score
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Customer behavior: service key write" ON core_automation.customer_behavior_score
  FOR ALL USING (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.customer_behavior_score TO authenticated;

-- Function to calculate behavior score
CREATE OR REPLACE FUNCTION core_automation.calculate_behavior_score(
  p_tenant_id uuid,
  p_customer_id uuid
) RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_behavior_score numeric := 100;
  v_success_rate numeric;
  v_chargeback_count integer;
  v_dispute_count integer;
  v_return_count integer;
BEGIN
  -- Penalty for chargebacks (heavy penalty: -50 per chargeback)
  SELECT COUNT(*) INTO v_chargeback_count
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id
    AND evaluated_data->>'customer_id' = p_customer_id::text
    AND evaluated_data->>'chargeback' = 'true';

  v_behavior_score := v_behavior_score - (v_chargeback_count * 50);

  -- Penalty for failed payments (-5 per failed payment)
  SELECT COUNT(*) INTO v_dispute_count
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id
    AND evaluated_data->>'customer_id' = p_customer_id::text
    AND decision = 'rejected' AND decision_reason LIKE '%payment%';

  v_behavior_score := v_behavior_score - (v_dispute_count * 5);

  -- Bonus for consistent on-time payments
  SELECT COALESCE(AVG(CASE WHEN decision = 'approved' THEN 1 ELSE 0 END), 0) * 100
  INTO v_success_rate
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id
    AND evaluated_data->>'customer_id' = p_customer_id::text;

  v_behavior_score := v_behavior_score + (v_success_rate / 2);

  -- Clamp to 0-1000 range
  v_behavior_score := GREATEST(0, LEAST(1000, v_behavior_score));

  RETURN ROUND(v_behavior_score, 2);
END;
$$;

COMMENT ON TABLE core_automation.customer_behavior_score IS 'Customer payment history and behavior metrics. Used to identify risky customers early.';
