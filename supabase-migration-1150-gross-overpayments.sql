-- 1150: Overpayments of gross pay put tax right too.
-- A correction for an overpayment now says whether gross pay or take-home pay was too high (basis):
--   gross: the gross amount is taken back from take-home pay (as in 1146) AND counts as negative pay in the year to date
--          (hr.payroll_ytd), so countries that work tax out on the year so far (UK, China, Malaysia, Thailand, Turkey,
--          Indonesia in December) refund the extra tax in the next payslip by themselves; the year-end statement shows
--          the lower pay. Elsewhere tax for the year is not reworked and the statement says so.
--   net:   only take-home pay was too high (a deduction was missed): taken back from take-home pay, no tax effect.
-- Underpayments stay as they were: paid as extra gross pay and taxed.

ALTER TABLE hr.pay_corrections ADD COLUMN IF NOT EXISTS basis text NOT NULL DEFAULT 'net' CHECK (basis IN ('gross', 'net'));
UPDATE hr.pay_corrections SET basis = 'gross' WHERE amount > 0 AND basis <> 'gross';

DO $do$
DECLARE d text := pg_get_functiondef('hr.save_pay_correction(uuid,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('basis' IN d) = 0 THEN
    n2 := replace(d, $q$  INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason)
    VALUES (p_tenant, v_emp, v_run, v_amt, v_reason) RETURNING id INTO v_id;$q$,
      $q$  IF coalesce(p_data->>'basis', 'gross') NOT IN ('gross', 'net') THEN RAISE EXCEPTION 'Say whether gross pay or take-home pay was wrong'; END IF;
  INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason, basis)
    VALUES (p_tenant, v_emp, v_run, v_amt, v_reason, CASE WHEN v_amt > 0 THEN 'gross' ELSE coalesce(p_data->>'basis', 'gross') END) RETURNING id INTO v_id;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1150: save_pay_correction patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- part-recovered remainders keep the basis
DO $do$
DECLARE d text := pg_get_functiondef('hr.payroll_handoff'::regproc); n2 text;
BEGIN
  IF position('reason, split_from, created_by, basis' IN d) = 0 THEN
    n2 := replace(d, $q$INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason, split_from, created_by)
          VALUES (cr.tenant_id, cr.employee_id, cr.source_run_id, cr.amount + v_take, cr.reason, cr.id, cr.created_by);$q$,
      $q$INSERT INTO hr.pay_corrections (tenant_id, employee_id, source_run_id, amount, reason, split_from, created_by, basis)
          VALUES (cr.tenant_id, cr.employee_id, cr.source_run_id, cr.amount + v_take, cr.reason, cr.id, cr.created_by, cr.basis);$q$);
    IF n2 = d THEN RAISE EXCEPTION '1150: payroll_handoff patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

CREATE OR REPLACE FUNCTION hr.payroll_ytd(p_employee uuid, p_from date, p_before date)
RETURNS TABLE(gross numeric, tax numeric, social numeric, periods int)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT sum(g), sum(t), sum(s), sum(n)::int FROM (
    SELECT coalesce(sum(l.gross), 0) g, coalesce(sum(l.income_tax), 0) t, coalesce(sum(l.employee_contributions), 0) s, count(*) n
    FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
    WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid')
      AND r.period_end >= p_from AND r.period_start < p_before
    UNION ALL
    SELECT coalesce(sum(o.gross), 0), coalesce(sum(o.tax), 0), coalesce(sum(o.social), 0), coalesce(sum(o.periods), 0)
    FROM hr.payroll_openings o
    WHERE o.employee_id = p_employee AND o.as_of >= p_from AND o.as_of < p_before
    UNION ALL
    -- 1150: gross overpayments taken back in approved runs count as negative pay
    SELECT coalesce(sum(c.amount), 0), 0, 0, 0
    FROM hr.pay_corrections c JOIN hr.pay_runs r ON r.id = c.applied_run_id
    WHERE c.employee_id = p_employee AND c.basis = 'gross' AND c.amount < 0 AND NOT c.cancelled AND r.status IN ('approved', 'paid')
      AND r.period_end >= p_from AND r.period_start < p_before) x $$;

-- Year-end statements: pay in this employment is after gross overpayments taken back
DO $do$
DECLARE d text := pg_get_functiondef('hr.year_end_core(uuid,uuid,date,boolean)'::regprocedure); n2 text;
BEGIN
  IF position('overpaid_gross' IN d) = 0 THEN
    n2 := replace(d, $q$    INTO cur FROM pg_temp._ye_lines;$q$,
      $q$    INTO cur FROM pg_temp._ye_lines;
  cur := (cur::jsonb || (SELECT jsonb_build_object('overpaid_gross', coalesce(-sum(c.amount), 0), 'gross', (cur->>'gross')::numeric + coalesce(sum(c.amount), 0))
      FROM hr.pay_corrections c JOIN hr.pay_runs r ON r.id = c.applied_run_id
      WHERE c.employee_id = p_employee AND c.basis = 'gross' AND c.amount < 0 AND NOT c.cancelled AND r.status IN ('approved', 'paid')
        AND r.period_end BETWEEN b.year_start AND b.year_end))::json;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1150: year_end_core patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- The list says which kind
DO $do$
DECLARE d text := pg_get_functiondef('hr.pay_corrections_list(uuid)'::regprocedure); n2 text;
BEGIN
  IF position('''basis''' IN d) = 0 THEN
    n2 := replace(d, $q$'amount', c.amount, 'reason', c.reason,$q$, $q$'amount', c.amount, 'basis', c.basis, 'reason', c.reason,$q$);
    IF n2 = d THEN RAISE EXCEPTION '1150: pay_corrections_list patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;
