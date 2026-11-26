-- 1106: Income tax tables for Ghana, Rwanda and Thailand (checked 22 Nov 2026, two sources agree on every band).
-- Left out on purpose: Hong Kong (tax is the lower of progressive and the 15%/16% standard rate), Ireland (USC is a
-- separate charge) and Australia (2% Medicare levy). The generic engine cannot do those yet and would under-withhold.
-- Uganda, Tanzania, Zambia, New Zealand, Singapore and Botswana had only one source or disputed bands: not loaded.
-- The migration fails if a worked example differs.

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('GH', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'From 1 September 2026 (Act 1178 schedule; GRA monthly bands x12)',
  'basis', 'Chargeable income after the employee''s SSNIT (5.5% of basic). January to August 2026 used the older schedule. Reliefs (marriage, child education, aged dependant) need the employee''s claim and are not built in.',
  'allowance', 0, 'deduct_social', true,
  'brackets', '[{"from":0,"rate":0},{"from":7056,"rate":5},{"from":8016,"rate":10},{"from":9216,"rate":17.5},{"from":44016,"rate":25},{"from":236016,"rate":30},{"from":600000,"rate":35}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/ghana/individual/taxes-on-personal-income', 'https://gra.gov.gh/domestic-tax/tax-types/paye/'], '2026-11-22'),
('RW', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (RRA monthly bands x12)',
  'basis', 'Employment income before RSSB pension, which is not deducted for PAYE. Monthly bands: nil to RWF 60,000, 10% to 100,000, 20% to 200,000, 30% above.',
  'allowance', 0,
  'brackets', '[{"from":0,"rate":0},{"from":720000,"rate":10},{"from":1200000,"rate":20},{"from":2400000,"rate":30}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/rwanda/individual/taxes-on-personal-income', 'https://www.rra.gov.rw/en/domestic-tax-services/employment-tax-paye/calculate-paye'], '2026-11-22'),
('TH', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026',
  'basis', 'Salary less the employment expense deduction (50%, up to THB 100,000), the THB 60,000 personal allowance and the employee''s social security (up to THB 9,000 a year). Spouse, child, insurance and fund allowances need the employee''s claim and are not built in.',
  'allowance', 60000, 'deduct_social', true,
  'expense_deduction', jsonb_build_object('pct', 50, 'max', 100000),
  'brackets', '[{"from":0,"rate":0},{"from":150000,"rate":5},{"from":300000,"rate":10},{"from":500000,"rate":15},{"from":750000,"rate":20},{"from":1000000,"rate":25},{"from":2000000,"rate":30},{"from":5000000,"rate":35}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/thailand/individual/taxes-on-personal-income', 'https://www.rd.go.th/english/'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

DO $check$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT * FROM (VALUES ('GH', 60000::numeric, 10254::numeric), ('RW', 6000000, 1368000), ('TH', 1000000, 83000)) v(c, gross, want) LOOP
    IF (hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = r.c), r.gross)->>'tax')::numeric <> r.want THEN
      RAISE EXCEPTION '1106: % worked example gives a different tax', r.c;
    END IF;
  END LOOP;
END
$check$;
