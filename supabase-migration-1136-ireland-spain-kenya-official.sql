-- 1136: Ireland, Spain and Kenya checked against the tax authorities; Ireland's Home Carer Credit and reduced USC.
-- Read 22 Nov 2026:
--   IE  revenue.ie "How your Income Tax is calculated": Ruth, single, EUR 4,000 a month -> 533.32 (Revenue rounds the
--       monthly credit to 333.34; Get-ly 533.33). Sarah, married one income with the Home Carer Tax Credit (1,950),
--       EUR 1,100 a week -> 83.27 (Get-ly 83.27 once the credit is entered).
--       revenue.ie "Calculating your USC": 25,000 -> 319.82; 50,000 -> 1,032.82; 75,000 -> 2,030.62; full medical card,
--       50,000 (reduced rates: 0.5% to 12,012, 2% on the rest, income 60,000 or less) -> 819.82.
--   ES  Agencia Tributaria publishes two 2026 algorithms (1 Jan-9 Sep and from 10 Sep). Compared in full: the only
--       change is Real Decreto-ley 23/2026 extending the Ceuta/Melilla withholding reduction to La Palma residents,
--       which Get-ly does not build in for any of those places. Algorithm worked example: scale on 24,000 -> 5,365.50.
--   KE  KRA eCitizen PAYE calculator, November 2026, gross 100,000 with NSSF (both tiers) 6,000, SHIF 2,750 and the
--       Affordable Housing Levy 1,500 deducted: taxable 89,750 -> tax 21,708.35 less relief 2,400 = 19,308.35
--       (Get-ly 19,308.33: KRA's monthly band is 8,333, Get-ly's a twelfth of 100,000).
-- Engine: a charge (hr.generic_income_tax charges) may carry income_to: it applies only when gross pay is at most that.

DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure); n2 text;
BEGIN
  IF position('income_to' IN d) = 0 THEN
    n2 := replace(d, $q$IF jsonb_typeof(g->'bands') = 'array' AND gross > coalesce((g->>'exempt_up_to')::numeric, -1) THEN$q$,
      $q$IF jsonb_typeof(g->'bands') = 'array' AND gross > coalesce((g->>'exempt_up_to')::numeric, -1) AND gross <= coalesce((g->>'income_to')::numeric, gross) THEN$q$);
    IF n2 = d THEN RAISE EXCEPTION '1136: generic_income_tax patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Ireland questions (2026 row and the 2027 row loaded in 1131)
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{options}', (params->'options') || '[
  {"key":"home_carer","type":"bool","label":"Home Carer Tax Credit (EUR 1,950; married, spouse cares for a dependant at home)","patch":{"extra_credit":1950}},
  {"key":"reduced_usc","type":"bool","label":"Reduced USC: full medical card, or aged 70 or over, and income EUR 60,000 or less",
   "patch":{"charges":[{"label":"USC (reduced rates)","exempt_up_to":13000,"income_to":60000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2}]},
                       {"label":"USC","exempt_up_to":60000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2},{"from":28700,"rate":3},{"from":70044,"rate":8}]}]}}]'::jsonb),
  sources = sources || ARRAY['https://www.revenue.ie/en/jobs-and-pensions/calculating-your-income-tax/how-income-tax-is-calculated.aspx', 'https://www.revenue.ie/en/jobs-and-pensions/usc/calculating-usc.aspx'],
  updated_at = now() WHERE country = 'IE';
UPDATE hr.income_tax_next SET params = jsonb_set(params, '{options}', (params->'options') || '[
  {"key":"home_carer","type":"bool","label":"Home Carer Tax Credit (EUR 2,050 in 2027; married, spouse cares for a dependant at home)","patch":{"extra_credit":2050}},
  {"key":"reduced_usc","type":"bool","label":"Reduced USC: full medical card, or aged 70 or over, and income EUR 60,000 or less",
   "patch":{"charges":[{"label":"USC (reduced rates)","exempt_up_to":13000,"income_to":60000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2}]},
                       {"label":"USC","exempt_up_to":60000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2},{"from":30300,"rate":3},{"from":70044,"rate":8}]}]}}]'::jsonb)
  WHERE country = 'IE';

-- Spain: say what the September 2026 algorithm added
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb((params->>'basis') ||
  ' Residents of Ceuta, Melilla and (from 10 September 2026, Real Decreto-ley 23/2026) La Palma get a reduced withholding rate, which is not built in.')),
  sources = array_append(sources, 'https://sede.agenciatributaria.gob.es/static_files/Sede/Programas_ayuda/Retenciones/2026/Algoritmo%20Retenciones-2026_10sept.pdf'),
  updated_at = now() WHERE country = 'ES' AND position('La Palma' IN params->>'basis') = 0;

CREATE OR REPLACE FUNCTION sysadmin.official_checks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE c record; got numeric; p jsonb; passed int := 0; expired int := 0; year_end date; fails jsonb := '[]'::jsonb;
BEGIN
  FOR c IN SELECT * FROM (VALUES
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
    ('NL', 'monthly 8,334 with tax credit', 8334, 3107.67, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('IN', 'taxable 12,00,000 (rebate)', 1200000, 0, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 12,75,000', 1275000, 74100, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 14,25,000', 1425000, 97500, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 30,00,000', 3000000, 499200, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 60,00,000 (surcharge)', 6000000, 1578720, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('PH', 'monthly 50,000', 50000, 5208.40, 0.10, 'BIR Annex E RR 11-2018'),
    ('PH', 'monthly 100,000', 100000, 16875.05, 0.10, 'BIR Annex E RR 11-2018'),
    ('PH', 'monthly 200,000', 200000, 43541.70, 0.10, 'BIR Annex E RR 11-2018'),
    ('MY', 'monthly 5,500, EPF 605, 3 children (category 3)', 5500, 110.00, 0.01, 'LHDN MTD specification 2026 example'),
    ('US', 'monthly 5,000 single', 5000, 418.33, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('US', 'monthly 10,000 married', 10000, 836.67, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('US', 'monthly 20,000 single', 20000, 4008.67, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('GB', 'monthly 3,000 code 1257L', 3000, 390.20, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 6,000 code 1257L', 6000, 1352.00, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 12,000 code 1257L', 12000, 3778.10, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 3,000 code K475', 3000, 730.00, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 3,000 code BR', 3000, 600.00, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('IE', 'monthly 4,000 single (income tax)', 4000, 533.32, 0.02, 'revenue.ie: how your Income Tax is calculated (Ruth)'),
    ('IE', 'weekly 1,100 married one income, home carer (income tax)', 1100, 83.27, 0.02, 'revenue.ie: how your Income Tax is calculated (Sarah)'),
    ('IE', 'yearly 25,000 USC', 25000, 319.82, 0, 'revenue.ie: calculating your USC (Jacob)'),
    ('IE', 'yearly 50,000 USC', 50000, 1032.82, 0, 'revenue.ie: calculating your USC (Sadhbh)'),
    ('IE', 'yearly 75,000 USC', 75000, 2030.62, 0, 'revenue.ie: calculating your USC (Cian)'),
    ('IE', 'yearly 50,000 USC reduced (medical card)', 50000, 819.82, 0, 'revenue.ie: calculating your USC (Donnchadh)'),
    ('ES', 'withholding scale on a base of 24,000', 24000, 5365.50, 0, 'Agencia Tributaria withholding algorithm 2026 example'),
    ('KE', 'monthly gross 100,000 (NSSF 6,000, SHIF 2,750, AHL 1,500)', 100000, 19308.35, 0.05, 'KRA eCitizen PAYE calculator, November 2026')
  ) v(country, label, amount, want, tol, src)
  LOOP
    year_end := CASE c.country WHEN 'NZ' THEN date '2027-03-31' WHEN 'AU' THEN date '2027-06-30' WHEN 'ZA' THEN date '2027-02-28'
         WHEN 'IN' THEN date '2027-03-31' WHEN 'GB' THEN date '2027-04-05' WHEN 'PH' THEN date '2099-12-31' ELSE date '2026-12-31' END;
    IF current_date > year_end THEN
      expired := expired + 1;
      CONTINUE;
    END IF;
    p := CASE WHEN c.country IN ('US', 'GB') THEN hr.rule_params_for(c.country) ELSE (SELECT params FROM hr.income_tax_tables WHERE country = c.country) END;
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
      WHEN c.country = 'IN' THEN (SELECT round((x->>'tax')::numeric + (x->>'surcharge')::numeric + (x->>'cess')::numeric)
          FROM (SELECT hr.generic_income_tax(p - 'social_caps', c.amount + 75000) x) q)
      WHEN c.country = 'PH' THEN round((hr.generic_income_tax(p - 'social_caps', c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'MY' THEN round((hr.generic_income_tax(hr.apply_tax_options('MY', p - 'social_caps', '{"children":3}')
          || '{"_social":{"EPF":7260}}'::jsonb, c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'US' THEN round(hr.bracket_tax(p #> ARRAY['federal', CASE WHEN c.label LIKE '%married' THEN 'married' ELSE 'single' END, 'brackets'],
          greatest(c.amount * 12 - (p #>> ARRAY['federal', CASE WHEN c.label LIKE '%married' THEN 'married' ELSE 'single' END, 'standard_deduction'])::numeric, 0)) / 12, 2)
      WHEN c.country = 'GB' THEN (SELECT u.tax FROM hr.uk_tax(split_part(c.label, 'code ', 2), c.amount, p, 12) u)
      WHEN c.country = 'IE' AND c.label LIKE 'monthly%' THEN round((hr.generic_income_tax(p, c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'IE' AND c.label LIKE 'weekly%' THEN round((hr.generic_income_tax(hr.apply_tax_options('IE', p, '{"status":"married_one","home_carer":true}'), c.amount * 52)->>'tax')::numeric / 52, 2)
      WHEN c.country = 'IE' AND c.label LIKE '%reduced%' THEN (hr.generic_income_tax(hr.apply_tax_options('IE', p, '{"reduced_usc":true}'), c.amount)->>'cess')::numeric
      WHEN c.country = 'IE' THEN (hr.generic_income_tax(p, c.amount)->>'cess')::numeric
      WHEN c.country = 'ES' THEN hr.bracket_tax(p->'brackets', c.amount)
      WHEN c.country = 'KE' THEN round((hr.generic_income_tax((p - 'social_caps') || jsonb_build_object('_social', jsonb_build_object(
          'NSSF', least(c.amount, 108000) * 0.06 * 12, 'SHIF', c.amount * 0.0275 * 12, 'Affordable Housing Levy', c.amount * 0.015 * 12)), c.amount * 12)->>'tax')::numeric / 12, 2)
    END;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'official ' || c.country, 'check', format('%s: Get-ly %s, %s says %s', c.label, got, c.src, c.want)); END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'expired', expired, 'failures', fails);
END $fn$;
REVOKE ALL ON FUNCTION sysadmin.official_checks() FROM public, anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.official_checks(); t jsonb;
BEGIN
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION '1136: official checks fail: %', r->'failures'; END IF;
  -- Reduced USC does not apply above 60,000: 75,000 with the option still pays 2,030.62
  t := hr.generic_income_tax(hr.apply_tax_options('IE', (SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), '{"reduced_usc":true}'), 75000);
  IF (t->>'cess')::numeric <> 2030.62 THEN RAISE EXCEPTION '1136: reduced USC above the limit gives %', t->>'cess'; END IF;
END
$check$;
