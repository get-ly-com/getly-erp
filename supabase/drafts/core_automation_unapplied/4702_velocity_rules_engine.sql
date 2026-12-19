-- 4702: Velocity Rules Engine
-- Auto-reject or escalate orders based on customer velocity patterns

CREATE TABLE core_automation.velocity_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_id uuid NOT NULL REFERENCES core_automation.approval_policies(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,

  rule_name text NOT NULL,
  description text,
  priority integer NOT NULL DEFAULT 100,
  is_active boolean DEFAULT true,

  -- Trigger conditions
  max_orders_24h integer, -- Max orders per day
  max_amount_24h numeric(18, 2), -- Max spend per day
  min_time_between_orders_hours numeric(10, 2), -- Min hours between orders
  velocity_risk_threshold numeric(5, 2), -- Risk score >= this triggers rule

  -- Action
  action text NOT NULL, -- 'auto_reject', 'escalate', 'flag', 'require_verification'
  action_details jsonb, -- { "require_manual_approval": true, "notify_fraud_team": true }

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT valid_action CHECK (action IN ('auto_reject', 'escalate', 'flag', 'require_verification'))
);

CREATE INDEX idx_velocity_rules_policy ON core_automation.velocity_rules(policy_id, priority, is_active);
CREATE INDEX idx_velocity_rules_tenant ON core_automation.velocity_rules(tenant_id);

ALTER TABLE core_automation.velocity_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Velocity rules: member read/write" ON core_automation.velocity_rules
  FOR ALL USING (accounting.user_is_member(tenant_id));

GRANT SELECT ON core_automation.velocity_rules TO authenticated;

-- Function to evaluate velocity rules for an order
CREATE OR REPLACE FUNCTION core_automation.evaluate_velocity_rules(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_amount numeric,
  p_policy_id uuid DEFAULT NULL
) RETURNS TABLE (
  rule_id uuid,
  rule_name text,
  triggered boolean,
  action text,
  reason text
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_velocity RECORD;
  v_rule RECORD;
  v_triggered boolean;
  v_reason text;
BEGIN
  -- Get current velocity for customer
  SELECT * INTO v_velocity
  FROM core_automation.customer_velocity
  WHERE tenant_id = p_tenant_id AND customer_id = p_customer_id;

  IF v_velocity IS NULL THEN
    RETURN;
  END IF;

  -- Evaluate each rule
  FOR v_rule IN
    SELECT vr.* FROM core_automation.velocity_rules vr
    WHERE vr.tenant_id = p_tenant_id
      AND vr.is_active
      AND (p_policy_id IS NULL OR vr.policy_id = p_policy_id)
    ORDER BY vr.priority ASC
  LOOP
    v_triggered := false;
    v_reason := '';

    -- Check max_orders_24h
    IF v_rule.max_orders_24h IS NOT NULL AND v_velocity.orders_24h >= v_rule.max_orders_24h THEN
      v_triggered := true;
      v_reason := v_reason || 'Max orders/day exceeded (' || v_velocity.orders_24h || '/' || v_rule.max_orders_24h || '). ';
    END IF;

    -- Check max_amount_24h
    IF v_rule.max_amount_24h IS NOT NULL AND (v_velocity.total_amount_24h + p_amount) > v_rule.max_amount_24h THEN
      v_triggered := true;
      v_reason := v_reason || 'Daily spend limit exceeded. ';
    END IF;

    -- Check min_time_between_orders
    IF v_rule.min_time_between_orders_hours IS NOT NULL
       AND v_velocity.min_time_between_orders_hours IS NOT NULL
       AND v_velocity.min_time_between_orders_hours < v_rule.min_time_between_orders_hours THEN
      v_triggered := true;
      v_reason := v_reason || 'Orders too frequent. ';
    END IF;

    -- Check velocity_risk_score
    IF v_rule.velocity_risk_threshold IS NOT NULL
       AND v_velocity.velocity_risk_score >= v_rule.velocity_risk_threshold THEN
      v_triggered := true;
      v_reason := v_reason || 'Velocity risk score ' || v_velocity.velocity_risk_score || ' exceeds threshold ' || v_rule.velocity_risk_threshold || '. ';
    END IF;

    IF v_triggered THEN
      RETURN QUERY SELECT
        v_rule.id,
        v_rule.rule_name,
        true,
        v_rule.action,
        v_reason;
    END IF;
  END LOOP;
END;
$$;

COMMENT ON TABLE core_automation.velocity_rules IS 'Rules for detecting and preventing velocity abuse (rapid-fire ordering, spending sprees).';
COMMENT ON FUNCTION core_automation.evaluate_velocity_rules IS 'Check if customer velocity matches any rules. Returns all triggered rules.';
