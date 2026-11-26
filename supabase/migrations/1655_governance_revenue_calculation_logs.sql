-- Migration 1655: Revenue calculation logs & billing settlement

CREATE TABLE governance.revenue_calculation_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  billing_month date NOT NULL,
  base_charge numeric(15,2) NOT NULL,
  violation_charge numeric(15,2) NOT NULL DEFAULT 0,
  penalty_charge numeric(15,2) NOT NULL DEFAULT 0,
  audit_savings_charge numeric(15,2) NOT NULL DEFAULT 0,
  ecosystem_charge numeric(15,2) NOT NULL DEFAULT 0,
  total_charge numeric(15,2) NOT NULL,
  discount_amount numeric(15,2) DEFAULT 0,
  final_charge numeric(15,2) NOT NULL,
  stripe_invoice_id text,
  stripe_charge_id text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'invoiced', 'charged', 'paid', 'failed', 'disputed')),
  charge_date timestamp,
  payment_date timestamp,
  dispute_reason text,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  UNIQUE(policy_id, billing_month)
);

CREATE INDEX idx_revenue_logs_policy ON governance.revenue_calculation_logs(policy_id);
CREATE INDEX idx_revenue_logs_status ON governance.revenue_calculation_logs(status);
CREATE INDEX idx_revenue_logs_billing_month ON governance.revenue_calculation_logs(billing_month);

-- Materialized view for monthly revenue aggregation
CREATE MATERIALIZED VIEW governance.monthly_revenue_summary AS
SELECT
  tenant_id,
  DATE_TRUNC('month', billing_month)::date as month,
  COUNT(DISTINCT company_id) as companies,
  SUM(base_charge) as total_base_charge,
  SUM(violation_charge) as total_violation_charge,
  SUM(penalty_charge) as total_penalty_charge,
  SUM(audit_savings_charge) as total_audit_charge,
  SUM(ecosystem_charge) as total_ecosystem_charge,
  SUM(total_charge) as total_gross_charge,
  SUM(discount_amount) as total_discount,
  SUM(final_charge) as total_net_charge,
  COUNT(CASE WHEN status = 'paid' THEN 1 END) as paid_invoices,
  COUNT(CASE WHEN status = 'failed' THEN 1 END) as failed_invoices
FROM governance.revenue_calculation_logs
GROUP BY tenant_id, DATE_TRUNC('month', billing_month);

CREATE INDEX idx_revenue_summary_month ON governance.monthly_revenue_summary(month);

-- RPC: Calculate and log monthly revenue
CREATE OR REPLACE FUNCTION rpc_calculate_monthly_revenue(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_id uuid,
  p_billing_month date
) RETURNS json AS $$
DECLARE
  v_metrics governance.outcome_pricing_metrics%ROWTYPE;
  v_policy governance.compliance_insurance_policies%ROWTYPE;
  v_period_start date;
  v_period_end date;
  v_log_id uuid;
BEGIN
  v_period_start := date_trunc('month', p_billing_month)::date;
  v_period_end := (date_trunc('month', p_billing_month) + interval '1 month')::date - interval '1 day';

  -- Get policy
  SELECT * INTO v_policy
  FROM governance.compliance_insurance_policies
  WHERE id = p_policy_id AND tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Policy not found';
  END IF;

  -- Get or calculate metrics for the period
  SELECT * INTO v_metrics
  FROM governance.outcome_pricing_metrics
  WHERE policy_id = p_policy_id
    AND billing_period_start = v_period_start
    AND billing_period_end = v_period_end;

  IF NOT FOUND THEN
    -- Calculate new metrics
    PERFORM rpc_calculate_outcome_pricing(p_tenant, p_company_id, p_policy_id, v_period_start, v_period_end);
    SELECT * INTO v_metrics
    FROM governance.outcome_pricing_metrics
    WHERE policy_id = p_policy_id
      AND billing_period_start = v_period_start
      AND billing_period_end = v_period_end;
  END IF;

  -- Create revenue log
  INSERT INTO governance.revenue_calculation_logs (
    tenant_id,
    company_id,
    policy_id,
    billing_month,
    base_charge,
    violation_charge,
    penalty_charge,
    audit_savings_charge,
    ecosystem_charge,
    total_charge,
    final_charge,
    status
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_id,
    p_billing_month,
    v_metrics.base_monthly_rate,
    v_metrics.violations_revenue,
    v_metrics.penalties_revenue,
    v_metrics.audit_savings_revenue,
    COALESCE(v_metrics.ecosystem_revenue, 0),
    v_metrics.total_monthly_revenue,
    v_metrics.total_monthly_revenue,
    'pending'
  )
  RETURNING id INTO v_log_id;

  -- Update policy accrued revenue
  UPDATE governance.compliance_insurance_policies
  SET total_revenue_accrued = total_revenue_accrued + v_metrics.total_monthly_revenue
  WHERE id = p_policy_id;

  RETURN json_build_object(
    'log_id', v_log_id,
    'billing_month', p_billing_month,
    'base_charge', v_metrics.base_monthly_rate,
    'violations_charge', v_metrics.violations_revenue,
    'penalties_charge', v_metrics.penalties_revenue,
    'audit_charge', v_metrics.audit_savings_revenue,
    'total_charge', v_metrics.total_monthly_revenue,
    'status', 'pending'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_calculate_monthly_revenue TO authenticated;
