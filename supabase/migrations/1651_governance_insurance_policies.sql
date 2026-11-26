-- Phase 4: Governance Insurance Policies
-- Migration 1651: Foundation for outcome-based insurance contracts

CREATE SCHEMA IF NOT EXISTS governance;

CREATE TABLE governance.compliance_insurance_policies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_name text NOT NULL,
  pricing_tier text NOT NULL CHECK (pricing_tier IN ('Passive', 'Active', 'Enterprise')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'expired', 'draft')),
  coverage_amount numeric(15,2) NOT NULL,
  base_monthly_rate numeric(10,2) NOT NULL,
  violation_prevention_rate numeric(5,2) NOT NULL DEFAULT 100.00, -- per violation prevented
  audit_savings_percent numeric(5,2) NOT NULL DEFAULT 20.00, -- % of audit costs saved
  penalty_avoidance_percent numeric(5,2) NOT NULL DEFAULT 5.00, -- % of penalties avoided (Active/Enterprise)
  coverage_start_date date NOT NULL DEFAULT CURRENT_DATE,
  coverage_end_date date,
  total_violations_prevented int DEFAULT 0,
  total_penalties_prevented numeric(15,2) DEFAULT 0,
  total_audit_savings numeric(15,2) DEFAULT 0,
  total_revenue_accrued numeric(15,2) DEFAULT 0,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  UNIQUE(tenant_id, company_id, policy_name)
);

CREATE INDEX idx_insurance_policies_tenant_company ON governance.compliance_insurance_policies(tenant_id, company_id);
CREATE INDEX idx_insurance_policies_status ON governance.compliance_insurance_policies(status);
CREATE INDEX idx_insurance_policies_tier ON governance.compliance_insurance_policies(pricing_tier);

-- RPC: Create insurance policy
CREATE OR REPLACE FUNCTION rpc_create_insurance_policy(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_name text,
  p_pricing_tier text,
  p_coverage_amount numeric
) RETURNS json AS $$
DECLARE
  v_base_rate numeric;
  v_violation_rate numeric;
  v_audit_savings numeric;
  v_penalty_avoidance numeric;
  v_policy_id uuid;
BEGIN
  -- Determine rates based on tier
  CASE p_pricing_tier
    WHEN 'Passive' THEN
      v_base_rate := 5000.00;
      v_violation_rate := 100.00;
      v_audit_savings := 0.00;
      v_penalty_avoidance := 0.00;
    WHEN 'Active' THEN
      v_base_rate := 20000.00;
      v_violation_rate := 150.00;
      v_audit_savings := 20.00;
      v_penalty_avoidance := 5.00;
    WHEN 'Enterprise' THEN
      v_base_rate := 50000.00;
      v_violation_rate := 200.00;
      v_audit_savings := 30.00;
      v_penalty_avoidance := 15.00;
    ELSE
      RAISE EXCEPTION 'Invalid pricing tier: %', p_pricing_tier;
  END CASE;

  INSERT INTO governance.compliance_insurance_policies (
    tenant_id,
    company_id,
    policy_name,
    pricing_tier,
    coverage_amount,
    base_monthly_rate,
    violation_prevention_rate,
    audit_savings_percent,
    penalty_avoidance_percent,
    created_by
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_name,
    p_pricing_tier,
    p_coverage_amount,
    v_base_rate,
    v_violation_rate,
    v_audit_savings,
    v_penalty_avoidance,
    auth.uid()
  )
  RETURNING id INTO v_policy_id;

  RETURN json_build_object(
    'policy_id', v_policy_id,
    'status', 'created',
    'tier', p_pricing_tier,
    'base_monthly_rate', v_base_rate,
    'timestamp', now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_create_insurance_policy TO authenticated;
