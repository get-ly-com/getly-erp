-- 4605: Approval Policy Setup & Management Functions
-- Utilities for creating, updating, and managing approval policies.
-- Includes pre-built policies that tenants can adopt.

-- Create a default approval policy for a tenant
CREATE OR REPLACE FUNCTION core_automation.create_default_policy(
  p_tenant_id uuid,
  p_policy_name text DEFAULT 'Standard'
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  -- Create policy
  INSERT INTO core_automation.approval_policies (
    tenant_id,
    policy_name,
    description,
    is_active,
    rules
  ) VALUES (
    p_tenant_id,
    p_policy_name,
    'Standard approval policy with domestic auto-approval for orders < $1000',
    true,
    jsonb_build_object(
      'auto_approve_under_amount', 1000,
      'auto_reject_flags', jsonb_build_array('fraud_detected', 'duplicate'),
      'escalation_threshold', 5000,
      'countries_whitelist', jsonb_build_array('AE', 'SA', 'KW', 'QA', 'BH', 'OM', 'US', 'GB')
    )
  ) RETURNING id INTO v_policy_id;

  -- Create default rules
  INSERT INTO core_automation.approval_rules (
    policy_id, tenant_id, rule_type, rule_name, description, priority, is_active, condition, action
  ) VALUES
  -- Rule 1: Auto-approve domestic orders under $1000
  (v_policy_id, p_tenant_id, 'auto_approve', 'auto_approve_domestic_under_1000',
   'Automatically approve orders from verified customers in whitelisted countries, under $1000',
   10, true,
   jsonb_build_object('amount_threshold', 1000, 'countries', jsonb_build_array('AE', 'SA', 'KW', 'QA', 'BH', 'OM')),
   jsonb_build_object('action', 'approve', 'create_invoice', true, 'send_confirmation', true)
  ),
  -- Rule 2: Escalate orders $1000-$5000
  (v_policy_id, p_tenant_id, 'escalate', 'escalate_mid_range',
   'Escalate orders $1000-$5000 for manager review',
   20, true,
   jsonb_build_object('amount_threshold_min', 1000, 'amount_threshold_max', 5000),
   jsonb_build_object('action', 'escalate', 'assign_to_role', 'manager')
  ),
  -- Rule 3: Reject orders over $5000 without special approval
  (v_policy_id, p_tenant_id, 'auto_reject', 'reject_high_value',
   'Reject orders > $5000 (require manual override)',
   30, true,
   jsonb_build_object('amount_threshold_min', 5000),
   jsonb_build_object('action', 'reject', 'reason', 'amount_exceeds_auto_approval_limit')
  ),
  -- Rule 4: Flag international orders (non-whitelist)
  (v_policy_id, p_tenant_id, 'flag', 'flag_international',
   'Flag orders from non-whitelisted countries for verification',
   15, true,
   jsonb_build_object('require_country_whitelist', true),
   jsonb_build_object('action', 'flag', 'reason', 'international_verification_needed')
  );

  RETURN v_policy_id;
END;
$$;

-- Enable autonomous approval for a tenant (creates policy if not exists)
CREATE OR REPLACE FUNCTION core_automation.enable_approval_automation(
  p_tenant_id uuid,
  p_policy_name text DEFAULT 'Standard'
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy_id uuid;
  v_exists boolean;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  -- Check if policy already exists
  SELECT EXISTS(
    SELECT 1 FROM core_automation.approval_policies
     WHERE tenant_id = p_tenant_id AND policy_name = p_policy_name
  ) INTO v_exists;

  IF v_exists THEN
    RAISE EXCEPTION 'Policy % already exists for this tenant', p_policy_name;
  END IF;

  v_policy_id := core_automation.create_default_policy(p_tenant_id, p_policy_name);

  RETURN jsonb_build_object(
    'enabled', true,
    'policy_id', v_policy_id,
    'policy_name', p_policy_name,
    'message', 'Autonomous approval enabled. Orders will now be processed automatically.'
  );
END;
$$;

-- Disable autonomous approval for a tenant
CREATE OR REPLACE FUNCTION core_automation.disable_approval_automation(
  p_tenant_id uuid,
  p_policy_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_updated integer;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  UPDATE core_automation.approval_policies
    SET is_active = false
   WHERE tenant_id = p_tenant_id AND (p_policy_id IS NULL OR id = p_policy_id)
   RETURNING id INTO v_updated;

  RETURN jsonb_build_object(
    'disabled', true,
    'policies_updated', v_updated,
    'message', 'Autonomous approval disabled. New orders will require manual processing.'
  );
END;
$$;

-- Get approval status for tenant
CREATE OR REPLACE FUNCTION core_automation.get_approval_status(
  p_tenant_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_policy RECORD;
  v_pending_count integer;
  v_approved_count integer;
  v_rejected_count integer;
  v_rule_count integer;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  SELECT * INTO v_policy FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active = true
   ORDER BY created_at DESC LIMIT 1;

  SELECT count(*) INTO v_rule_count FROM core_automation.approval_rules
   WHERE tenant_id = p_tenant_id AND is_active = true;

  SELECT count(*) FILTER (WHERE decision = 'approved') INTO v_approved_count
    FROM core_automation.order_decisions
   WHERE tenant_id = p_tenant_id AND decision_time > now() - '30 days'::interval;

  SELECT count(*) FILTER (WHERE decision = 'rejected') INTO v_rejected_count
    FROM core_automation.order_decisions
   WHERE tenant_id = p_tenant_id AND decision_time > now() - '30 days'::interval;

  SELECT count(*) FILTER (WHERE status = 'pending') INTO v_pending_count
    FROM core_automation.exception_queue
   WHERE tenant_id = p_tenant_id;

  RETURN jsonb_build_object(
    'enabled', CASE WHEN v_policy.id IS NOT NULL THEN true ELSE false END,
    'active_policy', CASE WHEN v_policy.id IS NOT NULL THEN v_policy.policy_name ELSE NULL END,
    'rule_count', v_rule_count,
    'recent_approved', v_approved_count,
    'recent_rejected', v_rejected_count,
    'pending_exceptions', v_pending_count
  );
END;
$$;

-- Audit: Get decision history for order
CREATE OR REPLACE FUNCTION core_automation.get_order_approval_history(
  p_tenant_id uuid,
  p_order_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_decisions jsonb;
  v_audits jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  SELECT coalesce(jsonb_agg(row_to_json(od)::jsonb ORDER BY od.decision_time DESC), '[]'::jsonb)
    INTO v_decisions
   FROM core_automation.order_decisions od
   WHERE od.tenant_id = p_tenant_id AND od.order_id = p_order_id;

  SELECT coalesce(jsonb_agg(row_to_json(da)::jsonb ORDER BY da.changed_at DESC), '[]'::jsonb)
    INTO v_audits
   FROM core_automation.decision_audits da
   WHERE da.tenant_id = p_tenant_id AND da.order_decision_id IN (
     SELECT id FROM core_automation.order_decisions
      WHERE tenant_id = p_tenant_id AND order_id = p_order_id
   );

  RETURN jsonb_build_object(
    'decisions', v_decisions,
    'audits', v_audits
  );
END;
$$;

-- Analytics: Approval metrics for dashboard
CREATE OR REPLACE FUNCTION core_automation.get_approval_metrics(
  p_tenant_id uuid,
  p_days integer DEFAULT 30
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_total integer;
  v_approved integer;
  v_rejected integer;
  v_escalated integer;
  v_flagged integer;
  v_avg_amount numeric;
  v_top_country text;
BEGIN
  PERFORM accounting.require_member(p_tenant_id);

  SELECT
    count(*),
    count(*) FILTER (WHERE decision = 'approved'),
    count(*) FILTER (WHERE decision = 'rejected'),
    count(*) FILTER (WHERE decision = 'escalated'),
    count(*) FILTER (WHERE decision = 'flagged'),
    avg((evaluated_data->>'amount')::numeric),
    mode() WITHIN GROUP (ORDER BY evaluated_data->>'country')
  INTO v_total, v_approved, v_rejected, v_escalated, v_flagged, v_avg_amount, v_top_country
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id AND decision_time > now() - (p_days::text || ' days')::interval;

  RETURN jsonb_build_object(
    'period_days', p_days,
    'total_decisions', v_total,
    'approved', v_approved,
    'rejected', v_rejected,
    'escalated', v_escalated,
    'flagged', v_flagged,
    'approval_rate', CASE WHEN v_total > 0 THEN round(100.0 * v_approved / v_total, 1) ELSE 0 END,
    'average_order_amount', round(v_avg_amount::numeric, 2),
    'top_country', v_top_country
  );
END;
$$;

COMMENT ON FUNCTION core_automation.create_default_policy IS 'Creates a standard approval policy with pre-configured rules suitable for most businesses.';
COMMENT ON FUNCTION core_automation.enable_approval_automation IS 'Enables autonomous order approval for a tenant. Creates default policy if none exists.';
COMMENT ON FUNCTION core_automation.disable_approval_automation IS 'Disables autonomous approval; orders revert to manual processing.';
COMMENT ON FUNCTION core_automation.get_approval_status IS 'Returns current approval automation status and 30-day metrics.';
COMMENT ON FUNCTION core_automation.get_order_approval_history IS 'Returns full decision and audit history for a specific order.';
COMMENT ON FUNCTION core_automation.get_approval_metrics IS 'Returns approval analytics: approval rates, top countries, average amounts, etc.';
