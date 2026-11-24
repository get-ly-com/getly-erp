-- 1143: The 10 countries with no published worked example now have hand-worked cases in the deploy gate.
-- Each case was worked by hand from the law's rules (brackets, allowances, deductions), independently of Get-ly's
-- tables, on 22 Nov 2026. Sources are the laws/authorities as reported by Big-4 summaries and news of the gazettes;
-- the authorities' own pages could not all be opened, so these are rule checks, not official examples.
--   CN IIT Law art. 3/6 (resident): 100,000 / 240,000 / 1,200,000 with social 10,000 / 24,000 / 40,000 -> 900 / 14,280 / 313,080
--   TH Revenue Code s.40(1)/48: 300,000 / 600,000 / 3,000,000, social 9,000 -> 0 / 20,600 / 614,300
--   VN Law 109/2025 + Resolution 110/2025: monthly 20m / 50m / 200m (1 dependant) -> 120,000 / 2,458,600 / 46,185,100 a month
--   TR 2026 wage tariff + minimum wage exemption: 396,360 (minimum wage, SGK 59,454) -> 0; 720,000 (SGK 108,000) -> 69,858.77;
--      3,600,000 (SGK at ceiling 445,905) -> 888,552.02
--   EG Law 7/2024: income after social insurance 60,000 / 180,000 / 1,500,000 -> 0 / 21,750 / 377,000
--   GH Act 1178 (from 1 Sep 2026), SSNIT 5.5%: 60,000 / 720,000 a year -> 9,429 / 191,593.20
--   BD Finance Act 2026: 600,000 / 1,500,000 / 6,000,000 -> 0 / 75,000 / 1,260,000
--   LK IR (Amendment) Act 2/2025, Y/A 2026/27: 1,800,000 / 3,600,000 / 6,000,000 -> 0 / 222,000 / 1,032,000
--   MA LF 2025 scale: 72,000 single (CNSS 3,225.60, AMO 1,627.20) -> 194.72; 600,000 (CNSS 3,225.60, AMO 13,560) -> 175,439.33
--   MX Anexo 8 RMF 2026 annual table, above the subsidy limit: 300,000 -> 41,419.91; 2,000,000 -> 545,243.13 (within 0.05:
--      the SAT table rounds each fixed quota). Below the limit the 2026 subsidy (15.02% of the monthly UMA, January at
--      15.59% of the 2025 UMA) is not confirmed from the DOF text, so it is not checked yet.
-- Morocco: the family charge reduction (MAD 500 a year per dependant, at most 6, LF 2025) becomes a tax question.

UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"dependants","type":"count","label":"Dependants for the family charge reduction (MAD 500 a year each, at most 6)","credit_steps":[500,500,500,500,500,500,0]}]'::jsonb),
  updated_at = now() WHERE country = 'MA' AND params->'options' IS NULL;

CREATE OR REPLACE FUNCTION sysadmin.rule_checks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE c record; got numeric; p jsonb; passed int := 0; expired int := 0; fails jsonb := '[]'::jsonb;
BEGIN
  FOR c IN SELECT * FROM (VALUES
    ('CN', 100000::numeric, 10000::numeric, 900::numeric, 0::numeric, date '2026-12-31'),
    ('CN', 240000, 24000, 14280, 0, date '2026-12-31'),
    ('CN', 1200000, 40000, 313080, 0, date '2026-12-31'),
    ('TH', 300000, 9000, 0, 0, date '2026-12-31'),
    ('TH', 600000, 9000, 20600, 0, date '2026-12-31'),
    ('TH', 3000000, 9000, 614300, 0, date '2026-12-31'),
    ('VN', 240000000, 25200000, 1440000, 0, date '2026-12-31'),
    ('VN', 600000000, 58968000, 29503200, 0, date '2026-12-31'),
    ('TR', 396360, 59454, 0, 0.05, date '2026-12-31'),
    ('TR', 720000, 108000, 69858.77, 0, date '2026-12-31'),
    ('TR', 3600000, 445905, 888552.02, 0, date '2026-12-31'),
    ('EG', 60000, 0, 0, 0, date '2026-12-31'),
    ('EG', 180000, 0, 21750, 0, date '2026-12-31'),
    ('EG', 1500000, 0, 377000, 0, date '2026-12-31'),
    ('GH', 60000, 3300, 9429, 0, date '2026-12-31'),
    ('GH', 720000, 39600, 191593.20, 0, date '2026-12-31'),
    ('BD', 600000, 0, 0, 0, date '2027-06-30'),
    ('BD', 1500000, 0, 75000, 0, date '2027-06-30'),
    ('BD', 6000000, 0, 1260000, 0, date '2027-06-30'),
    ('LK', 1800000, 0, 0, 0, date '2027-03-31'),
    ('LK', 3600000, 0, 222000, 0, date '2027-03-31'),
    ('LK', 6000000, 0, 1032000, 0, date '2027-03-31'),
    ('MA', 72000, 4852.80, 194.72, 0, date '2026-12-31'),
    ('MA', 600000, 16785.60, 175439.33, 0, date '2026-12-31'),
    ('MX', 300000, 0, 41419.91, 0.05, date '2026-12-31'),
    ('MX', 2000000, 0, 545243.13, 0.05, date '2026-12-31')
  ) v(country, gross, social, want, tol, year_end)
  LOOP
    IF current_date > c.year_end THEN expired := expired + 1; CONTINUE; END IF;
    p := (SELECT params FROM hr.income_tax_tables WHERE country = c.country) - 'social_caps';
    got := (hr.generic_income_tax(p || jsonb_build_object('_social', jsonb_build_object('Social insurance', c.social)), c.gross)->>'tax')::numeric;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'rule check ' || c.country, 'check', format('yearly %s (contributions %s): Get-ly %s, worked by hand %s', c.gross, c.social, got, c.want)); END IF;
  END LOOP;
  -- Vietnam with one dependant, monthly 200m
  IF current_date <= date '2026-12-31' THEN
    got := (hr.generic_income_tax(hr.apply_tax_options('VN', (SELECT params FROM hr.income_tax_tables WHERE country = 'VN') - 'social_caps', '{"dependants":1}')
             || '{"_social":{"Social insurance":58968000}}'::jsonb, 2400000000)->>'tax')::numeric;
    IF got = 554221200 THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'rule check VN', 'check', format('yearly 2,400,000,000, 1 dependant: Get-ly %s, worked by hand 554221200', got)); END IF;
  END IF;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'expired', expired, 'failures', fails);
END $fn$;
REVOKE ALL ON FUNCTION sysadmin.rule_checks() FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE a jsonb; b jsonb; o jsonb; m jsonb; r jsonb;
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
  r := sysadmin.rule_checks();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean AND (o->>'ok')::boolean AND (m->>'ok')::boolean AND (r->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int + (o->>'passed')::int + (m->>'passed')::int + (r->>'passed')::int,
    'failed', (a->>'failed')::int + (b->>'failed')::int + (o->>'failed')::int + (m->>'failed')::int + (r->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'official', (o->>'passed')::int + (m->>'passed')::int, 'rule_checks', (r->>'passed')::int,
    'failures', (a->'failures') || (b->'failures') || (o->'failures') || (m->'failures') || (r->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END $fn$;
REVOKE ALL ON FUNCTION public.report_tests_gate(text) FROM public;
GRANT EXECUTE ON FUNCTION public.report_tests_gate(text) TO anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.rule_checks(); t numeric;
BEGIN
  IF NOT (r->>'ok')::boolean OR (r->>'passed')::int <> 27 THEN RAISE EXCEPTION '1143: rule checks %', r; END IF;
  -- Morocco, 180,000, married with 2 children (3 dependants): 24,820.18 less 1,500 = 23,320.18
  t := (hr.generic_income_tax(hr.apply_tax_options('MA', (SELECT params FROM hr.income_tax_tables WHERE country = 'MA') - 'social_caps', '{"dependants":3}')
        || '{"_social":{"Social insurance":7293.60}}'::jsonb, 180000)->>'tax')::numeric;
  IF t <> 23320.18 THEN RAISE EXCEPTION '1143: Morocco family reduction gives %', t; END IF;
END
$check$;
