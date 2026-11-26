-- 1035: Income tax tables for 14 more countries, and the settings they need.
-- Starting tables checked on 22 Nov 2026 against PwC tax summaries plus an official or Big-4/payroll source each:
--   Egypt, Nigeria, Kenya, Bangladesh, Philippines, Indonesia, Malaysia, Turkey, South Africa, Mexico, Morocco,
--   Jordan, Vietnam, Sri Lanka. Brazil is skipped: its employee INSS is a progressive table (social lines here are flat
--   rates), the IRRF base uses INSS or a simplified discount, whichever is larger, and the 2026 reduction tapers on
--   gross pay. Each would need Brazil-only logic.
-- New optional income tax settings (India and Pakistan do not use them and their results are unchanged):
--   expense_deduction, deduct_social, brackets_by_income, credit, min_tax. The pay run now passes the employee's
--   social insurance by line so it can come off before tax. social_caps can now also add a line (add: true), and
--   correct caps the country packs lacked: EG 16,700, KE NSSF 108,000, PH SSS/PhilHealth/Pag-IBIG, ID JP and health,
--   MY SOCSO/EIS 6,000, TR SGK 297,270, ZA UIF 17,712, JO 3,733, VN 50.6m/106.2m. These lines stay flagged to check.
-- Every worked example below was worked by hand from the published tables; the migration fails if any differs.

-- 2. Yearly income tax, extended. All new settings are optional; India and Pakistan tables do not use them.
--   expense_deduction {pct, max, rates:[{from, pct}]}: a share of yearly gross taken off before tax (the share can
--     depend on gross pay through rates), up to max. Indonesia's job expense, Morocco's work expenses, Bangladesh's
--     salary exemption.
--   deduct_social true | [{labels:[...], max}]: take the employee's own social insurance off before tax, all lines or
--     the named lines, each group up to max a year. The pay run passes the year's amounts by line in _social.
--   brackets_by_income [{over, brackets}]: a different bracket list once taxable income is over a figure (Egypt).
--   credit: a fixed yearly amount taken off the tax, never below nil (Kenya personal relief, South Africa's primary
--     rebate, Turkey's minimum-wage exemption).
--   min_tax: the least tax once income is over the nil-rate band (Bangladesh).
CREATE OR REPLACE FUNCTION hr.generic_income_tax(p jsonb, p_annual numeric)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
  gross NUMERIC := greatest(coalesce(p_annual, 0), 0);
  expense NUMERIC := 0;
  social NUMERIC := 0;
  part NUMERIC;
  g JSONB;
  pct NUMERIC;
  taxable NUMERIC;
  brackets JSONB := p->'brackets';
  tax NUMERIC := 0;
  credit NUMERIC := 0;
  rate NUMERIC := 0;
  surcharge NUMERIC := 0;
  cess NUMERIC := 0;
BEGIN
  IF jsonb_typeof(p->'expense_deduction') = 'object' THEN
    pct := coalesce((p #>> '{expense_deduction,pct}')::numeric, 0);
    IF jsonb_typeof(p #> '{expense_deduction,rates}') = 'array' THEN
      SELECT (x->>'pct')::numeric INTO pct FROM jsonb_array_elements(p #> '{expense_deduction,rates}') x
        WHERE gross > (x->>'from')::numeric OR (x->>'from')::numeric = 0 ORDER BY (x->>'from')::numeric DESC LIMIT 1;
    END IF;
    expense := round(gross * coalesce(pct, 0) / 100, 2);
    IF jsonb_typeof(p #> '{expense_deduction,max}') = 'number' THEN
      expense := least(expense, (p #>> '{expense_deduction,max}')::numeric);
    END IF;
  END IF;
  IF jsonb_typeof(p->'_social') = 'object' THEN
    IF p->'deduct_social' = 'true'::jsonb THEN
      SELECT coalesce(sum(v::numeric), 0) INTO social FROM jsonb_each_text(p->'_social') AS e(k, v);
    ELSIF jsonb_typeof(p->'deduct_social') = 'array' THEN
      FOR g IN SELECT * FROM jsonb_array_elements(p->'deduct_social') LOOP
        SELECT coalesce(sum(v::numeric), 0) INTO part FROM jsonb_each_text(p->'_social') AS e(k, v)
          WHERE jsonb_typeof(g->'labels') <> 'array' OR (g->'labels') ? k;
        IF jsonb_typeof(g->'max') = 'number' THEN
          part := least(part, (g->>'max')::numeric);
        END IF;
        social := social + part;
      END LOOP;
    END IF;
  END IF;
  taxable := greatest(gross - expense - social - coalesce((p->>'allowance')::numeric, 0), 0);
  IF jsonb_typeof(brackets) <> 'array' OR jsonb_array_length(brackets) = 0 THEN
    RETURN jsonb_build_object('taxable', taxable, 'tax', 0, 'surcharge', 0, 'cess', 0);
  END IF;
  IF jsonb_typeof(p->'brackets_by_income') = 'array' THEN
    SELECT x->'brackets' INTO g FROM jsonb_array_elements(p->'brackets_by_income') x
      WHERE taxable > (x->>'over')::numeric AND jsonb_typeof(x->'brackets') = 'array' ORDER BY (x->>'over')::numeric DESC LIMIT 1;
    brackets := coalesce(g, brackets);
  END IF;
  tax := hr.bracket_tax(brackets, taxable);
  IF jsonb_typeof(p->'rebate') = 'object' AND jsonb_typeof(p #> '{rebate,max_income}') = 'number' THEN
    IF taxable <= (p #>> '{rebate,max_income}')::numeric THEN
      tax := greatest(tax - least(tax, coalesce((p #>> '{rebate,max_amount}')::numeric, tax)), 0);
    ELSIF coalesce((p #>> '{rebate,marginal_relief}')::boolean, false) THEN
      tax := least(tax, taxable - (p #>> '{rebate,max_income}')::numeric);
    END IF;
  END IF;
  IF jsonb_typeof(p->'credit') = 'number' THEN
    credit := least(tax, (p->>'credit')::numeric);
    tax := tax - credit;
  END IF;
  IF jsonb_typeof(p->'min_tax') = 'number' AND hr.bracket_tax(brackets, taxable) > 0 THEN
    tax := greatest(tax, (p->>'min_tax')::numeric);
  END IF;
  IF jsonb_typeof(p->'surcharge') = 'array' THEN
    SELECT (x->>'rate')::numeric INTO rate FROM jsonb_array_elements(p->'surcharge') x
      WHERE taxable > (x->>'over')::numeric ORDER BY (x->>'over')::numeric DESC LIMIT 1;
    surcharge := tax * coalesce(rate, 0) / 100;
  END IF;
  cess := (tax + surcharge) * coalesce((p->>'cess_pct')::numeric, 0) / 100;
  RETURN jsonb_build_object('taxable', taxable, 'tax', round(tax, 2), 'surcharge', round(surcharge, 2), 'cess', round(cess, 2),
    'expense_deduction', expense, 'social_deduction', round(social, 2), 'credit', round(credit, 2));
END;
$function$;

-- 3. Checks on save for the new settings (appended to hr.check_generic_rule_params)
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.check_generic_rule_params(jsonb)'::regprocedure);
  anchor TEXT := E'  IF p_params #> ''{income_tax,surcharge}'' IS NOT NULL';
  extra TEXT := E'  IF jsonb_typeof(p_params #> ''{income_tax,expense_deduction}'') = ''object'' THEN\n'
    || E'    IF jsonb_typeof(p_params #> ''{income_tax,expense_deduction,pct}'') = ''number'' THEN\n'
    || E'      PERFORM hr.param_num(p_params, ''{income_tax,expense_deduction,pct}'', ''Work expense deduction'', 0, 100);\n'
    || E'    END IF;\n'
    || E'    IF jsonb_typeof(p_params #> ''{income_tax,expense_deduction,max}'') = ''number'' THEN\n'
    || E'      PERFORM hr.param_num(p_params, ''{income_tax,expense_deduction,max}'', ''Largest work expense deduction'', 0, 1e12);\n'
    || E'    END IF;\n'
    || E'    IF jsonb_typeof(p_params #> ''{income_tax,expense_deduction,rates}'') = ''array'' THEN\n'
    || E'      FOR item IN SELECT * FROM jsonb_array_elements(p_params #> ''{income_tax,expense_deduction,rates}'') LOOP\n'
    || E'        PERFORM hr.param_num(item, ''{pct}'', ''Each work expense share'', 0, 100);\n'
    || E'        PERFORM hr.param_num(item, ''{from}'', ''Each work expense threshold'', 0, 1e12);\n'
    || E'      END LOOP;\n'
    || E'    END IF;\n'
    || E'  END IF;\n'
    || E'  IF jsonb_typeof(p_params #> ''{income_tax,credit}'') = ''number'' THEN\n'
    || E'    PERFORM hr.param_num(p_params, ''{income_tax,credit}'', ''Tax credit'', 0, 1e12);\n'
    || E'  END IF;\n'
    || E'  IF jsonb_typeof(p_params #> ''{income_tax,min_tax}'') = ''number'' THEN\n'
    || E'    PERFORM hr.param_num(p_params, ''{income_tax,min_tax}'', ''Minimum tax'', 0, 1e12);\n'
    || E'  END IF;\n'
    || E'  IF jsonb_typeof(p_params #> ''{income_tax,deduct_social}'') NOT IN (''boolean'', ''array'', ''null'') THEN\n'
    || E'    RAISE EXCEPTION ''Taking social insurance off before tax must be on, off or a list of lines'';\n'
    || E'  END IF;\n'
    || E'  IF jsonb_typeof(p_params #> ''{income_tax,brackets_by_income}'') = ''array'' THEN\n'
    || E'    FOR item IN SELECT * FROM jsonb_array_elements(p_params #> ''{income_tax,brackets_by_income}'') LOOP\n'
    || E'      PERFORM hr.param_num(item, ''{over}'', ''Each higher-income bracket threshold'', 0, 1e12);\n'
    || E'      IF jsonb_typeof(item->''brackets'') <> ''array'' THEN\n'
    || E'        RAISE EXCEPTION ''Each higher-income bracket set needs a list of brackets'';\n'
    || E'      END IF;\n'
    || E'    END LOOP;\n'
    || E'  END IF;\n';
BEGIN
  IF position('expense_deduction' IN def) = 0 THEN
    IF position(anchor IN def) = 0 THEN
      RAISE EXCEPTION '1035: surcharge check not found in hr.check_generic_rule_params';
    END IF;
    def := replace(def, anchor, extra || anchor);
    EXECUTE def;
  END IF;
END;
$migration$;

-- 4. Pay calculation: pass the employee's social insurance by line to the income tax, so it can be taken off
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)'::regprocedure);
  old_call TEXT := E'gt := hr.generic_income_tax(k->''income_tax'', gross * 12);';
  new_call TEXT := E'gt := hr.generic_income_tax(k->''income_tax'' || jsonb_build_object(''_social'', si_emp), gross * 12);';
  old_add TEXT := E'        amt := round(si_wage * rate_e / 100, 2); v_employee := v_employee + amt;\n';
  new_add TEXT := E'        amt := round(si_wage * rate_e / 100, 2); v_employee := v_employee + amt;\n'
    || E'        si_emp := si_emp || jsonb_build_object(si.x->>''label'', coalesce((si_emp->>(si.x->>''label''))::numeric, 0) + amt * 12);\n';
BEGIN
  IF position('si_emp' IN def) = 0 THEN
    IF position(old_call IN def) = 0 OR position(old_add IN def) = 0 THEN
      RAISE EXCEPTION '1035: generic income tax block not found in hr.rule_calc';
    END IF;
    def := replace(def, old_call, new_call);
    def := replace(def, old_add, new_add);
    def := replace(def, E'  gt JSONB;\nBEGIN', E'  gt JSONB;\n  si_emp JSONB := ''{}''::jsonb;\nBEGIN');
    IF position('si_emp JSONB' IN def) = 0 THEN
      RAISE EXCEPTION '1035: could not declare si_emp in hr.rule_calc';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- 5. Starting rules: social_caps can also add a line the country pack lacks a rate for (add: true)
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.pack_payroll_params(text)'::regprocedure);
  old_merge TEXT := E'        INTO social FROM jsonb_array_elements(social) WITH ORDINALITY AS q(s, o);\n    END IF;\n';
  new_merge TEXT := E'        INTO social FROM jsonb_array_elements(social) WITH ORDINALITY AS q(s, o);\n'
    || E'      SELECT coalesce(social, ''[]''::jsonb) || coalesce(jsonb_agg(jsonb_build_object(''code'', ''si_'' || (jsonb_array_length(social) + n), ''label'', c.key, ''applies'', ''all'') || (c.value - ''add'') ORDER BY n), ''[]''::jsonb)\n'
    || E'        INTO social FROM (SELECT key, value, row_number() OVER (ORDER BY key) AS n FROM jsonb_each(tt.params->''social_caps'')\n'
    || E'          WHERE coalesce((value->>''add'')::boolean, false) AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(social) s WHERE s->>''label'' = key)) c;\n'
    || E'    END IF;\n';
BEGIN
  IF position('''add''' IN def) = 0 THEN
    IF position(old_merge IN def) = 0 THEN
      RAISE EXCEPTION '1035: social_caps block not found in hr.pack_payroll_params';
    END IF;
    def := replace(def, old_merge, new_merge);
    EXECUTE def;
  END IF;
END;
$migration$;

-- 6. Countries with an income tax table but no social insurance line with a rate (Bangladesh) still get starting rules
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.pack_payroll_params(text)'::regprocedure);
  old_empty TEXT := E'  IF jsonb_array_length(social) = 0 THEN\n    RETURN NULL;\n  END IF;';
  new_empty TEXT := E'  IF jsonb_array_length(social) = 0 AND NOT EXISTS (SELECT 1 FROM hr.income_tax_tables t WHERE t.country = p_country) THEN\n    RETURN NULL;\n  END IF;';
BEGIN
  IF position(new_empty IN def) = 0 THEN
    IF position(old_empty IN def) = 0 THEN
      RAISE EXCEPTION '1035: empty social check not found in hr.pack_payroll_params';
    END IF;
    def := replace(def, old_empty, new_empty);
    EXECUTE def;
  END IF;
END;
$migration$;

-- 7. Starting income tax tables for 14 more countries (Brazil skipped, see the header)
INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('EG', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (Law 7 of 2024 brackets)',
  'basis', 'Salary after the employee''s social insurance and the EGP 20,000 personal exemption. Above EGP 600,000 of taxable income the lower brackets fall away, as the law sets out. Private insurance and pension premiums (up to EGP 10,000) and the Martyrs Fund 0.05% are not built in.',
  'allowance', 20000,
  'deduct_social', '[{"labels":["Social insurance"]}]'::jsonb,
  'brackets', '[{"from":0,"rate":0},{"from":40000,"rate":10},{"from":55000,"rate":15},{"from":70000,"rate":20},{"from":200000,"rate":22.5},{"from":400000,"rate":25},{"from":1200000,"rate":27.5}]'::jsonb,
  'brackets_by_income', '[{"over":600000,"brackets":[{"from":0,"rate":10},{"from":55000,"rate":15},{"from":70000,"rate":20},{"from":200000,"rate":22.5},{"from":400000,"rate":25}]},{"over":700000,"brackets":[{"from":0,"rate":15},{"from":70000,"rate":20},{"from":200000,"rate":22.5},{"from":400000,"rate":25}]},{"over":800000,"brackets":[{"from":0,"rate":20},{"from":200000,"rate":22.5},{"from":400000,"rate":25}]},{"over":900000,"brackets":[{"from":0,"rate":22.5},{"from":400000,"rate":25}]},{"over":1200000,"brackets":[{"from":0,"rate":25},{"from":1200000,"rate":27.5}]}]'::jsonb,
  'social_caps', jsonb_build_object('Social insurance', jsonb_build_object('max_wage', 16700,
    'note', 'Employee 11%, employer 18.75% of the insurable wage, EGP 2,700 to 16,700 a month in 2026 (EGP 3,200 to 19,300 in 2027). Check the cap each January.'))),
  ARRAY['https://taxsummaries.pwc.com/egypt/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/egypt/individual/deductions', 'https://eg.andersen.com/personal-income-tax/', 'https://morisonglobal.com/news/the-introduction-of-new-amendments-to-the-egyptian-income-tax-law-in-2024'], '2026-11-22'),
('NG', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (Nigeria Tax Act 2025)',
  'basis', 'Pay after the employee''s pension and National Housing Fund contributions. The Consolidated Relief Allowance is gone; the first NGN 800,000 is taxed at nil. Rent relief (20% of rent paid, up to NGN 500,000) needs the employee''s declaration and is not built in.',
  'allowance', 0, 'deduct_social', true,
  'brackets', '[{"from":0,"rate":0},{"from":800000,"rate":15},{"from":3000000,"rate":18},{"from":12000000,"rate":21},{"from":25000000,"rate":23},{"from":50000000,"rate":25}]'::jsonb,
  'social_caps', jsonb_build_object('National Housing Fund', jsonb_build_object(
    'note', 'NHF is now voluntary for private-sector staff under the Nigeria Tax Act 2025. Set the employee rate to 0 for anyone who has not joined.'))),
  ARRAY['https://taxsummaries.pwc.com/nigeria/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/nigeria/individual/deductions', 'https://www.dlapiperafrica.com/en/nigeria/insights/2026/FAQs-on-payroll-taxes-and-employer-liability'], '2026-11-22'),
('KE', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (bands from 1 July 2023, unchanged by the Finance Act 2026)',
  'basis', 'Pay after the employee''s NSSF, SHIF and housing levy, which are deductible from 27 December 2024. Personal relief of KES 2,400 a month comes off the tax. Insurance relief and other pension or mortgage deductions are not built in.',
  'allowance', 0, 'deduct_social', true, 'credit', 28800,
  'brackets', '[{"from":0,"rate":10},{"from":288000,"rate":25},{"from":388000,"rate":30},{"from":6000000,"rate":32.5},{"from":9600000,"rate":35}]'::jsonb,
  'social_caps', jsonb_build_object('NSSF', jsonb_build_object('max_wage', 108000,
    'note', 'From February 2026: 6% employee and 6% employer on pay up to KES 108,000 (Tier I up to 9,000, Tier II above), so at most KES 6,480 each a month.'))),
  ARRAY['https://taxsummaries.pwc.com/kenya/individual/taxes-on-personal-income', 'https://www.kra.go.ke/individual/filing-paying/types-of-taxes/paye', 'https://payspace.com/blog/kenya-nssf-rates-update-2026'], '2026-11-22'),
('BD', 'Income year 2026-27 (1 July 2026 to 30 June 2027)', jsonb_build_object(
  'tax_year', 'Income year 2026-27 (1 July 2026 to 30 June 2027)',
  'basis', 'For a general taxpayer: one third of salary, up to BDT 500,000, is exempt; then nil on the first BDT 400,000 (women and people 65 or over BDT 450,000, people with disabilities BDT 525,000: change the first bracket). Minimum tax BDT 5,000 once income is over the nil band. The investment rebate depends on what the employee invests and is not built in.',
  'allowance', 0,
  'expense_deduction', jsonb_build_object('pct', 33.3333333333, 'max', 500000),
  'brackets', '[{"from":0,"rate":0},{"from":400000,"rate":10},{"from":700000,"rate":15},{"from":1100000,"rate":20},{"from":1600000,"rate":25},{"from":3600000,"rate":30}]'::jsonb,
  'min_tax', 5000),
  ARRAY['https://taxsummaries.pwc.com/bangladesh/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/bangladesh/individual/deductions', 'https://unb.com.bd/category/bangladesh/parliament-passes-finance-bill-tax-free-threshold-set-at-tk-4-lakh-for-next-year/189471'], '2026-11-22'),
('PH', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (TRAIN schedule from 2023)',
  'basis', 'Pay after the employee''s SSS, PhilHealth and Pag-IBIG contributions. 13th-month pay and other benefits up to PHP 90,000 a year and de minimis benefits are exempt: leave them out of additions.',
  'allowance', 0, 'deduct_social', true,
  'brackets', '[{"from":0,"rate":0},{"from":250000,"rate":15},{"from":400000,"rate":20},{"from":800000,"rate":25},{"from":2000000,"rate":30},{"from":8000000,"rate":35}]'::jsonb,
  'social_caps', jsonb_build_object(
    'SSS', jsonb_build_object('max_wage', 35000, 'note', '15% of the monthly salary credit from January 2025: employee 5%, employer 10%, credit from PHP 5,000 to 35,000. Employer EC of PHP 10 or 30 is not included.'),
    'PhilHealth', jsonb_build_object('add', true, 'employee', 2.5, 'employer', 2.5, 'max_wage', 100000, 'note', '5% premium shared equally on pay from PHP 10,000 to 100,000. The PHP 10,000 floor is not applied.'),
    'Pag-IBIG', jsonb_build_object('add', true, 'employee', 2, 'employer', 2, 'max_wage', 10000, 'note', '2% each on pay up to PHP 10,000 (at most PHP 200 a month each). Pay of PHP 1,500 or less is 1% employee.'))),
  ARRAY['https://taxsummaries.pwc.com/philippines/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/philippines/individual/deductions', 'https://taxsummaries.pwc.com/philippines/individual/significant-developments'], '2026-11-22'),
('ID', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (Article 17 rates)',
  'basis', 'Yearly tax for a single person with no dependants (PTKP TK/0, IDR 54m; add IDR 4.5m if married and per dependant, up to 3): gross less job expense (5%, up to IDR 6m) and the employee''s JHT and JP. The year''s total matches the monthly TER method with its December true-up, spread evenly. Employer JKK, JKM and health premiums, which count as the employee''s income, are not added.',
  'allowance', 54000000,
  'expense_deduction', jsonb_build_object('pct', 5, 'max', 6000000),
  'deduct_social', '[{"labels":["BPJS Ketenagakerjaan - JHT","BPJS Ketenagakerjaan - JKK/JKM/JP"]}]'::jsonb,
  'brackets', '[{"from":0,"rate":5},{"from":60000000,"rate":15},{"from":250000000,"rate":25},{"from":500000000,"rate":30},{"from":5000000000,"rate":35}]'::jsonb,
  'social_caps', jsonb_build_object(
    'BPJS Ketenagakerjaan - JKK/JKM/JP', jsonb_build_object('max_wage', 11086300, 'note', 'Employee 1% is the pension (JP), on pay up to IDR 11,086,300 a month from March 2026. Employer JP is 2%; JKK 0.24-1.74% and JKM 0.3% are employer only.'),
    'BPJS Kesehatan', jsonb_build_object('max_wage', 12000000, 'note', 'Health: employee 1%, employer 4%, on pay up to IDR 12,000,000 a month.'))),
  ARRAY['https://taxsummaries.pwc.com/indonesia/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/indonesia/individual/deductions', 'https://taxsummaries.pwc.com/indonesia/individual/sample-personal-income-tax-calculation', 'https://pajak.go.id/id/node/110746'], '2026-11-22'),
('MY', 'Year of assessment 2026', jsonb_build_object(
  'tax_year', 'Year of assessment 2026 (1 January to 31 December 2026)',
  'basis', 'Chargeable income after individual relief (RM 9,000), EPF (relief up to RM 4,000) and SOCSO and EIS (up to RM 350). RM 400 rebate when chargeable income is RM 35,000 or less. Other reliefs the employee claims through PCB (TP1) are not built in.',
  'allowance', 9000,
  'deduct_social', '[{"labels":["EPF"],"max":4000},{"labels":["SOCSO","EIS"],"max":350}]'::jsonb,
  'brackets', '[{"from":0,"rate":0},{"from":5000,"rate":1},{"from":20000,"rate":3},{"from":35000,"rate":6},{"from":50000,"rate":11},{"from":70000,"rate":19},{"from":100000,"rate":25},{"from":400000,"rate":26},{"from":600000,"rate":28},{"from":2000000,"rate":30}]'::jsonb,
  'rebate', jsonb_build_object('max_income', 35000, 'max_amount', 400, 'marginal_relief', false),
  'social_caps', jsonb_build_object(
    'SOCSO', jsonb_build_object('add', true, 'employee', 0.5, 'employer', 1.75, 'max_wage', 6000, 'note', 'Employment injury and invalidity scheme for employees under 60, on pay up to RM 6,000 a month (at most RM 29.75 employee).'),
    'EIS', jsonb_build_object('max_wage', 6000, 'note', '0.2% each on pay up to RM 6,000 a month (at most RM 11.90).'))),
  ARRAY['https://taxsummaries.pwc.com/malaysia/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/malaysia/individual/deductions', 'https://taxsummaries.pwc.com/malaysia/individual/other-taxes'], '2026-11-22'),
('TR', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (wage tariff, GVK General Communique 332)',
  'basis', 'Wage tariff on pay after the employee''s SGK 14% and unemployment 1%. The minimum-wage exemption (tax on a minimum-wage base, TRY 57,881.23 for 2026) comes off as a credit. The year''s total matches cumulative monthly withholding, spread evenly. Stamp tax (0.759%, minimum wage exempt) is not included.',
  'allowance', 0, 'deduct_social', true, 'credit', 57881.23,
  'brackets', '[{"from":0,"rate":15},{"from":190000,"rate":20},{"from":400000,"rate":27},{"from":1500000,"rate":35},{"from":5300000,"rate":40}]'::jsonb,
  'social_caps', jsonb_build_object('SGK 2026', jsonb_build_object('max_wage', 297270,
    'note', 'Earnings base for 2026: TRY 33,030 to 297,270 a month. Employer incentives (such as the 5-point discount) are not applied.'))),
  ARRAY['https://taxsummaries.pwc.com/turkey/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/turkey/individual/other-taxes', 'https://www.alomaliye.com/2025/12/31/2026-yili-vergi-dilimleri/', 'https://kpmgvergi.com/yayinlar/mali-bultenler/sosyal-guvenlik/2026-yili-asgari-ucreti-aciklandi/3342'], '2026-11-22'),
('ZA', '2027 tax year (1 March 2026 to 28 February 2027)', jsonb_build_object(
  'tax_year', '2027 tax year (1 March 2026 to 28 February 2027)',
  'basis', 'For employees under 65: brackets less the primary rebate of R 17,820. The secondary (65+, R 9,765) and tertiary (75+, R 3,249) rebates, medical scheme credits and retirement fund deductions are not built in.',
  'allowance', 0, 'credit', 17820,
  'brackets', '[{"from":0,"rate":18},{"from":245100,"rate":26},{"from":383100,"rate":31},{"from":530200,"rate":36},{"from":695800,"rate":39},{"from":887000,"rate":41},{"from":1878600,"rate":45}]'::jsonb,
  'social_caps', jsonb_build_object('UIF', jsonb_build_object('max_wage', 17712,
    'note', '1% employee and 1% employer on pay up to R 17,712 a month (at most R 177.12 each).'))),
  ARRAY['https://www.sars.gov.za/tax-rates/income-tax/rates-of-tax-for-individuals/', 'https://taxsummaries.pwc.com/south-africa/individual/taxes-on-personal-income', 'https://www.sars.gov.za/tax-rates/unemployment-insurance-fund-uif/'], '2026-11-22'),
('MX', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (ISR annual table, Anexo 8 RMF 2026)',
  'basis', 'ISR table on taxable pay; IMSS contributions are not deductible. Employment subsidy of MXN 535.65 a month (15.02% of the monthly UMA) when monthly taxable pay is MXN 11,492.66 or less; it is never paid out beyond the tax. Exempt parts of the year-end bonus, vacation bonus and overtime: leave them out of additions.',
  'allowance', 0,
  'brackets', '[{"from":0,"rate":1.92},{"from":10135.12,"rate":6.40},{"from":86022.12,"rate":10.88},{"from":151176.20,"rate":16},{"from":175735.67,"rate":17.92},{"from":210403.70,"rate":21.36},{"from":424353.98,"rate":23.52},{"from":668840.15,"rate":30},{"from":1276925.99,"rate":32},{"from":1702567.98,"rate":34},{"from":5107703.93,"rate":35}]'::jsonb,
  'rebate', jsonb_build_object('max_income', 137911.92, 'max_amount', 6427.80, 'marginal_relief', false)),
  ARRAY['https://taxsummaries.pwc.com/mexico/individual/taxes-on-personal-income', 'https://sidof.segob.gob.mx/notas/docFuente/5777649', 'https://praxiumconsultores.com/blog/tarifa-isr-mensual-2026-art-96'], '2026-11-22'),
('MA', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (scale from the 2025 Finance Law)',
  'basis', 'Gross pay less work expenses (35% when gross is MAD 78,000 a year or less, otherwise 25% up to MAD 35,000) and the employee''s CNSS and AMO. Family charges (MAD 600 a year per dependant, up to 6) are not built in.',
  'allowance', 0, 'deduct_social', true,
  'expense_deduction', jsonb_build_object('rates', '[{"from":0,"pct":35},{"from":78000,"pct":25}]'::jsonb, 'max', 35000),
  'brackets', '[{"from":0,"rate":0},{"from":40000,"rate":10},{"from":60000,"rate":20},{"from":80000,"rate":30},{"from":100000,"rate":34},{"from":180000,"rate":37}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/morocco/individual/taxes-on-personal-income', 'https://www.upsilon-consulting.com/ir-salarial-bareme-2026-maroc/', 'https://clicpaie.ma/blogs/bareme-ir-maroc-2026/'], '2026-11-22'),
('JO', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026',
  'basis', 'Income less the JOD 9,000 personal exemption (JOD 18,000 with dependants; up to JOD 3,000 more against documented medical, school, rent or housing costs). The 1% national contribution on taxable income over JOD 200,000 is built into the brackets. PwC lists no other deductions, so social security is not taken off; some local payroll guides do take it off.',
  'allowance', 9000,
  'brackets', '[{"from":0,"rate":5},{"from":5000,"rate":10},{"from":10000,"rate":15},{"from":15000,"rate":20},{"from":20000,"rate":25},{"from":200000,"rate":26},{"from":1000000,"rate":31}]'::jsonb,
  'social_caps', jsonb_build_object('Social Security Corporation', jsonb_build_object('max_wage', 3733,
    'note', 'Employee 7.5%, employer 14.25% on pay up to JOD 3,733 a month for 2026.'))),
  ARRAY['https://taxsummaries.pwc.com/jordan/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/jordan/individual/deductions', 'https://petra.gov.jo/en/news/ssc-says-jd3733-maximum-wage-for-social-security-deductions'], '2026-11-22'),
('VN', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (PIT Law 109/2025, residents from 1 January 2026)',
  'basis', 'Pay after the employee''s social, health and unemployment insurance and the personal deduction of VND 15.5m a month. Dependant deductions (VND 6.2m a month each) are not built in.',
  'allowance', 186000000, 'deduct_social', true,
  'brackets', '[{"from":0,"rate":5},{"from":120000000,"rate":10},{"from":360000000,"rate":20},{"from":720000000,"rate":30},{"from":1200000000,"rate":35}]'::jsonb,
  'social_caps', jsonb_build_object(
    'Social insurance', jsonb_build_object('max_wage', 50600000, 'note', 'On pay up to 20 times the base salary: VND 50.6m a month from 1 July 2026 (46.8m before).'),
    'Health insurance', jsonb_build_object('max_wage', 50600000, 'note', 'On pay up to VND 50.6m a month from 1 July 2026. PwC shows the employee rate as 1%; most payroll guides use 1.5%.'),
    'Unemployment insurance', jsonb_build_object('max_wage', 106200000, 'note', 'Vietnamese staff only, on pay up to 20 times the regional minimum wage: VND 106.2m in region I, 94.6m II, 82.8m III, 74.0m IV.'))),
  ARRAY['https://taxsummaries.pwc.com/vietnam/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/vietnam/individual/deductions', 'https://www.ey.com/en_vn/technical/tax/tax-and-law-updates/new-personal-income-tax-law-109-2025-qh25'], '2026-11-22'),
('LK', 'Year of assessment 2026/27 (1 April 2026 to 31 March 2027)', jsonb_build_object(
  'tax_year', 'Year of assessment 2026/27 (1 April 2026 to 31 March 2027)',
  'basis', 'APIT on pay less the personal relief of LKR 1.8m a year (150,000 a month); EPF is not taken off. Budget 2027 proposes changes from 1 April 2027.',
  'allowance', 1800000,
  'brackets', '[{"from":0,"rate":6},{"from":1000000,"rate":18},{"from":1500000,"rate":24},{"from":2000000,"rate":30},{"from":2500000,"rate":36}]'::jsonb),
  ARRAY['https://assets.kpmg.com/content/dam/kpmgsites/lk/pdf/2026/KPMG_Budget_Highlights_2027.pdf', 'https://www.ft.lk/columns/Personal-tax-relief-in-Budget-2027/4-800051'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources,
  checked_on = EXCLUDED.checked_on, updated_at = now();

REVOKE EXECUTE ON FUNCTION hr.generic_income_tax(jsonb, numeric) FROM PUBLIC, anon, authenticated;

-- 8. Worked examples (yearly gross, employee social insurance a year by line, expected total tax a year)
DO $migration$
DECLARE
  r RECORD;
  got JSONB;
  total NUMERIC;
  bad TEXT := '';
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('EG', 120000, '{"Social insurance": 13200.0, "Comprehensive health insurance": 1200.0}'::jsonb, 7110.0),
    ('EG', 720000, '{"Social insurance": 22044.0, "Comprehensive health insurance": 7200.0}'::jsonb, 148239.0),
    ('EG', 1800000, '{"Social insurance": 22044.0, "Comprehensive health insurance": 18000.0}'::jsonb, 453437.9),
    ('NG', 1800000, '{"Pension": 144000.0, "National Housing Fund": 45000.0}'::jsonb, 121650.0),
    ('NG', 7200000, '{"Pension": 576000.0, "National Housing Fund": 180000.0}'::jsonb, 949920.0),
    ('NG', 60000000, '{"Pension": 4800000.0, "National Housing Fund": 1500000.0}'::jsonb, 11355000.0),
    ('KE', 600000, '{"NSSF": 36000.0, "SHIF": 16500.0, "Affordable Housing Levy": 9000.0}'::jsonb, 70150.0),
    ('KE', 2400000, '{"NSSF": 77760.0, "SHIF": 66000.0, "Affordable Housing Levy": 36000.0}'::jsonb, 574672.0),
    ('KE', 12000000, '{"NSSF": 77760.0, "SHIF": 330000.0, "Affordable Housing Levy": 180000.0}'::jsonb, 3512884.0),
    ('BD', 480000, '{}'::jsonb, 0.0),
    ('BD', 1200000, '{}'::jsonb, 45000.0),
    ('BD', 6000000, '{}'::jsonb, 1260000.0),
    ('PH', 300000, '{"SSS": 15000.0, "PhilHealth": 7500.0, "Pag-IBIG": 2400.0}'::jsonb, 3765.0),
    ('PH', 960000, '{"SSS": 21000.0, "PhilHealth": 24000.0, "Pag-IBIG": 2400.0}'::jsonb, 130650.0),
    ('PH', 12000000, '{"SSS": 21000.0, "PhilHealth": 30000.0, "Pag-IBIG": 2400.0}'::jsonb, 3583810.0),
    ('ID', 96000000, '{"BPJS Ketenagakerjaan - JHT": 1920000.0, "BPJS Ketenagakerjaan - JKK/JKM/JP": 960000.0, "BPJS Kesehatan": 960000.0}'::jsonb, 1716000.0),
    ('ID', 360000000, '{"BPJS Ketenagakerjaan - JHT": 7200000.0, "BPJS Ketenagakerjaan - JKK/JKM/JP": 1330356.0, "BPJS Kesehatan": 1440000.0}'::jsonb, 41867411.0),
    ('ID', 1800000000, '{"BPJS Ketenagakerjaan - JHT": 36000000.0, "BPJS Ketenagakerjaan - JKK/JKM/JP": 1330356.0, "BPJS Kesehatan": 1440000.0}'::jsonb, 454800893.2),
    ('MY', 42000, '{"EPF": 4620.0, "SOCSO": 210.0, "EIS": 84.0}'::jsonb, 11.18),
    ('MY', 96000, '{"EPF": 10560.0, "SOCSO": 360.0, "EIS": 144.0}'::jsonb, 6103.5),
    ('MY', 600000, '{"EPF": 66000.0, "SOCSO": 360.0, "EIS": 144.0}'::jsonb, 132929.0),
    ('TR', 396360, '{"SGK 2026": 59454.0}'::jsonb, 0.0),
    ('TR', 1200000, '{"SGK 2026": 180000.0}'::jsonb, 180018.77),
    ('TR', 6000000, '{"SGK 2026": 535086.0}'::jsonb, 1705584.37),
    ('ZA', 180000, '{"UIF": 1800.0}'::jsonb, 14580.0),
    ('ZA', 600000, '{"UIF": 2125.44}'::jsonb, 132907.0),
    ('ZA', 2400000, '{"UIF": 2125.44}'::jsonb, 883149.0),
    ('MX', 108000, '{}'::jsonb, 1014.76),
    ('MX', 180000, '{}'::jsonb, 16833.81),
    ('MX', 1440000, '{}'::jsonb, 360094.51),
    ('MA', 60000, '{"CNSS social allocation": 2688.0, "AMO mandatory medical cover": 1356.0}'::jsonb, 0.0),
    ('MA', 120000, '{"CNSS social allocation": 3225.6, "AMO mandatory medical cover": 2712.0}'::jsonb, 7218.72),
    ('MA', 480000, '{"CNSS social allocation": 3225.6, "AMO mandatory medical cover": 10848.0}'::jsonb, 132042.77),
    ('JO', 12000, '{"Social Security Corporation": 900.0}'::jsonb, 150.0),
    ('JO', 36000, '{"Social Security Corporation": 2700.0}'::jsonb, 4250.0),
    ('JO', 300000, '{"Social Security Corporation": 3359.76}'::jsonb, 71160.0),
    ('VN', 240000000, '{"Social insurance": 19200000.0, "Health insurance": 3600000.0, "Unemployment insurance": 2400000.0}'::jsonb, 1440000.0),
    ('VN', 720000000, '{"Social insurance": 48576000.0, "Health insurance": 9108000.0, "Unemployment insurance": 7200000.0}'::jsonb, 51823200.0),
    ('VN', 2400000000, '{"Social insurance": 48576000.0, "Health insurance": 9108000.0, "Unemployment insurance": 12744000.0}'::jsonb, 576250200.0),
    ('LK', 2400000, '{"EPF": 192000.0}'::jsonb, 36000.0),
    ('LK', 3600000, '{"EPF": 288000.0}'::jsonb, 222000.0),
    ('LK', 4800000, '{"EPF": 384000.0}'::jsonb, 600000.0),
    ('IN', 1300000, '{}'::jsonb, 26000),
    ('IN', 6000000, '{}'::jsonb, 1552980),
    ('PK', 3000000, '{}'::jsonb, 276000),
    ('PK', 8000000, '{}'::jsonb, 1774000),
    ('PH', 752000, '{}'::jsonb, 92900),
    ('ID', 734000000, '{"BPJS Ketenagakerjaan - JHT": 12000000, "BPJS Ketenagakerjaan - JKK/JKM/JP": 1319578}'::jsonb, 138154126.60)
  ) AS t(country, annual, social, expected) LOOP
    SELECT hr.generic_income_tax(params || jsonb_build_object('_social', r.social)
      || CASE WHEN r.country = 'ID' AND r.annual = 734000000 THEN '{"allowance": 67500000}'::jsonb ELSE '{}'::jsonb END, r.annual)
      INTO got FROM hr.income_tax_tables WHERE country = r.country;
    total := (got->>'tax')::numeric + (got->>'surcharge')::numeric + (got->>'cess')::numeric;
    IF got IS NULL OR total <> r.expected THEN
      bad := bad || format('%s %s: got %s, expected %s; ', r.country, r.annual, total, r.expected);
    END IF;
  END LOOP;
  IF bad <> '' THEN
    RAISE EXCEPTION '1035 worked examples do not match: %', bad;
  END IF;
END;
$migration$;

-- 9. The country picker also lists countries that have an income tax table but no social insurance rate (Bangladesh)
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.payroll_countries(uuid)'::regprocedure);
  anchor TEXT := E'    WHERE c.country IN (''SA'', ''AE'', ''GB'', ''US'')\n';
BEGIN
  IF position('OR EXISTS (SELECT 1 FROM hr.income_tax_tables t2' IN def) = 0 THEN
    IF position(anchor IN def) = 0 THEN
      RAISE EXCEPTION '1035: country filter not found in hr.payroll_countries';
    END IF;
    def := replace(def, anchor, anchor || E'       OR EXISTS (SELECT 1 FROM hr.income_tax_tables t2 WHERE t2.country = c.country)\n');
    EXECUTE def;
  END IF;
END;
$migration$;
