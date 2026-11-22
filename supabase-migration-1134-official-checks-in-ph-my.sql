-- 1134: More payroll checked against the tax authorities, and Malaysia's employee categories.
-- Read 22 Nov 2026:
--   IN  Income Tax Department e-filing Income & Tax Calculator (Income Tax Act 2025, tax year 2026-27, new regime,
--       resident under 60): taxable 12,00,000 -> 0; 12,75,000 -> 74,100; 14,25,000 -> 97,500; 30,00,000 -> 4,99,200;
--       60,00,000 -> 15,78,720 (tax, surcharge and 4% cess). Get-ly exact.
--   PH  BIR Revised Withholding Tax Table, Annex E to RR 11-2018 (from 1 January 2023), monthly: 50,000 -> 5,208.40;
--       100,000 -> 16,875.05; 200,000 -> 43,541.70. Get-ly within 10 centavos (yearly brackets / 12).
--   MY  LHDN Specification for MTD computerised calculation 2026, worked example: married, spouse working
--       (category 3), 3 children, RM5,500 a month, EPF RM605 -> P = 47,000.07, MTD RM110.00. Get-ly RM110.00 once the
--       children are entered.
-- Malaysia employee categories (same specification): spouse not working -> spouse relief RM4,000 and the RM400
--   rebate doubles to RM800 (category 2); qualifying children RM2,000 each (a child 18+ in higher education or a
--   disabled child counts as 4, a disabled child 18+ studying as 8).

UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"spouse_not_working","type":"bool","label":"Married and the spouse has no income (spouse relief RM4,000)",
   "patch":{"allowance":13000,"rebate":{"max_income":35000,"max_amount":800,"marginal_relief":false}}},
  {"key":"children","type":"count","label":"Qualifying children (count a child 18+ in higher education or a disabled child as 4, a disabled child 18+ studying as 8)","deduction_each":2000}]'::jsonb),
  sources = array_append(sources, 'https://www.hasil.gov.my/wp-content/uploads/spesifikasi-kaedah-pengiraan-berkomputer-pcb-2026.pdf'),
  updated_at = now() WHERE country = 'MY';

CREATE OR REPLACE FUNCTION sysadmin.official_checks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c record; got numeric; p jsonb; r jsonb; passed int := 0; fails jsonb := '[]'::jsonb;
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
    ('MY', 'monthly 5,500, EPF 605, 3 children (category 3)', 5500, 110.00, 0.01, 'LHDN MTD specification 2026 example')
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
      WHEN c.country = 'IN' THEN (SELECT round((x->>'tax')::numeric + (x->>'surcharge')::numeric + (x->>'cess')::numeric)
          FROM (SELECT hr.generic_income_tax(p - 'social_caps', c.amount + 75000) x) q)
      WHEN c.country = 'PH' THEN round((hr.generic_income_tax(p - 'social_caps', c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'MY' THEN round((hr.generic_income_tax(hr.apply_tax_options('MY', p - 'social_caps', '{"children":3}')
          || '{"_social":{"EPF":7260}}'::jsonb, c.amount * 12)->>'tax')::numeric / 12, 2)
    END;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'official ' || c.country, 'check', format('%s: Get-ly %s, %s says %s', c.label, got, c.src, c.want)); END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'failures', fails);
END $$;
REVOKE ALL ON FUNCTION sysadmin.official_checks() FROM public, anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.official_checks(); t jsonb;
BEGIN
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION '1134: official checks fail: %', r->'failures'; END IF;
  -- MY category 2 (spouse not working), RM2,500 a month, EPF 11%: 30,000 - 3,300 - 13,000 = 13,700 -> 87 - 800 = 0
  t := hr.generic_income_tax(hr.apply_tax_options('MY', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'MY'), '{"spouse_not_working":true}')
        || '{"_social":{"EPF":3300}}'::jsonb, 30000);
  IF (t->>'tax')::numeric <> 0 THEN RAISE EXCEPTION '1134: MY category 2 gives %', t->>'tax'; END IF;
  -- MY category 2, RM8,000 a month: 96,000 - 4,000 - 13,000 = 79,000 -> LHDN table: 3,700 + 19% of 9,000 = 5,410
  t := hr.generic_income_tax(hr.apply_tax_options('MY', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'MY'), '{"spouse_not_working":true}')
        || '{"_social":{"EPF":10560}}'::jsonb, 96000);
  IF (t->>'tax')::numeric <> 5410 THEN RAISE EXCEPTION '1134: MY category 2 high gives %', t->>'tax'; END IF;
END
$check$;
