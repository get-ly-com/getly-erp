-- 860: Approved overtime (migration 823) and staff loan instalments (migration 843) flow into draft pay runs.
-- Round 7 item 860. Built on the hand-off RPCs those migrations expose; neither of them is changed here.
--
-- When a draft run is filled (hr.create_pay_run and hr.recalculate_pay_run both go through hr.fill_run):
--   1. Anything this run had already taken is released first (hr.overtime_release_run, hr.loans_release_run), so a
--      recalculation never counts overtime or an instalment twice. Guarding premium exports for the run are cleared
--      too, because refilling the run wipes the premiums from additions (they can be sent again afterwards).
--   2. Overtime: hr.overtime_for_payroll for approved, unpaid overtime worked up to least(period end, today), going back
--      180 days so claims approved after last month's run are still paid (180 days is the oldest claim overtime_save
--      accepts). Future pre-approved overtime is never paid before it is worked. The amount goes into the pay line's
--      additions (through hr.update_pay_line, so tax and contributions follow), the line records overtime_amount and
--      overtime_hours, and the requests are marked paid in the run (hr.overtime_mark_paid).
--      Held (left approved, listed in hr.pay_runs.handoff): people with no pay rate in compensation, people not in the
--      run, and overtime on a day covered by guarding (below).
--   3. Loans: hr.loans_for_payroll for instalments due up to the period end (and everything left for leavers whose loan
--      says recover from final pay). Whole instalments, oldest first, are taken while they fit in the net pay left after
--      tax, contributions and benefits; the first one that does not fit and every later one stay due for the next run.
--      The total goes into other deductions (pay_lines.loan_deduction) and the instalments are marked deducted
--      (hr.loans_mark_deducted). Approving the run posts Dr 2400 / Cr 1165 (+ 4200 interest) through the 843 trigger.
--
-- Guarding double-pay rule: guards are paid for their shift hours through the guarding premiums
-- (hr.sg_pay_to_run, which already adds overtime, night and weekend premiums to additions). An approved overtime
-- request dated on a day the person has a completed guarding shift (hr.sg_shifts checked in and out, date in the
-- guarding time zone) is NOT paid by this hand-off. It stays approved and is listed as held with the reason
-- "covered by guarding shift premiums", so HR can cancel it, or change it if the hours really were extra work.
-- Overtime on days with no guarding shift is paid as normal.
--
-- Keeping the figures right when a line is edited later (hr.update_pay_line, guarding premiums):
--   BEFORE trigger payroll_handoff (fires after apply_rule_pack and benefit_deductions, name order) keeps the loan
--   repayment inside other deductions even when a rule pack recalculates the line, refuses additions below the
--   overtime already paid into the line, refuses hand-entered other deductions below the loan repayment, and refuses
--   an edit that would leave net pay below zero (recalculate the run to take fewer instalments).
--   AFTER trigger zz_payroll_handoff_items (fires after write_line_items and zz_benefit_line_items) writes the payslip
--   lines "Overtime (n h)" (earning, code overtime) and "Staff loan repayment" (other, code staff_loan), and takes the
--   overtime out of the rule pack's "Bonus, overtime and other additions" line so nothing shows twice. For lines with
--   no rule pack it also writes the plain lines (salary or hours, unpaid leave, additions, income tax, contributions,
--   other deductions, employer contributions), because the payslip page shows only line items once any exist; this
--   also fixes the same gap for benefit deductions (808) on lines with no rule pack.
--
-- Voiding: hr.void_pay_run releases the run's loan instalments (which reverses the 2400 -> 1165 entry) and overtime
-- BEFORE its liabilities check; otherwise the loan entry's debit to 2400 makes the run look already paid.
-- Removing a line: when the person had overtime or instalments in the run, hr.remove_pay_line releases the run and
-- marks everyone else's again, so only the removed person's go back.
-- Deleting a draft run needs nothing new: 823 and 843 already put the requests and instalments back.

ALTER TABLE hr.pay_lines
  ADD COLUMN IF NOT EXISTS overtime_amount NUMERIC NOT NULL DEFAULT 0 CHECK (overtime_amount >= 0),
  ADD COLUMN IF NOT EXISTS overtime_hours NUMERIC NOT NULL DEFAULT 0 CHECK (overtime_hours >= 0),
  ADD COLUMN IF NOT EXISTS loan_deduction NUMERIC NOT NULL DEFAULT 0 CHECK (loan_deduction >= 0);
ALTER TABLE hr.pay_runs ADD COLUMN IF NOT EXISTS handoff JSONB;

-- ============================================================ the hand-off for one draft run
CREATE OR REPLACE FUNCTION hr.payroll_handoff(p_run uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE run hr.pay_runs; line hr.pay_lines; ot record; ln record; it jsonb; v_tz text;
  v_to date; v_from date; v_ids uuid[]; v_hours numeric; v_weighted numeric; v_amt numeric; v_guard_n int; v_guard_h numeric;
  v_avail numeric; v_cum numeric; v_stop boolean; v_left int;
  ot_paid jsonb := '[]'::jsonb; ot_held jsonb := '[]'::jsonb; ln_done jsonb := '[]'::jsonb; ln_held jsonb := '[]'::jsonb;
  result jsonb;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run;
  IF NOT FOUND OR run.status <> 'draft' THEN RETURN NULL; END IF;
  v_to := least(run.period_end, current_date);
  v_from := least(run.period_start - 180, v_to);
  v_tz := coalesce((SELECT r.time_zone FROM hr.sg_pay_rules r WHERE r.tenant_id = run.tenant_id), 'UTC');

  -- Overtime into additions
  FOR ot IN SELECT * FROM hr.overtime_for_payroll(run.tenant_id, v_from, v_to) LOOP
    SELECT * INTO line FROM hr.pay_lines WHERE run_id = p_run AND employee_id = ot.employee_id;
    IF NOT FOUND THEN
      ot_held := ot_held || jsonb_build_array(jsonb_build_object('employee_id', ot.employee_id, 'employee', ot.employee,
        'hours', ot.hours, 'reason', 'not in this pay run'));
      CONTINUE;
    END IF;
    IF ot.hourly_rate IS NULL THEN
      ot_held := ot_held || jsonb_build_array(jsonb_build_object('employee_id', ot.employee_id, 'employee', ot.employee,
        'hours', ot.hours, 'reason', 'no pay rate in compensation'));
      CONTINUE;
    END IF;
    -- Guarding rule: days with a completed guarding shift are paid through the guarding premiums
    SELECT count(*), coalesce(sum(r.hours), 0) INTO v_guard_n, v_guard_h FROM hr.overtime_requests r
      WHERE r.id = ANY (ot.request_ids) AND EXISTS (SELECT 1 FROM hr.sg_shifts h WHERE h.tenant_id = run.tenant_id
        AND h.employee_id = r.employee_id AND h.checked_in_at IS NOT NULL AND h.checked_out_at IS NOT NULL
        AND (h.checked_in_at AT TIME ZONE v_tz)::date = r.work_date);
    IF v_guard_n > 0 THEN
      ot_held := ot_held || jsonb_build_array(jsonb_build_object('employee_id', ot.employee_id, 'employee', ot.employee,
        'hours', v_guard_h, 'reason', 'covered by guarding shift premiums'));
    END IF;
    SELECT array_agg(r.id ORDER BY r.work_date, r.start_time), sum(r.hours), round(sum(r.hours * r.multiplier), 2)
      INTO v_ids, v_hours, v_weighted FROM hr.overtime_requests r
      WHERE r.id = ANY (ot.request_ids) AND NOT EXISTS (SELECT 1 FROM hr.sg_shifts h WHERE h.tenant_id = run.tenant_id
        AND h.employee_id = r.employee_id AND h.checked_in_at IS NOT NULL AND h.checked_out_at IS NOT NULL
        AND (h.checked_in_at AT TIME ZONE v_tz)::date = r.work_date);
    IF v_ids IS NULL THEN CONTINUE; END IF;
    v_amt := round(v_weighted * ot.hourly_rate, 2);
    IF v_amt <= 0 THEN CONTINUE; END IF;
    PERFORM hr.update_pay_line(run.tenant_id, line.id, jsonb_build_object('additions', line.additions + v_amt));
    UPDATE hr.pay_lines SET overtime_amount = overtime_amount + v_amt, overtime_hours = overtime_hours + v_hours WHERE id = line.id;
    PERFORM hr.overtime_mark_paid(run.tenant_id, v_ids, p_run);
    ot_paid := ot_paid || jsonb_build_array(jsonb_build_object('employee_id', ot.employee_id, 'employee', ot.employee,
      'requests', cardinality(v_ids), 'hours', v_hours, 'weighted_hours', v_weighted, 'hourly_rate', ot.hourly_rate, 'amount', v_amt));
  END LOOP;

  -- Loan instalments into other deductions: whole instalments, oldest first, while they fit in net pay
  FOR ln IN SELECT * FROM hr.loans_for_payroll(run.tenant_id, run.period_start, run.period_end) LOOP
    SELECT * INTO line FROM hr.pay_lines WHERE run_id = p_run AND employee_id = ln.employee_id;
    IF NOT FOUND THEN
      ln_held := ln_held || jsonb_build_array(jsonb_build_object('employee_id', ln.employee_id, 'employee', ln.employee,
        'instalments', ln.instalments, 'amount', ln.amount, 'reason', 'not in this pay run'));
      CONTINUE;
    END IF;
    v_avail := CASE WHEN line.other_set THEN 0 ELSE line.net END;
    v_cum := 0; v_ids := '{}'; v_stop := false;
    FOR it IN SELECT x FROM jsonb_array_elements(ln.detail) x ORDER BY (x->>'due_month')::date, (x->>'seq')::int LOOP
      IF NOT v_stop AND v_cum + (it->>'amount')::numeric <= v_avail THEN
        v_cum := v_cum + (it->>'amount')::numeric;
        v_ids := v_ids || (it->>'instalment_id')::uuid;
      ELSE
        v_stop := true;
      END IF;
    END LOOP;
    v_left := ln.instalments - cardinality(v_ids);
    IF v_left > 0 THEN
      ln_held := ln_held || jsonb_build_array(jsonb_build_object('employee_id', ln.employee_id, 'employee', ln.employee,
        'instalments', v_left, 'amount', ln.amount - v_cum,
        'reason', CASE WHEN line.other_set THEN 'other deductions entered by hand' ELSE 'not enough net pay' END));
    END IF;
    IF cardinality(v_ids) = 0 THEN CONTINUE; END IF;
    UPDATE hr.pay_lines SET loan_deduction = v_cum WHERE id = line.id;
    PERFORM hr.loans_mark_deducted(run.tenant_id, v_ids, p_run);
    ln_done := ln_done || jsonb_build_array(jsonb_build_object('employee_id', ln.employee_id, 'employee', ln.employee,
      'instalments', cardinality(v_ids), 'amount', v_cum, 'final_pay', ln.final_pay));
  END LOOP;

  PERFORM hr.refresh_run_totals(p_run);
  result := jsonb_build_object('at', now(), 'overtime_from', v_from, 'overtime_to', v_to,
    'overtime', jsonb_build_object('paid', ot_paid, 'held', ot_held,
      'amount', coalesce((SELECT sum((x->>'amount')::numeric) FROM jsonb_array_elements(ot_paid) x), 0)),
    'loans', jsonb_build_object('deducted', ln_done, 'held', ln_held,
      'amount', coalesce((SELECT sum((x->>'amount')::numeric) FROM jsonb_array_elements(ln_done) x), 0)));
  UPDATE hr.pay_runs SET handoff = result WHERE id = p_run;
  RETURN result;
END $$;

-- ============================================================ keep the figures right on later edits
CREATE OR REPLACE FUNCTION hr.apply_payroll_handoff()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_status text; base_other numeric;
BEGIN
  SELECT status INTO v_status FROM hr.pay_runs WHERE id = NEW.run_id;
  IF v_status IS DISTINCT FROM 'draft' THEN RETURN NEW; END IF;
  IF NEW.additions < NEW.overtime_amount THEN
    RAISE EXCEPTION 'Additions include % of approved overtime paid in this run. Keep at least that, or recalculate the run', NEW.overtime_amount;
  END IF;
  IF NEW.loan_deduction = 0 AND (TG_OP = 'INSERT' OR OLD.loan_deduction = 0) THEN RETURN NEW; END IF;

  IF NEW.other_set THEN
    -- A hand-entered figure is the whole of other deductions, so it must still cover the loan repayment
    IF NEW.other_deductions < NEW.loan_deduction THEN
      RAISE EXCEPTION 'Other deductions include a staff loan repayment of %. Enter at least that, or recalculate the run', NEW.loan_deduction;
    END IF;
  ELSE
    base_other := NEW.other_deductions;
    -- The earlier steps kept last time's figure (benefits already swapped old for new): take last time's loan out
    IF TG_OP = 'UPDATE' AND NEW.other_deductions = OLD.other_deductions - OLD.benefit_deduction + NEW.benefit_deduction THEN
      base_other := NEW.other_deductions - OLD.loan_deduction;
    END IF;
    NEW.other_deductions := greatest(base_other, 0) + NEW.loan_deduction;
  END IF;
  NEW.net := NEW.gross - NEW.income_tax - NEW.employee_contributions - NEW.other_deductions;
  IF NEW.net < 0 THEN
    RAISE EXCEPTION 'This leaves less pay than the staff loan repayment of %. Recalculate the run to take fewer instalments', NEW.loan_deduction;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION hr.write_handoff_line_items()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_status text; v_pack boolean; v_benefit boolean; v_amt numeric;
BEGIN
  SELECT status INTO v_status FROM hr.pay_runs WHERE id = NEW.run_id;
  IF v_status IS DISTINCT FROM 'draft' THEN RETURN NULL; END IF;
  DELETE FROM hr.pay_line_items WHERE line_id = NEW.id AND (code IN ('overtime', 'staff_loan') OR code LIKE 'plain\_%');
  v_pack := EXISTS (SELECT 1 FROM hr.pay_line_items WHERE line_id = NEW.id AND code NOT LIKE 'benefit%');
  v_benefit := EXISTS (SELECT 1 FROM hr.pay_line_items WHERE line_id = NEW.id AND code LIKE 'benefit%');
  IF NOT v_pack AND NOT v_benefit AND NEW.overtime_amount = 0 AND NEW.loan_deduction = 0 THEN RETURN NULL; END IF;

  IF v_pack THEN
    -- The rule pack shows all additions on one line; overtime gets its own line below
    IF NEW.overtime_amount > 0 THEN
      UPDATE hr.pay_line_items SET amount = amount - NEW.overtime_amount WHERE line_id = NEW.id AND code = 'additions';
      DELETE FROM hr.pay_line_items WHERE line_id = NEW.id AND code = 'additions' AND amount = 0;
    END IF;
    IF NEW.loan_deduction > 0 AND NEW.other_set THEN
      UPDATE hr.pay_line_items SET amount = amount - NEW.loan_deduction WHERE line_id = NEW.id AND code = 'manual_other';
      DELETE FROM hr.pay_line_items WHERE line_id = NEW.id AND code = 'manual_other' AND amount = 0;
    END IF;
  ELSE
    -- No rule pack: once a payslip has any line items it shows only those, so write the plain lines too
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, x.position, x.kind, x.code, x.label, x.amount
    FROM (VALUES
      (1, 'earning', 'plain_base', CASE WHEN NEW.pay_type = 'hourly' THEN 'Pay for ' || trim_scale(coalesce(NEW.hours, 0)) || ' hours' ELSE 'Salary' END, NEW.base_pay, true),
      (2, 'earning', 'plain_unpaid', 'Unpaid leave (' || trim_scale(NEW.unpaid_days) || ' days)', -NEW.unpaid_deduction, NEW.unpaid_deduction <> 0),
      (3, 'earning', 'plain_additions', 'Additions', NEW.additions - NEW.overtime_amount, NEW.additions - NEW.overtime_amount <> 0),
      (600, 'tax', 'plain_income_tax', CASE WHEN NEW.income_tax_set THEN 'Income tax (entered by hand)' ELSE 'Income tax' END, NEW.income_tax, true),
      (610, 'employee', 'plain_employee', CASE WHEN NEW.employee_set THEN 'Employee contributions (entered by hand)' ELSE 'Employee contributions' END,
        NEW.employee_contributions, true),
      (700, 'other', 'plain_other', CASE WHEN NEW.other_set THEN 'Other deductions (entered by hand)' ELSE 'Other deductions' END,
        NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction, NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction <> 0),
      (990, 'employer', 'plain_employer', CASE WHEN NEW.employer_set THEN 'Employer contributions (entered by hand)' ELSE 'Employer contributions' END,
        NEW.employer_contributions - NEW.benefit_employer, NEW.employer_contributions - NEW.benefit_employer <> 0)
    ) AS x(position, kind, code, label, amount, keep)
    WHERE x.keep;
  END IF;

  IF NEW.overtime_amount > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 499, 'earning', 'overtime',
      'Overtime (' || trim_scale(NEW.overtime_hours) || ' h)', NEW.overtime_amount);
  END IF;
  IF NEW.loan_deduction > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 850, 'other', 'staff_loan', 'Staff loan repayment', NEW.loan_deduction);
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS payroll_handoff ON hr.pay_lines;
CREATE TRIGGER payroll_handoff BEFORE INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.apply_payroll_handoff();
DROP TRIGGER IF EXISTS zz_payroll_handoff_items ON hr.pay_lines;
CREATE TRIGGER zz_payroll_handoff_items AFTER INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.write_handoff_line_items();

-- ============================================================ payroll functions (only the marked lines are new)
CREATE OR REPLACE FUNCTION hr.fill_run(p_run uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  run hr.pay_runs;
  person RECORD;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run;
  -- 860: give back what this run took last time, so a refill never counts overtime or a loan instalment twice
  PERFORM hr.overtime_release_run(run.tenant_id, p_run);
  PERFORM hr.loans_release_run(run.tenant_id, p_run);
  DELETE FROM hr.sg_pay_exports WHERE run_id = p_run;
  DELETE FROM hr.pay_lines WHERE run_id = p_run;
  FOR person IN
    SELECT id FROM hr.employees
    WHERE tenant_id = run.tenant_id AND employment_type <> 'contractor'
      AND start_date <= run.period_end AND (end_date IS NULL OR end_date >= run.period_start)
  LOOP
    PERFORM hr.calc_line(p_run, person.id);
  END LOOP;
  -- 860: approved overtime into additions, due loan instalments into other deductions
  PERFORM hr.payroll_handoff(p_run);
  PERFORM hr.refresh_run_totals(p_run);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.void_pay_run(p_tenant uuid, p_run uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  run hr.pay_runs;
  run_owes NUMERIC;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run not found';
  END IF;
  IF run.status NOT IN ('approved', 'paid') THEN
    RAISE EXCEPTION 'Only an approved or paid run can be voided. Delete a draft instead.';
  END IF;
  -- 860: loan instalments back to due (reverses their 2400 entry, which would otherwise fail the check below) and
  -- overtime back to approved
  PERFORM hr.loans_release_run(p_tenant, p_run);
  PERFORM hr.overtime_release_run(p_tenant, p_run);
  -- Same lock as paying the liabilities, so a payment can't land between the check and the void
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 26));
  SELECT coalesce(sum(income_tax + employee_contributions + other_deductions + employer_contributions), 0)
    INTO run_owes FROM hr.pay_lines WHERE run_id = p_run;
  IF hr.liabilities_owed(p_tenant) - run_owes < 0 THEN
    RAISE EXCEPTION 'This run''s tax and contributions have already been paid, so it can''t be voided';
  END IF;
  PERFORM accounting.sync_entry(p_tenant, 'payroll_payment', p_run, NULL, NULL, NULL);
  PERFORM accounting.sync_entry(p_tenant, 'payroll', p_run, NULL, NULL, NULL);
  UPDATE hr.pay_runs SET status = 'void' WHERE id = p_run;
  RETURN (SELECT row_to_json(r) FROM hr.pay_runs r WHERE id = p_run);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.remove_pay_line(p_tenant uuid, p_line uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  line hr.pay_lines;
  keep_ot UUID[];
  keep_loans UUID[];
BEGIN
  SELECT * INTO line FROM hr.pay_lines WHERE id = p_line AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay line not found';
  END IF;
  PERFORM hr.draft_run(p_tenant, line.run_id);
  -- 860: release the run, then mark everyone else's overtime and loan instalments again, so only this person's go back
  SELECT coalesce(array_agg(id), '{}') INTO keep_ot FROM hr.overtime_requests
    WHERE tenant_id = p_tenant AND pay_run_id = line.run_id AND status = 'paid' AND employee_id <> line.employee_id;
  SELECT coalesce(array_agg(id), '{}') INTO keep_loans FROM hr.staff_loan_instalments
    WHERE tenant_id = p_tenant AND pay_run_id = line.run_id AND status = 'deducted' AND employee_id <> line.employee_id;
  IF EXISTS (SELECT 1 FROM hr.overtime_requests WHERE tenant_id = p_tenant AND pay_run_id = line.run_id AND employee_id = line.employee_id) THEN
    PERFORM hr.overtime_release_run(p_tenant, line.run_id);
  ELSE
    keep_ot := '{}';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.staff_loan_instalments WHERE tenant_id = p_tenant AND pay_run_id = line.run_id AND employee_id = line.employee_id) THEN
    PERFORM hr.loans_release_run(p_tenant, line.run_id);
  ELSE
    keep_loans := '{}';
  END IF;
  DELETE FROM hr.pay_lines WHERE id = p_line;
  IF cardinality(keep_ot) > 0 THEN PERFORM hr.overtime_mark_paid(p_tenant, keep_ot, line.run_id); END IF;
  IF cardinality(keep_loans) > 0 THEN PERFORM hr.loans_mark_deducted(p_tenant, keep_loans, line.run_id); END IF;
  PERFORM hr.refresh_run_totals(line.run_id);
  RETURN json_build_object('success', true);
END;
$function$;

REVOKE ALL ON FUNCTION hr.payroll_handoff(uuid), hr.apply_payroll_handoff(), hr.write_handoff_line_items()
  FROM PUBLIC, anon, authenticated;
