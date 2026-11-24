-- 1151: Take-home refunds, tax put right on gross overpayments everywhere, US employer health share and 401(k) limits.
-- 1. Take-home refunds (pay_lines.correction_net_addition): an underpayment of take-home pay only (for example a
--    deduction taken by mistake) is added to net pay in the next draft run without tax or contributions. It shows on
--    the payslip as a negative deduction "Refund: ...", goes into the bank file with net pay, and approving the run
--    debits Payroll liabilities (2400) for it, so the journal still balances (wages 6200 are not touched).
-- 2. Gross overpayments where tax is NOT worked out on the year so far: when the overpayment names the run that was
--    wrong and was part of that run's additions (a bonus paid twice, say), the tax on it is worked out again for that
--    run and refunded with the recovery (pay_lines.correction_tax_refund, also debited to 2400). Where tax is worked
--    out on the year so far (UK, China, Malaysia, Thailand, Turkey, Indonesia in December) year-to-date pay already
--    does this (1150), so nothing is added there. Indonesia's December recalculation now reads hr.payroll_ytd, so it
--    sees gross overpayments taken back and pay from a previous payroll too.
-- 3. US: employer share of health cover a month (tax option employer_health): an employer contribution on the payslip
--    and in W-2 box 12 DD with the employee share. 401(k): 2026 limit USD 24,500 a year, catch-up 8,000 at 50 or over,
--    11,250 at 60 to 63 (IRS IR-2025-111, Notice 2025-67); each month takes no more than is left of the year's limit.

ALTER TABLE hr.pay_lines ADD COLUMN IF NOT EXISTS correction_net_addition numeric(14,2) NOT NULL DEFAULT 0 CHECK (correction_net_addition >= 0);
ALTER TABLE hr.pay_lines ADD COLUMN IF NOT EXISTS correction_tax_refund numeric(14,2) NOT NULL DEFAULT 0 CHECK (correction_tax_refund >= 0);

-- Runs last of the BEFORE triggers on pay_lines: net pay includes the refunds
CREATE OR REPLACE FUNCTION hr.apply_net_refunds()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF (SELECT status FROM hr.pay_runs WHERE id = NEW.run_id) IS DISTINCT FROM 'draft' THEN RETURN NEW; END IF;
  NEW.net := NEW.gross - NEW.income_tax - NEW.employee_contributions - NEW.other_deductions + NEW.correction_net_addition + NEW.correction_tax_refund;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS zz_net_refunds ON hr.pay_lines;
CREATE TRIGGER zz_net_refunds BEFORE INSERT OR UPDATE ON hr.pay_lines FOR EACH ROW EXECUTE FUNCTION hr.apply_net_refunds();

-- update_pay_line writes net itself; keep the refunds in it
DO $do$
DECLARE d text := pg_get_functiondef('hr.update_pay_line(uuid,uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('correction_net_addition' IN d) = 0 THEN
    n2 := replace(d, 'net = v_gross - v_tax - v_employee - v_other,', 'net = v_gross - v_tax - v_employee - v_other + line.correction_net_addition + line.correction_tax_refund,');
    IF n2 = d THEN RAISE EXCEPTION '1151: update_pay_line patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Approving: the refunds are paid out of Payroll liabilities
DO $do$
DECLARE d text := pg_get_functiondef('hr.approve_pay_run(uuid,uuid)'::regprocedure); n2 text;
BEGIN
  IF position('correction_net_addition' IN d) = 0 THEN
    n2 := replace(d, $q$    UNION ALL
    SELECT jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2500'), 'credit', sum(net))$q$,
      $q$    UNION ALL
    -- 1151: take-home refunds and tax refunded on overpayments come out of payroll liabilities
    SELECT jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2400'), 'debit', sum(correction_net_addition + correction_tax_refund))
      FROM hr.pay_lines WHERE run_id = p_run HAVING sum(correction_net_addition + correction_tax_refund) > 0
    UNION ALL
    SELECT jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2500'), 'credit', sum(net))$q$);
    IF n2 = d THEN RAISE EXCEPTION '1151: approve_pay_run patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Underpaid take-home pay can now be recorded
DO $do$
DECLARE d text := pg_get_functiondef('hr.save_pay_correction(uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('WHEN v_amt > 0 THEN ''gross'' ELSE' IN d) > 0 THEN
    n2 := replace(d, $q$CASE WHEN v_amt > 0 THEN 'gross' ELSE coalesce(p_data->>'basis', 'gross') END$q$, $q$coalesce(p_data->>'basis', 'gross')$q$);
    EXECUTE n2;
  END IF;
END
$do$;

-- Is income tax for this pack worked out on the year so far (so year-to-date pay corrects it by itself)?
CREATE OR REPLACE FUNCTION hr.tax_on_year_so_far(p_pack uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT p.country = 'GB' OR coalesce(p.params->'income_tax'->>'withholding', '') IN ('cumulative', 'projected')
      OR coalesce(jsonb_typeof(p.params->'income_tax'->'mw_exemption_base'), '') = 'number'
      OR coalesce(jsonb_typeof(p.params->'income_tax'->'ter'), '') = 'object'
  FROM hr.rule_packs p WHERE p.id = p_pack $$;

-- The handoff: take-home underpayments, and tax refunded on gross overpayments where tax is not on the year so far
DO $do$
DECLARE d text := pg_get_functiondef('hr.payroll_handoff'::regproc); n2 text;
BEGIN
  IF position('correction_net_addition' IN d) = 0 THEN
    n2 := replace(d, $q$              WHERE c.tenant_id = run.tenant_id AND NOT c.cancelled AND c.amount > 0
                AND (c.applied_run_id IS NULL OR a.status = 'void')
              GROUP BY c.employee_id LOOP$q$,
      $q$              WHERE c.tenant_id = run.tenant_id AND NOT c.cancelled AND c.amount > 0 AND c.basis = 'gross'
                AND (c.applied_run_id IS NULL OR a.status = 'void')
              GROUP BY c.employee_id LOOP$q$);
    n2 := replace(n2, $q$  FOR ln IN SELECT * FROM hr.loans_for_payroll(run.tenant_id, run.period_start, run.period_end) LOOP$q$,
      $q$  -- 1151: underpaid take-home pay, added to net without tax
  DECLARE cr record;
  BEGIN
    FOR cr IN SELECT c.employee_id, sum(c.amount) amt, array_agg(c.id) ids FROM hr.pay_corrections c
              LEFT JOIN hr.pay_runs a ON a.id = c.applied_run_id
              WHERE c.tenant_id = run.tenant_id AND NOT c.cancelled AND c.amount > 0 AND c.basis = 'net'
                AND (c.applied_run_id IS NULL OR a.status = 'void')
              GROUP BY c.employee_id LOOP
      IF NOT EXISTS (SELECT 1 FROM hr.pay_lines WHERE run_id = p_run AND employee_id = cr.employee_id) THEN CONTINUE; END IF;
      UPDATE hr.pay_corrections SET applied_run_id = p_run WHERE id = ANY (cr.ids);
      UPDATE hr.pay_lines SET correction_net_addition = correction_net_addition + cr.amt WHERE run_id = p_run AND employee_id = cr.employee_id;
    END LOOP;
  END;

  FOR ln IN SELECT * FROM hr.loans_for_payroll(run.tenant_id, run.period_start, run.period_end) LOOP$q$);
    -- after a gross overpayment is taken back, refund its tax where tax is not worked out on the year so far
    n2 := replace(n2, $q$      UPDATE hr.pay_lines SET correction_deduction = correction_deduction + v_take WHERE id = line.id;
    END LOOP;$q$,
      $q$      UPDATE hr.pay_lines SET correction_deduction = correction_deduction + v_take WHERE id = line.id;
      IF cr.basis = 'gross' AND cr.source_run_id IS NOT NULL AND NOT coalesce(hr.tax_on_year_so_far(
           (SELECT rule_pack_id FROM hr.payroll_profiles WHERE employee_id = cr.employee_id)), true) THEN
        DECLARE s_run hr.pay_runs; s_line hr.pay_lines; t_full jsonb; t_less jsonb; t_back numeric;
        BEGIN
          SELECT * INTO s_run FROM hr.pay_runs WHERE id = cr.source_run_id;
          SELECT * INTO s_line FROM hr.pay_lines WHERE run_id = cr.source_run_id AND employee_id = cr.employee_id;
          IF FOUND AND v_take <= s_line.additions THEN
            t_full := hr.rule_calc(run.tenant_id, cr.employee_id, s_run.period_start, s_run.period_end, s_line.pay_type, s_line.hours, s_line.rate, s_line.unpaid_days, s_line.additions);
            t_less := hr.rule_calc(run.tenant_id, cr.employee_id, s_run.period_start, s_run.period_end, s_line.pay_type, s_line.hours, s_line.rate, s_line.unpaid_days, s_line.additions - v_take);
            t_back := round(coalesce((t_full->>'income_tax')::numeric, 0) - coalesce((t_less->>'income_tax')::numeric, 0), 2);
            IF t_back > 0 THEN
              UPDATE hr.pay_lines SET correction_tax_refund = correction_tax_refund + t_back WHERE id = line.id;
            END IF;
          END IF;
        END;
      END IF;
    END LOOP;$q$);
    IF position('correction_net_addition = correction_net_addition + cr.amt' IN n2) = 0 OR position('correction_tax_refund = correction_tax_refund + t_back' IN n2) = 0
       OR position('c.amount > 0 AND c.basis = ''gross''' IN n2) = 0 THEN
      RAISE EXCEPTION '1151: payroll_handoff patch did not apply fully';
    END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Payslip items for the refunds (shown as negative deductions, so the payslip still adds up)
DO $do$
DECLARE d text := pg_get_functiondef('hr.write_handoff_line_items'::regproc); n2 text;
BEGIN
  IF position('net_refund' IN d) = 0 THEN
    n2 := replace(d, $q$'pay_correction', 'overpayment_recovery')$q$, $q$'pay_correction', 'overpayment_recovery', 'net_refund', 'tax_refund')$q$);
    n2 := replace(n2, 'AND NEW.correction_addition = 0 AND NEW.correction_deduction = 0 THEN RETURN NULL',
      'AND NEW.correction_addition = 0 AND NEW.correction_deduction = 0 AND NEW.correction_net_addition = 0 AND NEW.correction_tax_refund = 0 THEN RETURN NULL');
    n2 := replace(n2, $q$  IF NEW.correction_deduction > 0 THEN$q$,
      $q$  IF NEW.correction_net_addition > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 852, 'other', 'net_refund',
      'Refund: ' || coalesce(left(string_agg(c.reason, '; ' ORDER BY c.created_at), 120), 'earlier pay'), -NEW.correction_net_addition
    FROM hr.pay_corrections c WHERE c.applied_run_id = NEW.run_id AND c.employee_id = NEW.employee_id AND c.amount > 0 AND c.basis = 'net';
  END IF;
  IF NEW.correction_tax_refund > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 853, 'other', 'tax_refund', 'Tax refunded on the overpayment taken back', -NEW.correction_tax_refund);
  END IF;
  IF NEW.correction_deduction > 0 THEN$q$);
    -- underpayment items count only gross-basis corrections
    n2 := replace(n2, $q$c.employee_id = NEW.employee_id AND c.amount > 0;$q$, $q$c.employee_id = NEW.employee_id AND c.amount > 0 AND c.basis = 'gross';$q$);
    IF position('net_refund'', ''tax_refund''' IN n2) = 0 OR position('''Refund: ''' IN n2) = 0 OR position('NEW.correction_tax_refund = 0 THEN RETURN NULL' IN n2) = 0 THEN
      RAISE EXCEPTION '1151: write_handoff_line_items patch did not apply fully';
    END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Indonesia's December recalculation reads year-to-date pay (previous payroll, gross overpayments taken back)
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('us_employer_health' IN d) = 0 THEN
    n2 := replace(d, $q$            SELECT coalesce(sum(l.gross), 0), coalesce(sum(l.income_tax), 0) INTO t_gross, t_tax
              FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
              WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
                AND date_trunc('year', r.period_start) = date_trunc('year', p_start);$q$,
      $q$            SELECT coalesce(y.gross, 0), coalesce(y.tax, 0) INTO t_gross, t_tax
              FROM hr.payroll_ytd(p_employee, date_trunc('year', p_start)::date, p_start) y;$q$);
    -- US: 401(k) within the year's limit; employer health share
    n2 := replace(n2, $q$  us_health NUMERIC := 0;$q$, $q$  us_health NUMERIC := 0;
  us_employer_health NUMERIC := 0;
  us_401k_left NUMERIC;$q$);
    n2 := replace(n2, $q$    us_health := least(greatest(coalesce((prof.tax_options->>'pretax_health')::numeric, 0), 0), gross - us_401k);$q$,
      $q$    -- 2026 limits (IRS IR-2025-111): 24,500, plus catch-up 8,000 at 50+ or 11,250 at 60-63
    us_401k_left := coalesce((k #>> '{retirement,limit_401k}')::numeric, 24500)
      + CASE prof.tax_options->>'k401_catchup' WHEN '50' THEN coalesce((k #>> '{retirement,catchup_50}')::numeric, 8000)
                                               WHEN '60' THEN coalesce((k #>> '{retirement,catchup_60_63}')::numeric, 11250) ELSE 0 END
      - coalesce((SELECT sum(i.amount) FROM hr.pay_line_items i JOIN hr.pay_runs r ON r.id = i.run_id
          WHERE i.employee_id = p_employee AND i.code = 'pretax_401k' AND r.status IN ('approved', 'paid') AND r.period_start < p_start
            AND date_trunc('year', r.period_start) = date_trunc('year', p_start)), 0);
    us_401k := least(us_401k, greatest(us_401k_left, 0));
    us_health := least(greatest(coalesce((prof.tax_options->>'pretax_health')::numeric, 0), 0), gross - us_401k);
    us_employer_health := greatest(coalesce((prof.tax_options->>'employer_health')::numeric, 0), 0);
    IF us_employer_health > 0 THEN
      v_employer := v_employer + us_employer_health;
      items := items || hr.item('employer', 'employer_health', 'Health cover (employer share)', us_employer_health);
    END IF;$q$);
    IF position('us_401k_left := coalesce' IN n2) = 0 OR position('FROM hr.payroll_ytd(p_employee, date_trunc(''year'', p_start)::date, p_start) y' IN n2) = 0 THEN
      RAISE EXCEPTION '1151: rule_calc patch did not apply fully';
    END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- W-2 box 12 DD: employee and employer share of health cover
DO $do$
DECLARE d text := pg_get_functiondef('hr.year_end_core(uuid,uuid,date,boolean)'::regprocedure); n2 text;
BEGIN
  IF position('employer_health' IN d) = 0 THEN
    n2 := replace(d, $q$'box12_dd', coalesce(sum(i.amount) FILTER (WHERE i.code = 'pretax_health'), 0),$q$,
      $q$'box12_dd', coalesce(sum(i.amount) FILTER (WHERE i.code IN ('pretax_health', 'employer_health')), 0),$q$);
    IF n2 = d THEN RAISE EXCEPTION '1151: year_end_core patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.year_end_form(text)'::regprocedure); n2 text;
BEGIN
  n2 := replace(d, ' DD should also include the employer share of health cover, which is not recorded here.', ' DD includes the employer share of health cover entered for each person.');
  IF n2 <> d THEN EXECUTE n2; END IF;
END
$do$;


-- 1151b (applied separately): tax_on_year_so_far treats a missing setting as "no" (jsonb_typeof of a missing key is
-- NULL, which made the whole test NULL and skipped the refund).
