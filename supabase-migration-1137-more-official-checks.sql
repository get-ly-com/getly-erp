-- 1137: More payroll checked against published examples; Hong Kong and Nigeria questions; Indonesia note.
-- Read 22 Nov 2026 (official unless marked Big-4; Big-4 is used only where the authority publishes no example):
--   PK  KPMG, Brief of Finance Act 2026 (Big-4; FBR publishes no table): tax year 2027 salaried, 9 incomes from
--       600,000 (0) to 12,000,000 (3,174,000): Get-ly exact on all 9.
--   HK  IRD 2026/27 budget examples: Mr Cheung, single, 380,000 -> 21,950; Ms Li, single parent with one child,
--       500,000 less 60,000 deductible voluntary MPF -> 200. Get-ly exact (Ms Li once the new questions are used).
--   NG  PwC sample calculation (Big-4; no NRS example published): 25,000,000 gross, pension 2,000,000, rent
--       2,000,000 (relief 20%, max 500,000 -> 400,000) -> 4,176,000. Get-ly exact with the new rent question.
--   RW  PwC sample calculation (Big-4): monthly taxable 4,953,000 -> PAYE 1,449,900 (pension not deducted). Exact.
--   JO  PwC sample calculation (Big-4, 2024 rates, unchanged): 40,000 less 9,000 exemption and 1,000 expenses ->
--       5,000. Exact.
--   ID  PMK 168/2023 worked examples show employers must withhold monthly with the PP 58/2023 TER rates (e.g.
--       30,080,000 x 13% = 3,910,400) and recompute in December. Get-ly spreads the yearly tax evenly, so each
--       month differs from TER though the year's total is the same. The TER tables could not be read reliably
--       from the official scan; noted in the basis until they are loaded.
--   No official or Big-4 numeric example found for BD, LK, TR, EG, VN, TH, CN, MX, GH, MA (checked by hand only).
-- Engine: option type 'amount' (a yearly figure the employee gives, e.g. rent): deduction = pct% of it, at most max.

DO $do$
DECLARE d text := pg_get_functiondef('hr.apply_tax_options(text,jsonb,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('''amount''' IN d) = 0 THEN
    n2 := replace(d, $q$      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'patches') = 'object' THEN$q$,
      $q$      ELSIF d->>'type' = 'amount' THEN
        IF jsonb_typeof(v) = 'number' AND (v#>>'{}')::numeric > 0 THEN
          extra_ded := extra_ded + least((v#>>'{}')::numeric * coalesce((d->>'deduction_pct')::numeric, 100) / 100,
                                         coalesce((d->>'deduction_max')::numeric, 1e15));
        END IF;
      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'patches') = 'object' THEN$q$);
    IF n2 = d THEN RAISE EXCEPTION '1137: apply_tax_options patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"single_parent","type":"bool","label":"Single parent allowance (HKD 145,000)","patch":{"extra_deduction":145000}},
  {"key":"children","type":"count","label":"Children for the child allowance (HKD 140,000 each)","deduction_each":140000}]'::jsonb),
  sources = array_append(sources, 'https://www.ird.gov.hk/eng/pdf/2026/example2627.pdf'), updated_at = now() WHERE country = 'HK';

UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"rent","type":"amount","label":"Rent paid a year for their home (relief 20%, at most NGN 500,000)","deduction_pct":20,"deduction_max":500000}]'::jsonb),
  sources = array_append(sources, 'https://taxsummaries.pwc.com/nigeria/individual/sample-personal-income-tax-calculation'), updated_at = now() WHERE country = 'NG';
UPDATE hr.income_tax_next SET params = params || jsonb_build_object('options', '[
  {"key":"rent","type":"amount","label":"Rent paid a year for their home (relief 20%, at most NGN 500,000)","deduction_pct":20,"deduction_max":500000}]'::jsonb)
  WHERE country = 'NG';

UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb((params->>'basis') ||
  ' Note: employers must withhold each month at the PP 58/2023 TER rate for the employee''s category and recompute in December (PMK 168/2023). Get-ly spreads the yearly tax evenly instead, so monthly amounts differ from TER while the year''s total is the same.')),
  updated_at = now() WHERE country = 'ID' AND position('TER' IN params->>'basis') = 0;
UPDATE hr.income_tax_next SET params = jsonb_set(params, '{basis}', (SELECT params->'basis' FROM hr.income_tax_tables WHERE country = 'ID'))
  WHERE country = 'ID';

-- The extra official cases run alongside the existing ones
CREATE OR REPLACE FUNCTION sysadmin.official_checks_more()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE c record; got numeric; p jsonb; passed int := 0; expired int := 0; year_end date; fails jsonb := '[]'::jsonb;
BEGIN
  FOR c IN SELECT * FROM (VALUES
    ('PK', 'yearly 600,000 salaried', 600000::numeric, 0::numeric, 0::numeric, 'KPMG Brief of Finance Act 2026 (Big-4)'),
    ('PK', 'yearly 1,200,000 salaried', 1200000, 6000, 0, 'KPMG Brief of Finance Act 2026 (Big-4)'),
    ('PK', 'yearly 3,200,000 salaried', 3200000, 316000, 0, 'KPMG Brief of Finance Act 2026 (Big-4)'),
    ('PK', 'yearly 7,000,000 salaried', 7000000, 1424000, 0, 'KPMG Brief of Finance Act 2026 (Big-4)'),
    ('PK', 'yearly 12,000,000 salaried', 12000000, 3174000, 0, 'KPMG Brief of Finance Act 2026 (Big-4)'),
    ('HK', 'yearly 380,000 single (Mr Cheung)', 380000, 21950, 0, 'IRD 2026/27 budget examples'),
    ('HK', 'yearly 500,000 single parent, 1 child, MPF voluntary 60,000 (Ms Li)', 500000, 200, 0, 'IRD 2026/27 budget examples'),
    ('NG', 'yearly 25,000,000, pension 2,000,000, rent 2,000,000', 25000000, 4176000, 0, 'PwC sample calculation (Big-4)'),
    ('RW', 'monthly taxable 4,953,000', 4953000, 1449900, 0, 'PwC sample calculation (Big-4)'),
    ('JO', 'yearly 40,000, expenses 1,000', 40000, 5000, 0, 'PwC sample calculation (Big-4)')
  ) v(country, label, amount, want, tol, src)
  LOOP
    year_end := CASE c.country WHEN 'PK' THEN date '2027-06-30' WHEN 'HK' THEN date '2027-03-31' ELSE date '2026-12-31' END;
    IF current_date > year_end THEN expired := expired + 1; CONTINUE; END IF;
    p := (SELECT params FROM hr.income_tax_tables WHERE country = c.country) - 'social_caps';
    got := CASE
      WHEN c.country = 'PK' THEN (SELECT (x->>'tax')::numeric + (x->>'surcharge')::numeric FROM (SELECT hr.generic_income_tax(p, c.amount) x) q)
      WHEN c.country = 'HK' AND c.label LIKE '%Cheung%' THEN (hr.generic_income_tax(p, c.amount)->>'tax')::numeric
      WHEN c.country = 'HK' THEN (hr.generic_income_tax(hr.apply_tax_options('HK', p, '{"single_parent":true,"children":1,"extra_deduction":60000}'), c.amount)->>'tax')::numeric
      WHEN c.country = 'NG' THEN (hr.generic_income_tax(hr.apply_tax_options('NG', p, '{"rent":2000000}') || '{"_social":{"Pension":2000000}}'::jsonb, c.amount)->>'tax')::numeric
      WHEN c.country = 'RW' THEN round((hr.generic_income_tax(p, c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'JO' THEN (hr.generic_income_tax(hr.apply_tax_options('JO', p, '{"extra_deduction":1000}'), c.amount)->>'tax')::numeric
    END;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'official ' || c.country, 'check', format('%s: Get-ly %s, %s says %s', c.label, got, c.src, c.want)); END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'expired', expired, 'failures', fails);
END $fn$;
REVOKE ALL ON FUNCTION sysadmin.official_checks_more() FROM public, anon, authenticated;

-- The deploy gate runs both sets
CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE a jsonb; b jsonb; o jsonb; m jsonb;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('report_tests_gate'));
  a := sysadmin.report_tests(25);
  b := sysadmin.payroll_tests();
  o := sysadmin.official_checks();
  m := sysadmin.official_checks_more();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean AND (o->>'ok')::boolean AND (m->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int + (o->>'passed')::int + (m->>'passed')::int,
    'failed', (a->>'failed')::int + (b->>'failed')::int + (o->>'failed')::int + (m->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'official', (o->>'passed')::int + (m->>'passed')::int,
    'failures', (a->'failures') || (b->'failures') || (o->'failures') || (m->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END $fn$;
REVOKE ALL ON FUNCTION public.report_tests_gate(text) FROM public;
GRANT EXECUTE ON FUNCTION public.report_tests_gate(text) TO anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.official_checks_more();
BEGIN
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION '1137: checks fail: %', r->'failures'; END IF;
END
$check$;
