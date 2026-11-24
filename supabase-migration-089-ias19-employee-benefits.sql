-- Run after supabase-migration-086.
-- IAS 19 employee benefits: defined benefit plans and end-of-service gratuity.
--   A plan register holds the assumptions (discount rate, salary growth). Once a year the actuary's figures
--   (or the simple projected unit credit estimate below) are entered as a valuation:
--     current service cost   Dr 6220 Employee Benefit Expense / Cr 2900 Employee Benefit Obligations
--     interest cost          Dr 7200 Interest Expense         / Cr 2900   (opening obligation x discount rate)
--     benefits paid          Dr 2900                          / Cr bank
--     remeasurement (OCI)    Dr 3300 Other Reserves / Cr 2900 for a loss, the reverse for a gain, so the
--                            closing obligation equals the actuarial closing figure.
--   An opening obligation can be brought in when the plan is created, against an account the user picks
--   (for example 2450 End of Service Provision, which HR payroll accrues, or retained earnings).
--   Corrections are reversals of the latest valuation, never edits.
-- HR tables are read only (hr.employees, hr.compensation, hr.payroll_profiles). Owners and admins write.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('2900', 'Employee Benefit Obligations', 'liability'), ('6220', 'Employee Benefit Expense', 'expense'),
  ('7200', 'Interest Expense', 'expense'), ('3300', 'Other Reserves', 'equity')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE TABLE accounting.benefit_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  plan_type TEXT NOT NULL CHECK (plan_type IN ('end_of_service', 'defined_benefit', 'other_long_term')),
  discount_rate NUMERIC(6, 3) NOT NULL CHECK (discount_rate BETWEEN 0 AND 50),
  salary_growth NUMERIC(6, 3) NOT NULL CHECK (salary_growth BETWEEN 0 AND 50),
  opening_obligation NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (opening_obligation >= 0),
  opening_date DATE NOT NULL,
  opening_entry_id UUID REFERENCES accounting.journal_entries(id),
  notes TEXT CHECK (length(notes) <= 1000),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_benefit_plans_tenant ON accounting.benefit_plans (tenant_id);

CREATE TABLE accounting.benefit_valuations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES accounting.benefit_plans(id) ON DELETE CASCADE,
  valuation_date DATE NOT NULL,
  discount_rate NUMERIC(6, 3) NOT NULL,
  opening NUMERIC(14, 2) NOT NULL,
  service_cost NUMERIC(14, 2) NOT NULL CHECK (service_cost >= 0),
  interest_cost NUMERIC(14, 2) NOT NULL CHECK (interest_cost >= 0),
  benefits_paid NUMERIC(14, 2) NOT NULL CHECK (benefits_paid >= 0),
  remeasurement NUMERIC(14, 2) NOT NULL,          -- positive = actuarial loss (obligation up), negative = gain
  closing NUMERIC(14, 2) NOT NULL CHECK (closing >= 0),
  cash_account_id UUID REFERENCES accounting.accounts(id),
  source TEXT NOT NULL CHECK (source IN ('actuary', 'estimate')),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  reversed BOOLEAN NOT NULL DEFAULT false,
  reversal_entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_benefit_valuations_plan ON accounting.benefit_valuations (plan_id);

ALTER TABLE accounting.benefit_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.benefit_valuations ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.benefit_plans FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.benefit_valuations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.benefit_plans, accounting.benefit_valuations TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.benefit_plans
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- The obligation carried forward: the latest live valuation's closing figure, else the plan's opening.
CREATE FUNCTION accounting.benefit_plan_obligation(p_plan uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT v.closing FROM accounting.benefit_valuations v WHERE v.plan_id = p_plan AND NOT v.reversed
    ORDER BY v.valuation_date DESC, v.created_at DESC LIMIT 1),
    (SELECT p.opening_obligation FROM accounting.benefit_plans p WHERE p.id = p_plan), 0);
$function$;

CREATE FUNCTION accounting.ensure_benefit_accounts(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false
  FROM (VALUES ('2900', 'Employee Benefit Obligations', 'liability'), ('6220', 'Employee Benefit Expense', 'expense'),
    ('7200', 'Interest Expense', 'expense'), ('3300', 'Other Reserves', 'equity')) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
END;
$function$;

CREATE FUNCTION accounting.create_benefit_plan(p_tenant uuid, p_name text, p_type text, p_discount_rate numeric,
  p_salary_growth numeric, p_opening numeric, p_opening_date date, p_opening_account uuid, p_notes text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_open NUMERIC := round(coalesce(p_opening, 0), 2);
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_benefit_accounts(p_tenant);
  IF nullif(trim(p_name), '') IS NULL THEN
    RAISE EXCEPTION 'Give the plan a name';
  END IF;
  IF p_type IS NULL OR p_type NOT IN ('end_of_service', 'defined_benefit', 'other_long_term') THEN
    RAISE EXCEPTION 'Choose the plan type';
  END IF;
  IF p_discount_rate IS NULL OR p_discount_rate < 0 OR p_discount_rate > 50 THEN
    RAISE EXCEPTION 'Enter a discount rate between 0%% and 50%%';
  END IF;
  IF p_salary_growth IS NULL OR p_salary_growth < 0 OR p_salary_growth > 50 THEN
    RAISE EXCEPTION 'Enter a salary growth rate between 0%% and 50%%';
  END IF;
  IF v_open < 0 THEN
    RAISE EXCEPTION 'The opening obligation cannot be negative';
  END IF;
  IF p_opening_date IS NULL OR p_opening_date > current_date THEN
    RAISE EXCEPTION 'Choose an opening date that is not in the future';
  END IF;
  IF v_open > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_opening_account AND tenant_id = p_tenant
      AND type IN ('liability', 'equity') AND is_active AND code <> '2900') THEN
    RAISE EXCEPTION 'Choose where the opening obligation comes from (for example End of Service Provision or Retained Earnings)';
  END IF;
  INSERT INTO accounting.benefit_plans (tenant_id, name, plan_type, discount_rate, salary_growth, opening_obligation, opening_date, notes, created_by)
    VALUES (p_tenant, trim(p_name), p_type, p_discount_rate, p_salary_growth, v_open, p_opening_date, nullif(trim(p_notes), ''), auth.uid())
    RETURNING id INTO v_id;
  IF v_open > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_opening_date, 'Employee benefit plan opening obligation: ' || trim(p_name),
      'employee_benefit', v_id, NULL, jsonb_build_array(
        jsonb_build_object('account_id', p_opening_account, 'debit', v_open),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2900'), 'credit', v_open)));
    UPDATE accounting.benefit_plans SET opening_entry_id = v_entry WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$function$;

-- Year-end valuation. p_interest NULL means opening x discount rate. The remeasurement is the plug that makes
-- the closing obligation equal the actuarial closing figure.
CREATE FUNCTION accounting.record_benefit_valuation(p_tenant uuid, p_plan uuid, p_date date, p_service_cost numeric,
  p_interest numeric, p_benefits_paid numeric, p_cash_account uuid, p_closing numeric, p_source text, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pl accounting.benefit_plans;
  v_last DATE;
  v_open NUMERIC;
  v_sc NUMERIC := round(coalesce(p_service_cost, 0), 2);
  v_ic NUMERIC;
  v_paid NUMERIC := round(coalesce(p_benefits_paid, 0), 2);
  v_close NUMERIC := round(p_closing, 2);
  v_rem NUMERIC;
  v_obl UUID;
  v_oci UUID;
  v_lines JSONB := '[]';
  v_entry UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_benefit_accounts(p_tenant);
  SELECT * INTO pl FROM accounting.benefit_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR pl.status <> 'active' THEN
    RAISE EXCEPTION 'Active benefit plan not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a valuation date that is not in the future';
  END IF;
  SELECT max(valuation_date) INTO v_last FROM accounting.benefit_valuations WHERE plan_id = p_plan AND NOT reversed;
  IF p_date <= coalesce(v_last, pl.opening_date) THEN
    RAISE EXCEPTION 'The valuation date must be after %', to_char(coalesce(v_last, pl.opening_date), 'DD Mon YYYY');
  END IF;
  IF v_sc < 0 OR v_paid < 0 OR coalesce(p_interest, 0) < 0 THEN
    RAISE EXCEPTION 'Service cost, interest cost and benefits paid cannot be negative';
  END IF;
  IF v_close IS NULL OR v_close < 0 THEN
    RAISE EXCEPTION 'Enter the closing obligation from the valuation';
  END IF;
  IF coalesce(p_source, '') NOT IN ('actuary', 'estimate') THEN
    RAISE EXCEPTION 'Say whether the figures come from an actuary or the estimate';
  END IF;
  IF v_paid > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the benefits were paid from';
  END IF;

  v_open := accounting.benefit_plan_obligation(p_plan);
  v_ic := round(coalesce(p_interest, v_open * pl.discount_rate / 100), 2);
  IF v_paid > v_open + v_sc + v_ic THEN
    RAISE EXCEPTION 'Benefits paid (%) are more than the obligation before remeasurement (%)', v_paid, v_open + v_sc + v_ic;
  END IF;
  v_rem := v_close - (v_open + v_sc + v_ic - v_paid);
  IF v_sc = 0 AND v_ic = 0 AND v_paid = 0 AND v_rem = 0 THEN
    RAISE EXCEPTION 'Nothing to post: every movement is zero';
  END IF;

  v_obl := accounting.account_by_code(p_tenant, '2900');
  v_oci := accounting.account_by_code(p_tenant, '3300');
  IF v_sc > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6220'), 'debit', v_sc),
      jsonb_build_object('account_id', v_obl, 'credit', v_sc));
  END IF;
  IF v_ic > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'debit', v_ic),
      jsonb_build_object('account_id', v_obl, 'credit', v_ic));
  END IF;
  IF v_paid > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_obl, 'debit', v_paid),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_paid));
  END IF;
  IF v_rem > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_oci, 'debit', v_rem),
      jsonb_build_object('account_id', v_obl, 'credit', v_rem));
  ELSIF v_rem < 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_obl, 'debit', -v_rem),
      jsonb_build_object('account_id', v_oci, 'credit', -v_rem));
  END IF;

  INSERT INTO accounting.benefit_valuations (tenant_id, plan_id, valuation_date, discount_rate, opening, service_cost, interest_cost,
      benefits_paid, remeasurement, closing, cash_account_id, source, note, created_by)
    VALUES (p_tenant, p_plan, p_date, pl.discount_rate, v_open, v_sc, v_ic, v_paid, v_rem, v_close,
      CASE WHEN v_paid > 0 THEN p_cash_account END, p_source, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'IAS 19 valuation: ' || pl.name || coalesce(' - ' || nullif(trim(p_note), ''), ''),
    'employee_benefit', v_id, NULL, v_lines);
  UPDATE accounting.benefit_valuations SET entry_id = v_entry WHERE id = v_id;
  RETURN v_id;
END;
$function$;

-- Reverse the latest live valuation of a plan (posts the mirror entry; the valuation is kept as reversed).
CREATE FUNCTION accounting.reverse_benefit_valuation(p_tenant uuid, p_valuation uuid, p_date date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v accounting.benefit_valuations;
  v_lines JSONB;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v FROM accounting.benefit_valuations WHERE id = p_valuation AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR v.reversed THEN
    RAISE EXCEPTION 'Valuation not found or already reversed';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.benefit_valuations WHERE plan_id = v.plan_id AND NOT reversed
      AND (valuation_date > v.valuation_date OR (valuation_date = v.valuation_date AND created_at > v.created_at))) THEN
    RAISE EXCEPTION 'Reverse the later valuations of this plan first';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < v.valuation_date THEN
    RAISE EXCEPTION 'Choose a reversal date on or after the valuation date and not in the future';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id,
      CASE WHEN l.debit > 0 THEN 'credit' ELSE 'debit' END, greatest(l.debit, l.credit)))
    INTO v_lines FROM accounting.journal_lines l WHERE l.entry_id = v.entry_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'Reversal of IAS 19 valuation dated ' || to_char(v.valuation_date, 'DD Mon YYYY'),
    'employee_benefit', v.id, v.entry_id, v_lines);
  UPDATE accounting.benefit_valuations SET reversed = true, reversal_entry_id = v_entry WHERE id = v.id;
  RETURN v_entry;
END;
$function$;

-- Simple projected unit credit estimate of an end-of-service obligation from HR data (read only).
--   monthly basic = payroll profile basic, else yearly salary / 12, else hourly rate x hours x 52 / 12
--   daily wage = monthly basic / 30
--   accrued benefit now      = years of service x days per year x daily wage
--   projected at exit        = accrued x (1 + salary growth)^years to exit
--   obligation (present value) = projected / (1 + discount rate)^years to exit
--   next year's service cost = days per year x daily wage, projected and discounted the same way
CREATE FUNCTION accounting.estimate_end_of_service(p_tenant uuid, p_plan uuid, p_days_per_year numeric,
  p_years_to_exit numeric, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pl accounting.benefit_plans;
  v_as_of DATE := coalesce(p_as_of, current_date);
  v_factor NUMERIC;
  v_rows JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pl FROM accounting.benefit_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Benefit plan not found';
  END IF;
  IF p_days_per_year IS NULL OR p_days_per_year <= 0 OR p_days_per_year > 365 THEN
    RAISE EXCEPTION 'Enter the days of wage earned per year of service (for example 21 or 30)';
  END IF;
  IF p_years_to_exit IS NULL OR p_years_to_exit < 0 OR p_years_to_exit > 50 THEN
    RAISE EXCEPTION 'Enter the expected years until employees leave (0 to 50)';
  END IF;
  v_factor := power(1 + pl.salary_growth / 100, p_years_to_exit) / power(1 + pl.discount_rate / 100, p_years_to_exit);

  WITH staff AS (
    SELECT e.id, trim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) AS name, e.start_date,
      round((v_as_of - e.start_date)::numeric / 365.25, 3) AS years,
      round(coalesce(pp.basic_monthly,
        CASE WHEN c.pay_type = 'salary' THEN c.amount / 12 WHEN c.pay_type = 'hourly' THEN c.amount * c.hours_per_week * 52 / 12 END, 0), 2) AS monthly
    FROM hr.employees e
    LEFT JOIN hr.payroll_profiles pp ON pp.employee_id = e.id
    LEFT JOIN hr.compensation c ON c.employee_id = e.id
    WHERE e.tenant_id = p_tenant AND e.start_date IS NOT NULL AND e.start_date <= v_as_of
      AND (e.end_date IS NULL OR e.end_date > v_as_of)
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('employee_id', s.id, 'name', s.name, 'start_date', s.start_date,
      'years', s.years, 'monthly_basic', s.monthly,
      'accrued', round(s.years * p_days_per_year * s.monthly / 30, 2),
      'obligation', round(s.years * p_days_per_year * s.monthly / 30 * v_factor, 2),
      'service_cost', round(p_days_per_year * s.monthly / 30 * v_factor, 2)) ORDER BY s.name), '[]')
    INTO v_rows FROM staff s;

  RETURN jsonb_build_object('as_of', v_as_of, 'days_per_year', p_days_per_year, 'years_to_exit', p_years_to_exit,
    'discount_rate', pl.discount_rate, 'salary_growth', pl.salary_growth, 'factor', round(v_factor, 6),
    'employees', v_rows,
    'accrued', coalesce((SELECT sum((r->>'accrued')::numeric) FROM jsonb_array_elements(v_rows) r), 0),
    'obligation', coalesce((SELECT sum((r->>'obligation')::numeric) FROM jsonb_array_elements(v_rows) r), 0),
    'service_cost', coalesce((SELECT sum((r->>'service_cost')::numeric) FROM jsonb_array_elements(v_rows) r), 0));
END;
$function$;

CREATE FUNCTION accounting.employee_benefits_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'plan_type', p.plan_type, 'discount_rate', p.discount_rate, 'salary_growth', p.salary_growth,
        'opening_obligation', p.opening_obligation, 'opening_date', p.opening_date, 'notes', p.notes, 'status', p.status,
        'obligation', accounting.benefit_plan_obligation(p.id),
        'valuations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'date', v.valuation_date, 'discount_rate', v.discount_rate,
            'opening', v.opening, 'service_cost', v.service_cost, 'interest_cost', v.interest_cost, 'benefits_paid', v.benefits_paid,
            'remeasurement', v.remeasurement, 'closing', v.closing, 'source', v.source, 'note', v.note, 'reversed', v.reversed)
          ORDER BY v.valuation_date DESC, v.created_at DESC) FROM accounting.benefit_valuations v WHERE v.plan_id = p.id), '[]')
      ) ORDER BY p.status, p.created_at) FROM accounting.benefit_plans p WHERE p.tenant_id = p_tenant), '[]'),
    'ledger_obligation', -coalesce(accounting.account_balance_at(p_tenant, '2900', current_date), 0),
    'hr_provision', -coalesce(accounting.account_balance_at(p_tenant, '2450', current_date), 0),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'source_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('liability', 'equity') AND a.is_active AND a.code <> '2900'), '[]'),
    'default_source', coalesce(accounting.account_by_code(p_tenant, '2450'), accounting.account_by_code(p_tenant, '3100'))
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.benefit_plan_obligation(uuid), accounting.ensure_benefit_accounts(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.create_benefit_plan(uuid, text, text, numeric, numeric, numeric, date, uuid, text),
  accounting.record_benefit_valuation(uuid, uuid, date, numeric, numeric, numeric, uuid, numeric, text, text),
  accounting.reverse_benefit_valuation(uuid, uuid, date),
  accounting.estimate_end_of_service(uuid, uuid, numeric, numeric, date),
  accounting.employee_benefits_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.create_benefit_plan(uuid, text, text, numeric, numeric, numeric, date, uuid, text),
  accounting.record_benefit_valuation(uuid, uuid, date, numeric, numeric, numeric, uuid, numeric, text, text),
  accounting.reverse_benefit_valuation(uuid, uuid, date),
  accounting.estimate_end_of_service(uuid, uuid, numeric, numeric, date),
  accounting.employee_benefits_overview(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
