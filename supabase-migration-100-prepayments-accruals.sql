-- Run after supabase-migration-096 (source types 'prepayment', 'prepayment_release', 'accrual', 'accrual_reversal').
-- Prepayments: a cost paid in advance is held in 1250 Prepayments and released to expense straight-line
--   month by month (rounding on the last month).
--   Recording: Dr 1250 / Cr bank (paid now), or Dr 1250 / Cr the expense account a posted bill already charged
--   (reclass from the bill). Release: Dr expense / Cr 1250 for each month ending on or before the chosen date.
--   Cancel writes off whatever is still unreleased to the expense account.
-- Accruals: a cost incurred but not yet billed at a period end. Dr expense / Cr 2550 Accrued Expenses on the
--   period end, reversed automatically the next day (Dr 2550 / Cr expense) so the real bill lands normally.
--   Monthly templates create one accrual per month end. Everything posts through accounting.insert_entry
--   (balanced, lock-date aware).

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES
  ('1250', 'Prepayments', 'asset'),
  ('2550', 'Accrued Expenses', 'liability')
) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.prepayment_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('1250', 'Prepayments', 'asset'),
    ('2550', 'Accrued Expenses', 'liability')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

CREATE TABLE accounting.prepayments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0 AND amount < 1e10),
  start_date DATE NOT NULL,
  months INTEGER NOT NULL CHECK (months BETWEEN 1 AND 600),
  expense_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  cash_account_id UUID REFERENCES accounting.accounts(id),
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed', 'cancelled')),
  written_off NUMERIC(14, 2) NOT NULL DEFAULT 0,
  cancelled_on DATE,
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_prepayments_tenant ON accounting.prepayments (tenant_id);

CREATE TABLE accounting.prepayment_periods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prepayment_id UUID NOT NULL REFERENCES accounting.prepayments(id) ON DELETE CASCADE,
  period_no INTEGER NOT NULL,
  period_end DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  UNIQUE (prepayment_id, period_no)
);
CREATE INDEX idx_prepayment_periods_due ON accounting.prepayment_periods (tenant_id, period_end) WHERE entry_id IS NULL;

CREATE TABLE accounting.accrual_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0 AND amount < 1e10),
  expense_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  start_month DATE NOT NULL,           -- first day of the first month accrued
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_accrual_templates_tenant ON accounting.accrual_templates (tenant_id);

CREATE TABLE accounting.accruals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  template_id UUID REFERENCES accounting.accrual_templates(id) ON DELETE SET NULL,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0 AND amount < 1e10),
  accrual_date DATE NOT NULL,
  reversal_date DATE NOT NULL,
  expense_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  reversal_entry_id UUID REFERENCES accounting.journal_entries(id),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (template_id, accrual_date)
);
CREATE INDEX idx_accruals_tenant ON accounting.accruals (tenant_id, accrual_date);

ALTER TABLE accounting.prepayments ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.prepayment_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.accrual_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.accruals ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.prepayments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.prepayment_periods FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.accrual_templates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.accruals FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.prepayments, accounting.prepayment_periods, accounting.accrual_templates, accounting.accruals
  TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.prepayments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.accruals
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ---------------------------------------------------------------- prepayments

-- p_cash_account: paid now from this bank account. p_bill: reclass from a posted bill instead (exactly one of the two).
CREATE FUNCTION accounting.create_prepayment(p_tenant uuid, p_name text, p_amount numeric, p_start date, p_months integer,
  p_expense_account uuid, p_cash_account uuid, p_bill uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_amt NUMERIC := round(p_amount, 2);
  v_each NUMERIC;
  v_done NUMERIC := 0;
  v_cur NUMERIC;
  v_billed NUMERIC;
  v_used NUMERIC;
  v_credit UUID;
  i INTEGER;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Enter the amount paid in advance';
  END IF;
  IF p_start IS NULL THEN
    RAISE EXCEPTION 'Choose the date the cover starts';
  END IF;
  IF p_months IS NULL OR p_months < 1 OR p_months > 600 THEN
    RAISE EXCEPTION 'Spread the cost over 1 to 600 months';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense_account AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose the expense account the cost is released to';
  END IF;
  IF (p_cash_account IS NULL) = (p_bill IS NULL) THEN
    RAISE EXCEPTION 'Choose either the bank account it was paid from or the bill it came on';
  END IF;
  IF p_cash_account IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
      RAISE EXCEPTION 'Choose the bank account it was paid from';
    END IF;
    v_credit := p_cash_account;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Bill not found';
    END IF;
    SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_billed
      FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id
      WHERE e.tenant_id = p_tenant AND e.source_type = 'bill' AND e.source_id = p_bill AND l.account_id = p_expense_account;
    SELECT coalesce(sum(amount - written_off), 0) INTO v_used FROM accounting.prepayments
      WHERE tenant_id = p_tenant AND bill_id = p_bill AND expense_account_id = p_expense_account AND status <> 'cancelled';
    IF v_billed - v_used < v_amt THEN
      RAISE EXCEPTION 'That bill only charged % to this expense account that is not already a prepayment', v_billed - v_used;
    END IF;
    v_credit := p_expense_account;
  END IF;
  PERFORM accounting.prepayment_accounts(p_tenant);

  INSERT INTO accounting.prepayments (tenant_id, name, amount, start_date, months, expense_account_id, cash_account_id,
      bill_id, note, created_by)
    VALUES (p_tenant, trim(p_name), v_amt, p_start, p_months, p_expense_account, p_cash_account, p_bill,
      nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;

  v_each := round(v_amt / p_months, 2);
  FOR i IN 1..p_months LOOP
    v_cur := CASE WHEN i = p_months THEN v_amt - v_done ELSE v_each END;
    v_done := v_done + v_cur;
    INSERT INTO accounting.prepayment_periods (tenant_id, prepayment_id, period_no, period_end, amount)
      VALUES (p_tenant, v_id, i, ((p_start + make_interval(months => i))::date - 1), v_cur);
  END LOOP;

  PERFORM accounting.insert_entry(p_tenant, p_start,
    CASE WHEN p_bill IS NULL THEN 'Prepayment: ' ELSE 'Prepayment reclass from bill: ' END || trim(p_name),
    'prepayment', v_id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1250'), 'debit', v_amt),
      jsonb_build_object('account_id', v_credit, 'credit', v_amt)));
  RETURN v_id;
END;
$function$;

-- Releases every month ending on or before p_through. Already-posted months are skipped, so it is safe to rerun.
CREATE FUNCTION accounting.release_prepayments(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  p RECORD;
  n INTEGER := 0;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > current_date THEN
    RAISE EXCEPTION 'Choose a date that has passed';
  END IF;
  FOR p IN
    SELECT pp.*, pr.name, pr.months, pr.expense_account_id FROM accounting.prepayment_periods pp
    JOIN accounting.prepayments pr ON pr.id = pp.prepayment_id
    WHERE pp.tenant_id = p_tenant AND pp.entry_id IS NULL AND pp.period_end <= p_through AND pr.status = 'active'
    ORDER BY pp.period_end, pp.period_no
    FOR UPDATE OF pp
  LOOP
    v_entry := accounting.insert_entry(p_tenant, p.period_end, p.name || ' - month ' || p.period_no || ' of ' || p.months,
      'prepayment_release', p.id, NULL, jsonb_build_array(
        jsonb_build_object('account_id', p.expense_account_id, 'debit', p.amount),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1250'), 'credit', p.amount)));
    UPDATE accounting.prepayment_periods SET entry_id = v_entry WHERE id = p.id;
    n := n + 1;
  END LOOP;
  UPDATE accounting.prepayments pr SET status = 'completed'
    WHERE pr.tenant_id = p_tenant AND pr.status = 'active'
      AND NOT EXISTS (SELECT 1 FROM accounting.prepayment_periods pp WHERE pp.prepayment_id = pr.id AND pp.entry_id IS NULL);
  RETURN n;
END;
$function$;

-- Stops the schedule and writes off whatever is still unreleased to the expense account on p_date.
CREATE FUNCTION accounting.cancel_prepayment(p_tenant uuid, p_prepayment uuid, p_date date)
 RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pr RECORD;
  v_left NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM accounting.prepayments WHERE id = p_prepayment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Prepayment not found';
  END IF;
  IF pr.status <> 'active' THEN
    RAISE EXCEPTION 'This prepayment is already %', pr.status;
  END IF;
  IF p_date IS NULL OR p_date < pr.start_date THEN
    RAISE EXCEPTION 'Choose a write-off date on or after the start date';
  END IF;
  SELECT coalesce(sum(amount), 0) INTO v_left FROM accounting.prepayment_periods
    WHERE prepayment_id = p_prepayment AND entry_id IS NULL;
  IF v_left > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, p_date, 'Prepayment written off: ' || pr.name, 'prepayment_release', pr.id, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', pr.expense_account_id, 'debit', v_left),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1250'), 'credit', v_left)));
  END IF;
  UPDATE accounting.prepayments SET status = 'cancelled', written_off = v_left, cancelled_on = p_date WHERE id = pr.id;
  RETURN v_left;
END;
$function$;

-- A prepayment entered by mistake can be removed until its first month is released.
CREATE FUNCTION accounting.delete_prepayment(p_tenant uuid, p_prepayment uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.prepayment_periods WHERE prepayment_id = p_prepayment AND entry_id IS NOT NULL)
     OR EXISTS (SELECT 1 FROM accounting.prepayments WHERE id = p_prepayment AND status = 'cancelled') THEN
    RAISE EXCEPTION 'This prepayment already has released months, so cancel it instead';
  END IF;
  PERFORM accounting.sync_entry(p_tenant, 'prepayment', p_prepayment, current_date, NULL, NULL);
  DELETE FROM accounting.prepayments WHERE id = p_prepayment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Prepayment not found';
  END IF;
END;
$function$;

-- ---------------------------------------------------------------- accruals

-- Internal: posts one accrual on p_date and its reversal on p_date + 1.
CREATE FUNCTION accounting.post_accrual(p_tenant uuid, p_template uuid, p_name text, p_amount numeric, p_date date,
  p_expense_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_entry UUID;
  v_rev UUID;
  v_amt NUMERIC := round(p_amount, 2);
  liab UUID;
BEGIN
  PERFORM accounting.prepayment_accounts(p_tenant);
  liab := accounting.account_by_code(p_tenant, '2550');
  INSERT INTO accounting.accruals (tenant_id, template_id, name, amount, accrual_date, reversal_date, expense_account_id,
      note, created_by)
    VALUES (p_tenant, p_template, trim(p_name), v_amt, p_date, p_date + 1, p_expense_account, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'Accrual: ' || trim(p_name), 'accrual', v_id, NULL, jsonb_build_array(
    jsonb_build_object('account_id', p_expense_account, 'debit', v_amt),
    jsonb_build_object('account_id', liab, 'credit', v_amt)));
  v_rev := accounting.insert_entry(p_tenant, p_date + 1, 'Accrual reversed: ' || trim(p_name), 'accrual_reversal', v_id, v_entry,
    jsonb_build_array(
      jsonb_build_object('account_id', liab, 'debit', v_amt),
      jsonb_build_object('account_id', p_expense_account, 'credit', v_amt)));
  UPDATE accounting.accruals SET entry_id = v_entry, reversal_entry_id = v_rev WHERE id = v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.create_accrual(p_tenant uuid, p_name text, p_amount numeric, p_date date,
  p_expense_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_amount IS NULL OR round(p_amount, 2) <= 0 THEN
    RAISE EXCEPTION 'Enter the amount to accrue';
  END IF;
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'Choose the period end date';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense_account AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose the expense account';
  END IF;
  RETURN accounting.post_accrual(p_tenant, NULL, p_name, p_amount, p_date, p_expense_account, p_note);
END;
$function$;

CREATE FUNCTION accounting.create_accrual_template(p_tenant uuid, p_name text, p_amount numeric, p_expense_account uuid,
  p_start_month date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_amount IS NULL OR round(p_amount, 2) <= 0 THEN
    RAISE EXCEPTION 'Enter the monthly amount to accrue';
  END IF;
  IF p_start_month IS NULL THEN
    RAISE EXCEPTION 'Choose the first month';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense_account AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose the expense account';
  END IF;
  INSERT INTO accounting.accrual_templates (tenant_id, name, amount, expense_account_id, start_month, created_by)
    VALUES (p_tenant, trim(p_name), round(p_amount, 2), p_expense_account, date_trunc('month', p_start_month)::date, auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.set_accrual_template_active(p_tenant uuid, p_template uuid, p_active boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.accrual_templates SET active = coalesce(p_active, false) WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recurring accrual not found';
  END IF;
END;
$function$;

-- Creates the accrual for every month end from each active template's first month through p_through
-- (which may be up to the end of the current month). Months already accrued are skipped.
CREATE FUNCTION accounting.run_accrual_templates(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  t RECORD;
  m DATE;
  n INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > (date_trunc('month', current_date) + interval '1 month - 1 day')::date THEN
    RAISE EXCEPTION 'Choose a date no later than the end of this month';
  END IF;
  FOR t IN SELECT * FROM accounting.accrual_templates WHERE tenant_id = p_tenant AND active ORDER BY created_at FOR UPDATE LOOP
    m := (t.start_month + interval '1 month - 1 day')::date;
    WHILE m <= p_through LOOP
      IF NOT EXISTS (SELECT 1 FROM accounting.accruals WHERE template_id = t.id AND accrual_date = m) THEN
        PERFORM accounting.post_accrual(p_tenant, t.id, t.name || ' - ' || to_char(m, 'Mon YYYY'), t.amount, m,
          t.expense_account_id, NULL);
        n := n + 1;
      END IF;
      m := (date_trunc('month', m) + interval '2 months - 1 day')::date;
    END LOOP;
  END LOOP;
  RETURN n;
END;
$function$;

-- ---------------------------------------------------------------- overview

CREATE FUNCTION accounting.prepayments_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a1250 UUID := accounting.account_by_code(p_tenant, '1250');
  a2550 UUID := accounting.account_by_code(p_tenant, '2550');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'prepayments', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'amount', p.amount, 'start_date', p.start_date, 'months', p.months,
        'end_date', (p.start_date + make_interval(months => p.months) - interval '1 day')::date,
        'expense_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = p.expense_account_id),
        'source', CASE WHEN p.bill_id IS NOT NULL THEN 'Bill ' || coalesce((SELECT b.bill_number FROM accounting.bills b WHERE b.id = p.bill_id), '')
          ELSE (SELECT a.name FROM accounting.accounts a WHERE a.id = p.cash_account_id) END,
        'status', p.status, 'written_off', p.written_off, 'cancelled_on', p.cancelled_on, 'note', p.note,
        'released', (SELECT coalesce(sum(pp.amount), 0) FROM accounting.prepayment_periods pp WHERE pp.prepayment_id = p.id AND pp.entry_id IS NOT NULL),
        'remaining', CASE WHEN p.status = 'cancelled' THEN 0 ELSE
          (SELECT coalesce(sum(pp.amount), 0) FROM accounting.prepayment_periods pp WHERE pp.prepayment_id = p.id AND pp.entry_id IS NULL) END,
        'posted_months', (SELECT count(*) FROM accounting.prepayment_periods pp WHERE pp.prepayment_id = p.id AND pp.entry_id IS NOT NULL),
        'due_months', CASE WHEN p.status = 'active' THEN (SELECT count(*) FROM accounting.prepayment_periods pp
          WHERE pp.prepayment_id = p.id AND pp.entry_id IS NULL AND pp.period_end <= current_date) ELSE 0 END,
        'schedule', (SELECT jsonb_agg(jsonb_build_object('period_no', pp.period_no, 'period_end', pp.period_end,
          'amount', pp.amount, 'posted', pp.entry_id IS NOT NULL) ORDER BY pp.period_no)
          FROM accounting.prepayment_periods pp WHERE pp.prepayment_id = p.id)
      ) ORDER BY p.status, p.start_date DESC) FROM accounting.prepayments p WHERE p.tenant_id = p_tenant), '[]'),
    'upcoming', coalesce((SELECT jsonb_agg(x ORDER BY x->>'period_end') FROM (
        SELECT jsonb_build_object('name', p.name, 'period_no', pp.period_no, 'period_end', pp.period_end, 'amount', pp.amount,
          'overdue', pp.period_end <= current_date) x
        FROM accounting.prepayment_periods pp JOIN accounting.prepayments p ON p.id = pp.prepayment_id
        WHERE pp.tenant_id = p_tenant AND p.status = 'active' AND pp.entry_id IS NULL
          AND pp.period_end <= (current_date + interval '3 months')::date
        ORDER BY pp.period_end LIMIT 50) s), '[]'),
    'accruals', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'amount', c.amount, 'accrual_date', c.accrual_date, 'reversal_date', c.reversal_date,
        'template_id', c.template_id, 'note', c.note,
        'expense_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = c.expense_account_id),
        'status', CASE WHEN c.reversal_entry_id IS NULL THEN 'accrued'
          WHEN c.reversal_date > current_date THEN 'reverses ' || to_char(c.reversal_date, 'YYYY-MM-DD') ELSE 'reversed' END
      ) ORDER BY c.accrual_date DESC, c.created_at DESC)
      FROM (SELECT * FROM accounting.accruals WHERE tenant_id = p_tenant ORDER BY accrual_date DESC LIMIT 200) c), '[]'),
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'amount', t.amount, 'start_month', t.start_month, 'active', t.active,
        'expense_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = t.expense_account_id),
        'last_accrued', (SELECT max(c.accrual_date) FROM accounting.accruals c WHERE c.template_id = t.id)
      ) ORDER BY t.active DESC, t.name) FROM accounting.accrual_templates t WHERE t.tenant_id = p_tenant), '[]'),
    'balance_1250', coalesce((SELECT sum(l.debit - l.credit) FROM accounting.journal_lines l
      JOIN accounting.journal_entries e ON e.id = l.entry_id
      WHERE l.tenant_id = p_tenant AND l.account_id = a1250 AND e.entry_date <= current_date), 0),
    'balance_2550', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l
      JOIN accounting.journal_entries e ON e.id = l.entry_id
      WHERE l.tenant_id = p_tenant AND l.account_id = a2550 AND e.entry_date <= current_date), 0),
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type = 'expense' AND a.is_active), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'bills', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id,
        'name', coalesce(b.bill_number, 'Bill') || ' · ' || to_char(b.bill_date, 'YYYY-MM-DD') || ' · ' || b.subtotal) ORDER BY b.bill_date DESC)
      FROM (SELECT * FROM accounting.bills b WHERE b.tenant_id = p_tenant
        AND EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.source_type = 'bill' AND e.source_id = b.id)
        ORDER BY b.bill_date DESC LIMIT 100) b), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.prepayment_accounts(uuid),
  accounting.post_accrual(uuid, uuid, text, numeric, date, uuid, text)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION
  accounting.create_prepayment(uuid, text, numeric, date, integer, uuid, uuid, uuid, text),
  accounting.release_prepayments(uuid, date), accounting.cancel_prepayment(uuid, uuid, date),
  accounting.delete_prepayment(uuid, uuid), accounting.create_accrual(uuid, text, numeric, date, uuid, text),
  accounting.create_accrual_template(uuid, text, numeric, uuid, date),
  accounting.set_accrual_template_active(uuid, uuid, boolean), accounting.run_accrual_templates(uuid, date),
  accounting.prepayments_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.create_prepayment(uuid, text, numeric, date, integer, uuid, uuid, uuid, text),
  accounting.release_prepayments(uuid, date), accounting.cancel_prepayment(uuid, uuid, date),
  accounting.delete_prepayment(uuid, uuid), accounting.create_accrual(uuid, text, numeric, date, uuid, text),
  accounting.create_accrual_template(uuid, text, numeric, uuid, date),
  accounting.set_accrual_template_active(uuid, uuid, boolean), accounting.run_accrual_templates(uuid, date),
  accounting.prepayments_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
