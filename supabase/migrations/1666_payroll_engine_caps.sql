-- 1666: payroll engine - structured social security caps, floors, exemptions and wage-tiered rates; data fixes
--       for BR, MY, DE, CA, FR, IT, JP; JP income tax (NTA computer-calculation method).
--
-- Engine (hr.rule_calc, generic social-security loop; hr.pack_payroll_params passes the new fields through from a
-- pack's payroll.social_security line). All fields optional; a line without them computes exactly as before:
--   min_wage                      floor on the wage when there is any pay
--   max_wage / annual_max_wage    cap for both sides (as before; max_wage on a pack line now overrides the
--                                 cap that used to be read out of the line's name text)
--   employee_max_wage /           replace max_wage for that side; JSON null = that side is not capped
--   employer_max_wage             (BR: employer 20% INSS is on all pay, employee INSS stops at the ceiling)
--   exempt_amount                 taken off the (capped) wage before the rate (CA CPP basic exemption; bands that
--                                 start above zero, e.g. CA CPP2, FR Agirc-Arrco T2, IT INPS extra 1%)
--   employee_rate_by_wage /       [{"over": n, "pct": r}]: the rate of the highest "over" the whole wage is above
--   employer_rate_by_wage         applies to the whole wage (MY EPF employer 13% up to RM5,000, 12% above)
-- Function bodies are edited in place (replace on the live text; each change must match exactly once).
-- Undo: supabase/rollback/1666_payroll_engine_caps_down.sql (reverses the text changes, puts back the exact
-- previous pack lines / tax-table params, deletes the JP tax row and the change-log rows this migration wrote).
--
-- Every figure below was read from the official page on 2026-11-28 (date accessed):
-- BR  employer INSS 20% of total monthly pay, no ceiling: Lei 8.212/1991 art. 22 I
--       https://www.planalto.gov.br/ccivil_03/leis/l8212cons.htm
--     FGTS 8% of pay, no ceiling (already in the pack): Lei 8.036/1990 art. 15
--       https://www.planalto.gov.br/ccivil_03/leis/l8036consol.htm
--     employee INSS bands and BRL 8,475.55 ceiling: unchanged (already sourced on the BR tax-table row).
-- MY  EPF employer 13% on monthly wages up to RM5,000, 12% above; employee 11% (Third Schedule Part A)
--       https://www.kwsp.gov.my/en/member/overview/contribution (KWSP; page blocks automated fetch, read via
--       search snippet) and https://www.malaysia.gov.my/en/categories/career/employee-rights-and-benefits/epf-contribution-as-employees-rights
--     Note: the Third Schedule works in RM wage bands below RM20,000; a straight percentage is within a few ringgit.
-- DE  2026 Beitragsbemessungsgrenzen: pension + unemployment EUR 8,450/month, health + care EUR 5,812.50/month
--       https://www.deutsche-rentenversicherung.de/DRV/DE/Ueber-uns-und-Presse/Presse/Meldungen/2025/250910-sv-rechengroessen-vo-2026.html
--       https://www.bundesregierung.de/breg-de/aktuelles/beitragsbemessungsgrenzen-2386514
--     unemployment ceiling = pension ceiling, rate 2.6%: SGB III s.341(2),(4) https://www.gesetze-im-internet.de/sgb_3/__341.html
--     health general rate 14.6%: SGB V s.241 https://www.gesetze-im-internet.de/sgb_5/__241.html
--     2026 average Zusatzbeitrag 2.9% (BMG notice, BAnz AT 10.11.2025 B7)
--       https://www.bundesanzeiger.de/pub/publication/oUJYVk8GYRXybnb9Y4h/content/oUJYVk8GYRXybnb9Y4h/BAnz%20AT%2010.11.2025%20B7.pdf
--       -> health 7.3% + 1.45% = 8.75% each side (each fund sets its own Zusatzbeitrag; this is the average)
--     pension 18.6% (9.3% each), unchanged 2026: https://www.deutsche-rentenversicherung.de/DRV/DE/Experten/Arbeitgeber-und-Steuerberater/summa-summarum/Lexikon/B/beitragssatz
--     care 3.6% (1.8% each; childless 4.2%; Saxony split 2.3/1.3):
--       https://www.bundesgesundheitsministerium.de/themen/pflege/online-ratgeber-pflege/die-pflegeversicherung/finanzierung
--     DE income tax (Lohnsteuer PAP) is NOT built here.
-- CA  2026 CPP: YMPE 74,600, basic exemption 3,500, 5.95% each
--       https://www.canada.ca/en/revenue-agency/services/tax/businesses/topics/payroll/payroll-deductions-contributions/canada-pension-plan-cpp/cpp-contribution-rates-maximums-exemptions.html
--     2026 CPP2: YAMPE 85,000, 4% each on earnings between YMPE and YAMPE
--       https://www.canada.ca/en/revenue-agency/services/tax/businesses/topics/payroll/calculating-deductions/making-deductions/second-additional-cpp-contribution-rates-maximums.html
--     2026 EI (outside Quebec): maximum insurable earnings 68,900, 1.63% employee, employer 1.4x (2.282%)
--       https://www.canada.ca/en/revenue-agency/services/tax/businesses/topics/payroll/payroll-deductions-contributions/employment-insurance-ei/ei-premium-rates-maximums.html
--     Monthly amounts = annual / 12 (CPP 6,216.67 cap, 291.67 exemption; CPP2 7,083.33; EI 5,741.67).
--     CA federal + provincial income tax (T4127 formula, 13 jurisdictions) is NOT built here.
-- FR  2026 employee contributions, private sector (page "Vérifié le 01 janvier 2026"):
--       https://entreprendre.service-public.gouv.fr/vosdroits/F2302?profil=tout
--     vieillesse plafonnée 6.90% to 4,005/month; déplafonnée 0.40%; CSG 9.2% + CRDS 0.5% on 98.25% of pay up to
--     4 x 4,005 (100% above); Agirc-Arrco T1 3.15% + CEG 0.86% to 4,005; T2 8.64% + CEG 1.08% + CET 0.14% from
--     4,005 to 32,040; no employee unemployment or health contribution. APEC (cadres) not included.
--     FR income tax (prélèvement à la source) is NOT built: the rate is set per person by the tax office, and the
--     neutral grid applies to net taxable pay, which the engine does not compute.
-- IT  INPS employee 9.19% (8.89% + 0.30%): INPS circolare 49/2012
--       https://servizi2.inps.it/CircolariZIP/Circolare%20numero%2049%20del%2029-03-2012.pdf (via search snippet)
--     extra 1% employee on pay above the first pension band, 2026: 56,224/yr = 4,685/month (monthly basis):
--       INPS circolare n. 6 del 30/01/2026 par. 5
--       https://www.inps.it/content/dam/inps-site/it/scorporati/circolari-e-messaggi/2026/01/Circolare_15151/Allegati/16546_Circolare-numero-6-del-30-01-2026.pdf
--     The 122,295 massimale (only for workers first insured after 1995) is not applied. IT income tax (IRPEF with
--     detrazioni and regional/municipal surcharges) is NOT built: the credits depend on income in a way the
--     bracket engine can't represent faithfully.
-- JP  welfare pension 18.3% (9.15% each), top grade 650,000 standard monthly remuneration:
--       https://www.nenkin.go.jp/service/kounen/hokenryo/ryogaku/ryogakuhyo/20200825.html
--     Income tax: NTA "月額表の甲欄を適用する給与等に対する税額の電算機計算の特例" for 令和8年 (2026)
--       https://www.nta.go.jp/publication/pamph/gensen/zeigakuhyo2026/data/denshi_01.pdf
--     A = monthly pay less social insurance. Table 1 employment deduction: 54,167 to A 158,333; A x 30% + 6,667 to
--     299,999; A x 20% + 36,667 to 549,999; A x 10% + 91,667 to 708,330; 162,500 above (= 54,167 base plus marginal
--     30/20/10% bands, exact). Table 3 basic deduction 48,334 while A <= 2,120,833 (fixed here; above that the
--     table steps down - not built). Table 2: 31,667 per dependant / for a qualifying spouse. Table 4 rates
--     (reconstruction surtax included): 5.105% to 162,500; 10.21% to 275,000; 20.42% to 579,166; 23.483% to
--     750,000; 33.693% to 1,500,000; 40.84% to 3,333,333; 45.945% above (the table's subtractions are exactly the
--     marginal-band form). Stored annual (x12). Not built: resident tax (住民税), bonus table, otsu column,
--     year-end adjustment. Health/employment insurance rates in the JP pack stay "approx." (not checked here).

do $m$
declare
  f text; d text; o text; x text; i int;
  pairs text[][];
begin
  -- [function, old text, new text]
  pairs := array[
    -- 1. rule_calc: social loop
    array['hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)',
$o$
      si_wage := wage;
      IF jsonb_typeof(si.x->'max_wage') = 'number' THEN
        si_wage := least(si_wage, (si.x->>'max_wage')::numeric);
      END IF;
      IF jsonb_typeof(si.x->'annual_max_wage') = 'number' THEN
        IF ytd IS NULL THEN
          SELECT coalesce(sum(l.gross), 0) INTO ytd FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
            WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
              AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
        END IF;
        si_wage := least(si_wage, greatest((si.x->>'annual_max_wage')::numeric - ytd, 0));
      END IF;
      rate_e := coalesce((si.x->>'employee')::numeric, 0);
      rate_r := coalesce((si.x->>'employer')::numeric, 0);
      IF rate_e > 0 OR jsonb_typeof(si.x->'employee_bands') = 'array' THEN
        amt := CASE WHEN jsonb_typeof(si.x->'employee_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employee_bands', si_wage), 2) ELSE round(si_wage * rate_e / 100, 2) END;
        v_employee := v_employee + amt;
        si_emp := si_emp || jsonb_build_object(si.x->>'label', coalesce((si_emp->>(si.x->>'label'))::numeric, 0) + amt * 12);
        items := items || hr.item('employee', coalesce(si.x->>'code', 'si_' || si.ord), si.x->>'label', amt, nullif(rate_e, 0), si_wage);
      END IF;
      IF rate_r > 0 OR jsonb_typeof(si.x->'employer_bands') = 'array' THEN
        amt := CASE WHEN jsonb_typeof(si.x->'employer_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employer_bands', si_wage), 2) ELSE round(si_wage * rate_r / 100, 2) END;
        v_employer := v_employer + amt;
        items := items || hr.item('employer', coalesce(si.x->>'code', 'si_' || si.ord) || '_employer', (si.x->>'label') || ' (employer)', amt, rate_r, si_wage);
      END IF;
$o$,
$n$
      -- 1666: optional structured fields on a social line (monthly amounts, local currency). Absent = exactly as before.
      --   min_wage: floor on the wage (when there is any pay); max_wage / annual_max_wage: cap for both sides (as before);
      --   employee_max_wage / employer_max_wage: replace max_wage for that side (JSON null = no cap for that side);
      --   exempt_amount: taken off the capped wage before the rate (e.g. CA CPP basic exemption, a band that starts higher);
      --   employee_rate_by_wage / employer_rate_by_wage: [{"over": n, "pct": r}] - the rate of the highest "over" the
      --   whole wage is above applies to the whole wage (e.g. MY EPF employer 13% to RM5,000, 12% above).
      DECLARE
        w0 numeric; w_e numeric; w_r numeric; w_left numeric;
      BEGIN
        w0 := wage;
        IF jsonb_typeof(si.x->'min_wage') = 'number' AND w0 > 0 THEN
          w0 := greatest(w0, (si.x->>'min_wage')::numeric);
        END IF;
        si_wage := w0;
        IF jsonb_typeof(si.x->'max_wage') = 'number' THEN
          si_wage := least(si_wage, (si.x->>'max_wage')::numeric);
        END IF;
        IF jsonb_typeof(si.x->'annual_max_wage') = 'number' THEN
          IF ytd IS NULL THEN
            SELECT coalesce(sum(l.gross), 0) INTO ytd FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
              WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
                AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
          END IF;
          w_left := greatest((si.x->>'annual_max_wage')::numeric - ytd, 0);
          si_wage := least(si_wage, w_left);
        END IF;
        w_e := si_wage;
        w_r := si_wage;
        IF si.x ? 'employee_max_wage' THEN
          w_e := least(CASE WHEN jsonb_typeof(si.x->'employee_max_wage') = 'number' THEN least(w0, (si.x->>'employee_max_wage')::numeric) ELSE w0 END, coalesce(w_left, w0));
        END IF;
        IF si.x ? 'employer_max_wage' THEN
          w_r := least(CASE WHEN jsonb_typeof(si.x->'employer_max_wage') = 'number' THEN least(w0, (si.x->>'employer_max_wage')::numeric) ELSE w0 END, coalesce(w_left, w0));
        END IF;
        IF jsonb_typeof(si.x->'exempt_amount') = 'number' THEN
          w_e := greatest(w_e - (si.x->>'exempt_amount')::numeric, 0);
          w_r := greatest(w_r - (si.x->>'exempt_amount')::numeric, 0);
        END IF;
        rate_e := coalesce((si.x->>'employee')::numeric, 0);
        rate_r := coalesce((si.x->>'employer')::numeric, 0);
        IF jsonb_typeof(si.x->'employee_rate_by_wage') = 'array' THEN
          rate_e := coalesce((SELECT (t->>'pct')::numeric FROM jsonb_array_elements(si.x->'employee_rate_by_wage') t
            WHERE w0 > coalesce((t->>'over')::numeric, 0) ORDER BY coalesce((t->>'over')::numeric, 0) DESC LIMIT 1), rate_e);
        END IF;
        IF jsonb_typeof(si.x->'employer_rate_by_wage') = 'array' THEN
          rate_r := coalesce((SELECT (t->>'pct')::numeric FROM jsonb_array_elements(si.x->'employer_rate_by_wage') t
            WHERE w0 > coalesce((t->>'over')::numeric, 0) ORDER BY coalesce((t->>'over')::numeric, 0) DESC LIMIT 1), rate_r);
        END IF;
        IF rate_e > 0 OR jsonb_typeof(si.x->'employee_bands') = 'array' THEN
          amt := CASE WHEN jsonb_typeof(si.x->'employee_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employee_bands', w_e), 2) ELSE round(w_e * rate_e / 100, 2) END;
          v_employee := v_employee + amt;
          si_emp := si_emp || jsonb_build_object(si.x->>'label', coalesce((si_emp->>(si.x->>'label'))::numeric, 0) + amt * 12);
          items := items || hr.item('employee', coalesce(si.x->>'code', 'si_' || si.ord), si.x->>'label', amt, nullif(rate_e, 0), w_e);
        END IF;
        IF rate_r > 0 OR jsonb_typeof(si.x->'employer_bands') = 'array' THEN
          amt := CASE WHEN jsonb_typeof(si.x->'employer_bands') = 'array' THEN round(hr.bracket_tax(si.x->'employer_bands', w_r), 2) ELSE round(w_r * rate_r / 100, 2) END;
          v_employer := v_employer + amt;
          items := items || hr.item('employer', coalesce(si.x->>'code', 'si_' || si.ord) || '_employer', (si.x->>'label') || ' (employer)', amt, rate_r, w_r);
        END IF;
      END;
$n$],
    -- 2. pack_payroll_params: pass the structured fields of a pack line through
    array['hr.pack_payroll_params(text)',
$o$      'max_wage', v_cap));
$o$,
$n$      'max_wage', v_cap)
      -- 1666: structured fields on the pack line (override the cap read from the name)
      || (SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) FROM jsonb_each(x) e
          WHERE e.key IN ('max_wage', 'min_wage', 'exempt_amount', 'employee_max_wage', 'employer_max_wage',
                          'employee_rate_by_wage', 'employer_rate_by_wage', 'employee_bands', 'employer_bands')));
$n$],
    -- 3. pack_payroll_params: no "check the cap" flag when the line states its cap
    array['hr.pack_payroll_params(text)',
$o$    ELSIF v_name ~* '(ceiling|cap|max|up to|insurable|minimum wage|min\. wage)' THEN$o$,
$n$    ELSIF NOT (x ? 'max_wage') AND v_name ~* '(ceiling|cap|max|up to|insurable|minimum wage|min\. wage)' THEN$n$]
  ];
  FOR i IN 1 .. array_length(pairs, 1) LOOP
    f := pairs[i][1]; o := replace(pairs[i][2], E'\r', ''); x := replace(pairs[i][3], E'\r', '');  -- CRLF checkouts
    d := pg_get_functiondef(f::regprocedure);
    IF (length(d) - length(replace(d, o, ''))) / length(o) <> 1 THEN
      RAISE EXCEPTION '1666: change % does not match % exactly once', i, f;
    END IF;
    EXECUTE replace(d, o, x);
  END LOOP;
end $m$;

-- ---------- data ----------
do $d$
declare
  r record;
begin
  PERFORM set_config('getly.pack_change_source', 'Migration 1666 payroll caps', true);
  -- [country, exact previous payroll.social_security, new]; refuses if a pack line was changed since
  FOR r IN SELECT * FROM (VALUES
  ('DE', $j$[{"name": "Pension insurance (Rentenversicherung)", "employee_pct": 9.3, "employer_pct": 9.3}, {"name": "Health insurance (Krankenversicherung, avg. Zusatzbeitrag incl.)", "employee_pct": 8.55, "employer_pct": 8.55}, {"name": "Long-term care (Pflegeversicherung)", "employee_pct": 1.8, "employer_pct": 1.8}, {"name": "Unemployment insurance (Arbeitslosenversicherung)", "employee_pct": 1.3, "employer_pct": 1.3}]$j$::jsonb,
   $j$[{"name": "Pension insurance (Rentenversicherung)", "employee_pct": 9.3, "employer_pct": 9.3, "max_wage": 8450},
     {"name": "Health insurance (Krankenversicherung, 7.3% + half of the 2026 average Zusatzbeitrag 2.9%)", "employee_pct": 8.75, "employer_pct": 8.75, "max_wage": 5812.50},
     {"name": "Long-term care (Pflegeversicherung, parents' rate; childless +0.6% employee not applied)", "employee_pct": 1.8, "employer_pct": 1.8, "max_wage": 5812.50},
     {"name": "Unemployment insurance (Arbeitslosenversicherung)", "employee_pct": 1.3, "employer_pct": 1.3, "max_wage": 8450}]$j$::jsonb),
  ('CA', $j$[{"name": "Canada Pension Plan (CPP)", "employee_pct": 5.95, "employer_pct": 5.95}, {"name": "Employment Insurance (EI, outside Quebec)", "employee_pct": 1.63, "employer_pct": 2.282}]$j$::jsonb,
   $j$[{"name": "Canada Pension Plan (CPP)", "employee_pct": 5.95, "employer_pct": 5.95, "max_wage": 6216.67, "exempt_amount": 291.67},
     {"name": "CPP2 (second additional CPP)", "employee_pct": 4, "employer_pct": 4, "max_wage": 7083.33, "exempt_amount": 6216.67},
     {"name": "Employment Insurance (EI, outside Quebec)", "employee_pct": 1.63, "employer_pct": 2.282, "max_wage": 5741.67}]$j$::jsonb),
  ('FR', $j$[{"name": "Employer social contributions combined (OECD 2025, earnings up to 47,100 EUR)", "employee_pct": null, "employer_pct": 36.03}]$j$::jsonb,
   $j$[{"name": "Employer social contributions combined (OECD 2025, earnings up to 47,100 EUR)", "employee_pct": 0, "employer_pct": 36.03},
     {"name": "Old-age insurance, first band (vieillesse plafonnée)", "employee_pct": 6.9, "employer_pct": 0, "max_wage": 4005},
     {"name": "Old-age insurance, all pay (vieillesse déplafonnée)", "employee_pct": 0.4, "employer_pct": 0},
     {"name": "CSG and CRDS (9.7% on 98.25% of pay, to 4 x 4,005 a month)", "employee_pct": 9.53025, "employer_pct": 0, "max_wage": 16020},
     {"name": "CSG and CRDS (9.7% on pay above 4 x 4,005 a month)", "employee_pct": 9.7, "employer_pct": 0, "exempt_amount": 16020},
     {"name": "Supplementary pension T1 (Agirc-Arrco 3.15% + CEG 0.86%)", "employee_pct": 4.01, "employer_pct": 0, "max_wage": 4005},
     {"name": "Supplementary pension T2 (Agirc-Arrco 8.64% + CEG 1.08% + CET 0.14%)", "employee_pct": 9.86, "employer_pct": 0, "max_wage": 32040, "exempt_amount": 4005}]$j$::jsonb),
  ('IT', $j$[{"name": "INPS (pension and social contributions)", "employee_pct": null, "employer_pct": 31.58}]$j$::jsonb,
   $j$[{"name": "INPS (pension and social contributions)", "employee_pct": 9.19, "employer_pct": 31.58},
     {"name": "INPS extra 1% (pay above the first pension band, 4,685 a month in 2026)", "employee_pct": 1, "employer_pct": 0, "exempt_amount": 4685}]$j$::jsonb),
  ('JP', $j$[{"name": "Health insurance (kenko hoken, approx.)", "employee_pct": 5, "employer_pct": 5}, {"name": "Welfare pension (kosei nenkin)", "employee_pct": 9.15, "employer_pct": 9.15}, {"name": "Employment insurance (approx.)", "employee_pct": 0.55, "employer_pct": 0.95}, {"name": "Workers' accident compensation (employer only)", "employee_pct": 0, "employer_pct": 0.3}]$j$::jsonb,
   $j$[{"name": "Health insurance (kenko hoken, approx.)", "employee_pct": 5, "employer_pct": 5},
     {"name": "Welfare pension (kosei nenkin)", "employee_pct": 9.15, "employer_pct": 9.15, "max_wage": 650000},
     {"name": "Employment insurance (approx.)", "employee_pct": 0.55, "employer_pct": 0.95},
     {"name": "Workers' accident compensation (employer only)", "employee_pct": 0, "employer_pct": 0.3}]$j$::jsonb)
  ) v(country, old_ss, new_ss) LOOP
    UPDATE accounting.country_packs SET pack = jsonb_set(pack, '{payroll,social_security}', r.new_ss), updated_at = now()
      WHERE country = r.country AND pack #> '{payroll,social_security}' = r.old_ss;
    IF NOT FOUND THEN RAISE EXCEPTION '1666: % pack social security lines are not the expected ones', r.country; END IF;
  END LOOP;

  -- BR: employer INSS 20% on all pay (the BRL 8,475.55 ceiling stays for the employee bands only)
  UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{social_caps,INSS,employer_max_wage}', 'null'::jsonb), updated_at = now()
    WHERE country = 'BR' AND jsonb_typeof(params #> '{social_caps,INSS}') = 'object' AND NOT (params #> '{social_caps,INSS}' ? 'employer_max_wage');
  IF NOT FOUND THEN RAISE EXCEPTION '1666: BR tax table INSS cap not as expected'; END IF;

  -- MY: EPF employer 13% on wages up to RM5,000, 12% above
  UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{social_caps,EPF}',
      '{"note": "EPF (KWSP): employee 11%; employer 13% on monthly wages up to RM5,000 and 12% above (Third Schedule Part A, members under 60).", "employer_rate_by_wage": [{"over": 0, "pct": 13}, {"over": 5000, "pct": 12}]}'::jsonb), updated_at = now()
    WHERE country = 'MY' AND jsonb_typeof(params->'social_caps') = 'object' AND NOT (params->'social_caps' ? 'EPF');
  IF NOT FOUND THEN RAISE EXCEPTION '1666: MY tax table social caps not as expected'; END IF;

  -- JP: income tax, NTA computer-calculation method for 2026 (see the header)
  INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on)
  VALUES ('JP', 'Calendar year 2026 (令和8年分)', $j${
      "tax_year": "Calendar year 2026 (令和8年分), monthly withholding, kō column (甲欄), computer-calculation method",
      "basis": "NTA computer-calculation method for the monthly kō column: pay less social insurance (A), less the employment income deduction (54,167 a month to A 158,333, then 30% / 20% / 10% bands to a top of 162,500), less the basic deduction 48,334 a month, taxed at 5.105% to 45.945% (reconstruction surtax included). Stored per year (x12). The basic deduction steps down when A is above 2,120,833 a month - not built. Resident tax, bonuses, the otsu column and year-end adjustment are not built.",
      "allowance": 580008,
      "deduct_social": true,
      "income_reductions": [{"base": 650004, "bands": [{"from": 0, "rate": 0}, {"from": 1899996, "rate": 30}, {"from": 3600000, "rate": 20}, {"from": 6600000, "rate": 10}, {"from": 8499960, "rate": 0}]}],
      "brackets": [{"from": 0, "rate": 5.105}, {"from": 1950000, "rate": 10.21}, {"from": 3300000, "rate": 20.42}, {"from": 6949992, "rate": 23.483}, {"from": 9000000, "rate": 33.693}, {"from": 18000000, "rate": 40.84}, {"from": 39999996, "rate": 45.945}],
      "options": [
        {"key": "dependants", "type": "count", "label": "Dependants claimed for withholding (31,667 a month each)", "deduction_each": 380004},
        {"key": "spouse", "type": "bool", "label": "Qualifying spouse for withholding (31,667 a month)", "patch": {"allowance": 960012}}]
    }$j$::jsonb,
    ARRAY['https://www.nta.go.jp/publication/pamph/gensen/zeigakuhyo2026/data/denshi_01.pdf',
          'https://www.nta.go.jp/publication/pamph/gensen/zeigakuhyo2026/01.htm'],
    date '2026-11-28')
  ON CONFLICT (country) DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION '1666: JP already has a tax table row'; END IF;
end $d$;

notify pgrst, 'reload schema';
