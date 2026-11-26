-- Migration 3255: RPC Function - Detect Tax Compliance Violations

CREATE OR REPLACE FUNCTION payroll_tax.detect_tax_compliance_violations(
  p_company_id UUID,
  p_country_id TEXT
)
RETURNS TABLE(violation_count INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_violation_count INTEGER := 0;
  v_rule RECORD;
  v_audit_record RECORD;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate company
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_company_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Company not found in tenant';
  END IF;

  -- Check for violations against country rules
  FOR v_rule IN
    SELECT * FROM payroll_tax.country_tax_rules WHERE country_id = p_country_id
  LOOP
    -- Simulate compliance checks (would validate against actual payroll data)

    -- Check for missing tax filings
    IF NOT EXISTS (
      SELECT 1 FROM payroll_tax.tax_filing_submissions
      WHERE company_id = p_company_id AND country_id = p_country_id
    ) THEN
      INSERT INTO payroll_tax.violation_corrections (
        company_id, country_id, violation_type, violation_detected_at
      ) VALUES (p_company_id, p_country_id, 'missing_tax_filing', now());
      v_violation_count := v_violation_count + 1;
    END IF;

    -- Check for overdue compliance audits
    IF EXISTS (
      SELECT 1 FROM payroll_tax.compliance_verification_log
      WHERE company_id = p_company_id
        AND country_id = p_country_id
        AND next_audit_date < CURRENT_DATE
    ) THEN
      INSERT INTO payroll_tax.violation_corrections (
        company_id, country_id, violation_type, violation_detected_at
      ) VALUES (p_company_id, p_country_id, 'overdue_audit', now());
      v_violation_count := v_violation_count + 1;
    END IF;
  END LOOP;

  RETURN QUERY SELECT v_violation_count;
END;
$$;

GRANT EXECUTE ON FUNCTION payroll_tax.detect_tax_compliance_violations TO authenticated;
