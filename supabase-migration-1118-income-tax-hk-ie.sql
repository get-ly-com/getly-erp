-- 1118: Two more income tax rules in the generic engine, and the tables that need them.
--   standard_rate [{from, rate}]  tax is the lower of the progressive tax and these bands applied to net income before
--                                 allowances (gross less expense and social deductions). Hong Kong's standard rate.
--   charges [{label?, exempt_up_to?, bands:[{from, rate}]}]  separate banded charges on gross pay, added to the cess line
--                                 (shown with cess_label). Ireland's Universal Social Charge.
-- Tables (checked 22 Nov 2026; PwC plus an official or Big-4 source each agree on every band):
--   HK 2026/27: 2/6/10/14/17% on 50,000 bands; basic allowance 145,000; MPF up to 18,000 deductible; standard rate 15%
--      (16% above 5,000,000 of net income). Sources: PwC HK; ird.gov.hk budget page; news.gov.hk 2026-02-25.
--   IE 2026, single person: 20% to 44,000, 40% above; personal + employee (PAYE) credits 4,000; USC 0.5% to 12,012,
--      2% to 28,700, 3% to 70,044, 8% above, none if income is 13,000 or less. PRSI stays a social insurance line.
--      Sources: PwC IE; Grant Thornton Ireland payroll summary; Chartered Accountants Ireland Budget 2026.
-- Australia is still left out: the Medicare levy's low-income threshold and LITO phase-out for 2026-27 were not confirmed.
-- The migration fails if a worked example differs.

DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure);
BEGIN
  IF position('standard_rate' IN d) = 0 THEN
    d := replace(d, $q$  tax := hr.bracket_tax(brackets, taxable);
$q$, $q$  tax := hr.bracket_tax(brackets, taxable);
  IF jsonb_typeof(p->'standard_rate') = 'array' THEN
    tax := least(tax, hr.bracket_tax(p->'standard_rate', greatest(gross - expense - social, 0)));
  END IF;
$q$);
    d := replace(d, $q$  cess := (tax + surcharge) * coalesce((p->>'cess_pct')::numeric, 0) / 100;
$q$, $q$  cess := (tax + surcharge) * coalesce((p->>'cess_pct')::numeric, 0) / 100;
  IF jsonb_typeof(p->'charges') = 'array' THEN
    FOR g IN SELECT * FROM jsonb_array_elements(p->'charges') LOOP
      IF jsonb_typeof(g->'bands') = 'array' AND gross > coalesce((g->>'exempt_up_to')::numeric, -1) THEN
        cess := cess + hr.bracket_tax(g->'bands', gross);
      END IF;
    END LOOP;
  END IF;
$q$);
    IF position('standard_rate' IN d) = 0 OR position($q$p->'charges'$q$ IN d) = 0 THEN RAISE EXCEPTION '1118: generic_income_tax patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('HK', 'Year of assessment 2026/27', jsonb_build_object(
  'tax_year', 'Year of assessment 2026/27 (1 April 2026 to 31 March 2027)',
  'basis', 'Salaries tax: progressive rates on income less the employee''s MPF (up to HKD 18,000) and the basic allowance (HKD 145,000; HKD 290,000 married), but never more than the standard rate (15%, 16% above HKD 5,000,000) on income less MPF. Child, dependant and other allowances need the employee''s claim and are not built in.',
  'allowance', 145000,
  'deduct_social', '[{"labels":["MPF"],"max":18000}]'::jsonb,
  'brackets', '[{"from":0,"rate":2},{"from":50000,"rate":6},{"from":100000,"rate":10},{"from":150000,"rate":14},{"from":200000,"rate":17}]'::jsonb,
  'standard_rate', '[{"from":0,"rate":15},{"from":5000000,"rate":16}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/hong-kong-sar/individual/taxes-on-personal-income', 'https://www.ird.gov.hk/eng/tax/budget.htm'], '2026-11-22'),
('IE', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (single person)',
  'basis', 'Income tax at 20% up to EUR 44,000 and 40% above, less the personal and employee (PAYE) tax credits of EUR 2,000 each; plus the Universal Social Charge on gross pay. Married couples, one-parent families and other credits change the band and credits: edit them per employee. PRSI is the social insurance line.',
  'allowance', 0, 'credit', 4000,
  'brackets', '[{"from":0,"rate":20},{"from":44000,"rate":40}]'::jsonb,
  'cess_label', 'Universal Social Charge (USC)',
  'charges', '[{"label":"USC","exempt_up_to":13000,"bands":[{"from":0,"rate":0.5},{"from":12012,"rate":2},{"from":28700,"rate":3},{"from":70044,"rate":8}]}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/ireland/individual/taxes-on-personal-income', 'https://www.grantthornton.ie/'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

DO $check$
DECLARE r jsonb;
BEGIN
  -- HK 400,000 with 18,000 MPF: progressive 22,290 (standard 57,300 is higher)
  r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'HK') || '{"_social":{"MPF":18000}}'::jsonb, 400000);
  IF (r->>'tax')::numeric <> 22290 THEN RAISE EXCEPTION '1118: HK 400,000 gives %', r->>'tax'; END IF;
  -- HK 3,000,000 with 18,000 MPF: standard rate 15% x 2,982,000 = 447,300 (progressive 464,290 is higher)
  r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'HK') || '{"_social":{"MPF":18000}}'::jsonb, 3000000);
  IF (r->>'tax')::numeric <> 447300 THEN RAISE EXCEPTION '1118: HK 3,000,000 gives %', r->>'tax'; END IF;
  -- IE 60,000: tax 8,800 + 6,400 - 4,000 = 11,200; USC 60.06 + 333.76 + 939.00 = 1,332.82
  r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), 60000);
  IF (r->>'tax')::numeric <> 11200 OR (r->>'cess')::numeric <> 1332.82 THEN RAISE EXCEPTION '1118: IE 60,000 gives tax % USC %', r->>'tax', r->>'cess'; END IF;
  -- IE 12,000: under the USC exemption
  r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), 12000);
  IF (r->>'cess')::numeric <> 0 THEN RAISE EXCEPTION '1118: IE 12,000 USC should be 0, got %', r->>'cess'; END IF;
  -- A table without the new settings is unchanged (Kenya example from 1035 style: Ghana 60,000 = 10,254)
  r := hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'GH'), 60000);
  IF (r->>'tax')::numeric <> 10254 THEN RAISE EXCEPTION '1118: GH changed to %', r->>'tax'; END IF;
END
$check$;
