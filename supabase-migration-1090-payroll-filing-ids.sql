-- 1090: Government payroll filing files from a pay run.
-- Monthly statutory uploads (India EPF ECR and ESIC, Kenya P10, NSSF, SHIF and housing levy, Pakistan EOBI,
-- Saudi GOSI, Egypt social insurance, Nigeria PAYE and pension) each need registration numbers that payroll
-- did not hold. They are kept as one small set of filing numbers per person and per company, and a pay run
-- hands its lines, item by item, to the file generators in frontend/lib/payrollFilings.ts.

-- 1. Where the numbers live
ALTER TABLE hr.payroll_profiles ADD COLUMN IF NOT EXISTS filing_ids jsonb NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE hr.payroll_company ADD COLUMN IF NOT EXISTS filing_ids jsonb NOT NULL DEFAULT '{}'::jsonb;
DO $c$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'payroll_profiles_filing_ids_object') THEN
    ALTER TABLE hr.payroll_profiles ADD CONSTRAINT payroll_profiles_filing_ids_object CHECK (jsonb_typeof(filing_ids) = 'object');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'payroll_company_filing_ids_object') THEN
    ALTER TABLE hr.payroll_company ADD CONSTRAINT payroll_company_filing_ids_object CHECK (jsonb_typeof(filing_ids) = 'object');
  END IF;
END;
$c$;

-- 2. Which numbers may be saved, with the pattern each must match and the message if it does not
CREATE OR REPLACE FUNCTION hr.filing_id_rules(p_company boolean)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_company THEN jsonb_build_object(
    'in_epf_code', jsonb_build_array('^[A-Z]{5}[0-9]{7,10}$', 'EPF establishment ID is 5 letters and 7 to 10 digits, like MHBAN0012345000'),
    'in_esic_code', jsonb_build_array('^[0-9]{17}$', 'ESIC employer code is 17 digits'),
    'ke_kra_pin', jsonb_build_array('^[AP][0-9]{9}[A-Z]$', 'A KRA PIN is a letter, 9 digits and a letter, like P051234567Q'),
    'ke_nssf', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'NSSF employer number: letters and digits only'),
    'ke_shif', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'SHA employer number: letters and digits only'),
    'pk_eobi', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'EOBI employer registration: letters and digits only'),
    'pk_pessi', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'PESSI registration: letters and digits only'),
    'pk_sessi', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'SESSI registration: letters and digits only'),
    'pk_ntn', jsonb_build_array('^[0-9A-Z-]{7,15}$', 'NTN: digits, like 1234567-8'),
    'sa_gosi', jsonb_build_array('^[0-9]{6,12}$', 'GOSI subscription number: digits only'),
    'eg_insurance', jsonb_build_array('^[0-9]{4,14}$', 'Social insurance employer number: digits only'),
    'ng_tin', jsonb_build_array('^[0-9-]{8,15}$', 'TIN: digits only'),
    'ng_state', jsonb_build_array('^[A-Za-z .-]{3,40}$', 'Enter the state name, like Lagos'),
    'ng_pencom', jsonb_build_array('^[A-Z0-9/-]{3,20}$', 'PenCom employer code: letters and digits only'))
  ELSE jsonb_build_object(
    'birth_date', jsonb_build_array('^(19|20)[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$', 'Date of birth as YYYY-MM-DD'),
    'father_name', jsonb_build_array('^[^<>;]{2,80}$', 'Father''s or husband''s name: 2 to 80 characters'),
    'in_uan', jsonb_build_array('^[0-9]{12}$', 'UAN is 12 digits'),
    'in_esic_ip', jsonb_build_array('^[0-9]{10}$', 'ESIC IP number is 10 digits'),
    'ke_kra_pin', jsonb_build_array('^[AP][0-9]{9}[A-Z]$', 'A KRA PIN is a letter, 9 digits and a letter, like A012345678Z'),
    'ke_nssf', jsonb_build_array('^[0-9A-Z]{4,15}$', 'NSSF number: letters and digits only'),
    'ke_shif', jsonb_build_array('^[0-9A-Z-]{4,20}$', 'SHA number: letters and digits only'),
    'pk_eobi', jsonb_build_array('^[0-9A-Z/-]{4,20}$', 'EOBI registration: letters and digits only'),
    'pk_ss', jsonb_build_array('^[0-9A-Z/-]{4,20}$', 'Social security number: letters and digits only'),
    'sa_gosi', jsonb_build_array('^[0-9]{6,12}$', 'GOSI number: digits only'),
    'eg_insurance', jsonb_build_array('^[0-9]{4,14}$', 'Social insurance number: digits only'),
    'ng_tin', jsonb_build_array('^[0-9-]{8,15}$', 'TIN: digits only'),
    'ng_state', jsonb_build_array('^[A-Za-z .-]{3,40}$', 'Enter the state name, like Lagos'),
    'ng_rsa_pin', jsonb_build_array('^PEN[0-9]{12}$', 'RSA PIN is PEN and 12 digits, like PEN100123456789'),
    'ng_pfa', jsonb_build_array('^[^<>;]{2,80}$', 'Pension fund administrator: 2 to 80 characters'))
  END;
$function$;

-- 3. Save some filing numbers for one person (p_employee) or for the company (p_employee null).
-- Only the keys sent change; a blank value removes that number.
CREATE OR REPLACE FUNCTION hr.save_filing_ids(p_tenant uuid, p_employee uuid, p_ids jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  rules JSONB := hr.filing_id_rules(p_employee IS NULL);
  k TEXT;
  v TEXT;
  cur JSONB;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF jsonb_typeof(p_ids) <> 'object' THEN
    RAISE EXCEPTION 'Nothing to save';
  END IF;
  IF p_employee IS NULL THEN
    SELECT filing_ids INTO cur FROM hr.payroll_company WHERE tenant_id = p_tenant;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Employee not found';
    END IF;
    SELECT filing_ids INTO cur FROM hr.payroll_profiles WHERE employee_id = p_employee AND tenant_id = p_tenant;
  END IF;
  cur := coalesce(cur, '{}'::jsonb);
  FOR k, v IN SELECT key, CASE WHEN jsonb_typeof(value) = 'null' THEN '' ELSE value #>> '{}' END FROM jsonb_each(p_ids) LOOP
    IF NOT rules ? k THEN
      RAISE EXCEPTION 'Unknown filing number: %', left(k, 40);
    END IF;
    v := btrim(coalesce(v, ''));
    IF k NOT IN ('father_name', 'ng_pfa', 'ng_state', 'birth_date') THEN
      v := upper(regexp_replace(v, '\s', '', 'g'));
    END IF;
    IF v = '' THEN
      cur := cur - k;
    ELSIF v !~ (rules -> k ->> 0) THEN
      RAISE EXCEPTION '%', rules -> k ->> 1;
    ELSE
      cur := cur || jsonb_build_object(k, v);
    END IF;
  END LOOP;
  IF p_employee IS NULL THEN
    INSERT INTO hr.payroll_company (tenant_id, filing_ids) VALUES (p_tenant, cur)
      ON CONFLICT (tenant_id) DO UPDATE SET filing_ids = EXCLUDED.filing_ids, updated_at = now();
  ELSE
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, filing_ids) VALUES (p_employee, p_tenant, cur)
      ON CONFLICT (employee_id) DO UPDATE SET filing_ids = EXCLUDED.filing_ids, updated_at = now();
  END IF;
  RETURN cur;
END;
$function$;

-- 4. Everything the filing files need from one pay run: each line with its items and filing numbers
CREATE OR REPLACE FUNCTION hr.pay_run_filings(p_tenant uuid, p_run uuid)
RETURNS json
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  run hr.pay_runs;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run not found';
  END IF;
  RETURN json_build_object(
    'run', json_build_object('id', run.id, 'run_number', run.run_number, 'period_start', run.period_start,
      'period_end', run.period_end, 'pay_date', run.pay_date, 'status', run.status, 'gross', run.gross),
    'company', (SELECT json_build_object('name', t.name, 'establishment_id', c.establishment_id,
        'employer_reference', c.employer_reference, 'filing_ids', coalesce(c.filing_ids, '{}'::jsonb))
      FROM public.tenants t LEFT JOIN hr.payroll_company c ON c.tenant_id = t.id WHERE t.id = p_tenant),
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'USD'),
    'working_days', hr.working_days(p_tenant, run.period_start, run.period_end),
    'lines', coalesce((SELECT json_agg(json_build_object(
        'line_id', l.id, 'employee_id', e.id, 'employee_number', e.employee_number,
        'first_name', e.first_name, 'last_name', e.last_name, 'name', btrim(e.first_name || ' ' || e.last_name),
        'start_date', e.start_date, 'end_date', e.end_date, 'country', p.country,
        'is_national', coalesce(f.is_national, false), 'national_id', f.national_id,
        'filing_ids', coalesce(f.filing_ids, '{}'::jsonb),
        'base_pay', coalesce(l.base_pay, 0), 'gross', coalesce(l.gross, 0), 'net', coalesce(l.net, 0),
        'unpaid_days', coalesce(l.unpaid_days, 0), 'unpaid_amount', coalesce(l.unpaid_deduction, 0),
        'income_tax', coalesce(l.income_tax, 0), 'employee_contributions', coalesce(l.employee_contributions, 0),
        'employer_contributions', coalesce(l.employer_contributions, 0), 'other_deductions', coalesce(l.other_deductions, 0),
        'loan_deduction', coalesce(l.loan_deduction, 0),
        'items', coalesce((SELECT json_agg(json_build_object('kind', i.kind, 'code', i.code, 'label', i.label,
            'amount', i.amount, 'rate', i.rate, 'base', i.base) ORDER BY i.position)
          FROM hr.pay_line_items i WHERE i.line_id = l.id), '[]'::json)
      ) ORDER BY e.employee_number)
      FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
      LEFT JOIN hr.payroll_profiles f ON f.employee_id = l.employee_id
      LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
      WHERE l.run_id = p_run), '[]'::json)
  );
END;
$function$;

-- 5. Who may call what
REVOKE EXECUTE ON FUNCTION hr.filing_id_rules(boolean) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION hr.save_filing_ids(uuid, uuid, jsonb), hr.pay_run_filings(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.save_filing_ids(uuid, uuid, jsonb), hr.pay_run_filings(uuid, uuid) TO authenticated;
