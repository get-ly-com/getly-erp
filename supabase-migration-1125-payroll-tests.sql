-- 1125: End-to-end payroll tests for every country Get-ly has payroll figures for (hand-built SA, AE, GB, US and every
-- country in hr.income_tax_tables). For each one, a throwaway rule pack, employee and payroll profile are made, a full
-- November 2026 payslip is worked out with hr.rule_calc, and everything is rolled back. Checks:
--   the payslip is produced; gross equals the salary; nothing is negative; net pay is not negative
--   the totals equal the sum of the payslip lines (tax, employee and employer contributions)
--   countries with tax tables never show "Income tax is not worked out yet"
--   known payslips match the worked examples of migrations 1121-1124 (AU, NZ, ES, NL, BR, PL, CN)
-- The deploy gate (public.report_tests_gate, scripts/deploy.mjs) now runs these with the report tests.
-- Run: select sysadmin.payroll_tests();

CREATE OR REPLACE FUNCTION sysadmin.payroll_tests()
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1);
  c text; sal numeric; r jsonb; v_pack uuid; v_emp uuid;
  passed int := 0; fails jsonb := '[]'::jsonb; n int := 0;
  s_tax numeric; s_emp numeric; s_er numeric; net numeric; want record; got numeric;
  cases jsonb := '[
    {"c":"AU","sal":5000,"code":"income_tax","want":701.67},
    {"c":"AU","sal":5000,"code":"income_tax_cess","want":100.00},
    {"c":"NZ","sal":5000,"code":"income_tax","want":851.71},
    {"c":"ES","sal":2500,"code":"income_tax","want":410.50},
    {"c":"NL","sal":4166.67,"code":"income_tax","want":904.97},
    {"c":"BR","sal":6000,"code":"income_tax","want":385.10},
    {"c":"PL","sal":8333.33,"code":"income_tax","want":532.90},
    {"c":"CN","sal":16666.67,"code":"income_tax","want":698.33}
  ]'::jsonb;
BEGIN
  FOR c IN SELECT x FROM (SELECT unnest(ARRAY['SA','AE','GB','US']) x UNION SELECT country FROM hr.income_tax_tables) z ORDER BY 1 LOOP
    CONTINUE WHEN hr.rule_params_for(c) IS NULL;
    n := n + 1;
    FOR sal IN SELECT unnest(ARRAY[3000, 12000]::numeric[] || coalesce((SELECT array_agg((e->>'sal')::numeric) FROM jsonb_array_elements(cases) e WHERE e->>'c' = c), '{}')) LOOP
      BEGIN
        INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params)
          VALUES (t, c, 'zz payroll test ' || c, 'USD', hr.rule_params_for(c)) RETURNING id INTO v_pack;
        INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date)
          VALUES (t, 2000000000 - (n * 10 + (SELECT count(*) FROM jsonb_array_elements(fails)) % 10)::int, 'Payroll', 'Test ' || c || ' ' || sal, '2026-01-01') RETURNING id INTO v_emp;
        INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, is_national)
          VALUES (v_emp, t, v_pack, sal, true);
        r := hr.rule_calc(t, v_emp, '2026-11-01', '2026-11-30', 'salary', NULL, NULL, 0, 0);
        RAISE EXCEPTION 'payroll_test_rollback';
      EXCEPTION WHEN raise_exception THEN
        IF sqlerrm <> 'payroll_test_rollback' THEN RAISE; END IF;
      WHEN others THEN
        fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', 'payslip failed for ' || sal, 'error', sqlerrm); r := NULL;
        CONTINUE;
      END;

      IF r IS NULL THEN fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', 'no payslip for ' || sal); CONTINUE; END IF;
      SELECT coalesce(sum((i->>'amount')::numeric) FILTER (WHERE i->>'kind' = 'tax'), 0),
             coalesce(sum((i->>'amount')::numeric) FILTER (WHERE i->>'kind' = 'employee'), 0),
             coalesce(sum((i->>'amount')::numeric) FILTER (WHERE i->>'kind' = 'employer'), 0)
        INTO s_tax, s_emp, s_er FROM jsonb_array_elements(r->'items') i;
      net := (r->>'gross')::numeric - (r->>'income_tax')::numeric - (r->>'employee_contributions')::numeric - (r->>'other_deductions')::numeric;

      IF abs((r->>'gross')::numeric - sal) <= 0.01 THEN passed := passed + 1;
      ELSE fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', format('gross %s for salary %s', r->>'gross', sal)); END IF;
      IF (r->>'income_tax')::numeric >= 0 AND (r->>'employee_contributions')::numeric >= 0 AND (r->>'employer_contributions')::numeric >= 0 AND net >= 0 THEN passed := passed + 1;
      ELSE fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', format('negative amount or net pay for %s', sal), 'payslip', r - 'items'); END IF;
      IF abs(s_tax - (r->>'income_tax')::numeric) <= 0.01 AND abs(s_emp - (r->>'employee_contributions')::numeric) <= 0.01 AND abs(s_er - (r->>'employer_contributions')::numeric) <= 0.01 THEN passed := passed + 1;
      ELSE fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', format('totals differ from the lines for %s', sal), 'lines', jsonb_build_array(s_tax, s_emp, s_er), 'payslip', r - 'items'); END IF;
      IF EXISTS (SELECT 1 FROM hr.income_tax_tables x WHERE x.country = c) THEN
        IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r->'items') i WHERE i->>'code' = 'tax_note') THEN passed := passed + 1;
        ELSE fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', 'income tax not worked out although the country has a table'); END IF;
      END IF;
      FOR want IN SELECT e->>'code' code, (e->>'want')::numeric amt FROM jsonb_array_elements(cases) e WHERE e->>'c' = c AND (e->>'sal')::numeric = sal LOOP
        SELECT coalesce(sum((i->>'amount')::numeric), 0) INTO got FROM jsonb_array_elements(r->'items') i WHERE i->>'code' = want.code;
        IF abs(got - want.amt) <= 0.10 THEN passed := passed + 1;
        ELSE fails := fails || jsonb_build_object('report', 'payroll ' || c, 'check', format('%s on %s is %s, expected %s', want.code, sal, got, want.amt)); END IF;
      END LOOP;
    END LOOP;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'countries', n, 'failures', fails);
END $$;
REVOKE ALL ON FUNCTION sysadmin.payroll_tests() FROM public, anon, authenticated;

-- Deploy gate: report tests and payroll tests together
CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a jsonb; b jsonb;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('report_tests_gate'));
  a := sysadmin.report_tests(25);
  b := sysadmin.payroll_tests();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int, 'failed', (a->>'failed')::int + (b->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'failures', (a->'failures') || (b->'failures'));
END $$;
REVOKE ALL ON FUNCTION public.report_tests_gate(text) FROM public;
GRANT EXECUTE ON FUNCTION public.report_tests_gate(text) TO anon, authenticated;
