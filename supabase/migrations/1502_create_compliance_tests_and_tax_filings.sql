-- 1502: let companies add their own compliance tests and tax filings.
-- Before this, Compliance controls and Tax filing could only record results against rows nobody could create.

CREATE OR REPLACE FUNCTION grc.compliance_test_create(p_tenant uuid, p_code text, p_name text, p_category text,
  p_frequency text DEFAULT 'monthly', p_next_due_date date DEFAULT NULL, p_owner_name text DEFAULT NULL,
  p_description text DEFAULT NULL, p_jurisdiction text DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text; v_id uuid; v_code text := upper(left(nullif(trim(p_code), ''), 30));
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can add compliance tests');
  IF v_code IS NULL THEN RAISE EXCEPTION 'Give the test a short code, like AP-01'; END IF;
  IF nullif(trim(p_name), '') IS NULL THEN RAISE EXCEPTION 'Give the test a name'; END IF;
  IF nullif(trim(p_category), '') IS NULL THEN RAISE EXCEPTION 'Pick a category'; END IF;
  IF coalesce(p_frequency, 'monthly') NOT IN ('weekly', 'monthly', 'quarterly', 'annually') THEN
    RAISE EXCEPTION 'Pick weekly, monthly, quarterly or annually';
  END IF;
  IF EXISTS (SELECT 1 FROM compliance.tests WHERE tenant_id = p_tenant AND code = v_code) THEN
    RAISE EXCEPTION 'A test with code % already exists', v_code;
  END IF;
  INSERT INTO compliance.tests (tenant_id, code, name, description, category, jurisdiction, owner_name, frequency, next_due_date)
  VALUES (p_tenant, v_code, left(trim(p_name), 200), nullif(trim(p_description), ''), left(trim(p_category), 80),
    nullif(trim(p_jurisdiction), ''), nullif(trim(p_owner_name), ''), coalesce(p_frequency, 'monthly'),
    coalesce(p_next_due_date, current_date))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'code', v_code);
END $$;

CREATE OR REPLACE FUNCTION hr.tax_filing_create(p_tenant uuid, p_jurisdiction text, p_period text, p_tax_type text,
  p_due_date date, p_amount_due numeric DEFAULT NULL, p_notes text DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can add tax filings');
  IF nullif(trim(p_jurisdiction), '') IS NULL THEN RAISE EXCEPTION 'Enter the tax authority or region'; END IF;
  IF nullif(trim(p_period), '') IS NULL THEN RAISE EXCEPTION 'Enter the period, like Q4 2026 or Nov 2026'; END IF;
  IF p_tax_type IS NULL OR p_tax_type NOT IN ('income', 'social_security', 'unemployment', 'sales', 'custom') THEN
    RAISE EXCEPTION 'Pick a tax type';
  END IF;
  IF p_due_date IS NULL THEN RAISE EXCEPTION 'Enter the due date'; END IF;
  IF p_amount_due IS NOT NULL AND p_amount_due < 0 THEN RAISE EXCEPTION 'Amount due cannot be negative'; END IF;
  IF EXISTS (SELECT 1 FROM payroll.tax_filings WHERE tenant_id = p_tenant AND jurisdiction = trim(p_jurisdiction)
             AND period = trim(p_period) AND tax_type = p_tax_type) THEN
    RAISE EXCEPTION 'That filing is already on the calendar';
  END IF;
  INSERT INTO payroll.tax_filings (tenant_id, jurisdiction, period, tax_type, due_date, amount_due, notes)
  VALUES (p_tenant, left(trim(p_jurisdiction), 120), left(trim(p_period), 40), p_tax_type, p_due_date,
    p_amount_due, nullif(trim(p_notes), ''))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END $$;

REVOKE ALL ON FUNCTION grc.compliance_test_create(uuid,text,text,text,text,date,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.compliance_test_create(uuid,text,text,text,text,date,text,text,text) TO authenticated;
REVOKE ALL ON FUNCTION hr.tax_filing_create(uuid,text,text,text,date,numeric,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.tax_filing_create(uuid,text,text,text,date,numeric,text) TO authenticated;
