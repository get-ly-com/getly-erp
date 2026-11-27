-- Migration 3256: RPC Function - Auto Correct Compliance Violations

CREATE OR REPLACE FUNCTION payroll_tax.auto_correct_compliance_violations(
  p_company_id UUID,
  p_country_id TEXT
)
RETURNS TABLE(corrections_applied INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_correction_count INTEGER := 0;
  v_violation RECORD;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate company
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_company_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Company not found in tenant';
  END IF;

  -- Auto-correct detected violations
  FOR v_violation IN
    SELECT * FROM payroll_tax.violation_corrections
    WHERE company_id = p_company_id
      AND country_id = p_country_id
      AND correction_success = FALSE
      AND human_review_required = FALSE
  LOOP
    -- Apply auto-correction based on violation type
    CASE v_violation.violation_type
      WHEN 'missing_tax_filing' THEN
        -- Auto-generate and schedule tax filing
        INSERT INTO payroll_tax.tax_filing_submissions (
          company_id, country_id, tax_period, filing_type, verification_status
        ) VALUES (p_company_id, p_country_id, TO_CHAR(CURRENT_DATE, 'YYYY-Q'), 'payroll', 'pending');

      WHEN 'overdue_audit' THEN
        -- Schedule compliance verification
        INSERT INTO payroll_tax.compliance_verification_log (
          company_id, country_id, regulation_id, verification_method, compliance_status, next_audit_date
        ) VALUES (p_company_id, p_country_id, 'AUTO_AUDIT', 'automated_check', 'compliant', CURRENT_DATE + INTERVAL '1 year');
    END CASE;

    -- Mark violation as corrected
    UPDATE payroll_tax.violation_corrections
    SET correction_success = TRUE, correction_applied = 'AUTO_CORRECTED'
    WHERE id = v_violation.id;

    v_correction_count := v_correction_count + 1;
  END LOOP;

  RETURN QUERY SELECT v_correction_count;
END;
$$;

GRANT EXECUTE ON FUNCTION payroll_tax.auto_correct_compliance_violations TO authenticated;
