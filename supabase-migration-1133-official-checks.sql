-- 1133: Payroll checked against the tax authorities' own published tables, kept as a permanent test.
-- Read 22 Nov 2026 (official PDFs and the ATO legal database):
--   NZ  IRD IR340 2027 weekly PAYE tables (PAYE includes the ACC earners' levy; each row is priced at the middle of
--       its band): $180 -> 22.05, $995 -> 170.53, $2,995 -> 846.09 a week. Get-ly within 2 cents.
--   AU  ATO Schedule 1 (LI 2026/18) sample data: 25 weekly amounts on scales 1 and 2, all exact (migration 1132).
--   ZA  SARS annual deduction tables 2027 tax year (band middles): R150,180 -> 9,212; R300,981 -> 40,827 (under 65),
--       31,062 (65 to 74), 27,813 (75+); R500,539 -> 98,584. Get-ly exact to the rand.
--   NL  Belastingdienst witte maandloon-tabel 2026 (standaard, below AOW age): 1,665 -> 45.42 with tax credit;
--       4,167 -> 905.00 with, 1,506.42 without; 8,334 -> 3,107.67 with. The table works in EUR 4.50 wage bands, so
--       Get-ly is within 15 cents.
--   sysadmin.official_checks()   re-runs all of these; public.report_tests_gate runs it before every deploy.

CREATE OR REPLACE FUNCTION sysadmin.official_checks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c record; got numeric; p jsonb; passed int := 0; fails jsonb := '[]'::jsonb;
BEGIN
  FOR c IN SELECT * FROM (VALUES
    -- country, case, amount in, official answer, tolerance, source
    ('NZ', 'weekly 180 (M code, incl. ACC)', 180::numeric, 22.05::numeric, 0.02::numeric, 'IRD IR340 2027'),
    ('NZ', 'weekly 995 (M code, incl. ACC)', 995, 170.53, 0.02, 'IRD IR340 2027'),
    ('NZ', 'weekly 2,995 (M code, incl. ACC)', 2995, 846.09, 0.02, 'IRD IR340 2027'),
    ('AU', 'weekly 1,134 scale 2', 1134, 181, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 2,899 scale 2', 2899, 768, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 3,653 scale 2', 3653, 1062, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 1,134 scale 1', 1134, 292, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'monthly 3,066.33 scale 2', 3066.33, 286, 0, 'ATO Schedule 1 worked example'),
    ('ZA', 'yearly 150,180 under 65', 150180, 9212, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 under 65', 300981, 40827, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 age 65-74', 300981, 31062, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 age 75+', 300981, 27813, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 500,539 under 65', 500539, 98584, 1, 'SARS annual deduction tables 2027'),
    ('NL', 'monthly 1,665 with tax credit', 1665, 45.42, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 4,167 with tax credit', 4167, 905.00, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 4,167 without tax credit', 4167, 1506.42, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 8,334 with tax credit', 8334, 3107.67, 0.15, 'Belastingdienst witte maandloon-tabel 2026')
  ) v(country, label, amount, want, tol, src)
  LOOP
    p := (SELECT params FROM hr.income_tax_tables WHERE country = c.country);
    got := CASE
      WHEN c.country = 'NZ' THEN
        round(((hr.generic_income_tax(p - 'social_caps', c.amount * 52)->>'tax')::numeric
               + least(c.amount * 52, 156641) * 1.75 / 100) / 52, 2)
      WHEN c.country = 'AU' AND c.label LIKE 'monthly%' THEN hr.ato_monthly(p->'ato_scale', c.amount)
      WHEN c.country = 'AU' AND c.label LIKE '%scale 1' THEN hr.ato_weekly(p #> '{options,0,patch,ato_scale}', c.amount)
      WHEN c.country = 'AU' THEN hr.ato_weekly(p->'ato_scale', c.amount)
      WHEN c.country = 'ZA' THEN round((hr.generic_income_tax(hr.apply_tax_options('ZA', p - 'social_caps',
          CASE WHEN c.label LIKE '%65-74' THEN '{"age":"65"}'::jsonb WHEN c.label LIKE '%75+' THEN '{"age":"75"}'::jsonb ELSE '{}'::jsonb END), c.amount)->>'tax')::numeric)
      WHEN c.country = 'NL' THEN round((hr.generic_income_tax(hr.apply_tax_options('NL', p,
          CASE WHEN c.label LIKE '%without%' THEN '{"no_tax_credit":true}'::jsonb ELSE '{}'::jsonb END), c.amount * 12)->>'tax')::numeric / 12, 2)
    END;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'official ' || c.country, 'check', format('%s: Get-ly %s, %s says %s', c.label, got, c.src, c.want)); END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'failures', fails);
END $$;
REVOKE ALL ON FUNCTION sysadmin.official_checks() FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a jsonb; b jsonb; o jsonb;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('report_tests_gate'));
  a := sysadmin.report_tests(25);
  b := sysadmin.payroll_tests();
  o := sysadmin.official_checks();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean AND (o->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int + (o->>'passed')::int,
    'failed', (a->>'failed')::int + (b->>'failed')::int + (o->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'official', o->'passed',
    'failures', (a->'failures') || (b->'failures') || (o->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END $$;
REVOKE ALL ON FUNCTION public.report_tests_gate(text) FROM public;
GRANT EXECUTE ON FUNCTION public.report_tests_gate(text) TO anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.official_checks();
BEGIN
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION '1133: official checks fail: %', r->'failures'; END IF;
END
$check$;
