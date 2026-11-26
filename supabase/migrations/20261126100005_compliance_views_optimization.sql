-- Phase 4: Views and Performance Optimization
-- Migration 1830: Dashboard views, revenue tracking, and query optimization
-- Applied: 2026-11-26

-- View: Certificate dashboard data
CREATE OR REPLACE VIEW compliance_insurance.certificate_dashboard_view AS
SELECT
  cc.id as certificate_id,
  cc.tenant_id,
  cc.company_id,
  cc.country,
  cc.compliance_score,
  cc.issued_date,
  cc.expiry_date,
  cc.status,
  (cc.expiry_date - CURRENT_TIMESTAMP)::TEXT as days_until_expiry,
  (cc.expiry_date < CURRENT_TIMESTAMP) as is_expired,
  COUNT(DISTINCT cva.id) as verification_count,
  MAX(cva.verification_timestamp) as last_verified_date,
  COUNT(DISTINCT CASE WHEN cva.verification_result = 'verified' THEN cva.id END) as successful_verifications,
  COUNT(DISTINCT CASE WHEN cva.verification_result = 'forgery_attempt' THEN cva.id END) as forgery_attempts
FROM compliance_insurance.compliance_certificates cc
LEFT JOIN compliance_insurance.certificate_verification_audit cva ON cva.certificate_id = cc.id
GROUP BY cc.id, cc.tenant_id, cc.company_id, cc.country, cc.compliance_score, cc.issued_date, cc.expiry_date, cc.status;

-- View: Bank partnership revenue dashboard
CREATE OR REPLACE VIEW compliance_insurance.bank_revenue_dashboard_view AS
SELECT
  bp.id as bank_id,
  bp.bank_name,
  bp.bank_code,
  bp.revenue_share_percent,
  COUNT(DISTINCT bpt.id) as total_transactions,
  SUM(bpt.loan_amount) as total_loan_amount,
  SUM(bpt.getly_revenue_share) as total_revenue_earned,
  AVG(bpt.interest_earned) as avg_interest_earned,
  COUNT(DISTINCT CASE WHEN bpt.status = 'active' THEN bpt.id END) as active_loans,
  COUNT(DISTINCT CASE WHEN bpt.status = 'defaulted' THEN bpt.id END) as defaulted_loans,
  MAX(bpt.loan_date) as last_transaction_date,
  bp.total_loans_verified,
  bp.total_interest_earned
FROM compliance_insurance.bank_partnerships bp
LEFT JOIN compliance_insurance.bank_partnership_transactions bpt ON bpt.bank_id = bp.id
GROUP BY bp.id, bp.bank_name, bp.bank_code, bp.revenue_share_percent, bp.total_loans_verified, bp.total_interest_earned;

-- View: Insurance partnership revenue dashboard
CREATE OR REPLACE VIEW compliance_insurance.insurance_revenue_dashboard_view AS
SELECT
  ip.id as insurer_id,
  ip.insurance_name,
  ip.insurance_code,
  ip.premium_reduction_percent,
  ip.revenue_share_percent,
  COUNT(DISTINCT ipt.id) as total_policies,
  SUM(ipt.base_premium) as total_base_premiums,
  SUM(ipt.final_premium) as total_premiums_after_discount,
  SUM(ipt.getly_revenue_share) as total_revenue_earned,
  AVG(ipt.final_premium) as avg_premium,
  COUNT(DISTINCT CASE WHEN ipt.policy_status = 'active' THEN ipt.id END) as active_policies,
  COUNT(DISTINCT CASE WHEN ipt.policy_status = 'claimed' THEN ipt.id END) as claimed_policies,
  COUNT(DISTINCT ipt.company_id) as unique_companies,
  MAX(ipt.coverage_start_date) as latest_policy_date,
  ip.total_policies_issued,
  ip.total_premiums_earned
FROM compliance_insurance.insurance_partnerships ip
LEFT JOIN compliance_insurance.insurance_partnership_transactions ipt ON ipt.insurer_id = ip.id
GROUP BY ip.id, ip.insurance_name, ip.insurance_code, ip.premium_reduction_percent, ip.revenue_share_percent, ip.total_policies_issued, ip.total_premiums_earned;

-- View: Total revenue dashboard (banks + insurers)
CREATE OR REPLACE VIEW compliance_insurance.total_revenue_dashboard_view AS
SELECT
  CURRENT_DATE as report_date,
  (SELECT COALESCE(SUM(total_revenue_earned), 0) FROM compliance_insurance.bank_revenue_dashboard_view) as bank_revenue,
  (SELECT COALESCE(SUM(total_revenue_earned), 0) FROM compliance_insurance.insurance_revenue_dashboard_view) as insurance_revenue,
  (SELECT COALESCE(SUM(total_revenue_earned), 0) FROM compliance_insurance.bank_revenue_dashboard_view) +
  (SELECT COALESCE(SUM(total_revenue_earned), 0) FROM compliance_insurance.insurance_revenue_dashboard_view) as total_revenue,
  (SELECT COUNT(DISTINCT cc.id) FROM compliance_insurance.compliance_certificates cc WHERE cc.status = 'active') as active_certificates,
  (SELECT COUNT(DISTINCT cc.company_id) FROM compliance_insurance.compliance_certificates cc WHERE cc.status = 'active') as companies_with_active_certs;

-- View: Compliance score distribution
CREATE OR REPLACE VIEW compliance_insurance.compliance_score_distribution_view AS
SELECT
  CASE
    WHEN csh.score >= 90 THEN 'Excellent (90-100)'
    WHEN csh.score >= 80 THEN 'Good (80-89)'
    WHEN csh.score >= 70 THEN 'Satisfactory (70-79)'
    WHEN csh.score >= 60 THEN 'Fair (60-69)'
    ELSE 'Poor (0-59)'
  END as score_category,
  COUNT(DISTINCT csh.company_id) as company_count,
  AVG(csh.score) as avg_score,
  MIN(csh.score) as min_score,
  MAX(csh.score) as max_score
FROM compliance_insurance.compliance_score_history csh
GROUP BY score_category
ORDER BY MIN(csh.score) DESC;

-- View: Certificate renewal upcoming
CREATE OR REPLACE VIEW compliance_insurance.certificate_renewal_upcoming_view AS
SELECT
  cc.id as certificate_id,
  cc.company_id,
  cc.country,
  cc.compliance_score,
  cc.expiry_date,
  (cc.expiry_date - CURRENT_TIMESTAMP)::INTEGER as days_until_expiry,
  CASE
    WHEN (cc.expiry_date - CURRENT_TIMESTAMP)::INTEGER <= 7 THEN 'URGENT (0-7 days)'
    WHEN (cc.expiry_date - CURRENT_TIMESTAMP)::INTEGER <= 14 THEN 'HIGH (8-14 days)'
    WHEN (cc.expiry_date - CURRENT_TIMESTAMP)::INTEGER <= 30 THEN 'MEDIUM (15-30 days)'
    ELSE 'LOW (30+ days)'
  END as renewal_urgency
FROM compliance_insurance.compliance_certificates cc
WHERE cc.status = 'active' AND cc.expiry_date > CURRENT_TIMESTAMP
ORDER BY cc.expiry_date ASC;

-- Grant view permissions
GRANT SELECT ON compliance_insurance.certificate_dashboard_view TO authenticated;
GRANT SELECT ON compliance_insurance.bank_revenue_dashboard_view TO authenticated;
GRANT SELECT ON compliance_insurance.insurance_revenue_dashboard_view TO authenticated;
GRANT SELECT ON compliance_insurance.total_revenue_dashboard_view TO authenticated;
GRANT SELECT ON compliance_insurance.compliance_score_distribution_view TO authenticated;
GRANT SELECT ON compliance_insurance.certificate_renewal_upcoming_view TO authenticated;

-- Create indexes for performance optimization
CREATE INDEX idx_comp_certs_tenant_status ON compliance_insurance.compliance_certificates(tenant_id, status);
CREATE INDEX idx_comp_score_history_company_date ON compliance_insurance.compliance_score_history(company_id, audit_date DESC);
CREATE INDEX idx_bank_transactions_bank_date ON compliance_insurance.bank_partnership_transactions(bank_id, loan_date DESC);
CREATE INDEX idx_insurance_transactions_insurer_date ON compliance_insurance.insurance_partnership_transactions(insurer_id, coverage_start_date DESC);
CREATE INDEX idx_verification_audit_cert_result ON compliance_insurance.certificate_verification_audit(certificate_id, verification_result);

-- Analyze tables for query optimization
ANALYZE compliance_insurance.compliance_certificates;
ANALYZE compliance_insurance.compliance_score_history;
ANALYZE compliance_insurance.bank_partnerships;
ANALYZE compliance_insurance.insurance_partnerships;
