-- Undo 1666_payroll_engine_caps: puts back the exact earlier bodies of hr.rule_calc and hr.pack_payroll_params
-- (each text change reversed on the live text), the exact earlier payroll.social_security lines of the DE, CA,
-- FR, IT and JP packs, the BR and MY tax-table params, deletes the JP tax-table row and the pack change-log rows
-- written by 1666 and by this undo. Refuses if any of that data was changed after 1666.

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
  FOR i IN REVERSE array_length(pairs, 1) .. 1 LOOP
    f := pairs[i][1]; o := replace(pairs[i][3], E'\r', ''); x := replace(pairs[i][2], E'\r', '');  -- new -> old; CRLF checkouts
    d := pg_get_functiondef(f::regprocedure);
    IF (length(d) - length(replace(d, o, ''))) / length(o) <> 1 THEN
      RAISE EXCEPTION '1666 undo: change % does not match % exactly once', i, f;
    END IF;
    EXECUTE replace(d, o, x);
  END LOOP;
end $m$;

do $d$
declare
  r record;
begin
  PERFORM set_config('getly.pack_change_source', 'Undo 1666 payroll caps', true);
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
    UPDATE accounting.country_packs SET pack = jsonb_set(pack, '{payroll,social_security}', r.old_ss), updated_at = now()
      WHERE country = r.country AND pack #> '{payroll,social_security}' = r.new_ss;
    IF NOT FOUND THEN RAISE EXCEPTION '1666 undo: % pack social security lines changed after 1666', r.country; END IF;
  END LOOP;
  UPDATE hr.income_tax_tables SET params = params #- '{social_caps,INSS,employer_max_wage}', updated_at = now()
    WHERE country = 'BR' AND params #> '{social_caps,INSS,employer_max_wage}' = 'null'::jsonb;
  IF NOT FOUND THEN RAISE EXCEPTION '1666 undo: BR INSS employer cap not as 1666 left it'; END IF;
  UPDATE hr.income_tax_tables SET params = params #- '{social_caps,EPF}', updated_at = now()
    WHERE country = 'MY' AND params #> '{social_caps,EPF,employer_rate_by_wage}' IS NOT NULL;
  IF NOT FOUND THEN RAISE EXCEPTION '1666 undo: MY EPF tiers not as 1666 left them'; END IF;
  DELETE FROM hr.income_tax_tables WHERE country = 'JP' AND tax_year = 'Calendar year 2026 (令和8年分)';
  IF to_regclass('core.country_pack_changes') IS NOT NULL THEN  -- pack change log (only where that migration is applied)
    EXECUTE $x$DELETE FROM core.country_pack_changes WHERE pack_table = 'accounting' AND code IN ('DE', 'CA', 'FR', 'IT', 'JP')
      AND source IN ('Migration 1666 payroll caps', 'Undo 1666 payroll caps')$x$;
  END IF;
end $d$;

delete from supabase_migrations.schema_migrations where name = '1666_payroll_engine_caps';
notify pgrst, 'reload schema';
