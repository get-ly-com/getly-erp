-- 1123: China, Poland and Brazil payroll tax for the generic engine, and two engine settings they need.
--   social line  employee_bands [{from, rate}]  the employee part is banded on the capped wage instead of one rate
--                                              (Brazil's progressive INSS). Set in income_tax_tables.social_caps.
--   income tax   reduction {full_up_to, zero_at, a, b}  no tax on gross income up to full_up_to; above it, tax is
--                                              reduced by a - b x gross until zero_at (Brazil, Law 15.270/2025).
-- Checked 22 Nov 2026:
--   CN: comprehensive income 3% to 36,000, 10% to 144,000, 20% to 300,000, 25% to 420,000, 30% to 660,000, 35% to
--       960,000, 45% above, after the 60,000 standard deduction and the employee's social insurance and housing fund
--       (PwC: 304,000 taxable -> 44,080). Special additional deductions need the employee's claim. Sources: PwC China;
--       chinatax.gov.cn IIT law and annual reconciliation measures.
--   PL 2026: 12% to 120,000, 32% above, less the 3,600 tax-reducing amount; standard employee costs 3,000 a year;
--       ZUS employee (pension, disability, sickness) deductible; pension and disability stop at 282,600 a year
--       (23,550 a month); health 9% of pay less ZUS employee (shown as 7.7661% of pay, exact under the ZUS limit);
--       solidarity levy 4% above 1,000,000. Sources: PwC Poland; podatki.gov.pl; zus.pl (2026 limit 282,600).
--   BR 2026: monthly IRRF 0% to 2,428.80, 7.5% to 2,826.65, 15% to 3,751.05, 22.5% to 4,664.68, 27.5% above
--       (deduction 908.73), after INSS; Law 15.270 reduction: no tax up to 5,000 a month, then 978.62 - 0.133145 x
--       income until 7,350. INSS employee 7.5% to 1,621.00, 9% to 2,902.84, 12% to 4,354.27, 14% to 8,475.55
--       (Portaria Interministerial MPS/MF 13/2026). Sources: Receita Federal tabelas 2026; Lei 15.270/2025; gov.br/inss.
-- The migration fails if a worked example differs.

-- 1. Engine: Brazil-style reduction
DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure);
BEGIN
  IF position($q$p->'reduction'$q$ IN d) = 0 THEN
    d := replace(d, $q$  IF jsonb_typeof(p->'credit') = 'number' THEN
$q$, $q$  IF jsonb_typeof(p->'reduction') = 'object' THEN
    IF gross <= (p #>> '{reduction,full_up_to}')::numeric THEN
      tax := 0;
    ELSIF gross <= (p #>> '{reduction,zero_at}')::numeric THEN
      tax := greatest(tax - greatest((p #>> '{reduction,a}')::numeric - (p #>> '{reduction,b}')::numeric * gross, 0), 0);
    END IF;
  END IF;
  IF jsonb_typeof(p->'credit') = 'number' THEN
$q$);
    IF position($q$p->'reduction'$q$ IN d) = 0 THEN RAISE EXCEPTION '1123: generic_income_tax patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

-- 2. Engine: banded employee rate on a social line
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n text;
BEGIN
  IF position('employee_bands' IN d) = 0 THEN
    n := replace(d, $q$      IF rate_e > 0 THEN
        amt := round(si_wage * rate_e / 100, 2); v_employee := v_employee + amt;
        si_emp := si_emp || jsonb_build_object(si.x->>'label', coalesce((si_emp->>(si.x->>'label'))::numeric, 0) + amt * 12);
        items := items || hr.item('employee', coalesce(si.x->>'code', 'si_' || si.ord), si.x->>'label', amt, rate_e, si_wage);$q$,
    $q$      IF rate_e > 0 OR jsonb_typeof(si.x->'employee_bands') = 'array' THEN
        amt := CASE WHEN jsonb_typeof(si.x->'employee_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employee_bands', si_wage), 2) ELSE round(si_wage * rate_e / 100, 2) END;
        v_employee := v_employee + amt;
        si_emp := si_emp || jsonb_build_object(si.x->>'label', coalesce((si_emp->>(si.x->>'label'))::numeric, 0) + amt * 12);
        items := items || hr.item('employee', coalesce(si.x->>'code', 'si_' || si.ord), si.x->>'label', amt, nullif(rate_e, 0), si_wage);$q$);
    IF n = d THEN RAISE EXCEPTION '1123: rule_calc patch did not apply'; END IF;
    EXECUTE n;
  END IF;
END
$do$;

-- 3. Tables
INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('CN', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (resident, comprehensive income)',
  'basis', 'Wages taxed on the yearly total at 3% to CNY 36,000, 10% to 144,000, 20% to 300,000, 25% to 420,000, 30% to 660,000, 35% to 960,000 and 45% above, after the CNY 60,000 standard deduction (5,000 a month) and the employee''s social insurance and housing fund. Withheld on the cumulative year-to-date method, which equals one twelfth of this for a steady salary. Special additional deductions (children, elderly care, housing, education, infant care) need the employee''s claim: edit them per employee. Social insurance bases and caps depend on the city.',
  'allowance', 60000, 'deduct_social', true,
  'brackets', '[{"from":0,"rate":3},{"from":36000,"rate":10},{"from":144000,"rate":20},{"from":300000,"rate":25},{"from":420000,"rate":30},{"from":660000,"rate":35},{"from":960000,"rate":45}]'::jsonb),
  ARRAY['https://taxsummaries.pwc.com/peoples-republic-of-china/individual/taxes-on-personal-income', 'https://fgk.chinatax.gov.cn/eng/c102962/c102967/c102997/c103004/c5245849/content.html'], '2026-11-22'),
('PL', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (tax scale, PIT-2 filed)',
  'basis', 'Tax scale 12% to PLN 120,000 and 32% above, less the tax-reducing amount of PLN 3,600 (300 a month with PIT-2), after the standard employee costs (PLN 3,000 a year) and the employee''s ZUS pension, disability and sickness contributions. Health insurance (9% of pay less ZUS) is not deductible. Solidarity levy 4% above PLN 1,000,000. Pension and disability contributions stop at PLN 282,600 a year (applied as 23,550 a month). Relief for under-26s, raised costs and the 50% creative costs are not built in: edit them per employee.',
  'allowance', 0, 'credit', 3600,
  'expense_deduction', '{"pct":100,"max":3000}'::jsonb,
  'deduct_social', '[{"labels":["ZUS emerytalne","ZUS rentowe","ZUS chorobowe"]}]'::jsonb,
  'brackets', '[{"from":0,"rate":12},{"from":120000,"rate":32}]'::jsonb,
  'cess_label', 'Solidarity levy',
  'charges', '[{"label":"Solidarity levy","exempt_up_to":1000000,"bands":[{"from":0,"rate":0},{"from":1000000,"rate":4}]}]'::jsonb,
  'social_caps', jsonb_build_object(
    'ZUS emerytalne', jsonb_build_object('max_wage', 23550, 'note', 'Pension 9.76% + 9.76% up to PLN 282,600 a year (2026).'),
    'ZUS rentowe', jsonb_build_object('max_wage', 23550, 'note', 'Disability 1.5% employee + 6.5% employer up to PLN 282,600 a year (2026).'),
    'Health insurance', jsonb_build_object('employee', 7.7661, 'note', 'Health insurance is 9% of pay less the employee''s ZUS (13.71%), i.e. 7.7661% of pay below the ZUS limit.'))),
  ARRAY['https://taxsummaries.pwc.com/poland/individual/taxes-on-personal-income', 'https://podatki.gov.pl/en/residents', 'https://www.zus.pl/en/firmy/rozliczenia-z-zus/30-krotnosc'], '2026-11-22'),
('BR', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (monthly IRRF on wages)',
  'basis', 'IRRF at 0% to BRL 2,428.80 a month, 7.5% to 2,826.65, 15% to 3,751.05, 22.5% to 4,664.68 and 27.5% above, on pay less INSS, with the Law 15.270 reduction: no tax up to BRL 5,000 a month, then a reduction of 978.62 - 0.133145 x pay until BRL 7,350. Dependants (BRL 189.59 each) and alimony are not built in: edit them per employee. Between about BRL 5,000 and 5,755 the simplified discount (607.20) can give slightly less tax than INSS; the INSS deduction is used.',
  'allowance', 0,
  'deduct_social', '[{"labels":["INSS"]}]'::jsonb,
  'brackets', '[{"from":0,"rate":0},{"from":29145.6,"rate":7.5},{"from":33919.8,"rate":15},{"from":45012.6,"rate":22.5},{"from":55976.16,"rate":27.5}]'::jsonb,
  'reduction', '{"full_up_to":60000,"zero_at":88200,"a":11743.44,"b":0.133145}'::jsonb,
  'social_caps', jsonb_build_object('INSS', jsonb_build_object('max_wage', 8475.55,
     'employee_bands', '[{"from":0,"rate":7.5},{"from":1621,"rate":9},{"from":2902.84,"rate":12},{"from":4354.27,"rate":14}]'::jsonb,
     'note', 'INSS 2026 (employee): 7.5% to BRL 1,621.00, 9% to 2,902.84, 12% to 4,354.27, 14% to 8,475.55, each on its own band.'))),
  ARRAY['https://www.gov.br/receitafederal/pt-br/assuntos/meu-imposto-de-renda/tabelas/2026', 'https://www.planalto.gov.br/ccivil_03/_ato2023-2026/2025/lei/L15270.htm', 'https://www.gov.br/inss/pt-br/direitos-e-deveres/inscricao-e-contribuicao/tabela-de-contribuicao-mensal'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

-- 4. Worked examples
DO $check$
DECLARE r jsonb; p jsonb; s jsonb; inss numeric;
BEGIN
  -- CN: PwC's base 304,000 -> 44,080; salary 200,000 with 15.5% social (31,000) -> taxable 109,000 -> 8,380
  p := (SELECT params FROM hr.income_tax_tables WHERE country = 'CN');
  IF hr.bracket_tax(p->'brackets', 304000) <> 44080 THEN RAISE EXCEPTION '1123: CN 304,000 gives %', hr.bracket_tax(p->'brackets', 304000); END IF;
  r := hr.generic_income_tax(p || '{"_social":{"Pension insurance":16000,"Medical insurance":4000,"Unemployment insurance":1000,"Housing provident fund":10000}}'::jsonb, 200000);
  IF (r->>'tax')::numeric <> 8380 THEN RAISE EXCEPTION '1123: CN 200,000 gives %', r->>'tax'; END IF;
  -- PL 100,000: ZUS 13,710, costs 3,000 -> base 83,290 -> 9,994.80 - 3,600 = 6,394.80
  p := (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'PL');
  r := hr.generic_income_tax(p || '{"_social":{"ZUS emerytalne":9760,"ZUS rentowe":1500,"ZUS chorobowe":2450,"Health insurance":7766.1}}'::jsonb, 100000);
  IF round((r->>'tax')::numeric, 2) <> 6394.80 OR (r->>'cess')::numeric <> 0 THEN RAISE EXCEPTION '1123: PL 100,000 gives tax % levy %', r->>'tax', r->>'cess'; END IF;
  -- PL 1,200,000: solidarity 4% x 200,000 = 8,000
  r := hr.generic_income_tax(p, 1200000);
  IF round((r->>'cess')::numeric, 2) <> 8000 THEN RAISE EXCEPTION '1123: PL levy gives %', r->>'cess'; END IF;
  s := hr.pack_payroll_params('PL');
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'ZUS emerytalne' AND (x->>'max_wage')::numeric = 23550) THEN RAISE EXCEPTION '1123: PL ZUS cap missing'; END IF;
  -- BR INSS on 6,000: 121.575 + 115.3656 + 174.1716 + 230.4022 = 641.51
  s := hr.pack_payroll_params('BR');
  SELECT round(hr.bracket_tax(x->'employee_bands', least(6000, (x->>'max_wage')::numeric)), 2) INTO inss FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'INSS';
  IF inss <> 641.51 THEN RAISE EXCEPTION '1123: BR INSS on 6,000 gives %', inss; END IF;
  -- INSS at the ceiling: 8,475.55 -> 988.09 (official maximum)
  SELECT round(hr.bracket_tax(x->'employee_bands', least(20000, (x->>'max_wage')::numeric)), 2) INTO inss FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'INSS';
  IF abs(inss - 988.09) > 0.02 THEN RAISE EXCEPTION '1123: BR INSS ceiling gives %', inss; END IF;
  -- BR 6,000 a month: base 5,358.49 -> 564.85, reduction 179.75 -> 385.10 a month
  p := (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'BR');
  r := hr.generic_income_tax(p || jsonb_build_object('_social', jsonb_build_object('INSS', 641.51 * 12)), 72000);
  IF abs((r->>'tax')::numeric / 12 - 385.10) > 0.05 THEN RAISE EXCEPTION '1123: BR 6,000 gives % a month', round((r->>'tax')::numeric / 12, 2); END IF;
  -- BR 5,000 a month: no tax; 10,000 a month: no reduction
  r := hr.generic_income_tax(p || '{"_social":{"INSS":6018.24}}'::jsonb, 60000);
  IF (r->>'tax')::numeric <> 0 THEN RAISE EXCEPTION '1123: BR 5,000 should be free, got %', r->>'tax'; END IF;
  r := hr.generic_income_tax(p || jsonb_build_object('_social', jsonb_build_object('INSS', 988.09 * 12)), 120000);
  -- base 9,011.91 x 27.5% - 908.73 = 1,569.55
  IF abs((r->>'tax')::numeric / 12 - 1569.55) > 0.05 THEN RAISE EXCEPTION '1123: BR 10,000 gives % a month', round((r->>'tax')::numeric / 12, 2); END IF;
  -- Countries without the new settings are unchanged
  IF (hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'GH'), 60000)->>'tax')::numeric <> 10254 THEN RAISE EXCEPTION '1123: GH changed'; END IF;
END
$check$;
