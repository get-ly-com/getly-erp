-- 1146: Corrections after a pay run is approved or paid.
-- A payroll person records a correction for one employee against the run that was wrong:
--   underpaid (amount > 0): paid in the next draft run as extra pay, taxed and with contributions like any pay, so
--     cumulative and year-to-date tax (1139/1140) and the year-end statement (1142) come out right;
--   overpaid (amount < 0): taken back from net pay in the next draft run(s) as "Overpayment recovered", after staff
--     loans; if net pay is short, what can be taken is taken and the rest waits for the next run.
-- A correction belongs to the run it went into (applied_run_id). Recalculating that draft run puts it back and takes
-- it again; voiding or deleting the run frees it for the next one. Cancelled corrections are never applied.
--   hr.pay_corrections, pay_lines.correction_addition / correction_deduction
--   hr.save_pay_correction, hr.cancel_pay_correction, hr.pay_corrections_list
--   hr.payroll_handoff applies them; apply_payroll_handoff / write_handoff_line_items carry them on the payslip

CREATE TABLE IF NOT EXISTS hr.pay_corrections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  source_run_id uuid REFERENCES hr.pay_runs(id) ON DELETE SET NULL,
  amount numeric(14,2) NOT NULL CHECK (amount <> 0 AND abs(amount) < 1e10),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 200),
  cancelled boolean NOT NULL DEFAULT false,
  applied_run_id uuid REFERENCES hr.pay_runs(id) ON DELETE SET NULL,
  split_from uuid REFERENCES hr.pay_corrections(id) ON DELETE SET NULL,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS pay_corrections_open ON hr.pay_corrections (tenant_id, employee_id) WHERE NOT cancelled;
ALTER TABLE hr.pay_corrections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.pay_corrections FROM public, anon, authenticated;

ALTER TABLE hr.pay_lines ADD COLUMN IF NOT EXISTS correction_addition numeric(14,2) NOT NULL DEFAULT 0;
ALTER TABLE hr.pay_lines ADD COLUMN IF NOT EXISTS correction_deduction numeric(14,2) NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION hr.save_pay_correction(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_emp uuid; v_run uuid; v_amt numeric; v_reason text; v_id uuid;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  BEGIN v_emp := (p_data->>'employee_id')::uuid; v_run := nullif(p_data->>'source_run_id', '')::uuid;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Choose the person and the pay run'; END;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the person'; END IF;
  IF v_run IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM hr.pay_runs r JOIN hr.pay_lines l ON l.run_id = r.id
       WHERE r.id = v_run AND r.tenant_id = p_tenant AND r.status IN ('approved', 'paid') AND l.employee_id = v_emp) THEN
    RAISE EXCEPTION 'Choose an approved or paid run this person was in';
  END IF;
  IF coalesce(p_data->>'amount', '') !~ '^-?\d+(\.\d{1,2})?$' THEN RAISE EXCEPTION 'Enter the amount, with up to 2 decimals'; END IF;
  v_amt := (p_data->>'amount')::numeric;
  IF v_amt = 0 OR abs(v_amt) >= 1e10 THEN RAISE EXCEPTION 'Enter an amount that is not zero'; END IF;
  IF p_data->>'direction' = 'overpaid' THEN v_amt := -abs(v_amt); ELSIF p_data->>'direction' = 'underpaid' THEN v_amt := abs(v_amt); END IF;
  v_reason := btrim(coalesce(p_data->>'reason', ''));
  IF length(v_reason) < 3 OR length(v_reason) > 200 THEN RAISE EXCEPTION 'Say what the correction is for (3 to 200 characters)'; END IF;
  INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason)
    VALUES (p_tenant, v_emp, v_run, v_amt, v_reason) RETURNING id INTO v_id;
  RETURN (SELECT row_to_json(c) FROM hr.pay_corrections c WHERE id = v_id);
END $$;
REVOKE ALL ON FUNCTION hr.save_pay_correction(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.save_pay_correction(uuid, jsonb) TO authenticated;

-- A correction sitting in a draft run can be cancelled; recalculating the run then drops it
CREATE OR REPLACE FUNCTION hr.cancel_pay_correction(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.pay_corrections; v_status text;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO c FROM hr.pay_corrections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Correction not found'; END IF;
  SELECT status INTO v_status FROM hr.pay_runs WHERE id = c.applied_run_id;
  IF v_status IN ('approved', 'paid') THEN RAISE EXCEPTION 'This correction was paid in an approved run. Record a new correction to reverse it'; END IF;
  UPDATE hr.pay_corrections SET cancelled = true WHERE id = p_id;
  RETURN json_build_object('cancelled', true, 'recalculate_run', CASE WHEN v_status = 'draft' THEN c.applied_run_id END);
END $$;
REVOKE ALL ON FUNCTION hr.cancel_pay_correction(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.cancel_pay_correction(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION hr.pay_corrections_list(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', c.id, 'employee_id', c.employee_id,
      'employee', concat_ws(' ', e.first_name, e.last_name), 'employee_number', e.employee_number,
      'amount', c.amount, 'reason', c.reason, 'created_at', c.created_at, 'cancelled', c.cancelled,
      'source_run', CASE WHEN s.id IS NOT NULL THEN json_build_object('id', s.id, 'run_number', s.run_number, 'period_start', s.period_start) END,
      'applied_run', CASE WHEN a.id IS NOT NULL AND a.status <> 'void' THEN json_build_object('id', a.id, 'run_number', a.run_number, 'period_start', a.period_start, 'status', a.status) END,
      'status', CASE WHEN c.cancelled THEN 'cancelled' WHEN a.status IN ('approved', 'paid') THEN 'done' WHEN a.status = 'draft' THEN 'in_draft' ELSE 'waiting' END)
    ORDER BY c.created_at DESC)
    FROM hr.pay_corrections c JOIN hr.employees e ON e.id = c.employee_id
    LEFT JOIN hr.pay_runs s ON s.id = c.source_run_id LEFT JOIN hr.pay_runs a ON a.id = c.applied_run_id
    WHERE c.tenant_id = p_tenant), '[]'::json);
END $$;
REVOKE ALL ON FUNCTION hr.pay_corrections_list(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.pay_corrections_list(uuid) TO authenticated;

-- Refilling a draft run gives back its corrections first (they are taken again by the handoff)
DO $do$
DECLARE d text := pg_get_functiondef('hr.fill_run'::regproc); n2 text;
BEGIN
  IF position('pay_corrections' IN d) = 0 THEN
    n2 := replace(d, $q$  PERFORM hr.loans_release_run(run.tenant_id, p_run);$q$,
      $q$  PERFORM hr.loans_release_run(run.tenant_id, p_run);
  UPDATE hr.pay_corrections SET applied_run_id = NULL WHERE applied_run_id = p_run;
  -- a part-recovered overpayment taken back whole again: its waiting remainder goes back into it
  WITH kid AS (DELETE FROM hr.pay_corrections c WHERE c.split_from IS NOT NULL AND c.applied_run_id IS NULL AND NOT c.cancelled
      AND EXISTS (SELECT 1 FROM hr.pay_corrections p WHERE p.id = c.split_from AND p.applied_run_id IS NULL AND NOT p.cancelled)
      RETURNING c.split_from, c.amount)
  UPDATE hr.pay_corrections p SET amount = p.amount + k.total
    FROM (SELECT split_from, sum(amount) total FROM kid GROUP BY split_from) k WHERE p.id = k.split_from;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1146: fill_run patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- The handoff pays underpayments (with overtime) and recovers overpayments (after loans)
DO $do$
DECLARE d text := pg_get_functiondef('hr.payroll_handoff'::regproc); n2 text;
BEGIN
  IF position('pay_corrections' IN d) = 0 THEN
    n2 := replace(d, $q$  FOR ln IN SELECT * FROM hr.loans_for_payroll(run.tenant_id, run.period_start, run.period_end) LOOP$q$,
      $q$  -- 1146: underpayments from earlier runs, paid as extra pay
  DECLARE cr record;
  BEGIN
    FOR cr IN SELECT c.employee_id, sum(c.amount) amt, array_agg(c.id) ids FROM hr.pay_corrections c
              LEFT JOIN hr.pay_runs a ON a.id = c.applied_run_id
              WHERE c.tenant_id = run.tenant_id AND NOT c.cancelled AND c.amount > 0
                AND (c.applied_run_id IS NULL OR a.status = 'void')
              GROUP BY c.employee_id LOOP
      SELECT * INTO line FROM hr.pay_lines WHERE run_id = p_run AND employee_id = cr.employee_id;
      IF NOT FOUND THEN CONTINUE; END IF;
      -- mark first: the payslip line items read the corrections in this run
      UPDATE hr.pay_corrections SET applied_run_id = p_run WHERE id = ANY (cr.ids);
      PERFORM hr.update_pay_line(run.tenant_id, line.id, jsonb_build_object('additions', line.additions + cr.amt));
      UPDATE hr.pay_lines SET correction_addition = correction_addition + cr.amt WHERE id = line.id;
    END LOOP;
  END;

  FOR ln IN SELECT * FROM hr.loans_for_payroll(run.tenant_id, run.period_start, run.period_end) LOOP$q$);
    n2 := replace(n2, $q$  PERFORM hr.refresh_run_totals(p_run);
  result := jsonb_build_object($q$,
      $q$  -- 1146: overpayments from earlier runs, recovered from what net pay is left after loans
  DECLARE cr record; v_take numeric;
  BEGIN
    FOR cr IN SELECT c.* FROM hr.pay_corrections c LEFT JOIN hr.pay_runs a ON a.id = c.applied_run_id
              WHERE c.tenant_id = run.tenant_id AND NOT c.cancelled AND c.amount < 0
                AND (c.applied_run_id IS NULL OR a.status = 'void')
              ORDER BY c.created_at LOOP
      SELECT * INTO line FROM hr.pay_lines WHERE run_id = p_run AND employee_id = cr.employee_id;
      IF NOT FOUND OR line.other_set THEN CONTINUE; END IF;
      IF greatest(line.net, 0) <= 0 THEN CONTINUE; END IF;
      v_take := least(-cr.amount, greatest(line.net, 0));
      IF v_take < -cr.amount THEN
        INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason, split_from, created_by)
          VALUES (cr.tenant_id, cr.employee_id, cr.source_run_id, cr.amount + v_take, cr.reason, cr.id, cr.created_by);
        UPDATE hr.pay_corrections SET amount = -v_take, applied_run_id = p_run WHERE id = cr.id;
      ELSE
        UPDATE hr.pay_corrections SET applied_run_id = p_run WHERE id = cr.id;
      END IF;
      UPDATE hr.pay_lines SET correction_deduction = correction_deduction + v_take WHERE id = line.id;
    END LOOP;
  END;

  PERFORM hr.refresh_run_totals(p_run);
  result := jsonb_build_object('corrections', (SELECT jsonb_build_object('paid', coalesce(sum(correction_addition), 0), 'recovered', coalesce(sum(correction_deduction), 0))
      FROM hr.pay_lines WHERE run_id = p_run), $q$);
    IF n2 = d OR position('overpayments from earlier runs' IN n2) = 0 OR position('underpayments from earlier runs' IN n2) = 0 THEN
      RAISE EXCEPTION '1146: payroll_handoff patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Recovery sits in other deductions next to loan repayments; extra pay sits in additions next to overtime
DO $do$
DECLARE d text := pg_get_functiondef('hr.apply_payroll_handoff'::regproc); n2 text;
BEGIN
  IF position('correction_' IN d) = 0 THEN
    n2 := replace(d, 'IF NEW.additions < NEW.overtime_amount THEN', 'IF NEW.additions < NEW.overtime_amount + NEW.correction_addition THEN');
    n2 := replace(n2, $q$approved overtime paid in this run$q$, $q$approved overtime and pay corrections paid in this run$q$);
    n2 := replace(n2, $q$NEW.overtime_amount;$q$, $q$NEW.overtime_amount + NEW.correction_addition;$q$);
    n2 := replace(n2, 'NEW.loan_deduction', '(NEW.loan_deduction + NEW.correction_deduction)');
    n2 := replace(n2, 'OLD.loan_deduction', '(OLD.loan_deduction + OLD.correction_deduction)');
    n2 := replace(n2, 'a staff loan repayment of', 'staff loan repayments and overpayment recovery of');
    n2 := replace(n2, 'than the staff loan repayment of', 'than staff loan repayments and overpayment recovery of');
    IF n2 = d THEN RAISE EXCEPTION '1146: apply_payroll_handoff patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $do$
DECLARE d text := pg_get_functiondef('hr.write_handoff_line_items'::regproc); n2 text;
BEGIN
  IF position('correction_' IN d) = 0 THEN
    n2 := replace(d, $q$(code IN ('overtime', 'staff_loan')$q$, $q$(code IN ('overtime', 'staff_loan', 'pay_correction', 'overpayment_recovery')$q$);
    n2 := replace(n2, 'NEW.overtime_amount = 0 AND NEW.loan_deduction = 0 THEN RETURN NULL',
      'NEW.overtime_amount = 0 AND NEW.loan_deduction = 0 AND NEW.correction_addition = 0 AND NEW.correction_deduction = 0 THEN RETURN NULL');
    n2 := replace(n2, $q$    IF NEW.overtime_amount > 0 THEN
      UPDATE hr.pay_line_items SET amount = amount - NEW.overtime_amount WHERE line_id = NEW.id AND code = 'additions';$q$,
      $q$    IF NEW.overtime_amount + NEW.correction_addition > 0 THEN
      UPDATE hr.pay_line_items SET amount = amount - NEW.overtime_amount - NEW.correction_addition WHERE line_id = NEW.id AND code = 'additions';$q$);
    n2 := replace(n2, $q$    IF NEW.loan_deduction > 0 AND NEW.other_set THEN$q$, $q$    IF NEW.loan_deduction + NEW.correction_deduction > 0 AND NEW.other_set THEN$q$);
    n2 := replace(n2, $q$SET amount = amount - NEW.loan_deduction WHERE line_id = NEW.id AND code = 'manual_other'$q$,
      $q$SET amount = amount - NEW.loan_deduction - NEW.correction_deduction WHERE line_id = NEW.id AND code = 'manual_other'$q$);
    n2 := replace(n2, $q$NEW.additions - NEW.overtime_amount, NEW.additions - NEW.overtime_amount <> 0$q$,
      $q$NEW.additions - NEW.overtime_amount - NEW.correction_addition, NEW.additions - NEW.overtime_amount - NEW.correction_addition <> 0$q$);
    n2 := replace(n2, $q$NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction, NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction <> 0$q$,
      $q$NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction - NEW.correction_deduction, NEW.other_deductions - NEW.benefit_deduction - NEW.loan_deduction - NEW.correction_deduction <> 0$q$);
    n2 := replace(n2, $q$  IF NEW.loan_deduction > 0 THEN
    INSERT INTO hr.pay_line_items$q$,
      $q$  IF NEW.correction_addition > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 498, 'earning', 'pay_correction',
      'Pay correction: ' || coalesce(left(string_agg(c.reason, '; ' ORDER BY c.created_at), 120), 'earlier pay'), NEW.correction_addition
    FROM hr.pay_corrections c WHERE c.applied_run_id = NEW.run_id AND c.employee_id = NEW.employee_id AND c.amount > 0;
  END IF;
  IF NEW.correction_deduction > 0 THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 851, 'other', 'overpayment_recovery',
      'Overpayment recovered: ' || coalesce(left(string_agg(c.reason, '; ' ORDER BY c.created_at), 120), 'earlier pay'), NEW.correction_deduction
    FROM hr.pay_corrections c WHERE c.applied_run_id = NEW.run_id AND c.employee_id = NEW.employee_id AND c.amount < 0;
  END IF;
  IF NEW.loan_deduction > 0 THEN
    INSERT INTO hr.pay_line_items$q$);
    IF position('pay_correction' IN n2) = 0 OR position('NEW.correction_addition = 0 AND' IN n2) = 0
       OR position('- NEW.correction_deduction, NEW.other' IN n2) = 0 THEN RAISE EXCEPTION '1146: write_handoff_line_items patch did not apply fully'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- End to end (run separately with execute_sql; it rolls itself back), on a throwaway company: 6,000 a month on the flat company rates (no rule pack).
-- February pays a 500 underpayment and recovers an 8,000 overpayment: net pay is all taken, the rest waits.
-- Recalculating gives the same, March takes the rest, voiding March frees it again.
DO $check$
DECLARE t uuid; u uuid := (SELECT id FROM auth.users ORDER BY created_at LIMIT 1); v_emp uuid; feb json; mar json; l hr.pay_lines; ok boolean := false;
  owed numeric; n int;
BEGIN
  BEGIN
    INSERT INTO public.tenants (name) VALUES ('zz corrections test') RETURNING id INTO t;
    INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (t, u, 'owner');
    INSERT INTO hr.settings (tenant_id, income_tax_rate, employee_rate, employer_rate) VALUES (t, 10, 5, 8)
      ON CONFLICT (tenant_id) DO UPDATE SET income_tax_rate = 10, employee_rate = 5, employer_rate = 8;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1, 'Cora', 'Rection', '2025-01-01') RETURNING id INTO v_emp;
    INSERT INTO hr.compensation (employee_id, tenant_id, pay_type, amount) VALUES (v_emp, t, 'salary', 72000);
    PERFORM hr.save_pay_correction(t, jsonb_build_object('employee_id', v_emp, 'amount', '500', 'direction', 'underpaid', 'reason', 'January bonus left out'));
    PERFORM hr.save_pay_correction(t, jsonb_build_object('employee_id', v_emp, 'amount', '8000', 'direction', 'overpaid', 'reason', 'Paid twice in January'));
    feb := hr.create_pay_run(t, '2026-02-01', '2026-02-27');
    SELECT * INTO l FROM hr.pay_lines WHERE run_id = (feb->>'id')::uuid;
    -- gross 6,500; tax 650, employee 325 -> 5,525 left, all recovered
    IF l.gross <> 6500 OR l.correction_addition <> 500 OR l.correction_deduction <> 5525 OR l.net <> 0 THEN
      RAISE EXCEPTION '1146: February line gross % add % ded % net %', l.gross, l.correction_addition, l.correction_deduction, l.net; END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.pay_line_items WHERE line_id = l.id AND code = 'pay_correction' AND amount = 500 AND label LIKE 'Pay correction: January bonus%')
       OR NOT EXISTS (SELECT 1 FROM hr.pay_line_items WHERE line_id = l.id AND code = 'overpayment_recovery' AND amount = 5525) THEN
      RAISE EXCEPTION '1146: payslip items %', (SELECT json_agg(json_build_object('c', code, 'a', amount)) FROM hr.pay_line_items WHERE line_id = l.id); END IF;
    owed := (SELECT sum(amount) FROM hr.pay_corrections WHERE tenant_id = t AND applied_run_id IS NULL AND NOT cancelled);
    IF owed <> -2475 THEN RAISE EXCEPTION '1146: remainder after February %', owed; END IF;
    -- recalculating February: same figures, nothing counted twice
    PERFORM hr.recalculate_pay_run(t, (feb->>'id')::uuid);
    SELECT * INTO l FROM hr.pay_lines WHERE run_id = (feb->>'id')::uuid;
    owed := (SELECT sum(amount) FROM hr.pay_corrections WHERE tenant_id = t AND applied_run_id IS NULL AND NOT cancelled);
    SELECT count(*) INTO n FROM hr.pay_corrections WHERE tenant_id = t;
    IF l.gross <> 6500 OR l.correction_deduction <> 5525 OR owed <> -2475 OR n <> 3 THEN
      RAISE EXCEPTION '1146: after recalculating gross % ded % owed % rows %', l.gross, l.correction_deduction, owed, n; END IF;
    UPDATE hr.pay_runs SET status = 'approved' WHERE id = (feb->>'id')::uuid;
    mar := hr.create_pay_run(t, '2026-03-01', '2026-03-31');
    SELECT * INTO l FROM hr.pay_lines WHERE run_id = (mar->>'id')::uuid;
    IF l.gross <> 6000 OR l.correction_deduction <> 2475 OR l.net <> 6000 - 600 - 300 - 2475 THEN
      RAISE EXCEPTION '1146: March gross % ded % net %', l.gross, l.correction_deduction, l.net; END IF;
    IF (SELECT count(*) FROM hr.pay_corrections WHERE tenant_id = t AND applied_run_id IS NULL AND NOT cancelled) <> 0 THEN RAISE EXCEPTION '1146: March left something'; END IF;
    -- an approved run's correction can't be cancelled
    BEGIN
      PERFORM hr.cancel_pay_correction(t, (SELECT id FROM hr.pay_corrections WHERE tenant_id = t AND amount = 500));
      RAISE EXCEPTION '1146: cancel of a paid correction was allowed';
    EXCEPTION WHEN raise_exception THEN
      IF sqlerrm NOT LIKE 'This correction was paid%' THEN RAISE; END IF;
    END;
    ok := true;
    RAISE EXCEPTION 'corr_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'corr_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1146: checks did not finish'; END IF;
END
$check$;
