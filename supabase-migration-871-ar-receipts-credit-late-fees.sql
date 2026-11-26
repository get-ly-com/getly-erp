-- 871: Accounts receivable, one payment across many invoices, credit on account, late fees (/saas/accounting/receive-payment).
-- Rounds 8-9, item 871 (874 merged here).
--
-- Receive a payment
-- * The user picks a customer, the bank or cash account and the amount. It is spread over the customer's open invoices
--   oldest first (by due date), skipping invoices on hold for a dispute, or the user allocates it by hand.
-- * One invoice paid exactly: the receipt reuses accounting.record_payment (Dr bank / Cr Accounts Receivable), so it
--   is the same payment the invoice page records.
-- * Anything else (several invoices, an overpayment, or money on account with no invoice yet) posts ONE entry for the
--   cash, so the bank statement line matches a single journal line:
--     receipt entry (source 'ar_receipt'):         Dr Bank                       / Cr Customer credit on account
--     one payment per invoice (source 'payment'):  Dr Customer credit on account / Cr Accounts Receivable
--   Whatever is not allocated stays as credit on account, a liability (account 2050 'Customer credit on account', or
--   the next free 20xx code; it is created on first use and remembered in accounting.ar_settings).
-- * The per-invoice applications are ordinary rows in accounting.payments (account = the credit account, like
--   write-offs use the bad debt account), so invoice balances, status, receipts, the cash-basis P&L and
--   accounting.void_payment all keep working. Voiding one application puts that amount back on account.
--
-- Credit on account
-- * Balance per customer = receipts on account + credit notes on account - refunds - live applications.
-- * accounting.ar_apply_credit spends it on later invoices, oldest first or by hand.
-- * accounting.ar_credit_note raises a credit note on account (source 'ar_credit': Dr Sales, Dr Tax when it refers to
--   an invoice that carried tax / Cr Customer credit on account). Existing credit notes on an invoice
--   (accounting.create_credit_note) always reduce that invoice's balance, so an "open" credit note is this kind.
-- * accounting.ar_refund_credit pays credit back (source 'ar_refund': Dr Customer credit / Cr Bank).
-- * accounting.ar_void undoes a receipt, credit note or refund; it refuses when the credit was already spent elsewhere
--   or when the cash entry is matched to a bank line.
--
-- Bank feeds
-- * accounting.ar_match_feed_line(p_tenant, p_txn, p_data) is a separate, additive RPC: one money-in feed line becomes
--   one receipt over several invoices (plus any credit), the feed line is matched to the receipt's single bank journal
--   line and marked matched. accounting.accept_feed_line is unchanged.
--
-- Late payment fees and interest
-- * Per company (accounting.ar_settings): a fixed fee (once per invoice) and/or a yearly interest rate (simple interest
--   on the open balance from the due date, charged for the days since the last charge), a grace period in days, a cap
--   on total charges per invoice, a minimum balance, and whether charges are raised automatically or only suggested.
--   Charges go out as a separate small invoice (accounting.issue_invoice_from_lines, sent) or as an added line on the
--   customer's open draft invoice (falling back to a separate invoice when there is none). Fees post to Sales like any
--   invoice line. Invoices on hold for a dispute and the fee invoices themselves never attract fees.
-- * A monthly cron (1st of the month) records this month's charge per overdue invoice (one per invoice per month).
-- * Overdue reminder emails (accounting.reminder_text) now say what has been charged, or the policy when nothing has.
--   The sentence goes where a follow-up message says {late_fees}, else after its {total} line, else at the end.
-- * A waived (dismissed) charge waives that period's interest; its fixed fee can still be suggested next month.
--
-- Journal source types are appended to the shared check constraint (never rebuilt from a fixed list).

-- ============================================================ journal source types (append only)
DO $$
DECLARE
  v_def TEXT;
  v_vals TEXT[];
  v_new TEXT[];
  v TEXT;
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
   WHERE conrelid = 'accounting.journal_entries'::regclass AND conname = 'journal_entries_source_type_check';
  v_vals := (regexp_match(v_def, '''(\{[^'']*\})'''))[1]::text[];
  IF v_vals IS NULL THEN RAISE EXCEPTION 'Could not read journal_entries_source_type_check'; END IF;
  v_new := v_vals;
  FOREACH v IN ARRAY ARRAY['ar_receipt', 'ar_credit', 'ar_refund'] LOOP
    IF NOT v = ANY (v_new) THEN v_new := v_new || v; END IF;
  END LOOP;
  IF v_new <> v_vals THEN
    EXECUTE format('ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check, '
      || 'ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_new);
  END IF;
END;
$$;

-- ============================================================ tables
CREATE TABLE accounting.ar_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  credit_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  fee_enabled BOOLEAN NOT NULL DEFAULT false,
  fee_fixed NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fee_fixed >= 0),
  fee_annual_rate NUMERIC(7, 3) NOT NULL DEFAULT 0 CHECK (fee_annual_rate >= 0 AND fee_annual_rate <= 100),
  fee_grace_days INT NOT NULL DEFAULT 0 CHECK (fee_grace_days BETWEEN 0 AND 365),
  fee_cap NUMERIC(14, 2) CHECK (fee_cap IS NULL OR fee_cap > 0),
  fee_min_balance NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fee_min_balance >= 0),
  fee_mode TEXT NOT NULL DEFAULT 'suggest' CHECK (fee_mode IN ('suggest', 'auto')),
  fee_method TEXT NOT NULL DEFAULT 'invoice' CHECK (fee_method IN ('invoice', 'add_line')),
  fee_due_days INT NOT NULL DEFAULT 14 CHECK (fee_due_days BETWEEN 0 AND 120),
  fee_last_run DATE,
  fee_last_error TEXT,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Receipts, credit notes on account and refunds of credit: the credit-on-account ledger
CREATE TABLE accounting.ar_receipts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  kind TEXT NOT NULL CHECK (kind IN ('receipt', 'credit', 'refund')),
  number TEXT NOT NULL,
  entry_date DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  tax_amount NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (tax_amount >= 0),
  account_id UUID REFERENCES accounting.accounts(id),
  direct_payment_id UUID REFERENCES accounting.payments(id) ON DELETE SET NULL,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  entry_id UUID,
  feed_txn_id UUID REFERENCES accounting.feed_transactions(id) ON DELETE SET NULL,
  reference TEXT CHECK (length(reference) <= 200),
  reason TEXT CHECK (length(reason) <= 1000),
  voided_at TIMESTAMPTZ,
  voided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (kind <> 'credit' OR length(btrim(coalesce(reason, ''))) > 0),
  CHECK (kind = 'credit' OR account_id IS NOT NULL)
);
CREATE INDEX ar_receipts_customer ON accounting.ar_receipts (tenant_id, customer_id, entry_date DESC);

-- Each application of credit to an invoice (the payment row carries amount, date and void state)
CREATE TABLE accounting.ar_allocations (
  payment_id UUID PRIMARY KEY REFERENCES accounting.payments(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  receipt_id UUID REFERENCES accounting.ar_receipts(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ar_allocations_customer ON accounting.ar_allocations (tenant_id, customer_id);
CREATE INDEX ar_allocations_receipt ON accounting.ar_allocations (receipt_id) WHERE receipt_id IS NOT NULL;
CREATE INDEX ar_allocations_invoice ON accounting.ar_allocations (invoice_id);

-- One late charge per overdue invoice per month
CREATE TABLE accounting.late_fee_charges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  period DATE NOT NULL,
  as_of DATE NOT NULL,
  days_overdue INT NOT NULL DEFAULT 0,
  balance NUMERIC(14, 2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL,
  annual_rate NUMERIC(7, 3) NOT NULL DEFAULT 0,
  fixed_part NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fixed_part >= 0),
  interest_part NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (interest_part >= 0),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  interest_from DATE,
  interest_to DATE,
  status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'charged', 'dismissed')),
  fee_method TEXT CHECK (fee_method IN ('invoice', 'add_line')),
  fee_invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  note TEXT CHECK (length(note) <= 500),
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (invoice_id, period)
);
CREATE INDEX late_fee_charges_tenant ON accounting.late_fee_charges (tenant_id, status, period DESC);
CREATE INDEX late_fee_charges_fee_invoice ON accounting.late_fee_charges (fee_invoice_id) WHERE fee_invoice_id IS NOT NULL;

-- ============================================================ who
CREATE FUNCTION accounting.ar_is_member(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid());
$$;

CREATE FUNCTION accounting.ar_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT accounting.ar_is_member(p_tenant)
    AND access.gate(p_tenant, 'accounting.manage') <> 'deny'
    AND (accounting.fin_is_manager(p_tenant) OR access.gate(p_tenant, 'accounting.manage') = 'allow');
$$;

-- ============================================================ row level security
ALTER TABLE accounting.ar_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ar_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.ar_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.late_fee_charges ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['ar_settings', 'ar_receipts', 'ar_allocations', 'late_fee_charges'] LOOP
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (accounting.ar_is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row(%L)',
      t, CASE t WHEN 'ar_allocations' THEN 'payment_id' WHEN 'ar_settings' THEN 'tenant_id' ELSE 'id' END);
  END LOOP;
END;
$$;

-- ============================================================ helpers

-- The liability account that holds customer credit on account, created on first use
CREATE FUNCTION accounting.ar_credit_account(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v UUID;
  c INT;
BEGIN
  SELECT s.credit_account_id INTO v FROM accounting.ar_settings s
   JOIN accounting.accounts a ON a.id = s.credit_account_id AND a.tenant_id = s.tenant_id
   WHERE s.tenant_id = p_tenant;
  IF v IS NOT NULL THEN RETURN v; END IF;
  SELECT id INTO v FROM accounting.accounts
   WHERE tenant_id = p_tenant AND type = 'liability' AND lower(name) = 'customer credit on account' ORDER BY code LIMIT 1;
  IF v IS NULL THEN
    FOR c IN 2050..2099 LOOP
      IF accounting.account_by_code(p_tenant, c::text) IS NULL THEN
        v := accounting.migration_ensure_account(p_tenant, c::text, 'Customer credit on account', 'liability');
        EXIT;
      END IF;
    END LOOP;
  END IF;
  IF v IS NULL THEN RAISE EXCEPTION 'Add a liability account called Customer credit on account first'; END IF;
  INSERT INTO accounting.ar_settings (tenant_id, credit_account_id) VALUES (p_tenant, v)
    ON CONFLICT (tenant_id) DO UPDATE SET credit_account_id = EXCLUDED.credit_account_id;
  RETURN v;
END;
$$;

-- Credit on account a customer can still use
CREATE FUNCTION accounting.ar_credit_balance(p_tenant UUID, p_customer UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT sum(CASE WHEN r.kind = 'refund' THEN -r.amount ELSE r.amount END) FROM accounting.ar_receipts r
                   WHERE r.tenant_id = p_tenant AND r.customer_id = p_customer AND r.voided_at IS NULL AND r.direct_payment_id IS NULL), 0)
       - coalesce((SELECT sum(p.amount) FROM accounting.ar_allocations a JOIN accounting.payments p ON p.id = a.payment_id
                   WHERE a.tenant_id = p_tenant AND a.customer_id = p_customer AND p.voided_at IS NULL), 0);
$$;

CREATE FUNCTION accounting.ar_next_number(p_tenant UUID, p_prefix TEXT)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v TEXT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 871));
  SELECT p_prefix || lpad((coalesce(max(substring(number FROM '(\d+)$')::bigint), 0) + 1)::text, 4, '0') INTO v
    FROM accounting.ar_receipts WHERE tenant_id = p_tenant AND number LIKE p_prefix || '%';
  RETURN v;
END;
$$;

CREATE FUNCTION accounting.ar_customer_check(p_tenant UUID, p_customer UUID)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v TEXT;
BEGIN
  SELECT name INTO v FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;
  IF v IS NULL THEN RAISE EXCEPTION 'Choose a customer'; END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION accounting.ar_cash_check(p_tenant UUID, p_account UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose a cash or bank account';
  END IF;
END;
$$;

-- Turns an amount into invoice allocations. p_allocations null: oldest first over open base-currency invoices that are
-- not on hold. Otherwise [{invoice_id, amount}] checked against each invoice's balance and the total.
CREATE FUNCTION accounting.ar_plan(p_tenant UUID, p_customer UUID, p_amount NUMERIC, p_allocations JSONB)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  left_over NUMERIC := round(coalesce(p_amount, 0), 2);
  plan JSONB := '[]';
  r RECORD;
  a JSONB;
  amt NUMERIC;
  inv accounting.invoices;
  seen UUID[] := '{}';
BEGIN
  IF p_allocations IS NULL OR jsonb_typeof(p_allocations) <> 'array' THEN
    FOR r IN
      SELECT i.id, i.amount - i.amount_paid - i.amount_credited AS bal
      FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer AND i.status IN ('sent', 'partial') AND i.currency = base
        AND i.amount - i.amount_paid - i.amount_credited > 0 AND NOT accounting.invoice_on_hold(i.id)
      ORDER BY coalesce(i.due_date, i.invoice_date), i.invoice_date, i.invoice_number
    LOOP
      EXIT WHEN left_over <= 0;
      amt := least(left_over, r.bal);
      plan := plan || jsonb_build_object('invoice_id', r.id, 'amount', amt);
      left_over := left_over - amt;
    END LOOP;
    RETURN plan;
  END IF;

  FOR a IN SELECT x FROM jsonb_array_elements(p_allocations) x LOOP
    amt := round(coalesce(nullif(a->>'amount', '')::numeric, 0), 2);
    CONTINUE WHEN amt = 0;
    IF amt < 0 THEN RAISE EXCEPTION 'Allocations must be positive'; END IF;
    SELECT * INTO inv FROM accounting.invoices WHERE id = nullif(a->>'invoice_id', '')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND OR inv.customer_id IS DISTINCT FROM p_customer THEN RAISE EXCEPTION 'An invoice in the list is not this customer''s'; END IF;
    IF inv.id = ANY (seen) THEN RAISE EXCEPTION 'Invoice % is listed twice', inv.invoice_number; END IF;
    seen := seen || inv.id;
    IF inv.status NOT IN ('sent', 'partial') THEN RAISE EXCEPTION 'Invoice % is not open', inv.invoice_number; END IF;
    IF inv.currency <> base THEN RAISE EXCEPTION 'Invoice % is in %. Record foreign currency payments on the invoice itself.', inv.invoice_number, inv.currency; END IF;
    IF amt > inv.amount - inv.amount_paid - inv.amount_credited THEN
      RAISE EXCEPTION 'That is more than the % still owed on %', inv.amount - inv.amount_paid - inv.amount_credited, inv.invoice_number;
    END IF;
    plan := plan || jsonb_build_object('invoice_id', inv.id, 'amount', amt);
    left_over := left_over - amt;
  END LOOP;
  IF left_over < 0 THEN RAISE EXCEPTION 'The allocations add up to more than %', round(p_amount, 2); END IF;
  RETURN plan;
END;
$$;

-- Applies credit on account to one invoice: a payments row on the credit account, Dr credit / Cr Accounts Receivable
CREATE FUNCTION accounting.ar_apply_core(p_tenant UUID, p_customer UUID, p_invoice UUID, p_amount NUMERIC, p_date DATE,
  p_receipt UUID, p_reference TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  inv accounting.invoices;
  amt NUMERIC := round(p_amount, 2);
  bal NUMERIC;
  control_base NUMERIC;
  credit_acct UUID := accounting.ar_credit_account(p_tenant);
  new_id UUID;
  entry_lines JSONB;
BEGIN
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR inv.customer_id IS DISTINCT FROM p_customer THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('sent', 'partial') THEN RAISE EXCEPTION 'Invoice % is not open', inv.invoice_number; END IF;
  IF inv.currency <> accounting.base_currency(p_tenant) THEN RAISE EXCEPTION 'Invoice % is not in the main currency', inv.invoice_number; END IF;
  bal := inv.amount - inv.amount_paid - inv.amount_credited;
  IF amt <= 0 OR amt > bal THEN RAISE EXCEPTION 'That is more than the % still owed on %', bal, inv.invoice_number; END IF;
  control_base := accounting.settle_amount(amt, bal, inv.exchange_rate, inv.base_amount - inv.base_settled);

  INSERT INTO accounting.payments (tenant_id, invoice_id, account_id, payment_date, amount, reference, exchange_rate, base_amount, control_amount)
    VALUES (p_tenant, p_invoice, credit_acct, p_date, amt, left(coalesce(nullif(btrim(p_reference), ''), 'Credit on account'), 200), 1, amt, control_base)
    RETURNING id INTO new_id;

  entry_lines := jsonb_build_array(
    jsonb_build_object('account_id', credit_acct, 'debit', amt),
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1200'), 'credit', control_base));
  IF amt <> control_base THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7100'),
      'debit', greatest(control_base - amt, 0), 'credit', greatest(amt - control_base, 0));
  END IF;
  PERFORM accounting.insert_entry(p_tenant, p_date, 'Credit applied to ' || inv.invoice_number, 'payment', new_id, NULL, entry_lines);

  INSERT INTO accounting.ar_allocations (payment_id, tenant_id, customer_id, invoice_id, receipt_id, created_by)
    VALUES (new_id, p_tenant, p_customer, p_invoice, p_receipt, auth.uid());
  UPDATE accounting.invoices SET updated_at = now() WHERE id = p_invoice;
  RETURN new_id;
END;
$$;

-- Records one customer payment. Returns the receipt id.
CREATE FUNCTION accounting.ar_receive_core(p_tenant UUID, p_customer UUID, p_account UUID, p_date DATE, p_amount NUMERIC,
  p_reference TEXT, p_allocations JSONB, p_feed UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cust TEXT := accounting.ar_customer_check(p_tenant, p_customer);
  amt NUMERIC := round(coalesce(p_amount, 0), 2);
  plan JSONB;
  applied NUMERIC;
  rid UUID;
  pay UUID;
  entry UUID;
  num TEXT;
  ref TEXT := nullif(left(btrim(coalesce(p_reference, '')), 200), '');
  a JSONB;
BEGIN
  IF amt <= 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF p_date IS NULL THEN RAISE EXCEPTION 'Choose a date'; END IF;
  PERFORM accounting.ar_cash_check(p_tenant, p_account);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_customer::text, 871));
  plan := accounting.ar_plan(p_tenant, p_customer, amt, p_allocations);
  SELECT coalesce(sum((x->>'amount')::numeric), 0) INTO applied FROM jsonb_array_elements(plan) x;
  num := accounting.ar_next_number(p_tenant, 'RCT-');

  IF jsonb_array_length(plan) = 1 AND applied = amt THEN
    -- One invoice paid exactly: the same payment the invoice page records
    pay := accounting.record_payment(p_tenant, (plan->0->>'invoice_id')::uuid, NULL, p_account, p_date, amt, coalesce(ref, num), NULL);
    SELECT id INTO entry FROM accounting.journal_entries WHERE tenant_id = p_tenant AND source_type = 'payment' AND source_id = pay AND reversal_of IS NULL LIMIT 1;
    INSERT INTO accounting.ar_receipts (tenant_id, customer_id, kind, number, entry_date, amount, account_id, direct_payment_id, entry_id, feed_txn_id, reference, created_by)
      VALUES (p_tenant, p_customer, 'receipt', num, p_date, amt, p_account, pay, entry, p_feed, ref, auth.uid())
      RETURNING id INTO rid;
    RETURN rid;
  END IF;

  INSERT INTO accounting.ar_receipts (tenant_id, customer_id, kind, number, entry_date, amount, account_id, feed_txn_id, reference, created_by)
    VALUES (p_tenant, p_customer, 'receipt', num, p_date, amt, p_account, p_feed, ref, auth.uid())
    RETURNING id INTO rid;
  entry := accounting.insert_entry(p_tenant, p_date, 'Payment ' || num || ' from ' || cust, 'ar_receipt', rid, NULL, jsonb_build_array(
    jsonb_build_object('account_id', p_account, 'debit', amt),
    jsonb_build_object('account_id', accounting.ar_credit_account(p_tenant), 'credit', amt)));
  UPDATE accounting.ar_receipts SET entry_id = entry WHERE id = rid;
  FOR a IN SELECT x FROM jsonb_array_elements(plan) x LOOP
    PERFORM accounting.ar_apply_core(p_tenant, p_customer, (a->>'invoice_id')::uuid, (a->>'amount')::numeric, p_date, rid, coalesce(ref, num));
  END LOOP;
  RETURN rid;
END;
$$;

CREATE FUNCTION accounting.ar_receipt_json(p_receipt UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', r.id, 'number', r.number, 'kind', r.kind, 'date', r.entry_date, 'amount', r.amount, 'tax_amount', r.tax_amount,
    'customer_id', r.customer_id, 'customer', c.name, 'reference', r.reference, 'reason', r.reason,
    'account', (SELECT a.name FROM accounting.accounts a WHERE a.id = r.account_id),
    'voided', r.voided_at IS NOT NULL, 'from_bank_feed', r.feed_txn_id IS NOT NULL,
    'applied', CASE WHEN r.kind <> 'receipt' THEN 0
      WHEN r.direct_payment_id IS NOT NULL THEN (SELECT CASE WHEN p.voided_at IS NULL THEN p.amount ELSE 0 END FROM accounting.payments p WHERE p.id = r.direct_payment_id)
      ELSE coalesce((SELECT sum(p.amount) FROM accounting.ar_allocations x JOIN accounting.payments p ON p.id = x.payment_id
                     WHERE x.receipt_id = r.id AND p.voided_at IS NULL), 0) END,
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('payment_id', p.id, 'invoice_id', i.id, 'number', i.invoice_number,
        'amount', p.amount, 'voided', p.voided_at IS NOT NULL) ORDER BY i.invoice_date, i.invoice_number)
      FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
      WHERE p.id = r.direct_payment_id OR p.id IN (SELECT x.payment_id FROM accounting.ar_allocations x WHERE x.receipt_id = r.id)), '[]'::jsonb),
    'credit_left', accounting.ar_credit_balance(r.tenant_id, r.customer_id))
  FROM accounting.ar_receipts r JOIN accounting.customers c ON c.id = r.customer_id
  WHERE r.id = p_receipt;
$$;

-- ============================================================ receive payment RPCs

-- p_data: {customer_id, account_id, date, amount, reference, allocations: [{invoice_id, amount}] or null for oldest first}
CREATE FUNCTION accounting.ar_receive_payment(p_tenant UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  rid UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  rid := accounting.ar_receive_core(p_tenant, nullif(p_data->>'customer_id', '')::uuid, nullif(p_data->>'account_id', '')::uuid,
    coalesce(nullif(p_data->>'date', '')::date, current_date), nullif(p_data->>'amount', '')::numeric, p_data->>'reference',
    CASE WHEN jsonb_typeof(p_data->'allocations') = 'array' THEN p_data->'allocations' END, NULL);
  RETURN accounting.ar_receipt_json(rid);
END;
$$;

-- p_data: {customer_id, date, allocations or null for oldest first}
CREATE FUNCTION accounting.ar_apply_credit(p_tenant UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cust UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_date DATE := coalesce(nullif(p_data->>'date', '')::date, current_date);
  bal NUMERIC;
  plan JSONB;
  a JSONB;
  applied NUMERIC := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM accounting.ar_customer_check(p_tenant, cust);
  PERFORM pg_advisory_xact_lock(hashtextextended(cust::text, 871));
  bal := accounting.ar_credit_balance(p_tenant, cust);
  IF bal <= 0 THEN RAISE EXCEPTION 'This customer has no credit on account'; END IF;
  plan := accounting.ar_plan(p_tenant, cust, bal, CASE WHEN jsonb_typeof(p_data->'allocations') = 'array' THEN p_data->'allocations' END);
  IF jsonb_array_length(plan) = 0 THEN RAISE EXCEPTION 'There are no open invoices to apply the credit to'; END IF;
  FOR a IN SELECT x FROM jsonb_array_elements(plan) x LOOP
    PERFORM accounting.ar_apply_core(p_tenant, cust, (a->>'invoice_id')::uuid, (a->>'amount')::numeric, v_date, NULL, 'Credit on account');
    applied := applied + (a->>'amount')::numeric;
  END LOOP;
  RETURN jsonb_build_object('applied', applied, 'invoices', jsonb_array_length(plan), 'credit_left', accounting.ar_credit_balance(p_tenant, cust));
END;
$$;

-- A credit note on account (not against one invoice's balance). p_data: {customer_id, date, amount, reason, invoice_id (optional)}
-- With an invoice that carried tax, the same share of tax is credited, as accounting.issue_credit does.
CREATE FUNCTION accounting.ar_credit_note(p_tenant UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cust UUID := nullif(p_data->>'customer_id', '')::uuid;
  v_date DATE := coalesce(nullif(p_data->>'date', '')::date, current_date);
  amt NUMERIC := round(coalesce(nullif(p_data->>'amount', '')::numeric, 0), 2);
  reason TEXT := left(btrim(coalesce(p_data->>'reason', '')), 1000);
  inv accounting.invoices;
  tax NUMERIC := 0;
  rid UUID;
  num TEXT;
  entry UUID;
  entry_lines JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM accounting.ar_customer_check(p_tenant, cust);
  IF amt <= 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF reason = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  IF nullif(p_data->>'invoice_id', '') IS NOT NULL THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = (p_data->>'invoice_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND OR inv.customer_id IS DISTINCT FROM cust THEN RAISE EXCEPTION 'Invoice not found'; END IF;
    IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Choose a posted invoice'; END IF;
    IF inv.currency <> accounting.base_currency(p_tenant) THEN RAISE EXCEPTION 'Credit on account is kept in the main currency'; END IF;
    IF amt > inv.amount THEN RAISE EXCEPTION 'That is more than the invoice total of %', inv.amount; END IF;
    IF inv.amount > 0 THEN tax := round(amt * inv.tax_amount / inv.amount, 2); END IF;
  END IF;
  num := accounting.ar_next_number(p_tenant, 'CA-');
  INSERT INTO accounting.ar_receipts (tenant_id, customer_id, kind, number, entry_date, amount, tax_amount, invoice_id, reason, created_by)
    VALUES (p_tenant, cust, 'credit', num, v_date, amt, tax, inv.id, reason, auth.uid())
    RETURNING id INTO rid;
  entry_lines := jsonb_build_array(jsonb_build_object('account_id', accounting.ar_credit_account(p_tenant), 'credit', amt));
  IF amt - tax > 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', amt - tax,
      'cost_center_id', inv.cost_center_id);
  END IF;
  IF tax > 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2100'), 'debit', tax);
  END IF;
  entry := accounting.insert_entry(p_tenant, v_date, 'Credit note on account ' || num || coalesce(' for ' || inv.invoice_number, ''),
    'ar_credit', rid, NULL, entry_lines);
  UPDATE accounting.ar_receipts SET entry_id = entry WHERE id = rid;
  RETURN accounting.ar_receipt_json(rid);
END;
$$;

-- Pays credit on account back to the customer. p_data: {customer_id, account_id, date, amount, reference}
CREATE FUNCTION accounting.ar_refund_credit(p_tenant UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cust UUID := nullif(p_data->>'customer_id', '')::uuid;
  acct UUID := nullif(p_data->>'account_id', '')::uuid;
  v_date DATE := coalesce(nullif(p_data->>'date', '')::date, current_date);
  amt NUMERIC := round(coalesce(nullif(p_data->>'amount', '')::numeric, 0), 2);
  bal NUMERIC;
  rid UUID;
  num TEXT;
  entry UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM accounting.ar_customer_check(p_tenant, cust);
  PERFORM accounting.ar_cash_check(p_tenant, acct);
  IF amt <= 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(cust::text, 871));
  bal := accounting.ar_credit_balance(p_tenant, cust);
  IF amt > bal THEN RAISE EXCEPTION 'The customer only has % on account', bal; END IF;
  num := accounting.ar_next_number(p_tenant, 'RF-');
  INSERT INTO accounting.ar_receipts (tenant_id, customer_id, kind, number, entry_date, amount, account_id, reference, created_by)
    VALUES (p_tenant, cust, 'refund', num, v_date, amt, acct, nullif(left(btrim(coalesce(p_data->>'reference', '')), 200), ''), auth.uid())
    RETURNING id INTO rid;
  entry := accounting.insert_entry(p_tenant, v_date, 'Refund of credit ' || num, 'ar_refund', rid, NULL, jsonb_build_array(
    jsonb_build_object('account_id', accounting.ar_credit_account(p_tenant), 'debit', amt),
    jsonb_build_object('account_id', acct, 'credit', amt)));
  UPDATE accounting.ar_receipts SET entry_id = entry WHERE id = rid;
  RETURN accounting.ar_receipt_json(rid);
END;
$$;

-- Undo one application of credit to an invoice; the amount goes back on account
CREATE FUNCTION accounting.ar_unapply(p_tenant UUID, p_payment UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cust UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT customer_id INTO cust FROM accounting.ar_allocations WHERE payment_id = p_payment AND tenant_id = p_tenant;
  IF cust IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM accounting.void_payment(p_tenant, p_payment);
  RETURN jsonb_build_object('credit_left', accounting.ar_credit_balance(p_tenant, cust));
END;
$$;

-- Void a receipt, a credit note on account or a refund (the delete path; history is kept)
CREATE FUNCTION accounting.ar_void(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r accounting.ar_receipts;
  p RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM accounting.ar_receipts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.voided_at IS NOT NULL THEN RAISE EXCEPTION '% is already voided', r.number; END IF;
  IF EXISTS (SELECT 1 FROM accounting.bank_lines b JOIN accounting.journal_lines l ON l.id = b.journal_line_id
             WHERE l.entry_id = r.entry_id AND b.status <> 'unmatched') THEN
    RAISE EXCEPTION '% is matched to a bank line. Unmatch it on the banking page first.', r.number;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(r.customer_id::text, 871));

  IF r.direct_payment_id IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM accounting.payments WHERE id = r.direct_payment_id AND voided_at IS NULL) THEN
      PERFORM accounting.void_payment(p_tenant, r.direct_payment_id);
    END IF;
  ELSE
    FOR p IN SELECT x.payment_id FROM accounting.ar_allocations x JOIN accounting.payments y ON y.id = x.payment_id
             WHERE x.receipt_id = r.id AND y.voided_at IS NULL LOOP
      PERFORM accounting.void_payment(p_tenant, p.payment_id);
    END LOOP;
    IF r.kind IN ('receipt', 'credit') AND accounting.ar_credit_balance(p_tenant, r.customer_id) < r.amount THEN
      RAISE EXCEPTION 'Part of the credit from % was used on other invoices. Undo those applications first.', r.number;
    END IF;
    IF r.entry_id IS NOT NULL THEN PERFORM accounting.reverse_entry(r.entry_id); END IF;
  END IF;
  UPDATE accounting.ar_receipts SET voided_at = now(), voided_by = auth.uid() WHERE id = r.id;
  RETURN jsonb_build_object('number', r.number, 'credit_left', accounting.ar_credit_balance(p_tenant, r.customer_id));
END;
$$;

-- One money-in bank feed line paying several invoices. p_data: {customer_id, allocations or null for oldest first}
CREATE FUNCTION accounting.ar_match_feed_line(p_tenant UUID, p_txn UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t accounting.feed_transactions;
  bank accounting.bank_lines;
  rid UUID;
  r accounting.ar_receipts;
  jl UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.feed_transactions WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank line not found'; END IF;
  IF t.status <> 'review' THEN RAISE EXCEPTION 'This line has already been dealt with'; END IF;
  SELECT * INTO bank FROM accounting.bank_lines WHERE id = t.bank_line_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The statement line for this transaction is missing'; END IF;
  IF bank.status <> 'unmatched' THEN RAISE EXCEPTION 'This line was already matched on the banking page'; END IF;
  IF bank.amount <= 0 THEN RAISE EXCEPTION 'Only money in can pay invoices'; END IF;

  rid := accounting.ar_receive_core(p_tenant, nullif(p_data->>'customer_id', '')::uuid, bank.account_id, bank.line_date, bank.amount,
    left('Bank: ' || t.description, 120), CASE WHEN jsonb_typeof(p_data->'allocations') = 'array' THEN p_data->'allocations' END, t.id);
  SELECT * INTO r FROM accounting.ar_receipts WHERE id = rid;
  SELECT l.id INTO jl FROM accounting.journal_lines l WHERE l.entry_id = r.entry_id AND l.account_id = bank.account_id AND l.debit - l.credit = bank.amount LIMIT 1;
  IF jl IS NULL THEN RAISE EXCEPTION 'The payment was recorded but its entry could not be found'; END IF;
  PERFORM accounting.match_bank_line(p_tenant, bank.id, jl);
  UPDATE accounting.feed_transactions SET status = 'matched', entry_id = r.entry_id,
    payment_id = coalesce(r.direct_payment_id, (SELECT x.payment_id FROM accounting.ar_allocations x WHERE x.receipt_id = rid ORDER BY x.created_at LIMIT 1)),
    decided_by = auth.uid(), decided_at = now()
   WHERE id = t.id;
  RETURN accounting.ar_receipt_json(rid);
END;
$$;

-- ============================================================ late fees

-- What each overdue invoice would be charged as of a date (nothing is written)
CREATE FUNCTION accounting.late_fee_calc(p_tenant UUID, p_as_of DATE)
RETURNS TABLE (invoice_id UUID, customer_id UUID, number TEXT, customer TEXT, currency TEXT, due DATE, days_overdue INT,
  balance NUMERIC, annual_rate NUMERIC, fixed_part NUMERIC, interest_part NUMERIC, amount NUMERIC, interest_from DATE,
  interest_to DATE, charged_before NUMERIC, done_this_month BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH s AS (SELECT * FROM accounting.ar_settings WHERE tenant_id = p_tenant),
  inv AS (
    SELECT i.id, i.customer_id, i.invoice_number, coalesce(c.name, i.customer_name) AS customer, i.currency,
      coalesce(i.due_date, i.invoice_date) AS due, i.amount - i.amount_paid - i.amount_credited AS bal
    FROM accounting.invoices i
    CROSS JOIN s
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.customer_id IS NOT NULL
      AND i.amount - i.amount_paid - i.amount_credited > 0
      AND i.amount - i.amount_paid - i.amount_credited >= s.fee_min_balance
      AND coalesce(i.due_date, i.invoice_date) + s.fee_grace_days < p_as_of
      AND NOT accounting.invoice_on_hold(i.id)
      AND NOT EXISTS (SELECT 1 FROM accounting.late_fee_charges f WHERE f.fee_invoice_id = i.id AND f.fee_method = 'invoice')
  ),
  -- Charges that count toward the cap and the one-off fixed fee: suggested or raised (not on a voided fee invoice).
  -- Interest restarts after the last period charged or waived, so waived interest stays waived.
  prior AS (
    SELECT f.invoice_id,
      coalesce(sum(f.amount) FILTER (WHERE f.status IN ('suggested', 'charged') AND coalesce(fi.status, '') <> 'void'), 0) AS total,
      coalesce(bool_or(f.fixed_part > 0) FILTER (WHERE f.status IN ('suggested', 'charged') AND coalesce(fi.status, '') <> 'void'), false) AS had_fixed,
      max(f.interest_to) FILTER (WHERE f.status = 'dismissed' OR coalesce(fi.status, '') <> 'void') AS last_to
    FROM accounting.late_fee_charges f
    LEFT JOIN accounting.invoices fi ON fi.id = f.fee_invoice_id
    WHERE f.tenant_id = p_tenant
    GROUP BY f.invoice_id
  ),
  raw AS (
    SELECT inv.*, s.fee_annual_rate AS rate, coalesce(p.total, 0) AS before,
      CASE WHEN s.fee_fixed > 0 AND NOT coalesce(p.had_fixed, false) THEN s.fee_fixed ELSE 0 END AS fixed_raw,
      greatest(coalesce(p.last_to, inv.due), inv.due) AS i_from,
      CASE WHEN s.fee_cap IS NULL THEN NULL ELSE greatest(s.fee_cap - coalesce(p.total, 0), 0) END AS room
    FROM inv CROSS JOIN s LEFT JOIN prior p ON p.invoice_id = inv.id
  ),
  calc AS (
    SELECT raw.*,
      CASE WHEN raw.rate > 0 AND p_as_of > raw.i_from THEN round(raw.bal * raw.rate / 100 * (p_as_of - raw.i_from) / 365.0, 2) ELSE 0 END AS interest_raw
    FROM raw
  ),
  capped AS (
    SELECT calc.*,
      CASE WHEN room IS NULL THEN fixed_raw ELSE least(fixed_raw, room) END AS fixed_v
    FROM calc
  ),
  final AS (
    SELECT capped.*,
      CASE WHEN room IS NULL THEN interest_raw ELSE greatest(least(interest_raw, room - fixed_v), 0) END AS interest_v
    FROM capped
  )
  SELECT f.id, f.customer_id, f.invoice_number, f.customer, f.currency, f.due, (p_as_of - f.due)::int, f.bal, f.rate,
    f.fixed_v, f.interest_v, f.fixed_v + f.interest_v, CASE WHEN f.interest_v > 0 THEN f.i_from END,
    CASE WHEN f.interest_v > 0 THEN p_as_of END, f.before,
    EXISTS (SELECT 1 FROM accounting.late_fee_charges x WHERE x.invoice_id = f.id AND x.period = date_trunc('month', p_as_of)::date)
  FROM final f
  WHERE f.fixed_v + f.interest_v >= 0.01
  ORDER BY f.due, f.invoice_number;
$$;

-- Turns a suggested charge into a small invoice, or an added line on the customer's open draft
CREATE FUNCTION accounting.late_fee_issue_core(p_charge UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  f accounting.late_fee_charges;
  s accounting.ar_settings;
  inv accounting.invoices;
  line JSONB;
  label TEXT;
  draft UUID;
  fee_id UUID;
  method TEXT := 'invoice';
BEGIN
  SELECT * INTO f FROM accounting.late_fee_charges WHERE id = p_charge FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF f.status <> 'suggested' THEN RAISE EXCEPTION 'This charge has already been dealt with'; END IF;
  SELECT * INTO s FROM accounting.ar_settings WHERE tenant_id = f.tenant_id;
  SELECT * INTO inv FROM accounting.invoices WHERE id = f.invoice_id;
  label := concat_ws(' and ',
    CASE WHEN f.fixed_part > 0 THEN 'Late payment fee' END,
    CASE WHEN f.interest_part > 0 THEN 'interest at ' || trim(to_char(f.annual_rate, 'FM990.999'), '.') || '% a year from '
      || to_char(f.interest_from, 'FMDD Mon YYYY') || ' to ' || to_char(f.interest_to, 'FMDD Mon YYYY') END)
    || ' on overdue invoice ' || inv.invoice_number;
  label := upper(left(label, 1)) || substring(label FROM 2);
  line := jsonb_build_object('description', label, 'quantity', 1, 'unit_price', f.amount);

  IF coalesce(s.fee_method, 'invoice') = 'add_line' THEN
    SELECT id INTO draft FROM accounting.invoices
     WHERE tenant_id = f.tenant_id AND customer_id = inv.customer_id AND status = 'draft' AND currency = inv.currency
     ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
    IF draft IS NOT NULL THEN
      UPDATE accounting.invoices SET line_items = line_items || jsonb_build_array(line), updated_at = now() WHERE id = draft;
      fee_id := draft;
      method := 'add_line';
    END IF;
  END IF;
  IF fee_id IS NULL THEN
    fee_id := accounting.issue_invoice_from_lines(f.tenant_id, inv.customer_id, current_date, current_date + coalesce(s.fee_due_days, 14),
      inv.currency, inv.exchange_rate, inv.cost_center_id, jsonb_build_array(line), 'Late payment charges on ' || inv.invoice_number, true);
  END IF;
  UPDATE accounting.late_fee_charges SET status = 'charged', fee_invoice_id = fee_id, fee_method = method, note = NULL,
    decided_by = auth.uid(), decided_at = now()
   WHERE id = f.id;
  RETURN fee_id;
END;
$$;

-- Records this month's charges; in auto mode they are raised straight away
CREATE FUNCTION accounting.late_fee_run_core(p_tenant UUID, p_as_of DATE)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s accounting.ar_settings;
  r RECORD;
  cid UUID;
  created INT := 0;
  charged INT := 0;
  failed INT := 0;
BEGIN
  SELECT * INTO s FROM accounting.ar_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.fee_enabled THEN RETURN jsonb_build_object('created', 0, 'charged', 0, 'failed', 0, 'enabled', false); END IF;
  FOR r IN SELECT * FROM accounting.late_fee_calc(p_tenant, p_as_of) c WHERE NOT c.done_this_month LOOP
    cid := NULL;
    INSERT INTO accounting.late_fee_charges (tenant_id, invoice_id, customer_id, period, as_of, days_overdue, balance, currency,
        annual_rate, fixed_part, interest_part, amount, interest_from, interest_to)
      VALUES (p_tenant, r.invoice_id, r.customer_id, date_trunc('month', p_as_of)::date, p_as_of, r.days_overdue, r.balance, r.currency,
        r.annual_rate, r.fixed_part, r.interest_part, r.amount, r.interest_from, r.interest_to)
      ON CONFLICT (invoice_id, period) DO NOTHING
      RETURNING id INTO cid;
    CONTINUE WHEN cid IS NULL;
    created := created + 1;
    IF s.fee_mode = 'auto' THEN
      BEGIN
        PERFORM accounting.late_fee_issue_core(cid);
        charged := charged + 1;
      EXCEPTION WHEN OTHERS THEN
        UPDATE accounting.late_fee_charges SET note = left('Could not raise it: ' || SQLERRM, 500) WHERE id = cid;
        failed := failed + 1;
      END;
    END IF;
  END LOOP;
  UPDATE accounting.ar_settings SET fee_last_run = p_as_of, fee_last_error = NULL WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('created', created, 'charged', charged, 'failed', failed, 'enabled', true);
END;
$$;

-- Cron: the 1st of each month, every company that has late fees switched on
CREATE FUNCTION accounting.late_fee_monthly_run()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t UUID;
  n INT := 0;
BEGIN
  FOR t IN SELECT s.tenant_id FROM accounting.ar_settings s
           WHERE s.fee_enabled AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false) LOOP
    BEGIN
      PERFORM accounting.late_fee_run_core(t, current_date);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE accounting.ar_settings SET fee_last_error = left(SQLERRM, 500) WHERE tenant_id = t;
    END;
  END LOOP;
  RETURN n;
END;
$$;

CREATE FUNCTION accounting.late_fee_save_settings(p_tenant UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_fixed NUMERIC := round(coalesce(nullif(p_data->>'fee_fixed', '')::numeric, 0), 2);
  v_rate NUMERIC := round(coalesce(nullif(p_data->>'fee_annual_rate', '')::numeric, 0), 3);
  v_on BOOLEAN := coalesce((p_data->>'fee_enabled')::boolean, false);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_on AND v_fixed = 0 AND v_rate = 0 THEN RAISE EXCEPTION 'Enter a fixed fee, an interest rate, or both'; END IF;
  INSERT INTO accounting.ar_settings (tenant_id, fee_enabled, fee_fixed, fee_annual_rate, fee_grace_days, fee_cap, fee_min_balance,
      fee_mode, fee_method, fee_due_days, updated_by, updated_at)
    VALUES (p_tenant, v_on, v_fixed, v_rate,
      coalesce(nullif(p_data->>'fee_grace_days', '')::int, 0),
      nullif(round(coalesce(nullif(p_data->>'fee_cap', '')::numeric, 0), 2), 0),
      round(coalesce(nullif(p_data->>'fee_min_balance', '')::numeric, 0), 2),
      coalesce(nullif(p_data->>'fee_mode', ''), 'suggest'),
      coalesce(nullif(p_data->>'fee_method', ''), 'invoice'),
      coalesce(nullif(p_data->>'fee_due_days', '')::int, 14), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET fee_enabled = EXCLUDED.fee_enabled, fee_fixed = EXCLUDED.fee_fixed,
      fee_annual_rate = EXCLUDED.fee_annual_rate, fee_grace_days = EXCLUDED.fee_grace_days, fee_cap = EXCLUDED.fee_cap,
      fee_min_balance = EXCLUDED.fee_min_balance, fee_mode = EXCLUDED.fee_mode, fee_method = EXCLUDED.fee_method,
      fee_due_days = EXCLUDED.fee_due_days, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN (SELECT to_jsonb(s) FROM accounting.ar_settings s WHERE s.tenant_id = p_tenant);
END;
$$;

CREATE FUNCTION accounting.late_fee_preview(p_tenant UUID, p_as_of DATE)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(c)) FROM accounting.late_fee_calc(p_tenant, coalesce(p_as_of, current_date)) c), '[]'::jsonb);
END;
$$;

CREATE FUNCTION accounting.late_fee_run(p_tenant UUID, p_as_of DATE)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_as_of, current_date) > current_date THEN RAISE EXCEPTION 'Choose today or an earlier date'; END IF;
  RETURN accounting.late_fee_run_core(p_tenant, coalesce(p_as_of, current_date));
END;
$$;

CREATE FUNCTION accounting.late_fee_charge(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  fee UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.late_fee_charges WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  fee := accounting.late_fee_issue_core(p_id);
  RETURN (SELECT jsonb_build_object('invoice_id', i.id, 'number', i.invoice_number, 'status', i.status, 'method', f.fee_method)
          FROM accounting.late_fee_charges f JOIN accounting.invoices i ON i.id = f.fee_invoice_id WHERE f.id = p_id);
END;
$$;

CREATE FUNCTION accounting.late_fee_dismiss(p_tenant UUID, p_id UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.late_fee_charges SET status = 'dismissed', note = nullif(left(btrim(coalesce(p_note, '')), 500), ''),
    decided_by = auth.uid(), decided_at = now()
   WHERE id = p_id AND tenant_id = p_tenant AND status = 'suggested';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a suggested charge can be waived'; END IF;
END;
$$;

-- Delete path for charges that never reached an invoice. A raised charge is undone by voiding its fee invoice.
CREATE FUNCTION accounting.late_fee_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.late_fee_charges WHERE id = p_id AND tenant_id = p_tenant AND status IN ('suggested', 'dismissed');
  IF NOT FOUND THEN RAISE EXCEPTION 'A raised charge cannot be deleted. Void its invoice instead.'; END IF;
END;
$$;

-- The sentence the overdue reminder adds about late charges ('' when there is nothing to say)
CREATE FUNCTION accounting.late_fee_reminder_line(p_tenant UUID, p_number TEXT)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  inv accounting.invoices;
  s accounting.ar_settings;
  total NUMERIC;
  docs TEXT;
  terms TEXT;
BEGIN
  SELECT * INTO inv FROM accounting.invoices WHERE tenant_id = p_tenant AND invoice_number = p_number;
  IF NOT FOUND THEN RETURN ''; END IF;
  IF EXISTS (SELECT 1 FROM accounting.late_fee_charges WHERE fee_invoice_id = inv.id AND fee_method = 'invoice') THEN RETURN ''; END IF;
  SELECT sum(f.amount), string_agg(DISTINCT fi.invoice_number, ', ') FILTER (WHERE f.fee_method = 'invoice')
    INTO total, docs
    FROM accounting.late_fee_charges f JOIN accounting.invoices fi ON fi.id = f.fee_invoice_id
   WHERE f.invoice_id = inv.id AND f.status = 'charged' AND fi.status <> 'void';
  IF coalesce(total, 0) > 0 THEN
    RETURN E'\n\nLate payment charges of ' || inv.currency || ' ' || to_char(total, 'FM999,999,999,990.00')
      || ' have been added for this invoice' || CASE WHEN docs IS NOT NULL THEN ' (' || docs || ')' ELSE ' on your next invoice' END || '.';
  END IF;
  SELECT * INTO s FROM accounting.ar_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.fee_enabled OR inv.amount - inv.amount_paid - inv.amount_credited < s.fee_min_balance THEN RETURN ''; END IF;
  terms := concat_ws(' and ',
    CASE WHEN s.fee_fixed > 0 THEN 'a late payment fee of ' || inv.currency || ' ' || to_char(s.fee_fixed, 'FM999,999,990.00') END,
    CASE WHEN s.fee_annual_rate > 0 THEN 'interest at ' || trim(to_char(s.fee_annual_rate, 'FM990.999'), '.') || '% a year' END);
  IF terms = '' THEN RETURN ''; END IF;
  RETURN E'\n\nUnder our payment terms, ' || terms || ' may be added once an invoice is '
    || CASE WHEN s.fee_grace_days > 0 THEN 'more than ' || s.fee_grace_days || ' days overdue' ELSE 'overdue' END || '.';
END;
$$;

-- reminder_text: unchanged apart from the late charge sentence on overdue reminders
CREATE OR REPLACE FUNCTION accounting.reminder_text(p_tenant uuid, p_step text, p_message text, p_customer text, p_number text,
  p_amount numeric, p_currency text, p_due date, p_link text, OUT subject text, OUT body text)
RETURNS record
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  company TEXT := (SELECT name FROM public.tenants WHERE id = p_tenant);
  amount TEXT := p_currency || ' ' || to_char(p_amount, 'FM999,999,999,990.00');
  due TEXT := to_char(p_due, 'FMDD Mon YYYY');
  days INT := greatest(current_date - p_due, 0);
  pay TEXT := CASE WHEN p_link IS NULL THEN '' ELSE E'\n\nPay online in a minute: ' || p_link END;
  hello TEXT := 'Hello ' || coalesce(nullif(btrim(p_customer), ''), 'there') || ',';
  fee TEXT := '';
  tpl TEXT;
  v_at INT;
BEGIN
  IF p_step = 'before' THEN
    subject := 'Invoice ' || p_number || ' from ' || company || ' is due on ' || due;
    body := hello || E'\n\nA quick note that invoice ' || p_number || ' for ' || amount || ' is due on ' || due || '.' || pay
      || E'\n\nIf you have already paid, thank you, and please ignore this message.\n\n' || company;
  ELSIF p_step = 'due' THEN
    subject := 'Invoice ' || p_number || ' from ' || company || ' is due today';
    body := hello || E'\n\nInvoice ' || p_number || ' for ' || amount || ' is due today.' || pay
      || E'\n\nIf you have already paid, thank you, and please ignore this message.\n\n' || company;
  ELSE
    BEGIN
      fee := coalesce(accounting.late_fee_reminder_line(p_tenant, p_number), '');
    EXCEPTION WHEN OTHERS THEN
      fee := '';
    END;
    -- The late charge sentence goes where the message says {late_fees}, else after the {total} line, else at the end
    tpl := coalesce(p_message, hello || E'\n\nInvoice {invoices} is now past due.{late_fees}\n\n{company}');
    IF position('{late_fees}' IN tpl) > 0 THEN
      tpl := replace(tpl, '{late_fees}', fee);
      fee := '';
    ELSIF fee <> '' AND position('{total}' IN tpl) > 0 THEN
      v_at := position('{total}' IN tpl);
      tpl := overlay(tpl PLACING '{total}' || fee FROM v_at FOR 7);
      fee := '';
    END IF;
    subject := 'Payment reminder: invoice ' || p_number || ' from ' || company;
    body := replace(replace(replace(replace(replace(tpl,
      '{customer}', coalesce(nullif(btrim(p_customer), ''), 'there')),
      '{invoices}', p_number || ': ' || amount || ', due ' || due),
      '{total}', amount),
      '{days}', days::text),
      '{company}', company) || fee || pay;
  END IF;
END;
$function$;

-- ============================================================ read RPCs

CREATE FUNCTION accounting.ar_overview(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  credit_acct UUID;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT credit_account_id INTO credit_acct FROM accounting.ar_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'currency', base,
    'can_manage', accounting.ar_manager(p_tenant),
    'credit_account', (SELECT jsonb_build_object('code', a.code, 'name', a.name) FROM accounting.accounts a WHERE a.id = credit_acct),
    'customers', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'open', coalesce(o.open, 0), 'overdue', coalesce(o.overdue, 0),
          'invoices', coalesce(o.n, 0), 'credit', accounting.ar_credit_balance(p_tenant, c.id)) ORDER BY c.name)
      FROM accounting.customers c
      LEFT JOIN LATERAL (
        SELECT sum(i.amount - i.amount_paid - i.amount_credited) AS open, count(*) AS n,
          sum(i.amount - i.amount_paid - i.amount_credited) FILTER (WHERE coalesce(i.due_date, i.invoice_date) < current_date) AS overdue
        FROM accounting.invoices i
        WHERE i.customer_id = c.id AND i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base
      ) o ON true
      WHERE c.tenant_id = p_tenant AND (c.is_active OR coalesce(o.n, 0) > 0)), '[]'::jsonb),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb),
    'receipts', coalesce((SELECT jsonb_agg(accounting.ar_receipt_json(x.id) ORDER BY x.entry_date DESC, x.created_at DESC)
      FROM (SELECT r.id, r.entry_date, r.created_at FROM accounting.ar_receipts r WHERE r.tenant_id = p_tenant
            ORDER BY r.entry_date DESC, r.created_at DESC LIMIT 200) x), '[]'::jsonb),
    'feed_lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'date', t.txn_date, 'amount', t.amount, 'description', t.description,
          'counterparty', t.counterparty, 'reference', t.reference, 'account', a.name) ORDER BY t.txn_date DESC)
      FROM (SELECT * FROM accounting.feed_transactions WHERE tenant_id = p_tenant AND status = 'review' AND amount > 0
            ORDER BY txn_date DESC LIMIT 100) t
      JOIN accounting.accounts a ON a.id = t.account_id), '[]'::jsonb),
    'settings', (SELECT jsonb_build_object('fee_enabled', s.fee_enabled, 'fee_fixed', s.fee_fixed, 'fee_annual_rate', s.fee_annual_rate,
        'fee_grace_days', s.fee_grace_days, 'fee_cap', s.fee_cap, 'fee_min_balance', s.fee_min_balance, 'fee_mode', s.fee_mode,
        'fee_method', s.fee_method, 'fee_due_days', s.fee_due_days, 'fee_last_run', s.fee_last_run, 'fee_last_error', s.fee_last_error)
      FROM accounting.ar_settings s WHERE s.tenant_id = p_tenant),
    'charges', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'invoice_id', f.invoice_id, 'number', i.invoice_number,
          'customer', coalesce(c.name, i.customer_name), 'period', f.period, 'as_of', f.as_of, 'days_overdue', f.days_overdue,
          'balance', f.balance, 'currency', f.currency, 'fixed_part', f.fixed_part, 'interest_part', f.interest_part, 'amount', f.amount,
          'interest_from', f.interest_from, 'interest_to', f.interest_to, 'status', f.status, 'note', f.note, 'fee_method', f.fee_method,
          'fee_invoice_id', f.fee_invoice_id, 'fee_number', fi.invoice_number, 'fee_voided', fi.status = 'void')
          ORDER BY f.period DESC, f.created_at DESC)
      FROM (SELECT * FROM accounting.late_fee_charges WHERE tenant_id = p_tenant ORDER BY period DESC, created_at DESC LIMIT 300) f
      JOIN accounting.invoices i ON i.id = f.invoice_id
      LEFT JOIN accounting.customers c ON c.id = f.customer_id
      LEFT JOIN accounting.invoices fi ON fi.id = f.fee_invoice_id), '[]'::jsonb),
    'stats', jsonb_build_object(
      'open', coalesce((SELECT sum(i.amount - i.amount_paid - i.amount_credited) FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base), 0),
      'overdue', coalesce((SELECT sum(i.amount - i.amount_paid - i.amount_credited) FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base AND coalesce(i.due_date, i.invoice_date) < current_date), 0),
      'received_30d', coalesce((SELECT sum(r.amount) FROM accounting.ar_receipts r
        WHERE r.tenant_id = p_tenant AND r.kind = 'receipt' AND r.voided_at IS NULL AND r.entry_date > current_date - 30), 0),
      'fees_suggested', coalesce((SELECT sum(f.amount) FROM accounting.late_fee_charges f WHERE f.tenant_id = p_tenant AND f.status = 'suggested'), 0),
      'fees_charged_12m', coalesce((SELECT sum(f.amount) FROM accounting.late_fee_charges f WHERE f.tenant_id = p_tenant AND f.status = 'charged'
        AND f.period > current_date - 365), 0)));
END;
$$;

CREATE FUNCTION accounting.ar_customer(p_tenant UUID, p_customer UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'credit', accounting.ar_credit_balance(p_tenant, p_customer),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date,
          'due', coalesce(i.due_date, i.invoice_date), 'total', i.amount, 'balance', i.amount - i.amount_paid - i.amount_credited,
          'days_overdue', greatest(current_date - coalesce(i.due_date, i.invoice_date), 0), 'on_hold', accounting.invoice_on_hold(i.id),
          'is_fee', EXISTS (SELECT 1 FROM accounting.late_fee_charges f WHERE f.fee_invoice_id = i.id AND f.fee_method = 'invoice'))
          ORDER BY coalesce(i.due_date, i.invoice_date), i.invoice_date, i.invoice_number)
      FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer AND i.status IN ('sent', 'partial') AND i.currency = base
        AND i.amount - i.amount_paid - i.amount_credited > 0), '[]'::jsonb),
    'other_currency', (SELECT count(*) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer
        AND i.status IN ('sent', 'partial') AND i.currency <> base),
    'paid_invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'number', x.invoice_number, 'total', x.amount)) FROM (
        SELECT i.id, i.invoice_number, i.amount FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer
          AND i.status IN ('sent', 'partial', 'paid') AND i.currency = base ORDER BY i.invoice_date DESC LIMIT 50) x), '[]'::jsonb),
    'applications', coalesce((SELECT jsonb_agg(jsonb_build_object('payment_id', p.id, 'invoice_id', i.id, 'number', i.invoice_number,
          'date', p.payment_date, 'amount', p.amount, 'receipt', r.number) ORDER BY p.payment_date DESC, p.created_at DESC)
      FROM accounting.ar_allocations a JOIN accounting.payments p ON p.id = a.payment_id AND p.voided_at IS NULL
      JOIN accounting.invoices i ON i.id = a.invoice_id
      LEFT JOIN accounting.ar_receipts r ON r.id = a.receipt_id
      WHERE a.tenant_id = p_tenant AND a.customer_id = p_customer), '[]'::jsonb));
END;
$$;

-- ============================================================ grants
REVOKE EXECUTE ON FUNCTION accounting.ar_credit_account(UUID), accounting.ar_next_number(UUID, TEXT),
  accounting.ar_customer_check(UUID, UUID), accounting.ar_cash_check(UUID, UUID), accounting.ar_plan(UUID, UUID, NUMERIC, JSONB),
  accounting.ar_apply_core(UUID, UUID, UUID, NUMERIC, DATE, UUID, TEXT),
  accounting.ar_receive_core(UUID, UUID, UUID, DATE, NUMERIC, TEXT, JSONB, UUID), accounting.ar_receipt_json(UUID),
  accounting.ar_credit_balance(UUID, UUID), accounting.late_fee_calc(UUID, DATE), accounting.late_fee_issue_core(UUID),
  accounting.late_fee_run_core(UUID, DATE), accounting.late_fee_monthly_run(), accounting.late_fee_reminder_line(UUID, TEXT)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.ar_is_member(UUID), accounting.ar_manager(UUID),
  accounting.ar_receive_payment(UUID, JSONB), accounting.ar_apply_credit(UUID, JSONB), accounting.ar_credit_note(UUID, JSONB),
  accounting.ar_refund_credit(UUID, JSONB), accounting.ar_unapply(UUID, UUID), accounting.ar_void(UUID, UUID),
  accounting.ar_match_feed_line(UUID, UUID, JSONB), accounting.ar_overview(UUID), accounting.ar_customer(UUID, UUID),
  accounting.late_fee_save_settings(UUID, JSONB), accounting.late_fee_preview(UUID, DATE), accounting.late_fee_run(UUID, DATE),
  accounting.late_fee_charge(UUID, UUID), accounting.late_fee_dismiss(UUID, UUID, TEXT), accounting.late_fee_delete(UUID, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ar_is_member(UUID), accounting.ar_manager(UUID),
  accounting.ar_receive_payment(UUID, JSONB), accounting.ar_apply_credit(UUID, JSONB), accounting.ar_credit_note(UUID, JSONB),
  accounting.ar_refund_credit(UUID, JSONB), accounting.ar_unapply(UUID, UUID), accounting.ar_void(UUID, UUID),
  accounting.ar_match_feed_line(UUID, UUID, JSONB), accounting.ar_overview(UUID), accounting.ar_customer(UUID, UUID),
  accounting.late_fee_save_settings(UUID, JSONB), accounting.late_fee_preview(UUID, DATE), accounting.late_fee_run(UUID, DATE),
  accounting.late_fee_charge(UUID, UUID), accounting.late_fee_dismiss(UUID, UUID, TEXT), accounting.late_fee_delete(UUID, UUID)
  TO authenticated;

-- Late charges on the 1st of each month
SELECT cron.schedule('ar-late-fees-monthly', '25 5 1 * *', 'SELECT accounting.late_fee_monthly_run()');

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
