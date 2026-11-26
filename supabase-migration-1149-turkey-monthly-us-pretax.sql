-- 1149: Turkey's minimum-wage exemption month by month, and US pre-tax deductions.
-- Turkey (GVK art. 23/18, 2026; KPMG 2026 minimum wage note): income tax on wages is cumulative over the calendar year,
--   and each month the tax on that month's slice of the minimum wage is exempt. The minimum wage tax base is
--   28,075.50 a month (33,030 gross less 15% SGK and unemployment), so the exemption is 4,211.33 January to June,
--   4,537.75 in July (the cumulative base crosses 190,000) and 5,615.10 August to December. It depends on the calendar
--   month, not on when someone joined, and it can't make a month's tax negative.
--   Payslips: tax = bracket tax on (year-to-date base + this month's base) less bracket tax on the year-to-date base,
--   less the month's exemption. The year-to-date base comes from approved runs and pay from a previous payroll;
--   without history the earlier months of the year (or since joining) are taken at this month's pay.
-- United States: each person can have a 401(k) contribution (% of pay) and a section 125 health plan premium (a month).
--   Both come off pay before federal and state income tax; the health premium also comes off Social Security,
--   Medicare and FUTA wages (401(k) does not). They show as deductions on the payslip, and on the W-2 box 1 and 16
--   wages drop by both, with box 12 code D (401(k)) and DD (health cover, employee share).

UPDATE hr.income_tax_tables SET params = params || '{"mw_exemption_base":28075.50}'::jsonb, updated_at = now() WHERE country = 'TR';
UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb((params->>'basis') ||
  ' Withheld cumulatively over the calendar year; each month the tax on that month''s slice of the minimum wage (base TRY 28,075.50) is exempt: 4,211.33 January to June, 4,537.75 July, 5,615.10 August to December.')),
  updated_at = now() WHERE country = 'TR' AND position('slice of the minimum wage' IN coalesce(params->>'basis', '')) = 0;
UPDATE hr.rule_packs SET params = jsonb_set(params, '{income_tax}', (params->'income_tax') || '{"mw_exemption_base":28075.50}'::jsonb)
  WHERE country = 'TR' AND jsonb_typeof(params->'income_tax') = 'object';

DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('mw_exemption_base' IN d) = 0 THEN
    n2 := replace(d, $q$  si_emp JSONB := '{}'::jsonb;
BEGIN$q$, $q$  si_emp JSONB := '{}'::jsonb;
  us_401k NUMERIC := 0;
  us_health NUMERIC := 0;
BEGIN$q$);
    -- Turkey, before the TER block
    n2 := replace(n2, $q$      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ter') = 'object' THEN$q$,
      $q$      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'mw_exemption_base') = 'number' THEN
        DECLARE
          tp jsonb := hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options);
          t_y record; t_prev numeric; t_now numeric; t_m int := extract(month FROM p_start)::int; t_mw numeric; t_ex numeric; t_month numeric; t_missing int;
        BEGIN
          t_mw := (tp->>'mw_exemption_base')::numeric;
          SELECT * INTO t_y FROM hr.payroll_ytd(p_employee, date_trunc('year', p_start)::date, p_start);
          IF t_y.periods > 0 THEN
            t_prev := greatest(t_y.gross - t_y.social, 0);
          ELSE
            t_missing := greatest(t_m - CASE WHEN person.start_date >= date_trunc('year', p_start)::date THEN extract(month FROM person.start_date)::int ELSE 1 END, 0);
            t_prev := greatest(gross - v_employee, 0) * t_missing;
          END IF;
          t_now := greatest(gross - v_employee, 0);
          t_ex := round(hr.bracket_tax(tp->'brackets', t_mw * t_m) - hr.bracket_tax(tp->'brackets', t_mw * (t_m - 1)), 2);
          t_month := greatest(round(hr.bracket_tax(tp->'brackets', t_prev + t_now) - hr.bracket_tax(tp->'brackets', t_prev) - t_ex, 2), 0);
          gt := jsonb_build_object('tax', t_month * 12, 'surcharge', 0, 'cess', 0, 'taxable', t_now * 12);
        END;
      END IF;
      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ter') = 'object' THEN$q$);
    -- United States pre-tax deductions
    n2 := replace(n2, $q$    status := prof.filing_status;
    annual := gross * 12;$q$, $q$    status := prof.filing_status;
    us_401k := round(gross * least(greatest(coalesce((prof.tax_options->>'pretax_401k_pct')::numeric, 0), 0), 100) / 100, 2);
    us_health := least(greatest(coalesce((prof.tax_options->>'pretax_health')::numeric, 0), 0), gross - us_401k);
    IF us_401k > 0 THEN
      v_other := v_other + us_401k;
      items := items || hr.item('other', 'pretax_401k', '401(k) (before tax)', us_401k);
    END IF;
    IF us_health > 0 THEN
      v_other := v_other + us_health;
      items := items || hr.item('other', 'pretax_health', 'Health plan (before tax, section 125)', us_health);
    END IF;
    annual := (gross - us_401k - us_health) * 12;$q$);
    n2 := replace(n2, $q$      amt := round(gross * rate_e / 100, 2); v_tax := v_tax + amt;
      items := items || hr.item('tax', 'state', coalesce(k #>> '{state,name}', 'State income tax'), amt, rate_e, gross);$q$,
      $q$      amt := round((gross - us_401k - us_health) * rate_e / 100, 2); v_tax := v_tax + amt;
      items := items || hr.item('tax', 'state', coalesce(k #>> '{state,name}', 'State income tax'), amt, rate_e, gross - us_401k - us_health);$q$);
    n2 := replace(n2, $q$        AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
    wage := greatest(least(gross, (k #>> '{social_security,wage_base}')::numeric - ytd), 0);$q$,
      $q$        AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
    -- Social Security, Medicare and FUTA wages leave out section 125 health premiums
    ytd := ytd - coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i JOIN hr.pay_runs r ON r.id = i.run_id
      WHERE i.employee_id = p_employee AND i.code = 'pretax_health' AND r.status IN ('approved', 'paid') AND r.period_start < p_start
        AND date_trunc('year', r.period_start) = date_trunc('year', p_start)), 0);
    wage := greatest(least(gross - us_health, (k #>> '{social_security,wage_base}')::numeric - ytd), 0);$q$);
    n2 := replace(n2, $q$    amt := round(gross * (k #>> '{medicare,rate}')::numeric / 100, 2);$q$, $q$    amt := round((gross - us_health) * (k #>> '{medicare,rate}')::numeric / 100, 2);$q$);
    n2 := replace(n2, $q$'medicare', 'Medicare', amt, (k #>> '{medicare,rate}')::numeric, gross);$q$, $q$'medicare', 'Medicare', amt, (k #>> '{medicare,rate}')::numeric, gross - us_health);$q$);
    n2 := replace(n2, $q$'medicare_employer', 'Medicare (employer)', amt, (k #>> '{medicare,rate}')::numeric, gross);$q$, $q$'medicare_employer', 'Medicare (employer)', amt, (k #>> '{medicare,rate}')::numeric, gross - us_health);$q$);
    n2 := replace(n2, $q$wage := greatest(ytd + gross - (k #>> '{medicare,additional_over}')$q$, $q$wage := greatest(ytd + gross - us_health - (k #>> '{medicare,additional_over}')$q$);
    n2 := replace(n2, $q$wage := greatest(least(gross, (k #>> '{futa,wage_base}')$q$, $q$wage := greatest(least(gross - us_health, (k #>> '{futa,wage_base}')$q$);
    -- the regular deduction adds to (no longer replaces) other deductions
    n2 := replace(n2, $q$    v_other := prof.regular_deduction;$q$, $q$    v_other := v_other + prof.regular_deduction;$q$);
    IF position('t_mw * t_m' IN n2) = 0 OR position('us_401k := round' IN n2) = 0 OR position('gross - us_health, (k #>> ''{social_security' IN n2) = 0
       OR position('(gross - us_health) * (k #>> ''{medicare,rate}''' IN n2) = 0 OR position('v_other := v_other + prof.regular_deduction' IN n2) = 0
       OR position('rate_e, gross - us_401k - us_health' IN n2) = 0 OR position('ytd + gross - us_health' IN n2) = 0 THEN
      RAISE EXCEPTION '1149: rule_calc patch did not apply fully';
    END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- W-2: box 1 and 16 wages after pre-tax deductions; box 12 D and DD
DO $do$
DECLARE d text := pg_get_functiondef('hr.year_end_core(uuid,uuid,date,boolean)'::regprocedure); n2 text;
BEGIN
  IF position('box12_d' IN d) = 0 THEN
    n2 := replace(d, $q$      'box1', (cur->>'gross')::numeric,$q$,
      $q$      'box1', (cur->>'gross')::numeric - coalesce(sum(i.amount) FILTER (WHERE i.code IN ('pretax_401k', 'pretax_health')), 0),
      'box12_d', coalesce(sum(i.amount) FILTER (WHERE i.code = 'pretax_401k'), 0),
      'box12_dd', coalesce(sum(i.amount) FILTER (WHERE i.code = 'pretax_health'), 0),$q$);
    n2 := replace(n2, $q$      'box16', (cur->>'gross')::numeric,$q$,
      $q$      'box16', (cur->>'gross')::numeric - coalesce(sum(i.amount) FILTER (WHERE i.code IN ('pretax_401k', 'pretax_health')), 0),$q$);
    IF position('box12_dd' IN n2) = 0 OR position('''box16'', (cur->>''gross'')::numeric - ' IN n2) = 0 THEN RAISE EXCEPTION '1149: year_end_core patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.year_end_form(text)'::regprocedure); n2 text;
BEGIN
  n2 := replace(d, 'Box 1 equals gross pay here: take off pre-tax deductions (401(k), section 125) if you have them.',
    'Box 1 and 16 leave out 401(k) and section 125 health premiums entered in the payroll details of each person; box 12 shows them as D and DD. DD should also include the employer share of health cover, which is not recorded here.');
  IF n2 <> d THEN EXECUTE n2; END IF;
END
$do$;

-- Payroll tests gain the cases (they run in the deploy gate)
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); v_pack uuid; v_emp uuid; r jsonb; ok boolean := false; it jsonb;
BEGIN
  BEGIN
    -- Turkey: 60,000 a month, SGK 15% = 9,000, base 51,000
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'TR', 'zz tr monthly', 'TRY', hr.rule_params_for('TR')) RETURNING id INTO v_pack;
    IF jsonb_typeof(hr.rule_params_for('TR')->'income_tax'->'mw_exemption_base') <> 'number' THEN RAISE EXCEPTION '1149: new TR packs miss the exemption base'; END IF;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1999999936, 'Ay', 'Se', '2025-06-01') RETURNING id INTO v_emp;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly) VALUES (v_emp, t, v_pack, 60000);
    r := hr.rule_calc(t, v_emp, '2026-01-01', '2026-01-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'employee_contributions')::numeric <> 9000 THEN RAISE EXCEPTION '1149: TR SGK gives %', r->>'employee_contributions'; END IF;
    -- January: 51,000 x 15% = 7,650 less 4,211.33
    IF (r->>'income_tax')::numeric <> 3438.67 THEN RAISE EXCEPTION '1149: TR January gives %', r->>'income_tax'; END IF;
    -- August with no history (taken as 7 earlier months at 51,000): 10,760 less 5,615.10
    r := hr.rule_calc(t, v_emp, '2026-08-01', '2026-08-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric <> 5144.90 THEN RAISE EXCEPTION '1149: TR August gives %', r->>'income_tax'; END IF;
    -- joined 1 August 2026: 7,650 less 5,615.10
    UPDATE hr.employees SET start_date = '2026-08-01' WHERE id = v_emp;
    r := hr.rule_calc(t, v_emp, '2026-08-01', '2026-08-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric <> 2034.90 THEN RAISE EXCEPTION '1149: TR August joiner gives %', r->>'income_tax'; END IF;
    -- minimum wage: no tax in any month
    UPDATE hr.payroll_profiles SET basic_monthly = 33030 WHERE employee_id = v_emp;
    UPDATE hr.employees SET start_date = '2025-06-01' WHERE id = v_emp;
    r := hr.rule_calc(t, v_emp, '2026-07-01', '2026-07-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric > 0.01 THEN RAISE EXCEPTION '1149: TR minimum wage July gives %', r->>'income_tax'; END IF;

    -- US: 10,000 a month, single, 401(k) 5% (500), health 300
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'US', 'zz us pretax', 'USD', hr.rule_params_for('US')) RETURNING id INTO v_pack;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1999999937, 'Pre', 'Tax', '2025-01-01') RETURNING id INTO v_emp;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly, filing_status) VALUES (v_emp, t, v_pack, 10000, 'single');
    r := hr.rule_calc(t, v_emp, '2026-03-01', '2026-03-31', 'salary', NULL, NULL, 0, 0);
    UPDATE hr.payroll_profiles SET tax_options = '{"pretax_401k_pct":5,"pretax_health":300}' WHERE employee_id = v_emp;
    it := hr.rule_calc(t, v_emp, '2026-03-01', '2026-03-31', 'salary', NULL, NULL, 0, 0);
    IF (it->>'other_deductions')::numeric <> 800 THEN RAISE EXCEPTION '1149: US pre-tax deductions %', it->>'other_deductions'; END IF;
    -- federal falls (on 9,200 a month, not 10,000); Social Security on 9,700 (401(k) stays in FICA wages)
    IF (SELECT (x->>'amount')::numeric FROM jsonb_array_elements(it->'items') x WHERE x->>'code' = 'federal')
       >= (SELECT (x->>'amount')::numeric FROM jsonb_array_elements(r->'items') x WHERE x->>'code' = 'federal') THEN
      RAISE EXCEPTION '1149: US federal tax did not fall'; END IF;
    IF (SELECT (x->>'base')::numeric FROM jsonb_array_elements(it->'items') x WHERE x->>'code' = 'social_security') <> 9700
       OR (SELECT (x->>'base')::numeric FROM jsonb_array_elements(it->'items') x WHERE x->>'code' = 'medicare') <> 9700 THEN
      RAISE EXCEPTION '1149: US FICA wages %', it->'items'; END IF;
    IF (SELECT (x->>'amount')::numeric FROM jsonb_array_elements(it->'items') x WHERE x->>'code' = 'federal')
       <> round(hr.bracket_tax(hr.rule_params_for('US') #> '{federal,single,brackets}', greatest(9200 * 12 - (hr.rule_params_for('US') #>> '{federal,single,standard_deduction}')::numeric, 0)) / 12, 2) THEN
      RAISE EXCEPTION '1149: US federal not on 9,200 a month'; END IF;
    ok := true;
    RAISE EXCEPTION 'p1149_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'p1149_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1149: checks did not finish'; END IF;
END
$check$;
