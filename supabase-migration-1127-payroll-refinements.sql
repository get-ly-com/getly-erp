-- 1127: Payroll refinements and more per-employee questions.
--   Engine (hr.generic_income_tax): simplified_alternative (yearly amount): taxable income is the lower of the usual
--       result and gross less this amount (Brazil's desconto simplificado, BRL 607.20 a month, used instead of INSS and
--       dependants when it gives less tax).
--   Payslip (hr.rule_calc), social lines: annual_max_wage (stops once pay already counted this year reaches it; pay
--       from approved or paid runs earlier in the calendar year) and employer_bands (banded employer part).
--   Options (hr.apply_tax_options): choice answers may carry patches {value: settings}; count answers may carry
--       credit_steps (yearly credit for the 1st, 2nd, ... one, the last repeating).
-- Countries (checked 22 Nov 2026):
--   BR  simplified discount 607.20 a month (25% of the first band, Receita Federal tabelas 2026)
--   PL  ZUS pension and disability stop at PLN 282,600 a year (applied over the year, not as a monthly cap)
--   ES  solidarity contribution 2026 on pay above 5,101.20 a month (Orden PJC/297/2026 art. 17): up to 5,611.32
--       0.96% employer + 0.19% employee; to 7,651.80 1.04% + 0.21%; above 1.22% + 0.24%
--   IE  2026: single parent band 48,000 and credit +1,900; married one income band 53,000 and personal credit 4,000
--       (Department of Finance, Budget 2026 tax tables; unchanged for 2026)
--   ZA  2027 tax year: secondary rebate 9,765 (65+), tertiary 3,249 (75+); medical scheme fees credit 376 a month for
--       each of the first two people, 254 for each further (SARS guide for employers 2027)
-- The migration fails if a worked example differs.

DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure);
BEGIN
  IF position('simplified_alternative' IN d) = 0 THEN
    d := replace(d, $q$  IF jsonb_typeof(p->'extra_deduction') = 'number' THEN
    taxable := greatest(taxable - (p->>'extra_deduction')::numeric, 0);
  END IF;
$q$, $q$  IF jsonb_typeof(p->'extra_deduction') = 'number' THEN
    taxable := greatest(taxable - (p->>'extra_deduction')::numeric, 0);
  END IF;
  IF jsonb_typeof(p->'simplified_alternative') = 'number' THEN
    taxable := least(taxable, greatest(gross - expense - coalesce((p->>'allowance')::numeric, 0) - (p->>'simplified_alternative')::numeric, 0));
  END IF;
$q$);
    IF position('simplified_alternative' IN d) = 0 THEN RAISE EXCEPTION '1127: generic_income_tax patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('annual_max_wage' IN d) = 0 THEN
    n2 := replace(d, $q$      IF jsonb_typeof(si.x->'max_wage') = 'number' THEN
        si_wage := least(si_wage, (si.x->>'max_wage')::numeric);
      END IF;$q$, $q$      IF jsonb_typeof(si.x->'max_wage') = 'number' THEN
        si_wage := least(si_wage, (si.x->>'max_wage')::numeric);
      END IF;
      IF jsonb_typeof(si.x->'annual_max_wage') = 'number' THEN
        IF ytd IS NULL THEN
          SELECT coalesce(sum(l.gross), 0) INTO ytd FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
            WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
              AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
        END IF;
        si_wage := least(si_wage, greatest((si.x->>'annual_max_wage')::numeric - ytd, 0));
      END IF;$q$);
    n2 := replace(n2, $q$      IF rate_r > 0 THEN
        amt := round(si_wage * rate_r / 100, 2); v_employer := v_employer + amt;$q$, $q$      IF rate_r > 0 OR jsonb_typeof(si.x->'employer_bands') = 'array' THEN
        amt := CASE WHEN jsonb_typeof(si.x->'employer_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employer_bands', si_wage), 2) ELSE round(si_wage * rate_r / 100, 2) END;
        v_employer := v_employer + amt;$q$);
    IF position('annual_max_wage' IN n2) = 0 OR position('employer_bands' IN n2) = 0 THEN RAISE EXCEPTION '1127: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.apply_tax_options(text,jsonb,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('credit_steps' IN d) = 0 THEN
    n2 := replace(d, $q$      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'limits') = 'object'$q$, $q$      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'patches') = 'object' THEN
        IF jsonb_typeof(v) = 'string' AND jsonb_typeof(d->'patches'->(v#>>'{}')) = 'object' THEN p := p || (d->'patches'->(v#>>'{}')); END IF;
      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'limits') = 'object'$q$);
    n2 := replace(n2, $q$        IF n > 0 AND jsonb_typeof(d->'minimum_steps') = 'array' THEN$q$, $q$        IF n > 0 AND jsonb_typeof(d->'credit_steps') = 'array' THEN
          steps := d->'credit_steps';
          FOR i IN 1..n LOOP
            extra_cred := extra_cred + (steps->>(least(i, jsonb_array_length(steps)) - 1))::numeric;
          END LOOP;
        END IF;
        IF n > 0 AND jsonb_typeof(d->'minimum_steps') = 'array' THEN$q$);
    n2 := replace(n2, $q$lim numeric; steps jsonb;$q$, $q$lim numeric; steps jsonb; extra_cred numeric := 0;$q$);
    n2 := replace(n2, $q$  IF jsonb_typeof(o->'extra_credit') = 'number' AND (o->>'extra_credit')::numeric > 0 THEN
    p := p || jsonb_build_object('extra_credit', coalesce((p->>'extra_credit')::numeric, 0) + (o->>'extra_credit')::numeric);
  END IF;$q$, $q$  IF jsonb_typeof(o->'extra_credit') = 'number' AND (o->>'extra_credit')::numeric > 0 THEN extra_cred := extra_cred + (o->>'extra_credit')::numeric; END IF;
  IF extra_cred > 0 THEN p := p || jsonb_build_object('extra_credit', coalesce((p->>'extra_credit')::numeric, 0) + extra_cred); END IF;$q$);
    IF position('credit_steps' IN n2) = 0 OR position('patches' IN n2) = 0 OR position('extra_cred :=' IN n2) = 0 THEN RAISE EXCEPTION '1127: apply_tax_options patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Countries
UPDATE hr.income_tax_tables SET params = params || '{"simplified_alternative":7286.40}'::jsonb,
  sources = array_append(sources, 'https://www.gov.br/receitafederal/pt-br/assuntos/meu-imposto-de-renda/tabelas/2026'), updated_at = now()
  WHERE country = 'BR' AND NOT (params ? 'simplified_alternative');
UPDATE hr.income_tax_tables SET params = jsonb_set(jsonb_set(params,
    '{social_caps,ZUS emerytalne}', '{"max_wage":null,"annual_max_wage":282600,"note":"Pension 9.76% + 9.76% until pay this calendar year reaches PLN 282,600 (2026)."}'::jsonb),
    '{social_caps,ZUS rentowe}', '{"max_wage":null,"annual_max_wage":282600,"note":"Disability 1.5% employee + 6.5% employer until pay this calendar year reaches PLN 282,600 (2026)."}'::jsonb),
  updated_at = now() WHERE country = 'PL';
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{social_caps,Cotización de solidaridad}', '{"add":true,"employee":0,"employer":0,
    "employee_bands":[{"from":0,"rate":0},{"from":5101.20,"rate":0.19},{"from":5611.32,"rate":0.21},{"from":7651.80,"rate":0.24}],
    "employer_bands":[{"from":0,"rate":0},{"from":5101.20,"rate":0.96},{"from":5611.32,"rate":1.04},{"from":7651.80,"rate":1.22}],
    "note":"Solidarity contribution 2026 on pay above EUR 5,101.20 a month (Orden PJC/297/2026 art. 17)."}'::jsonb),
  sources = array_append(sources, 'https://www.boe.es/diario_boe/txt.php?id=BOE-A-2026-7296'), updated_at = now() WHERE country = 'ES';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"status","type":"choice","label":"Tax status","default":"single","choices":[["single","Single, or married and both spouses earn"],["single_parent","Single parent (single person child carer credit)"],["married_one","Married or civil partner, only this person earns"]],
   "patches":{"single_parent":{"brackets":[{"from":0,"rate":20},{"from":48000,"rate":40}],"credit":5900},
              "married_one":{"brackets":[{"from":0,"rate":20},{"from":53000,"rate":40}],"credit":6000}}}]'::jsonb),
  sources = array_append(sources, 'https://assets.gov.ie/static/documents/5851eb5d/TSG_26-01_Income_Tax_.pdf'), updated_at = now() WHERE country = 'IE';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"age","type":"choice","label":"Age at the end of the tax year","default":"under_65","choices":[["under_65","Under 65"],["65","65 to 74"],["75","75 or older"]],
   "patches":{"65":{"credit":27585},"75":{"credit":30834}}},
  {"key":"medical_members","type":"count","label":"People on their medical scheme (including them)","credit_steps":[4512,4512,3048]}]'::jsonb),
  sources = array_append(sources, 'https://www.sars.gov.za/guide-for-employers-in-respect-of-employees-tax-2027/'), updated_at = now() WHERE country = 'ZA';

DO $check$
DECLARE r jsonb; p jsonb; s jsonb; v numeric;
BEGIN
  -- BR 5,500 a month: simplified 607.20 beats INSS 571.51 -> base 4,892.80 -> 436.79 - 246.32 = 190.47 a month
  r := hr.generic_income_tax((SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'BR') || jsonb_build_object('_social', jsonb_build_object('INSS', 571.51 * 12)), 66000);
  IF abs((r->>'tax')::numeric / 12 - 190.47) > 0.05 THEN RAISE EXCEPTION '1127: BR 5,500 gives % a month', round((r->>'tax')::numeric / 12, 2); END IF;
  -- BR 6,000 unchanged (INSS 641.51 beats 607.20): 385.10
  r := hr.generic_income_tax((SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'BR') || jsonb_build_object('_social', jsonb_build_object('INSS', 641.51 * 12)), 72000);
  IF abs((r->>'tax')::numeric / 12 - 385.10) > 0.05 THEN RAISE EXCEPTION '1127: BR 6,000 changed to %', round((r->>'tax')::numeric / 12, 2); END IF;
  -- PL lines now carry the yearly limit, no monthly cap
  s := hr.pack_payroll_params('PL');
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'ZUS emerytalne' AND (x->>'annual_max_wage')::numeric = 282600 AND jsonb_typeof(x->'max_wage') <> 'number') THEN
    RAISE EXCEPTION '1127: PL yearly limit missing: %', s->'social'; END IF;
  -- ES solidarity line on 8,000: employee 0.97 + 4.28 + 0.84 = 6.09
  s := hr.pack_payroll_params('ES');
  SELECT round(hr.bracket_tax(x->'employee_bands', 8000), 2) INTO v FROM jsonb_array_elements(s->'social') x WHERE x->>'label' = 'Cotización de solidaridad';
  IF v IS DISTINCT FROM 6.09 THEN RAISE EXCEPTION '1127: ES solidarity gives %', v; END IF;
  -- IE married one income, 60,000: 10,600 + 2,800 - 6,000 = 7,400; single parent 40,000: 8,000 - 5,900 = 2,100
  r := hr.generic_income_tax(hr.apply_tax_options('IE', (SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), '{"status":"married_one"}'), 60000);
  IF (r->>'tax')::numeric <> 7400 OR (r->>'cess')::numeric <> 1332.82 THEN RAISE EXCEPTION '1127: IE married gives % / %', r->>'tax', r->>'cess'; END IF;
  r := hr.generic_income_tax(hr.apply_tax_options('IE', (SELECT params FROM hr.income_tax_tables WHERE country = 'IE'), '{"status":"single_parent"}'), 40000);
  IF (r->>'tax')::numeric <> 2100 THEN RAISE EXCEPTION '1127: IE single parent gives %', r->>'tax'; END IF;
  -- ZA 300,000: 44,118 + 14,274 = 58,392; 65+: - 27,585 = 30,807; under 65 with 3 on the medical scheme: - 17,820 - 12,072 = 28,500
  r := hr.generic_income_tax(hr.apply_tax_options('ZA', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'ZA'), '{"age":"65"}'), 300000);
  IF (r->>'tax')::numeric <> 30807 THEN RAISE EXCEPTION '1127: ZA 65+ gives %', r->>'tax'; END IF;
  r := hr.generic_income_tax(hr.apply_tax_options('ZA', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'ZA'), '{"medical_members":3}'), 300000);
  IF (r->>'tax')::numeric <> 28500 THEN RAISE EXCEPTION '1127: ZA medical gives %', r->>'tax'; END IF;
  -- Earlier answers unchanged (CN with 1 child and extras = 4,680)
  r := hr.generic_income_tax(hr.apply_tax_options('CN', (SELECT params FROM hr.income_tax_tables WHERE country = 'CN'), '{"children":1,"extra_deduction":12000,"extra_credit":100}')
         || '{"_social":{"Pension insurance":16000,"Medical insurance":4000,"Unemployment insurance":1000,"Housing provident fund":10000}}'::jsonb, 200000);
  IF (r->>'tax')::numeric <> 4680 THEN RAISE EXCEPTION '1127: CN changed to %', r->>'tax'; END IF;
END
$check$;

-- Applied as 1127b/1127c: sysadmin.payroll_tests runs each salary once (DISTINCT) and adds payslip cases:
-- PL 30,000 ZUS pension 2,928.00 (no monthly cap), ES 8,000 solidarity 6.09 employee / 30.37 employer,
-- BR 5,500 income tax 190.47 (simplified discount), IE married one income 616.67, ZA 65+ 2,567.25. 348 checks pass.
