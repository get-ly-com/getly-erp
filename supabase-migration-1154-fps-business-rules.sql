-- 1154: What HMRC's FPS business rules (RTI RIM 2027 v1.0, FullPaymentSubmission-2027-v1-0.sch) need beyond the schema:
--   date of birth for everyone; at least two address lines when there is no National Insurance number or the person is a
--   starter; a starter declaration (A, B or C) for starters. Home address and postcode are kept on the payroll profile.
ALTER TABLE hr.payroll_profiles ADD COLUMN IF NOT EXISTS home_address text CHECK (length(home_address) <= 160);
ALTER TABLE hr.payroll_profiles ADD COLUMN IF NOT EXISTS home_postcode text CHECK (length(home_postcode) <= 10);

DO $do$
DECLARE d text := pg_get_functiondef('hr.save_payroll_profile(uuid,uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('home_address' IN d) = 0 THEN
    n2 := replace(d, $q$  IF p_data ? 'tax_options' THEN$q$,
      $q$  IF p_data ? 'home_address' OR p_data ? 'home_postcode' THEN
    IF length(p_data->>'home_address') > 160 OR length(btrim(p_data->>'home_postcode')) > 10 THEN RAISE EXCEPTION 'The address or postcode is too long'; END IF;
    UPDATE hr.payroll_profiles SET home_address = nullif(btrim(p_data->>'home_address'), ''),
      home_postcode = nullif(upper(btrim(p_data->>'home_postcode')), ''), updated_at = now() WHERE employee_id = p_employee;
  END IF;
  IF p_data ? 'tax_options' THEN$q$);
    IF n2 = d THEN RAISE EXCEPTION '1154: save_payroll_profile patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.filing_sheet(uuid,uuid)'::regprocedure); n2 text;
BEGIN
  IF position('home_address' IN d) = 0 THEN
    n2 := replace(d, 'f.national_id, f.tax_code, f.tax_options, p.country, p.currency', 'f.national_id, f.tax_code, f.tax_options, f.home_address, f.home_postcode, p.country, p.currency');
    n2 := replace(n2, $q$'ni_letter', coalesce(x.tax_options->>'gb_ni_letter', 'A'))$q$,
      $q$'ni_letter', coalesce(x.tax_options->>'gb_ni_letter', 'A'), 'start_dec', x.tax_options->>'gb_start_dec',
          'address', x.home_address, 'postcode', x.home_postcode)$q$);
    IF position('f.home_address' IN n2) = 0 OR position('''start_dec''' IN n2) = 0 THEN RAISE EXCEPTION '1154: filing_sheet patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;
