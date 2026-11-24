-- 484: My Work also shows the person's latest payslip (approved or paid runs only).

CREATE OR REPLACE FUNCTION hr.my_work(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  emp hr.employees;
BEGIN
  emp := hr.my_employee(p_tenant);
  IF emp.id IS NULL THEN
    RETURN jsonb_build_object('employee', false);
  END IF;
  RETURN jsonb_build_object(
    'employee', true,
    'leave_pending', (SELECT count(*) FROM hr.leave_requests WHERE tenant_id = p_tenant AND employee_id = emp.id AND status = 'pending'),
    'next_leave', (SELECT jsonb_build_object('start', start_date, 'end', end_date, 'days', days)
                   FROM hr.leave_requests WHERE tenant_id = p_tenant AND employee_id = emp.id AND status = 'approved' AND end_date >= current_date
                   ORDER BY start_date LIMIT 1),
    'claims_pending', (SELECT count(*) FROM hr.expense_claims WHERE tenant_id = p_tenant AND employee_id = emp.id AND status IN ('submitted', 'pending')),
    'claims_pending_amount', (SELECT coalesce(sum(amount), 0) FROM hr.expense_claims WHERE tenant_id = p_tenant AND employee_id = emp.id AND status IN ('submitted', 'pending')),
    'claims_to_be_paid', (SELECT count(*) FROM hr.expense_claims WHERE tenant_id = p_tenant AND employee_id = emp.id AND status = 'approved' AND paid_on IS NULL),
    -- latest payslip from an approved or paid run (same rule as the People page)
    'last_payslip', (SELECT jsonb_build_object('id', l.id, 'period', to_char(r.period_start, 'YYYY-MM'), 'pay_date', r.pay_date, 'net', l.net)
                     FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
                     WHERE l.employee_id = emp.id AND r.status IN ('approved', 'paid') ORDER BY r.period_start DESC LIMIT 1)
  );
END;
$function$;

REVOKE ALL ON FUNCTION hr.my_work(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.my_work(uuid) TO authenticated;
