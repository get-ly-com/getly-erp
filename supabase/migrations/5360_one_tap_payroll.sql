-- 5360 One-Tap Payroll (wave 7, pain: "payroll takes days and staff complain about mistakes")
-- Pay runs, attendance, overtime, loans, payslips and bank files already exist. Missing was the part around them:
--   hr.payroll_ready(p_tenant, p_month)            what will go wrong before you run: no salary, no bank account,
--                                                  no way to send a payslip, unapproved hours, pending overtime and leave
--   hr.one_tap_pay_run(p_tenant, p_month, p_pay)   creates the run, pulls approved attendance hours, and shows whose
--                                                  net pay moved more than 10% against the last run, so mistakes are seen
--   hr.send_payslips(p_tenant, p_run, p_channels)  sends every employee a link to their payslip by email and/or
--                                                  WhatsApp once the run is approved. The amount is never in the message.

CREATE OR REPLACE FUNCTION hr.payroll_ready(p_tenant uuid, p_month date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET client_min_messages TO warning AS $$
DECLARE
  v_start date := date_trunc('month', coalesce(p_month, current_date))::date;
  v_end date := (date_trunc('month', coalesce(p_month, current_date)) + interval '1 month - 1 day')::date;
  v_issues jsonb := '[]';
  v_emp int;
  v_run jsonb;
  v_prev jsonb;
BEGIN
  PERFORM hr.require_payroll(p_tenant);

  CREATE TEMP TABLE IF NOT EXISTS pr_emp (id uuid, name text, salary numeric, iban text, email text, phone text) ON COMMIT DROP;
  DELETE FROM pr_emp;
  INSERT INTO pr_emp
  SELECT e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')),
         coalesce(p.basic_monthly, 0) + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowance, 0),
         nullif(btrim(coalesce(to_jsonb(p)->>'iban', to_jsonb(p)->>'iban_enc', '')), ''), nullif(btrim(coalesce(e.email, '')), ''), nullif(btrim(coalesce(e.phone, '')), '')
  FROM hr.employees e LEFT JOIN hr.payroll_profiles p ON p.employee_id = e.id
  WHERE e.tenant_id = p_tenant AND e.start_date IS NOT NULL AND e.start_date <= v_end AND (e.end_date IS NULL OR e.end_date >= v_start);
  SELECT count(*) INTO v_emp FROM pr_emp;

  v_issues := v_issues
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'no_salary', 'blocking', true, 'count', count(*),
          'label', count(*) || CASE WHEN count(*) = 1 THEN ' person has' ELSE ' people have' END || ' no salary set, so they would be paid nothing',
          'names', (array_agg(name ORDER BY name))[1:8], 'link', '/dashboard/hr')) ELSE '[]' END FROM pr_emp WHERE salary <= 0)
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'no_bank', 'blocking', false, 'count', count(*),
          'label', count(*) || CASE WHEN count(*) = 1 THEN ' person has' ELSE ' people have' END || ' no bank account, so they won''t be in the bank file',
          'names', (array_agg(name ORDER BY name))[1:8], 'link', '/dashboard/hr')) ELSE '[]' END FROM pr_emp WHERE iban IS NULL AND salary > 0)
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'no_contact', 'blocking', false, 'count', count(*),
          'label', count(*) || CASE WHEN count(*) = 1 THEN ' person has' ELSE ' people have' END || ' no email or phone, so their payslip can''t be sent',
          'names', (array_agg(name ORDER BY name))[1:8], 'link', '/dashboard/hr')) ELSE '[]' END FROM pr_emp WHERE email IS NULL AND phone IS NULL)
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'hours_unapproved', 'blocking', false, 'count', count(*),
          'label', count(*) || ' attendance day' || CASE WHEN count(*) = 1 THEN ' is' ELSE 's are' END || ' not approved yet, so those hours won''t be paid',
          'link', '/dashboard/hr/attendance')) ELSE '[]' END
        FROM hr.attendance a WHERE a.tenant_id = p_tenant AND a.work_date BETWEEN v_start AND v_end AND a.approved_at IS NULL)
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'overtime_pending', 'blocking', false, 'count', count(*),
          'label', count(*) || ' overtime request' || CASE WHEN count(*) = 1 THEN ' is' ELSE 's are' END || ' waiting for a decision',
          'link', '/dashboard/hr/overtime')) ELSE '[]' END
        FROM hr.overtime_requests o WHERE o.tenant_id = p_tenant AND o.status = 'submitted' AND o.work_date <= v_end)
    || (SELECT CASE WHEN count(*) > 0 THEN jsonb_build_array(jsonb_build_object('key', 'leave_pending', 'blocking', false, 'count', count(*),
          'label', count(*) || ' leave request' || CASE WHEN count(*) = 1 THEN ' is' ELSE 's are' END || ' still pending in this month; unpaid leave may change pay',
          'link', '/dashboard/hr/requests')) ELSE '[]' END
        FROM hr.leave_requests l WHERE l.tenant_id = p_tenant AND l.status = 'pending' AND l.start_date <= v_end AND l.end_date >= v_start);

  SELECT jsonb_build_object('id', r.id, 'run_number', r.run_number, 'status', r.status, 'net', r.net, 'pay_date', r.pay_date) INTO v_run
  FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status <> 'void' AND r.period_start = v_start LIMIT 1;
  SELECT jsonb_build_object('id', r.id, 'period_start', r.period_start, 'net', r.net, 'pay_date', r.pay_date) INTO v_prev
  FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status IN ('approved', 'paid') AND r.period_start < v_start
  ORDER BY r.period_start DESC LIMIT 1;

  RETURN jsonb_build_object(
    'month', v_start, 'month_end', v_end, 'employees', v_emp, 'run', v_run, 'previous', v_prev,
    'country', hr.payroll_confidence(p_tenant),
    'ready', v_emp > 0 AND v_run IS NULL AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_issues) x WHERE (x->>'blocking')::boolean),
    'issues', v_issues);
END $$;

CREATE OR REPLACE FUNCTION hr.one_tap_pay_run(p_tenant uuid, p_month date, p_pay_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r json; v_run uuid; v_prev uuid; v_hours boolean := false; v_changes jsonb; t hr.pay_runs;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  r := hr.create_pay_run(p_tenant, p_month, p_pay_date);
  v_run := (r->>'id')::uuid;

  IF EXISTS (SELECT 1 FROM hr.attendance a JOIN hr.pay_lines l ON l.employee_id = a.employee_id AND l.run_id = v_run
             WHERE a.tenant_id = p_tenant AND a.approved_at IS NOT NULL
               AND a.work_date BETWEEN (r->>'period_start')::date AND (r->>'period_end')::date) THEN
    PERFORM hr.use_attendance_hours(p_tenant, v_run);
    v_hours := true;
  END IF;

  SELECT * INTO t FROM hr.pay_runs WHERE id = v_run;
  SELECT id INTO v_prev FROM hr.pay_runs
   WHERE tenant_id = p_tenant AND status IN ('approved', 'paid') AND period_start < t.period_start
   ORDER BY period_start DESC LIMIT 1;

  -- Who moved: net up or down more than 10%, new to payroll, or gone since last run
  SELECT coalesce(jsonb_agg(x ORDER BY abs(coalesce((x->>'change')::numeric, 0)) DESC), '[]') INTO v_changes FROM (
    SELECT jsonb_build_object(
      'employee_id', coalesce(n.employee_id, o.employee_id),
      'name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')),
      'previous', o.net, 'now', n.net, 'change', coalesce(n.net, 0) - coalesce(o.net, 0),
      'why', CASE WHEN o.employee_id IS NULL THEN 'New this month'
                  WHEN n.employee_id IS NULL THEN 'Not paid this month'
                  ELSE concat_ws(', ',
                    CASE WHEN coalesce(n.overtime_amount, 0) <> coalesce(o.overtime_amount, 0) THEN 'overtime' END,
                    CASE WHEN coalesce(n.unpaid_deduction, 0) <> coalesce(o.unpaid_deduction, 0) THEN 'unpaid days' END,
                    CASE WHEN coalesce(n.loan_deduction, 0) <> coalesce(o.loan_deduction, 0) THEN 'loan repayment' END,
                    CASE WHEN coalesce(n.base_pay, 0) <> coalesce(o.base_pay, 0) THEN 'base pay' END,
                    CASE WHEN coalesce(n.additions, 0) <> coalesce(o.additions, 0) THEN 'additions' END) END) AS x
    FROM (SELECT * FROM hr.pay_lines WHERE run_id = v_run) n
    FULL JOIN (SELECT * FROM hr.pay_lines WHERE run_id = v_prev) o ON o.employee_id = n.employee_id
    LEFT JOIN hr.employees e ON e.id = coalesce(n.employee_id, o.employee_id)
    WHERE v_prev IS NOT NULL AND (o.employee_id IS NULL OR n.employee_id IS NULL
       OR abs(coalesce(n.net, 0) - coalesce(o.net, 0)) > 0.10 * greatest(abs(coalesce(o.net, 0)), 1))
  ) s;

  RETURN jsonb_build_object('run_id', v_run, 'run_number', t.run_number, 'status', t.status,
    'period_start', t.period_start, 'pay_date', t.pay_date,
    'people', (SELECT count(*) FROM hr.pay_lines WHERE run_id = v_run),
    'gross', t.gross, 'deductions', t.deductions, 'employer_costs', t.employer_costs, 'net', t.net,
    'used_attendance', v_hours, 'compared_with', v_prev, 'changes', v_changes);
END $$;

CREATE OR REPLACE FUNCTION hr.send_payslips(p_tenant uuid, p_run uuid, p_channels text[] DEFAULT ARRAY['email'])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t hr.pay_runs; l record; v_sent int := 0; v_again int := 0; v_none int := 0; v_month text; v_link text; v_any boolean; v_id uuid;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF p_channels IS NULL OR NOT (p_channels <@ ARRAY['email', 'whatsapp']) OR cardinality(p_channels) = 0 THEN
    RAISE EXCEPTION 'Choose email, WhatsApp or both';
  END IF;
  SELECT * INTO t FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pay run not found'; END IF;
  IF t.status NOT IN ('approved', 'paid') THEN RAISE EXCEPTION 'Approve the pay run before sending payslips'; END IF;
  v_month := to_char(t.period_start, 'FMMonth YYYY');

  FOR l IN SELECT pl.id, e.first_name, nullif(btrim(coalesce(e.email, '')), '') AS email, nullif(btrim(coalesce(e.phone, '')), '') AS phone
           FROM hr.pay_lines pl JOIN hr.employees e ON e.id = pl.employee_id WHERE pl.run_id = p_run LOOP
    v_link := accounting.app_url() || '/dashboard/hr/payslip/' || l.id;
    v_any := false;
    IF 'email' = ANY (p_channels) AND l.email IS NOT NULL THEN
      v_any := true;
      v_id := core.msg_queue(p_tenant, NULL, 'payslip_ready', 'email', l.email, l.first_name,
        'Your payslip for ' || v_month,
        'Hi ' || coalesce(l.first_name, '') || ',' || E'\n\n' || 'Your payslip for ' || v_month || ' is ready. Pay date: '
          || to_char(t.pay_date, 'FMDD Mon YYYY') || '.' || E'\n\n' || 'Sign in to see it: ' || v_link || E'\n\n'
          || 'If you can''t sign in, ask your manager for a copy.',
        NULL, NULL, NULL, 'hr.pay_lines', l.id::text, 'payslip-email:' || l.id);
      IF v_id IS NULL THEN v_again := v_again + 1; ELSE v_sent := v_sent + 1; END IF;
    END IF;
    IF 'whatsapp' = ANY (p_channels) AND l.phone IS NOT NULL THEN
      v_any := true;
      v_id := core.msg_queue(p_tenant, NULL, 'payslip_ready', 'whatsapp', l.phone, l.first_name, NULL,
        'Your payslip for ' || v_month || ' is ready (pay date ' || to_char(t.pay_date, 'FMDD Mon') || '). See it: ' || v_link,
        NULL, NULL, NULL, 'hr.pay_lines', l.id::text, 'payslip-wa:' || l.id);
      IF v_id IS NULL THEN v_again := v_again + 1; ELSE v_sent := v_sent + 1; END IF;
    END IF;
    IF NOT v_any THEN v_none := v_none + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('sent', v_sent, 'already_sent', v_again, 'no_contact', v_none);
END $$;

REVOKE ALL ON FUNCTION hr.payroll_ready(uuid, date), hr.one_tap_pay_run(uuid, date, date), hr.send_payslips(uuid, uuid, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.payroll_ready(uuid, date), hr.one_tap_pay_run(uuid, date, date), hr.send_payslips(uuid, uuid, text[]) TO authenticated;
