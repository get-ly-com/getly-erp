-- Undo 1664_gb_paye_refund: puts back the exact earlier bodies of hr.rule_calc, hr.apply_rule_pack and
-- hr.approve_pay_run (each change reversed on the live text), the old income tax check and drops paye_refund.
-- Refuses if any pay line already holds a negative (refund) tax, since the old check would reject it.

do $c$ begin
  IF EXISTS (SELECT 1 FROM hr.pay_lines WHERE income_tax < 0) THEN
    RAISE EXCEPTION '1664 undo: pay lines with a PAYE refund exist; void or correct those runs first';
  END IF;
end $c$;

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
  FOR i IN REVERSE array_length(pairs, 1) .. 1 LOOP
    f := pairs[i][1]; o := replace(pairs[i][3], E'\r', ''); x := replace(pairs[i][2], E'\r', '');  -- CRLF checkouts
    d := pg_get_functiondef(f::regprocedure);
    IF (length(d) - length(replace(d, o, ''))) / length(o) <> 1 THEN
      RAISE EXCEPTION '1664 undo: change % does not match % exactly once', i, f;
    END IF;
    EXECUTE replace(d, o, x);
  END LOOP;
end $m$;

alter table hr.pay_lines drop constraint pay_lines_income_tax_check;
alter table hr.pay_lines add constraint pay_lines_income_tax_check check (income_tax >= (0)::numeric);
alter table hr.pay_lines drop column paye_refund;
delete from supabase_migrations.schema_migrations where name = '1664_gb_paye_refund';
notify pgrst, 'reload schema';
