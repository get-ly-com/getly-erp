-- 808: Approved benefit enrolments flow into draft pay runs.
-- Employee cost is taken from pay as an "other deduction", company cost is added to employer contributions,
-- and each plan shows as its own line on the payslip. Runs after hr.apply_rule_pack (BEFORE) and
-- hr.write_line_items (AFTER) because triggers of the same timing fire in name order.
-- Costs: 'fixed' plans are a monthly amount (one pay period); 'percent' plans are a % of gross pay.
-- Hand-entered other deductions / employer contributions (other_set / employer_set) are left alone.

ALTER TABLE hr.pay_lines
  ADD COLUMN IF NOT EXISTS benefit_deduction NUMERIC NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS benefit_employer NUMERIC NOT NULL DEFAULT 0;

-- Approved enrolments covering any part of the pay period, with this person's cost for the period
CREATE OR REPLACE FUNCTION hr.benefit_costs(p_tenant UUID, p_employee UUID, p_start DATE, p_end DATE, p_gross NUMERIC)
RETURNS TABLE (plan_name TEXT, tier TEXT, employee_amount NUMERIC, employer_amount NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT b.name, e.tier,
    round(CASE WHEN e.cost_basis = 'percent' THEN coalesce(p_gross, 0) * coalesce(e.employee_cost, 0) / 100 ELSE coalesce(e.employee_cost, 0) END, 2),
    round(CASE WHEN e.cost_basis = 'percent' THEN coalesce(p_gross, 0) * coalesce(e.employer_cost, 0) / 100 ELSE coalesce(e.employer_cost, 0) END, 2)
  FROM comp.enrollments e JOIN comp.benefit_plans b ON b.id = e.plan_id
  WHERE e.tenant_id = p_tenant AND e.employee_id = p_employee AND e.status = 'approved'
    AND coalesce(e.coverage_start, p_start) <= p_end AND (e.coverage_end IS NULL OR e.coverage_end >= p_start)
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION hr.benefit_costs(UUID, UUID, DATE, DATE, NUMERIC) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.apply_benefit_deductions()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  run hr.pay_runs;
  v_emp NUMERIC := 0;
  v_er NUMERIC := 0;
  base_other NUMERIC;
  base_er NUMERIC;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = NEW.run_id;
  IF run.status IS DISTINCT FROM 'draft' THEN RETURN NEW; END IF;

  -- Strip last time's benefit amounts if the earlier steps kept the old figure instead of recalculating it
  base_other := NEW.other_deductions;
  base_er := NEW.employer_contributions;
  IF TG_OP = 'UPDATE' THEN
    IF NEW.other_deductions = OLD.other_deductions THEN base_other := NEW.other_deductions - OLD.benefit_deduction; END IF;
    IF NEW.employer_contributions = OLD.employer_contributions THEN base_er := NEW.employer_contributions - OLD.benefit_employer; END IF;
  END IF;

  SELECT coalesce(sum(employee_amount), 0), coalesce(sum(employer_amount), 0) INTO v_emp, v_er
    FROM hr.benefit_costs(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.gross);

  IF NOT NEW.other_set THEN
    -- Never take pay below zero
    v_emp := least(v_emp, greatest(NEW.gross - NEW.income_tax - NEW.employee_contributions - greatest(base_other, 0), 0));
    NEW.other_deductions := greatest(base_other, 0) + v_emp;
    NEW.benefit_deduction := v_emp;
  ELSE
    NEW.benefit_deduction := 0;
  END IF;
  IF NOT NEW.employer_set THEN
    NEW.employer_contributions := greatest(base_er, 0) + v_er;
    NEW.benefit_employer := v_er;
  ELSE
    NEW.benefit_employer := 0;
  END IF;
  NEW.net := NEW.gross - NEW.income_tax - NEW.employee_contributions - NEW.other_deductions;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION hr.write_benefit_line_items()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  run hr.pay_runs;
  v_full NUMERIC;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = NEW.run_id;
  IF run.status IS DISTINCT FROM 'draft' THEN RETURN NULL; END IF;
  DELETE FROM hr.pay_line_items WHERE line_id = NEW.id AND code LIKE 'benefit%';
  IF NOT NEW.other_set THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 800 + n, 'other', 'benefit',
      'Benefit: ' || plan_name || coalesce(' (' || tier || ')', ''), employee_amount
    FROM hr.benefit_costs(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.gross) WITH ORDINALITY AS t(plan_name, tier, employee_amount, employer_amount, n)
    WHERE employee_amount <> 0;
    SELECT coalesce(sum(employee_amount), 0) INTO v_full FROM hr.benefit_costs(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.gross);
    IF NEW.benefit_deduction < v_full THEN
      INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
      VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 849, 'other', 'benefit_trimmed',
        'Benefit cost trimmed so pay is not below zero', NEW.benefit_deduction - v_full);
    END IF;
  END IF;
  IF NOT NEW.employer_set THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 860 + n, 'employer', 'benefit_employer',
      'Company pays: ' || plan_name || coalesce(' (' || tier || ')', ''), employer_amount
    FROM hr.benefit_costs(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.gross) WITH ORDINALITY AS t(plan_name, tier, employee_amount, employer_amount, n)
    WHERE employer_amount <> 0;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS benefit_deductions ON hr.pay_lines;
CREATE TRIGGER benefit_deductions BEFORE INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.apply_benefit_deductions();
DROP TRIGGER IF EXISTS zz_benefit_line_items ON hr.pay_lines;
CREATE TRIGGER zz_benefit_line_items AFTER INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.write_benefit_line_items();
