-- Migration 1657: Policy settlement tracking & audit trail

CREATE TABLE governance.policy_settlement_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  settlement_period_start date NOT NULL,
  settlement_period_end date NOT NULL,
  total_base_charges numeric(15,2) NOT NULL,
  total_outcome_charges numeric(15,2) NOT NULL,
  total_adjustments numeric(15,2) DEFAULT 0,
  total_credits numeric(15,2) DEFAULT 0,
  net_charge numeric(15,2) NOT NULL,
  paid_amount numeric(15,2) DEFAULT 0,
  balance_due numeric(15,2) NOT NULL,
  settlement_date date,
  payment_reference text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'settled', 'partial', 'disputed', 'reversed')),
  notes text,
  created_at timestamp DEFAULT now(),
  settled_at timestamp,
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  CHECK (settlement_period_end > settlement_period_start),
  UNIQUE(policy_id, settlement_period_start, settlement_period_end)
);

CREATE INDEX idx_settlement_policy ON governance.policy_settlement_records(policy_id);
CREATE INDEX idx_settlement_status ON governance.policy_settlement_records(status);

-- Audit trail for policy changes
CREATE TABLE governance.policy_audit_trail (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  action_type text NOT NULL CHECK (action_type IN ('created', 'updated', 'suspended', 'resumed', 'expired', 'claim_filed', 'claim_approved', 'claim_denied')),
  change_description text,
  previous_value jsonb,
  new_value jsonb,
  actor_id uuid REFERENCES auth.users(id),
  actor_email text,
  change_reason text,
  created_at timestamp DEFAULT now()
);

CREATE INDEX idx_audit_policy ON governance.policy_audit_trail(policy_id);
CREATE INDEX idx_audit_action ON governance.policy_audit_trail(action_type);
CREATE INDEX idx_audit_created ON governance.policy_audit_trail(created_at);

-- RPC: Create settlement record
CREATE OR REPLACE FUNCTION rpc_create_settlement_record(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_id uuid,
  p_period_start date,
  p_period_end date
) RETURNS json AS $$
DECLARE
  v_base_total numeric;
  v_outcome_total numeric;
  v_net_charge numeric;
  v_settlement_id uuid;
BEGIN
  -- Sum all base charges for period
  SELECT COALESCE(SUM(base_charge), 0)
  INTO v_base_total
  FROM governance.revenue_calculation_logs
  WHERE policy_id = p_policy_id
    AND billing_month BETWEEN p_period_start AND p_period_end
    AND status IN ('invoiced', 'charged', 'paid');

  -- Sum all outcome charges for period
  SELECT COALESCE(SUM(violation_charge + penalty_charge + audit_savings_charge + ecosystem_charge), 0)
  INTO v_outcome_total
  FROM governance.revenue_calculation_logs
  WHERE policy_id = p_policy_id
    AND billing_month BETWEEN p_period_start AND p_period_end
    AND status IN ('invoiced', 'charged', 'paid');

  v_net_charge := v_base_total + v_outcome_total;

  INSERT INTO governance.policy_settlement_records (
    tenant_id,
    company_id,
    policy_id,
    settlement_period_start,
    settlement_period_end,
    total_base_charges,
    total_outcome_charges,
    net_charge,
    balance_due,
    status
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_id,
    p_period_start,
    p_period_end,
    v_base_total,
    v_outcome_total,
    v_net_charge,
    v_net_charge,
    'pending'
  )
  RETURNING id INTO v_settlement_id;

  -- Log audit trail
  INSERT INTO governance.policy_audit_trail (
    tenant_id,
    policy_id,
    action_type,
    change_description,
    new_value,
    actor_id,
    change_reason
  ) VALUES (
    p_tenant,
    p_policy_id,
    'claim_filed',
    'Settlement created for period',
    json_build_object(
      'settlement_id', v_settlement_id,
      'base_charges', v_base_total,
      'outcome_charges', v_outcome_total,
      'total', v_net_charge
    ),
    auth.uid(),
    'Monthly settlement'
  );

  RETURN json_build_object(
    'settlement_id', v_settlement_id,
    'base_charges', v_base_total,
    'outcome_charges', v_outcome_total,
    'net_charge', v_net_charge,
    'status', 'pending'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_create_settlement_record TO authenticated;

-- RPC: Log policy audit event
CREATE OR REPLACE FUNCTION rpc_log_policy_audit(
  p_tenant uuid,
  p_policy_id uuid,
  p_action text,
  p_description text,
  p_previous_value jsonb DEFAULT NULL,
  p_new_value jsonb DEFAULT NULL,
  p_reason text DEFAULT NULL
) RETURNS uuid AS $$
DECLARE
  v_actor_email text;
  v_audit_id uuid;
BEGIN
  -- Get actor email
  SELECT email INTO v_actor_email FROM auth.users WHERE id = auth.uid();

  INSERT INTO governance.policy_audit_trail (
    tenant_id,
    policy_id,
    action_type,
    change_description,
    previous_value,
    new_value,
    actor_id,
    actor_email,
    change_reason
  ) VALUES (
    p_tenant,
    p_policy_id,
    p_action,
    p_description,
    p_previous_value,
    p_new_value,
    auth.uid(),
    v_actor_email,
    p_reason
  )
  RETURNING id INTO v_audit_id;

  RETURN v_audit_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_log_policy_audit TO authenticated;
