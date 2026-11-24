-- 1132: Australia withholds with the ATO's own formula (Schedule 1, LI 2026/18), not a yearly estimate.
-- Checked against official sources on 22 Nov 2026 (see migration 1133 notes for the other countries):
--   New Zealand: Get-ly matches IRD's IR340 2027 weekly PAYE tables to the cent (rows are priced at the middle of
--     each band, e.g. $995 a week -> 170.53 including ACC; Get-ly 170.54).
--   Australia: the yearly estimate was close for scale 2 ($801.67 vs $810 a month on $5,000) but far off for a
--     payee not claiming the tax-free threshold (scale 1: $1,037.50 vs $1,291). Employers must withhold the
--     Schedule 1 amounts, so Australia now uses them.
-- Schedule 1 (payments from 1 July 2026), weekly formula y = a x - b, x = weekly earnings ignoring cents plus 99
-- cents, y rounded to the nearest dollar (50 cents up). Monthly: earnings (+1 cent if they end in 33 cents) x 3 / 13
-- gives the weekly equivalent; the rounded weekly amount x 13 / 3, rounded to the nearest dollar, is withheld.
-- Scales 1 and 2 include the Medicare levy.
--   hr.ato_weekly(scale, weekly)    rounded weekly withholding
--   hr.ato_monthly(scale, monthly)  monthly withholding
--   income_tax.ato_scale            the coefficient rows [{lt, a, b}] (lt null = and over); the AU option
--                                   "no tax-free threshold" switches it to scale 1
--   hr.rule_calc                    uses the formula when ato_scale is set; the Medicare levy is inside it

CREATE OR REPLACE FUNCTION hr.ato_weekly(p_scale jsonb, p_weekly numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN r IS NULL OR r->>'a' IS NULL THEN 0
    ELSE greatest(floor((r->>'a')::numeric * (floor(p_weekly) + 0.99) - (r->>'b')::numeric + 0.5), 0) END
  FROM (SELECT (SELECT x FROM jsonb_array_elements(p_scale) x
                WHERE x->>'lt' IS NULL OR floor(p_weekly) < (x->>'lt')::numeric
                ORDER BY coalesce((x->>'lt')::numeric, 1e15) LIMIT 1) r) q $$;

CREATE OR REPLACE FUNCTION hr.ato_monthly(p_scale jsonb, p_monthly numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT floor(hr.ato_weekly(p_scale,
           (p_monthly + CASE WHEN round(p_monthly * 100) % 100 = 33 THEN 0.01 ELSE 0 END) * 3 / 13) * 13 / 3 + 0.5) $$;

-- Coefficients (Schedule 1, from 1 July 2026)
UPDATE hr.income_tax_tables SET params = jsonb_set(params || jsonb_build_object('ato_scale', '[
    {"lt":362,"a":null,"b":null},{"lt":538,"a":0.1500,"b":54.3462},{"lt":673,"a":0.2500,"b":108.2135},
    {"lt":721,"a":0.1700,"b":54.3473},{"lt":865,"a":0.1790,"b":60.8377},{"lt":1282,"a":0.3227,"b":185.1935},
    {"lt":2596,"a":0.3200,"b":181.7319},{"lt":3653,"a":0.3900,"b":363.4627},{"lt":null,"a":0.4700,"b":655.7704}]'::jsonb),
  '{options}', '[{"key":"no_tax_free_threshold","type":"bool","label":"Not claiming the tax-free threshold with this employer (for example a second job)",
     "patch":{"brackets":[{"from":0,"rate":15},{"from":45000,"rate":30},{"from":135000,"rate":37},{"from":190000,"rate":45}],"credit":0,
       "ato_scale":[{"lt":188,"a":0.1500,"b":0.1500},{"lt":371,"a":0.2084,"b":11.0185},{"lt":515,"a":0.1790,"b":0.1066},
                    {"lt":932,"a":0.3227,"b":74.1674},{"lt":2246,"a":0.3200,"b":71.6508},{"lt":3303,"a":0.3900,"b":228.8816},
                    {"lt":null,"a":0.4700,"b":493.1893}]}}]'::jsonb),
  sources = array_append(sources, 'https://www.ato.gov.au/law/view/view.htm?docid=%22OPS%2FLI202618%2F00001%22'),
  updated_at = now()
  WHERE country = 'AU';
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb(
  'Withheld with the ATO Schedule 1 formula for payments from 1 July 2026 (scale 2 when the tax-free threshold is claimed, scale 1 when not); the amount includes the Medicare levy. Rates behind it: 0% to AUD 18,200, 15% to 45,000, 30% to 135,000, 37% to 190,000, 45% above, less the low income tax offset, plus the 2% Medicare levy shaded in from 28,011. Tax offsets claimed on the withholding declaration, HELP/STSL debts, non-residents and working holiday makers are not built in: edit them per employee.'::text)),
  updated_at = now() WHERE country = 'AU';

-- Payslips: use the formula when the pack's income tax carries an ATO scale
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('ato_monthly' IN d) = 0 THEN
    n2 := replace(d, $q$gt := hr.generic_income_tax(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options) || jsonb_build_object('_social', si_emp), gross * 12);$q$,
      $q$gt := hr.generic_income_tax(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options) || jsonb_build_object('_social', si_emp), gross * 12);
      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ato_scale') = 'array' THEN
        gt := jsonb_build_object('tax', 12 * hr.ato_monthly(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ato_scale', gross),
                                 'surcharge', 0, 'cess', 0, 'taxable', gross * 12);
      END IF;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1132: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- The 2027 next row (1131) carries the same coefficients until the ATO publishes 2027-28 ones on 1 July 2027
UPDATE hr.income_tax_next SET params = params || jsonb_build_object('ato_scale', (SELECT params->'ato_scale' FROM hr.income_tax_tables WHERE country = 'AU'),
    'options', (SELECT params->'options' FROM hr.income_tax_tables WHERE country = 'AU'))
  WHERE country = 'AU';

-- Payroll tests: the AU cases now expect the Schedule 1 amounts
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.payroll_tests()'::regprocedure); n2 text;
BEGIN
  n2 := replace(d, $a${"c":"AU","sal":5000,"code":"income_tax","want":701.67},
    {"c":"AU","sal":5000,"code":"income_tax_cess","want":100.00},$a$, $b${"c":"AU","sal":5000,"code":"income_tax","want":810.00},$b$);
  n2 := replace(n2, $a${"c":"AU","sal":5000.01,"code":"income_tax","want":937.50,"opts":{"no_tax_free_threshold":true}}$a$,
    $b${"c":"AU","sal":5000.01,"code":"income_tax","want":1291.00,"opts":{"no_tax_free_threshold":true}}$b$);
  IF n2 = d OR position('810.00' IN n2) = 0 OR position('1291.00' IN n2) = 0 THEN RAISE EXCEPTION '1132: payroll_tests patch did not apply'; END IF;
  EXECUTE n2;
END
$do$;

-- Checks against the ATO's own sample data (Schedule 1, weekly withholding amounts)
DO $check$
DECLARE s2 jsonb := (SELECT params->'ato_scale' FROM hr.income_tax_tables WHERE country = 'AU');
        s1 jsonb := (SELECT params #> '{options,0,patch,ato_scale}' FROM hr.income_tax_tables WHERE country = 'AU');
        rec record; bad text := '';
BEGIN
  FOR rec IN SELECT * FROM (VALUES
    (116, 17, 0), (187, 28, 0), (249, 41, 0), (362, 65, 0), (370, 66, 1), (514, 92, 23), (538, 100, 27),
    (672, 143, 60), (720, 158, 68), (864, 205, 94), (907, 219, 108), (931, 227, 116), (1134, 292, 181),
    (1281, 339, 229), (1844, 519, 409), (2119, 607, 497), (2245, 647, 537), (2491, 743, 616), (2595, 784, 649),
    (2653, 806, 672), (2899, 902, 768), (3302, 1059, 925), (3303, 1060, 925), (3652, 1224, 1061), (3653, 1224, 1062)) v(w, sc1, sc2)
  LOOP
    IF hr.ato_weekly(s1, rec.w) <> rec.sc1 THEN bad := bad || format(' scale1 %s gives %s not %s;', rec.w, hr.ato_weekly(s1, rec.w), rec.sc1); END IF;
    IF hr.ato_weekly(s2, rec.w) <> rec.sc2 THEN bad := bad || format(' scale2 %s gives %s not %s;', rec.w, hr.ato_weekly(s2, rec.w), rec.sc2); END IF;
  END LOOP;
  IF bad <> '' THEN RAISE EXCEPTION '1132: differs from the ATO sample data:%', bad; END IF;
  -- Monthly: $5,000 -> weekly 1,153.99 -> 187 -> 810; $3,066.33 -> + 1 cent -> 707.62 -> 707.99 (scale 2: 66) -> 286
  IF hr.ato_monthly(s2, 5000) <> 810 THEN RAISE EXCEPTION '1132: monthly 5,000 gives %', hr.ato_monthly(s2, 5000); END IF;
  IF hr.ato_monthly(s2, 3066.33) <> 286 THEN RAISE EXCEPTION '1132: monthly 3,066.33 gives %', hr.ato_monthly(s2, 3066.33); END IF;
  IF hr.ato_monthly(s1, 5000.01) <> 1291 THEN RAISE EXCEPTION '1132: monthly scale 1 gives %', hr.ato_monthly(s1, 5000.01); END IF;
END
$check$;
