-- 1139: Withholding that follows the year, as the UK, China, Malaysia and Thailand require.
--   UK  cumulative PAYE (HMRC): tax for tax month n = tax on all pay since 6 April, with n twelfths of the code's free
--       pay (Table A: 1257L -> 1,048.25 x n) and band limits x n / 12 rounded up, less tax already paid; it can be a
--       refund. Codes ending W1, M1 or X stay non-cumulative. K codes: never more than half the pay in the period.
--   CN  cumulative withholding (SAT 2018 No. 61): tax this month = annual rates on (pay so far this year - 5,000 x
--       months - social insurance and housing fund so far - special deductions for the months) less tax already
--       withheld. Widely published example (30,000 a month, 4,500 social, 2,000 special): 555, 625, 1,850.
--   MY, TH  recompute from pay so far: (tax on pay so far + this month x the months left) less tax so far, spread
--       over the months left (LHDN MTD formula; Revenue Department Order Por. 96/2543 December true-up).
--       Malaysia rounds the monthly amount up to the next 5 sen. With steady pay this equals a twelfth of the year.
--   Pay so far comes from approved and paid runs this tax year. When there are none (a company new to Get-ly, or a
--   new payroll profile) but the person worked here earlier in the year, the earlier months are taken as paid at the
--   current amount, so the first Get-ly payslip is not distorted. A real new starter (start date this month) starts
--   from zero.

CREATE OR REPLACE FUNCTION hr.payroll_ytd(p_employee uuid, p_from date, p_before date)
RETURNS TABLE(gross numeric, tax numeric, social numeric, periods int)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce(sum(l.gross), 0), coalesce(sum(l.income_tax), 0), coalesce(sum(l.employee_contributions), 0), count(*)::int
  FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
  WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid')
    AND r.period_start >= p_from AND r.period_start < p_before $$;

-- UK cumulative tax to date for tax month n (cumulative pay given)
CREATE OR REPLACE FUNCTION hr.uk_tax_cumulative(p_code text, p_cum_pay numeric, p_params jsonb, p_month int)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  code text := upper(regexp_replace(coalesce(nullif(p_code, ''), p_params->>'default_tax_code', '1257L'), '\s', '', 'g'));
  bands jsonb := p_params #> '{income_tax,bands}'; band jsonb;
  allowance numeric; free numeric; taxable numeric; remaining numeric; lower_limit numeric := 0; upper_limit numeric; part numeric; v_tax numeric := 0;
BEGIN
  code := regexp_replace(code, '^[SC]', '');
  IF code = 'NT' THEN RETURN 0; END IF;
  IF code IN ('BR', 'D0', 'D1') THEN
    RETURN trunc(floor(greatest(p_cum_pay, 0)) * (bands -> CASE code WHEN 'BR' THEN 0 WHEN 'D0' THEN 1 ELSE 2 END ->> 'rate')::numeric / 100, 2);
  END IF;
  allowance := CASE WHEN code = '0T' THEN 0
    WHEN code ~ '^[0-9]{1,5}[LMNT]$' THEN (substring(code FROM '^[0-9]+'))::numeric * 10 + 9
    WHEN code ~ '^K[0-9]{1,5}$' THEN -((substr(code, 2))::numeric * 10 + 9)
    ELSE 12579 END;
  free := round(allowance / 12, 2) * p_month;
  taxable := greatest(floor(p_cum_pay - free), 0);
  remaining := taxable;
  FOR band IN SELECT * FROM jsonb_array_elements(bands) LOOP
    EXIT WHEN remaining <= 0;
    upper_limit := CASE WHEN jsonb_typeof(band->'upto') = 'number' THEN ceil((band->>'upto')::numeric * p_month / 12) END;
    part := CASE WHEN upper_limit IS NULL THEN remaining ELSE least(remaining, greatest(upper_limit - lower_limit, 0)) END;
    v_tax := v_tax + part * (band->>'rate')::numeric / 100;
    remaining := remaining - part;
    lower_limit := coalesce(upper_limit, lower_limit);
  END LOOP;
  RETURN trunc(v_tax, 2);
END $$;

-- China cumulative tax to date for m months (cumulative pay and social given; params after the employee's options)
CREATE OR REPLACE FUNCTION hr.cn_cumulative_tax(p jsonb, p_months int, p_cum_gross numeric, p_cum_social numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_months <= 0 THEN 0 ELSE
    (hr.generic_income_tax((p - 'social_caps') || jsonb_build_object(
        'allowance', coalesce((p->>'allowance')::numeric, 0) * p_months / 12,
        'extra_deduction', coalesce((p->>'extra_deduction')::numeric, 0) * p_months / 12,
        'deduct_social', true, '_social', jsonb_build_object('all', p_cum_social)), p_cum_gross)->>'tax')::numeric END $$;

-- Tax month (1-12) of a date in the UK tax year starting 6 April
CREATE OR REPLACE FUNCTION hr.uk_tax_month(p_day date)
RETURNS int LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (((extract(month FROM p_day)::int - 4 + 12) % 12) + CASE WHEN extract(day FROM p_day) >= 6 THEN 1 ELSE 0 END + 11) % 12 + 1 $$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('uk_tax_cumulative' IN d) = 0 THEN
    -- UK
    n2 := replace(d, $q$    SELECT * INTO uk FROM hr.uk_tax(prof.tax_code, gross, k, 12);
    v_tax := uk.tax;$q$, $q$    SELECT * INTO uk FROM hr.uk_tax(prof.tax_code, gross, k, 12);
    v_tax := uk.tax;
    IF upper(coalesce(prof.tax_code, '')) !~ '(W1|M1|X)$' THEN
      DECLARE
        u_n int := hr.uk_tax_month(p_end);
        u_start date := make_date(extract(year FROM p_end)::int - CASE WHEN p_end < make_date(extract(year FROM p_end)::int, 4, 6) THEN 1 ELSE 0 END, 4, 6);
        u_y record; u_prev_pay numeric; u_prev_tax numeric; u_missing int;
      BEGIN
        SELECT * INTO u_y FROM hr.payroll_ytd(p_employee, u_start, p_start);
        IF u_y.periods > 0 THEN
          u_prev_pay := u_y.gross; u_prev_tax := u_y.tax;
        ELSE
          u_missing := greatest(u_n - CASE WHEN person.start_date >= u_start THEN hr.uk_tax_month(person.start_date) ELSE 1 END, 0);
          u_prev_pay := gross * u_missing;
          u_prev_tax := CASE WHEN u_missing > 0 THEN hr.uk_tax_cumulative(prof.tax_code, u_prev_pay, k, u_n - 1) ELSE 0 END;
        END IF;
        v_tax := hr.uk_tax_cumulative(prof.tax_code, u_prev_pay + gross, k, u_n) - u_prev_tax;
        IF upper(coalesce(prof.tax_code, '')) ~ 'K[0-9]' THEN v_tax := least(v_tax, round(gross / 2, 2)); END IF;
        uk.tax := v_tax;
      END;
    END IF;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1139: rule_calc UK patch did not apply'; END IF;
    d := n2;
    -- China and the recompute countries, inside the generic branch (before the TER and ATO blocks)
    n2 := replace(d, $q$      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ter') = 'object' THEN$q$,
      $q$      IF hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->>'withholding' IN ('cumulative', 'projected') THEN
        DECLARE
          w_p jsonb := hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options);
          w_y record; w_missing int; w_prev_gross numeric; w_prev_social numeric; w_prev_tax numeric; w_m int; w_left int; w_annual numeric; w_month numeric;
        BEGIN
          SELECT * INTO w_y FROM hr.payroll_ytd(p_employee, date_trunc('year', p_start)::date, p_start);
          IF w_y.periods > 0 THEN
            w_missing := w_y.periods; w_prev_gross := w_y.gross; w_prev_social := w_y.social; w_prev_tax := w_y.tax;
          ELSE
            w_missing := greatest(extract(month FROM p_start)::int - CASE WHEN person.start_date >= date_trunc('year', p_start)::date
                           THEN extract(month FROM person.start_date)::int ELSE 1 END, 0);
            w_prev_gross := gross * w_missing; w_prev_social := v_employee * w_missing; w_prev_tax := NULL;
          END IF;
          IF w_p->>'withholding' = 'cumulative' THEN
            w_m := w_missing + 1;
            IF w_prev_tax IS NULL THEN w_prev_tax := hr.cn_cumulative_tax(w_p, w_missing, w_prev_gross, w_prev_social); END IF;
            w_month := round(hr.cn_cumulative_tax(w_p, w_m, w_prev_gross + gross, w_prev_social + v_employee) - w_prev_tax, 2);
            gt := jsonb_build_object('tax', w_month * 12, 'surcharge', 0, 'cess', 0, 'taxable', gross * 12);
          ELSIF w_y.periods > 0 THEN
            w_left := 12 - extract(month FROM p_start)::int;
            w_annual := (hr.generic_income_tax(w_p || jsonb_build_object('_social', si_emp), w_prev_gross + gross * (w_left + 1))->>'tax')::numeric;
            w_month := (w_annual - w_prev_tax) / (w_left + 1);
            w_month := CASE WHEN jsonb_typeof(w_p->'round_up_to') = 'number'
              THEN ceil(w_month / (w_p->>'round_up_to')::numeric) * (w_p->>'round_up_to')::numeric ELSE round(w_month, 2) END;
            gt := jsonb_build_object('tax', w_month * 12, 'surcharge', 0, 'cess', 0, 'taxable', gross * 12);
          END IF;
        END;
      END IF;
      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ter') = 'object' THEN$q$);
    IF n2 = d THEN RAISE EXCEPTION '1139: rule_calc generic patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

UPDATE hr.income_tax_tables SET params = params || '{"withholding":"cumulative"}'::jsonb, updated_at = now() WHERE country = 'CN';
UPDATE hr.income_tax_tables SET params = params || '{"withholding":"projected","round_up_to":0.05}'::jsonb, updated_at = now() WHERE country = 'MY';
UPDATE hr.income_tax_tables SET params = params || '{"withholding":"projected"}'::jsonb, updated_at = now() WHERE country = 'TH';
UPDATE hr.income_tax_next SET params = params || '{"withholding":"cumulative"}'::jsonb WHERE country = 'CN';
UPDATE hr.income_tax_next SET params = params || '{"withholding":"projected"}'::jsonb WHERE country = 'TH';

-- Payslip checks: China's November payslip is now the cumulative amount (employee working since January, no
-- history: months 1-10 taken at the same pay). 16,666.67: 11 x 9,083.35 = 99,916.85 -> 7,471.69; 10 months
-- 90,833.50 -> 6,563.35; November 908.34. With one child (2,000 a month): 708.34.
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.payroll_tests()'::regprocedure); n2 text;
BEGIN
  n2 := replace(d, $a${"c":"CN","sal":16666.67,"code":"income_tax","want":698.33}$a$, $b${"c":"CN","sal":16666.67,"code":"income_tax","want":908.34}$b$);
  n2 := replace(n2, $a${"c":"CN","sal":16666.68,"code":"income_tax","want":498.34,"opts":{"children":1}}$a$, $b${"c":"CN","sal":16666.68,"code":"income_tax","want":708.34,"opts":{"children":1}}$b$);
  IF n2 = d OR position('908.34' IN n2) = 0 OR position('708.34' IN n2) = 0 THEN RAISE EXCEPTION '1139: payroll_tests patch did not apply'; END IF;
  EXECUTE n2;
END
$do$;

DO $check$
DECLARE gb jsonb := hr.rule_params_for('GB'); cn jsonb;
BEGIN
  -- UK: month 1 cumulative equals the non-cumulative 390.20; month 2 steady 3,000 -> 780.60 to date (390.40 this month);
  -- a rise to 6,000 in month 2 -> 1,504.40 to date (1,114.20 this month, not the month-1 1,352.00)
  IF hr.uk_tax_cumulative('1257L', 3000, gb, 1) <> 390.20 THEN RAISE EXCEPTION '1139: UK month 1 gives %', hr.uk_tax_cumulative('1257L', 3000, gb, 1); END IF;
  IF hr.uk_tax_cumulative('1257L', 6000, gb, 2) <> 780.60 THEN RAISE EXCEPTION '1139: UK month 2 gives %', hr.uk_tax_cumulative('1257L', 6000, gb, 2); END IF;
  IF hr.uk_tax_cumulative('1257L', 9000, gb, 2) - 390.20 <> 1114.20 THEN RAISE EXCEPTION '1139: UK pay rise gives %', hr.uk_tax_cumulative('1257L', 9000, gb, 2) - 390.20; END IF;
  -- UK: steady pay for a whole year comes to the yearly tax (36,000 a year, 1257L: 23,421 taxable x 20% = 4,684.20)
  IF hr.uk_tax_cumulative('1257L', 36000, gb, 12) <> 4684.20 THEN RAISE EXCEPTION '1139: UK year gives %', hr.uk_tax_cumulative('1257L', 36000, gb, 12); END IF;
  IF hr.uk_tax_month('2026-04-30') <> 1 OR hr.uk_tax_month('2026-05-05') <> 1 OR hr.uk_tax_month('2026-05-31') <> 2 OR hr.uk_tax_month('2027-03-31') <> 12 OR hr.uk_tax_month('2026-11-30') <> 8 THEN
    RAISE EXCEPTION '1139: UK tax months wrong'; END IF;
  -- China: 30,000 a month, social 4,500, special deductions 2,000 a month -> 555, 625, 1,850
  cn := hr.apply_tax_options('CN', (SELECT params FROM hr.income_tax_tables WHERE country = 'CN'), '{"children":1}');
  IF hr.cn_cumulative_tax(cn, 1, 30000, 4500) <> 555
     OR hr.cn_cumulative_tax(cn, 2, 60000, 9000) - hr.cn_cumulative_tax(cn, 1, 30000, 4500) <> 625
     OR hr.cn_cumulative_tax(cn, 3, 90000, 13500) - hr.cn_cumulative_tax(cn, 2, 60000, 9000) <> 1850 THEN
    RAISE EXCEPTION '1139: China cumulative gives % / % / %', hr.cn_cumulative_tax(cn, 1, 30000, 4500),
      hr.cn_cumulative_tax(cn, 2, 60000, 9000) - hr.cn_cumulative_tax(cn, 1, 30000, 4500),
      hr.cn_cumulative_tax(cn, 3, 90000, 13500) - hr.cn_cumulative_tax(cn, 2, 60000, 9000); END IF;
  -- China: a full steady year equals the yearly tax (200,000, social 31,000, no special: 109,000 -> 8,380)
  IF hr.cn_cumulative_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'CN'), 12, 200000, 31000) <> 8380 THEN
    RAISE EXCEPTION '1139: China year gives %', hr.cn_cumulative_tax((SELECT params FROM hr.income_tax_tables WHERE country = 'CN'), 12, 200000, 31000); END IF;
END
$check$;

-- 1139b (applied after an end-to-end test found it): a run counts toward the tax year its period ENDS in. UK April
-- runs start on 1 April, before the 6 April year start, so filtering on period_start missed them.
CREATE OR REPLACE FUNCTION hr.payroll_ytd(p_employee uuid, p_from date, p_before date)
RETURNS TABLE(gross numeric, tax numeric, social numeric, periods int)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce(sum(l.gross), 0), coalesce(sum(l.income_tax), 0), coalesce(sum(l.employee_contributions), 0), count(*)::int
  FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
  WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid')
    AND r.period_end >= p_from AND r.period_start < p_before $$;
-- End-to-end checks (rolled back): UK April 3,000 (tax 390.20) then May 6,000 -> 1,114.20; Malaysia Jan-Oct 50,000
-- (tax 1,000) then November 8,000 -> 395.75; China new starter 30,000 with one child -> 550.50.
