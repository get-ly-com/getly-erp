-- 843: Staff loans and salary advances (/saas/hr/loans). Assigned as item 828 in the round 5 brief.
-- Not the same as two things that already exist, and neither is changed here:
--   accounting.loans (/saas/accounting/loans) is lending to customers and members (Loans Receivable 1220).
--   spend.advances (/saas/spend/advances) is cash handed out for expenses, cleared by expense claims (Employee Advances 1160).
-- A staff loan is money lent to an employee and recovered from their pay in instalments.
--
-- A loan: employee, type (salary advance, loan, other), amount, issue date, a flat annual interest rate (0 by default),
-- either a number of instalments or a fixed instalment amount, the first deduction month, purpose, approver, status,
-- payment method and reference, and whether to recover what is left from the final pay if the person leaves.
-- Statuses: requested -> approved -> active (money paid out) -> settled; or written off; or cancelled (declined or withdrawn).
-- Interest is flat: amount x rate / 12 x months, spread evenly over the instalments. Every instalment is split into
-- principal and interest so the books get each part right.
-- The schedule: one instalment per month. HR can skip a month (that instalment and every later unpaid one move a month
-- on), take a repayment by bank or cash, settle early (optionally waiving the interest not yet due), or write off what is left.
-- Members see only their own loans and can ask for a salary advance. HR (owner, admin, or anyone Access lets manage HR)
-- sees everyone, records any type, approves, pays out and manages the schedule. Nobody approves their own loan except an
-- owner or admin.
--
-- Books (accounting.sync_entry, the existing journal RPC; nothing posts when the company has no bank or cash account):
--   pay out             Dr 1165 Staff Loans Receivable           / Cr the bank or cash account          source hr_loan_issue
--   repayment by bank   Dr bank or cash                          / Cr 1165 (principal), 4200 Interest Income (interest)
--                                                                                                        source hr_loan_repayment
--   payroll deduction   Dr 2400 Payroll Liabilities              / Cr 1165 (principal), 4200 (interest)  source hr_loan_payroll
--                       posted once per pay run when the run is approved, because payroll credits every "other deduction"
--                       to 2400 on approval. Removed again if the run is voided or the deductions are released.
--   write-off           Dr 6225 Staff Loans Written Off           / Cr 1165 (principal left)              source hr_loan_write_off
-- 1165, 4200 and 6225 are created on first use with hr.ensure_account, like payroll does for 6220 and 2450.
--
-- Payroll hand-off (no payroll RPC or page is changed here):
--   hr.loans_for_payroll(p_tenant, p_from, p_to)                  instalments due up to p_to, per employee (everything left
--                                                                  for leavers flagged "recover from final pay")
--   hr.loans_mark_deducted(p_tenant, p_instalment_ids, p_pay_run)  marks them deducted in that pay run
--   hr.loans_release_run(p_tenant, p_pay_run)                     puts a run's instalments back to due
-- A trigger on hr.pay_runs status (new, does not change any payroll function) posts the 2400 -> 1165 entry when a run is
-- approved and undoes it when a run is voided; it never blocks payroll (errors become warnings and are retried later).
-- Instalments in a deleted draft run go back to due automatically (the foreign key clears and a trigger resets them).

CREATE TABLE IF NOT EXISTS hr.staff_loans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_number int NOT NULL,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE RESTRICT,
  kind text NOT NULL DEFAULT 'loan' CHECK (kind IN ('salary_advance', 'loan', 'other')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0 AND amount < 1e10),
  issue_date date NOT NULL,
  interest_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (interest_rate >= 0 AND interest_rate <= 100),
  plan text NOT NULL DEFAULT 'count' CHECK (plan IN ('count', 'amount')),
  instalments int CHECK (instalments BETWEEN 1 AND 120),
  instalment_amount numeric(14,2) CHECK (instalment_amount > 0),
  first_month date NOT NULL CHECK (first_month = date_trunc('month', first_month)::date),
  total_interest numeric(14,2) NOT NULL DEFAULT 0,
  purpose text NOT NULL CHECK (btrim(purpose) <> ''),
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'approved', 'active', 'settled', 'written_off', 'cancelled')),
  requested_by uuid DEFAULT auth.uid(),
  requested_at timestamptz NOT NULL DEFAULT now(),
  approver_id uuid,
  approved_at timestamptz,
  decision_note text,
  payment_method text CHECK (payment_method IN ('bank_transfer', 'cash', 'cheque', 'other')),
  payment_reference text,
  paid_from uuid REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  books boolean NOT NULL DEFAULT false,
  issued_at timestamptz,
  issued_by uuid,
  recover_from_final_pay boolean NOT NULL DEFAULT true,
  settled_at timestamptz,
  written_off_at timestamptz,
  written_off_by uuid,
  written_off_amount numeric(14,2),
  write_off_reason text,
  cancelled_at timestamptz,
  cancelled_by uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, loan_number),
  CHECK ((plan = 'count' AND instalments IS NOT NULL) OR (plan = 'amount' AND instalment_amount IS NOT NULL)),
  CHECK (status NOT IN ('approved', 'active', 'settled', 'written_off') OR approved_at IS NOT NULL),
  CHECK (status NOT IN ('active', 'settled', 'written_off') OR issued_at IS NOT NULL),
  CHECK (status <> 'written_off' OR written_off_at IS NOT NULL),
  CHECK (status <> 'cancelled' OR cancelled_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS staff_loans_tenant_idx ON hr.staff_loans (tenant_id, status);
CREATE INDEX IF NOT EXISTS staff_loans_employee_idx ON hr.staff_loans (employee_id);
CREATE INDEX IF NOT EXISTS staff_loans_paid_from_idx ON hr.staff_loans (paid_from) WHERE paid_from IS NOT NULL;

CREATE TABLE IF NOT EXISTS hr.staff_loan_instalments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_id uuid NOT NULL REFERENCES hr.staff_loans(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  seq int NOT NULL CHECK (seq BETWEEN 1 AND 120),
  due_month date NOT NULL CHECK (due_month = date_trunc('month', due_month)::date),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  principal numeric(14,2) NOT NULL CHECK (principal >= 0),
  interest numeric(14,2) NOT NULL DEFAULT 0 CHECK (interest >= 0),
  paid_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
  status text NOT NULL DEFAULT 'due' CHECK (status IN ('due', 'deducted', 'paid', 'written_off', 'cancelled')),
  pay_run_id uuid REFERENCES hr.pay_runs(id) ON DELETE SET NULL,
  deducted_amount numeric(14,2),
  deducted_at timestamptz,
  deducted_by uuid,
  paid_at timestamptz,
  skipped int NOT NULL DEFAULT 0,
  UNIQUE (loan_id, seq),
  CHECK (amount = principal + interest),
  CHECK (paid_amount <= amount),
  CHECK (status <> 'deducted' OR (pay_run_id IS NOT NULL AND deducted_amount IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS staff_loan_instalments_due_idx ON hr.staff_loan_instalments (tenant_id, status, due_month);
CREATE INDEX IF NOT EXISTS staff_loan_instalments_employee_idx ON hr.staff_loan_instalments (employee_id);
CREATE INDEX IF NOT EXISTS staff_loan_instalments_run_idx ON hr.staff_loan_instalments (pay_run_id) WHERE pay_run_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS hr.staff_loan_repayments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_id uuid NOT NULL REFERENCES hr.staff_loans(id) ON DELETE CASCADE,
  kind text NOT NULL DEFAULT 'repayment' CHECK (kind IN ('repayment', 'settlement')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  principal numeric(14,2) NOT NULL DEFAULT 0,
  interest numeric(14,2) NOT NULL DEFAULT 0,
  waived_interest numeric(14,2) NOT NULL DEFAULT 0,
  paid_on date NOT NULL,
  method text NOT NULL CHECK (method IN ('bank_transfer', 'cash', 'cheque', 'other')),
  reference text,
  account_id uuid REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  allocations jsonb NOT NULL DEFAULT '[]'::jsonb,
  note text,
  is_void boolean NOT NULL DEFAULT false,
  voided_at timestamptz,
  voided_by uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS staff_loan_repayments_loan_idx ON hr.staff_loan_repayments (loan_id);
CREATE INDEX IF NOT EXISTS staff_loan_repayments_tenant_idx ON hr.staff_loan_repayments (tenant_id);
CREATE INDEX IF NOT EXISTS staff_loan_repayments_account_idx ON hr.staff_loan_repayments (account_id) WHERE account_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS hr.staff_loan_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_id uuid NOT NULL REFERENCES hr.staff_loans(id) ON DELETE CASCADE,
  action text NOT NULL,
  note text,
  amount numeric(14,2),
  actor uuid DEFAULT auth.uid(),
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS staff_loan_events_loan_idx ON hr.staff_loan_events (loan_id, at);
CREATE INDEX IF NOT EXISTS staff_loan_events_tenant_idx ON hr.staff_loan_events (tenant_id);

-- Allow the four journal sources, keeping whatever other migrations have added to the list
DO $$
DECLARE v_def text; v_list text[]; v_new text[] := ARRAY['hr_loan_issue', 'hr_loan_payroll', 'hr_loan_repayment', 'hr_loan_write_off'];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'accounting.journal_entries'::regclass AND conname = 'journal_entries_source_type_check';
  v_list := (regexp_match(v_def, '''(\{[^}]*\})''::text\[\]'))[1]::text[];
  IF NOT (v_new <@ v_list) THEN
    v_list := array(SELECT DISTINCT x FROM unnest(v_list || v_new) x ORDER BY x);
    ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
    EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_list);
  END IF;
END $$;

ALTER TABLE hr.staff_loans ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.staff_loan_instalments ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.staff_loan_repayments ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.staff_loan_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.staff_loans, hr.staff_loan_instalments, hr.staff_loan_repayments, hr.staff_loan_events FROM anon, authenticated;

-- ============================================================ helpers

-- 'hr' sees and manages every loan; 'staff' sees their own and asks for salary advances
CREATE OR REPLACE FUNCTION hr.loan_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'hr'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'hr'; END IF;
  RETURN 'staff';
END $$;

-- The first date the books are open on or after p_date
CREATE OR REPLACE FUNCTION hr.loan_open_date(p_tenant uuid, p_date date)
RETURNS date LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT greatest(coalesce(p_date, current_date), coalesce((SELECT s.lock_date + 1 FROM accounting.settings s WHERE s.tenant_id = p_tenant), coalesce(p_date, current_date)));
$$;

-- Does the company keep books here (at least one active bank or cash account)
CREATE OR REPLACE FUNCTION hr.loan_has_books(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active);
$$;

-- A month's pay from compensation (salary / 12, or hourly x hours x 52 / 12). NULL when not set.
CREATE OR REPLACE FUNCTION hr.loan_monthly_pay(p_employee uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN c.amount > 0 AND coalesce(c.pay_type, 'salary') = 'salary' THEN round(c.amount / 12, 2)
    WHEN c.amount > 0 THEN round(c.amount * coalesce(c.hours_per_week, 40) * 52 / 12, 2) END
  FROM hr.compensation c WHERE c.employee_id = p_employee;
$$;

CREATE OR REPLACE FUNCTION hr.loan_log(p_loan uuid, p_action text, p_note text DEFAULT NULL, p_amount numeric DEFAULT NULL)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO hr.staff_loan_events (tenant_id, loan_id, action, note, amount)
  SELECT l.tenant_id, l.id, p_action, nullif(btrim(left(coalesce(p_note, ''), 1000)), ''), p_amount FROM hr.staff_loans l WHERE l.id = p_loan;
$$;

-- Build the schedule from the loan's terms (only while nothing has been paid). Flat interest. Returns the instalment count.
CREATE OR REPLACE FUNCTION hr.loan_build(p_loan uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l hr.staff_loans; r numeric; n int; v_int numeric; total numeric; inst numeric; i int;
  amt numeric; pr numeric; cum_amt numeric := 0; cum_pr_prev numeric := 0; cum_pr numeric;
BEGIN
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan;
  IF EXISTS (SELECT 1 FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND (status <> 'due' OR paid_amount > 0)) THEN
    RAISE EXCEPTION 'Part of this loan has been repaid, so its schedule can no longer be rebuilt';
  END IF;
  r := l.interest_rate / 1200;
  IF l.plan = 'count' THEN
    n := l.instalments;
    v_int := round(l.amount * r * n, 2);
    total := l.amount + v_int;
    inst := round(total / n, 2);
    IF inst < 0.01 OR inst * (n - 1) >= total THEN RAISE EXCEPTION 'The amount is too small for % instalments. Use fewer', n; END IF;
  ELSE
    inst := l.instalment_amount;
    IF inst <= round(l.amount * r, 2) THEN
      RAISE EXCEPTION 'The instalment must be more than the monthly interest of %', round(l.amount * r, 2);
    END IF;
    n := ceil(l.amount / (inst - l.amount * r))::int;
    IF n > 120 THEN RAISE EXCEPTION 'At that instalment it would take % months to repay. Raise it so the loan is repaid within 120 months', n; END IF;
    n := greatest(n, 1);
    v_int := round(l.amount * r * n, 2);
    total := l.amount + v_int;
    WHILE n > 1 AND inst * (n - 1) >= total LOOP
      n := n - 1; v_int := round(l.amount * r * n, 2); total := l.amount + v_int;
    END LOOP;
    IF inst > total THEN inst := total; END IF;
  END IF;

  DELETE FROM hr.staff_loan_instalments WHERE loan_id = p_loan;
  FOR i IN 1..n LOOP
    amt := CASE WHEN i < n THEN inst ELSE total - inst * (n - 1) END;
    cum_amt := cum_amt + amt;
    cum_pr := CASE WHEN i < n THEN round(cum_amt * l.amount / total, 2) ELSE l.amount END;
    pr := least(greatest(cum_pr - cum_pr_prev, 0), amt);
    cum_pr_prev := cum_pr_prev + pr;
    INSERT INTO hr.staff_loan_instalments (tenant_id, loan_id, employee_id, seq, due_month, amount, principal, interest)
      VALUES (l.tenant_id, l.id, l.employee_id, i, (l.first_month + make_interval(months => i - 1))::date, amt, pr, amt - pr);
  END LOOP;
  UPDATE hr.staff_loans SET total_interest = v_int WHERE id = p_loan;
  RETURN n;
END $$;

-- Where a loan stands: scheduled, recovered (repaid by bank or cash, or deducted in an approved or paid run), waiting in
-- a draft pay run, outstanding (still to recover, including what sits in a draft run), due this month, overdue.
CREATE OR REPLACE FUNCTION hr.loan_state(p_loan uuid, p_month date DEFAULT NULL)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH m AS (SELECT date_trunc('month', coalesce(p_month, current_date))::date AS month),
  x AS (
    SELECT i.*, p.status AS run_status, p.run_number,
      CASE WHEN i.status = 'due' THEN i.amount - i.paid_amount
        WHEN i.status = 'deducted' AND coalesce(p.status, 'draft') = 'draft' THEN i.deducted_amount ELSE 0 END AS open_amt,
      CASE WHEN i.status = 'deducted' AND p.status IN ('approved', 'paid') THEN i.deducted_amount ELSE 0 END AS run_done
    FROM hr.staff_loan_instalments i LEFT JOIN hr.pay_runs p ON p.id = i.pay_run_id WHERE i.loan_id = p_loan)
  SELECT jsonb_build_object(
    'scheduled', coalesce(sum(x.amount) FILTER (WHERE x.status <> 'cancelled'), 0),
    'recovered', coalesce(sum(x.paid_amount), 0) + coalesce(sum(x.run_done), 0),
    'in_draft_run', coalesce(sum(x.open_amt) FILTER (WHERE x.status = 'deducted'), 0),
    'outstanding', coalesce(sum(x.open_amt), 0),
    'principal_outstanding', coalesce(sum(round(x.open_amt * x.principal / x.amount, 2)), 0),
    'due_now', coalesce(sum(x.amount - x.paid_amount) FILTER (WHERE x.status = 'due' AND x.due_month = m.month), 0),
    'overdue', coalesce(sum(x.amount - x.paid_amount) FILTER (WHERE x.status = 'due' AND x.due_month < m.month), 0),
    'overdue_count', count(*) FILTER (WHERE x.status = 'due' AND x.due_month < m.month),
    'next_due', min(x.due_month) FILTER (WHERE x.status = 'due'),
    'last_due', max(x.due_month) FILTER (WHERE x.status NOT IN ('cancelled', 'written_off')),
    'count', count(*) FILTER (WHERE x.status <> 'cancelled'),
    'done_count', count(*) FILTER (WHERE x.status = 'paid' OR x.run_done > 0),
    'first_amount', (SELECT y.amount FROM x y WHERE y.seq = 1))
  FROM x, m GROUP BY m.month;
$$;

-- Active <-> settled once nothing is left to recover
CREATE OR REPLACE FUNCTION hr.loan_refresh(p_loan uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l hr.staff_loans; v_open boolean;
BEGIN
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan FOR UPDATE;
  IF NOT FOUND OR l.status NOT IN ('active', 'settled') THEN RETURN; END IF;
  SELECT EXISTS (SELECT 1 FROM hr.staff_loan_instalments i LEFT JOIN hr.pay_runs p ON p.id = i.pay_run_id
    WHERE i.loan_id = p_loan AND (i.status = 'due' OR (i.status = 'deducted' AND coalesce(p.status, 'draft') = 'draft'))) INTO v_open;
  IF v_open AND l.status = 'settled' THEN
    UPDATE hr.staff_loans SET status = 'active', settled_at = NULL, updated_at = now() WHERE id = p_loan;
    PERFORM hr.loan_log(p_loan, 'reopened', 'Instalments are due again');
  ELSIF NOT v_open AND l.status = 'active' THEN
    UPDATE hr.staff_loans SET status = 'settled', settled_at = now(), updated_at = now() WHERE id = p_loan;
    PERFORM hr.loan_log(p_loan, 'settled');
  END IF;
END $$;

-- Is the active journal entry for this source already exactly these lines
CREATE OR REPLACE FUNCTION hr.loan_entry_same(p_source text, p_id uuid, p_lines jsonb)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_entry uuid;
BEGIN
  SELECT e.id INTO v_entry FROM accounting.journal_entries e
    WHERE e.source_type = p_source AND e.source_id = p_id AND e.reversal_of IS NULL
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries r WHERE r.reversal_of = e.id);
  IF v_entry IS NULL THEN RETURN p_lines IS NULL; END IF;
  IF p_lines IS NULL THEN RETURN false; END IF;
  RETURN NOT EXISTS (
    (SELECT account_id, debit, credit FROM accounting.journal_lines WHERE entry_id = v_entry
     EXCEPT SELECT (l->>'account_id')::uuid, round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2)
       FROM jsonb_array_elements(p_lines) l)
    UNION ALL
    (SELECT (l->>'account_id')::uuid, round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2)
       FROM jsonb_array_elements(p_lines) l
     EXCEPT SELECT account_id, debit, credit FROM accounting.journal_lines WHERE entry_id = v_entry));
END $$;

-- Post, change or remove (p_lines NULL) the entry for a source through accounting.sync_entry, on an open date
CREATE OR REPLACE FUNCTION hr.loan_post(p_tenant uuid, p_source text, p_id uuid, p_date date, p_memo text, p_lines jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF hr.loan_entry_same(p_source, p_id, p_lines) THEN RETURN; END IF;
  PERFORM accounting.sync_entry(p_tenant, p_source, p_id, hr.loan_open_date(p_tenant, p_date), left(p_memo, 200), p_lines);
END $$;

-- The 2400 -> 1165 entry for one pay run: only while the run is approved or paid, for loans that are in the books
CREATE OR REPLACE FUNCTION hr.loans_sync_run(p_tenant uuid, p_run uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE run hr.pay_runs; v_total numeric; v_pr numeric; v_liab uuid; lines jsonb;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF FOUND AND run.status IN ('approved', 'paid') THEN
    SELECT sum(i.deducted_amount), sum(round(i.deducted_amount * i.principal / i.amount, 2)) INTO v_total, v_pr
      FROM hr.staff_loan_instalments i JOIN hr.staff_loans l ON l.id = i.loan_id
      WHERE i.pay_run_id = p_run AND i.tenant_id = p_tenant AND i.status = 'deducted' AND l.books;
    v_liab := accounting.account_by_code(p_tenant, '2400');
    IF coalesce(v_total, 0) > 0 AND v_liab IS NOT NULL THEN
      lines := jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_total),
        jsonb_build_object('account_id', hr.ensure_account(p_tenant, '1165', 'Staff Loans Receivable', 'asset'), 'credit', v_pr));
      IF v_total - v_pr > 0 THEN
        lines := lines || jsonb_build_array(jsonb_build_object('account_id', hr.ensure_account(p_tenant, '4200', 'Interest Income', 'revenue'), 'credit', v_total - v_pr));
      END IF;
    END IF;
  END IF;
  PERFORM hr.loan_post(p_tenant, 'hr_loan_payroll', p_run, run.pay_date, 'Staff loan repayments, pay run ' || coalesce(run.run_number::text, ''), lines);
END $$;

-- Self-repair: instalments whose pay run was deleted or voided go back to due, and every run's entry matches its deductions
CREATE OR REPLACE FUNCTION hr.loans_heal(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int; v_loan uuid; v_run uuid; v_runs uuid[];
BEGIN
  SELECT coalesce(array_agg(DISTINCT i.pay_run_id), '{}') INTO v_runs FROM hr.staff_loan_instalments i
    JOIN hr.pay_runs p ON p.id = i.pay_run_id WHERE i.tenant_id = p_tenant AND i.status = 'deducted' AND p.status = 'void';
  WITH fixed AS (
    UPDATE hr.staff_loan_instalments i SET status = 'due', pay_run_id = NULL, deducted_amount = NULL, deducted_at = NULL, deducted_by = NULL
      WHERE i.tenant_id = p_tenant AND i.status = 'deducted'
        AND (i.pay_run_id IS NULL OR EXISTS (SELECT 1 FROM hr.pay_runs p WHERE p.id = i.pay_run_id AND p.status = 'void'))
      RETURNING i.loan_id)
  SELECT count(*) INTO n FROM fixed;
  IF n > 0 THEN
    FOR v_loan IN SELECT l.id FROM hr.staff_loans l WHERE l.tenant_id = p_tenant AND l.status = 'settled' LOOP
      PERFORM hr.loan_refresh(v_loan);
    END LOOP;
  END IF;
  FOR v_run IN
    SELECT DISTINCT i.pay_run_id FROM hr.staff_loan_instalments i WHERE i.tenant_id = p_tenant AND i.status = 'deducted'
    UNION SELECT unnest(v_runs)
    UNION SELECT e.source_id FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.source_type = 'hr_loan_payroll'
      AND e.reversal_of IS NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries r WHERE r.reversal_of = e.id)
  LOOP
    PERFORM hr.loans_sync_run(p_tenant, v_run);
  END LOOP;
  RETURN n;
END $$;

-- Instalments in a deleted pay run (the foreign key clears pay_run_id) go back to due
CREATE OR REPLACE FUNCTION hr.loan_instalment_unlink()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status = 'deducted' AND NEW.pay_run_id IS NULL THEN
    NEW.status := 'due'; NEW.deducted_amount := NULL; NEW.deducted_at := NULL; NEW.deducted_by := NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS staff_loan_instalment_unlink ON hr.staff_loan_instalments;
CREATE TRIGGER staff_loan_instalment_unlink BEFORE UPDATE ON hr.staff_loan_instalments
  FOR EACH ROW EXECUTE FUNCTION hr.loan_instalment_unlink();

-- Follows pay run status: approved or paid posts the repayment entry, void undoes it and puts the instalments back to due.
-- Never blocks payroll: any error becomes a warning and loans_heal retries on the next load.
CREATE OR REPLACE FUNCTION hr.loans_on_pay_run()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_loan uuid;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.staff_loan_instalments WHERE pay_run_id = NEW.id) THEN RETURN NULL; END IF;
  BEGIN
    IF NEW.status = 'void' THEN
      FOR v_loan IN
        UPDATE hr.staff_loan_instalments SET status = 'due', pay_run_id = NULL, deducted_amount = NULL, deducted_at = NULL, deducted_by = NULL
          WHERE pay_run_id = NEW.id AND status = 'deducted' RETURNING loan_id
      LOOP
        PERFORM hr.loan_refresh(v_loan);
      END LOOP;
    END IF;
    PERFORM hr.loans_sync_run(NEW.tenant_id, NEW.id);
    FOR v_loan IN SELECT DISTINCT loan_id FROM hr.staff_loan_instalments WHERE pay_run_id = NEW.id LOOP
      PERFORM hr.loan_refresh(v_loan);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Staff loans could not follow pay run %: %', NEW.run_number, SQLERRM;
  END;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS staff_loans_follow_pay_run ON hr.pay_runs;
CREATE TRIGGER staff_loans_follow_pay_run AFTER UPDATE OF status ON hr.pay_runs
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION hr.loans_on_pay_run();

CREATE OR REPLACE FUNCTION hr.loan_json(l hr.staff_loans, p_role text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', l.id, 'number', l.loan_number, 'employee_id', l.employee_id,
    'employee', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
    'end_date', e.end_date, 'leaving', e.end_date IS NOT NULL,
    'is_mine', e.user_id = auth.uid(), 'kind', l.kind, 'amount', l.amount, 'issue_date', l.issue_date,
    'interest_rate', l.interest_rate, 'total_interest', l.total_interest, 'total_repayable', l.amount + l.total_interest,
    'plan', l.plan, 'instalments', l.instalments, 'instalment_amount', l.instalment_amount, 'first_month', l.first_month,
    'purpose', l.purpose, 'status', l.status,
    'requested_by', hr.member_name(l.requested_by), 'requested_at', l.requested_at,
    'approver', CASE WHEN l.approver_id IS NOT NULL THEN hr.member_name(l.approver_id) END, 'approved_at', l.approved_at,
    'decision_note', l.decision_note, 'payment_method', l.payment_method, 'payment_reference', l.payment_reference,
    'paid_from', l.paid_from, 'paid_from_name', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = l.paid_from),
    'books', l.books, 'issued_at', l.issued_at, 'issued_by', CASE WHEN l.issued_by IS NOT NULL THEN hr.member_name(l.issued_by) END,
    'recover_from_final_pay', l.recover_from_final_pay, 'settled_at', l.settled_at,
    'written_off_at', l.written_off_at, 'written_off_amount', l.written_off_amount, 'write_off_reason', l.write_off_reason,
    'cancelled_at', l.cancelled_at, 'created_at', l.created_at,
    'monthly_pay', CASE WHEN p_role = 'hr' OR e.user_id = auth.uid() THEN hr.loan_monthly_pay(l.employee_id) END,
    'state', coalesce(hr.loan_state(l.id), '{}'::jsonb),
    'can_edit', (l.status IN ('requested', 'approved') AND p_role = 'hr') OR (l.status = 'requested' AND e.user_id = auth.uid()),
    'can_edit_details', l.status = 'active' AND p_role = 'hr',
    'can_decide', l.status = 'requested' AND p_role = 'hr' AND (e.user_id IS DISTINCT FROM auth.uid() OR hr.is_manager(l.tenant_id)),
    'can_issue', l.status = 'approved' AND p_role = 'hr',
    'can_repay', l.status = 'active' AND p_role = 'hr',
    'can_skip', l.status = 'active' AND p_role = 'hr' AND EXISTS (SELECT 1 FROM hr.staff_loan_instalments i WHERE i.loan_id = l.id AND i.status = 'due'),
    'can_write_off', l.status = 'active' AND p_role = 'hr',
    'can_cancel', (l.status = 'requested' AND (p_role = 'hr' OR e.user_id = auth.uid())) OR (l.status = 'approved' AND p_role = 'hr')
      OR (l.status = 'active' AND p_role = 'hr' AND NOT EXISTS (SELECT 1 FROM hr.staff_loan_instalments i WHERE i.loan_id = l.id AND (i.status <> 'due' OR i.paid_amount > 0))),
    'can_delete', l.issued_at IS NULL AND l.status IN ('requested', 'approved', 'cancelled')
      AND (p_role = 'hr' OR (l.status = 'requested' AND e.user_id = auth.uid())))
  FROM hr.employees e WHERE e.id = l.employee_id;
$$;

-- ============================================================ page RPCs

-- The page: role, stats, loans in scope with balances, people to choose, bank and cash accounts
CREATE OR REPLACE FUNCTION hr.loans_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); v_me uuid := hr.rota_me(p_tenant); v_month date := date_trunc('month', current_date)::date;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see staff loans');
  PERFORM hr.loans_heal(p_tenant);
  RETURN jsonb_build_object(
    'role', v_role, 'me', v_me, 'today', current_date, 'month', v_month, 'books', hr.loan_has_books(p_tenant),
    'stats', (SELECT jsonb_build_object(
        'outstanding', coalesce(sum(CASE WHEN i.status = 'due' THEN i.amount - i.paid_amount
          WHEN i.status = 'deducted' AND coalesce(p.status, 'draft') = 'draft' THEN i.deducted_amount ELSE 0 END), 0),
        'due_now', coalesce(sum(i.amount - i.paid_amount) FILTER (WHERE i.status = 'due' AND i.due_month = v_month), 0),
        'due_now_people', count(DISTINCT i.employee_id) FILTER (WHERE i.status = 'due' AND i.due_month = v_month),
        'overdue', coalesce(sum(i.amount - i.paid_amount) FILTER (WHERE i.status = 'due' AND i.due_month < v_month), 0),
        'overdue_loans', count(DISTINCT i.loan_id) FILTER (WHERE i.status = 'due' AND i.due_month < v_month))
      FROM hr.staff_loan_instalments i JOIN hr.staff_loans l ON l.id = i.loan_id JOIN hr.employees e ON e.id = l.employee_id
      LEFT JOIN hr.pay_runs p ON p.id = i.pay_run_id
      WHERE l.tenant_id = p_tenant AND l.status = 'active' AND (v_role = 'hr' OR e.user_id = auth.uid()))
      || (SELECT jsonb_build_object('active', count(*) FILTER (WHERE l.status = 'active'),
          'requested', count(*) FILTER (WHERE l.status = 'requested'), 'approved', count(*) FILTER (WHERE l.status = 'approved'))
        FROM hr.staff_loans l JOIN hr.employees e ON e.id = l.employee_id
        WHERE l.tenant_id = p_tenant AND (v_role = 'hr' OR e.user_id = auth.uid())),
    'loans', coalesce((SELECT jsonb_agg(hr.loan_json(l, v_role) ORDER BY
        CASE l.status WHEN 'requested' THEN 0 WHEN 'approved' THEN 1 WHEN 'active' THEN 2 ELSE 3 END, l.loan_number DESC)
      FROM (SELECT l.* FROM hr.staff_loans l JOIN hr.employees e ON e.id = l.employee_id
        WHERE l.tenant_id = p_tenant AND (v_role = 'hr' OR e.user_id = auth.uid())
        ORDER BY l.loan_number DESC LIMIT 2000) l), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'job_title', e.job_title, 'is_me', e.user_id = auth.uid(), 'left', e.end_date IS NOT NULL AND e.end_date < current_date,
        'end_date', e.end_date, 'monthly_pay', hr.loan_monthly_pay(e.id))
        ORDER BY e.user_id = auth.uid() DESC, e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (v_role = 'hr' OR e.user_id = auth.uid())), '[]'::jsonb),
    'accounts', CASE WHEN v_role = 'hr' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb) ELSE '[]'::jsonb END,
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND (v_role = 'hr' OR m.user_id = auth.uid())), '[]'::jsonb)
  );
END $$;

-- One loan with its schedule, repayments and history (HR, or the borrower)
CREATE OR REPLACE FUNCTION hr.loan_detail(p_tenant uuid, p_loan uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see staff loans');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT (v_role = 'hr' OR EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = l.employee_id AND e.user_id = auth.uid())) THEN
    RAISE EXCEPTION 'That loan was not found';
  END IF;
  RETURN jsonb_build_object('loan', hr.loan_json(l, v_role),
    'schedule', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'seq', i.seq, 'due_month', i.due_month, 'amount', i.amount,
        'principal', i.principal, 'interest', i.interest, 'paid_amount', i.paid_amount, 'status', i.status,
        'open', CASE WHEN i.status = 'due' THEN i.amount - i.paid_amount ELSE 0 END,
        'pay_run_id', i.pay_run_id, 'pay_run', CASE WHEN p.id IS NOT NULL THEN 'Pay run ' || p.run_number END, 'run_status', p.status,
        'deducted_amount', i.deducted_amount, 'skipped', i.skipped,
        'overdue', i.status = 'due' AND i.due_month < date_trunc('month', current_date)::date) ORDER BY i.seq)
      FROM hr.staff_loan_instalments i LEFT JOIN hr.pay_runs p ON p.id = i.pay_run_id WHERE i.loan_id = l.id), '[]'::jsonb),
    'repayments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'amount', r.amount, 'principal', r.principal,
        'interest', r.interest, 'waived_interest', r.waived_interest, 'paid_on', r.paid_on, 'method', r.method, 'reference', r.reference,
        'account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = r.account_id), 'note', r.note,
        'is_void', r.is_void, 'by', hr.member_name(r.created_by), 'can_void', NOT r.is_void AND v_role = 'hr' AND l.status IN ('active', 'settled'))
        ORDER BY r.paid_on DESC, r.created_at DESC)
      FROM hr.staff_loan_repayments r WHERE r.loan_id = l.id), '[]'::jsonb),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('action', ev.action, 'note', ev.note, 'amount', ev.amount,
        'by', CASE WHEN ev.actor IS NOT NULL THEN hr.member_name(ev.actor) END, 'at', ev.at) ORDER BY ev.at DESC)
      FROM hr.staff_loan_events ev WHERE ev.loan_id = l.id), '[]'::jsonb));
END $$;

-- Ask for or record a loan, or change one that is not yet paid out. Members ask for salary advances for themselves.
-- HR can record any type for anyone, and p_data.approve = true records it as approved. On an active loan HR can change
-- only the purpose, the payment reference and "recover from final pay".
CREATE OR REPLACE FUNCTION hr.loan_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); v_id uuid := nullif(p_data->>'id', '')::uuid; old hr.staff_loans; e hr.employees;
  v_emp uuid := coalesce(nullif(p_data->>'employee_id', '')::uuid, hr.rota_me(p_tenant));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), CASE WHEN v_role = 'hr' THEN 'loan' ELSE 'salary_advance' END);
  v_amount numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_issue date := coalesce(nullif(p_data->>'issue_date', '')::date, current_date);
  v_rate numeric := coalesce(nullif(p_data->>'interest_rate', '')::numeric, 0);
  v_plan text := coalesce(nullif(p_data->>'plan', ''), 'count');
  v_count int := nullif(p_data->>'instalments', '')::int;
  v_inst numeric := round(nullif(p_data->>'instalment_amount', '')::numeric, 2);
  v_first date;
  v_purpose text := btrim(left(coalesce(p_data->>'purpose', ''), 1000));
  v_recover boolean := coalesce((p_data->>'recover_from_final_pay')::boolean, true);
  v_ref text := nullif(btrim(left(coalesce(p_data->>'payment_reference', ''), 200)), '');
  v_approve boolean := coalesce((p_data->>'approve')::boolean, false);
  v_status text; v_n int; v_pay numeric; warn jsonb := '[]'::jsonb; v_other int; v_first_amt numeric;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot ask for a staff loan');
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM hr.staff_loans WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
    IF old.status = 'active' THEN
      PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can change a loan that has been paid out');
      IF v_purpose = '' THEN RAISE EXCEPTION 'Give the purpose of the loan'; END IF;
      UPDATE hr.staff_loans SET purpose = v_purpose, payment_reference = CASE WHEN p_data ? 'payment_reference' THEN v_ref ELSE payment_reference END,
        recover_from_final_pay = v_recover, updated_at = now() WHERE id = v_id;
      PERFORM hr.loan_log(v_id, 'changed', 'Details changed');
      RETURN jsonb_build_object('id', v_id, 'status', old.status, 'warnings', warn);
    END IF;
    IF old.status NOT IN ('requested', 'approved') THEN RAISE EXCEPTION 'This loan is % and can no longer be changed', replace(old.status, '_', ' '); END IF;
    IF v_role <> 'hr' THEN
      IF old.status <> 'requested' OR NOT EXISTS (SELECT 1 FROM hr.employees x WHERE x.id = old.employee_id AND x.user_id = auth.uid()) THEN
        RAISE EXCEPTION 'You can change only your own request while it waits for approval' USING ERRCODE = '42501';
      END IF;
    END IF;
    v_emp := old.employee_id;
  END IF;

  IF v_emp IS NULL THEN RAISE EXCEPTION 'You do not have an employee record here yet. Ask HR to add you first'; END IF;
  SELECT * INTO e FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That person was not found'; END IF;
  IF v_role <> 'hr' THEN
    IF e.user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'You can ask for a salary advance only for yourself' USING ERRCODE = '42501'; END IF;
    IF v_kind <> 'salary_advance' THEN RAISE EXCEPTION 'You can ask for a salary advance here. Ask HR about other loans'; END IF;
    v_rate := 0; v_approve := false;
  END IF;
  IF v_kind NOT IN ('salary_advance', 'loan', 'other') THEN RAISE EXCEPTION 'Choose salary advance, loan or other'; END IF;
  IF e.end_date IS NOT NULL AND e.end_date < current_date THEN RAISE EXCEPTION '% left on %', e.first_name, to_char(e.end_date, 'DD Mon YYYY'); END IF;
  IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Give the amount'; END IF;
  IF v_amount >= 1e10 THEN RAISE EXCEPTION 'That amount is too large'; END IF;
  IF v_issue < current_date - 365 OR v_issue > current_date + 365 THEN RAISE EXCEPTION 'The issue date must be within a year of today'; END IF;
  IF v_rate < 0 OR v_rate > 100 THEN RAISE EXCEPTION 'The interest rate must be between 0 and 100 percent a year'; END IF;
  IF v_plan NOT IN ('count', 'amount') THEN RAISE EXCEPTION 'Choose a number of instalments or a fixed instalment amount'; END IF;
  IF v_plan = 'count' THEN
    IF v_count IS NULL OR v_count < 1 OR v_count > 120 THEN RAISE EXCEPTION 'The number of instalments must be between 1 and 120'; END IF;
    v_inst := NULL;
  ELSE
    IF v_inst IS NULL OR v_inst <= 0 THEN RAISE EXCEPTION 'Give the instalment amount'; END IF;
    v_count := NULL;
  END IF;
  v_first := date_trunc('month', coalesce(nullif(p_data->>'first_month', '')::date, (v_issue + interval '1 month')::date))::date;
  IF v_first < date_trunc('month', v_issue)::date THEN RAISE EXCEPTION 'The first deduction cannot be before the month the money is paid out'; END IF;
  IF v_first > (date_trunc('month', v_issue) + interval '24 months')::date THEN RAISE EXCEPTION 'Start deductions within two years of the issue date'; END IF;
  IF v_purpose = '' THEN RAISE EXCEPTION 'Give the purpose, for example rent deposit or medical bill'; END IF;
  IF v_approve AND e.user_id = auth.uid() AND NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'You cannot approve your own loan. Ask an owner or admin';
  END IF;

  v_status := CASE WHEN v_approve OR old.status = 'approved' THEN 'approved' ELSE 'requested' END;
  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 843));
    INSERT INTO hr.staff_loans (tenant_id, loan_number, employee_id, kind, amount, issue_date, interest_rate, plan, instalments,
        instalment_amount, first_month, purpose, status, recover_from_final_pay, payment_reference, approver_id, approved_at)
      VALUES (p_tenant, coalesce((SELECT max(loan_number) FROM hr.staff_loans WHERE tenant_id = p_tenant), 0) + 1, v_emp, v_kind, v_amount,
        v_issue, v_rate, v_plan, v_count, v_inst, v_first, v_purpose, v_status, v_recover, v_ref,
        CASE WHEN v_status = 'approved' THEN auth.uid() END, CASE WHEN v_status = 'approved' THEN now() END)
      RETURNING id INTO v_id;
    PERFORM hr.loan_log(v_id, CASE WHEN v_status = 'approved' THEN 'recorded' ELSE 'requested' END, NULL, v_amount);
  ELSE
    UPDATE hr.staff_loans SET kind = v_kind, amount = v_amount, issue_date = v_issue, interest_rate = v_rate, plan = v_plan,
      instalments = v_count, instalment_amount = v_inst, first_month = v_first, purpose = v_purpose, status = v_status,
      recover_from_final_pay = v_recover, payment_reference = CASE WHEN p_data ? 'payment_reference' THEN v_ref ELSE payment_reference END,
      approver_id = CASE WHEN v_status = 'approved' THEN coalesce(approver_id, auth.uid()) END,
      approved_at = CASE WHEN v_status = 'approved' THEN coalesce(approved_at, now()) END, updated_at = now()
      WHERE id = v_id;
    PERFORM hr.loan_log(v_id, CASE WHEN v_approve AND old.status = 'requested' THEN 'approved' ELSE 'changed' END, NULL, v_amount);
  END IF;
  v_n := hr.loan_build(v_id);

  v_pay := hr.loan_monthly_pay(v_emp);
  SELECT amount INTO v_first_amt FROM hr.staff_loan_instalments WHERE loan_id = v_id AND seq = 1;
  IF v_pay IS NOT NULL AND v_kind = 'salary_advance' AND v_amount > v_pay THEN
    warn := warn || jsonb_build_array(format('The advance is more than a month''s pay (%s)', v_pay));
  END IF;
  IF v_pay IS NOT NULL AND v_first_amt > v_pay / 3 THEN
    warn := warn || jsonb_build_array(format('Each instalment of %s is more than a third of a month''s pay (%s)', v_first_amt, v_pay));
  END IF;
  SELECT count(*) INTO v_other FROM hr.staff_loans WHERE employee_id = v_emp AND id <> v_id AND status IN ('approved', 'active');
  IF v_other > 0 THEN warn := warn || jsonb_build_array(format('%s already has %s other loan%s open', e.first_name, v_other, CASE WHEN v_other = 1 THEN '' ELSE 's' END)); END IF;
  RETURN jsonb_build_object('id', v_id, 'status', v_status, 'instalments', v_n, 'first_instalment', v_first_amt, 'warnings', warn);
END $$;

-- Approve or decline a request. Declining needs a reason and leaves the loan cancelled.
CREATE OR REPLACE FUNCTION hr.loan_decide(p_tenant uuid, p_loan uuid, p_approve boolean, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans; v_note text := nullif(btrim(left(coalesce(p_note, ''), 1000)), '');
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can approve staff loans');
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Choose approve or decline'; END IF;
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.status <> 'requested' THEN RAISE EXCEPTION 'This loan is already %', replace(l.status, '_', ' '); END IF;
  IF EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = l.employee_id AND e.user_id = auth.uid()) AND NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'You cannot decide your own loan. Ask an owner or admin';
  END IF;
  IF NOT p_approve AND v_note IS NULL THEN RAISE EXCEPTION 'Give a reason for declining'; END IF;
  IF p_approve THEN
    UPDATE hr.staff_loans SET status = 'approved', approver_id = auth.uid(), approved_at = now(), decision_note = v_note, updated_at = now() WHERE id = p_loan;
  ELSE
    UPDATE hr.staff_loans SET status = 'cancelled', approver_id = auth.uid(), decision_note = v_note, cancelled_at = now(), cancelled_by = auth.uid(), updated_at = now() WHERE id = p_loan;
    UPDATE hr.staff_loan_instalments SET status = 'cancelled' WHERE loan_id = p_loan AND status = 'due';
  END IF;
  PERFORM hr.loan_log(p_loan, CASE WHEN p_approve THEN 'approved' ELSE 'declined' END, v_note);
  RETURN jsonb_build_object('id', p_loan, 'status', CASE WHEN p_approve THEN 'approved' ELSE 'cancelled' END);
END $$;

-- Pay out an approved loan: Dr 1165 / Cr the bank or cash account. The schedule is rebuilt if the first month changes.
CREATE OR REPLACE FUNCTION hr.loan_issue(p_tenant uuid, p_loan uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans;
  v_date date := coalesce(nullif(p_data->>'issue_date', '')::date, current_date);
  v_method text := nullif(p_data->>'payment_method', '');
  v_ref text := nullif(btrim(left(coalesce(p_data->>'payment_reference', ''), 200)), '');
  v_account uuid := nullif(p_data->>'account_id', '')::uuid;
  v_first date := date_trunc('month', nullif(p_data->>'first_month', '')::date)::date;
  v_books boolean := hr.loan_has_books(p_tenant); v_n int;
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can pay out staff loans');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved loan can be paid out. This one is %', replace(l.status, '_', ' '); END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'Record the payment once the money has gone out'; END IF;
  IF v_date < current_date - 365 THEN RAISE EXCEPTION 'The payment date must be within the last year'; END IF;
  IF v_method IS NULL OR v_method NOT IN ('bank_transfer', 'cash', 'cheque', 'other') THEN RAISE EXCEPTION 'Choose how the money was paid'; END IF;
  IF v_books THEN
    IF v_account IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = v_account AND a.tenant_id = p_tenant AND a.is_cash AND a.is_active) THEN
      RAISE EXCEPTION 'Choose the bank or cash account the money was paid from';
    END IF;
  ELSE
    v_account := NULL;
  END IF;
  v_first := coalesce(v_first, l.first_month);
  IF v_first < date_trunc('month', v_date)::date THEN RAISE EXCEPTION 'The first deduction cannot be before the month the money is paid out'; END IF;
  UPDATE hr.staff_loans SET status = 'active', issue_date = v_date, payment_method = v_method, payment_reference = coalesce(v_ref, payment_reference),
    paid_from = v_account, books = v_account IS NOT NULL, issued_at = now(), issued_by = auth.uid(), first_month = v_first, updated_at = now()
    WHERE id = p_loan;
  v_n := hr.loan_build(p_loan);
  IF v_account IS NOT NULL THEN
    PERFORM hr.loan_post(p_tenant, 'hr_loan_issue', p_loan, v_date,
      CASE l.kind WHEN 'salary_advance' THEN 'Salary advance ' ELSE 'Staff loan ' END || l.loan_number || ' to ' || (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = l.employee_id),
      jsonb_build_array(jsonb_build_object('account_id', hr.ensure_account(p_tenant, '1165', 'Staff Loans Receivable', 'asset'), 'debit', l.amount),
        jsonb_build_object('account_id', v_account, 'credit', l.amount)));
  END IF;
  PERFORM hr.loan_log(p_loan, 'paid out', concat_ws(', ', replace(v_method, '_', ' '), v_ref), l.amount);
  RETURN jsonb_build_object('id', p_loan, 'status', 'active', 'instalments', v_n, 'posted', v_account IS NOT NULL);
END $$;

-- A repayment by bank or cash, oldest instalment first. p_data.settle = true pays everything still due (early settlement);
-- with waive_interest = true the interest not yet repaid is dropped. Dr bank / Cr 1165 principal, 4200 interest.
CREATE OR REPLACE FUNCTION hr.loan_repay(p_tenant uuid, p_loan uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans; i hr.staff_loan_instalments;
  v_settle boolean := coalesce((p_data->>'settle')::boolean, false);
  v_waive boolean := coalesce((p_data->>'waive_interest')::boolean, false);
  v_amount numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'paid_on', '')::date, current_date);
  v_method text := nullif(p_data->>'method', '');
  v_ref text := nullif(btrim(left(coalesce(p_data->>'reference', ''), 200)), '');
  v_note text := nullif(btrim(left(coalesce(p_data->>'note', ''), 1000)), '');
  v_account uuid := nullif(p_data->>'account_id', '')::uuid;
  v_due numeric; v_left numeric; v_take numeric; v_pr numeric := 0; v_waived numeric := 0; v_w numeric; v_unpaid_int numeric;
  alloc jsonb := '[]'::jsonb; v_id uuid; v_pending numeric; lines jsonb;
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can record loan repayments');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.status <> 'active' THEN RAISE EXCEPTION 'Repayments can be recorded only on an active loan'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'Record the repayment once it is received'; END IF;
  IF v_date < l.issue_date THEN RAISE EXCEPTION 'The repayment cannot be before the loan was paid out'; END IF;
  IF v_method IS NULL OR v_method NOT IN ('bank_transfer', 'cash', 'cheque', 'other') THEN RAISE EXCEPTION 'Choose how it was repaid'; END IF;
  IF l.books THEN
    IF v_account IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = v_account AND a.tenant_id = p_tenant AND a.is_cash AND a.is_active) THEN
      RAISE EXCEPTION 'Choose the bank or cash account it was paid into';
    END IF;
  ELSE
    v_account := NULL;
  END IF;

  IF v_settle AND v_waive THEN
    FOR i IN SELECT * FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status = 'due' AND interest > 0 FOR UPDATE LOOP
      v_unpaid_int := round((i.amount - i.paid_amount) * i.interest / i.amount, 2);
      IF v_unpaid_int > 0 THEN
        UPDATE hr.staff_loan_instalments SET amount = amount - v_unpaid_int, interest = interest - v_unpaid_int,
          paid_amount = least(paid_amount, amount - v_unpaid_int) WHERE id = i.id;
        v_waived := v_waived + v_unpaid_int;
        alloc := alloc || jsonb_build_array(jsonb_build_object('id', i.id, 'waived', v_unpaid_int, 'amount', 0, 'principal', 0));
      END IF;
    END LOOP;
  END IF;

  SELECT coalesce(sum(amount - paid_amount), 0) INTO v_due FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status = 'due';
  IF v_settle THEN v_amount := v_due; END IF;
  IF v_due <= 0 THEN RAISE EXCEPTION 'Nothing is due on this loan outside payroll'; END IF;
  IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Give the amount repaid'; END IF;
  IF v_amount > v_due THEN RAISE EXCEPTION 'That is more than the % still due', v_due; END IF;

  v_left := v_amount;
  FOR i IN SELECT * FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status = 'due' ORDER BY due_month, seq FOR UPDATE LOOP
    EXIT WHEN v_left <= 0;
    v_take := least(v_left, i.amount - i.paid_amount);
    CONTINUE WHEN v_take <= 0;
    v_w := round(v_take * i.principal / i.amount, 2);
    UPDATE hr.staff_loan_instalments SET paid_amount = paid_amount + v_take,
      status = CASE WHEN paid_amount + v_take >= amount THEN 'paid' ELSE 'due' END,
      paid_at = CASE WHEN paid_amount + v_take >= amount THEN now() ELSE paid_at END WHERE id = i.id;
    alloc := alloc || jsonb_build_array(jsonb_build_object('id', i.id, 'amount', v_take, 'principal', v_w, 'waived', 0,
      'closed', i.paid_amount + v_take >= i.amount));
    v_pr := v_pr + v_w;
    v_left := v_left - v_take;
  END LOOP;

  INSERT INTO hr.staff_loan_repayments (tenant_id, loan_id, kind, amount, principal, interest, waived_interest, paid_on, method, reference,
      account_id, allocations, note)
    VALUES (p_tenant, p_loan, CASE WHEN v_settle THEN 'settlement' ELSE 'repayment' END, v_amount, v_pr, v_amount - v_pr, v_waived,
      v_date, v_method, v_ref, v_account, alloc, v_note)
    RETURNING id INTO v_id;
  IF v_account IS NOT NULL THEN
    lines := jsonb_build_array(jsonb_build_object('account_id', v_account, 'debit', v_amount),
      jsonb_build_object('account_id', hr.ensure_account(p_tenant, '1165', 'Staff Loans Receivable', 'asset'), 'credit', v_pr));
    IF v_amount - v_pr > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('account_id', hr.ensure_account(p_tenant, '4200', 'Interest Income', 'revenue'), 'credit', v_amount - v_pr));
    END IF;
    PERFORM hr.loan_post(p_tenant, 'hr_loan_repayment', v_id, v_date, 'Staff loan ' || l.loan_number || ' repayment', lines);
  END IF;
  SELECT coalesce(sum(x.deducted_amount), 0) INTO v_pending FROM hr.staff_loan_instalments x WHERE x.loan_id = p_loan AND x.status = 'deducted';
  PERFORM hr.loan_log(p_loan, CASE WHEN v_settle THEN 'settled early' ELSE 'repayment' END,
    concat_ws('. ', CASE WHEN v_waived > 0 THEN format('Interest of %s waived', v_waived) END, v_note), v_amount);
  PERFORM hr.loan_refresh(p_loan);
  RETURN jsonb_build_object('id', v_id, 'amount', v_amount, 'waived_interest', v_waived, 'in_payroll', v_pending,
    'status', (SELECT status FROM hr.staff_loans WHERE id = p_loan));
END $$;

-- Undo a repayment recorded by mistake: the instalments are due again, waived interest comes back, the entry is reversed
CREATE OR REPLACE FUNCTION hr.loan_repayment_void(p_tenant uuid, p_repayment uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); r hr.staff_loan_repayments; l hr.staff_loans; a jsonb;
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can undo loan repayments');
  SELECT * INTO r FROM hr.staff_loan_repayments WHERE id = p_repayment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That repayment was not found'; END IF;
  IF r.is_void THEN RAISE EXCEPTION 'This repayment is already undone'; END IF;
  SELECT * INTO l FROM hr.staff_loans WHERE id = r.loan_id FOR UPDATE;
  IF l.status NOT IN ('active', 'settled') THEN RAISE EXCEPTION 'This loan is %, so its repayments can no longer be undone', replace(l.status, '_', ' '); END IF;
  IF EXISTS (SELECT 1 FROM hr.staff_loan_repayments x WHERE x.loan_id = r.loan_id AND NOT x.is_void AND x.created_at > r.created_at) THEN
    RAISE EXCEPTION 'Undo the later repayments on this loan first';
  END IF;
  FOR a IN SELECT * FROM jsonb_array_elements(r.allocations) LOOP
    UPDATE hr.staff_loan_instalments SET
      paid_amount = greatest(paid_amount - (a->>'amount')::numeric, 0),
      amount = amount + (a->>'waived')::numeric, interest = interest + (a->>'waived')::numeric,
      status = CASE WHEN status = 'paid' THEN 'due' ELSE status END,
      paid_at = CASE WHEN status = 'paid' THEN NULL ELSE paid_at END
      WHERE id = (a->>'id')::uuid AND loan_id = r.loan_id;
  END LOOP;
  PERFORM hr.loan_post(p_tenant, 'hr_loan_repayment', r.id, current_date, NULL, NULL);
  UPDATE hr.staff_loan_repayments SET is_void = true, voided_at = now(), voided_by = auth.uid() WHERE id = r.id;
  PERFORM hr.loan_log(r.loan_id, 'repayment undone', to_char(r.paid_on, 'DD Mon YYYY'), r.amount);
  PERFORM hr.loan_refresh(r.loan_id);
  RETURN true;
END $$;

-- Skip a month: the instalment due that month and every later unpaid one move a month on
CREATE OR REPLACE FUNCTION hr.loan_skip_month(p_tenant uuid, p_loan uuid, p_month date, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans; v_month date := date_trunc('month', p_month)::date; n int; v_last date;
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can change a loan schedule');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.status <> 'active' THEN RAISE EXCEPTION 'Only an active loan''s schedule can be changed'; END IF;
  IF v_month IS NULL OR NOT EXISTS (SELECT 1 FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status = 'due' AND due_month = v_month) THEN
    RAISE EXCEPTION 'Nothing is due in that month to skip';
  END IF;
  UPDATE hr.staff_loan_instalments SET skipped = skipped + CASE WHEN due_month = v_month THEN 1 ELSE 0 END,
      due_month = (due_month + interval '1 month')::date
    WHERE loan_id = p_loan AND status = 'due' AND due_month >= v_month;
  GET DIAGNOSTICS n = ROW_COUNT;
  SELECT max(due_month) INTO v_last FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status NOT IN ('cancelled', 'written_off');
  UPDATE hr.staff_loans SET updated_at = now() WHERE id = p_loan;
  PERFORM hr.loan_log(p_loan, 'skipped a month', concat_ws('. ', to_char(v_month, 'FMMonth YYYY') || ' skipped, schedule ends ' || to_char(v_last, 'FMMonth YYYY'),
    nullif(btrim(left(coalesce(p_note, ''), 1000)), '')));
  RETURN jsonb_build_object('moved', n, 'last_due', v_last);
END $$;

-- Write off what is left: the remaining instalments are written off, Dr 6225 / Cr 1165 for the principal not recovered
CREATE OR REPLACE FUNCTION hr.loan_write_off(p_tenant uuid, p_loan uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans; v_reason text := nullif(btrim(left(coalesce(p_reason, ''), 1000)), ''); v_pr numeric;
BEGIN
  PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can write off staff loans');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.status <> 'active' THEN RAISE EXCEPTION 'Only an active loan can be written off'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Give the reason for the write-off'; END IF;
  IF EXISTS (SELECT 1 FROM hr.staff_loan_instalments i JOIN hr.pay_runs p ON p.id = i.pay_run_id
      WHERE i.loan_id = p_loan AND i.status = 'deducted' AND p.status = 'draft') THEN
    RAISE EXCEPTION 'An instalment is in a draft pay run. Finish or redo that run first';
  END IF;
  SELECT coalesce(sum(round((amount - paid_amount) * principal / amount, 2)), 0) INTO v_pr
    FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND status = 'due';
  UPDATE hr.staff_loan_instalments SET status = 'written_off' WHERE loan_id = p_loan AND status = 'due';
  UPDATE hr.staff_loans SET status = 'written_off', written_off_at = now(), written_off_by = auth.uid(), written_off_amount = v_pr,
    write_off_reason = v_reason, updated_at = now() WHERE id = p_loan;
  IF l.books AND v_pr > 0 THEN
    PERFORM hr.loan_post(p_tenant, 'hr_loan_write_off', p_loan, current_date, 'Staff loan ' || l.loan_number || ' written off',
      jsonb_build_array(jsonb_build_object('account_id', hr.ensure_account(p_tenant, '6225', 'Staff Loans Written Off', 'expense'), 'debit', v_pr),
        jsonb_build_object('account_id', hr.ensure_account(p_tenant, '1165', 'Staff Loans Receivable', 'asset'), 'credit', v_pr)));
  END IF;
  PERFORM hr.loan_log(p_loan, 'written off', v_reason, v_pr);
  RETURN jsonb_build_object('id', p_loan, 'written_off', v_pr, 'posted', l.books AND v_pr > 0);
END $$;

-- Cancel: the borrower withdraws a request; HR cancels a request, an approved loan, or a paid-out loan with nothing
-- recovered yet (the pay-out entry is reversed)
CREATE OR REPLACE FUNCTION hr.loan_cancel(p_tenant uuid, p_loan uuid, p_note text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans; v_mine boolean;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot change staff loans');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  v_mine := EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = l.employee_id AND e.user_id = auth.uid());
  IF l.status = 'requested' THEN
    IF NOT (v_mine OR v_role = 'hr') THEN RAISE EXCEPTION 'You can withdraw only your own request' USING ERRCODE = '42501'; END IF;
  ELSIF l.status IN ('approved', 'active') THEN
    PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can cancel an approved loan');
    IF l.status = 'active' AND EXISTS (SELECT 1 FROM hr.staff_loan_instalments WHERE loan_id = p_loan AND (status <> 'due' OR paid_amount > 0)) THEN
      RAISE EXCEPTION 'Part of this loan has been recovered, so it cannot be cancelled. Settle or write it off instead';
    END IF;
  ELSE
    RAISE EXCEPTION 'This loan is already %', replace(l.status, '_', ' ');
  END IF;
  IF l.status = 'active' THEN
    PERFORM hr.loan_post(p_tenant, 'hr_loan_issue', p_loan, current_date, NULL, NULL);
  END IF;
  UPDATE hr.staff_loan_instalments SET status = 'cancelled' WHERE loan_id = p_loan AND status = 'due';
  UPDATE hr.staff_loans SET status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(),
    decision_note = coalesce(nullif(btrim(left(coalesce(p_note, ''), 1000)), ''), decision_note), updated_at = now() WHERE id = p_loan;
  PERFORM hr.loan_log(p_loan, CASE WHEN l.status = 'requested' AND v_mine THEN 'withdrawn' ELSE 'cancelled' END, p_note);
  RETURN true;
END $$;

-- Delete a loan that never paid out: the borrower's own request, or any such loan by HR
CREATE OR REPLACE FUNCTION hr.loan_delete(p_tenant uuid, p_loan uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.loan_role(p_tenant); l hr.staff_loans;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot change staff loans');
  SELECT * INTO l FROM hr.staff_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That loan was not found'; END IF;
  IF l.issued_at IS NOT NULL THEN RAISE EXCEPTION 'This loan was paid out, so it is kept for the record'; END IF;
  IF l.status NOT IN ('requested', 'approved', 'cancelled') THEN RAISE EXCEPTION 'This loan cannot be deleted'; END IF;
  IF NOT (v_role = 'hr' OR (l.status = 'requested' AND EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = l.employee_id AND e.user_id = auth.uid()))) THEN
    PERFORM access.check(p_tenant, true, false, 'You can delete only your own request while it waits for approval');
  END IF;
  DELETE FROM hr.staff_loans WHERE id = p_loan;
  RETURN true;
END $$;

-- ============================================================ payroll hand-off
-- Instalments to deduct in a pay run for p_from..p_to, one row per employee: every due instalment of an active loan with a
-- due month up to p_to (earlier missed ones included), and, for someone leaving on or before p_to whose loan says "recover
-- from final pay", everything still due. amount is what is left on each instalment. Payroll adds amount to the pay line's
-- other deductions, then calls hr.loans_mark_deducted with instalment_ids. detail lists each instalment.
CREATE OR REPLACE FUNCTION hr.loans_for_payroll(p_tenant uuid, p_from date, p_to date)
RETURNS TABLE (employee_id uuid, employee text, instalments int, amount numeric, principal numeric, interest numeric,
  final_pay boolean, instalment_ids uuid[], detail jsonb)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
#variable_conflict use_column
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Give a from and to date, with to on or after from'; END IF;
  PERFORM hr.loans_heal(p_tenant);
  RETURN QUERY
    WITH d AS (
      SELECT i.id, i.employee_id, i.loan_id, i.seq, i.due_month, i.amount - i.paid_amount AS left_amt,
        round((i.amount - i.paid_amount) * i.principal / i.amount, 2) AS left_pr, l.loan_number, l.kind,
        (i.due_month > p_to) AS early, e.first_name, e.last_name,
        (l.recover_from_final_pay AND e.end_date IS NOT NULL AND e.end_date <= p_to) AS leaving
      FROM hr.staff_loan_instalments i JOIN hr.staff_loans l ON l.id = i.loan_id JOIN hr.employees e ON e.id = i.employee_id
      WHERE i.tenant_id = p_tenant AND l.status = 'active' AND i.status = 'due' AND i.pay_run_id IS NULL
        AND (i.due_month <= p_to OR (l.recover_from_final_pay AND e.end_date IS NOT NULL AND e.end_date <= p_to)))
    SELECT d.employee_id, btrim(d.first_name || ' ' || coalesce(d.last_name, '')), count(*)::int, sum(d.left_amt), sum(d.left_pr),
      sum(d.left_amt) - sum(d.left_pr), bool_or(d.leaving), array_agg(d.id ORDER BY d.due_month, d.seq),
      jsonb_agg(jsonb_build_object('instalment_id', d.id, 'loan_id', d.loan_id, 'loan_number', d.loan_number, 'kind', d.kind,
        'seq', d.seq, 'due_month', d.due_month, 'amount', d.left_amt, 'final_pay', d.early) ORDER BY d.due_month, d.seq)
    FROM d GROUP BY d.employee_id, d.first_name, d.last_name
    ORDER BY d.first_name, d.last_name;
END $$;

-- Mark instalments as deducted in a pay run. Each employee must have a line in the run. Instalments already deducted in
-- the same run are left as they are. If the run is already approved, the repayment entry is posted straight away.
CREATE OR REPLACE FUNCTION hr.loans_mark_deducted(p_tenant uuid, p_instalment_ids uuid[], p_pay_run uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE run hr.pay_runs; v_found int; v_bad int; v_same int; v_noline int; n int; v_amt numeric; v_loan uuid;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_pay_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pay run not found'; END IF;
  IF run.status = 'void' THEN RAISE EXCEPTION 'This pay run is void'; END IF;
  IF coalesce(cardinality(p_instalment_ids), 0) = 0 THEN RAISE EXCEPTION 'Choose the loan instalments to mark as deducted'; END IF;
  IF cardinality(p_instalment_ids) > 5000 THEN RAISE EXCEPTION 'Mark at most 5000 instalments at a time'; END IF;
  PERFORM hr.loans_heal(p_tenant);
  PERFORM 1 FROM hr.staff_loan_instalments WHERE tenant_id = p_tenant AND id = ANY (p_instalment_ids) FOR UPDATE;
  SELECT count(*), count(*) FILTER (WHERE i.status = 'deducted' AND i.pay_run_id = p_pay_run),
      count(*) FILTER (WHERE NOT ((i.status = 'due' AND l.status = 'active') OR (i.status = 'deducted' AND i.pay_run_id = p_pay_run))),
      count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM hr.pay_lines pl WHERE pl.run_id = p_pay_run AND pl.employee_id = i.employee_id))
    INTO v_found, v_same, v_bad, v_noline
    FROM hr.staff_loan_instalments i JOIN hr.staff_loans l ON l.id = i.loan_id WHERE i.tenant_id = p_tenant AND i.id = ANY (p_instalment_ids);
  IF v_found < (SELECT count(DISTINCT x) FROM unnest(p_instalment_ids) x) THEN RAISE EXCEPTION 'Some of these loan instalments were not found'; END IF;
  IF v_bad > 0 THEN RAISE EXCEPTION '% of these instalments are not due on an active loan, so nothing was marked', v_bad; END IF;
  IF v_noline > 0 THEN RAISE EXCEPTION '% of these instalments belong to people who are not in this pay run, so nothing was marked', v_noline; END IF;
  WITH m AS (
    UPDATE hr.staff_loan_instalments SET status = 'deducted', pay_run_id = p_pay_run, deducted_amount = amount - paid_amount,
      deducted_at = now(), deducted_by = auth.uid()
      WHERE tenant_id = p_tenant AND id = ANY (p_instalment_ids) AND status = 'due' RETURNING deducted_amount)
  SELECT count(*), coalesce(sum(deducted_amount), 0) INTO n, v_amt FROM m;
  FOR v_loan IN SELECT DISTINCT loan_id FROM hr.staff_loan_instalments WHERE id = ANY (p_instalment_ids) LOOP
    PERFORM hr.loan_refresh(v_loan);
    PERFORM hr.loan_log(v_loan, 'deducted in payroll', 'Pay run ' || run.run_number);
  END LOOP;
  PERFORM hr.loans_sync_run(p_tenant, p_pay_run);
  RETURN jsonb_build_object('marked', n, 'already', v_same, 'amount', v_amt, 'pay_run', run.run_number);
END $$;

-- Put a run's instalments back to due, for when a draft run is recalculated or redone, or just before voiding it.
-- Any repayment entry for the run is reversed.
CREATE OR REPLACE FUNCTION hr.loans_release_run(p_tenant uuid, p_pay_run uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int := 0; v_loan uuid;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  FOR v_loan IN
    UPDATE hr.staff_loan_instalments SET status = 'due', pay_run_id = NULL, deducted_amount = NULL, deducted_at = NULL, deducted_by = NULL
      WHERE tenant_id = p_tenant AND pay_run_id = p_pay_run AND status = 'deducted' RETURNING loan_id
  LOOP
    n := n + 1;
  END LOOP;
  FOR v_loan IN SELECT DISTINCT l.id FROM hr.staff_loans l WHERE l.tenant_id = p_tenant AND l.status = 'settled'
      AND EXISTS (SELECT 1 FROM hr.staff_loan_instalments i WHERE i.loan_id = l.id AND i.status = 'due') LOOP
    PERFORM hr.loan_refresh(v_loan);
  END LOOP;
  PERFORM hr.loans_sync_run(p_tenant, p_pay_run);
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION hr.loan_role(uuid), hr.loan_open_date(uuid, date), hr.loan_has_books(uuid), hr.loan_monthly_pay(uuid),
  hr.loan_log(uuid, text, text, numeric), hr.loan_build(uuid), hr.loan_state(uuid, date), hr.loan_refresh(uuid),
  hr.loan_entry_same(text, uuid, jsonb), hr.loan_post(uuid, text, uuid, date, text, jsonb), hr.loans_sync_run(uuid, uuid),
  hr.loans_heal(uuid), hr.loan_instalment_unlink(), hr.loans_on_pay_run(), hr.loan_json(hr.staff_loans, text)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.loans_overview(uuid), hr.loan_detail(uuid, uuid), hr.loan_save(uuid, jsonb),
  hr.loan_decide(uuid, uuid, boolean, text), hr.loan_issue(uuid, uuid, jsonb), hr.loan_repay(uuid, uuid, jsonb),
  hr.loan_repayment_void(uuid, uuid), hr.loan_skip_month(uuid, uuid, date, text), hr.loan_write_off(uuid, uuid, text),
  hr.loan_cancel(uuid, uuid, text), hr.loan_delete(uuid, uuid), hr.loans_for_payroll(uuid, date, date),
  hr.loans_mark_deducted(uuid, uuid[], uuid), hr.loans_release_run(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.loans_overview(uuid), hr.loan_detail(uuid, uuid), hr.loan_save(uuid, jsonb),
  hr.loan_decide(uuid, uuid, boolean, text), hr.loan_issue(uuid, uuid, jsonb), hr.loan_repay(uuid, uuid, jsonb),
  hr.loan_repayment_void(uuid, uuid), hr.loan_skip_month(uuid, uuid, date, text), hr.loan_write_off(uuid, uuid, text),
  hr.loan_cancel(uuid, uuid, text), hr.loan_delete(uuid, uuid), hr.loans_for_payroll(uuid, date, date),
  hr.loans_mark_deducted(uuid, uuid[], uuid), hr.loans_release_run(uuid, uuid)
  TO authenticated;
