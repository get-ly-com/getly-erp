-- 1142: Year-end pay and tax statements per employee (the figures for P60, W-2, EA form, Form 16, China's annual
-- statement and a general certificate elsewhere), from approved and paid runs in the tax year plus any pay and tax
-- from a previous payroll (1140/1141), shown apart as "previous employment / previous payroll" like the P60 does.
-- These are the figures to give the employee and to file; the official form itself is filed with each tax office.
--   hr.tax_year_bounds(country, year_end)  start and end of a tax year (the year ending on or after a date)
--   hr.year_end_statement(tenant, employee, year_end)  one person; staff can open their own once runs are approved
--   hr.year_end_list(tenant, country, year_end)        everyone on that country's rules (payroll staff)

CREATE OR REPLACE FUNCTION hr.tax_year_bounds(p_country text, p_on date)
RETURNS TABLE(year_start date, year_end date) LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE e date := coalesce(hr.tax_year_end(p_country), make_date(extract(year FROM p_on)::int, 12, 31));
BEGIN
  -- move the known year end by whole years until it is the first end on or after p_on
  WHILE e < p_on LOOP e := (e + interval '1 year')::date; END LOOP;
  WHILE (e - interval '1 year')::date >= p_on LOOP e := (e - interval '1 year')::date; END LOOP;
  year_end := e; year_start := ((e - interval '1 year')::date + 1);
  RETURN NEXT;
END $$;

CREATE OR REPLACE FUNCTION hr.year_end_form(p_country text)
RETURNS json LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE upper(coalesce(p_country, ''))
    WHEN 'GB' THEN json_build_object('code', 'P60', 'title', 'P60 End of Year Certificate figures', 'id_label', 'National Insurance number', 'employer_ref_label', 'Employer PAYE reference',
      'note', 'Give the employee a P60 by 31 May. The figures were also reported to HMRC through RTI in the year.')
    WHEN 'US' THEN json_build_object('code', 'W-2', 'title', 'Form W-2 Wage and Tax Statement figures', 'id_label', 'Social Security number', 'employer_ref_label', 'Employer identification number (EIN)',
      'note', 'File Form W-2 with the SSA and give copies to the employee by 31 January. Box 1 equals gross pay here: take off pre-tax deductions (401(k), section 125) if you have them.')
    WHEN 'MY' THEN json_build_object('code', 'EA', 'title', 'Form EA (Borang EA) figures', 'id_label', 'Identity card (MyKad) number', 'employer_ref_label', 'Employer number (E)',
      'note', 'Give the employee Form EA by the end of February; Form E is filed with LHDN by 31 March.')
    WHEN 'IN' THEN json_build_object('code', 'Form 16', 'title', 'Form 16 (Part B) salary and TDS figures', 'id_label', 'PAN', 'employer_ref_label', 'TAN',
      'note', 'Part A comes from TRACES; issue Form 16 by 15 June.')
    WHEN 'CN' THEN json_build_object('code', 'IIT', 'title', 'Annual individual income tax (salary) statement', 'id_label', 'ID number', 'employer_ref_label', 'Withholding agent tax number',
      'note', 'The employee settles the year in the IIT app from 1 March to 30 June.')
    WHEN 'IE' THEN json_build_object('code', 'Statement', 'title', 'End of year pay and tax statement', 'id_label', 'PPS number', 'employer_ref_label', 'Employer registration number',
      'note', 'Employees also see this in myAccount (Revenue employment detail summary).')
    WHEN 'AU' THEN json_build_object('code', 'Income statement', 'title', 'Income statement (STP) figures', 'id_label', 'Tax file number', 'employer_ref_label', 'ABN',
      'note', 'Finalise through Single Touch Payroll by 14 July; employees see it in myGov.')
    WHEN 'ZA' THEN json_build_object('code', 'IRP5', 'title', 'IRP5 certificate figures', 'id_label', 'ID / income tax number', 'employer_ref_label', 'PAYE reference number',
      'note', 'Submitted to SARS with the EMP501 reconciliation.')
    WHEN 'PK' THEN json_build_object('code', 'Certificate', 'title', 'Salary and tax deduction certificate', 'id_label', 'CNIC', 'employer_ref_label', 'NTN', 'note', NULL)
    ELSE json_build_object('code', 'Certificate', 'title', 'Year-end pay and tax certificate', 'id_label', 'Tax or national ID', 'employer_ref_label', 'Employer tax reference', 'note', NULL)
  END $$;

-- The figures for one person (no access check; callers check)
CREATE OR REPLACE FUNCTION hr.year_end_core(p_tenant uuid, p_employee uuid, p_year_end date, p_released_only boolean)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE person hr.employees; prof hr.payroll_profiles; pack hr.rule_packs; b record; cur json; prev json; items json; us json;
BEGIN
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found'; END IF;
  SELECT * INTO prof FROM hr.payroll_profiles WHERE employee_id = p_employee;
  SELECT * INTO pack FROM hr.rule_packs WHERE id = prof.rule_pack_id;
  SELECT * INTO b FROM hr.tax_year_bounds(pack.country, p_year_end);
  CREATE TEMP TABLE IF NOT EXISTS pg_temp._ye_lines (id uuid, gross numeric, income_tax numeric, employee_contributions numeric, employer_contributions numeric, net numeric, other numeric, pay_date date) ON COMMIT DROP;
  DELETE FROM pg_temp._ye_lines;
  INSERT INTO pg_temp._ye_lines SELECT l.id, l.gross, l.income_tax, l.employee_contributions, l.employer_contributions, l.net,
      coalesce(l.other_deductions, 0) + coalesce(l.loan_deduction, 0) + coalesce(l.benefit_deduction, 0), coalesce(r.pay_date, r.period_end)
    FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
    WHERE l.employee_id = p_employee AND l.tenant_id = p_tenant AND r.status IN ('approved', 'paid')
      AND r.period_end BETWEEN b.year_start AND b.year_end;
  SELECT json_build_object('periods', count(*), 'gross', coalesce(sum(gross), 0), 'income_tax', coalesce(sum(income_tax), 0),
      'employee_contributions', coalesce(sum(employee_contributions), 0), 'employer_contributions', coalesce(sum(employer_contributions), 0),
      'other_deductions', coalesce(sum(other), 0), 'net', coalesce(sum(net), 0), 'first_paid', min(pay_date), 'last_paid', max(pay_date))
    INTO cur FROM pg_temp._ye_lines;
  SELECT json_build_object('periods', coalesce(sum(periods), 0), 'gross', coalesce(sum(gross), 0), 'income_tax', coalesce(sum(tax), 0),
      'employee_contributions', coalesce(sum(social), 0), 'as_of', max(as_of), 'note', string_agg(note, '; '))
    INTO prev FROM hr.payroll_openings WHERE employee_id = p_employee AND as_of >= b.year_start AND as_of <= b.year_end;
  SELECT coalesce(json_agg(json_build_object('kind', kind, 'code', code, 'label', label, 'amount', amount, 'base', base) ORDER BY ord), '[]'::json) INTO items FROM (
    SELECT i.kind, i.code, regexp_replace((array_agg(i.label ORDER BY l.pay_date DESC))[1], '\s*\([^)]*\)\s*$', '') label,
      sum(i.amount) amount, sum(i.base) base,
      min(CASE i.kind WHEN 'earning' THEN 1 WHEN 'tax' THEN 2 WHEN 'employee' THEN 3 WHEN 'other' THEN 4 WHEN 'employer' THEN 5 ELSE 6 END * 1000 + i.position) ord
    FROM hr.pay_line_items i JOIN pg_temp._ye_lines l ON l.id = i.line_id
    WHERE i.kind <> 'info' GROUP BY i.kind, i.code) x;
  IF pack.country = 'US' THEN
    SELECT json_build_object(
      'box1', (cur->>'gross')::numeric,
      'box2', coalesce(sum(i.amount) FILTER (WHERE i.code = 'federal'), 0),
      'box3', coalesce(sum(coalesce(i.base, l.gross)) FILTER (WHERE i.code = 'social_security'), 0),
      'box4', coalesce(sum(i.amount) FILTER (WHERE i.code = 'social_security'), 0),
      'box5', coalesce(sum(coalesce(i.base, l.gross)) FILTER (WHERE i.code = 'medicare'), 0),
      'box6', coalesce(sum(i.amount) FILTER (WHERE i.code IN ('medicare', 'medicare_additional')), 0),
      'box16', (cur->>'gross')::numeric,
      'box17', coalesce(sum(i.amount) FILTER (WHERE i.code = 'state'), 0))
    INTO us FROM hr.pay_line_items i JOIN pg_temp._ye_lines l ON l.id = i.line_id;
  END IF;
  RETURN json_build_object(
    'employee', json_build_object('id', person.id, 'employee_number', person.employee_number, 'first_name', person.first_name, 'last_name', person.last_name,
      'start_date', person.start_date, 'end_date', person.end_date, 'national_id', prof.national_id, 'tax_code', prof.tax_code),
    'employer', json_build_object('name', (SELECT name FROM public.tenants WHERE id = p_tenant),
      'reference', (SELECT coalesce(employer_reference, establishment_id) FROM hr.payroll_company WHERE tenant_id = p_tenant)),
    'country', pack.country, 'currency', pack.currency, 'form', hr.year_end_form(pack.country),
    'year_start', b.year_start, 'year_end', b.year_end, 'complete', current_date > b.year_end,
    'this_employment', cur, 'previous', prev, 'items', items, 'us', us,
    'total', json_build_object('gross', (cur->>'gross')::numeric + (prev->>'gross')::numeric,
      'income_tax', (cur->>'income_tax')::numeric + (prev->>'income_tax')::numeric,
      'employee_contributions', (cur->>'employee_contributions')::numeric + (prev->>'employee_contributions')::numeric));
END $$;
REVOKE ALL ON FUNCTION hr.year_end_core(uuid, uuid, date, boolean) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.year_end_statement(p_tenant uuid, p_employee uuid, p_year_end date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.can_run_payroll(p_tenant) AND NOT EXISTS (
       SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Statement not found';
  END IF;
  RETURN hr.year_end_core(p_tenant, p_employee, coalesce(p_year_end, current_date), true);
END $$;
REVOKE ALL ON FUNCTION hr.year_end_statement(uuid, uuid, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.year_end_statement(uuid, uuid, date) TO authenticated;

CREATE OR REPLACE FUNCTION hr.year_end_list(p_tenant uuid, p_country text, p_year_end date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b record; out jsonb := '[]'::jsonb; e record; s json;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO b FROM hr.tax_year_bounds(p_country, coalesce(p_year_end, current_date));
  FOR e IN SELECT f.employee_id FROM hr.payroll_profiles f JOIN hr.rule_packs p ON p.id = f.rule_pack_id
           JOIN hr.employees x ON x.id = f.employee_id
           WHERE f.tenant_id = p_tenant AND p.country = upper(p_country) ORDER BY x.last_name, x.first_name LOOP
    s := hr.year_end_core(p_tenant, e.employee_id, b.year_end, true);
    IF (s->'this_employment'->>'periods')::int > 0 OR (s->'previous'->>'gross')::numeric > 0 THEN
      out := out || jsonb_build_object('employee', s->'employee', 'this_employment', s->'this_employment', 'previous', s->'previous', 'total', s->'total');
    END IF;
  END LOOP;
  RETURN json_build_object('country', upper(p_country), 'form', hr.year_end_form(p_country), 'year_start', b.year_start, 'year_end', b.year_end,
    'complete', current_date > b.year_end, 'people', out,
    'years', (SELECT json_agg(y ORDER BY y DESC) FROM (SELECT (b.year_end - make_interval(years => g))::date y FROM generate_series(0, 3) g) q));
END $$;
REVOKE ALL ON FUNCTION hr.year_end_list(uuid, text, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.year_end_list(uuid, text, date) TO authenticated;

-- Rolled back: UK person, April on the old payroll (3,000 / 390.20), May and June on Get-ly at 6,000
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); v_pack uuid; v_emp uuid; v_run uuid; v_line uuid; m date; r jsonb; ok boolean := false; s json;
BEGIN
  BEGIN
    SELECT * INTO r FROM (SELECT to_jsonb(q) FROM hr.tax_year_bounds('GB', '2026-05-15') q) z;
    IF r->>'year_start' <> '2026-04-06' OR r->>'year_end' <> '2027-04-05' THEN RAISE EXCEPTION '1142: GB bounds %', r; END IF;
    SELECT * INTO r FROM (SELECT to_jsonb(q) FROM hr.tax_year_bounds('GB', '2026-04-05') q) z;
    IF r->>'year_start' <> '2025-04-06' THEN RAISE EXCEPTION '1142: GB earlier year %', r; END IF;
    SELECT * INTO r FROM (SELECT to_jsonb(q) FROM hr.tax_year_bounds('US', '2025-07-01') q) z;
    IF r->>'year_start' <> '2025-01-01' OR r->>'year_end' <> '2025-12-31' THEN RAISE EXCEPTION '1142: US bounds %', r; END IF;
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'GB', 'zz year end test', 'GBP', hr.rule_params_for('GB')) RETURNING id INTO v_pack;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1999999934, 'Year', 'End', '2026-04-06') RETURNING id INTO v_emp;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, tax_code, national_id) VALUES (v_emp, t, v_pack, 6000, '1257L', 'QQ123456C');
    INSERT INTO hr.payroll_openings (tenant_id, employee_id, as_of, periods, gross, tax, social) VALUES (t, v_emp, '2026-04-30', 1, 3000, 390.20, 150);
    FOREACH m IN ARRAY ARRAY[date '2026-05-01', date '2026-06-01'] LOOP
      INSERT INTO hr.pay_runs (tenant_id, run_number, period_start, period_end, pay_date, status)
        VALUES (t, 1999999000 + extract(month FROM m)::int, m, (m + interval '1 month - 1 day')::date, (m + interval '1 month - 1 day')::date, 'paid') RETURNING id INTO v_run;
      INSERT INTO hr.pay_lines (tenant_id, run_id, employee_id, pay_type, rate, base_pay, gross, income_tax, employee_contributions, net, employer_contributions)
        VALUES (t, v_run, v_emp, 'salary', 72000, 6000, 6000, 1114.20, 400, 4485.80, 700) RETURNING id INTO v_line;
      INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, kind, code, label, amount, position) VALUES
        (t, v_line, v_run, v_emp, 'earning', 'basic', 'Basic pay', 6000, 1), (t, v_line, v_run, v_emp, 'tax', 'paye', 'Income tax (PAYE, code 1257L)', 1114.20, 2),
        (t, v_line, v_run, v_emp, 'employee', 'ni_employee', 'National Insurance', 400, 3);
    END LOOP;
    s := hr.year_end_core(t, v_emp, '2026-06-30', true);
    IF (s->>'year_end') <> '2027-04-05' OR s->'form'->>'code' <> 'P60' THEN RAISE EXCEPTION '1142: header %', s; END IF;
    IF (s->'this_employment'->>'gross')::numeric <> 12000 OR (s->'this_employment'->>'income_tax')::numeric <> 2228.40
       OR (s->'this_employment'->>'periods')::int <> 2 THEN RAISE EXCEPTION '1142: this employment %', s->'this_employment'; END IF;
    IF (s->'previous'->>'gross')::numeric <> 3000 OR (s->'total'->>'gross')::numeric <> 15000 OR (s->'total'->>'income_tax')::numeric <> 2618.60
       OR (s->'total'->>'employee_contributions')::numeric <> 950 THEN RAISE EXCEPTION '1142: totals %', s->'total'; END IF;
    IF json_array_length(s->'items') <> 3 OR s->'items'->1->>'label' <> 'Income tax' OR (s->'items'->1->>'amount')::numeric <> 2228.40 THEN
      RAISE EXCEPTION '1142: items %', s->'items'; END IF;
    -- the previous tax year shows nothing for this person
    s := hr.year_end_core(t, v_emp, '2026-04-05', true);
    IF (s->'this_employment'->>'periods')::int <> 0 OR (s->'previous'->>'gross')::numeric <> 0 THEN RAISE EXCEPTION '1142: earlier year not empty %', s; END IF;
    ok := true;
    RAISE EXCEPTION 'ye_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'ye_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1142: checks did not finish'; END IF;
END
$check$;
