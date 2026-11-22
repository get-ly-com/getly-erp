-- 975: Pay run files carry the split that Oman and Qatar WPS files need.
-- Oman's CBO salary file wants net = basic + extra income - deductions - social security deductions, and Qatar's
-- MoLSA/QCB SIF wants net = basic + extra income - deductions with a reason code for deductions. Each line now also
-- returns its unpaid leave amount, additions, overtime hours and amount, income tax, employee social insurance,
-- other deductions, loan repayments, and transport and other allowances.

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.pay_run_files(uuid,uuid)'::regprocedure);
BEGIN
  IF position('''employee_contributions''' IN def) = 0 THEN
    def := replace(def,
      E'''gross'', l.gross, ''deductions'', l.income_tax + l.employee_contributions + l.other_deductions, ''net'', l.net,',
      E'''gross'', l.gross, ''deductions'', l.income_tax + l.employee_contributions + l.other_deductions, ''net'', l.net,\n'
      || E'        ''transport'', coalesce((SELECT sum(amount) FROM hr.pay_line_items i WHERE i.line_id = l.id AND i.code = ''transport''), 0),\n'
      || E'        ''other_allowance'', coalesce((SELECT sum(amount) FROM hr.pay_line_items i WHERE i.line_id = l.id AND i.code = ''other_allowance''), 0),\n'
      || E'        ''unpaid_amount'', coalesce(l.unpaid_deduction, 0), ''additions'', coalesce(l.additions, 0),\n'
      || E'        ''overtime_hours'', coalesce(l.overtime_hours, 0), ''overtime_amount'', coalesce(l.overtime_amount, 0),\n'
      || E'        ''income_tax'', coalesce(l.income_tax, 0), ''employee_contributions'', coalesce(l.employee_contributions, 0),\n'
      || E'        ''other_deductions'', coalesce(l.other_deductions, 0), ''loan_deduction'', coalesce(l.loan_deduction, 0),');
    IF position('''employee_contributions''' IN def) = 0 THEN
      RAISE EXCEPTION '975: could not patch hr.pay_run_files';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;
