-- 1148: Filing data sheets for a pay run, and the US W-3 totals.
--   hr.filing_sheet(tenant, run)  everyone in an approved or paid run with what tax offices ask for: IDs, tax code, this
--     period's pay, tax and each contribution line, and year-to-date pay and tax for the tax year. The screen turns it
--     into a UK FPS keying sheet, a Malaysia CP39 data sheet, a China IIT 正常工资薪金所得 sheet or a general one.
--     These are sheets to key in or to check against each office's own template, not upload files.
--   hr.year_end_list now carries each US person's W-2 boxes and the W-3 totals.

CREATE OR REPLACE FUNCTION hr.filing_sheet(p_tenant uuid, p_run uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE run hr.pay_runs; rows jsonb := '[]'::jsonb; x record; b record; y record;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pay run not found'; END IF;
  IF run.status NOT IN ('approved', 'paid') THEN RAISE EXCEPTION 'Approve the run first: filing figures come from approved runs'; END IF;
  FOR x IN SELECT l.*, e.employee_number, e.first_name, e.last_name, e.start_date, e.end_date, e.email,
             f.national_id, f.tax_code, p.country, p.currency
           FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
           LEFT JOIN hr.payroll_profiles f ON f.employee_id = l.employee_id LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
           WHERE l.run_id = p_run ORDER BY e.last_name, e.first_name LOOP
    SELECT * INTO b FROM hr.tax_year_bounds(x.country, run.period_end);
    SELECT * INTO y FROM hr.payroll_ytd(x.employee_id, b.year_start, run.period_end + 1);
    rows := rows || jsonb_build_object('employee_number', x.employee_number, 'first_name', x.first_name, 'last_name', x.last_name,
      'national_id', x.national_id, 'tax_code', x.tax_code, 'country', x.country, 'currency', x.currency,
      'start_date', x.start_date, 'end_date', x.end_date,
      'starter', x.start_date BETWEEN run.period_start AND run.period_end,
      'leaver', x.end_date IS NOT NULL AND x.end_date <= run.period_end,
      'gross', x.gross, 'income_tax', x.income_tax, 'employee_contributions', x.employee_contributions,
      'employer_contributions', x.employer_contributions, 'other_deductions', x.other_deductions, 'net', x.net,
      'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', i.kind, 'code', i.code, 'label', i.label, 'amount', i.amount, 'base', i.base) ORDER BY i.position), '[]'::jsonb)
                FROM hr.pay_line_items i WHERE i.line_id = x.id AND i.kind <> 'info'),
      'year_start', b.year_start, 'ytd_gross', y.gross, 'ytd_tax', y.tax, 'ytd_social', y.social, 'ytd_periods', y.periods);
  END LOOP;
  RETURN json_build_object('run', json_build_object('id', run.id, 'run_number', run.run_number, 'period_start', run.period_start,
      'period_end', run.period_end, 'pay_date', run.pay_date, 'status', run.status),
    'employer', json_build_object('name', (SELECT name FROM public.tenants WHERE id = p_tenant),
      'reference', (SELECT employer_reference FROM hr.payroll_company WHERE tenant_id = p_tenant),
      'establishment_id', (SELECT establishment_id FROM hr.payroll_company WHERE tenant_id = p_tenant)),
    'rows', rows);
END $$;
REVOKE ALL ON FUNCTION hr.filing_sheet(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.filing_sheet(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION hr.year_end_list(p_tenant uuid, p_country text, p_year_end date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b record; out jsonb := '[]'::jsonb; e record; s json; w3 jsonb := NULL; k text;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO b FROM hr.tax_year_bounds(p_country, coalesce(p_year_end, current_date));
  FOR e IN SELECT f.employee_id FROM hr.payroll_profiles f JOIN hr.rule_packs p ON p.id = f.rule_pack_id
           JOIN hr.employees x ON x.id = f.employee_id
           WHERE f.tenant_id = p_tenant AND p.country = upper(p_country) ORDER BY x.last_name, x.first_name LOOP
    s := hr.year_end_core(p_tenant, e.employee_id, b.year_end, true);
    IF (s->'this_employment'->>'periods')::int > 0 OR (s->'previous'->>'gross')::numeric > 0 THEN
      out := out || jsonb_build_object('employee', s->'employee', 'this_employment', s->'this_employment', 'previous', s->'previous',
        'total', s->'total', 'us', s->'us');
      IF jsonb_typeof((s->'us')::jsonb) = 'object' THEN
        IF w3 IS NULL THEN w3 := jsonb_build_object('forms', 0); END IF;
        w3 := w3 || jsonb_build_object('forms', (w3->>'forms')::int + 1);
        FOR k IN SELECT jsonb_object_keys((s->'us')::jsonb) LOOP
          w3 := w3 || jsonb_build_object(k, coalesce((w3->>k)::numeric, 0) + coalesce(((s->'us')::jsonb->>k)::numeric, 0));
        END LOOP;
      END IF;
    END IF;
  END LOOP;
  RETURN json_build_object('country', upper(p_country), 'form', hr.year_end_form(p_country), 'year_start', b.year_start, 'year_end', b.year_end,
    'complete', current_date > b.year_end, 'people', out, 'w3', w3,
    'years', (SELECT json_agg(y ORDER BY y DESC) FROM (SELECT (b.year_end - make_interval(years => g))::date y FROM generate_series(0, 3) g) q));
END $$;
REVOKE ALL ON FUNCTION hr.year_end_list(uuid, text, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.year_end_list(uuid, text, date) TO authenticated;
