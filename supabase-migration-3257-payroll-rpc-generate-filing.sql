-- Migration 3257: RPC Function - Generate Tax Filing

CREATE OR REPLACE FUNCTION payroll_tax.generate_tax_filing(
  p_company_id UUID,
  p_country_id TEXT,
  p_period TEXT
)
RETURNS TABLE(filing_id UUID, tax_amount NUMERIC)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_filing_id UUID;
  v_total_taxes NUMERIC(14, 2) := 0;
  v_submission_hash TEXT;
  v_payroll RECORD;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate company
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_company_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Company not found in tenant';
  END IF;

  -- Aggregate taxes from payroll ledgers
  SELECT COALESCE(SUM(CAST(taxes_by_country ->> p_country_id AS NUMERIC)), 0)
  INTO v_total_taxes
  FROM payroll_tax.payroll_ledgers
  WHERE company_id = p_company_id
    AND pay_period = p_period
    AND tenant_id = v_tenant_id;

  -- Generate submission hash
  v_submission_hash := encode(digest(
    p_company_id::TEXT || p_country_id || p_period || v_total_taxes::TEXT, 'sha256'
  ), 'hex');

  -- Create tax filing record
  INSERT INTO payroll_tax.tax_filing_submissions (
    company_id, country_id, tax_period, filing_type, calculated_tax, submission_hash
  ) VALUES (
    p_company_id, p_country_id, p_period, 'payroll', v_total_taxes, v_submission_hash
  ) RETURNING payroll_tax.tax_filing_submissions.id INTO v_filing_id;

  RETURN QUERY SELECT v_filing_id, v_total_taxes;
END;
$$;

GRANT EXECUTE ON FUNCTION payroll_tax.generate_tax_filing TO authenticated;
