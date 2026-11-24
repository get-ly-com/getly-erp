-- 1124: Spain and the Netherlands payroll tax for the generic engine, and three engine settings they need.
--   income_reductions [{base, bands, max?}]  taken off taxable income: base + bands applied to net pay (gross less the
--                                     employee's social contributions), never below 0 or above max. Spain's
--                                     reducción por obtención de rendimientos del trabajo.
--   tax_credits [{label?, base, bands, max?}]  taken off the tax: base + bands applied to gross pay, never below 0 or
--                                     above max. The Netherlands' general tax credit and labour tax credit.
--   withholding_limit {exempt_up_to, pct, cap_up_to}  no tax up to exempt_up_to; up to cap_up_to, tax is at most pct%
--                                     of the excess. Spain's límite excluyente and the 43% limit (art. 81, 85.3 RIRPF).
-- Checked 22 Nov 2026:
--   ES 2026: Agencia Tributaria "Algoritmo de cálculo del tipo de retención 2026": scale 19% to 12,450, 24% to 20,200,
--      30% to 35,200, 37% to 60,000, 45% to 300,000, 47% above; other expenses 2,000; reduction 7,302 up to net
--      14,852, less 1.75 x excess to 17,673.52 (2,364.34), less 1.14 x excess to 19,747.50; personal minimum 5,550
--      (cuota = scale(base) - scale(5,550) = credit 1,054.50); no withholding up to 15,876 (single, no children) and
--      at most 43% of the excess up to 35,200. Social security 2026 (Orden PJC/297/2026, Garrigues, seg-social.es):
--      employee 4.70% + 1.55% + 0.10% + 0.15% MEI on pay up to 5,101.20 a month.
--   NL 2026: Belastingdienst payroll tables 2026: 35.75% to 38,883, 37.56% to 78,426, 49.50% above (below state pension
--      age); general tax credit 3,115 less 6.398% above 29,736; labour tax credit 8.324% to 11,965, 31.009% to 25,845,
--      1.950% to 45,592 (max 5,685), less 6.510% above 45,592 (nil at 132,920).
-- Italy is still left out: the 2026 employee deduction (detrazione lavoro dipendente), the cuneo fiscale amounts and the
-- INPS employee rate were not confirmed from an official page.
-- The migration fails if a worked example differs.

DO $do$
DECLARE d text := pg_get_functiondef('hr.generic_income_tax(jsonb,numeric)'::regprocedure);
BEGIN
  IF position('income_reductions' IN d) = 0 THEN
    d := replace(d, $q$  taxable := greatest(gross - expense - social - coalesce((p->>'allowance')::numeric, 0), 0);
$q$, $q$  taxable := greatest(gross - expense - social - coalesce((p->>'allowance')::numeric, 0), 0);
  IF jsonb_typeof(p->'income_reductions') = 'array' THEN
    FOR g IN SELECT * FROM jsonb_array_elements(p->'income_reductions') LOOP
      part := greatest(coalesce((g->>'base')::numeric, 0) + hr.bracket_tax(coalesce(g->'bands', '[]'::jsonb), greatest(gross - social, 0)), 0);
      IF jsonb_typeof(g->'max') = 'number' THEN part := least(part, (g->>'max')::numeric); END IF;
      taxable := greatest(taxable - round(part, 2), 0);
    END LOOP;
  END IF;
$q$);
    d := replace(d, $q$  IF jsonb_typeof(p->'min_tax') = 'number' AND$q$, $q$  IF jsonb_typeof(p->'tax_credits') = 'array' THEN
    FOR g IN SELECT * FROM jsonb_array_elements(p->'tax_credits') LOOP
      part := greatest(coalesce((g->>'base')::numeric, 0) + hr.bracket_tax(coalesce(g->'bands', '[]'::jsonb), gross), 0);
      IF jsonb_typeof(g->'max') = 'number' THEN part := least(part, (g->>'max')::numeric); END IF;
      tax := greatest(tax - round(part, 2), 0);
    END LOOP;
  END IF;
  IF jsonb_typeof(p->'withholding_limit') = 'object' THEN
    IF gross <= (p #>> '{withholding_limit,exempt_up_to}')::numeric THEN
      tax := 0;
    ELSIF gross <= coalesce((p #>> '{withholding_limit,cap_up_to}')::numeric, gross) THEN
      tax := least(tax, round((gross - (p #>> '{withholding_limit,exempt_up_to}')::numeric) * (p #>> '{withholding_limit,pct}')::numeric / 100, 2));
    END IF;
  END IF;
  IF jsonb_typeof(p->'min_tax') = 'number' AND$q$);
    IF position('income_reductions' IN d) = 0 OR position('tax_credits' IN d) = 0 OR position('withholding_limit' IN d) = 0 THEN
      RAISE EXCEPTION '1124: generic_income_tax patch did not apply';
    END IF;
    EXECUTE d;
  END IF;
END
$do$;

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('ES', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (single, no children, under 65, permanent contract)',
  'basis', 'Withholding as in the Agencia Tributaria 2026 algorithm: pay less social security, the general 2,000 expense and the reduction for work income (7,302 tapering to nil at net pay of 19,747.50), taxed on the withholding scale (19% to EUR 12,450, 24% to 20,200, 30% to 35,200, 37% to 60,000, 45% to 300,000, 47% above), less the same scale on the personal minimum of 5,550. No withholding up to EUR 15,876, and at most 43% of the excess up to 35,200. Family situation, children, disability, mobility, mortgage and the minimum rates for short contracts change it: edit them per employee.',
  'allowance', 0, 'credit', 1054.50,
  'expense_deduction', '{"pct":100,"max":2000}'::jsonb,
  'deduct_social', true,
  'brackets', '[{"from":0,"rate":19},{"from":12450,"rate":24},{"from":20200,"rate":30},{"from":35200,"rate":37},{"from":60000,"rate":45},{"from":300000,"rate":47}]'::jsonb,
  'income_reductions', '[{"label":"Reducción por rendimientos del trabajo","base":7302,"bands":[{"from":0,"rate":0},{"from":14852,"rate":-175},{"from":17673.52,"rate":-114}]}]'::jsonb,
  'withholding_limit', '{"exempt_up_to":15876,"pct":43,"cap_up_to":35200}'::jsonb,
  'social_caps', jsonb_build_object(
    'Contingencias comunes', jsonb_build_object('max_wage', 5101.20),
    'Desempleo', jsonb_build_object('max_wage', 5101.20),
    'FOGASA', jsonb_build_object('max_wage', 5101.20),
    'Formación profesional', jsonb_build_object('max_wage', 5101.20),
    'MEI', jsonb_build_object('max_wage', 5101.20, 'note', 'MEI 2026: 0.15% employee, 0.75% employer. All contributions on pay up to EUR 5,101.20 a month (2026 maximum base); the solidarity contribution above it is not built in.'))),
  ARRAY['https://sede.agenciatributaria.gob.es/static_files/Sede/Programas_ayuda/Retenciones/2026/ALGORITMO_2026.pdf', 'https://www.garrigues.com/en_GB/new/spain-order-social-security-contributions-spain-2026-has-been-published', 'https://www.seg-social.es/wps/portal/wss/internet/Trabajadores/CotizacionRecaudacionTrabajadores/36537/36538'], '2026-11-22'),
('NL', 'Calendar year 2026', jsonb_build_object(
  'tax_year', 'Calendar year 2026 (below state pension age, applying the payroll tax credit)',
  'basis', 'Wage tax and national insurance together: 35.75% to EUR 38,883, 37.56% to 78,426 and 49.50% above, less the general tax credit (3,115, less 6.398% of income above 29,736) and the labour tax credit (up to 5,685, less 6.510% of income above 45,592). For employees below state pension age who apply the tax credit at this employer (loonheffingskorting). The 30% ruling, pension contributions and the special-rate table for holiday pay and bonuses are not built in: edit them per employee.',
  'allowance', 0,
  'brackets', '[{"from":0,"rate":35.75},{"from":38883,"rate":37.56},{"from":78426,"rate":49.50}]'::jsonb,
  'tax_credits', '[{"label":"Algemene heffingskorting","base":3115,"bands":[{"from":0,"rate":0},{"from":29736,"rate":-6.398}]},{"label":"Arbeidskorting","base":0,"max":5685,"bands":[{"from":0,"rate":8.324},{"from":11965,"rate":31.009},{"from":25845,"rate":1.95},{"from":45587.38,"rate":0},{"from":45592,"rate":-6.51}]}]'::jsonb),
  ARRAY['https://www.belastingdienst.nl/wps/wcm/connect/bldcontenten/belastingdienst/business/payroll_taxes/you_are_not_established_in_the_netherlands_are_you_required_to_withhold_payroll_taxes/when_you_are_going_to_withhold_payroll_taxes/calculating_payroll_taxes/rates/rates-2026/table-1-brackets-wage-tax-national-insurance-contributions-2026', 'https://www.belastingdienst.nl/wps/wcm/connect/bldcontenten/belastingdienst/business/payroll_taxes/you_are_not_established_in_the_netherlands_are_you_required_to_withhold_payroll_taxes/when_you_are_going_to_withhold_payroll_taxes/calculating_payroll_taxes/rates/rates-2026/table-2a-2b-tax-credits-2026'], '2026-11-22')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, updated_at = now();

DO $check$
DECLARE r jsonb; p jsonb;
BEGIN
  p := (SELECT params - 'social_caps' FROM hr.income_tax_tables WHERE country = 'ES');
  -- ES 30,000: SS 1,950, reduction 0, base 26,050 -> 4,225.50 + 1,755 = 5,980.50 - 1,054.50 = 4,926.00 (43% limit 6,073.32)
  r := hr.generic_income_tax(p || '{"_social":{"Contingencias comunes":1410,"Desempleo":465,"Formación profesional":30,"MEI":45}}'::jsonb, 30000);
  IF round((r->>'tax')::numeric, 2) <> 4926.00 THEN RAISE EXCEPTION '1124: ES 30,000 gives %', r->>'tax'; END IF;
  -- ES 18,000: SS 1,170, net 16,830, reduction 3,840.50, base 10,989.50 -> 2,088.01 - 1,054.50 = 1,033.51; 43% limit 913.32
  r := hr.generic_income_tax(p || '{"_social":{"Contingencias comunes":846,"Desempleo":279,"Formación profesional":18,"MEI":27}}'::jsonb, 18000);
  IF round((r->>'tax')::numeric, 2) <> 913.32 THEN RAISE EXCEPTION '1124: ES 18,000 gives %', r->>'tax'; END IF;
  -- ES 15,000: under the limit
  r := hr.generic_income_tax(p || '{"_social":{"Contingencias comunes":705}}'::jsonb, 15000);
  IF (r->>'tax')::numeric <> 0 THEN RAISE EXCEPTION '1124: ES 15,000 gives %', r->>'tax'; END IF;
  -- ES 80,000: SS capped 6.5% x 61,214.40 = 3,978.94; base 74,021.06 -> 17,901.50 + 6,309.48 = 24,210.98 - 1,054.50 = 23,156.48
  r := hr.generic_income_tax(p || '{"_social":{"Contingencias comunes":2877.08,"Desempleo":948.82,"Formación profesional":61.21,"MEI":91.83}}'::jsonb, 80000);
  IF abs((r->>'tax')::numeric - 23156.48) > 0.05 THEN RAISE EXCEPTION '1124: ES 80,000 gives %', r->>'tax'; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(hr.pack_payroll_params('ES')->'social') x WHERE x->>'label' = 'MEI' AND (x->>'max_wage')::numeric = 5101.20) THEN RAISE EXCEPTION '1124: ES cap missing'; END IF;

  p := (SELECT params FROM hr.income_tax_tables WHERE country = 'NL');
  -- NL 50,000: 18,076.22 - general 1,818.51 - labour 5,398.03 = 10,859.68
  r := hr.generic_income_tax(p, 50000);
  IF abs((r->>'tax')::numeric - 10859.68) > 0.05 THEN RAISE EXCEPTION '1124: NL 50,000 gives %', r->>'tax'; END IF;
  -- NL 20,000: 7,150 - 3,115 - 3,487.54 = 547.46
  r := hr.generic_income_tax(p, 20000);
  IF abs((r->>'tax')::numeric - 547.46) > 0.05 THEN RAISE EXCEPTION '1124: NL 20,000 gives %', r->>'tax'; END IF;
  -- NL 150,000: no credits; 13,900.67 + 14,852.35 + 35,429.13 = 64,182.15
  r := hr.generic_income_tax(p, 150000);
  IF abs((r->>'tax')::numeric - 64182.15) > 0.05 THEN RAISE EXCEPTION '1124: NL 150,000 gives %', r->>'tax'; END IF;
  -- Earlier countries unchanged
  IF (hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'GH'), 60000)->>'tax')::numeric <> 10254 THEN RAISE EXCEPTION '1124: GH changed'; END IF;
  IF round((hr.generic_income_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'AU'), 60000)->>'tax')::numeric) <> 8420 THEN RAISE EXCEPTION '1124: AU changed'; END IF;
END
$check$;
