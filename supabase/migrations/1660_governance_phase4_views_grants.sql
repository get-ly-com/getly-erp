-- Migration 1660: Phase 4 views, grants, and performance optimization

-- View: Insurance policy dashboard data
CREATE OR REPLACE VIEW governance.policy_dashboard_view AS
SELECT
  cp.id as policy_id,
  cp.tenant_id,
  cp.company_id,
  cp.policy_name,
  cp.pricing_tier,
  cp.status,
  cp.base_monthly_rate,
  cp.coverage_amount,
  cp.total_violations_prevented,
  cp.total_penalties_prevented,
  cp.total_audit_savings,
  cp.total_revenue_accrued,
  cp.coverage_start_date,
  cp.coverage_end_date,
  COUNT(DISTINCT rcl.id) as months_billed,
  SUM(rcl.total_charge) as total_charged,
  AVG(rcl.total_charge) as avg_monthly_charge,
  COUNT(DISTINCT ct.id) as tokens_issued,
  COUNT(DISTINCT ppr.id) as penalties_prevented_count,
  COUNT(DISTINCT ic.id) as claims_submitted,
  COUNT(DISTINCT CASE WHEN ic.status = 'approved' THEN ic.id END) as claims_approved
FROM governance.compliance_insurance_policies cp
LEFT JOIN governance.revenue_calculation_logs rcl ON rcl.policy_id = cp.id
LEFT JOIN governance.compliance_tokens ct ON ct.policy_id = cp.id
LEFT JOIN governance.penalty_prevention_records ppr ON ppr.policy_id = cp.id
LEFT JOIN governance.insurance_claims ic ON ic.policy_id = cp.id
GROUP BY cp.id, cp.tenant_id, cp.company_id;

-- View: Revenue summary by tier
CREATE OR REPLACE VIEW governance.revenue_by_tier_view AS
SELECT
  cp.pricing_tier,
  COUNT(DISTINCT cp.id) as policy_count,
  COUNT(DISTINCT cp.company_id) as company_count,
  SUM(cp.base_monthly_rate) as total_base_rate,
  SUM(cp.total_revenue_accrued) as total_revenue,
  AVG(cp.total_revenue_accrued) as avg_revenue_per_policy,
  SUM(cp.total_penalties_prevented) as total_penalties_prevented,
  SUM(cp.total_violations_prevented) as total_violations_prevented
FROM governance.compliance_insurance_policies cp
WHERE cp.status = 'active'
GROUP BY cp.pricing_tier;

-- View: Token performance metrics
CREATE OR REPLACE VIEW governance.token_performance_view AS
SELECT
  ct.token_type,
  COUNT(ct.id) as tokens_issued,
  COUNT(DISTINCT ts.id) as tokens_sold,
  SUM(ts.total_sale_amount) as total_token_revenue,
  SUM(ts.verification_count) as total_verifications,
  AVG(ts.verification_count) as avg_verifications_per_token,
  COUNT(DISTINCT ts.buyer_company_id) as unique_buyers
FROM governance.compliance_tokens ct
LEFT JOIN governance.token_sales ts ON ts.token_id = ct.id
WHERE ct.valid_until >= CURRENT_DATE
GROUP BY ct.token_type;

-- View: Claims summary
CREATE OR REPLACE VIEW governance.claims_summary_view AS
SELECT
  cp.pricing_tier,
  ic.claim_type,
  COUNT(ic.id) as claim_count,
  SUM(CASE WHEN ic.status = 'approved' THEN 1 ELSE 0 END) as approved_count,
  SUM(CASE WHEN ic.status = 'denied' THEN 1 ELSE 0 END) as denied_count,
  AVG(CASE WHEN ic.status = 'approved' THEN ic.approved_amount ELSE NULL END) as avg_approved_amount,
  SUM(CASE WHEN ic.status = 'approved' THEN ic.approved_amount ELSE 0 END) as total_approved
FROM governance.insurance_claims ic
JOIN governance.compliance_insurance_policies cp ON cp.id = ic.policy_id
GROUP BY cp.pricing_tier, ic.claim_type;

-- Grant permissions
GRANT SELECT ON governance.policy_dashboard_view TO authenticated;
GRANT SELECT ON governance.revenue_by_tier_view TO authenticated;
GRANT SELECT ON governance.token_performance_view TO authenticated;
GRANT SELECT ON governance.claims_summary_view TO authenticated;
GRANT SELECT ON governance.monthly_revenue_summary TO authenticated;

-- Policy level grants (tenant isolation)
GRANT SELECT ON governance.compliance_insurance_policies TO authenticated;
GRANT SELECT ON governance.penalty_prevention_records TO authenticated;
GRANT SELECT ON governance.compliance_tokens TO authenticated;
GRANT SELECT ON governance.token_sales TO authenticated;
GRANT SELECT ON governance.revenue_calculation_logs TO authenticated;
GRANT SELECT ON governance.policy_settlement_records TO authenticated;
GRANT SELECT ON governance.policy_audit_trail TO authenticated;
GRANT SELECT ON governance.insurance_claims TO authenticated;

-- RPC for revenue report generation
CREATE OR REPLACE FUNCTION rpc_generate_revenue_report(
  p_tenant uuid,
  p_start_month date,
  p_end_month date
) RETURNS json AS $$
DECLARE
  v_base_revenue numeric;
  v_outcome_revenue numeric;
  v_token_revenue numeric;
  v_total_revenue numeric;
  v_policy_count int;
BEGIN
  -- Base revenue from monthly charges
  SELECT COALESCE(SUM(base_monthly_rate * 12), 0)
  INTO v_base_revenue
  FROM governance.compliance_insurance_policies
  WHERE tenant_id = p_tenant
    AND coverage_start_date <= p_end_month
    AND (coverage_end_date IS NULL OR coverage_end_date >= p_start_month);

  -- Outcome revenue from violations, penalties, audits
  SELECT COALESCE(SUM(opm.total_outcome_revenue), 0)
  INTO v_outcome_revenue
  FROM governance.outcome_pricing_metrics opm
  JOIN governance.compliance_insurance_policies cp ON cp.id = opm.policy_id
  WHERE cp.tenant_id = p_tenant
    AND opm.billing_period_start >= p_start_month
    AND opm.billing_period_end <= p_end_month;

  -- Token sales revenue
  SELECT COALESCE(SUM(ts.total_sale_amount), 0)
  INTO v_token_revenue
  FROM governance.token_sales ts
  JOIN governance.compliance_tokens ct ON ct.id = ts.token_id
  WHERE ct.tenant_id = p_tenant
    AND ts.sale_date >= p_start_month
    AND ts.sale_date <= p_end_month;

  -- Policy count
  SELECT COUNT(DISTINCT id)
  INTO v_policy_count
  FROM governance.compliance_insurance_policies
  WHERE tenant_id = p_tenant AND status = 'active';

  v_total_revenue := v_base_revenue + v_outcome_revenue + v_token_revenue;

  RETURN json_build_object(
    'period', json_build_object('start', p_start_month, 'end', p_end_month),
    'base_revenue', v_base_revenue,
    'outcome_revenue', v_outcome_revenue,
    'token_revenue', v_token_revenue,
    'total_revenue', v_total_revenue,
    'active_policies', v_policy_count,
    'revenue_per_policy', CASE WHEN v_policy_count > 0 THEN v_total_revenue / v_policy_count ELSE 0 END
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_generate_revenue_report TO authenticated;

-- Create materialized view for performance
CREATE MATERIALIZED VIEW governance.policy_performance_summary AS
SELECT
  cp.id as policy_id,
  cp.tenant_id,
  cp.company_id,
  cp.pricing_tier,
  cp.total_revenue_accrued,
  cp.total_violations_prevented,
  cp.total_penalties_prevented,
  (cp.total_revenue_accrued / NULLIF(cp.base_monthly_rate, 0)) as revenue_multiple,
  CASE
    WHEN cp.total_violations_prevented > 100 THEN 'high_value'
    WHEN cp.total_violations_prevented > 50 THEN 'medium_value'
    ELSE 'low_value'
  END as value_tier
FROM governance.compliance_insurance_policies cp
WHERE cp.status = 'active';

CREATE INDEX idx_performance_summary_tier ON governance.policy_performance_summary(value_tier);

-- Done
REFRESH MATERIALIZED VIEW governance.policy_performance_summary;
