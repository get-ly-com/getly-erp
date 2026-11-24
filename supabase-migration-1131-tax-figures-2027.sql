-- 1131: 2027 payroll figures, loaded ahead (switch over on 1 January 2027 through hr.promote_tax_tables, 1130).
-- Research 22 Nov 2026. Only official or law-fixed figures are loaded as final; everything else carries forward with a
-- "pending" note naming what is still to confirm, so the warnings keep showing until it is.
--
-- Engine:
--   hr.income_tax_next.pending  what is still to confirm for that year (null = complete). sysadmin.tax_table_status
--       shows a country again while its next row is pending, as state 'pending'.
--   hr.builtin_overrides        next-year figures for the built-in packs (US, GB, SA, AE) once promoted; a next row
--       whose params has "_builtin": true is promoted here instead of into hr.income_tax_tables.
--       hr.rule_params_for reads overrides first; hr.tax_year_end reads their valid_to.
--
-- Fixes to 2026 (current) figures found on the way:
--   TH  Social Security Fund wage ceiling 17,500 a month from 1 January 2026 (Ministerial Regulation, Royal Gazette
--       12 Dec 2025; KPMG TH tax news flash 157, DLA Piper, Baker McKenzie). Was missing (no cap).
--   VN  dependant deduction 6.2m a month (74.4m a year), Resolution 110/2025/UBTVQH15 (luatvietnam, KPMG VN).
--
-- 2027, final:
--   US  Rev. Proc. 2026-35 (irs.gov, 5 Nov 2026): single 10% from 0, 12% 12,800, 22% 52,025, 24% 109,125, 32% 208,325,
--       35% 264,550, 37% 661,375; married 10% 0, 12% 25,600, 22% 104,050, 24% 218,250, 32% 416,650, 35% 529,100,
--       37% 793,650; standard deduction 16,600 / 33,200. Social Security wage base 192,300 (ssa.gov/cola 2027).
--   PL  ZUS pension and disability limit 300,990 (Monitor Polski 2026 poz. 1098, read from the gazette PDF).
--   RW  RSSB pension 7% + 7% from 1 January 2027 (Presidential Order 086/01 of 12 Dec 2024; EY alert).
--   EG  insurable wage up to 19,300 a month (last step of the Law 148/2019 schedule; PwC, Deloitte).
--   CN  rates, 60,000 deduction and special deductions unchanged; the 2023 notice extends them to 31 Dec 2027.
--   NG  Nigeria Tax Act 2025 bands continue (no annual indexing).
--   SG  CPF at 55 and below unchanged (20% / 17%), ceiling 8,000 (cpf.gov.sg 2027 rates; older workers' rates rise,
--       which the per-employee rate already covers).
--   TH  rates and allowances unchanged; ceiling 17,500 to 2028.
-- 2027, loaded but pending:
--   ES  MEI 1.0% (0.17% employee, 0.83% employer) by RDL 2/2023. Pending: the 2027 maximum base and solidarity rates
--       (Orden de cotización, usually January-February); 2026 values kept meanwhile.
--   IE  Finance (No.2) Bill 2026: single band 46,500, personal and employee credits 2,125 each (married personal 4,250),
--       USC 2% band to 30,300 (KPMG). Pending: Finance Act signature; single-parent and married one-income bands
--       (2026 bands kept, married credit 6,375 = 4,250 + 2,125).
--   BR  IRRF table and Law 15.270 reduction unchanged. Pending: 2027 INSS table and ceiling (January Portaria).
--   KE  PAYE unchanged (Finance Act 2026). Pending: NSSF year 5 limits (Gazette notice, February 2027).
--   GH  PAYE unchanged (2027 Budget: no new taxes). Pending: SSNIT 2027 ceiling.
--   JO  no change announced. Pending: Social Security Corporation 2027 cap.
--   MX  no ISR table change announced. Pending: RMF 2027 Anexo 8.
--   PH  TRAIN schedule permanent; SSS rate unchanged. Pending: SSS 2027 contribution table (MSC range).
--   ID  rates and PTKP unchanged for January (Ministry of Finance, 13 Nov 2026). Pending: JP wage cap from March 2027.
--   VN  unchanged. Pending: 2027 regional minimum wages (unemployment insurance cap).
-- Not loaded (not final): NL (Belastingplan 2027 awaits the Eerste Kamer), TR (2027 tariff late December),
--   MA (PLF 2027 in Parliament), MY (Budget 2027 proposals until the Finance Act).

ALTER TABLE hr.income_tax_next ADD COLUMN IF NOT EXISTS pending text;

CREATE TABLE IF NOT EXISTS hr.builtin_overrides (
  country text PRIMARY KEY,
  params jsonb NOT NULL,
  tax_year text,
  valid_to date,
  sources text[] NOT NULL DEFAULT '{}',
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE hr.builtin_overrides ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.builtin_overrides FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.rule_params_for(p_country text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce((SELECT params FROM hr.builtin_overrides WHERE country = p_country), hr.default_rule_params(p_country), hr.pack_payroll_params(p_country)) $$;

CREATE OR REPLACE FUNCTION hr.tax_year_end(p_country text)
RETURNS date LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce((SELECT valid_to FROM hr.income_tax_tables WHERE country = upper(p_country)),
    (SELECT valid_to FROM hr.builtin_overrides WHERE country = upper(p_country)),
    CASE upper(p_country) WHEN 'GB' THEN date '2027-04-05' WHEN 'US' THEN date '2026-12-31' END) $$;

-- Promotion: built-in rows go to the overrides
DO $do$
DECLARE d text := pg_get_functiondef('hr.promote_tax_tables(date)'::regprocedure); n2 text;
BEGIN
  IF position('builtin_overrides' IN d) = 0 THEN
    n2 := replace(d, $q$    INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on, valid_to)
      VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to)
      ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources,
        checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, updated_at = now();$q$,
    $q$    IF coalesce((n.params->>'_builtin')::boolean, false) THEN
      INSERT INTO hr.builtin_overrides (country, params, tax_year, valid_to, sources)
        VALUES (n.country, n.params - '_builtin', n.tax_year, n.valid_to, n.sources)
        ON CONFLICT (country) DO UPDATE SET params = EXCLUDED.params, tax_year = EXCLUDED.tax_year, valid_to = EXCLUDED.valid_to,
          sources = EXCLUDED.sources, updated_at = now();
    ELSE
      INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on, valid_to)
        VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to)
        ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources,
          checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, updated_at = now();
    END IF;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1131: promote_tax_tables patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Status: a loaded year that is still pending keeps showing
CREATE OR REPLACE FUNCTION sysadmin.tax_table_status(p_days int DEFAULT 60)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('country', c, 'tax_year', y, 'ends_on', e,
      'state', CASE WHEN nx.country IS NOT NULL THEN 'pending' WHEN e IS NULL THEN 'no_end_date' WHEN e < current_date THEN 'ended' ELSE 'ending_soon' END,
      'pending', nx.pending, 'days_left', e - current_date) ORDER BY e NULLS FIRST, c), '[]'::jsonb)
  FROM (SELECT country c, tax_year y, valid_to e FROM hr.income_tax_tables
        UNION ALL SELECT 'GB', 'Tax year 2026/27 (built in)', hr.tax_year_end('GB')
        UNION ALL SELECT 'US', 'Calendar year 2026 (built in)', hr.tax_year_end('US')) x
  LEFT JOIN hr.income_tax_next nx ON nx.country = x.c AND nx.pending IS NOT NULL
  WHERE (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c AND n.pending IS NULL) $$;
REVOKE ALL ON FUNCTION sysadmin.tax_table_status(int) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.platform_tax_tables()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT coalesce(public.am_platform_admin(), false) THEN
    RAISE EXCEPTION 'Platform admins only' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object('soon_days', 60, 'tables', sysadmin.tax_table_status(60),
    'next', (SELECT coalesce(jsonb_agg(jsonb_build_object('country', country, 'tax_year', tax_year, 'from', valid_from, 'pending', pending) ORDER BY valid_from, country), '[]'::jsonb) FROM hr.income_tax_next),
    'all', (SELECT jsonb_agg(jsonb_build_object('country', country, 'tax_year', tax_year, 'ends_on', valid_to) ORDER BY valid_to, country) FROM hr.income_tax_tables));
END $$;
REVOKE ALL ON FUNCTION public.platform_tax_tables() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.platform_tax_tables() TO authenticated;

-- Fixes to the current year
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{social_caps}', coalesce(params->'social_caps', '{}'::jsonb)
    || jsonb_build_object('Social Security Fund', jsonb_build_object('max_wage', 17500,
         'note', 'Social Security Fund: 5% employee and 5% employer on wages up to THB 17,500 a month from 1 January 2026 to 2028 (most 875 each).'))),
  sources = array_append(sources, 'https://kpmg.com/th/en/insights/2026/01/th-tax-news-flash-issue-157.html'), updated_at = now()
  WHERE country = 'TH';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"dependants","type":"count","label":"Registered dependants (VND 6.2 million a month each)","deduction_each":74400000}]'::jsonb),
  sources = array_append(sources, 'https://english.luatvietnam.vn/resolution-no-110-2025-ubtvqh15-dated-october-17-2025-of-the-national-assembly-standing-committee-on-adjustment-of-the-family-circumstance-based-ded-418037-doc1.html'),
  updated_at = now() WHERE country = 'VN';

-- 2027 rows. A helper builds each from the current row plus changes.
CREATE OR REPLACE FUNCTION pg_temp.next_from(p_country text, p_year text, p_patch jsonb, p_pending text, p_sources text[])
RETURNS void LANGUAGE sql AS $$
  INSERT INTO hr.income_tax_next (country, valid_from, valid_to, tax_year, params, sources, pending)
  SELECT country, valid_to + 1, (valid_to + 1 + interval '1 year' - interval '1 day')::date, p_year,
         jsonb_set(params || (p_patch - 'social_caps'), '{tax_year}', to_jsonb(p_year))
           || CASE WHEN p_patch ? 'social_caps' THEN jsonb_build_object('social_caps', coalesce(params->'social_caps', '{}'::jsonb) || (p_patch->'social_caps')) ELSE '{}'::jsonb END,
         sources || p_sources, p_pending
  FROM hr.income_tax_tables WHERE country = p_country
  ON CONFLICT (country) DO UPDATE SET valid_from = EXCLUDED.valid_from, valid_to = EXCLUDED.valid_to, tax_year = EXCLUDED.tax_year,
    params = EXCLUDED.params, sources = EXCLUDED.sources, pending = EXCLUDED.pending, checked_on = current_date $$;

SELECT pg_temp.next_from('PL', 'Calendar year 2027 (tax scale, PIT-2 filed)', jsonb_build_object('social_caps', jsonb_build_object(
    'ZUS emerytalne', jsonb_build_object('max_wage', null, 'annual_max_wage', 300990, 'note', 'Pension 9.76% + 9.76% until pay this calendar year reaches PLN 300,990 (2027).'),
    'ZUS rentowe', jsonb_build_object('max_wage', null, 'annual_max_wage', 300990, 'note', 'Disability 1.5% employee + 6.5% employer until pay this calendar year reaches PLN 300,990 (2027).'))),
  NULL, ARRAY['https://eli.gov.pl/api/acts/MP/2026/1098/text/I/M20261098.pdf']);
SELECT pg_temp.next_from('RW', 'Calendar year 2027 (RRA monthly bands x12)', jsonb_build_object('social_caps', jsonb_build_object(
    'RSSB pension', jsonb_build_object('employee', 7, 'employer', 7, 'note', 'Pension 14% of gross from 1 January 2027, 7% each (Presidential Order 086/01 of 12 December 2024).'))),
  NULL, ARRAY['https://www.ey.com/en_gl/technical/tax-alerts/rwanda-gazettes-presidential-order-revising-contributions-to-compulsory-pension-scheme']);
SELECT pg_temp.next_from('EG', 'Calendar year 2027 (Law 7 of 2024 brackets)', jsonb_build_object('social_caps', jsonb_build_object(
    'Social insurance', jsonb_build_object('max_wage', 19300, 'note', 'Employee 11%, employer 18.75% of the insurable wage, EGP 3,200 to 19,300 a month in 2027 (last step of the Law 148/2019 schedule).'))),
  NULL, ARRAY['https://taxsummaries.pwc.com/egypt/individual/other-taxes']);
SELECT pg_temp.next_from('CN', 'Calendar year 2027 (resident, comprehensive income)', '{}'::jsonb, NULL,
  ARRAY['https://www2.deloitte.com/cn/en/pages/tax/articles/preferential-policies-extended-to-the-end-of-2027.html']);
SELECT pg_temp.next_from('NG', 'Calendar year 2027 (Nigeria Tax Act 2025)', '{}'::jsonb, NULL,
  ARRAY['https://taxsummaries.pwc.com/nigeria/individual/significant-developments']);
SELECT pg_temp.next_from('SG', 'Income of 2027 (year of assessment 2028)', '{}'::jsonb, NULL,
  ARRAY['https://www.cpf.gov.sg/service/article/what-are-the-changes-to-the-cpf-contribution-rates-for-senior-workers-that-will-take-effect-from-1-january-2027']);
SELECT pg_temp.next_from('TH', 'Calendar year 2027', '{}'::jsonb, NULL,
  ARRAY['https://www.dlapiper.com/insights/publications/2025/12/thailands-new-social-security-wage-ceilings-has-officially-published']);
SELECT pg_temp.next_from('ES', 'Calendar year 2027 (single, no children, under 65, permanent contract)', jsonb_build_object('social_caps', jsonb_build_object(
    'MEI', jsonb_build_object('employee', 0.17, 'employer', 0.83, 'max_wage', 5101.20, 'note', 'MEI 2027: 1.0% (0.17% employee, 0.83% employer) by RDL 2/2023. Maximum base still the 2026 one until the 2027 Orden.'))),
  'Maximum contribution base and solidarity rates for 2027 (Orden de cotización, usually January to February); 2026 values used meanwhile.',
  ARRAY['https://www.bbvamijubilacion.es/blog/subida-cotizaciones-seguridad-social-2027-mei/']);
SELECT pg_temp.next_from('IE', 'Calendar year 2027 (single person)', jsonb_build_object(
    'brackets', '[{"from":0,"rate":20},{"from":46500,"rate":40}]'::jsonb, 'credit', 4250,
    'charges', '[{"label":"USC","exempt_up_to":13000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2},{"from":30300,"rate":3},{"from":70044,"rate":8}]}]'::jsonb,
    'options', '[{"key":"status","type":"choice","label":"Tax status","default":"single","choices":[["single","Single, or married and both spouses earn"],["single_parent","Single parent (single person child carer credit)"],["married_one","Married or civil partner, only this person earns"]],
       "patches":{"single_parent":{"brackets":[{"from":0,"rate":20},{"from":48000,"rate":40}],"credit":6150},
                  "married_one":{"brackets":[{"from":0,"rate":20},{"from":53000,"rate":40}],"credit":6375}}}]'::jsonb),
  'Finance (No.2) Act 2026 not yet signed (expected December). Single-parent and married one-income bands for 2027 not yet confirmed (2026 bands 48,000 and 53,000 kept); single person child carer credit assumed unchanged at 1,900.',
  ARRAY['https://kpmg.com/ie/en/insights/tax/finance-bill-2026/employment-tax.html']);
SELECT pg_temp.next_from('BR', 'Calendar year 2027 (monthly IRRF on wages)', '{}'::jsonb,
  '2027 INSS table and ceiling (Portaria Interministerial, usually January); 2026 values used meanwhile.', ARRAY[]::text[]);
SELECT pg_temp.next_from('KE', 'Calendar year 2027', '{}'::jsonb,
  'NSSF year 5 limits from February 2027 (Gazette notice); KES 108,000 kept meanwhile.', ARRAY['https://www.pwc.com/ke/en/assets/pdf/tax-alert-finance-act-2026.pdf']);
SELECT pg_temp.next_from('GH', 'Calendar year 2027', '{}'::jsonb,
  'SSNIT 2027 ceiling (usually announced in January).', ARRAY['https://www.modernghana.com/news/1544205/government-rules-out-new-taxes-in-2027-targets.amp']);
SELECT pg_temp.next_from('JO', 'Calendar year 2027', '{}'::jsonb,
  'Social Security Corporation 2027 wage cap (usually January to February); JOD 3,733 kept meanwhile.', ARRAY[]::text[]);
SELECT pg_temp.next_from('MX', 'Calendar year 2027 (ISR annual table)', '{}'::jsonb,
  'RMF 2027 Anexo 8: confirm the ISR table is unchanged (it is updated when cumulative inflation passes 10%).', ARRAY[]::text[]);
SELECT pg_temp.next_from('PH', 'Calendar year 2027 (TRAIN schedule from 2023)', '{}'::jsonb,
  'SSS 2027 contribution table (monthly salary credit range); 5,000 to 35,000 kept meanwhile.', ARRAY[]::text[]);
SELECT pg_temp.next_from('ID', 'Calendar year 2027 (Article 17 rates)', '{}'::jsonb,
  'BPJS pension (JP) wage cap from March 2027; PTKP increase later in 2027 still being studied.', ARRAY['https://ikpi.or.id/articles/kemenkeu-masih-kaji-dampak-kenaikan-ptkp-di-2027']);
SELECT pg_temp.next_from('VN', 'Calendar year 2027 (PIT Law 109/2025)', '{}'::jsonb,
  '2027 regional minimum wages (unemployment insurance cap); 106.2m kept meanwhile.', ARRAY[]::text[]);

-- US 2027, built in
INSERT INTO hr.income_tax_next (country, valid_from, valid_to, tax_year, params, sources, pending)
VALUES ('US', '2027-01-01', '2027-12-31', 'Calendar year 2027',
  hr.default_rule_params('US') || jsonb_build_object('_builtin', true, 'tax_year', 2027,
    'federal', jsonb_build_object(
      'single', jsonb_build_object('standard_deduction', 16600, 'brackets', '[{"from":0,"rate":10},{"from":12800,"rate":12},{"from":52025,"rate":22},{"from":109125,"rate":24},{"from":208325,"rate":32},{"from":264550,"rate":35},{"from":661375,"rate":37}]'::jsonb),
      'married', jsonb_build_object('standard_deduction', 33200, 'brackets', '[{"from":0,"rate":10},{"from":25600,"rate":12},{"from":104050,"rate":22},{"from":218250,"rate":24},{"from":416650,"rate":32},{"from":529100,"rate":35},{"from":793650,"rate":37}]'::jsonb)),
    'social_security', jsonb_build_object('rate', 6.2, 'wage_base', 192300)),
  ARRAY['https://www.irs.gov/newsroom/irs-releases-tax-inflation-adjustments-for-tax-year-2027-taxpayers-continue-to-benefit-from-the-working-families-tax-cuts', 'https://www.ssa.gov/cola/factsheets/2027.html'], NULL)
ON CONFLICT (country) DO UPDATE SET params = EXCLUDED.params, sources = EXCLUDED.sources, tax_year = EXCLUDED.tax_year, pending = NULL;

-- Checks
DO $check$
DECLARE s jsonb; ok boolean := false; r jsonb;
BEGIN
  -- Current-year fixes
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(hr.pack_payroll_params('TH')->'social') x WHERE x->>'label' = 'Social Security Fund' AND (x->>'max_wage')::numeric = 17500) THEN
    RAISE EXCEPTION '1131: TH ceiling missing'; END IF;
  r := hr.generic_income_tax(hr.apply_tax_options('VN', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'VN'), '{"dependants":1}'), 300000000);
  -- 300m - 186m - 74.4m = 39.6m at 5% = 1.98m
  IF (r->>'tax')::numeric <> 1980000 THEN RAISE EXCEPTION '1131: VN dependant gives %', r->>'tax'; END IF;
  -- Next rows
  IF (SELECT count(*) FROM hr.income_tax_next) < 18 THEN RAISE EXCEPTION '1131: next rows missing'; END IF;
  IF (SELECT valid_from FROM hr.income_tax_next WHERE country = 'PL') <> '2027-01-01' THEN RAISE EXCEPTION '1131: PL starts wrong'; END IF;
  -- Status: complete next rows silence the warning; pending ones keep showing as pending
  s := sysadmin.tax_table_status(60);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(s) x WHERE x->>'country' IN ('PL', 'US', 'CN')) THEN RAISE EXCEPTION '1131: complete rows still warn: %', s; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s) x WHERE x->>'country' = 'ES' AND x->>'state' = 'pending') THEN RAISE EXCEPTION '1131: pending ES not shown'; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s) x WHERE x->>'country' = 'NL' AND x->>'state' = 'ending_soon') THEN RAISE EXCEPTION '1131: NL not warned'; END IF;
  -- A dry run of 1 January 2027, rolled back
  BEGIN
    PERFORM hr.promote_tax_tables(date '2027-01-01');
    IF (hr.rule_params_for('US') #>> '{social_security,wage_base}')::numeric <> 192300 OR hr.tax_year_end('US') <> '2027-12-31' THEN RAISE EXCEPTION '1131: US not promoted'; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(hr.rule_params_for('US')->'federal'->'single'->'brackets') x WHERE (x->>'from')::numeric = 12400) THEN RAISE EXCEPTION '1131: US brackets still 2026'; END IF;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(hr.pack_payroll_params('PL')->'social') x WHERE x->>'label' = 'ZUS emerytalne' AND (x->>'annual_max_wage')::numeric = 300990) THEN RAISE EXCEPTION '1131: PL not promoted'; END IF;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(hr.pack_payroll_params('RW')->'social') x WHERE x->>'label' = 'RSSB pension' AND (x->>'employee')::numeric = 7) THEN RAISE EXCEPTION '1131: RW not promoted'; END IF;
    -- IE 2027 single 60,000: 46,500 x 20% + 13,500 x 40% = 9,300 + 5,400 - 4,250 = 10,450; USC 60.06 + 365.76 + 891.00 = 1,316.82
    r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), 60000);
    IF (r->>'tax')::numeric <> 10450 OR (r->>'cess')::numeric <> 1316.82 THEN RAISE EXCEPTION '1131: IE 2027 gives % / %', r->>'tax', r->>'cess'; END IF;
    IF EXISTS (SELECT 1 FROM hr.income_tax_next) THEN RAISE EXCEPTION '1131: rows left after promotion'; END IF;
    ok := true;
    RAISE EXCEPTION 'tax_2027_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'tax_2027_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1131: dry run did not finish'; END IF;
END
$check$;
