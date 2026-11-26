-- 1152: Figures confirmed from official or Big-4 pages opened on 22 Nov 2026.
--   Bangladesh 2026-27 (PwC Tax Summaries, Bangladesh individual taxes on personal income): tax-free threshold 400,000
--     general; 450,000 women and taxpayers aged 65+; 525,000 persons with disabilities and third-gender taxpayers;
--     550,000 gazetted war-wounded freedom fighters; 50,000 more for each disabled child of a parent or guardian.
--     A higher threshold moves every slab up by the same amount, so it is the same as taking the difference off income.
--   Mexico (INEGI press release 1/26): UMA from 1 February 2026 = MXN 117.31 a day, 3,566.22 a month. Employment
--     subsidy (decree of 31 Dec 2025): 15.02% of the monthly UMA = 535.65 a month February to December; January at
--     15.59% of the 2025 monthly UMA (3,439.46) = 536.21. Year 6,428.36 (was 6,427.80).
--   United States 2027 (IRS IR-2026-136, Notice 2026-66): 401(k) 25,500; catch-up 50+ 8,500; ages 60-63 11,750.
--     The 2027 Social Security wage base could not be read from SSA, so it is not loaded.
-- Not loaded (not yet law or not confirmed): Morocco LF 2027, Malaysia YA 2027 rates and relief, the LHDN CP39 file
-- layout (its specification page has moved) — see the tax-year watch.

UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"category","type":"choice","label":"Taxpayer category (tax-free threshold)","default":"general",
   "choices":[["general","General (BDT 400,000)"],["women_65","Woman, or aged 65 or over (BDT 450,000)"],
              ["disabled","Person with a disability, or third gender (BDT 525,000)"],["freedom_fighter","Gazetted war-wounded freedom fighter (BDT 550,000)"]],
   "patches":{"general":{"allowance":0},"women_65":{"allowance":50000},"disabled":{"allowance":125000},"freedom_fighter":{"allowance":150000}}},
  {"key":"disabled_children","type":"count","label":"Disabled children (BDT 50,000 more tax-free each, parent or guardian)","deduction_each":50000}]'::jsonb),
  sources = array_append(sources, 'https://taxsummaries.pwc.com/bangladesh/individual/taxes-on-personal-income'), updated_at = now()
  WHERE country = 'BD';
UPDATE hr.income_tax_next SET params = params || (SELECT jsonb_build_object('options', params->'options') FROM hr.income_tax_tables WHERE country = 'BD')
  WHERE country = 'BD';

UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{rebate,max_amount}', '6428.36'::jsonb),
  sources = array_append(sources, 'https://www.inegi.org.mx/contenidos/saladeprensa/boletines/2026/uma/uma2026.docx'), updated_at = now()
  WHERE country = 'MX';
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb(replace(params->>'basis',
    'Employment subsidy of MXN 535.65 a month (15.02% of the monthly UMA)',
    'Employment subsidy of MXN 535.65 a month February to December (15.02% of the 2026 monthly UMA of 3,566.22) and 536.21 in January (15.59% of the 2025 UMA), 6,428.36 for the year,'))),
  updated_at = now() WHERE country = 'MX';
UPDATE hr.income_tax_next SET params = jsonb_set(params, '{rebate,max_amount}', '6428.36'::jsonb) WHERE country = 'MX' AND params ? 'rebate';

-- US 401(k) limits by year
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('25500' IN d) = 0 THEN
    n2 := replace(d, $q$coalesce((k #>> '{retirement,limit_401k}')::numeric, 24500)$q$,
      $q$coalesce((k #>> '{retirement,limit_401k}')::numeric, CASE WHEN p_start >= date '2027-01-01' THEN 25500 ELSE 24500 END)$q$);
    n2 := replace(n2, $q$coalesce((k #>> '{retirement,catchup_50}')::numeric, 8000)$q$,
      $q$coalesce((k #>> '{retirement,catchup_50}')::numeric, CASE WHEN p_start >= date '2027-01-01' THEN 8500 ELSE 8000 END)$q$);
    n2 := replace(n2, $q$coalesce((k #>> '{retirement,catchup_60_63}')::numeric, 11250)$q$,
      $q$coalesce((k #>> '{retirement,catchup_60_63}')::numeric, CASE WHEN p_start >= date '2027-01-01' THEN 11750 ELSE 11250 END)$q$);
    IF position('THEN 25500 ELSE 24500' IN n2) = 0 OR position('THEN 8500 ELSE 8000' IN n2) = 0 OR position('THEN 11750 ELSE 11250' IN n2) = 0 THEN
      RAISE EXCEPTION '1152: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $check$
DECLARE p jsonb := (SELECT params FROM hr.income_tax_tables WHERE country = 'BD') - 'social_caps'; t numeric;
BEGIN
  -- 1,500,000 salary less the 500,000 salary exemption = 1,000,000
  t := (hr.generic_income_tax(hr.apply_tax_options('BD', p, '{"category":"women_65"}'), 1500000)->>'tax')::numeric;
  IF t <> 67500 THEN RAISE EXCEPTION '1152: BD woman gives %', t; END IF;          -- 450k at 0, 300k at 10%, 250k at 15%
  t := (hr.generic_income_tax(hr.apply_tax_options('BD', p, '{"category":"freedom_fighter"}'), 1500000)->>'tax')::numeric;
  IF t <> 52500 THEN RAISE EXCEPTION '1152: BD freedom fighter gives %', t; END IF; -- 550k at 0, 300k at 10% (30,000), 150k at 15% (22,500)
  t := (hr.generic_income_tax(hr.apply_tax_options('BD', p, '{"category":"general","disabled_children":1}'), 1500000)->>'tax')::numeric;
  IF t <> 67500 THEN RAISE EXCEPTION '1152: BD disabled child gives %', t; END IF;
  t := (hr.generic_income_tax(p, 1500000)->>'tax')::numeric;
  IF t <> 75000 THEN RAISE EXCEPTION '1152: BD general changed to %', t; END IF;
  IF (SELECT (params->'rebate'->>'max_amount')::numeric FROM hr.income_tax_tables WHERE country = 'MX') <> 6428.36 THEN RAISE EXCEPTION '1152: MX'; END IF;
END
$check$;
