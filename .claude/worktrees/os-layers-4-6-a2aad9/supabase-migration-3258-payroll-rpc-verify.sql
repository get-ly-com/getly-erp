-- Migration 3258: RPC Function - Verify Payroll Accuracy

CREATE OR REPLACE FUNCTION payroll_tax.verify_payroll_accuracy(
  p_company_id UUID,
  p_period TEXT
)
RETURNS TABLE(
  discrepancy_count INTEGER,
  total_discrepancy_amount NUMERIC,
  verification_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_discrepancy_count INTEGER := 0;
  v_total_discrepancy NUMERIC(14, 2) := 0;
  v_payroll RECORD;
  v_expected_net NUMERIC(14, 2);
  v_calculated_net NUMERIC(14, 2);
  v_status TEXT;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate company
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_company_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Company not found in tenant';
  END IF;

  -- Verify each payroll ledger
  FOR v_payroll IN
    SELECT * FROM payroll_tax.payroll_ledgers
    WHERE company_id = p_company_id AND pay_period = p_period AND tenant_id = v_tenant_id
  LOOP
    -- Recalculate net pay
    v_calculated_net := v_payroll.gross_salary;

    -- Subtract all deductions from JSONB
    IF v_payroll.deductions IS NOT NULL THEN
      FOR v_calculated_net IN
        SELECT v_payroll.gross_salary - COALESCE(SUM(CAST(val AS NUMERIC)), 0)
        FROM jsonb_each(v_payroll.deductions) AS t(key, val)
      LOOP
        EXIT;
      END LOOP;
    END IF;

    -- Compare with actual net pay
    IF v_calculated_net != v_payroll.net_pay THEN
      v_discrepancy_count := v_discrepancy_count + 1;
      v_total_discrepancy := v_total_discrepancy + ABS(v_calculated_net - v_payroll.net_pay);

      -- Update payroll status
      UPDATE payroll_tax.payroll_ledgers
      SET payment_status = 'failed'
      WHERE id = v_payroll.id;
    END IF;
  END LOOP;

  -- Determine verification status
  v_status := CASE
    WHEN v_discrepancy_count = 0 THEN 'verified'
    WHEN v_discrepancy_count > 0 THEN 'discrepancies_found'
    ELSE 'unknown'
  END;

  RETURN QUERY SELECT v_discrepancy_count, v_total_discrepancy, v_status;
END;
$$;

GRANT EXECUTE ON FUNCTION payroll_tax.verify_payroll_accuracy TO authenticated;
