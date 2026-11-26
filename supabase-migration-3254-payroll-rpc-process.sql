-- Migration 3254: RPC Function - Process Payroll All Countries

CREATE OR REPLACE FUNCTION payroll_tax.process_payroll_all_countries(
  p_company_id UUID,
  p_pay_period TEXT
)
RETURNS TABLE(
  ledger_id UUID,
  employee_id UUID,
  country_id TEXT,
  net_pay NUMERIC
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_employee RECORD;
  v_tax_rate NUMERIC(5, 4);
  v_gross NUMERIC(14, 2);
  v_taxes JSONB := '{}'::JSONB;
  v_net NUMERIC(14, 2);
  v_ledger_id UUID;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate company
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_company_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Company not found in tenant';
  END IF;

  -- Process all employees in company across 189 countries
  FOR v_employee IN
    SELECT DISTINCT etp.employee_id, etp.country_of_work
    FROM payroll_tax.employee_tax_profiles etp
    WHERE etp.company_id = p_company_id
  LOOP
    -- Get gross salary (from HR system integration)
    v_gross := 5000; -- Placeholder

    -- Get country tax rate
    SELECT tax_rate_income INTO v_tax_rate
    FROM payroll_tax.country_tax_rules
    WHERE country_id = v_employee.country_of_work;

    -- Calculate taxes
    IF v_tax_rate IS NOT NULL THEN
      v_taxes := v_taxes || jsonb_build_object(
        v_employee.country_of_work,
        ROUND(v_gross * v_tax_rate, 2)
      );
    END IF;

    -- Calculate net pay
    v_net := v_gross - COALESCE((v_taxes ->> v_employee.country_of_work)::NUMERIC, 0);

    -- Insert payroll ledger
    INSERT INTO payroll_tax.payroll_ledgers (
      tenant_id, company_id, employee_id, pay_period,
      gross_salary, taxes_by_country, net_pay, payment_status
    ) VALUES (
      v_tenant_id, p_company_id, v_employee.employee_id, p_pay_period,
      v_gross, v_taxes, v_net, 'calculated'
    ) RETURNING payroll_tax.payroll_ledgers.id INTO v_ledger_id;

    RETURN QUERY SELECT v_ledger_id, v_employee.employee_id, v_employee.country_of_work, v_net;
  END LOOP;
END;
$$;

GRANT EXECUTE ON FUNCTION payroll_tax.process_payroll_all_countries TO authenticated;
