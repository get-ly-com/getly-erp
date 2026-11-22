-- 1121: New Zealand and Singapore payroll tax tables for the generic engine (hr.income_tax_tables, see 1035/1118).
-- Checked 22 Nov 2026:
--   NZ 2026/27 (1 April 2026 to 31 March 2027): PAYE 10.5% to 15,600, 17.5% to 53,500, 30% to 78,100, 33% to 180,000,
--      39% above (unchanged from 2025/26). ACC earners' levy 1.75% on earnings up to 156,641 (max 2,741.22).
--      Sources: IRD IR335 employer's guide and Payroll Calculations & Business Rules Spec 2026; ird.govt.nz ACC earners'
--      levy rates page; PwC NZ.
--   SG: employers do not withhold income tax from residents' pay; IRAS assesses it once a year (the employer files
--      IR8A). So the table deducts no tax each month. Resident rates from YA 2024 are recorded in the basis note
--      (0% first 20,000 ... 24% above 1,000,000; 199,150 on the first 1,000,000, as in IRAS's table).
--      CPF ordinary wage ceiling 8,000 a month from 1 January 2026; employee 20%, employer 17% at age 55 and below.
--      Sources: iras.gov.sg individual income tax rates; CPF Board contribution rates 2026.
-- Australia is still left out: the ATO has not published the 2026-27 Medicare levy low-income thresholds.
-- The migration fails if a worked example differs.

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('NZ', 'Tax year 2026/27', jsonb_build_object(
  'tax_year', 'Tax year 2026/27 (1 April 2026 to 31 March 2027), tax code M',
  'basis', 'PAYE at 10.5% to NZD 15,600, 17.5% to 53,500, 30% to 78,100, 33% to 180,000 and 39% above, worked out on the yearly equivalent of each pay. For tax code M (main job). Secondary codes (S, SH, ST, SA), student loans, the independent earner tax credit and KiwiSaver employee rates the person chose are not built in: edit them per employee. The ACC earners'' levy is its own line.',
  'allowance', 0,
  'brackets', '[{"from":0,"rate":10.5},{"from":15600,"rate":17.5},{"from":53500,"rate":30},{"from":78100,"rate":33},{"from":180000,"rate":39}]'::jsonb,
  'social_caps', jsonb_build_object('ACC earners'' levy', jsonb_build_object('add', true, 'employee', 1.75, 'employer', 0, 'max_wage', 13053.42,
     'note', 'ACC earners'' levy 2026/27: 1.75% of earnings up to NZD 156,641 a year (13,053.42 a month), deducted with PAYE.'))),
  ARRAY['https://www.ird.govt.nz/income-tax/income-tax-for-individuals/acc-clients-and-carers/acc-earners-levy-rates', 'https://taxsummaries.pwc.com/new-zealand/individual/taxes-on-personal-income'], '2026-11-22'),
('SG', 'Year of assessment 2027 (income of 2026)', jsonb_build_object(
  'tax_year', 'Income of 2026 (year of assessment 2027)',
  'basis', 'No income tax is taken from pay: IRAS assesses residents once a year and the employer reports pay on Form IR8A. For reference, resident rates from YA 2024: 0% on the first SGD 20,000, then 2% to 30,000, 3.5% to 40,000, 7% to 80,000, 11.5% to 120,000, 15% to 160,000, 18% to 200,000, 19% to 240,000, 19.5% to 280,000, 20% to 320,000, 22% to 500,000, 23% to 1,000,000 and 24% above. CPF is on ordinary wages up to SGD 8,000 a month; the rates shown are for age 55 and below (lower above 55: edit per employee).',
  'allowance', 0,
  'brackets', '[]'::jsonb,
  'social_caps', jsonb_build_object('CPF', jsonb_build_object('max_wage', 8000,
     'note', 'CPF 2026: 20% employee and 17% employer on ordinary wages up to SGD 8,000 a month (age 55 and below; citizens and permanent residents).'))),
  ARRAY['https://www.iras.gov.sg/taxes/individual-income-tax/basics-of-individual-income-tax/tax-residency-and-tax-rates/individual-income-tax-rates', 'https://www.cpf.gov.sg/employer/employer-obligations/how-much-cpf-contributions-to-pay'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

DO $check$
DECLARE r jsonb; s jsonb;
BEGIN
  -- NZ 60,000: 1,638 + 6,632.50 + 1,950 = 10,220.50
  r := hr.generic_income_tax((SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'NZ'), 60000);
  IF (r->>'tax')::numeric <> 10220.50 THEN RAISE EXCEPTION '1121: NZ 60,000 gives %', r->>'tax'; END IF;
  -- NZ 200,000: 1,638 + 6,632.50 + 7,380 + 33,627 + 7,800 = 57,077.50
  r := hr.generic_income_tax((SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'NZ'), 200000);
  IF (r->>'tax')::numeric <> 57077.50 THEN RAISE EXCEPTION '1121: NZ 200,000 gives %', r->>'tax'; END IF;
  -- NZ payroll shows the ACC levy line with its cap
  s := hr.pack_payroll_params('NZ');
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'ACC earners'' levy' AND (x->>'employee')::numeric = 1.75 AND (x->>'max_wage')::numeric = 13053.42) THEN
    RAISE EXCEPTION '1121: NZ ACC levy line missing: %', s->'social'; END IF;
  -- SG: no tax withheld, CPF capped at 8,000
  r := hr.generic_income_tax((SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'SG'), 120000);
  IF (r->>'tax')::numeric <> 0 THEN RAISE EXCEPTION '1121: SG should withhold nothing, got %', r->>'tax'; END IF;
  s := hr.pack_payroll_params('SG');
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'CPF' AND (x->>'max_wage')::numeric = 8000) THEN
    RAISE EXCEPTION '1121: SG CPF cap missing: %', s->'social'; END IF;
  IF (s->'to_check') ? 'income_tax.brackets' THEN RAISE EXCEPTION '1121: SG still asks to check brackets'; END IF;
END
$check$;
