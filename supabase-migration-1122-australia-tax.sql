-- 1122: Australia PAYG for the generic engine (hr.income_tax_tables).
-- 2026-27 resident rates (checked 22 Nov 2026): 0% to 18,200, 15% to 45,000 (down from 16% on 1 July 2026), 30% to
-- 135,000, 37% to 190,000, 45% above. Low income tax offset 700, less 5% of income over 37,500 and 1.5% over 45,000
-- (nil at 66,667). Medicare levy 2%, shaded in at 10% of income over 28,011 until it reaches 2% (35,013.75).
-- The Medicare thresholds for the 2026-27 income year itself are set in a later budget; payroll uses the ones in the
-- ATO's 2026-27 withholding instrument LI 2026/18 (Schedule 1 from 1 July 2026: weekly 538 / shade-in 673, i.e. the
-- 2025-26 thresholds 28,011 and 35,013), so the table matches what employers must withhold.
-- Sources: ATO tax tables and LI 2026/18; Budget 2026-27 tax explainer; Budget Paper 2 2026-27; PwC AU.
-- How it is built: the offset is folded into the bands (its taper adds 5% from 37,500 and 1.5% from 45,000 until
-- 66,667) with the 700 as a credit; the Medicare shade-in is a charge of 10% from 28,011 and 2% from 35,013.75.
-- Worked out on the yearly equivalent of each pay, so a pay can differ from the ATO weekly table by a few dollars.
-- The migration fails if a worked example differs.

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('AU', 'Income year 2026-27', jsonb_build_object(
  'tax_year', 'Income year 2026-27 (1 July 2026 to 30 June 2027), resident claiming the tax-free threshold',
  'basis', 'Resident rates 0% to AUD 18,200, 15% to 45,000, 30% to 135,000, 37% to 190,000 and 45% above, less the low income tax offset (700, tapering to nil at 66,667), plus the Medicare levy (2%, shaded in from 28,011). For someone claiming the tax-free threshold. Non-residents, working holiday makers, no tax-free threshold, HELP/STSL debts and Medicare exemptions are not built in: edit them per employee. Superannuation guarantee (12%, employer) is its own line.',
  'allowance', 0, 'credit', 700,
  'brackets', '[{"from":0,"rate":0},{"from":18200,"rate":15},{"from":37500,"rate":20},{"from":45000,"rate":31.5},{"from":66667,"rate":30},{"from":135000,"rate":37},{"from":190000,"rate":45}]'::jsonb,
  'cess_label', 'Medicare levy',
  'charges', '[{"label":"Medicare levy","exempt_up_to":28011,"bands":[{"from":0,"rate":0},{"from":28011,"rate":10},{"from":35013.75,"rate":2}]}]'::jsonb),
  ARRAY['https://www.ato.gov.au/tax-rates-and-codes/tax-tables-overview', 'https://www.ato.gov.au/law/view/view.htm?docid=%22OPS%2FLI202618%2F00001%22', 'https://budget.gov.au/content/factsheets/download/tax-explainers-new-tax-cuts-workers.pdf', 'https://taxsummaries.pwc.com/australia/individual/taxes-on-personal-income'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

DO $check$
DECLARE r jsonb; p jsonb := (SELECT params FROM hr.income_tax_tables WHERE country = 'AU');
BEGIN
  -- 60,000: tax 4,020 + 4,500 = 8,520, offset 325 - 225 = 100 -> 8,420; Medicare 1,200
  r := hr.generic_income_tax(p, 60000);
  IF round((r->>'tax')::numeric) <> 8420 OR round((r->>'cess')::numeric, 2) <> 1200 THEN RAISE EXCEPTION '1122: AU 60,000 gives tax % Medicare %', r->>'tax', r->>'cess'; END IF;
  -- 30,000: tax 1,770 - 700 = 1,070; Medicare shade-in 10% x 1,989 = 198.90
  r := hr.generic_income_tax(p, 30000);
  IF round((r->>'tax')::numeric, 2) <> 1070 OR round((r->>'cess')::numeric, 2) <> 198.90 THEN RAISE EXCEPTION '1122: AU 30,000 gives tax % Medicare %', r->>'tax', r->>'cess'; END IF;
  -- 200,000: 4,020 + 27,000 + 20,350 + 4,500 = 55,870, no offset; Medicare 4,000
  r := hr.generic_income_tax(p, 200000);
  IF round((r->>'tax')::numeric) <> 55870 OR round((r->>'cess')::numeric, 2) <> 4000 THEN RAISE EXCEPTION '1122: AU 200,000 gives tax % Medicare %', r->>'tax', r->>'cess'; END IF;
  -- 20,000: under the offset, no Medicare
  r := hr.generic_income_tax(p, 20000);
  IF (r->>'tax')::numeric <> 0 OR (r->>'cess')::numeric <> 0 THEN RAISE EXCEPTION '1122: AU 20,000 gives tax % Medicare %', r->>'tax', r->>'cess'; END IF;
  IF (hr.pack_payroll_params('AU')->'to_check') ? 'income_tax.brackets' THEN RAISE EXCEPTION '1122: AU still asks to check brackets'; END IF;
END
$check$;
