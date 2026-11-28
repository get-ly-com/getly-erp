-- 1664: UK PAYE: fill the months with no pay run the same way every month, and let a real PAYE refund through.
--
-- Bug: hr.rule_calc (GB, cumulative codes). The first pay run of a tax year with no earlier runs or openings
-- assumes the missing months were paid at this month's pay (and taxed on that). From the second run on, the
-- year to date came only from the runs and openings on file, so those assumed months vanished: the free pay for
-- 8 months was set against 2 months of pay and the tax "already paid" in the first run came back as a refund.
-- (Northwind, Taylor: October run took 390.20 for month 7 assuming months 1-6; November worked out
-- cumulative tax 0.00 on 6,000 against 8 months' free pay, so -390.20, and the insert hit pay_lines_income_tax_check.)
-- Fix: missing months = months of the tax year since the start (or since 6 April) before this one, less the
-- periods on file, every month - not only when nothing is on file. With nothing on file it gives exactly the
-- old figures.
--
-- Real refunds: under cumulative PAYE, when tax due to date is less than tax already taken (code change to a
-- bigger allowance, an opening with too much tax), the employee gets the difference back in that pay. Only K
-- codes have the regulatory limit (50% cap, already in place); a refund needs no limit. So:
--   * pay_lines.paye_refund (new, false by default) is set by the rule pack only when the GB cumulative
--     calculation gives negative tax; income_tax may be below 0 only on those lines. Hand-typed tax still
--     can't be negative, and nothing changes for any other country.
--   * The tax stays in income_tax (negative), so the year to date (payroll_ytd), payslip, run totals and the
--     next month's cumulative figure stay right, and net pay goes up by the refund.
--   * hr.approve_pay_run: when refunds are bigger than all other liabilities in the run, payroll liabilities
--     (2400) go on the debit side instead of being dropped, so the journal still balances.
-- Function bodies are edited in place (replace on the live text, each change must match exactly once).
-- Undo: supabase/rollback/1664_gb_paye_refund_down.sql.

alter table hr.pay_lines add column if not exists paye_refund boolean not null default false;
alter table hr.pay_lines drop constraint pay_lines_income_tax_check;
alter table hr.pay_lines add constraint pay_lines_income_tax_check check (income_tax >= 0 or paye_refund);

do $m$
declare
  f text; d text; o text; x text; i int;
  pairs text[][];
begin
  -- [function, old text, new text]
  pairs := array[
    -- 1. rule_calc: fill missing months every time
    array['hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)',
$o$        SELECT * INTO u_y FROM hr.payroll_ytd(p_employee, u_start, p_start);
        IF u_y.periods > 0 THEN
          u_prev_pay := u_y.gross; u_prev_tax := u_y.tax;
        ELSE
          u_missing := greatest(u_n - CASE WHEN person.start_date >= u_start THEN hr.uk_tax_month(person.start_date) ELSE 1 END, 0);
          u_prev_pay := gross * u_missing;
          u_prev_tax := CASE WHEN u_missing > 0 THEN hr.uk_tax_cumulative(prof.tax_code, u_prev_pay, k, u_n - 1) ELSE 0 END;
        END IF;
$o$,
$n$        SELECT * INTO u_y FROM hr.payroll_ytd(p_employee, u_start, p_start);
        -- 1664: months of this tax year before this one with nothing on file are assumed paid at this month's pay,
        -- on every run (not only the first), so the assumed months never drop out of the year to date
        u_missing := greatest(u_n - CASE WHEN person.start_date >= u_start THEN hr.uk_tax_month(person.start_date) ELSE 1 END - coalesce(u_y.periods, 0), 0);
        u_prev_pay := coalesce(u_y.gross, 0) + gross * u_missing;
        u_prev_tax := coalesce(u_y.tax, 0) + CASE WHEN u_missing > 0 THEN hr.uk_tax_cumulative(prof.tax_code, gross * u_missing, k,
          u_missing + CASE WHEN person.start_date >= u_start THEN hr.uk_tax_month(person.start_date) ELSE 1 END - 1) ELSE 0 END;
$n$],
    -- 2. rule_calc: name a refund on the payslip
    array['hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)',
$o$hr.item('tax', 'paye', 'Income tax (PAYE, code ' ||$o$,
$n$hr.item('tax', 'paye', CASE WHEN uk.tax < 0 THEN 'Income tax refund (PAYE, code ' ELSE 'Income tax (PAYE, code ' END ||$n$],
    -- 3. rule_calc: flag a GB refund
    array['hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)',
$o$'income_tax', round(v_tax, 2), $o$,
$n$'income_tax', round(v_tax, 2), 'paye_refund', (pack.country = 'GB' AND round(v_tax, 2) < 0), $n$],
    -- 4. apply_rule_pack: carry the flag (only for calculated tax)
    array['hr.apply_rule_pack()',
$o$  IF NOT NEW.income_tax_set THEN NEW.income_tax := (r->>'income_tax')::numeric; END IF;
$o$,
$n$  IF NOT NEW.income_tax_set THEN NEW.income_tax := (r->>'income_tax')::numeric; END IF;
  -- 1664: negative tax is allowed only as a calculated GB PAYE refund
  NEW.paye_refund := NOT NEW.income_tax_set AND coalesce((r->>'paye_refund')::boolean, false) AND NEW.income_tax < 0;
$n$],
    -- 5. approve_pay_run: liabilities below zero go to the debit side
    array['hr.approve_pay_run(uuid,uuid)',
$o$    UNION ALL
    -- 1151: take-home refunds$o$,
$n$    UNION ALL
    -- 1664: PAYE refunds bigger than every other liability in the run: payroll liabilities are owed back
    SELECT jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2400'),
        'debit', -sum(income_tax + employee_contributions + other_deductions + employer_contributions))
      FROM hr.pay_lines WHERE run_id = p_run HAVING sum(income_tax + employee_contributions + other_deductions + employer_contributions) < 0
    UNION ALL
    -- 1151: take-home refunds$n$]
  ];
  FOR i IN 1 .. array_length(pairs, 1) LOOP
    f := pairs[i][1]; o := replace(pairs[i][2], E'\r', ''); x := replace(pairs[i][3], E'\r', '');  -- CRLF checkouts
    d := pg_get_functiondef(f::regprocedure);
    IF (length(d) - length(replace(d, o, ''))) / length(o) <> 1 THEN
      RAISE EXCEPTION '1664: change % does not match % exactly once', i, f;
    END IF;
    EXECUTE replace(d, o, x);
  END LOOP;
end $m$;

notify pgrst, 'reload schema';
