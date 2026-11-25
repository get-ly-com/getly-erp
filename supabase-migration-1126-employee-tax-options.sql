-- 1126: Per-employee tax details for the generic payroll engine.
--   hr.payroll_profiles.tax_options jsonb  the employee's answers, e.g. {"dependants":2,"situation":"1","under_26":true}
--   hr.income_tax_tables.params.options    what each country asks (type bool / count / choice) and what each answer does:
--       patch            bool: these settings replace the table's when ticked
--       deduction_each   count: yearly amount taken off taxable income for each one
--       minimum_steps / minimum_each  count: added to the personal minimum (Spain), which sets the credit
--       limits           choice: no-withholding limit by family situation and number of children (Spain)
--   Every country also takes extra_deduction (yearly, off taxable income) and extra_credit (yearly, off the tax).
--   hr.apply_tax_options(country, income_tax, answers) turns answers into settings; hr.rule_calc uses it.
--   Engine settings added: extra_deduction, extra_credit, exempt_revenue (pay up to this a year is tax free; costs
--   and contributions count only for the taxed part: Poland's under-26 relief).
-- Figures (checked 22 Nov 2026):
--   ES  children under 25: 2,400 / 2,700 / 4,000 / 4,500 each further; under 3: +2,800 each; limits by situación
--       1: -, 17,644, 18,694; 2: 17,197, 18,130, 19,262; 3: 15,876, 16,342, 16,867 (Agencia Tributaria 2026 algorithm)
--   BR  dependant BRL 189.59 a month (Receita Federal tabelas 2026)
--   CN  child education / infant care CNY 2,000 a month per child (PwC China, chinatax.gov.cn)
--   PL  ulga dla młodych: income up to PLN 85,528 a year tax free under 26; contributions on it not deductible
--       (podatki.gov.pl)
--   NL  no payroll tax credit at this employer: no credits (Belastingdienst)
--   AU  tax-free threshold not claimed: rates from the first dollar, no low income tax offset (approximates ATO scale 1)

ALTER TABLE hr.payroll_profiles ADD COLUMN IF NOT EXISTS tax_options jsonb NOT NULL DEFAULT '{}'::jsonb;

-- 1. Engine
DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure);
BEGIN
  IF position('exempt_revenue' IN d) = 0 THEN
    d := replace(d, $q$  taxable := greatest(gross - expense - social - coalesce((p->>'allowance')::numeric, 0), 0);
$q$, $q$  IF jsonb_typeof(p->'exempt_revenue') = 'number' AND gross > 0 THEN
    part := greatest(gross - (p->>'exempt_revenue')::numeric, 0);
    social := round(social * part / gross, 2);
    expense := least(expense, part);
    gross := part;
  END IF;
  taxable := greatest(gross - expense - social - coalesce((p->>'allowance')::numeric, 0), 0);
  IF jsonb_typeof(p->'extra_deduction') = 'number' THEN
    taxable := greatest(taxable - (p->>'extra_deduction')::numeric, 0);
  END IF;
$q$);
    d := replace(d, $q$  IF jsonb_typeof(p->'min_tax') = 'number' AND$q$, $q$  IF jsonb_typeof(p->'extra_credit') = 'number' THEN
    tax := greatest(tax - (p->>'extra_credit')::numeric, 0);
  END IF;
  IF jsonb_typeof(p->'min_tax') = 'number' AND$q$);
    IF position('exempt_revenue' IN d) = 0 OR position('extra_deduction' IN d) = 0 OR position('extra_credit' IN d) = 0 THEN
      RAISE EXCEPTION '1126: generic_income_tax patch did not apply';
    END IF;
    EXECUTE d;
  END IF;
END
$do$;

CREATE OR REPLACE FUNCTION hr.apply_tax_options(p_country text, p jsonb, o jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
  defs jsonb := (SELECT params->'options' FROM hr.income_tax_tables WHERE country = p_country);
  d jsonb; v jsonb; n int; i int; extra_ded numeric := 0; extra_min numeric := 0; lim numeric; steps jsonb;
BEGIN
  IF p IS NULL THEN RETURN p; END IF;
  o := CASE WHEN jsonb_typeof(o) = 'object' THEN o ELSE '{}'::jsonb END;
  IF jsonb_typeof(defs) = 'array' THEN
    FOR d IN SELECT * FROM jsonb_array_elements(defs) LOOP
      v := coalesce(o->(d->>'key'), d->'default');
      IF d->>'type' = 'bool' THEN
        IF v = 'true'::jsonb AND jsonb_typeof(d->'patch') = 'object' THEN p := p || (d->'patch'); END IF;
      ELSIF d->>'type' = 'count' THEN
        n := CASE WHEN jsonb_typeof(v) = 'number' THEN least(greatest(floor((v#>>'{}')::numeric)::int, 0), 20) ELSE 0 END;
        IF n > 0 AND jsonb_typeof(d->'deduction_each') = 'number' THEN extra_ded := extra_ded + n * (d->>'deduction_each')::numeric; END IF;
        IF n > 0 AND jsonb_typeof(d->'minimum_each') = 'number' THEN extra_min := extra_min + n * (d->>'minimum_each')::numeric; END IF;
        IF n > 0 AND jsonb_typeof(d->'minimum_steps') = 'array' THEN
          steps := d->'minimum_steps';
          FOR i IN 1..n LOOP
            extra_min := extra_min + (steps->>(least(i, jsonb_array_length(steps)) - 1))::numeric;
          END LOOP;
        END IF;
      ELSIF d->>'type' = 'choice' AND jsonb_typeof(d->'limits') = 'object' AND jsonb_typeof(v) = 'string' AND (d->'limits') ? (v#>>'{}') THEN
        n := CASE WHEN jsonb_typeof(o->(d->>'count_key')) = 'number' THEN least(greatest(floor((o->>(d->>'count_key'))::numeric)::int, 0), 2) ELSE 0 END;
        lim := (d->'limits'->(v#>>'{}')->>n)::numeric;
        IF lim IS NOT NULL AND jsonb_typeof(p->'withholding_limit') = 'object' THEN
          p := jsonb_set(p, '{withholding_limit,exempt_up_to}', to_jsonb(lim));
        END IF;
      END IF;
    END LOOP;
  END IF;
  IF extra_min > 0 AND jsonb_typeof(p->'minimum_base') = 'number' THEN
    p := p || jsonb_build_object('credit', round(hr.bracket_tax(p->'brackets', (p->>'minimum_base')::numeric + extra_min), 2));
  END IF;
  IF jsonb_typeof(o->'extra_deduction') = 'number' AND (o->>'extra_deduction')::numeric > 0 THEN extra_ded := extra_ded + (o->>'extra_deduction')::numeric; END IF;
  IF extra_ded > 0 THEN p := p || jsonb_build_object('extra_deduction', coalesce((p->>'extra_deduction')::numeric, 0) + extra_ded); END IF;
  IF jsonb_typeof(o->'extra_credit') = 'number' AND (o->>'extra_credit')::numeric > 0 THEN
    p := p || jsonb_build_object('extra_credit', coalesce((p->>'extra_credit')::numeric, 0) + (o->>'extra_credit')::numeric);
  END IF;
  RETURN p;
END $$;
REVOKE ALL ON FUNCTION hr.apply_tax_options(text, jsonb, jsonb) FROM public, anon;

-- What the payroll screen asks for a country (public tax facts only)
CREATE OR REPLACE FUNCTION hr.tax_options_for(p_country text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT params->'options' FROM hr.income_tax_tables WHERE country = upper(p_country)), '[]'::jsonb) $$;
REVOKE ALL ON FUNCTION hr.tax_options_for(text) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.tax_options_for(text) TO authenticated;

-- 2. Payslip uses the answers
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('apply_tax_options' IN d) = 0 THEN
    n2 := replace(d, $q$gt := hr.generic_income_tax(k->'income_tax' || jsonb_build_object('_social', si_emp), gross * 12);$q$,
      $q$gt := hr.generic_income_tax(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options) || jsonb_build_object('_social', si_emp), gross * 12);$q$);
    IF n2 = d THEN RAISE EXCEPTION '1126: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- 3. Saving the answers
DO $do$
DECLARE d text := pg_get_functiondef('hr.save_payroll_profile(uuid,uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('tax_options' IN d) = 0 THEN
    n2 := replace(d, $q$  RETURN (SELECT row_to_json(f) FROM hr.payroll_profiles f WHERE employee_id = p_employee);$q$,
    $q$  IF p_data ? 'tax_options' THEN
    IF jsonb_typeof(p_data->'tax_options') <> 'object' OR (SELECT count(*) FROM jsonb_object_keys(p_data->'tax_options')) > 12
       OR EXISTS (SELECT 1 FROM jsonb_each(p_data->'tax_options') e
                  WHERE e.key !~ '^[a-z0-9_]{1,40}$'
                     OR NOT (jsonb_typeof(e.value) IN ('boolean', 'null')
                             OR (jsonb_typeof(e.value) = 'number' AND (e.value#>>'{}')::numeric BETWEEN 0 AND 1e9)
                             OR (jsonb_typeof(e.value) = 'string' AND length(e.value#>>'{}') <= 10))) THEN
      RAISE EXCEPTION 'Tax details must be numbers of zero or more, yes/no answers or short choices';
    END IF;
    UPDATE hr.payroll_profiles SET tax_options = jsonb_strip_nulls(p_data->'tax_options'), updated_at = now() WHERE employee_id = p_employee;
  END IF;
  RETURN (SELECT row_to_json(f) FROM hr.payroll_profiles f WHERE employee_id = p_employee);$q$);
    IF n2 = d THEN RAISE EXCEPTION '1126: save_payroll_profile patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- 4. What each country asks
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('minimum_base', 5550, 'options', '[
  {"key":"situation","type":"choice","label":"Situación familiar (modelo 145)","default":"3","choices":[["3","3: any other case"],["1","1: single, widowed or separated, with children"],["2","2: married, spouse earns under 1,500 a year"]],"count_key":"dependants",
   "limits":{"1":[null,17644,18694],"2":[17197,18130,19262],"3":[15876,16342,16867]}},
  {"key":"dependants","type":"count","label":"Children under 25 living with them","minimum_steps":[2400,2700,4000,4500]},
  {"key":"dependants_under3","type":"count","label":"Of those, children under 3","minimum_each":2800}]'::jsonb), updated_at = now() WHERE country = 'ES';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"dependants","type":"count","label":"Dependants for income tax (BRL 189.59 a month each)","deduction_each":2275.08}]'::jsonb), updated_at = now() WHERE country = 'BR';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"children","type":"count","label":"Children for the child education or infant care deduction (CNY 2,000 a month each)","deduction_each":24000}]'::jsonb), updated_at = now() WHERE country = 'CN';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"under_26","type":"bool","label":"Under 26 (ulga dla młodych: first PLN 85,528 of pay a year is tax free)","patch":{"exempt_revenue":85528}}]'::jsonb), updated_at = now() WHERE country = 'PL';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"no_tax_credit","type":"bool","label":"Does not apply the tax credit (loonheffingskorting) at this employer","patch":{"tax_credits":[]}}]'::jsonb), updated_at = now() WHERE country = 'NL';
UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('options', '[
  {"key":"no_tax_free_threshold","type":"bool","label":"Not claiming the tax-free threshold with this employer (for example a second job)","patch":{"brackets":[{"from":0,"rate":15},{"from":45000,"rate":30},{"from":135000,"rate":37},{"from":190000,"rate":45}],"credit":0}}]'::jsonb), updated_at = now() WHERE country = 'AU';

-- 5. Worked examples
DO $check$
DECLARE r jsonb; p jsonb;
BEGIN
  -- ES 30,000, 2 children, situación 3: minimum 10,650 -> credit 2,023.50; 5,980.50 - 2,023.50 = 3,957.00
  p := hr.apply_tax_options('ES', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'ES'), '{"situation":"3","dependants":2}');
  IF (p->>'credit')::numeric <> 2023.50 OR (p #>> '{withholding_limit,exempt_up_to}')::numeric <> 16867 THEN RAISE EXCEPTION '1126: ES options give %', p->'credit'; END IF;
  r := hr.generic_income_tax(p || '{"_social":{"Contingencias comunes":1410,"Desempleo":465,"Formación profesional":30,"MEI":45}}'::jsonb, 30000);
  IF round((r->>'tax')::numeric, 2) <> 3957.00 THEN RAISE EXCEPTION '1126: ES 30,000 with 2 children gives %', r->>'tax'; END IF;
  -- ES 3 children, one under 3: 2,400 + 2,700 + 4,000 + 2,800 = 11,900 -> minimum 17,450 -> 2,365.50 + 5,000 x 24% = 3,565.50
  p := hr.apply_tax_options('ES', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'ES'), '{"dependants":3,"dependants_under3":1}');
  IF (p->>'credit')::numeric <> 3565.50 OR (p #>> '{withholding_limit,exempt_up_to}')::numeric <> 16867 THEN RAISE EXCEPTION '1126: ES 3 children gives %', p->'credit'; END IF;
  -- BR 6,000 with 2 dependants: base 5,358.49 - 379.18 = 4,979.31 -> 460.58 - 179.75 = 280.83 a month
  r := hr.generic_income_tax(hr.apply_tax_options('BR', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'BR'), '{"dependants":2}')
         || jsonb_build_object('_social', jsonb_build_object('INSS', 641.51 * 12)), 72000);
  IF abs((r->>'tax')::numeric / 12 - 280.83) > 0.05 THEN RAISE EXCEPTION '1126: BR 2 dependants gives % a month', round((r->>'tax')::numeric / 12, 2); END IF;
  -- PL 144,000 under 26: taxed 58,472, ZUS 19,742.40 x 0.406056 = 8,016.51, costs 3,000 -> 47,455.49 x 12% - 3,600 = 2,094.66
  r := hr.generic_income_tax(hr.apply_tax_options('PL', (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'PL'), '{"under_26":true}')
         || '{"_social":{"ZUS emerytalne":14054.4,"ZUS rentowe":2160,"ZUS chorobowe":3528}}'::jsonb, 144000);
  IF abs((r->>'tax')::numeric - 2094.66) > 0.05 THEN RAISE EXCEPTION '1126: PL under 26 gives %', r->>'tax'; END IF;
  -- NL 50,000 without the credit: 18,076.22
  r := hr.generic_income_tax(hr.apply_tax_options('NL', (SELECT params FROM hr.income_tax_tables WHERE country = 'NL'), '{"no_tax_credit":true}'), 50000);
  IF abs((r->>'tax')::numeric - 18076.22) > 0.05 THEN RAISE EXCEPTION '1126: NL no credit gives %', r->>'tax'; END IF;
  -- AU 60,000 without the threshold: 6,750 + 4,500 = 11,250; Medicare unchanged 1,200
  r := hr.generic_income_tax(hr.apply_tax_options('AU', (SELECT params FROM hr.income_tax_tables WHERE country = 'AU'), '{"no_tax_free_threshold":true}'), 60000);
  IF round((r->>'tax')::numeric) <> 11250 OR round((r->>'cess')::numeric) <> 1200 THEN RAISE EXCEPTION '1126: AU no threshold gives % / %', r->>'tax', r->>'cess'; END IF;
  -- Any country: extra deduction and credit (KE untouched otherwise)
  r := hr.generic_income_tax(hr.apply_tax_options('CN', (SELECT params FROM hr.income_tax_tables WHERE country = 'CN'), '{"children":1,"extra_deduction":12000,"extra_credit":100}')
         || '{"_social":{"Pension insurance":16000,"Medical insurance":4000,"Unemployment insurance":1000,"Housing provident fund":10000}}'::jsonb, 200000);
  -- taxable 109,000 - 24,000 - 12,000 = 73,000 -> 1,080 + 3,700 = 4,780 - 100 = 4,680
  IF (r->>'tax')::numeric <> 4680 THEN RAISE EXCEPTION '1126: CN options give %', r->>'tax'; END IF;
  -- No answers: unchanged
  IF hr.apply_tax_options('ES', (SELECT params FROM hr.income_tax_tables WHERE country = 'ES'), '{}') <> (SELECT params FROM hr.income_tax_tables WHERE country = 'ES') THEN
    RAISE EXCEPTION '1126: empty answers changed the ES settings'; END IF;
END
$check$;

-- 6. Applied as 1126b: sysadmin.payroll_tests (1125) gives each case optional answers ("opts", saved as the test
--    employee's tax_options) and checks CN with 1 child (498.34), BR with 2 dependants (280.83), ES situación 3 with
--    2 children (329.75), AU without the threshold (937.50), NL without the credit (1,506.35), PL under 26 (174.56).
