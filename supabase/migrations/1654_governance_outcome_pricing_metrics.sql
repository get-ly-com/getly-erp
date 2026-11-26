-- Migration 1654: Outcome pricing metrics & revenue calculation

CREATE TABLE governance.outcome_pricing_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  billing_period_start date NOT NULL,
  billing_period_end date NOT NULL,
  base_monthly_rate numeric(15,2) NOT NULL,
  violations_prevented int NOT NULL DEFAULT 0,
  violations_revenue numeric(15,2) DEFAULT 0,
  audit_savings_amount numeric(15,2) DEFAULT 0,
  audit_savings_revenue numeric(15,2) DEFAULT 0,
  penalties_prevented numeric(15,2) DEFAULT 0,
  penalties_revenue numeric(15,2) DEFAULT 0,
  ecosystem_savings numeric(15,2) DEFAULT 0,
  ecosystem_revenue numeric(15,2) DEFAULT 0,
  total_outcome_revenue numeric(15,2) DEFAULT 0,
  total_monthly_revenue numeric(15,2) DEFAULT 0, -- base + outcome
  discount_applied numeric(5,2) DEFAULT 0, -- % discount if any
  adjustment_reason text,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'calculated', 'billed', 'paid')),
  created_at timestamp DEFAULT now(),
  calculated_at timestamp,
  billed_at timestamp,
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  CHECK (billing_period_end > billing_period_start),
  UNIQUE(policy_id, billing_period_start, billing_period_end)
);

CREATE INDEX idx_outcome_metrics_policy ON governance.outcome_pricing_metrics(policy_id);
CREATE INDEX idx_outcome_metrics_period ON governance.outcome_pricing_metrics(billing_period_start, billing_period_end);
CREATE INDEX idx_outcome_metrics_status ON governance.outcome_pricing_metrics(status);

-- RPC: Calculate outcome-based revenue for a period
CREATE OR REPLACE FUNCTION rpc_calculate_outcome_pricing(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_id uuid,
  p_billing_period_start date,
  p_billing_period_end date
) RETURNS json AS $$
DECLARE
  v_policy governance.compliance_insurance_policies%ROWTYPE;
  v_violations_count int;
  v_penalties_total numeric;
  v_audit_savings numeric;
  v_violations_revenue numeric;
  v_penalties_revenue numeric;
  v_audit_revenue numeric;
  v_total_outcome numeric;
  v_total_revenue numeric;
  v_metrics_id uuid;
BEGIN
  -- Get policy
  SELECT * INTO v_policy
  FROM governance.compliance_insurance_policies
  WHERE id = p_policy_id AND tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Policy not found';
  END IF;

  -- Count violations prevented in period
  SELECT COALESCE(SUM(CASE WHEN prevented_at BETWEEN p_billing_period_start AND p_billing_period_end THEN 1 ELSE 0 END), 0)
  INTO v_violations_count
  FROM governance.penalty_prevention_records
  WHERE policy_id = p_policy_id AND prevention_method = 'predictive_model';

  -- Calculate violations revenue
  v_violations_revenue := v_violations_count * v_policy.violation_prevention_rate;

  -- Get penalties prevented in period
  SELECT COALESCE(SUM(prevented_amount), 0)
  INTO v_penalties_total
  FROM governance.penalty_prevention_records
  WHERE policy_id = p_policy_id AND prevented_at BETWEEN p_billing_period_start AND p_billing_period_end;

  -- Calculate penalties revenue (based on tier percentage)
  v_penalties_revenue := v_penalties_total * (v_policy.penalty_avoidance_percent / 100.0);

  -- Estimate audit savings (assume 85% audit cost reduction, typical is $500K per audit)
  v_audit_savings := 500000.00 * 0.85; -- Full audit savings
  v_audit_revenue := v_audit_savings * (v_policy.audit_savings_percent / 100.0);

  -- Calculate total outcome revenue
  v_total_outcome := v_violations_revenue + v_penalties_revenue + v_audit_revenue;

  -- Total revenue: base + outcome
  v_total_revenue := v_policy.base_monthly_rate + v_total_outcome;

  -- Create or update metrics record
  INSERT INTO governance.outcome_pricing_metrics (
    tenant_id,
    company_id,
    policy_id,
    billing_period_start,
    billing_period_end,
    base_monthly_rate,
    violations_prevented,
    violations_revenue,
    penalties_prevented,
    penalties_revenue,
    audit_savings_amount,
    audit_savings_revenue,
    total_outcome_revenue,
    total_monthly_revenue,
    status,
    calculated_at
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_id,
    p_billing_period_start,
    p_billing_period_end,
    v_policy.base_monthly_rate,
    v_violations_count,
    v_violations_revenue,
    v_penalties_total,
    v_penalties_revenue,
    v_audit_savings,
    v_audit_revenue,
    v_total_outcome,
    v_total_revenue,
    'calculated',
    now()
  )
  ON CONFLICT (policy_id, billing_period_start, billing_period_end)
  DO UPDATE SET
    violations_prevented = EXCLUDED.violations_prevented,
    violations_revenue = EXCLUDED.violations_revenue,
    penalties_prevented = EXCLUDED.penalties_prevented,
    penalties_revenue = EXCLUDED.penalties_revenue,
    audit_savings_revenue = EXCLUDED.audit_savings_revenue,
    total_outcome_revenue = EXCLUDED.total_outcome_revenue,
    total_monthly_revenue = EXCLUDED.total_monthly_revenue,
    calculated_at = now()
  RETURNING id INTO v_metrics_id;

  RETURN json_build_object(
    'metrics_id', v_metrics_id,
    'base_rate', v_policy.base_monthly_rate,
    'violations_prevented', v_violations_count,
    'violations_revenue', v_violations_revenue,
    'penalties_prevented', v_penalties_total,
    'penalties_revenue', v_penalties_revenue,
    'audit_savings_revenue', v_audit_revenue,
    'total_outcome_revenue', v_total_outcome,
    'total_monthly_revenue', v_total_revenue,
    'period', json_build_object('start', p_billing_period_start, 'end', p_billing_period_end)
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_calculate_outcome_pricing TO authenticated;
