-- 1153: Data for the HMRC Full Payment Submission XML (2026-27 schema, RTI RIM 2027 v1.0).
--   hr.payroll_company.accounts_office_ref   the Accounts Office reference (AORef) the FPS needs
--   hr.filing_sheet: for UK people, 'gb' = tax month, figures to date in THIS employment (pay from a previous payroll is
--     not part of FiguresToDate), National Insurance in the period and to date, and the earnings bands to date:
--     at the Lower Earnings Limit, LEL to Primary Threshold, PT to Upper Earnings Limit, worked month by month from
--     approved runs. 2026-27 monthly thresholds (GOV.UK rates and thresholds for employers 2026 to 2027): LEL 559,
--     PT 1,048, UEL 4,189. Gender, hours band and date of birth come from the person's payroll details.

ALTER TABLE hr.payroll_company ADD COLUMN IF NOT EXISTS accounts_office_ref text CHECK (accounts_office_ref ~ '^[0-9]{3}P[A-Z][0-9X]{8}$');

DO $do$
DECLARE d text := pg_get_functiondef('hr.save_payroll_company(uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('accounts_office_ref' IN d) = 0 THEN
    n2 := replace(d, $q$  INSERT INTO hr.payroll_company (tenant_id, establishment_id, employer_reference, bank_code, iban, gratuity_on)
    VALUES (p_tenant, nullif(btrim(p_data->>'establishment_id'), ''), nullif(btrim(p_data->>'employer_reference'), ''),
      nullif(upper(btrim(p_data->>'bank_code')), ''), v_iban, coalesce((p_data->>'gratuity_on')::boolean, true))
    ON CONFLICT (tenant_id) DO UPDATE SET establishment_id = EXCLUDED.establishment_id, employer_reference = EXCLUDED.employer_reference,
      bank_code = EXCLUDED.bank_code, iban = EXCLUDED.iban, gratuity_on = EXCLUDED.gratuity_on, updated_at = now();$q$,
      $q$  IF nullif(btrim(p_data->>'accounts_office_ref'), '') IS NOT NULL AND upper(regexp_replace(p_data->>'accounts_office_ref', '\s', '', 'g')) !~ '^[0-9]{3}P[A-Z][0-9X]{8}$' THEN
    RAISE EXCEPTION 'The Accounts Office reference is 13 characters, like 123PA00012345';
  END IF;
  INSERT INTO hr.payroll_company (tenant_id, establishment_id, employer_reference, bank_code, iban, gratuity_on, accounts_office_ref)
    VALUES (p_tenant, nullif(btrim(p_data->>'establishment_id'), ''), nullif(btrim(p_data->>'employer_reference'), ''),
      nullif(upper(btrim(p_data->>'bank_code')), ''), v_iban, coalesce((p_data->>'gratuity_on')::boolean, true),
      nullif(upper(regexp_replace(coalesce(p_data->>'accounts_office_ref', ''), '\s', '', 'g')), ''))
    ON CONFLICT (tenant_id) DO UPDATE SET establishment_id = EXCLUDED.establishment_id, employer_reference = EXCLUDED.employer_reference,
      bank_code = EXCLUDED.bank_code, iban = EXCLUDED.iban, gratuity_on = EXCLUDED.gratuity_on,
      accounts_office_ref = EXCLUDED.accounts_office_ref, updated_at = now();$q$);
    IF n2 = d THEN RAISE EXCEPTION '1153: save_payroll_company patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

CREATE OR REPLACE FUNCTION hr.filing_sheet(p_tenant uuid, p_run uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE run hr.pay_runs; rows jsonb := '[]'::jsonb; x record; b record; y record; gb jsonb;
  lel numeric := 559; pt numeric := 1048; uel numeric := 4189;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pay run not found'; END IF;
  IF run.status NOT IN ('approved', 'paid') THEN RAISE EXCEPTION 'Approve the run first: filing figures come from approved runs'; END IF;
  FOR x IN SELECT l.*, e.employee_number, e.first_name, e.last_name, e.start_date, e.end_date, e.email,
             f.national_id, f.tax_code, f.tax_options, p.country, p.currency
           FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
           LEFT JOIN hr.payroll_profiles f ON f.employee_id = l.employee_id LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
           WHERE l.run_id = p_run ORDER BY e.last_name, e.first_name LOOP
    SELECT * INTO b FROM hr.tax_year_bounds(x.country, run.period_end);
    SELECT * INTO y FROM hr.payroll_ytd(x.employee_id, b.year_start, run.period_end + 1);
    gb := NULL;
    IF x.country = 'GB' THEN
      SELECT jsonb_build_object(
          'tax_month', (extract(year FROM age(run.pay_date, b.year_start)) * 12 + extract(month FROM age(run.pay_date, b.year_start)))::int + 1,
          'related_tax_year', to_char(b.year_start, 'YY') || '-' || to_char(b.year_end, 'YY'),
          'taxable_pay_td', coalesce(sum(l.gross), 0) + coalesce((SELECT sum(c.amount) FROM hr.pay_corrections c JOIN hr.pay_runs r2 ON r2.id = c.applied_run_id
              WHERE c.employee_id = x.employee_id AND c.basis = 'gross' AND c.amount < 0 AND NOT c.cancelled AND r2.status IN ('approved', 'paid')
                AND r2.period_end BETWEEN b.year_start AND run.period_end), 0),
          'total_tax_td', coalesce(sum(l.income_tax), 0),
          'ni_gross_td', coalesce(sum(l.gross), 0),
          'at_lel_td', coalesce(sum(least(l.gross, lel)) FILTER (WHERE l.gross >= lel), 0),
          'lel_to_pt_td', coalesce(sum(least(greatest(l.gross - lel, 0), pt - lel)) FILTER (WHERE l.gross >= lel), 0),
          'pt_to_uel_td', coalesce(sum(least(greatest(l.gross - pt, 0), uel - pt)), 0),
          'ni_employee_td', coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i JOIN hr.pay_runs r2 ON r2.id = i.run_id
              WHERE i.employee_id = x.employee_id AND i.code = 'ni_employee' AND r2.status IN ('approved', 'paid') AND r2.period_end BETWEEN b.year_start AND run.period_end), 0),
          'ni_employer_td', coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i JOIN hr.pay_runs r2 ON r2.id = i.run_id
              WHERE i.employee_id = x.employee_id AND i.code = 'ni_employer' AND r2.status IN ('approved', 'paid') AND r2.period_end BETWEEN b.year_start AND run.period_end), 0),
          'ni_employee', coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i WHERE i.line_id = x.id AND i.code = 'ni_employee'), 0),
          'ni_employer', coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i WHERE i.line_id = x.id AND i.code = 'ni_employer'), 0),
          'gender', x.tax_options->>'gb_gender', 'hours_band', x.tax_options->>'gb_hours_band', 'birth_date', x.tax_options->>'gb_birth_date',
          'ni_letter', coalesce(x.tax_options->>'gb_ni_letter', 'A'))
        INTO gb
        FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
        WHERE l.employee_id = x.employee_id AND r.status IN ('approved', 'paid') AND r.period_end BETWEEN b.year_start AND run.period_end;
    END IF;
    rows := rows || jsonb_build_object('employee_number', x.employee_number, 'first_name', x.first_name, 'last_name', x.last_name,
      'national_id', x.national_id, 'tax_code', x.tax_code, 'country', x.country, 'currency', x.currency,
      'start_date', x.start_date, 'end_date', x.end_date,
      'starter', x.start_date BETWEEN run.period_start AND run.period_end,
      'leaver', x.end_date IS NOT NULL AND x.end_date <= run.period_end,
      'gross', x.gross, 'income_tax', x.income_tax, 'employee_contributions', x.employee_contributions,
      'employer_contributions', x.employer_contributions, 'other_deductions', x.other_deductions, 'net', x.net,
      'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', i.kind, 'code', i.code, 'label', i.label, 'amount', i.amount, 'base', i.base) ORDER BY i.position), '[]'::jsonb)
                FROM hr.pay_line_items i WHERE i.line_id = x.id AND i.kind <> 'info'),
      'year_start', b.year_start, 'ytd_gross', y.gross, 'ytd_tax', y.tax, 'ytd_social', y.social, 'ytd_periods', y.periods, 'gb', gb);
  END LOOP;
  RETURN json_build_object('run', json_build_object('id', run.id, 'run_number', run.run_number, 'period_start', run.period_start,
      'period_end', run.period_end, 'pay_date', run.pay_date, 'status', run.status),
    'employer', json_build_object('name', (SELECT name FROM public.tenants WHERE id = p_tenant),
      'reference', (SELECT employer_reference FROM hr.payroll_company WHERE tenant_id = p_tenant),
      'establishment_id', (SELECT establishment_id FROM hr.payroll_company WHERE tenant_id = p_tenant),
      'accounts_office_ref', (SELECT accounts_office_ref FROM hr.payroll_company WHERE tenant_id = p_tenant)),
    'rows', rows);
END $$;
REVOKE ALL ON FUNCTION hr.filing_sheet(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.filing_sheet(uuid, uuid) TO authenticated;
