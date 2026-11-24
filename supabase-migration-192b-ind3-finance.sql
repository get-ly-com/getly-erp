-- Run after supabase-migration-174 (loans) and 188.
-- Industry features for banks, credit unions and cooperatives (pack bank_coop) and for underwriting insurers (pack insurer).
-- Every rate, limit and provision percentage is a setting the institution enters. Nothing here connects to a real bank.
--
-- BANK / CO-OP
-- 1. Member deposit accounts. Products are savings or fixed deposit with a yearly rate the institution sets.
--      deposit     Dr cash or bank / Cr 2361 Member Deposits
--      withdrawal  Dr 2361 / Cr cash or bank
--    Maker-checker: a deposit or withdrawal above the approval limit waits until a different owner or admin approves it.
--    Fixed deposits take one placement and pay out only on or after maturity.
-- 2. Interest. Accrual works out interest day by day on each day's closing balance (365 or 360 day year, a setting):
--      accrue  Dr 5201 Interest on Deposits / Cr 2362 Deposit Interest Payable
--      post    Dr 2362 / Cr 2361 (credited to each member's account)
-- 3. Teller day close. A teller opens a till on a cash account, takes cash deposits and withdrawals through it and closes
--    with a cash count. A difference posts to 6901 Cash Over and Short.
-- 4. Loan portfolio report. Ages the existing loans (accounting.loans from migration 174) by days overdue, applies the
--    provision percentage the company enters for each age band, and can post the change in the allowance:
--      Dr 6461 Loan Loss Provision / Cr 1226 Loan Loss Allowance (or the reverse when it falls).
--
-- INSURER
-- 5. Products and policies. A policy has a cover period, premium and number of instalments. Each instalment covers its own
--    slice of the period. Premium invoices are ordinary invoices (Dr 1200 / Cr 4000 when sent), never twice per instalment.
-- 6. Reinsurance. Each policy carries the share ceded to reinsurers (a setting, defaulting from the product).
--      on issue          Dr 5311 Reinsurance Premium Ceded / Cr 2391 Due to Reinsurers  (premium x share)
--      on claim payment  Dr 1241 Reinsurance Recoverable / Cr 5301 Claims Expense      (paid x share)
-- 7. Unearned premium. For every invoiced instalment, the part of its period still to run is unearned. The report can post
--    the change:  Dr 4000 / Cr 2371 Unearned Premium Reserve (or the reverse).
-- 8. Claims: notified, reserved (Dr 5301 / Cr 2381 Claims Reserve), approved, paid (Dr 2381 / Cr bank, any excess to 5301,
--    any reserve left over released). Approving an amount above the claim approval limit needs someone other than the
--    person who recorded the claim.
-- Reads need membership (non-viewer, like the loan pages); tellers (members) can make requests; anything else that
-- touches the books needs an owner or admin.

-- Accounts --------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.fin_account(p_tenant uuid, p_code text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF v_id IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
    SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
      ('1226', 'Loan Loss Allowance', 'asset'), ('1241', 'Reinsurance Recoverable', 'asset'),
      ('2361', 'Member Deposits', 'liability'), ('2362', 'Deposit Interest Payable', 'liability'),
      ('2371', 'Unearned Premium Reserve', 'liability'), ('2381', 'Claims Reserve', 'liability'),
      ('2391', 'Due to Reinsurers', 'liability'), ('5201', 'Interest on Deposits', 'expense'),
      ('5301', 'Claims Expense', 'expense'), ('5311', 'Reinsurance Premium Ceded', 'expense'),
      ('6461', 'Loan Loss Provision', 'expense'), ('6901', 'Cash Over and Short', 'expense'),
      ('4000', 'Sales Revenue', 'revenue')) a(code, name, type)
    WHERE a.code = p_code
    ON CONFLICT (tenant_id, code) DO NOTHING;
    SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  END IF;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Account % is missing', p_code; END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.fin_balance(p_tenant uuid, p_code text)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(sum(jl.debit - jl.credit), 0) FROM accounting.journal_lines jl
  JOIN accounting.accounts a ON a.id = jl.account_id WHERE jl.tenant_id = p_tenant AND a.tenant_id = p_tenant AND a.code = p_code;
$$;

-- Journal sources: add ours to whatever the list holds now
DO $$
DECLARE v_vals text[];
BEGIN
  -- The definition reads either ARRAY['a'::text, ...] or '{a,b,...}'::text[]; take the names from both forms
  SELECT array_agg(DISTINCT m[1]) INTO v_vals
  FROM pg_constraint c, regexp_matches(replace(replace(replace(pg_get_constraintdef(c.oid), '{', ','), '}', ','), '''', ','), '([a-z_]+)', 'g') m
  WHERE c.conname = 'journal_entries_source_type_check' AND c.conrelid = 'accounting.journal_entries'::regclass
    AND m[1] NOT IN ('check', 'source_type', 'any', 'text', 'array');
  IF coalesce(array_length(v_vals, 1), 0) < 20 THEN RAISE EXCEPTION 'Could not read the journal source list'; END IF;
  v_vals := ARRAY(SELECT DISTINCT x FROM unnest(v_vals || ARRAY['deposit_txn', 'deposit_interest', 'teller_close', 'loan_provision',
    'insurance_ceded', 'insurance_upr', 'claim_reserve', 'claim_payment']) x ORDER BY x);
  EXECUTE 'ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check';
  EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_vals);
END $$;

-- Tables ----------------------------------------------------------------------------------------
CREATE TABLE accounting.fin_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  approval_limit numeric NOT NULL DEFAULT 0 CHECK (approval_limit >= 0),
  claim_approval_limit numeric NOT NULL DEFAULT 0 CHECK (claim_approval_limit >= 0),
  day_basis int NOT NULL DEFAULT 365 CHECK (day_basis IN (360, 365)),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.deposit_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  kind text NOT NULL CHECK (kind IN ('savings', 'fixed')),
  annual_rate numeric NOT NULL CHECK (annual_rate >= 0 AND annual_rate <= 100),
  term_months int CHECK (term_months BETWEEN 1 AND 600),
  min_balance numeric NOT NULL DEFAULT 0 CHECK (min_balance >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name),
  CHECK (kind = 'savings' OR term_months IS NOT NULL)
);

CREATE TABLE accounting.deposit_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  product_id uuid NOT NULL REFERENCES accounting.deposit_products(id),
  contact_id uuid NOT NULL REFERENCES crm.contacts(id),
  kind text NOT NULL CHECK (kind IN ('savings', 'fixed')),
  annual_rate numeric NOT NULL CHECK (annual_rate >= 0 AND annual_rate <= 100),
  opened_on date NOT NULL,
  maturity_date date,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  balance numeric NOT NULL DEFAULT 0 CHECK (balance >= 0),
  accrued_unposted numeric NOT NULL DEFAULT 0,
  accrued_through date,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE accounting.teller_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  cash_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  business_date date NOT NULL,
  opening_cash numeric NOT NULL DEFAULT 0 CHECK (opening_cash >= 0),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  expected_cash numeric,
  counted_cash numeric,
  difference numeric,
  count_detail jsonb,
  close_note text CHECK (length(close_note) <= 500),
  close_entry_id uuid REFERENCES accounting.journal_entries(id),
  opened_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz,
  closed_by uuid
);
CREATE UNIQUE INDEX teller_sessions_one_open ON accounting.teller_sessions (tenant_id, user_id) WHERE status = 'open';

CREATE TABLE accounting.deposit_txns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounting.deposit_accounts(id),
  kind text NOT NULL CHECK (kind IN ('deposit', 'withdrawal', 'interest')),
  amount numeric NOT NULL CHECK (amount > 0),
  txn_date date NOT NULL,
  cash_account_id uuid REFERENCES accounting.accounts(id),
  session_id uuid REFERENCES accounting.teller_sessions(id),
  reference text CHECK (length(reference) <= 120),
  status text NOT NULL CHECK (status IN ('pending', 'posted', 'rejected')),
  made_by uuid,
  checked_by uuid,
  checked_at timestamptz,
  check_note text CHECK (length(check_note) <= 300),
  entry_id uuid REFERENCES accounting.journal_entries(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (kind = 'interest' OR cash_account_id IS NOT NULL)
);
CREATE INDEX ON accounting.deposit_txns (tenant_id, account_id, txn_date);
CREATE INDEX ON accounting.deposit_txns (tenant_id, status);
CREATE INDEX ON accounting.deposit_txns (session_id);

CREATE TABLE accounting.deposit_interest_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('accrual', 'posting')),
  run_date date NOT NULL,
  accounts int NOT NULL,
  total numeric NOT NULL,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('pending', 'posted', 'rejected')),
  checked_by uuid,
  checked_at timestamptz,
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.deposit_accruals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounting.deposit_accounts(id),
  run_id uuid NOT NULL REFERENCES accounting.deposit_interest_runs(id),
  from_date date NOT NULL,
  to_date date NOT NULL,
  rate numeric NOT NULL,
  amount numeric NOT NULL
);
CREATE INDEX ON accounting.deposit_accruals (tenant_id, account_id);
ALTER TABLE accounting.deposit_txns ADD COLUMN run_id uuid REFERENCES accounting.deposit_interest_runs(id);
CREATE INDEX ON accounting.deposit_txns (run_id);

CREATE TABLE accounting.loan_provision_rates (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bucket text NOT NULL CHECK (bucket IN ('current', 'd1_30', 'd31_60', 'd61_90', 'd91_180', 'd180_plus')),
  rate numeric NOT NULL CHECK (rate >= 0 AND rate <= 100),
  PRIMARY KEY (tenant_id, bucket)
);

CREATE TABLE accounting.loan_provision_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  required numeric NOT NULL,
  previous numeric NOT NULL,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  line text NOT NULL DEFAULT 'general' CHECK (length(line) <= 60),
  term_months int NOT NULL DEFAULT 12 CHECK (term_months BETWEEN 1 AND 120),
  reinsurance_share numeric NOT NULL DEFAULT 0 CHECK (reinsurance_share >= 0 AND reinsurance_share <= 100),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE accounting.ins_policies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  product_id uuid NOT NULL REFERENCES accounting.ins_products(id),
  contact_id uuid NOT NULL REFERENCES crm.contacts(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  start_date date NOT NULL,
  end_date date NOT NULL,
  sum_insured numeric NOT NULL CHECK (sum_insured > 0),
  premium numeric NOT NULL CHECK (premium > 0),
  instalments int NOT NULL CHECK (instalments BETWEEN 1 AND 24),
  reinsurance_share numeric NOT NULL DEFAULT 0 CHECK (reinsurance_share >= 0 AND reinsurance_share <= 100),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  cancelled_on date,
  ceded_entry_id uuid REFERENCES accounting.journal_entries(id),
  notes text CHECK (length(notes) <= 1000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (end_date >= start_date)
);

CREATE TABLE accounting.ins_premium_schedule (
  policy_id uuid NOT NULL REFERENCES accounting.ins_policies(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  n int NOT NULL,
  due_date date NOT NULL,
  period_start date NOT NULL,
  period_end date NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  invoice_id uuid REFERENCES accounting.invoices(id),
  cancelled boolean NOT NULL DEFAULT false,
  PRIMARY KEY (policy_id, n),
  CHECK (period_end >= period_start)
);
CREATE INDEX ON accounting.ins_premium_schedule (tenant_id, due_date);

CREATE TABLE accounting.ins_upr_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  upr numeric NOT NULL,
  previous numeric NOT NULL,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  policy_id uuid NOT NULL REFERENCES accounting.ins_policies(id),
  loss_date date NOT NULL,
  notified_on date NOT NULL,
  description text NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 2000),
  claimed_amount numeric CHECK (claimed_amount >= 0),
  status text NOT NULL DEFAULT 'notified' CHECK (status IN ('notified', 'approved', 'paid', 'rejected')),
  reserve numeric NOT NULL DEFAULT 0 CHECK (reserve >= 0),
  approved_amount numeric CHECK (approved_amount >= 0),
  approved_by uuid,
  approved_at timestamptz,
  decision_note text CHECK (length(decision_note) <= 500),
  paid_amount numeric,
  paid_on date,
  cash_account_id uuid REFERENCES accounting.accounts(id),
  pay_entry_id uuid REFERENCES accounting.journal_entries(id),
  recovery numeric NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE accounting.ins_claim_reserve_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  claim_id uuid NOT NULL REFERENCES accounting.ins_claims(id),
  change numeric NOT NULL,
  reserve_after numeric NOT NULL,
  note text CHECK (length(note) <= 300),
  entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.ins_claim_reserve_moves (claim_id);

-- RLS on: all writes go through the functions below
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['fin_settings', 'deposit_products', 'deposit_accounts', 'teller_sessions', 'deposit_txns', 'deposit_interest_runs',
    'deposit_accruals', 'loan_provision_rates', 'loan_provision_runs', 'ins_products', 'ins_policies', 'ins_premium_schedule',
    'ins_upr_runs', 'ins_claims', 'ins_claim_reserve_moves'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Helpers ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.fin_settings_row(p_tenant uuid)
 RETURNS accounting.fin_settings LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_settings;
BEGIN
  INSERT INTO accounting.fin_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.fin_settings WHERE tenant_id = p_tenant;
  RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.fin_is_manager(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
$$;

CREATE OR REPLACE FUNCTION accounting.ensure_customer(p_tenant uuid, p_contact uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE ct crm.contacts; v_customer uuid;
BEGIN
  SELECT * INTO ct FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the person from your contacts'; END IF;
  v_customer := ct.customer_id;
  IF v_customer IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant) THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, ct.name, ct.email, ct.phone) RETURNING id INTO v_customer;
    UPDATE crm.contacts SET customer_id = v_customer, updated_at = now() WHERE id = ct.id;
  END IF;
  RETURN v_customer;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_fin_settings(p_tenant uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fin_settings_row(p_tenant);
  IF nullif(p_data->>'approval_limit', '')::numeric < 0 OR nullif(p_data->>'claim_approval_limit', '')::numeric < 0 THEN
    RAISE EXCEPTION 'Limits cannot be below zero';
  END IF;
  IF coalesce(nullif(p_data->>'day_basis', '')::int, 365) NOT IN (360, 365) THEN RAISE EXCEPTION 'Choose a 360 or 365 day year'; END IF;
  UPDATE accounting.fin_settings SET
    approval_limit = coalesce(round(nullif(p_data->>'approval_limit', '')::numeric, 2), approval_limit),
    claim_approval_limit = coalesce(round(nullif(p_data->>'claim_approval_limit', '')::numeric, 2), claim_approval_limit),
    day_basis = coalesce(nullif(p_data->>'day_basis', '')::int, day_basis), updated_at = now()
  WHERE tenant_id = p_tenant;
END;
$$;

-- Deposit products and accounts -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_deposit_product(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_kind text := p_data->>'kind'; v_rate numeric := nullif(p_data->>'annual_rate', '')::numeric;
  v_term int := nullif(p_data->>'term_months', '')::int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Give the product a name'; END IF;
  IF coalesce(v_kind, '') NOT IN ('savings', 'fixed') THEN RAISE EXCEPTION 'Choose savings or fixed deposit'; END IF;
  IF v_rate IS NULL OR v_rate < 0 OR v_rate > 100 THEN RAISE EXCEPTION 'Enter the yearly interest rate you pay (0 to 100 percent)'; END IF;
  IF v_kind = 'fixed' AND (v_term IS NULL OR v_term NOT BETWEEN 1 AND 600) THEN RAISE EXCEPTION 'Enter the fixed deposit term in months'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.deposit_products (tenant_id, name, kind, annual_rate, term_months, min_balance)
      VALUES (p_tenant, btrim(p_data->>'name'), v_kind, v_rate, CASE WHEN v_kind = 'fixed' THEN v_term END,
        coalesce(round(nullif(p_data->>'min_balance', '')::numeric, 2), 0))
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.deposit_products SET name = btrim(p_data->>'name'), annual_rate = v_rate,
      term_months = CASE WHEN kind = 'fixed' THEN v_term END,
      min_balance = coalesce(round(nullif(p_data->>'min_balance', '')::numeric, 2), min_balance),
      active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.open_deposit_account(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE pr accounting.deposit_products; v_id uuid; v_num int; v_open date := coalesce(nullif(p_data->>'opened_on', '')::date, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pr FROM accounting.deposit_products WHERE id = nullif(p_data->>'product_id', '')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a deposit product'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = nullif(p_data->>'contact_id', '')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the member from your contacts';
  END IF;
  IF v_open > current_date THEN RAISE EXCEPTION 'The opening date cannot be in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19201));
  SELECT coalesce(max(number), 1000) + 1 INTO v_num FROM accounting.deposit_accounts WHERE tenant_id = p_tenant;
  INSERT INTO accounting.deposit_accounts (tenant_id, number, product_id, contact_id, kind, annual_rate, opened_on, maturity_date, accrued_through)
    VALUES (p_tenant, v_num, pr.id, (p_data->>'contact_id')::uuid, pr.kind, pr.annual_rate, v_open,
      CASE WHEN pr.kind = 'fixed' THEN (v_open + make_interval(months => pr.term_months))::date END, v_open)
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- Change the rate on one account (from a date the institution chooses: interest accrued so far keeps the old rate)
CREATE OR REPLACE FUNCTION accounting.set_deposit_rate(p_tenant uuid, p_account uuid, p_rate numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_rate IS NULL OR p_rate < 0 OR p_rate > 100 THEN RAISE EXCEPTION 'Enter a rate between 0 and 100 percent'; END IF;
  UPDATE accounting.deposit_accounts SET annual_rate = p_rate WHERE id = p_account AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Open account not found'; END IF;
END;
$$;

-- Posts a deposit or withdrawal that has passed its checks. Internal only.
CREATE OR REPLACE FUNCTION accounting.post_deposit_txn(p_txn uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.deposit_txns; a accounting.deposit_accounts; v_entry uuid; v_who text; v_dep uuid; v_min numeric;
BEGIN
  SELECT * INTO t FROM accounting.deposit_txns WHERE id = p_txn FOR UPDATE;
  SELECT * INTO a FROM accounting.deposit_accounts WHERE id = t.account_id FOR UPDATE;
  IF a.status <> 'open' THEN RAISE EXCEPTION 'This account is closed'; END IF;
  SELECT min_balance INTO v_min FROM accounting.deposit_products WHERE id = a.product_id;
  IF t.kind = 'withdrawal' THEN
    IF a.kind = 'fixed' AND t.txn_date < a.maturity_date THEN RAISE EXCEPTION 'A fixed deposit pays out on or after %', a.maturity_date; END IF;
    IF a.balance - t.amount < (CASE WHEN a.kind = 'fixed' THEN 0 ELSE coalesce(v_min, 0) END) THEN
      RAISE EXCEPTION 'Not enough in the account: balance %, minimum to keep %', a.balance, CASE WHEN a.kind = 'fixed' THEN 0 ELSE coalesce(v_min, 0) END;
    END IF;
  END IF;
  SELECT name INTO v_who FROM crm.contacts WHERE id = a.contact_id;
  v_dep := accounting.fin_account(t.tenant_id, '2361');
  v_entry := accounting.insert_entry(t.tenant_id, t.txn_date,
    left(initcap(t.kind) || ' account ' || a.number || ' (' || coalesce(v_who, 'member') || ')' || coalesce(' - ' || t.reference, ''), 300),
    'deposit_txn', t.id, NULL,
    CASE WHEN t.kind = 'deposit' THEN jsonb_build_array(
      jsonb_build_object('account_id', t.cash_account_id, 'debit', t.amount), jsonb_build_object('account_id', v_dep, 'credit', t.amount))
    ELSE jsonb_build_array(
      jsonb_build_object('account_id', v_dep, 'debit', t.amount), jsonb_build_object('account_id', t.cash_account_id, 'credit', t.amount)) END);
  UPDATE accounting.deposit_accounts SET balance = balance + CASE WHEN t.kind = 'deposit' THEN t.amount ELSE -t.amount END WHERE id = a.id;
  UPDATE accounting.deposit_txns SET status = 'posted', entry_id = v_entry WHERE id = t.id;
  RETURN v_entry;
END;
$$;

-- A teller or officer records a deposit or withdrawal. Up to the approval limit it posts at once; above it, it waits.
CREATE OR REPLACE FUNCTION accounting.request_deposit_txn(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  a accounting.deposit_accounts; s accounting.teller_sessions; st accounting.fin_settings; v_id uuid;
  v_kind text := p_data->>'kind'; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'txn_date', '')::date, current_date); v_cash uuid; v_session uuid; v_pending numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(v_kind, '') NOT IN ('deposit', 'withdrawal') THEN RAISE EXCEPTION 'Choose deposit or withdrawal'; END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  SELECT * INTO a FROM accounting.deposit_accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account not found'; END IF;
  IF a.status <> 'open' THEN RAISE EXCEPTION 'This account is closed'; END IF;
  IF v_date < a.opened_on THEN RAISE EXCEPTION 'The date is before the account was opened'; END IF;

  IF nullif(p_data->>'session_id', '') IS NOT NULL THEN
    SELECT * INTO s FROM accounting.teller_sessions WHERE id = (p_data->>'session_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND OR s.status <> 'open' THEN RAISE EXCEPTION 'Open your till first'; END IF;
    IF s.user_id <> auth.uid() THEN RAISE EXCEPTION 'You can only take cash through your own till'; END IF;
    v_cash := s.cash_account_id; v_session := s.id; v_date := s.business_date;
  ELSE
    v_cash := nullif(p_data->>'cash_account_id', '')::uuid;
    PERFORM accounting.check_cash_account(p_tenant, v_cash);
  END IF;

  IF a.kind = 'fixed' THEN
    IF v_kind = 'deposit' AND (a.balance > 0 OR EXISTS (SELECT 1 FROM accounting.deposit_txns WHERE account_id = a.id AND kind = 'deposit' AND status <> 'rejected')) THEN
      RAISE EXCEPTION 'A fixed deposit takes one placement. Open a new fixed deposit for more money.';
    END IF;
    IF v_kind = 'withdrawal' AND v_date < a.maturity_date THEN RAISE EXCEPTION 'A fixed deposit pays out on or after %', a.maturity_date; END IF;
  END IF;
  IF v_kind = 'withdrawal' THEN
    SELECT coalesce(sum(amount), 0) INTO v_pending FROM accounting.deposit_txns WHERE account_id = a.id AND kind = 'withdrawal' AND status = 'pending';
    IF v_amt + v_pending > a.balance THEN RAISE EXCEPTION 'Not enough in the account: balance %, already waiting to go out %', a.balance, v_pending; END IF;
  END IF;

  st := accounting.fin_settings_row(p_tenant);
  INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, session_id, reference, status, made_by)
    VALUES (p_tenant, a.id, v_kind, v_amt, v_date, v_cash, v_session, nullif(btrim(left(p_data->>'reference', 120)), ''),
      'pending', auth.uid())
    RETURNING id INTO v_id;
  IF v_amt > st.approval_limit THEN
    RETURN jsonb_build_object('id', v_id, 'status', 'pending', 'limit', st.approval_limit);
  END IF;
  -- Within the limit: posts at once, through the same path an approval uses
  PERFORM accounting.post_deposit_txn(v_id);
  RETURN jsonb_build_object('id', v_id, 'status', 'posted');
END;
$$;

-- The checker: a different owner or admin approves or rejects a waiting movement
CREATE OR REPLACE FUNCTION accounting.check_deposit_txn(p_tenant uuid, p_txn uuid, p_approve boolean, p_note text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.deposit_txns;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.deposit_txns WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transaction not found'; END IF;
  IF t.status <> 'pending' THEN RAISE EXCEPTION 'This one has already been decided'; END IF;
  IF t.made_by = auth.uid() THEN RAISE EXCEPTION 'Someone other than the person who entered it must approve it'; END IF;
  UPDATE accounting.deposit_txns SET checked_by = auth.uid(), checked_at = now(), check_note = nullif(btrim(left(p_note, 300)), '') WHERE id = t.id;
  IF NOT coalesce(p_approve, false) THEN
    UPDATE accounting.deposit_txns SET status = 'rejected' WHERE id = t.id;
    RETURN 'rejected';
  END IF;
  PERFORM accounting.post_deposit_txn(t.id);
  RETURN 'posted';
END;
$$;

-- Interest accrual: day by day on each day's closing balance, through the date given (fixed deposits stop at maturity)
CREATE OR REPLACE FUNCTION accounting.accrue_deposit_interest(p_tenant uuid, p_through date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE st accounting.fin_settings; a record; v_to date; v_amt numeric; v_total numeric := 0; v_n int := 0; v_run uuid; v_entry uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19202));
  st := accounting.fin_settings_row(p_tenant);
  INSERT INTO accounting.deposit_interest_runs (tenant_id, kind, run_date, accounts, total) VALUES (p_tenant, 'accrual', p_through, 0, 0) RETURNING id INTO v_run;
  FOR a IN SELECT * FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open'
      AND coalesce(accrued_through, opened_on) < p_through ORDER BY number FOR UPDATE LOOP
    v_to := CASE WHEN a.kind = 'fixed' THEN least(p_through, a.maturity_date) ELSE p_through END;
    CONTINUE WHEN v_to <= coalesce(a.accrued_through, a.opened_on);
    -- each day d in (accrued_through, v_to] earns on the balance at the end of day d - 1
    SELECT round(coalesce(sum(b.bal), 0) * a.annual_rate / 100 / st.day_basis, 2) INTO v_amt
    FROM (SELECT (SELECT coalesce(sum(CASE WHEN t.kind = 'withdrawal' THEN -t.amount ELSE t.amount END), 0)
                  FROM accounting.deposit_txns t WHERE t.account_id = a.id AND t.status = 'posted' AND t.txn_date < d::date) AS bal
          FROM generate_series(coalesce(a.accrued_through, a.opened_on) + 1, v_to, interval '1 day') d) b;
    UPDATE accounting.deposit_accounts SET accrued_through = v_to, accrued_unposted = accrued_unposted + v_amt WHERE id = a.id;
    IF v_amt > 0 THEN
      INSERT INTO accounting.deposit_accruals (tenant_id, account_id, run_id, from_date, to_date, rate, amount)
        VALUES (p_tenant, a.id, v_run, coalesce(a.accrued_through, a.opened_on) + 1, v_to, a.annual_rate, v_amt);
      v_total := v_total + v_amt; v_n := v_n + 1;
    END IF;
  END LOOP;
  IF v_total > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_through, 'Interest accrued on member deposits through ' || to_char(p_through, 'DD Mon YYYY'),
      'deposit_interest', v_run, NULL, jsonb_build_array(
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5201'), 'debit', v_total),
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2362'), 'credit', v_total)));
  END IF;
  UPDATE accounting.deposit_interest_runs SET accounts = v_n, total = v_total, entry_id = v_entry WHERE id = v_run;
  RETURN jsonb_build_object('accounts', v_n, 'total', v_total);
END;
$$;

-- Interest posting: credits accrued interest to each member's account.
-- Maker-checker: when the total is above the approval limit the run waits for a different owner or admin.
CREATE OR REPLACE FUNCTION accounting.do_post_deposit_interest(p_tenant uuid, p_run uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r accounting.deposit_interest_runs; a record; v_total numeric := 0; v_n int := 0; v_entry uuid;
BEGIN
  SELECT * INTO r FROM accounting.deposit_interest_runs WHERE id = p_run FOR UPDATE;
  FOR a IN SELECT * FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open' AND accrued_unposted > 0 FOR UPDATE LOOP
    INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, reference, status, made_by, checked_by, checked_at, run_id)
      VALUES (p_tenant, a.id, 'interest', a.accrued_unposted, r.run_date, 'Interest credited', 'posted', r.made_by,
        CASE WHEN r.status = 'pending' THEN auth.uid() END, CASE WHEN r.status = 'pending' THEN now() END, r.id);
    UPDATE accounting.deposit_accounts SET balance = balance + accrued_unposted, accrued_unposted = 0 WHERE id = a.id;
    v_total := v_total + a.accrued_unposted; v_n := v_n + 1;
  END LOOP;
  IF v_total > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, r.run_date, 'Interest credited to member accounts', 'deposit_interest', r.id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2362'), 'debit', v_total),
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2361'), 'credit', v_total)));
    UPDATE accounting.deposit_txns SET entry_id = v_entry WHERE run_id = r.id;
  END IF;
  UPDATE accounting.deposit_interest_runs SET status = 'posted', accounts = v_n, total = v_total, entry_id = v_entry,
    checked_by = CASE WHEN r.status = 'pending' THEN auth.uid() END, checked_at = CASE WHEN r.status = 'pending' THEN now() END WHERE id = r.id;
  RETURN jsonb_build_object('id', r.id, 'status', 'posted', 'accounts', v_n, 'total', v_total);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.post_deposit_interest(p_tenant uuid, p_date date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE st accounting.fin_settings; v_total numeric; v_n int; v_run uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19202));
  IF EXISTS (SELECT 1 FROM accounting.deposit_interest_runs WHERE tenant_id = p_tenant AND kind = 'posting' AND status = 'pending') THEN
    RAISE EXCEPTION 'An interest posting is already waiting for approval';
  END IF;
  SELECT coalesce(sum(accrued_unposted), 0), count(*) FILTER (WHERE accrued_unposted > 0) INTO v_total, v_n
    FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open';
  IF v_total <= 0 THEN RAISE EXCEPTION 'There is no accrued interest to credit. Run the accrual first.'; END IF;
  st := accounting.fin_settings_row(p_tenant);
  INSERT INTO accounting.deposit_interest_runs (tenant_id, kind, run_date, accounts, total, status)
    VALUES (p_tenant, 'posting', p_date, v_n, v_total, 'pending') RETURNING id INTO v_run;
  IF v_total > st.approval_limit THEN
    RETURN jsonb_build_object('id', v_run, 'status', 'pending', 'accounts', v_n, 'total', v_total, 'limit', st.approval_limit);
  END IF;
  UPDATE accounting.deposit_interest_runs SET status = 'posted' WHERE id = v_run;
  RETURN accounting.do_post_deposit_interest(p_tenant, v_run);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.check_interest_posting(p_tenant uuid, p_run uuid, p_approve boolean)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r accounting.deposit_interest_runs; v_now numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19202));
  SELECT * INTO r FROM accounting.deposit_interest_runs WHERE id = p_run AND tenant_id = p_tenant AND kind = 'posting' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Interest posting not found'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This one has already been decided'; END IF;
  IF r.made_by = auth.uid() THEN RAISE EXCEPTION 'Someone other than the person who started it must approve it'; END IF;
  IF NOT coalesce(p_approve, false) THEN
    UPDATE accounting.deposit_interest_runs SET status = 'rejected', checked_by = auth.uid(), checked_at = now() WHERE id = r.id;
    RETURN 'rejected';
  END IF;
  -- If more interest was accrued since, the approver must see the new total
  SELECT coalesce(sum(accrued_unposted), 0) INTO v_now FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND status = 'open';
  IF v_now <> r.total THEN
    RAISE EXCEPTION 'Accrued interest has changed since this was started (now %). Reject it and start a new posting.', v_now;
  END IF;
  PERFORM accounting.do_post_deposit_interest(p_tenant, r.id);
  RETURN 'posted';
END;
$$;

CREATE OR REPLACE FUNCTION accounting.close_deposit_account(p_tenant uuid, p_account uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE a accounting.deposit_accounts;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.deposit_accounts WHERE id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status <> 'open' THEN RAISE EXCEPTION 'Open account not found'; END IF;
  IF a.balance <> 0 OR a.accrued_unposted <> 0 THEN RAISE EXCEPTION 'Pay out the balance and any interest before closing the account'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.deposit_txns WHERE account_id = a.id AND status = 'pending') THEN RAISE EXCEPTION 'Decide the waiting transactions first'; END IF;
  UPDATE accounting.deposit_accounts SET status = 'closed' WHERE id = a.id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.deposit_statement(p_tenant uuid, p_account uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.deposit_accounts WHERE id = p_account AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Account not found'; END IF;
  RETURN jsonb_build_object(
    'txns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'kind', t.kind, 'amount', t.amount, 'txn_date', t.txn_date, 'status', t.status,
        'reference', t.reference, 'running', CASE WHEN t.status = 'posted' THEN sum(CASE WHEN t.status <> 'posted' THEN 0 WHEN t.kind = 'withdrawal' THEN -t.amount ELSE t.amount END)
          OVER (ORDER BY t.txn_date, t.created_at) END) ORDER BY t.txn_date DESC, t.created_at DESC)
      FROM accounting.deposit_txns t WHERE t.account_id = p_account), '[]'),
    'accruals', coalesce((SELECT jsonb_agg(jsonb_build_object('from_date', from_date, 'to_date', to_date, 'rate', rate, 'amount', amount) ORDER BY to_date DESC)
      FROM accounting.deposit_accruals WHERE account_id = p_account), '[]'));
END;
$$;

-- Teller tills ----------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.open_teller_session(p_tenant uuid, p_cash_account uuid, p_opening numeric)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM accounting.check_cash_account(p_tenant, p_cash_account);
  IF p_opening IS NULL OR p_opening < 0 THEN RAISE EXCEPTION 'Enter the cash you start the day with'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.teller_sessions WHERE tenant_id = p_tenant AND user_id = auth.uid() AND status = 'open') THEN
    RAISE EXCEPTION 'You already have an open till. Close it first.';
  END IF;
  INSERT INTO accounting.teller_sessions (tenant_id, user_id, cash_account_id, business_date, opening_cash)
    VALUES (p_tenant, auth.uid(), p_cash_account, current_date, round(p_opening, 2)) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.teller_expected(p_session uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT s.opening_cash + coalesce((SELECT sum(CASE WHEN t.kind = 'deposit' THEN t.amount ELSE -t.amount END)
    FROM accounting.deposit_txns t WHERE t.session_id = s.id AND t.status = 'posted'), 0)
  FROM accounting.teller_sessions s WHERE s.id = p_session;
$$;

-- Day close with a cash count. p_count is {"note or coin value": count, ...}; the counted total is what is entered.
CREATE OR REPLACE FUNCTION accounting.close_teller_session(p_tenant uuid, p_session uuid, p_counted numeric, p_count jsonb, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.teller_sessions; v_exp numeric; v_diff numeric; v_entry uuid; v_short uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM accounting.teller_sessions WHERE id = p_session AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR s.status <> 'open' THEN RAISE EXCEPTION 'Open till not found'; END IF;
  IF s.user_id <> auth.uid() AND NOT accounting.fin_is_manager(p_tenant) THEN RAISE EXCEPTION 'Only the teller or an owner or admin can close this till'; END IF;
  IF p_counted IS NULL OR p_counted < 0 THEN RAISE EXCEPTION 'Enter the cash you counted'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.deposit_txns WHERE session_id = s.id AND status = 'pending') THEN
    RAISE EXCEPTION 'Some transactions in this till are still waiting for approval. Have them approved or rejected first.';
  END IF;
  v_exp := accounting.teller_expected(s.id);
  v_diff := round(p_counted, 2) - v_exp;
  IF v_diff <> 0 THEN
    v_short := accounting.fin_account(p_tenant, '6901');
    v_entry := accounting.insert_entry(p_tenant, s.business_date,
      left(CASE WHEN v_diff < 0 THEN 'Cash short' ELSE 'Cash over' END || ' at till close' || coalesce(' - ' || nullif(btrim(p_note), ''), ''), 300),
      'teller_close', s.id, NULL,
      CASE WHEN v_diff < 0 THEN jsonb_build_array(jsonb_build_object('account_id', v_short, 'debit', -v_diff), jsonb_build_object('account_id', s.cash_account_id, 'credit', -v_diff))
      ELSE jsonb_build_array(jsonb_build_object('account_id', s.cash_account_id, 'debit', v_diff), jsonb_build_object('account_id', v_short, 'credit', v_diff)) END);
  END IF;
  UPDATE accounting.teller_sessions SET status = 'closed', expected_cash = v_exp, counted_cash = round(p_counted, 2), difference = v_diff,
    count_detail = CASE WHEN jsonb_typeof(p_count) = 'object' THEN p_count END, close_note = nullif(btrim(left(p_note, 500)), ''),
    close_entry_id = v_entry, closed_at = now(), closed_by = auth.uid() WHERE id = s.id;
  RETURN jsonb_build_object('expected', v_exp, 'counted', round(p_counted, 2), 'difference', v_diff);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.teller_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_open uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT id INTO v_open FROM accounting.teller_sessions WHERE tenant_id = p_tenant AND user_id = auth.uid() AND status = 'open';
  RETURN jsonb_build_object(
    'mine', (SELECT jsonb_build_object('id', s.id, 'cash_account', a.code || ' ' || a.name, 'business_date', s.business_date, 'opening_cash', s.opening_cash,
        'expected', accounting.teller_expected(s.id),
        'deposits', (SELECT coalesce(sum(amount), 0) FROM accounting.deposit_txns WHERE session_id = s.id AND status = 'posted' AND kind = 'deposit'),
        'withdrawals', (SELECT coalesce(sum(amount), 0) FROM accounting.deposit_txns WHERE session_id = s.id AND status = 'posted' AND kind = 'withdrawal'),
        'pending', (SELECT count(*) FROM accounting.deposit_txns WHERE session_id = s.id AND status = 'pending'),
        'txns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'kind', t.kind, 'amount', t.amount, 'status', t.status, 'account', d.number,
            'member', c.name, 'created_at', t.created_at) ORDER BY t.created_at DESC)
          FROM accounting.deposit_txns t JOIN accounting.deposit_accounts d ON d.id = t.account_id JOIN crm.contacts c ON c.id = d.contact_id
          WHERE t.session_id = s.id), '[]'))
      FROM accounting.teller_sessions s JOIN accounting.accounts a ON a.id = s.cash_account_id WHERE s.id = v_open),
    'sessions', coalesce((SELECT jsonb_agg(x ORDER BY x->>'opened_at' DESC) FROM (
        SELECT jsonb_build_object('id', s.id, 'teller', coalesce(u.email, 'Teller'), 'business_date', s.business_date, 'status', s.status,
          'opening_cash', s.opening_cash, 'expected', coalesce(s.expected_cash, accounting.teller_expected(s.id)), 'counted', s.counted_cash,
          'difference', s.difference, 'opened_at', s.opened_at, 'cash_account', a.code || ' ' || a.name) x
        FROM accounting.teller_sessions s JOIN accounting.accounts a ON a.id = s.cash_account_id LEFT JOIN auth.users u ON u.id = s.user_id
        WHERE s.tenant_id = p_tenant ORDER BY s.opened_at DESC LIMIT 60) q), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'number', d.number, 'member', c.name, 'kind', d.kind, 'balance', d.balance,
        'maturity_date', d.maturity_date) ORDER BY d.number)
      FROM accounting.deposit_accounts d JOIN crm.contacts c ON c.id = d.contact_id WHERE d.tenant_id = p_tenant AND d.status = 'open'), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'approval_limit', (accounting.fin_settings_row(p_tenant)).approval_limit);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.deposits_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE st accounting.fin_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  st := accounting.fin_settings_row(p_tenant);
  RETURN jsonb_build_object(
    'settings', jsonb_build_object('approval_limit', st.approval_limit, 'claim_approval_limit', st.claim_approval_limit, 'day_basis', st.day_basis),
    'is_manager', accounting.fin_is_manager(p_tenant),
    'me', auth.uid(),
    'products', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'tenant_id' ORDER BY p.kind, p.name) FROM accounting.deposit_products p WHERE p.tenant_id = p_tenant), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'number', d.number, 'member', c.name, 'product', p.name, 'kind', d.kind,
        'annual_rate', d.annual_rate, 'opened_on', d.opened_on, 'maturity_date', d.maturity_date, 'status', d.status, 'balance', d.balance,
        'accrued_unposted', d.accrued_unposted, 'accrued_through', d.accrued_through) ORDER BY d.number DESC)
      FROM accounting.deposit_accounts d JOIN crm.contacts c ON c.id = d.contact_id JOIN accounting.deposit_products p ON p.id = d.product_id
      WHERE d.tenant_id = p_tenant), '[]'),
    'pending', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'kind', t.kind, 'amount', t.amount, 'txn_date', t.txn_date, 'account', d.number,
        'member', c.name, 'reference', t.reference, 'made_by', t.made_by, 'maker', coalesce(u.email, 'Staff'), 'till', t.session_id IS NOT NULL) ORDER BY t.created_at)
      FROM accounting.deposit_txns t JOIN accounting.deposit_accounts d ON d.id = t.account_id JOIN crm.contacts c ON c.id = d.contact_id
      LEFT JOIN auth.users u ON u.id = t.made_by WHERE t.tenant_id = p_tenant AND t.status = 'pending'), '[]'),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'run_date', r.run_date, 'accounts', r.accounts, 'total', r.total, 'status', r.status, 'made_by', r.made_by, 'created_at', r.created_at)
        ORDER BY r.created_at DESC) FROM (SELECT * FROM accounting.deposit_interest_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 12) r), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'),
    'ledger', jsonb_build_object('deposits', -accounting.fin_balance(p_tenant, '2361'), 'interest_payable', -accounting.fin_balance(p_tenant, '2362')));
END;
$$;

-- Loan portfolio and provisions -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_loan_provision_rates(p_tenant uuid, p_rates jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE k text; v numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rates) <> 'object' THEN RAISE EXCEPTION 'Enter the provision rates'; END IF;
  FOR k, v IN SELECT key, nullif(value #>> '{}', '')::numeric FROM jsonb_each(p_rates) LOOP
    IF k NOT IN ('current', 'd1_30', 'd31_60', 'd61_90', 'd91_180', 'd180_plus') THEN RAISE EXCEPTION 'Unknown age band %', k; END IF;
    IF v IS NULL OR v < 0 OR v > 100 THEN RAISE EXCEPTION 'Each rate must be between 0 and 100 percent'; END IF;
    INSERT INTO accounting.loan_provision_rates (tenant_id, bucket, rate) VALUES (p_tenant, k, v)
      ON CONFLICT (tenant_id, bucket) DO UPDATE SET rate = EXCLUDED.rate;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.loan_portfolio_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    WITH l AS (
      SELECT ln.id, ln.number, c.name AS borrower, ln.disbursed_on,
        (SELECT sum(principal_due - principal_paid) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id) AS principal_left,
        coalesce((SELECT v_as_of - min(due_date) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id AND s.due_date < v_as_of
          AND principal_paid + interest_paid < principal_due + interest_due), 0) AS days
      FROM accounting.loans ln JOIN crm.contacts c ON c.id = ln.contact_id
      WHERE ln.tenant_id = p_tenant AND ln.status = 'active' AND ln.disbursed_on <= v_as_of),
    b AS (
      SELECT l.*, CASE WHEN days <= 0 THEN 'current' WHEN days <= 30 THEN 'd1_30' WHEN days <= 60 THEN 'd31_60' WHEN days <= 90 THEN 'd61_90'
        WHEN days <= 180 THEN 'd91_180' ELSE 'd180_plus' END AS bucket FROM l),
    r AS (
      SELECT b.*, coalesce(pr.rate, 0) AS rate, round(b.principal_left * coalesce(pr.rate, 0) / 100, 2) AS provision
      FROM b LEFT JOIN accounting.loan_provision_rates pr ON pr.tenant_id = p_tenant AND pr.bucket = b.bucket),
    bands AS (
      SELECT x.bucket, x.ord, coalesce(pr.rate, 0) AS rate FROM (VALUES ('current', 1), ('d1_30', 2), ('d31_60', 3), ('d61_90', 4), ('d91_180', 5), ('d180_plus', 6)) x(bucket, ord)
      LEFT JOIN accounting.loan_provision_rates pr ON pr.tenant_id = p_tenant AND pr.bucket = x.bucket)
    SELECT jsonb_build_object('as_of', v_as_of,
      'bands', (SELECT jsonb_agg(jsonb_build_object('bucket', bands.bucket, 'rate', bands.rate,
          'loans', (SELECT count(*) FROM r WHERE r.bucket = bands.bucket),
          'outstanding', (SELECT coalesce(sum(principal_left), 0) FROM r WHERE r.bucket = bands.bucket),
          'provision', (SELECT coalesce(sum(provision), 0) FROM r WHERE r.bucket = bands.bucket)) ORDER BY bands.ord) FROM bands),
      'loans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'number', number, 'borrower', borrower, 'principal_left', principal_left,
          'days', days, 'bucket', bucket, 'rate', rate, 'provision', provision) ORDER BY days DESC, number) FROM r), '[]'),
      'outstanding', (SELECT coalesce(sum(principal_left), 0) FROM r),
      'required', (SELECT coalesce(sum(provision), 0) FROM r),
      'allowance', -accounting.fin_balance(p_tenant, '1226'),
      'rates_set', EXISTS (SELECT 1 FROM accounting.loan_provision_rates WHERE tenant_id = p_tenant),
      'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('as_of', q.as_of, 'required', q.required, 'previous', q.previous, 'created_at', q.created_at) ORDER BY q.created_at DESC)
        FROM (SELECT * FROM accounting.loan_provision_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 12) q), '[]'))
  );
END;
$$;

CREATE OR REPLACE FUNCTION accounting.post_loan_provision(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE rep jsonb; v_req numeric; v_prev numeric; v_delta numeric; v_entry uuid; v_run uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19203));
  IF NOT EXISTS (SELECT 1 FROM accounting.loan_provision_rates WHERE tenant_id = p_tenant) THEN RAISE EXCEPTION 'Enter your provision rates first'; END IF;
  rep := accounting.loan_portfolio_report(p_tenant, p_as_of);
  v_req := (rep->>'required')::numeric; v_prev := (rep->>'allowance')::numeric; v_delta := v_req - v_prev;
  INSERT INTO accounting.loan_provision_runs (tenant_id, as_of, required, previous) VALUES (p_tenant, p_as_of, v_req, v_prev) RETURNING id INTO v_run;
  IF v_delta <> 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_as_of, 'Loan loss allowance brought to ' || v_req || ' as of ' || to_char(p_as_of, 'DD Mon YYYY'),
      'loan_provision', v_run, NULL,
      CASE WHEN v_delta > 0 THEN jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '6461'), 'debit', v_delta),
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '1226'), 'credit', v_delta))
      ELSE jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '1226'), 'debit', -v_delta),
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '6461'), 'credit', -v_delta)) END);
    UPDATE accounting.loan_provision_runs SET entry_id = v_entry WHERE id = v_run;
  END IF;
  RETURN jsonb_build_object('required', v_req, 'previous', v_prev, 'change', v_delta);
END;
$$;

-- Insurance -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_ins_product(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_term int := nullif(p_data->>'term_months', '')::int; v_share numeric := coalesce(nullif(p_data->>'reinsurance_share', '')::numeric, 0);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Give the product a name'; END IF;
  IF v_term IS NULL OR v_term NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Enter the usual cover period in months (1 to 120)'; END IF;
  IF v_share < 0 OR v_share > 100 THEN RAISE EXCEPTION 'The reinsurance share must be between 0 and 100 percent'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.ins_products (tenant_id, name, line, term_months, reinsurance_share)
      VALUES (p_tenant, btrim(p_data->>'name'), coalesce(nullif(btrim(left(p_data->>'line', 60)), ''), 'general'), v_term, v_share) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ins_products SET name = btrim(p_data->>'name'), line = coalesce(nullif(btrim(left(p_data->>'line', 60)), ''), line),
      term_months = v_term, reinsurance_share = v_share, active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.issue_policy(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  pr accounting.ins_products; v_id uuid; v_num int; v_customer uuid; v_entry uuid; v_who text; i int; d int; ps date; pe date; v_each numeric;
  v_start date := nullif(p_data->>'start_date', '')::date; v_end date := nullif(p_data->>'end_date', '')::date;
  v_premium numeric := round(nullif(p_data->>'premium', '')::numeric, 2); v_sum numeric := round(nullif(p_data->>'sum_insured', '')::numeric, 2);
  v_n int := coalesce(nullif(p_data->>'instalments', '')::int, 1); v_share numeric; v_ceded numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM accounting.ins_products WHERE id = nullif(p_data->>'product_id', '')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose an insurance product'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Choose the date cover starts'; END IF;
  v_end := coalesce(v_end, (v_start + make_interval(months => pr.term_months))::date - 1);
  IF v_end < v_start THEN RAISE EXCEPTION 'Cover must end after it starts'; END IF;
  IF v_premium IS NULL OR v_premium <= 0 THEN RAISE EXCEPTION 'Enter the premium'; END IF;
  IF v_sum IS NULL OR v_sum <= 0 THEN RAISE EXCEPTION 'Enter the sum insured'; END IF;
  IF v_n NOT BETWEEN 1 AND 24 THEN RAISE EXCEPTION 'Instalments must be between 1 and 24'; END IF;
  d := v_end - v_start + 1;
  IF v_n > d THEN RAISE EXCEPTION 'More instalments than days of cover'; END IF;
  v_share := coalesce(nullif(p_data->>'reinsurance_share', '')::numeric, pr.reinsurance_share);
  IF v_share < 0 OR v_share > 100 THEN RAISE EXCEPTION 'The reinsurance share must be between 0 and 100 percent'; END IF;
  v_customer := accounting.ensure_customer(p_tenant, nullif(p_data->>'contact_id', '')::uuid);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19204));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.ins_policies WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ins_policies (tenant_id, number, product_id, contact_id, customer_id, start_date, end_date, sum_insured, premium, instalments, reinsurance_share, notes)
    VALUES (p_tenant, v_num, pr.id, (p_data->>'contact_id')::uuid, v_customer, v_start, v_end, v_sum, v_premium, v_n, v_share, nullif(btrim(left(p_data->>'notes', 1000)), ''))
    RETURNING id INTO v_id;
  v_each := round(v_premium / v_n, 2);
  FOR i IN 1..v_n LOOP
    ps := v_start + ((i - 1) * d / v_n); pe := v_start + (i * d / v_n) - 1;
    INSERT INTO accounting.ins_premium_schedule (policy_id, tenant_id, n, due_date, period_start, period_end, amount)
      VALUES (v_id, p_tenant, i, ps, ps, pe, CASE WHEN i = v_n THEN v_premium - v_each * (v_n - 1) ELSE v_each END);
  END LOOP;
  v_ceded := round(v_premium * v_share / 100, 2);
  IF v_ceded > 0 THEN
    SELECT name INTO v_who FROM crm.contacts WHERE id = (p_data->>'contact_id')::uuid;
    v_entry := accounting.insert_entry(p_tenant, greatest(v_start, current_date), left('Reinsurance ceded on policy ' || v_num || ' (' || coalesce(v_who, 'insured') || '), ' || v_share || '%', 300),
      'insurance_ceded', v_id, NULL, jsonb_build_array(
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5311'), 'debit', v_ceded),
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2391'), 'credit', v_ceded)));
    UPDATE accounting.ins_policies SET ceded_entry_id = v_entry WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Premium invoices for every instalment due on or before the date given, once each
CREATE OR REPLACE FUNCTION accounting.run_premium_invoices(p_tenant uuid, p_through date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; v_inv uuid; v_made int := 0; v_total numeric := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL THEN RAISE EXCEPTION 'Choose the date'; END IF;
  IF p_through > current_date + 31 THEN RAISE EXCEPTION 'You can invoice up to a month ahead'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19205));
  FOR r IN SELECT s.*, p.number, p.customer_id, pr.name AS product FROM accounting.ins_premium_schedule s
      JOIN accounting.ins_policies p ON p.id = s.policy_id JOIN accounting.ins_products pr ON pr.id = p.product_id
      WHERE s.tenant_id = p_tenant AND s.invoice_id IS NULL AND NOT s.cancelled AND p.status = 'active' AND s.due_date <= p_through
      ORDER BY s.due_date, p.number, s.n FOR UPDATE OF s LOOP
    INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, invoice_date, due_date, amount, currency, line_items, description)
      VALUES (p_tenant, '', r.customer_id, least(r.due_date, current_date), r.due_date, 0, accounting.base_currency(p_tenant),
        jsonb_build_array(jsonb_build_object('description', left(r.product || ' premium, policy ' || r.number || ', cover ' || to_char(r.period_start, 'DD Mon YYYY')
          || ' to ' || to_char(r.period_end, 'DD Mon YYYY'), 500), 'quantity', 1, 'unit_price', r.amount)),
        left('Premium for policy ' || r.number || ' instalment ' || r.n, 500))
      RETURNING id INTO v_inv;
    UPDATE accounting.invoices SET status = 'sent' WHERE id = v_inv;
    UPDATE accounting.ins_premium_schedule SET invoice_id = v_inv WHERE policy_id = r.policy_id AND n = r.n;
    v_made := v_made + 1; v_total := v_total + r.amount;
  END LOOP;
  RETURN jsonb_build_object('invoices', v_made, 'total', v_total);
END;
$$;

-- Cancel: stops future instalments. Refunds of premium already invoiced are done as credit notes.
CREATE OR REPLACE FUNCTION accounting.cancel_policy(p_tenant uuid, p_policy uuid, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE p accounting.ins_policies;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ins_policies WHERE id = p_policy AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR p.status <> 'active' THEN RAISE EXCEPTION 'Active policy not found'; END IF;
  IF p_date IS NULL OR p_date < p.start_date THEN RAISE EXCEPTION 'Choose a date on or after cover started'; END IF;
  UPDATE accounting.ins_policies SET status = 'cancelled', cancelled_on = p_date WHERE id = p.id;
  UPDATE accounting.ins_premium_schedule SET cancelled = true WHERE policy_id = p.id AND invoice_id IS NULL;
END;
$$;

-- Unearned premium: for each invoiced instalment, the share of its own cover period still to run after the date
CREATE OR REPLACE FUNCTION accounting.unearned_premium_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    WITH rows AS (
      SELECT p.id, p.number, c.name AS insured, pr.name AS product, p.start_date, p.end_date, p.premium, p.reinsurance_share, p.status,
        s.amount, round(s.amount * CASE
          WHEN p.status = 'cancelled' AND p.cancelled_on <= v_as_of THEN 0
          WHEN v_as_of < s.period_start THEN 1
          WHEN v_as_of >= s.period_end THEN 0
          ELSE (s.period_end - v_as_of)::numeric / (s.period_end - s.period_start + 1) END, 2) AS unearned
      FROM accounting.ins_premium_schedule s JOIN accounting.ins_policies p ON p.id = s.policy_id
      JOIN accounting.invoices i ON i.id = s.invoice_id
      JOIN crm.contacts c ON c.id = p.contact_id JOIN accounting.ins_products pr ON pr.id = p.product_id
      WHERE s.tenant_id = p_tenant AND i.invoice_date <= v_as_of AND i.status <> 'void'),
    pol AS (
      SELECT id, number, insured, product, start_date, end_date, premium, reinsurance_share, status,
        sum(amount) AS invoiced, sum(unearned) AS unearned, round(sum(unearned) * reinsurance_share / 100, 2) AS reinsurer_share
      FROM rows GROUP BY id, number, insured, product, start_date, end_date, premium, reinsurance_share, status)
    SELECT jsonb_build_object('as_of', v_as_of,
      'policies', coalesce((SELECT jsonb_agg(to_jsonb(pol) ORDER BY number) FROM pol), '[]'),
      'invoiced', (SELECT coalesce(sum(invoiced), 0) FROM pol),
      'upr', (SELECT coalesce(sum(unearned), 0) FROM pol),
      'reinsurer_share', (SELECT coalesce(sum(reinsurer_share), 0) FROM pol),
      'ledger', -accounting.fin_balance(p_tenant, '2371'),
      'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('as_of', q.as_of, 'upr', q.upr, 'previous', q.previous, 'created_at', q.created_at) ORDER BY q.created_at DESC)
        FROM (SELECT * FROM accounting.ins_upr_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 12) q), '[]'))
  );
END;
$$;

CREATE OR REPLACE FUNCTION accounting.post_unearned_premium(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE rep jsonb; v_upr numeric; v_prev numeric; v_delta numeric; v_entry uuid; v_run uuid; v_rev uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19206));
  rep := accounting.unearned_premium_report(p_tenant, p_as_of);
  v_upr := (rep->>'upr')::numeric; v_prev := (rep->>'ledger')::numeric; v_delta := v_upr - v_prev;
  INSERT INTO accounting.ins_upr_runs (tenant_id, as_of, upr, previous) VALUES (p_tenant, p_as_of, v_upr, v_prev) RETURNING id INTO v_run;
  IF v_delta <> 0 THEN
    v_rev := accounting.account_by_code(p_tenant, '4000');
    v_entry := accounting.insert_entry(p_tenant, p_as_of, 'Unearned premium reserve brought to ' || v_upr || ' as of ' || to_char(p_as_of, 'DD Mon YYYY'),
      'insurance_upr', v_run, NULL,
      CASE WHEN v_delta > 0 THEN jsonb_build_array(jsonb_build_object('account_id', v_rev, 'debit', v_delta),
        jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2371'), 'credit', v_delta))
      ELSE jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2371'), 'debit', -v_delta),
        jsonb_build_object('account_id', v_rev, 'credit', -v_delta)) END);
    UPDATE accounting.ins_upr_runs SET entry_id = v_entry WHERE id = v_run;
  END IF;
  RETURN jsonb_build_object('upr', v_upr, 'previous', v_prev, 'change', v_delta);
END;
$$;

-- Claims ----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.claim_set_reserve_internal(p_claim uuid, p_reserve numeric, p_note text, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE c accounting.ins_claims; v_delta numeric; v_entry uuid;
BEGIN
  SELECT * INTO c FROM accounting.ins_claims WHERE id = p_claim FOR UPDATE;
  v_delta := round(p_reserve, 2) - c.reserve;
  IF v_delta = 0 THEN RETURN; END IF;
  v_entry := accounting.insert_entry(c.tenant_id, p_date, left('Claim ' || c.number || ' reserve ' || CASE WHEN v_delta > 0 THEN 'raised' ELSE 'reduced' END
      || coalesce(' - ' || nullif(btrim(p_note), ''), ''), 300), 'claim_reserve', c.id, NULL,
    CASE WHEN v_delta > 0 THEN jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(c.tenant_id, '5301'), 'debit', v_delta),
      jsonb_build_object('account_id', accounting.fin_account(c.tenant_id, '2381'), 'credit', v_delta))
    ELSE jsonb_build_array(jsonb_build_object('account_id', accounting.fin_account(c.tenant_id, '2381'), 'debit', -v_delta),
      jsonb_build_object('account_id', accounting.fin_account(c.tenant_id, '5301'), 'credit', -v_delta)) END);
  UPDATE accounting.ins_claims SET reserve = round(p_reserve, 2) WHERE id = c.id;
  INSERT INTO accounting.ins_claim_reserve_moves (tenant_id, claim_id, change, reserve_after, note, entry_id)
    VALUES (c.tenant_id, c.id, v_delta, round(p_reserve, 2), nullif(btrim(left(p_note, 300)), ''), v_entry);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.notify_claim(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE p accounting.ins_policies; v_id uuid; v_num int;
  v_loss date := nullif(p_data->>'loss_date', '')::date; v_notified date := coalesce(nullif(p_data->>'notified_on', '')::date, current_date);
  v_claimed numeric := round(nullif(p_data->>'claimed_amount', '')::numeric, 2);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.ins_policies WHERE id = nullif(p_data->>'policy_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the policy'; END IF;
  IF v_loss IS NULL THEN RAISE EXCEPTION 'Enter the date of the loss'; END IF;
  IF v_loss < p.start_date OR v_loss > p.end_date OR (p.status = 'cancelled' AND v_loss > p.cancelled_on) THEN
    RAISE EXCEPTION 'The loss date is outside the policy cover';
  END IF;
  IF v_notified > current_date OR v_notified < v_loss THEN RAISE EXCEPTION 'The notified date must be between the loss and today'; END IF;
  IF btrim(coalesce(p_data->>'description', '')) = '' THEN RAISE EXCEPTION 'Describe what happened'; END IF;
  IF v_claimed < 0 THEN RAISE EXCEPTION 'The amount claimed cannot be below zero'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19207));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.ins_claims WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ins_claims (tenant_id, number, policy_id, loss_date, notified_on, description, claimed_amount)
    VALUES (p_tenant, v_num, p.id, v_loss, v_notified, btrim(left(p_data->>'description', 2000)), v_claimed) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.set_claim_reserve(p_tenant uuid, p_claim uuid, p_reserve numeric, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE c accounting.ins_claims; v_sum numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.ins_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Claim not found'; END IF;
  IF c.status NOT IN ('notified', 'approved') THEN RAISE EXCEPTION 'This claim is settled'; END IF;
  IF p_reserve IS NULL OR p_reserve < 0 THEN RAISE EXCEPTION 'Enter the reserve (zero or more)'; END IF;
  SELECT sum_insured INTO v_sum FROM accounting.ins_policies WHERE id = c.policy_id;
  IF p_reserve > v_sum THEN RAISE EXCEPTION 'The reserve is more than the sum insured (%)', v_sum; END IF;
  PERFORM accounting.claim_set_reserve_internal(c.id, p_reserve, p_note, current_date);
END;
$$;

-- Decide a claim. Above the claim approval limit, the approver must not be the person who recorded it.
CREATE OR REPLACE FUNCTION accounting.decide_claim(p_tenant uuid, p_claim uuid, p_approve boolean, p_amount numeric, p_note text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE c accounting.ins_claims; st accounting.fin_settings; v_sum numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.ins_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Claim not found'; END IF;
  IF c.status <> 'notified' THEN RAISE EXCEPTION 'This claim has already been decided'; END IF;
  IF NOT coalesce(p_approve, false) THEN
    PERFORM accounting.claim_set_reserve_internal(c.id, 0, 'Claim rejected', current_date);
    UPDATE accounting.ins_claims SET status = 'rejected', approved_by = auth.uid(), approved_at = now(), decision_note = nullif(btrim(left(p_note, 500)), '') WHERE id = c.id;
    RETURN 'rejected';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Enter the amount to pay'; END IF;
  SELECT sum_insured INTO v_sum FROM accounting.ins_policies WHERE id = c.policy_id;
  IF p_amount > v_sum THEN RAISE EXCEPTION 'That is more than the sum insured (%)', v_sum; END IF;
  st := accounting.fin_settings_row(p_tenant);
  IF p_amount > st.claim_approval_limit AND c.created_by = auth.uid() THEN
    RAISE EXCEPTION 'Claims above % need approval from someone other than the person who recorded them', st.claim_approval_limit;
  END IF;
  UPDATE accounting.ins_claims SET status = 'approved', approved_amount = round(p_amount, 2), approved_by = auth.uid(), approved_at = now(),
    decision_note = nullif(btrim(left(p_note, 500)), '') WHERE id = c.id;
  RETURN 'approved';
END;
$$;

CREATE OR REPLACE FUNCTION accounting.pay_claim(p_tenant uuid, p_claim uuid, p_date date, p_cash_account uuid, p_reference text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE c accounting.ins_claims; p accounting.ins_policies; v_amt numeric; v_from_res numeric; v_extra numeric; v_left numeric;
  v_rec numeric; v_lines jsonb; v_entry uuid; v_who text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.ins_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Claim not found'; END IF;
  IF c.status <> 'approved' THEN RAISE EXCEPTION 'Approve the claim before paying it'; END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < c.notified_on THEN RAISE EXCEPTION 'Choose a date between notification and today'; END IF;
  PERFORM accounting.check_cash_account(p_tenant, p_cash_account);
  SELECT * INTO p FROM accounting.ins_policies WHERE id = c.policy_id;
  SELECT name INTO v_who FROM crm.contacts WHERE id = p.contact_id;
  v_amt := c.approved_amount; v_from_res := least(v_amt, c.reserve); v_extra := v_amt - v_from_res; v_left := c.reserve - v_from_res;
  v_rec := round(v_amt * p.reinsurance_share / 100, 2);
  v_lines := jsonb_build_array(jsonb_build_object('account_id', p_cash_account, 'credit', v_amt));
  IF v_from_res > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2381'), 'debit', v_from_res); END IF;
  IF v_extra > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5301'), 'debit', v_extra); END IF;
  v_entry := accounting.insert_entry(p_tenant, p_date, left('Claim ' || c.number || ' paid to ' || coalesce(v_who, 'insured') || ' on policy ' || p.number
    || coalesce(' - ' || nullif(btrim(p_reference), ''), ''), 300), 'claim_payment', c.id, NULL, v_lines);
  -- Release any reserve left over, and book the reinsurers' share as recoverable
  IF v_left > 0 THEN
    UPDATE accounting.ins_claims SET reserve = v_from_res WHERE id = c.id;
    PERFORM accounting.insert_entry(p_tenant, p_date, 'Claim ' || c.number || ' unused reserve released', 'claim_reserve', c.id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '2381'), 'debit', v_left),
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5301'), 'credit', v_left)));
  END IF;
  IF v_rec > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, p_date, 'Claim ' || c.number || ' reinsurers'' share ' || p.reinsurance_share || '%', 'claim_payment', c.id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '1241'), 'debit', v_rec),
      jsonb_build_object('account_id', accounting.fin_account(p_tenant, '5301'), 'credit', v_rec)));
  END IF;
  INSERT INTO accounting.ins_claim_reserve_moves (tenant_id, claim_id, change, reserve_after, note, entry_id)
    VALUES (p_tenant, c.id, -c.reserve, 0, 'Paid ' || v_amt, v_entry);
  UPDATE accounting.ins_claims SET status = 'paid', reserve = 0, paid_amount = v_amt, paid_on = p_date, cash_account_id = p_cash_account,
    pay_entry_id = v_entry, recovery = v_rec WHERE id = c.id;
  RETURN jsonb_build_object('paid', v_amt, 'from_reserve', v_from_res, 'extra', v_extra, 'released', v_left, 'recoverable', v_rec);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.insurance_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE st accounting.fin_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  st := accounting.fin_settings_row(p_tenant);
  RETURN jsonb_build_object(
    'claim_approval_limit', st.claim_approval_limit,
    'is_manager', accounting.fin_is_manager(p_tenant),
    'me', auth.uid(),
    'products', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'tenant_id' ORDER BY p.name) FROM accounting.ins_products p WHERE p.tenant_id = p_tenant), '[]'),
    'policies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'insured', c.name, 'product', pr.name, 'start_date', p.start_date,
        'end_date', p.end_date, 'sum_insured', p.sum_insured, 'premium', p.premium, 'instalments', p.instalments, 'reinsurance_share', p.reinsurance_share,
        'status', p.status, 'cancelled_on', p.cancelled_on,
        'invoiced', (SELECT coalesce(sum(amount), 0) FROM accounting.ins_premium_schedule s WHERE s.policy_id = p.id AND s.invoice_id IS NOT NULL),
        'next_due', (SELECT min(due_date) FROM accounting.ins_premium_schedule s WHERE s.policy_id = p.id AND s.invoice_id IS NULL AND NOT s.cancelled))
        ORDER BY p.number DESC)
      FROM accounting.ins_policies p JOIN crm.contacts c ON c.id = p.contact_id JOIN accounting.ins_products pr ON pr.id = p.product_id
      WHERE p.tenant_id = p_tenant), '[]'),
    'claims', coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'number', k.number, 'policy_id', k.policy_id, 'policy', p.number, 'insured', c.name,
        'loss_date', k.loss_date, 'notified_on', k.notified_on, 'description', k.description, 'claimed_amount', k.claimed_amount, 'status', k.status,
        'reserve', k.reserve, 'approved_amount', k.approved_amount, 'paid_amount', k.paid_amount, 'paid_on', k.paid_on, 'recovery', k.recovery,
        'created_by', k.created_by, 'decision_note', k.decision_note, 'sum_insured', p.sum_insured) ORDER BY k.number DESC)
      FROM accounting.ins_claims k JOIN accounting.ins_policies p ON p.id = k.policy_id JOIN crm.contacts c ON c.id = p.contact_id
      WHERE k.tenant_id = p_tenant), '[]'),
    'due_now', (SELECT jsonb_build_object('count', count(*), 'total', coalesce(sum(s.amount), 0)) FROM accounting.ins_premium_schedule s
      JOIN accounting.ins_policies p ON p.id = s.policy_id WHERE s.tenant_id = p_tenant AND s.invoice_id IS NULL AND NOT s.cancelled AND p.status = 'active' AND s.due_date <= current_date),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'),
    'ledger', jsonb_build_object('claims_reserve', -accounting.fin_balance(p_tenant, '2381'), 'due_to_reinsurers', -accounting.fin_balance(p_tenant, '2391'),
      'reinsurance_recoverable', accounting.fin_balance(p_tenant, '1241')));
END;
$$;

-- Grants ----------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION accounting.fin_account(uuid, text), accounting.fin_balance(uuid, text), accounting.fin_settings_row(uuid),
  accounting.fin_is_manager(uuid), accounting.ensure_customer(uuid, uuid), accounting.post_deposit_txn(uuid), accounting.teller_expected(uuid), accounting.do_post_deposit_interest(uuid, uuid),
  accounting.claim_set_reserve_internal(uuid, numeric, text, date)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION
  accounting.save_fin_settings(uuid, jsonb), accounting.save_deposit_product(uuid, uuid, jsonb), accounting.open_deposit_account(uuid, jsonb),
  accounting.set_deposit_rate(uuid, uuid, numeric), accounting.request_deposit_txn(uuid, jsonb), accounting.check_deposit_txn(uuid, uuid, boolean, text),
  accounting.accrue_deposit_interest(uuid, date), accounting.post_deposit_interest(uuid, date), accounting.check_interest_posting(uuid, uuid, boolean), accounting.close_deposit_account(uuid, uuid),
  accounting.deposit_statement(uuid, uuid), accounting.open_teller_session(uuid, uuid, numeric), accounting.close_teller_session(uuid, uuid, numeric, jsonb, text),
  accounting.teller_overview(uuid), accounting.deposits_overview(uuid), accounting.save_loan_provision_rates(uuid, jsonb),
  accounting.loan_portfolio_report(uuid, date), accounting.post_loan_provision(uuid, date), accounting.save_ins_product(uuid, uuid, jsonb),
  accounting.issue_policy(uuid, jsonb), accounting.run_premium_invoices(uuid, date), accounting.cancel_policy(uuid, uuid, date),
  accounting.unearned_premium_report(uuid, date), accounting.post_unearned_premium(uuid, date), accounting.notify_claim(uuid, jsonb),
  accounting.set_claim_reserve(uuid, uuid, numeric, text), accounting.decide_claim(uuid, uuid, boolean, numeric, text),
  accounting.pay_claim(uuid, uuid, date, uuid, text), accounting.insurance_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.save_fin_settings(uuid, jsonb), accounting.save_deposit_product(uuid, uuid, jsonb), accounting.open_deposit_account(uuid, jsonb),
  accounting.set_deposit_rate(uuid, uuid, numeric), accounting.request_deposit_txn(uuid, jsonb), accounting.check_deposit_txn(uuid, uuid, boolean, text),
  accounting.accrue_deposit_interest(uuid, date), accounting.post_deposit_interest(uuid, date), accounting.check_interest_posting(uuid, uuid, boolean), accounting.close_deposit_account(uuid, uuid),
  accounting.deposit_statement(uuid, uuid), accounting.open_teller_session(uuid, uuid, numeric), accounting.close_teller_session(uuid, uuid, numeric, jsonb, text),
  accounting.teller_overview(uuid), accounting.deposits_overview(uuid), accounting.save_loan_provision_rates(uuid, jsonb),
  accounting.loan_portfolio_report(uuid, date), accounting.post_loan_provision(uuid, date), accounting.save_ins_product(uuid, uuid, jsonb),
  accounting.issue_policy(uuid, jsonb), accounting.run_premium_invoices(uuid, date), accounting.cancel_policy(uuid, uuid, date),
  accounting.unearned_premium_report(uuid, date), accounting.post_unearned_premium(uuid, date), accounting.notify_claim(uuid, jsonb),
  accounting.set_claim_reserve(uuid, uuid, numeric, text), accounting.decide_claim(uuid, uuid, boolean, numeric, text),
  accounting.pay_claim(uuid, uuid, date, uuid, text), accounting.insurance_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
