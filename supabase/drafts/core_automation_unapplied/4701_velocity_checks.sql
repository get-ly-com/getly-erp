-- 4701: Velocity Checks & Pattern Detection
-- Detect fraud patterns: too many orders, too fast, etc.

CREATE TABLE core_automation.velocity_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  rule_name text NOT NULL,
  rule_type text NOT NULL, -- 'orders_per_day', 'orders_per_hour', 'amount_per_day', 'failed_payment_streak'

  limit_value integer NOT NULL,
  window_minutes integer NOT NULL,

  action text NOT NULL CHECK (action IN ('auto_reject', 'escalate', 'flag')),
  severity text NOT NULL DEFAULT 'medium',

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),

  UNIQUE (tenant_id, rule_type)
);

CREATE INDEX idx_velocity_rules_tenant ON core_automation.velocity_rules(tenant_id, is_active);

-- Velocity log: track customer behavior
CREATE TABLE core_automation.order_velocity_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,

  event_type text NOT NULL, -- 'order_placed', 'payment_failed', 'chargeback'
  order_id uuid,
  amount numeric,

  created_at timestamptz NOT NULL DEFAULT now(),

  INDEX idx_velocity_log_customer (tenant_id, customer_id, created_at DESC),
  INDEX idx_velocity_log_event (tenant_id, event_type, created_at DESC)
);

-- Detect velocity violations
CREATE OR REPLACE FUNCTION core_automation.check_velocity(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_new_amount numeric
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_violation RECORD;
  v_violations jsonb := '[]'::jsonb;
  v_rule RECORD;
BEGIN
  FOR v_rule IN
    SELECT * FROM core_automation.velocity_rules
     WHERE tenant_id = p_tenant_id AND is_active = true
  LOOP
    CASE v_rule.rule_type
      WHEN 'orders_per_day' THEN
        IF (SELECT count(*) FROM core_automation.order_velocity_log
             WHERE tenant_id = p_tenant_id
               AND customer_id = p_customer_id
               AND event_type = 'order_placed'
               AND created_at > now() - '1 day'::interval) >= v_rule.limit_value THEN
          v_violations := v_violations || jsonb_build_object(
            'rule', v_rule.rule_name,
            'violation', 'Too many orders today',
            'action', v_rule.action
          );
        END IF;

      WHEN 'amount_per_day' THEN
        IF (SELECT coalesce(sum(amount), 0) FROM core_automation.order_velocity_log
             WHERE tenant_id = p_tenant_id
               AND customer_id = p_customer_id
               AND event_type = 'order_placed'
               AND created_at > now() - '1 day'::interval) + p_new_amount > v_rule.limit_value THEN
          v_violations := v_violations || jsonb_build_object(
            'rule', v_rule.rule_name,
            'violation', 'Daily amount limit exceeded',
            'action', v_rule.action
          );
        END IF;

      WHEN 'failed_payment_streak' THEN
        IF (SELECT count(*) FROM core_automation.order_velocity_log
             WHERE tenant_id = p_tenant_id
               AND customer_id = p_customer_id
               AND event_type = 'payment_failed'
               AND created_at > now() - '7 days'::interval) >= v_rule.limit_value THEN
          v_violations := v_violations || jsonb_build_object(
            'rule', v_rule.rule_name,
            'violation', 'Multiple failed payments',
            'action', v_rule.action
          );
        END IF;
    END CASE;
  END LOOP;

  RETURN jsonb_build_object(
    'has_violations', jsonb_array_length(v_violations) > 0,
    'violations', v_violations
  );
END;
$$;

-- Log order event
CREATE OR REPLACE FUNCTION core_automation.log_order_event(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_event_type text,
  p_order_id uuid DEFAULT NULL,
  p_amount numeric DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO core_automation.order_velocity_log (
    tenant_id, customer_id, event_type, order_id, amount
  ) VALUES (p_tenant_id, p_customer_id, p_event_type, p_order_id, p_amount);
END;
$$;

COMMENT ON TABLE core_automation.velocity_rules IS 'Velocity rules for fraud detection: orders/hour, amount/day, payment failures.';
COMMENT ON FUNCTION core_automation.check_velocity IS 'Check if customer has violated any velocity rules. Returns violations list and recommended action.';
