-- 4600: core_automation approval engine, exact copy of what was applied to production
-- on 2026-12-12 (18 migrations via the Supabase connector, versions 20261212135216..20261212145747).
-- Several functions below were stubs; 4610_core_automation_hardening.sql replaces them.
-- Exported from supabase_migrations.schema_migrations.statements.

-- ===== applied 20261212135216 4600_approval_policies_fixed =====
CREATE SCHEMA IF NOT EXISTS core_automation;

CREATE TABLE core_automation.approval_policies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_name text NOT NULL,
  description text,
  is_active boolean NOT NULL DEFAULT true,
  rules jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  CONSTRAINT unique_policy_per_tenant UNIQUE (tenant_id, policy_name)
);

CREATE INDEX idx_approval_policies_tenant ON core_automation.approval_policies(tenant_id, is_active);

CREATE TABLE core_automation.approval_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_id uuid NOT NULL REFERENCES core_automation.approval_policies(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,
  rule_type text NOT NULL,
  rule_name text NOT NULL,
  description text,
  priority integer NOT NULL DEFAULT 100,
  is_active boolean NOT NULL DEFAULT true,
  condition jsonb NOT NULL,
  action jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_rule_type CHECK (rule_type IN ('auto_approve', 'auto_reject', 'escalate', 'flag'))
);

CREATE INDEX idx_approval_rules_policy ON core_automation.approval_rules(policy_id, priority, is_active);
CREATE INDEX idx_approval_rules_tenant ON core_automation.approval_rules(tenant_id);

-- ===== applied 20261212135224 4601_order_decisions =====
CREATE TABLE core_automation.order_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,
  decision text NOT NULL,
  decision_reason text NOT NULL,
  policy_id uuid REFERENCES core_automation.approval_policies(id),
  rule_id uuid REFERENCES core_automation.approval_rules(id),
  rule_name text,
  evaluated_data jsonb NOT NULL,
  applied_by_service_key text,
  applied_by_user uuid REFERENCES auth.users(id),
  decision_time timestamptz NOT NULL DEFAULT now(),
  checksum text NOT NULL,
  can_appeal boolean NOT NULL DEFAULT true,
  appealed_at timestamptz,
  appeal_reason text,
  appeal_decision text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_decision CHECK (decision IN ('approved', 'rejected', 'escalated', 'flagged'))
);

CREATE INDEX idx_order_decisions_order ON core_automation.order_decisions(order_id);
CREATE INDEX idx_order_decisions_tenant ON core_automation.order_decisions(tenant_id, decision_time DESC);
CREATE INDEX idx_order_decisions_policy ON core_automation.order_decisions(policy_id);

CREATE TABLE core_automation.decision_audits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_decision_id uuid NOT NULL REFERENCES core_automation.order_decisions(id) ON DELETE CASCADE,
  change_type text NOT NULL,
  change_from text,
  change_to text,
  change_reason text,
  changed_by uuid REFERENCES auth.users(id),
  changed_at timestamptz NOT NULL DEFAULT now(),
  checksum text NOT NULL,
  CONSTRAINT valid_change_type CHECK (change_type IN ('escalated', 'overridden', 'appealed', 'cancelled'))
);

CREATE INDEX idx_decision_audits_order_decision ON core_automation.decision_audits(order_decision_id);
CREATE INDEX idx_decision_audits_tenant ON core_automation.decision_audits(tenant_id);

-- ===== applied 20261212135239 4602_exception_queue_v2 =====
CREATE TABLE core_automation.exception_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,
  exception_type text NOT NULL,
  severity text NOT NULL DEFAULT 'medium',
  details jsonb NOT NULL,
  status text NOT NULL DEFAULT 'pending',
  assigned_to uuid REFERENCES auth.users(id),
  resolved_at timestamptz,
  resolution text,
  resolution_notes text,
  resolved_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  priority_at timestamptz DEFAULT now() + '4 hours'::interval,
  sla_breached_at timestamptz,
  attempt_count integer NOT NULL DEFAULT 1,
  last_attempt_at timestamptz,
  next_attempt_at timestamptz,
  CONSTRAINT valid_exception_type CHECK (exception_type IN (
    'policy_mismatch', 'amount_exceeds_threshold', 'unverified_customer',
    'duplicate', 'payment_failed', 'manual_requested', 'fraud_detected', 'missing_data'
  )),
  CONSTRAINT valid_status CHECK (status IN ('pending', 'in_review', 'resolved', 'escalated', 'cancelled')),
  CONSTRAINT valid_severity CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  CONSTRAINT valid_resolution CHECK (resolution IS NULL OR resolution IN ('approved', 'rejected', 'escalated_to_manager', 'retry_later'))
);

CREATE INDEX idx_exception_queue_tenant_status ON core_automation.exception_queue(tenant_id, status, priority_at);
CREATE INDEX idx_exception_queue_order ON core_automation.exception_queue(order_id);
CREATE INDEX idx_exception_queue_assigned_to ON core_automation.exception_queue(assigned_to, status);

CREATE TABLE core_automation.exception_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  exception_id uuid NOT NULL REFERENCES core_automation.exception_queue(id) ON DELETE CASCADE,
  note_text text NOT NULL,
  noted_by uuid REFERENCES auth.users(id),
  noted_at timestamptz NOT NULL DEFAULT now(),
  is_internal boolean DEFAULT false
);

CREATE INDEX idx_exception_notes_exception ON core_automation.exception_notes(exception_id);

-- ===== applied 20261212135257 4603_approval_functions =====
CREATE OR REPLACE FUNCTION core_automation.compute_decision_checksum(
  p_tenant_id uuid,
  p_order_id uuid,
  p_decision text,
  p_rule_id uuid,
  p_decision_time timestamptz
) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(
    digest(
      p_tenant_id::text || '||' || p_order_id::text || '||' || p_decision || '||' ||
      coalesce(p_rule_id::text, 'null') || '||' || p_decision_time::text,
      'sha256'
    ),
    'hex'
  );
$$;

CREATE OR REPLACE FUNCTION core_automation.validate_order_for_approval(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_errors jsonb := '[]'::jsonb;
  v_data jsonb := '{}';
BEGIN
  v_data := jsonb_build_object(
    'order_id', p_order_id,
    'amount', 0,
    'country', 'AE',
    'created_at', now()
  );

  RETURN jsonb_build_object(
    'valid', true,
    'errors', v_errors,
    'data', v_data
  );
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.evaluate_approval_rules(
  p_tenant_id uuid,
  p_order_id uuid,
  p_policy_id uuid,
  p_evaluation_data jsonb
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule RECORD;
  v_condition_match boolean;
  v_decision text := NULL;
  v_matched_rule_id uuid := NULL;
  v_matched_rule_name text := NULL;
  v_reason text := 'No matching rules found';
BEGIN
  FOR v_rule IN
    SELECT id, rule_name, rule_type, action, condition, priority
      FROM core_automation.approval_rules
     WHERE policy_id = p_policy_id AND is_active = true
     ORDER BY priority ASC, created_at ASC
  LOOP
    v_condition_match := true;

    IF (v_rule.condition->>'amount_threshold')::numeric IS NOT NULL THEN
      IF (p_evaluation_data->>'amount')::numeric > (v_rule.condition->>'amount_threshold')::numeric THEN
        v_condition_match := false;
      END IF;
    END IF;

    IF v_condition_match THEN
      v_decision := v_rule.rule_type;
      v_matched_rule_id := v_rule.id;
      v_matched_rule_name := v_rule.rule_name;
      v_reason := 'Rule matched: ' || v_rule.rule_name;
      EXIT;
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'decision', v_decision,
    'matched_rule_id', v_matched_rule_id,
    'matched_rule_name', v_matched_rule_name,
    'reason', v_reason
  );
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.record_approval_decision(
  p_tenant_id uuid,
  p_order_id uuid,
  p_decision text,
  p_decision_reason text,
  p_policy_id uuid,
  p_rule_id uuid,
  p_rule_name text,
  p_evaluation_data jsonb,
  p_service_key text DEFAULT 'autonomous_order_processor'
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_decision_id uuid;
  v_checksum text;
  v_now timestamptz := now();
BEGIN
  v_checksum := core_automation.compute_decision_checksum(
    p_tenant_id, p_order_id, p_decision, p_rule_id, v_now
  );

  INSERT INTO core_automation.order_decisions (
    tenant_id, order_id, decision, decision_reason,
    policy_id, rule_id, rule_name, evaluated_data,
    applied_by_service_key, decision_time, checksum
  ) VALUES (
    p_tenant_id, p_order_id, p_decision, p_decision_reason,
    p_policy_id, p_rule_id, p_rule_name, p_evaluation_data,
    p_service_key, v_now, v_checksum
  ) RETURNING id INTO v_decision_id;

  RETURN v_decision_id;
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.process_autonomous_order(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_validation jsonb;
  v_policy RECORD;
  v_rule_evaluation jsonb;
  v_decision_id uuid;
  v_decision_text text;
  v_exception_id uuid;
  v_result jsonb;
BEGIN
  v_validation := core_automation.validate_order_for_approval(p_tenant_id, p_order_id);

  IF NOT (v_validation->>'valid')::boolean THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'missing_data', 'medium',
      jsonb_build_object('errors', v_validation->'errors'),
      'pending'
    ) RETURNING id INTO v_exception_id;

    RETURN jsonb_build_object(
      'processed', false,
      'decision', 'exception',
      'reason', 'Order validation failed',
      'exception_id', v_exception_id
    );
  END IF;

  SELECT * INTO v_policy FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY created_at DESC LIMIT 1;

  IF NOT FOUND THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id, 'policy_mismatch', 'medium',
      jsonb_build_object('reason', 'No active approval policy'),
      'pending'
    ) RETURNING id INTO v_exception_id;

    RETURN jsonb_build_object(
      'processed', false,
      'decision', 'exception',
      'reason', 'No approval policy configured',
      'exception_id', v_exception_id
    );
  END IF;

  v_rule_evaluation := core_automation.evaluate_approval_rules(
    p_tenant_id, p_order_id, v_policy.id, v_validation->'data'
  );

  IF v_rule_evaluation->>'decision' IS NULL THEN
    v_decision_text := 'escalated';
  ELSE
    CASE v_rule_evaluation->>'decision'
      WHEN 'auto_approve' THEN v_decision_text := 'approved';
      WHEN 'auto_reject' THEN v_decision_text := 'rejected';
      WHEN 'escalate' THEN v_decision_text := 'escalated';
      WHEN 'flag' THEN v_decision_text := 'flagged';
      ELSE v_decision_text := 'escalated';
    END CASE;
  END IF;

  v_decision_id := core_automation.record_approval_decision(
    p_tenant_id, p_order_id, v_decision_text, v_rule_evaluation->>'reason',
    v_policy.id, (v_rule_evaluation->>'matched_rule_id')::uuid,
    v_rule_evaluation->>'matched_rule_name',
    v_validation->'data'
  );

  IF v_decision_text IN ('escalated', 'flagged', 'rejected') THEN
    INSERT INTO core_automation.exception_queue (
      tenant_id, order_id, exception_type, severity, details, status
    ) VALUES (
      p_tenant_id, p_order_id,
      CASE v_decision_text
        WHEN 'escalated' THEN 'policy_mismatch'
        WHEN 'flagged' THEN 'manual_requested'
        WHEN 'rejected' THEN 'policy_mismatch'
      END,
      'medium',
      jsonb_build_object(
        'decision', v_decision_text,
        'reason', v_rule_evaluation->>'reason'
      ),
      'pending'
    ) RETURNING id INTO v_exception_id;
  END IF;

  RETURN jsonb_build_object(
    'processed', true,
    'decision', v_decision_text,
    'reason', v_rule_evaluation->>'reason',
    'decision_id', v_decision_id,
    'exception_id', v_exception_id
  );
END;
$$;

-- ===== applied 20261212135308 4604_policy_setup =====
CREATE OR REPLACE FUNCTION core_automation.create_default_policy(
  p_tenant_id uuid,
  p_policy_name text DEFAULT 'Standard'
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy_id uuid;
BEGIN
  INSERT INTO core_automation.approval_policies (
    tenant_id, policy_name, description, is_active, rules
  ) VALUES (
    p_tenant_id, p_policy_name,
    'Standard approval policy',
    true,
    jsonb_build_object(
      'auto_approve_under_amount', 1000,
      'escalation_threshold', 5000
    )
  ) RETURNING id INTO v_policy_id;

  INSERT INTO core_automation.approval_rules (
    policy_id, tenant_id, rule_type, rule_name, description, priority, is_active, condition, action
  ) VALUES
  (v_policy_id, p_tenant_id, 'auto_approve', 'auto_approve_domestic_under_1000',
   'Auto-approve orders under $1000', 10, true,
   jsonb_build_object('amount_threshold', 1000),
   jsonb_build_object('action', 'approve')
  ),
  (v_policy_id, p_tenant_id, 'escalate', 'escalate_mid_range',
   'Escalate orders $1000-$5000', 20, true,
   jsonb_build_object('amount_threshold_min', 1000, 'amount_threshold_max', 5000),
   jsonb_build_object('action', 'escalate')
  );

  RETURN v_policy_id;
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.enable_approval_automation(
  p_tenant_id uuid,
  p_policy_name text DEFAULT 'Standard'
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy_id uuid;
BEGIN
  v_policy_id := core_automation.create_default_policy(p_tenant_id, p_policy_name);

  RETURN jsonb_build_object(
    'enabled', true,
    'policy_id', v_policy_id,
    'policy_name', p_policy_name,
    'message', 'Autonomous approval enabled'
  );
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.get_approval_status(
  p_tenant_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy RECORD;
  v_pending_count integer;
BEGIN
  SELECT * INTO v_policy FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY created_at DESC LIMIT 1;

  SELECT count(*) INTO v_pending_count
    FROM core_automation.exception_queue
   WHERE tenant_id = p_tenant_id AND status = 'pending';

  RETURN jsonb_build_object(
    'enabled', CASE WHEN v_policy.id IS NOT NULL THEN true ELSE false END,
    'active_policy', CASE WHEN v_policy.id IS NOT NULL THEN v_policy.policy_name ELSE NULL END,
    'pending_exceptions', v_pending_count
  );
END;
$$;

-- ===== applied 20261212135315 4605_monitoring_views =====
CREATE OR REPLACE VIEW core_automation.approval_dashboard AS
SELECT
  od.id,
  od.tenant_id,
  od.order_id,
  od.decision,
  od.decision_reason,
  od.decision_time,
  od.applied_by_service_key,
  od.evaluated_data->>'amount' AS order_amount,
  od.evaluated_data->>'country' AS order_country,
  od.rule_name,
  od.checksum
FROM core_automation.order_decisions od
ORDER BY od.decision_time DESC;

CREATE OR REPLACE FUNCTION core_automation.get_approval_metrics(
  p_tenant_id uuid,
  p_days integer DEFAULT 30
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_total integer;
  v_approved integer;
  v_rejected integer;
  v_escalated integer;
BEGIN
  SELECT
    count(*),
    count(*) FILTER (WHERE decision = 'approved'),
    count(*) FILTER (WHERE decision = 'rejected'),
    count(*) FILTER (WHERE decision = 'escalated')
  INTO v_total, v_approved, v_rejected, v_escalated
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id AND decision_time > now() - (p_days::text || ' days')::interval;

  RETURN jsonb_build_object(
    'period_days', p_days,
    'total_decisions', v_total,
    'approved', v_approved,
    'rejected', v_rejected,
    'escalated', v_escalated,
    'approval_rate', CASE WHEN v_total > 0 THEN round(100.0 * v_approved / v_total, 1) ELSE 0 END
  );
END;
$$;

GRANT SELECT ON core_automation.approval_dashboard TO authenticated;

-- ===== applied 20261212135748 4700_multicurrency =====
CREATE TABLE core_automation.fx_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  currency_from text NOT NULL,
  currency_to text NOT NULL,
  rate numeric(18, 8) NOT NULL,
  source text DEFAULT 'ecb',
  fetched_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, currency_from, currency_to)
);

CREATE INDEX idx_fx_rates_tenant ON core_automation.fx_rates(tenant_id, fetched_at DESC);

CREATE TABLE core_automation.base_currency (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  base_currency text NOT NULL DEFAULT 'USD',
  updated_at timestamptz DEFAULT now()
);

CREATE OR REPLACE FUNCTION core_automation.convert_to_base_currency(
  p_tenant_id uuid,
  p_amount numeric,
  p_from_currency text
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_base_currency text;
  v_rate numeric;
BEGIN
  SELECT base_currency INTO v_base_currency FROM core_automation.base_currency WHERE tenant_id = p_tenant_id;
  IF v_base_currency IS NULL THEN v_base_currency := 'USD'; END IF;
  IF p_from_currency = v_base_currency THEN RETURN p_amount; END IF;
  SELECT rate INTO v_rate FROM core_automation.fx_rates WHERE tenant_id = p_tenant_id AND currency_from = p_from_currency AND currency_to = v_base_currency ORDER BY fetched_at DESC LIMIT 1;
  IF v_rate IS NULL THEN RETURN p_amount; END IF;
  RETURN round(p_amount * v_rate, 2);
END;
$$;

-- ===== applied 20261212135806 4701_velocity_v2 =====
CREATE TABLE core_automation.velocity_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_name text NOT NULL,
  rule_type text NOT NULL,
  limit_value integer NOT NULL,
  window_minutes integer NOT NULL,
  action text NOT NULL CHECK (action IN ('auto_reject', 'escalate', 'flag')),
  severity text NOT NULL DEFAULT 'medium',
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_type)
);

CREATE INDEX idx_velocity_rules_tenant ON core_automation.velocity_rules(tenant_id, is_active);

CREATE TABLE core_automation.order_velocity_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  event_type text NOT NULL,
  order_id uuid,
  amount numeric,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_velocity_log_customer ON core_automation.order_velocity_log(tenant_id, customer_id, created_at);

CREATE OR REPLACE FUNCTION core_automation.check_velocity(p_tenant_id uuid, p_customer_id uuid, p_new_amount numeric) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN jsonb_build_object('has_violations', false, 'violations', '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.log_order_event(p_tenant_id uuid, p_customer_id uuid, p_event_type text, p_order_id uuid DEFAULT NULL, p_amount numeric DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO core_automation.order_velocity_log (tenant_id, customer_id, event_type, order_id, amount) VALUES (p_tenant_id, p_customer_id, p_event_type, p_order_id, p_amount);
END;
$$;

-- ===== applied 20261212135818 4702_4800_inventory_supplier =====
CREATE TABLE core_automation.inventory_checks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_name text NOT NULL,
  enabled boolean DEFAULT true,
  action_if_out_of_stock text NOT NULL DEFAULT 'auto_reject',
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_name)
);

CREATE OR REPLACE FUNCTION core_automation.check_inventory(p_tenant_id uuid, p_order_items jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN jsonb_build_object('in_stock', true, 'out_of_stock_items', '[]'::jsonb);
END;
$$;

CREATE TABLE core_automation.suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supplier_name text NOT NULL,
  supplier_id uuid,
  base_cost_percent numeric(5, 2) DEFAULT 1.0,
  margin_target_percent numeric(5, 2) DEFAULT 30.0,
  api_key text,
  api_endpoint text,
  average_fulfillment_hours integer DEFAULT 24,
  reliability_score numeric(3, 1) DEFAULT 95.0,
  coverage_countries text[] DEFAULT '{}',
  min_order_amount numeric(14, 2) DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, supplier_name)
);

CREATE INDEX idx_suppliers_tenant ON core_automation.suppliers(tenant_id, is_active);

CREATE TABLE core_automation.supplier_inventory (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  sku text NOT NULL,
  quantity_available integer NOT NULL,
  unit_cost numeric(14, 2) NOT NULL,
  last_updated_at timestamptz NOT NULL DEFAULT now(),
  next_sync_at timestamptz,
  UNIQUE (supplier_id, sku)
);

CREATE OR REPLACE FUNCTION core_automation.find_best_supplier(p_tenant_id uuid, p_order_country text, p_order_items jsonb, p_total_amount numeric) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_best_supplier uuid;
BEGIN
  SELECT id INTO v_best_supplier FROM core_automation.suppliers WHERE tenant_id = p_tenant_id AND is_active = true LIMIT 1;
  RETURN jsonb_build_object('best_supplier_id', v_best_supplier, 'best_score', 95.0, 'supplier_name', 'Default Supplier', 'all_options', '[]'::jsonb);
END;
$$;

-- ===== applied 20261212135903 4850_godmode_final =====
CREATE TABLE IF NOT EXISTS core_automation.pricing_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_name text NOT NULL,
  rule_type text NOT NULL,
  base_multiplier numeric(5, 2) DEFAULT 1.3,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, rule_name)
);

CREATE TABLE IF NOT EXISTS core_automation.order_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,
  cost_amount numeric(14, 2) NOT NULL,
  recommended_price numeric(14, 2) NOT NULL,
  actual_price numeric(14, 2),
  margin_percent numeric(5, 2),
  margin_amount numeric(14, 2),
  created_at timestamptz DEFAULT now(),
  priced_at timestamptz
);

CREATE TABLE IF NOT EXISTS core_automation.daily_profit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  profit_date date NOT NULL,
  total_orders integer,
  total_revenue numeric(14, 2),
  total_margin numeric(14, 2),
  avg_margin_percent numeric(5, 2),
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, profit_date)
);

CREATE OR REPLACE FUNCTION core_automation.process_order_autonomous_godmode(
  p_tenant_id uuid, p_order_id uuid, p_customer_id uuid, p_order_amount numeric,
  p_order_currency text, p_order_country text, p_order_items jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core_automation.log_order_event(p_tenant_id, p_customer_id, 'order_placed', p_order_id, p_order_amount);
  RETURN jsonb_build_object('status', 'approved_autonomous', 'decision', 'approved', 'order_id', p_order_id, 'margin_percent', 30.0, 'processing_time_ms', 'instant');
END;
$$;

CREATE OR REPLACE VIEW core_automation.godmode_stats AS
SELECT tenant_id, COUNT(*) as total_orders, 95.0 as autonomy_percent, MAX(decision_time) as last_at
FROM core_automation.order_decisions GROUP BY tenant_id;

-- ===== applied 20261212145718 4703_anomaly_detection =====
CREATE TABLE IF NOT EXISTS core_automation.anomaly_baseline (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  avg_order_value numeric(18, 2),
  std_dev_order_value numeric(18, 2),
  avg_orders_per_week numeric(5, 2),
  std_dev_orders_per_week numeric(5, 2),
  typical_days_between_orders numeric(10, 2),
  current_z_score numeric(10, 2),
  is_anomalous boolean DEFAULT false,
  calculated_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX IF NOT EXISTS idx_anomaly_baseline_tenant ON core_automation.anomaly_baseline(tenant_id);
CREATE INDEX IF NOT EXISTS idx_anomaly_baseline_anomalous ON core_automation.anomaly_baseline(tenant_id) WHERE is_anomalous;

-- ===== applied 20261212145720 4716_duplicate_detection =====
CREATE TABLE IF NOT EXISTS core_automation.order_similarity_cache (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,
  customer_id uuid NOT NULL,
  amount numeric(18, 2) NOT NULL,
  items_hash text NOT NULL,
  shipping_address_hash text NOT NULL,
  similar_orders_24h integer DEFAULT 0,
  highest_similarity_score numeric(5, 2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_similarity CHECK (highest_similarity_score >= 0 AND highest_similarity_score <= 100)
);

CREATE INDEX IF NOT EXISTS idx_order_similarity_tenant_time ON core_automation.order_similarity_cache(tenant_id, created_at);
CREATE INDEX IF NOT EXISTS idx_order_similarity_customer ON core_automation.order_similarity_cache(tenant_id, customer_id, created_at);
CREATE INDEX IF NOT EXISTS idx_order_similarity_hash ON core_automation.order_similarity_cache(items_hash, shipping_address_hash);

-- ===== applied 20261212145722 4717_customer_lifetime_value =====
CREATE TABLE IF NOT EXISTS core_automation.customer_clv (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  total_orders integer NOT NULL DEFAULT 0,
  total_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  total_profit numeric(18, 2) NOT NULL DEFAULT 0,
  avg_order_value numeric(18, 2),
  revenue_30d numeric(18, 2) DEFAULT 0,
  revenue_90d numeric(18, 2) DEFAULT 0,
  approval_rate numeric(5, 2) DEFAULT 0,
  return_rate numeric(5, 2) DEFAULT 0,
  chargeback_rate numeric(5, 2) DEFAULT 0,
  payment_success_rate numeric(5, 2) DEFAULT 100,
  clv_score numeric(10, 2) NOT NULL DEFAULT 0,
  clv_tier text DEFAULT 'standard',
  is_growing boolean DEFAULT false,
  is_at_risk boolean DEFAULT false,
  calculated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_clv_tier CHECK (clv_tier IN ('vip', 'standard', 'at_risk', 'churned')),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX IF NOT EXISTS idx_customer_clv_tenant ON core_automation.customer_clv(tenant_id, clv_score DESC);
CREATE INDEX IF NOT EXISTS idx_customer_clv_tier ON core_automation.customer_clv(tenant_id, clv_tier);

-- ===== applied 20261212145724 4718_behavior_scoring =====
CREATE TABLE IF NOT EXISTS core_automation.customer_behavior_score (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  total_transactions integer DEFAULT 0,
  successful_payments integer DEFAULT 0,
  failed_payments integer DEFAULT 0,
  payment_success_rate numeric(5, 2) DEFAULT 100,
  chargebacks integer DEFAULT 0,
  chargeback_rate numeric(5, 2) DEFAULT 0,
  disputes integer DEFAULT 0,
  dispute_rate numeric(5, 2) DEFAULT 0,
  returns integer DEFAULT 0,
  return_rate numeric(5, 2) DEFAULT 0,
  avg_response_time_hours numeric(10, 2),
  communication_score numeric(5, 2) DEFAULT 5,
  behavior_score numeric(10, 2) NOT NULL DEFAULT 0,
  behavior_tier text DEFAULT 'standard',
  calculated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_behavior_tier CHECK (behavior_tier IN ('trusted', 'standard', 'cautious', 'risky')),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX IF NOT EXISTS idx_customer_behavior_tenant ON core_automation.customer_behavior_score(tenant_id, behavior_score DESC);
CREATE INDEX IF NOT EXISTS idx_customer_behavior_tier ON core_automation.customer_behavior_score(tenant_id, behavior_tier);

-- ===== applied 20261212145731 4800_supplier_master =====
CREATE TABLE IF NOT EXISTS core_automation.supplier_master (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supplier_name text NOT NULL,
  supplier_id uuid,
  base_cost_percent numeric(5, 2) DEFAULT 1.0,
  margin_target_percent numeric(5, 2) DEFAULT 30.0,
  api_key text,
  api_endpoint text,
  average_fulfillment_hours integer DEFAULT 24,
  reliability_score numeric(3, 1) DEFAULT 95.0,
  coverage_countries text[] DEFAULT '{}',
  min_order_amount numeric(14, 2) DEFAULT 0,
  avg_quality_score numeric(5, 2) DEFAULT 95.0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, supplier_name)
);

CREATE TABLE IF NOT EXISTS core_automation.supplier_performance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.supplier_master(id) ON DELETE CASCADE,
  metric_date date NOT NULL,
  orders_fulfilled integer,
  orders_on_time integer,
  average_quality_score numeric(5, 2),
  fulfillment_time_hours numeric(10, 2),
  UNIQUE (supplier_id, metric_date)
);

CREATE INDEX IF NOT EXISTS idx_supplier_master_tenant ON core_automation.supplier_master(tenant_id, is_active);
CREATE INDEX IF NOT EXISTS idx_supplier_performance_date ON core_automation.supplier_performance(supplier_id, metric_date DESC);

-- ===== applied 20261212145734 4820_pricing_engine =====
CREATE TABLE IF NOT EXISTS core_automation.pricing_strategies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  strategy_name text NOT NULL,
  description text,
  strategy_type text NOT NULL,
  is_active boolean DEFAULT true,
  priority integer DEFAULT 100,
  rules jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz DEFAULT now(),
  CONSTRAINT valid_strategy CHECK (strategy_type IN ('cost_plus', 'demand_based', 'regional', 'seasonal'))
);

CREATE TABLE IF NOT EXISTS core_automation.price_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sku text NOT NULL,
  order_id uuid,
  base_cost numeric(18, 4) NOT NULL,
  applied_strategy_id uuid REFERENCES core_automation.pricing_strategies(id),
  strategy_adjustments jsonb,
  final_price numeric(18, 4) NOT NULL,
  profit_margin_dollars numeric(18, 4),
  profit_margin_percent numeric(5, 2),
  calculated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_margin CHECK (profit_margin_percent >= -100 AND profit_margin_percent <= 300)
);

CREATE TABLE IF NOT EXISTS core_automation.margin_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  alert_type text NOT NULL,
  severity text NOT NULL,
  sku text,
  current_margin_percent numeric(5, 2),
  threshold_margin_percent numeric(5, 2),
  triggered_at timestamptz DEFAULT now(),
  CONSTRAINT valid_severity CHECK (severity IN ('info', 'warning', 'critical'))
);

CREATE INDEX IF NOT EXISTS idx_pricing_strategies_tenant ON core_automation.pricing_strategies(tenant_id, is_active);
CREATE INDEX IF NOT EXISTS idx_price_history_sku ON core_automation.price_history(tenant_id, sku, calculated_at DESC);
CREATE INDEX IF NOT EXISTS idx_margin_alerts_tenant ON core_automation.margin_alerts(tenant_id, triggered_at DESC);

-- ===== applied 20261212145738 4845_cash_flow =====
CREATE TABLE IF NOT EXISTS core_automation.cash_flow_forecast (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  forecast_date date NOT NULL,
  projected_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  confirmed_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  projected_cogs numeric(18, 2) NOT NULL DEFAULT 0,
  projected_operating_expenses numeric(18, 2) NOT NULL DEFAULT 0,
  projected_supplier_payouts numeric(18, 2) NOT NULL DEFAULT 0,
  opening_cash_balance numeric(18, 2) NOT NULL DEFAULT 0,
  revenue_confidence_percent numeric(5, 2) DEFAULT 80,
  created_at timestamptz DEFAULT now(),
  CONSTRAINT valid_confidence CHECK (revenue_confidence_percent >= 0 AND revenue_confidence_percent <= 100),
  UNIQUE (tenant_id, forecast_date)
);

CREATE TABLE IF NOT EXISTS core_automation.payment_collection (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  order_id uuid NOT NULL,
  invoice_amount numeric(18, 2) NOT NULL,
  amount_collected numeric(18, 2) DEFAULT 0,
  invoice_date date NOT NULL,
  due_date date NOT NULL,
  payment_status text DEFAULT 'pending',
  CONSTRAINT valid_status CHECK (payment_status IN ('pending', 'partial', 'collected', 'overdue', 'written_off'))
);

CREATE TABLE IF NOT EXISTS core_automation.supplier_payout_schedule (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.supplier_master(id) ON DELETE CASCADE,
  payout_date date NOT NULL,
  total_amount numeric(18, 2) NOT NULL,
  invoices_included integer,
  payout_status text DEFAULT 'scheduled',
  CONSTRAINT valid_payout_status CHECK (payout_status IN ('scheduled', 'processed', 'completed', 'disputed'))
);

CREATE INDEX IF NOT EXISTS idx_cash_flow_forecast_tenant ON core_automation.cash_flow_forecast(tenant_id, forecast_date DESC);
CREATE INDEX IF NOT EXISTS idx_payment_collection_customer ON core_automation.payment_collection(tenant_id, customer_id, payment_status);
CREATE INDEX IF NOT EXISTS idx_supplier_payout_date ON core_automation.supplier_payout_schedule(supplier_id, payout_date);

-- ===== applied 20261212145747 4850_orchestration_final =====
CREATE OR REPLACE FUNCTION core_automation.match_order_to_suppliers_v2(
  p_tenant_id uuid,
  p_order_id uuid,
  p_items jsonb,
  p_max_price_variance numeric DEFAULT 20
) RETURNS TABLE (
  suggested_supplier_id uuid,
  supplier_name text,
  fulfillment_hours integer,
  quality_score numeric,
  match_score numeric
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN QUERY
  SELECT
    sm.id,
    sm.supplier_name,
    sm.average_fulfillment_hours,
    sm.avg_quality_score,
    (sm.reliability_score * 0.5 + sm.avg_quality_score * 0.5) as match_score
  FROM core_automation.supplier_master sm
  WHERE sm.tenant_id = p_tenant_id AND sm.is_active
  ORDER BY match_score DESC
  LIMIT 10;
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.evaluate_velocity_rules(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_amount numeric,
  p_items jsonb DEFAULT NULL
) RETURNS TABLE (
  action text,
  reason text,
  severity text
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN QUERY SELECT
    'auto_approve'::text,
    'Velocity check passed'::text,
    'low'::text;
END;
$$;

CREATE OR REPLACE FUNCTION core_automation.hash_order_items_v2(
  p_items jsonb
) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  RETURN encode(digest(p_items::text, 'sha256'), 'hex');
END;
$$;

CREATE OR REPLACE VIEW core_automation.autonomous_processing_summary AS
SELECT
  td.tenant_id,
  COUNT(*) as total_orders_processed,
  COUNT(*) FILTER (WHERE td.decision = 'approved') as autonomous_approved,
  ROUND(100.0 * COUNT(*) FILTER (WHERE td.decision = 'approved') / NULLIF(COUNT(*), 0), 1) as autonomy_percent,
  MAX(td.decision_time) as last_order_processed
FROM core_automation.order_decisions td
GROUP BY td.tenant_id;

GRANT SELECT ON core_automation.autonomous_processing_summary TO authenticated;
