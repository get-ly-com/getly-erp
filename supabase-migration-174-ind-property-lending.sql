-- Run after supabase-migration-170.
-- Industry features for property management, real estate and microfinance.
--
-- 1. Rent roll with deposits. Properties hold units; a lease ties a unit to a tenant (a CRM contact,
--    linked to an accounting customer so rent invoices, payments and statements work as usual).
--    Rent invoices are ordinary invoices (Dr 1200 Receivables / Cr 4000 Revenue when sent), one per
--    lease per month, never twice for the same month.
--    Deposits are money held for the tenant, so they are a liability:
--      receive  Dr bank / Cr 2350 Tenant Deposits
--      refund   Dr 2350 / Cr bank
--      keep     Dr 2350 / Cr 4300 Other Income (kept for damage or unpaid rent)
-- 2. Tenant portal. Each lease has a private link. The tenant sees their balance and invoices and can
--    send a repair request, which becomes a field service job.
-- 3. Unit availability board. Units in a development project carry available / reserved / sold and the buyer.
-- 4. Loans with schedules. Products are flat or reducing balance, with a term and a repayment frequency.
--      disburse   Dr 1220 Loans Receivable / Cr bank
--      repayment  Dr bank / Cr 1220 (principal part) / Cr 4200 Interest Income (interest part)
--    Repayments pay the oldest instalment first, interest before principal.
-- 5. Portfolio at risk: outstanding principal of loans with an instalment overdue more than 1, 30 and 90 days.
-- Reads need membership; anything that touches money needs an owner or admin.

-- Accounts --------------------------------------------------------------------------------------
INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('1220', 'Loans Receivable', 'asset'), ('2350', 'Tenant Deposits', 'liability'),
  ('4200', 'Interest Income', 'revenue'), ('4300', 'Other Income', 'revenue')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

-- New tenants get them on first use
CREATE OR REPLACE FUNCTION accounting.pl_account(p_tenant uuid, p_code text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF v_id IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
    SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES ('1220', 'Loans Receivable', 'asset'),
      ('2350', 'Tenant Deposits', 'liability'), ('4200', 'Interest Income', 'revenue'), ('4300', 'Other Income', 'revenue')) a(code, name, type)
    WHERE a.code = p_code
    ON CONFLICT (tenant_id, code) DO NOTHING;
    SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  END IF;
  RETURN v_id;
END;
$$;

-- Journal sources: add ours to whatever the list holds now
DO $$
DECLARE v_vals text[];
BEGIN
  SELECT array_agg(DISTINCT m[1]) INTO v_vals
  FROM pg_constraint c, regexp_matches(pg_get_constraintdef(c.oid), '''([a-z_]+)''', 'g') m
  WHERE c.conname = 'journal_entries_source_type_check' AND c.conrelid = 'accounting.journal_entries'::regclass;
  v_vals := ARRAY(SELECT DISTINCT x FROM unnest(v_vals || ARRAY['tenant_deposit', 'loan_disbursement', 'loan_repayment']) x ORDER BY x);
  EXECUTE 'ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check';
  EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_vals);
END $$;

-- Property tables -------------------------------------------------------------------------------
CREATE TABLE accounting.rental_properties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  address text CHECK (length(address) <= 500),
  kind text NOT NULL DEFAULT 'rental' CHECK (kind IN ('rental', 'project')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.rental_properties (tenant_id);

CREATE TABLE accounting.rental_units (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES accounting.rental_properties(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  unit_type text CHECK (length(unit_type) <= 60),
  size_sqm numeric CHECK (size_sqm > 0),
  market_rent numeric CHECK (market_rent >= 0),
  sale_price numeric CHECK (sale_price >= 0),
  sale_status text NOT NULL DEFAULT 'available' CHECK (sale_status IN ('available', 'reserved', 'sold')),
  buyer_contact_id uuid REFERENCES crm.contacts(id) ON DELETE SET NULL,
  sale_note text CHECK (length(sale_note) <= 500),
  status_changed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (property_id, name)
);
CREATE INDEX ON accounting.rental_units (tenant_id);

CREATE TABLE accounting.rental_leases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  unit_id uuid NOT NULL REFERENCES accounting.rental_units(id),
  contact_id uuid NOT NULL REFERENCES crm.contacts(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  rent numeric NOT NULL CHECK (rent > 0),
  due_day int NOT NULL DEFAULT 1 CHECK (due_day BETWEEN 1 AND 28),
  start_date date NOT NULL,
  end_date date,
  deposit_required numeric NOT NULL DEFAULT 0 CHECK (deposit_required >= 0),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended')),
  portal_token text UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_date IS NULL OR end_date >= start_date)
);
CREATE INDEX ON accounting.rental_leases (tenant_id);
CREATE UNIQUE INDEX uq_rental_lease_active_unit ON accounting.rental_leases (unit_id) WHERE status = 'active';

CREATE TABLE accounting.rental_rent_invoices (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lease_id uuid NOT NULL REFERENCES accounting.rental_leases(id),
  period date NOT NULL,
  invoice_id uuid NOT NULL REFERENCES accounting.invoices(id),
  PRIMARY KEY (lease_id, period)
);
CREATE INDEX ON accounting.rental_rent_invoices (tenant_id);

CREATE TABLE accounting.rental_deposit_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lease_id uuid NOT NULL REFERENCES accounting.rental_leases(id),
  kind text NOT NULL CHECK (kind IN ('receive', 'refund', 'keep')),
  amount numeric NOT NULL CHECK (amount > 0),
  move_date date NOT NULL,
  cash_account_id uuid REFERENCES accounting.accounts(id),
  note text CHECK (length(note) <= 300),
  entry_id uuid NOT NULL REFERENCES accounting.journal_entries(id),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.rental_deposit_moves (tenant_id, lease_id);

CREATE TABLE accounting.rental_repairs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lease_id uuid NOT NULL REFERENCES accounting.rental_leases(id),
  job_id uuid NOT NULL REFERENCES field.jobs(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.rental_repairs (tenant_id, lease_id);

-- Loan tables -----------------------------------------------------------------------------------
CREATE TABLE accounting.loan_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  method text NOT NULL CHECK (method IN ('flat', 'reducing')),
  annual_rate numeric NOT NULL CHECK (annual_rate >= 0 AND annual_rate <= 200),
  term_count int NOT NULL CHECK (term_count BETWEEN 1 AND 520),
  frequency text NOT NULL CHECK (frequency IN ('weekly', 'fortnightly', 'monthly')),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE accounting.loans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  product_id uuid NOT NULL REFERENCES accounting.loan_products(id),
  contact_id uuid NOT NULL REFERENCES crm.contacts(id),
  principal numeric NOT NULL CHECK (principal > 0),
  method text NOT NULL CHECK (method IN ('flat', 'reducing')),
  annual_rate numeric NOT NULL,
  term_count int NOT NULL,
  frequency text NOT NULL,
  first_due date NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'closed')),
  disbursed_on date,
  disburse_account_id uuid REFERENCES accounting.accounts(id),
  disburse_entry_id uuid REFERENCES accounting.journal_entries(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE accounting.loan_schedule (
  loan_id uuid NOT NULL REFERENCES accounting.loans(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  n int NOT NULL,
  due_date date NOT NULL,
  principal_due numeric NOT NULL,
  interest_due numeric NOT NULL,
  principal_paid numeric NOT NULL DEFAULT 0,
  interest_paid numeric NOT NULL DEFAULT 0,
  PRIMARY KEY (loan_id, n),
  CHECK (principal_paid <= principal_due AND interest_paid <= interest_due)
);
CREATE INDEX ON accounting.loan_schedule (tenant_id);

CREATE TABLE accounting.loan_repayments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_id uuid NOT NULL REFERENCES accounting.loans(id),
  paid_on date NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  principal numeric NOT NULL,
  interest numeric NOT NULL,
  cash_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  reference text CHECK (length(reference) <= 120),
  entry_id uuid NOT NULL REFERENCES accounting.journal_entries(id),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (principal + interest = amount)
);
CREATE INDEX ON accounting.loan_repayments (tenant_id, loan_id);

-- RLS on: all access goes through the functions below
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['rental_properties', 'rental_units', 'rental_leases', 'rental_rent_invoices', 'rental_deposit_moves',
    'rental_repairs', 'loan_products', 'loans', 'loan_schedule', 'loan_repayments'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Helpers ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.check_cash_account(p_tenant uuid, p_account uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank or cash account the money went through';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.rental_deposit_held(p_lease uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(sum(CASE WHEN kind = 'receive' THEN amount ELSE -amount END), 0)
  FROM accounting.rental_deposit_moves WHERE lease_id = p_lease;
$$;

-- What the tenant owes: open rent invoices, and the part of it that is past due
CREATE OR REPLACE FUNCTION accounting.rental_balance(p_lease uuid)
 RETURNS TABLE (balance numeric, arrears numeric, oldest_due date)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(sum(i.amount - i.amount_paid - i.amount_credited), 0),
    coalesce(sum(i.amount - i.amount_paid - i.amount_credited) FILTER (WHERE i.due_date < current_date), 0),
    min(i.due_date) FILTER (WHERE i.due_date < current_date)
  FROM accounting.rental_rent_invoices r JOIN accounting.invoices i ON i.id = r.invoice_id
  WHERE r.lease_id = p_lease AND i.status IN ('sent', 'partial');
$$;

-- Rent roll -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.rent_roll(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT jsonb_build_object(
    'properties', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'address', p.address, 'kind', p.kind,
        'units', (SELECT count(*) FROM accounting.rental_units u WHERE u.property_id = p.id)) ORDER BY p.name)
      FROM accounting.rental_properties p WHERE p.tenant_id = p_tenant), '[]'),
    'units', coalesce((SELECT jsonb_agg(row ORDER BY row->>'property', row->>'name') FROM (
      SELECT jsonb_build_object('id', u.id, 'property_id', p.id, 'property', p.name, 'name', u.name, 'unit_type', u.unit_type,
        'market_rent', u.market_rent,
        'lease', CASE WHEN l.id IS NOT NULL THEN jsonb_build_object('id', l.id, 'tenant', c.name, 'contact_id', c.id, 'rent', l.rent,
          'due_day', l.due_day, 'start_date', l.start_date, 'end_date', l.end_date, 'deposit_required', l.deposit_required,
          'deposit_held', accounting.rental_deposit_held(l.id), 'balance', b.balance, 'arrears', b.arrears,
          'days_late', CASE WHEN b.oldest_due IS NOT NULL THEN current_date - b.oldest_due END,
          'has_link', l.portal_token IS NOT NULL) END) AS row
      FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id
      LEFT JOIN accounting.rental_leases l ON l.unit_id = u.id AND l.status = 'active'
      LEFT JOIN crm.contacts c ON c.id = l.contact_id
      LEFT JOIN LATERAL accounting.rental_balance(l.id) b ON l.id IS NOT NULL
      WHERE u.tenant_id = p_tenant AND p.kind = 'rental') x), '[]'),
    'totals', (SELECT jsonb_build_object('units', count(*), 'occupied', count(l.id),
        'monthly_rent', coalesce(sum(l.rent), 0),
        'deposits_held', coalesce(sum(accounting.rental_deposit_held(l.id)), 0),
        'arrears', coalesce(sum((SELECT b.arrears FROM accounting.rental_balance(l.id) b)), 0))
      FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id
      LEFT JOIN accounting.rental_leases l ON l.unit_id = u.id AND l.status = 'active'
      WHERE u.tenant_id = p_tenant AND p.kind = 'rental'),
    'deposit_ledger', (SELECT coalesce(sum(jl.credit - jl.debit), 0) FROM accounting.journal_lines jl
      WHERE jl.tenant_id = p_tenant AND jl.account_id = accounting.account_by_code(p_tenant, '2350')),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]')
  ) INTO v;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_rental_property(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_kind text := coalesce(nullif(p_data->>'kind', ''), 'rental');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Give the property a name'; END IF;
  IF v_kind NOT IN ('rental', 'project') THEN RAISE EXCEPTION 'Choose rental or project'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.rental_properties (tenant_id, name, address, kind)
      VALUES (p_tenant, btrim(p_data->>'name'), nullif(btrim(coalesce(p_data->>'address', '')), ''), v_kind) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.rental_properties SET name = btrim(p_data->>'name'), address = nullif(btrim(coalesce(p_data->>'address', '')), '')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Property not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_rental_unit(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_prop uuid := nullif(p_data->>'property_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Give the unit a name or number'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.rental_properties WHERE id = v_prop AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Property not found';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.rental_units WHERE property_id = v_prop AND name = btrim(p_data->>'name')) THEN
      RAISE EXCEPTION 'There is already a unit called % here', btrim(p_data->>'name');
    END IF;
    INSERT INTO accounting.rental_units (tenant_id, property_id, name, unit_type, size_sqm, market_rent, sale_price)
      VALUES (p_tenant, v_prop, btrim(p_data->>'name'), nullif(btrim(coalesce(p_data->>'unit_type', '')), ''),
        nullif(p_data->>'size_sqm', '')::numeric, nullif(p_data->>'market_rent', '')::numeric, nullif(p_data->>'sale_price', '')::numeric)
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.rental_units SET name = btrim(p_data->>'name'), unit_type = nullif(btrim(coalesce(p_data->>'unit_type', '')), ''),
      size_sqm = nullif(p_data->>'size_sqm', '')::numeric, market_rent = nullif(p_data->>'market_rent', '')::numeric,
      sale_price = nullif(p_data->>'sale_price', '')::numeric
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Unit not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- A lease. The tenant is a CRM contact; they get an accounting customer for invoicing if they have none.
CREATE OR REPLACE FUNCTION accounting.create_rental_lease(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  u accounting.rental_units; ct crm.contacts; v_customer uuid; v_id uuid;
  v_rent numeric := round(nullif(p_data->>'rent', '')::numeric, 2);
  v_start date := nullif(p_data->>'start_date', '')::date;
  v_end date := nullif(p_data->>'end_date', '')::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT u2.* INTO u FROM accounting.rental_units u2 JOIN accounting.rental_properties p ON p.id = u2.property_id
    WHERE u2.id = nullif(p_data->>'unit_id', '')::uuid AND u2.tenant_id = p_tenant AND p.kind = 'rental' FOR UPDATE OF u2;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unit not found'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.rental_leases WHERE unit_id = u.id AND status = 'active') THEN
    RAISE EXCEPTION 'This unit already has a tenant. End that lease first.';
  END IF;
  SELECT * INTO ct FROM crm.contacts WHERE id = nullif(p_data->>'contact_id', '')::uuid AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the tenant from your contacts'; END IF;
  IF v_rent IS NULL OR v_rent <= 0 THEN RAISE EXCEPTION 'Enter the monthly rent'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Choose the start date'; END IF;
  IF v_end IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end date must be after the start date'; END IF;

  v_customer := ct.customer_id;
  IF v_customer IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant) THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone)
      VALUES (p_tenant, ct.name, ct.email, ct.phone) RETURNING id INTO v_customer;
    UPDATE crm.contacts SET customer_id = v_customer, updated_at = now() WHERE id = ct.id;
  END IF;

  INSERT INTO accounting.rental_leases (tenant_id, unit_id, contact_id, customer_id, rent, due_day, start_date, end_date, deposit_required)
    VALUES (p_tenant, u.id, ct.id, v_customer, v_rent, coalesce(nullif(p_data->>'due_day', '')::int, 1), v_start, v_end,
      coalesce(round(nullif(p_data->>'deposit_required', '')::numeric, 2), 0))
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.end_rental_lease(p_tenant uuid, p_lease uuid, p_end date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.rental_leases;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM accounting.rental_leases WHERE id = p_lease AND tenant_id = p_tenant AND status = 'active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active lease not found'; END IF;
  IF p_end IS NULL OR p_end < l.start_date THEN RAISE EXCEPTION 'Choose an end date on or after the start'; END IF;
  -- The link stops working once the lease ends
  UPDATE accounting.rental_leases SET status = 'ended', end_date = p_end, portal_token = NULL WHERE id = p_lease;
END;
$$;

-- Monthly rent invoices: one per active lease for the month, sent so it posts to the books
CREATE OR REPLACE FUNCTION accounting.run_rent_invoices(p_tenant uuid, p_month date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_period date := date_trunc('month', p_month)::date;
  v_last date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  l record; v_inv uuid; v_made int := 0; v_total numeric := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_month IS NULL THEN RAISE EXCEPTION 'Choose the month'; END IF;
  IF v_period > date_trunc('month', current_date + interval '1 month')::date THEN
    RAISE EXCEPTION 'You can bill this month or next month, not further ahead';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 17401));
  FOR l IN
    SELECT le.*, u.name AS unit_name, p.name AS property_name FROM accounting.rental_leases le
    JOIN accounting.rental_units u ON u.id = le.unit_id JOIN accounting.rental_properties p ON p.id = u.property_id
    WHERE le.tenant_id = p_tenant AND le.status = 'active' AND le.start_date <= v_last
      AND (le.end_date IS NULL OR le.end_date >= v_period)
      AND NOT EXISTS (SELECT 1 FROM accounting.rental_rent_invoices r WHERE r.lease_id = le.id AND r.period = v_period)
  LOOP
    INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, invoice_date, due_date, amount, currency, line_items, description)
      VALUES (p_tenant, '', l.customer_id, greatest(v_period, l.start_date), v_period + (l.due_day - 1), 0, accounting.base_currency(p_tenant),
        jsonb_build_array(jsonb_build_object('description', left('Rent for ' || l.property_name || ' ' || l.unit_name || ', ' || to_char(v_period, 'FMMonth YYYY'), 500),
          'quantity', 1, 'unit_price', l.rent)),
        left('Rent ' || to_char(v_period, 'FMMonth YYYY') || ': ' || l.property_name || ' ' || l.unit_name, 500))
      RETURNING id INTO v_inv;
    UPDATE accounting.invoices SET status = 'sent' WHERE id = v_inv;
    INSERT INTO accounting.rental_rent_invoices (tenant_id, lease_id, period, invoice_id) VALUES (p_tenant, l.id, v_period, v_inv);
    v_made := v_made + 1; v_total := v_total + l.rent;
  END LOOP;
  RETURN jsonb_build_object('invoices', v_made, 'total', v_total);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.move_rental_deposit(p_tenant uuid, p_lease uuid, p_kind text, p_amount numeric,
  p_date date, p_cash_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  l accounting.rental_leases; v_amt numeric := round(p_amount, 2); v_liab uuid := accounting.pl_account(p_tenant, '2350');
  v_lines jsonb; v_entry uuid; v_id uuid; v_who text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM accounting.rental_leases WHERE id = p_lease AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lease not found'; END IF;
  IF p_kind NOT IN ('receive', 'refund', 'keep') THEN RAISE EXCEPTION 'Unknown deposit movement'; END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  IF p_kind IN ('refund', 'keep') AND v_amt > accounting.rental_deposit_held(p_lease) THEN
    RAISE EXCEPTION 'Only % of this deposit is held', accounting.rental_deposit_held(p_lease);
  END IF;
  IF p_kind IN ('receive', 'refund') THEN PERFORM accounting.check_cash_account(p_tenant, p_cash_account); END IF;
  SELECT name INTO v_who FROM crm.contacts WHERE id = l.contact_id;

  v_lines := CASE p_kind
    WHEN 'receive' THEN jsonb_build_array(jsonb_build_object('account_id', p_cash_account, 'debit', v_amt),
      jsonb_build_object('account_id', v_liab, 'credit', v_amt))
    WHEN 'refund' THEN jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_amt))
    ELSE jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt),
      jsonb_build_object('account_id', accounting.pl_account(p_tenant, '4300'), 'credit', v_amt)) END;
  v_entry := accounting.insert_entry(p_tenant, p_date,
    left(CASE p_kind WHEN 'receive' THEN 'Deposit received from ' WHEN 'refund' THEN 'Deposit refunded to ' ELSE 'Deposit kept from ' END
      || coalesce(v_who, 'tenant') || coalesce(' - ' || nullif(btrim(p_note), ''), ''), 300), 'tenant_deposit', p_lease, NULL, v_lines);
  INSERT INTO accounting.rental_deposit_moves (tenant_id, lease_id, kind, amount, move_date, cash_account_id, note, entry_id)
    VALUES (p_tenant, p_lease, p_kind, v_amt, p_date, CASE WHEN p_kind <> 'keep' THEN p_cash_account END, nullif(btrim(p_note), ''), v_entry)
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.rental_portal_link(p_tenant uuid, p_lease uuid)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_token text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT portal_token INTO v_token FROM accounting.rental_leases WHERE id = p_lease AND tenant_id = p_tenant AND status = 'active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active lease not found'; END IF;
  IF v_token IS NULL THEN
    v_token := translate(encode(extensions.gen_random_bytes(24), 'base64'), '+/=', '-_');
    UPDATE accounting.rental_leases SET portal_token = v_token WHERE id = p_lease;
  END IF;
  RETURN v_token;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.lease_detail(p_tenant uuid, p_lease uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.rental_leases WHERE id = p_lease AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Lease not found'; END IF;
  RETURN jsonb_build_object(
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'period', r.period, 'due_date', i.due_date,
        'amount', i.amount, 'open', i.amount - i.amount_paid - i.amount_credited, 'status', i.status) ORDER BY r.period DESC)
      FROM accounting.rental_rent_invoices r JOIN accounting.invoices i ON i.id = r.invoice_id WHERE r.lease_id = p_lease), '[]'),
    'deposits', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', d.kind, 'amount', d.amount, 'date', d.move_date, 'note', d.note) ORDER BY d.move_date DESC, d.created_at DESC)
      FROM accounting.rental_deposit_moves d WHERE d.lease_id = p_lease), '[]'),
    'repairs', coalesce((SELECT jsonb_agg(jsonb_build_object('job_id', j.id, 'number', j.number, 'title', j.title, 'status', j.status, 'created_at', j.created_at) ORDER BY j.created_at DESC)
      FROM accounting.rental_repairs rr JOIN field.jobs j ON j.id = rr.job_id WHERE rr.lease_id = p_lease), '[]'));
END;
$$;

-- Tenant portal (no account; the link is the key) ------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.portal_tenant(p_token text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.rental_leases; b record;
BEGIN
  IF p_token IS NULL OR length(p_token) < 20 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO l FROM accounting.rental_leases WHERE portal_token = p_token AND status = 'active';
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO b FROM accounting.rental_balance(l.id);
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = l.tenant_id),
    'tenant', (SELECT name FROM crm.contacts WHERE id = l.contact_id),
    'unit', (SELECT p.name || ' · ' || u.name FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id WHERE u.id = l.unit_id),
    'address', (SELECT p.address FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id WHERE u.id = l.unit_id),
    'rent', l.rent, 'due_day', l.due_day, 'currency', accounting.base_currency(l.tenant_id),
    'balance', b.balance, 'overdue', b.arrears, 'deposit_held', accounting.rental_deposit_held(l.id),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('number', i.invoice_number, 'period', r.period, 'due_date', i.due_date,
        'amount', i.amount, 'open', i.amount - i.amount_paid - i.amount_credited, 'status', i.status) ORDER BY r.period DESC)
      FROM (SELECT * FROM accounting.rental_rent_invoices WHERE lease_id = l.id ORDER BY period DESC LIMIT 24) r
      JOIN accounting.invoices i ON i.id = r.invoice_id WHERE i.status <> 'void'), '[]'),
    'repairs', coalesce((SELECT jsonb_agg(jsonb_build_object('number', j.number, 'title', j.title, 'status', j.status, 'created_at', j.created_at) ORDER BY j.created_at DESC)
      FROM accounting.rental_repairs rr JOIN field.jobs j ON j.id = rr.job_id WHERE rr.lease_id = l.id), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.portal_tenant_repair(p_token text, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  l accounting.rental_leases; ct crm.contacts; v_job uuid; v_unit text; v_addr text;
  v_title text := left(btrim(coalesce(p_data->>'title', '')), 120);
  v_desc text := left(btrim(coalesce(p_data->>'description', '')), 3000);
  v_priority text := CASE WHEN p_data->>'urgent' = 'true' THEN 'high' ELSE 'normal' END;
BEGIN
  IF p_token IS NULL OR length(p_token) < 20 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO l FROM accounting.rental_leases WHERE portal_token = p_token AND status = 'active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Tell us what needs fixing in a few words'; END IF;
  IF (SELECT count(*) FROM accounting.rental_repairs WHERE lease_id = l.id AND created_at > now() - interval '1 day') >= 5 THEN
    RAISE EXCEPTION 'You have sent several requests today. We’ll be in touch, or call the office if it’s urgent.';
  END IF;
  SELECT * INTO ct FROM crm.contacts WHERE id = l.contact_id;
  SELECT p.name || ' ' || u.name, p.address INTO v_unit, v_addr
    FROM accounting.rental_units u JOIN accounting.rental_properties p ON p.id = u.property_id WHERE u.id = l.unit_id;
  v_job := field.save_job_core(l.tenant_id, NULL, jsonb_build_object(
    'title', left('Repair: ' || v_title, 200), 'contact_id', ct.id, 'customer_id', l.customer_id, 'customer_name', ct.name,
    'site_address', left(coalesce(v_addr || ', ', '') || v_unit, 500), 'priority', v_priority,
    'description', left('Sent by the tenant from their portal (' || v_unit || ').' || CASE WHEN v_desc <> '' THEN E'\n\n' || v_desc ELSE '' END, 4000)), 'manual');
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (l.tenant_id, v_job, 'new', 'Repair request from the tenant portal');
  INSERT INTO accounting.rental_repairs (tenant_id, lease_id, job_id) VALUES (l.tenant_id, l.id, v_job);
  RETURN jsonb_build_object('number', (SELECT number FROM field.jobs WHERE id = v_job));
END;
$$;

-- Unit availability board -----------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.unit_board(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'address', p.address,
        'units', coalesce((SELECT jsonb_agg(jsonb_build_object('id', u.id, 'name', u.name, 'unit_type', u.unit_type, 'size_sqm', u.size_sqm,
            'sale_price', u.sale_price, 'status', u.sale_status, 'buyer_id', u.buyer_contact_id, 'buyer', c.name, 'note', u.sale_note,
            'changed_at', u.status_changed_at) ORDER BY u.name)
          FROM accounting.rental_units u LEFT JOIN crm.contacts c ON c.id = u.buyer_contact_id WHERE u.property_id = p.id), '[]')) ORDER BY p.name)
      FROM accounting.rental_properties p WHERE p.tenant_id = p_tenant AND p.kind = 'project'), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.set_unit_sale(p_tenant uuid, p_unit uuid, p_status text, p_buyer uuid, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE u accounting.rental_units;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT u2.* INTO u FROM accounting.rental_units u2 JOIN accounting.rental_properties p ON p.id = u2.property_id
    WHERE u2.id = p_unit AND u2.tenant_id = p_tenant AND p.kind = 'project' FOR UPDATE OF u2;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unit not found'; END IF;
  IF p_status NOT IN ('available', 'reserved', 'sold') THEN RAISE EXCEPTION 'Choose available, reserved or sold'; END IF;
  IF p_status IN ('reserved', 'sold') AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_buyer AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the buyer from your contacts';
  END IF;
  UPDATE accounting.rental_units SET sale_status = p_status,
    buyer_contact_id = CASE WHEN p_status = 'available' THEN NULL ELSE p_buyer END,
    sale_note = nullif(btrim(coalesce(p_note, '')), ''), status_changed_at = now()
  WHERE id = p_unit;
END;
$$;

-- Loans -----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_loan_product(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Give the product a name'; END IF;
  IF coalesce(p_data->>'method', '') NOT IN ('flat', 'reducing') THEN RAISE EXCEPTION 'Choose flat or reducing balance'; END IF;
  IF coalesce(p_data->>'frequency', '') NOT IN ('weekly', 'fortnightly', 'monthly') THEN RAISE EXCEPTION 'Choose how often repayments are due'; END IF;
  IF nullif(p_data->>'annual_rate', '') IS NULL OR (p_data->>'annual_rate')::numeric < 0 OR (p_data->>'annual_rate')::numeric > 200 THEN
    RAISE EXCEPTION 'Enter a yearly interest rate between 0 and 200 percent';
  END IF;
  IF nullif(p_data->>'term_count', '') IS NULL OR (p_data->>'term_count')::int NOT BETWEEN 1 AND 520 THEN
    RAISE EXCEPTION 'Enter the number of repayments (1 to 520)';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.loan_products (tenant_id, name, method, annual_rate, term_count, frequency)
      VALUES (p_tenant, btrim(p_data->>'name'), p_data->>'method', (p_data->>'annual_rate')::numeric, (p_data->>'term_count')::int, p_data->>'frequency')
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.loan_products SET name = btrim(p_data->>'name'), method = p_data->>'method', annual_rate = (p_data->>'annual_rate')::numeric,
      term_count = (p_data->>'term_count')::int, frequency = p_data->>'frequency', active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- The repayment schedule for a loan, as rows. Last instalment takes the rounding.
CREATE OR REPLACE FUNCTION accounting.loan_schedule_rows(p_principal numeric, p_method text, p_rate numeric, p_n int, p_freq text, p_first date)
 RETURNS TABLE (n int, due_date date, principal_due numeric, interest_due numeric)
 LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $$
DECLARE
  per int := CASE p_freq WHEN 'weekly' THEN 52 WHEN 'fortnightly' THEN 26 ELSE 12 END;
  r numeric := p_rate / 100 / per;
  bal numeric := p_principal; pay numeric; i int; v_int numeric; v_prin numeric;
  flat_int numeric; flat_prin numeric;
BEGIN
  IF p_method = 'flat' THEN
    flat_int := round(p_principal * p_rate / 100 * p_n / per, 2);
    flat_prin := round(p_principal / p_n, 2);
  ELSE
    pay := CASE WHEN r = 0 THEN p_principal / p_n ELSE p_principal * r / (1 - power(1 + r, -p_n)) END;
  END IF;
  FOR i IN 1..p_n LOOP
    n := i;
    due_date := CASE p_freq WHEN 'weekly' THEN p_first + (i - 1) * 7 WHEN 'fortnightly' THEN p_first + (i - 1) * 14
      ELSE (p_first + (i - 1) * interval '1 month')::date END;
    IF p_method = 'flat' THEN
      v_prin := CASE WHEN i = p_n THEN bal ELSE flat_prin END;
      v_int := CASE WHEN i = p_n THEN flat_int - round(flat_int / p_n, 2) * (p_n - 1) ELSE round(flat_int / p_n, 2) END;
    ELSE
      v_int := round(bal * r, 2);
      v_prin := CASE WHEN i = p_n THEN bal ELSE round(pay - v_int, 2) END;
    END IF;
    bal := bal - v_prin;
    principal_due := v_prin; interest_due := v_int;
    RETURN NEXT;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.create_loan(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  pr accounting.loan_products; v_id uuid; v_num int;
  v_amt numeric := round(nullif(p_data->>'principal', '')::numeric, 2);
  v_first date := nullif(p_data->>'first_due', '')::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM accounting.loan_products WHERE id = nullif(p_data->>'product_id', '')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a loan product'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = nullif(p_data->>'contact_id', '')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the borrower from your contacts';
  END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter the loan amount'; END IF;
  IF v_first IS NULL THEN RAISE EXCEPTION 'Choose the first repayment date'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 17402));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.loans WHERE tenant_id = p_tenant;
  INSERT INTO accounting.loans (tenant_id, number, product_id, contact_id, principal, method, annual_rate, term_count, frequency, first_due)
    VALUES (p_tenant, v_num, pr.id, (p_data->>'contact_id')::uuid, v_amt, pr.method, pr.annual_rate, pr.term_count, pr.frequency, v_first)
    RETURNING id INTO v_id;
  INSERT INTO accounting.loan_schedule (loan_id, tenant_id, n, due_date, principal_due, interest_due)
    SELECT v_id, p_tenant, s.n, s.due_date, s.principal_due, s.interest_due
    FROM accounting.loan_schedule_rows(v_amt, pr.method, pr.annual_rate, pr.term_count, pr.frequency, v_first) s;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.disburse_loan(p_tenant uuid, p_loan uuid, p_date date, p_cash_account uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE ln accounting.loans; v_entry uuid; v_who text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ln FROM accounting.loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Loan not found'; END IF;
  IF ln.status <> 'pending' THEN RAISE EXCEPTION 'This loan has already been paid out'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  IF p_date > ln.first_due THEN RAISE EXCEPTION 'Pay the loan out before its first repayment date'; END IF;
  PERFORM accounting.check_cash_account(p_tenant, p_cash_account);
  SELECT name INTO v_who FROM crm.contacts WHERE id = ln.contact_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, left('Loan ' || ln.number || ' paid out to ' || coalesce(v_who, 'borrower'), 300),
    'loan_disbursement', p_loan, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.pl_account(p_tenant, '1220'), 'debit', ln.principal),
      jsonb_build_object('account_id', p_cash_account, 'credit', ln.principal)));
  UPDATE accounting.loans SET status = 'active', disbursed_on = p_date, disburse_account_id = p_cash_account, disburse_entry_id = v_entry WHERE id = p_loan;
  RETURN v_entry;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.record_loan_repayment(p_tenant uuid, p_loan uuid, p_amount numeric, p_date date,
  p_cash_account uuid, p_reference text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  ln accounting.loans; s record; v_left numeric := round(p_amount, 2); v_take numeric;
  v_int numeric := 0; v_prin numeric := 0; v_owed numeric; v_lines jsonb; v_entry uuid; v_who text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ln FROM accounting.loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Loan not found'; END IF;
  IF ln.status <> 'active' THEN RAISE EXCEPTION 'Only a paid-out, open loan can take repayments'; END IF;
  IF v_left IS NULL OR v_left <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < ln.disbursed_on THEN RAISE EXCEPTION 'Choose a date between the payout and today'; END IF;
  PERFORM accounting.check_cash_account(p_tenant, p_cash_account);
  SELECT sum(principal_due - principal_paid + interest_due - interest_paid) INTO v_owed FROM accounting.loan_schedule WHERE loan_id = p_loan;
  IF v_left > v_owed THEN RAISE EXCEPTION 'That is more than the % still owed on this loan', v_owed; END IF;

  -- Oldest instalment first, interest before principal
  FOR s IN SELECT * FROM accounting.loan_schedule WHERE loan_id = p_loan
      AND principal_paid + interest_paid < principal_due + interest_due ORDER BY n FOR UPDATE LOOP
    EXIT WHEN v_left <= 0;
    v_take := least(v_left, s.interest_due - s.interest_paid);
    v_int := v_int + v_take; v_left := v_left - v_take;
    UPDATE accounting.loan_schedule SET interest_paid = interest_paid + v_take WHERE loan_id = p_loan AND n = s.n;
    v_take := least(v_left, s.principal_due - s.principal_paid);
    v_prin := v_prin + v_take; v_left := v_left - v_take;
    UPDATE accounting.loan_schedule SET principal_paid = principal_paid + v_take WHERE loan_id = p_loan AND n = s.n;
  END LOOP;

  SELECT name INTO v_who FROM crm.contacts WHERE id = ln.contact_id;
  v_lines := jsonb_build_array(jsonb_build_object('account_id', p_cash_account, 'debit', v_prin + v_int));
  IF v_prin > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', accounting.pl_account(p_tenant, '1220'), 'credit', v_prin); END IF;
  IF v_int > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', accounting.pl_account(p_tenant, '4200'), 'credit', v_int); END IF;
  v_entry := accounting.insert_entry(p_tenant, p_date, left('Loan ' || ln.number || ' repayment from ' || coalesce(v_who, 'borrower')
    || coalesce(' - ' || nullif(btrim(p_reference), ''), ''), 300), 'loan_repayment', p_loan, NULL, v_lines);
  INSERT INTO accounting.loan_repayments (tenant_id, loan_id, paid_on, amount, principal, interest, cash_account_id, reference, entry_id)
    VALUES (p_tenant, p_loan, p_date, v_prin + v_int, v_prin, v_int, p_cash_account, nullif(btrim(p_reference), ''), v_entry);
  IF NOT EXISTS (SELECT 1 FROM accounting.loan_schedule WHERE loan_id = p_loan AND principal_paid + interest_paid < principal_due + interest_due) THEN
    UPDATE accounting.loans SET status = 'closed' WHERE id = p_loan;
  END IF;
  RETURN jsonb_build_object('principal', v_prin, 'interest', v_int, 'entry_id', v_entry);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.loans_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'products', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'tenant_id' ORDER BY p.name) FROM accounting.loan_products p WHERE p.tenant_id = p_tenant), '[]'),
    'loans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'number', l.number, 'borrower', c.name, 'product', p.name,
        'principal', l.principal, 'method', l.method, 'annual_rate', l.annual_rate, 'term_count', l.term_count, 'frequency', l.frequency,
        'status', l.status, 'disbursed_on', l.disbursed_on, 'first_due', l.first_due,
        'principal_left', (SELECT sum(principal_due - principal_paid) FROM accounting.loan_schedule s WHERE s.loan_id = l.id),
        'owed', (SELECT sum(principal_due - principal_paid + interest_due - interest_paid) FROM accounting.loan_schedule s WHERE s.loan_id = l.id),
        'overdue', (SELECT coalesce(sum(principal_due - principal_paid + interest_due - interest_paid), 0) FROM accounting.loan_schedule s
          WHERE s.loan_id = l.id AND s.due_date < current_date),
        'next_due', (SELECT min(due_date) FROM accounting.loan_schedule s WHERE s.loan_id = l.id AND principal_paid + interest_paid < principal_due + interest_due))
        ORDER BY l.number DESC)
      FROM accounting.loans l JOIN crm.contacts c ON c.id = l.contact_id JOIN accounting.loan_products p ON p.id = l.product_id
      WHERE l.tenant_id = p_tenant), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'),
    'ledger', (SELECT coalesce(sum(jl.debit - jl.credit), 0) FROM accounting.journal_lines jl
      WHERE jl.tenant_id = p_tenant AND jl.account_id = accounting.account_by_code(p_tenant, '1220')));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.loan_detail(p_tenant uuid, p_loan uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.loans WHERE id = p_loan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Loan not found'; END IF;
  RETURN jsonb_build_object(
    'schedule', (SELECT jsonb_agg(jsonb_build_object('n', n, 'due_date', due_date, 'principal_due', principal_due, 'interest_due', interest_due,
        'principal_paid', principal_paid, 'interest_paid', interest_paid) ORDER BY n) FROM accounting.loan_schedule WHERE loan_id = p_loan),
    'repayments', coalesce((SELECT jsonb_agg(jsonb_build_object('paid_on', paid_on, 'amount', amount, 'principal', principal, 'interest', interest,
        'reference', reference) ORDER BY paid_on DESC, created_at DESC) FROM accounting.loan_repayments WHERE loan_id = p_loan), '[]'));
END;
$$;

-- Portfolio at risk: a loan is at risk from the day its oldest unpaid instalment fell due
CREATE OR REPLACE FUNCTION accounting.portfolio_at_risk(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    WITH l AS (
      SELECT ln.id, ln.number, c.name AS borrower,
        (SELECT sum(principal_due - principal_paid) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id) AS principal_left,
        (SELECT coalesce(sum(principal_due - principal_paid + interest_due - interest_paid), 0) FROM accounting.loan_schedule s
          WHERE s.loan_id = ln.id AND s.due_date < v_as_of) AS overdue,
        (SELECT v_as_of - min(due_date) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id AND s.due_date < v_as_of
          AND principal_paid + interest_paid < principal_due + interest_due) AS days
      FROM accounting.loans ln JOIN crm.contacts c ON c.id = ln.contact_id
      WHERE ln.tenant_id = p_tenant AND ln.status = 'active')
    SELECT jsonb_build_object('as_of', v_as_of,
      'loans', count(*), 'outstanding', coalesce(sum(principal_left), 0),
      'par1', coalesce(sum(principal_left) FILTER (WHERE days >= 1), 0),
      'par30', coalesce(sum(principal_left) FILTER (WHERE days > 30), 0),
      'par90', coalesce(sum(principal_left) FILTER (WHERE days > 90), 0),
      'count1', count(*) FILTER (WHERE days >= 1), 'count30', count(*) FILTER (WHERE days > 30), 'count90', count(*) FILTER (WHERE days > 90),
      'at_risk', coalesce(jsonb_agg(jsonb_build_object('id', id, 'number', number, 'borrower', borrower, 'principal_left', principal_left,
        'overdue', overdue, 'days', days) ORDER BY days DESC) FILTER (WHERE days >= 1), '[]'))
    FROM l);
END;
$$;

-- Grants ----------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION accounting.pl_account(uuid, text), accounting.check_cash_account(uuid, uuid), accounting.rental_deposit_held(uuid),
  accounting.rental_balance(uuid), accounting.loan_schedule_rows(numeric, text, numeric, int, text, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION
  accounting.rent_roll(uuid), accounting.save_rental_property(uuid, uuid, jsonb), accounting.save_rental_unit(uuid, uuid, jsonb),
  accounting.create_rental_lease(uuid, jsonb), accounting.end_rental_lease(uuid, uuid, date), accounting.run_rent_invoices(uuid, date),
  accounting.move_rental_deposit(uuid, uuid, text, numeric, date, uuid, text), accounting.rental_portal_link(uuid, uuid),
  accounting.lease_detail(uuid, uuid), accounting.unit_board(uuid), accounting.set_unit_sale(uuid, uuid, text, uuid, text),
  accounting.save_loan_product(uuid, uuid, jsonb), accounting.create_loan(uuid, jsonb), accounting.disburse_loan(uuid, uuid, date, uuid),
  accounting.record_loan_repayment(uuid, uuid, numeric, date, uuid, text), accounting.loans_overview(uuid), accounting.loan_detail(uuid, uuid),
  accounting.portfolio_at_risk(uuid, date), accounting.portal_tenant(text), accounting.portal_tenant_repair(text, jsonb)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.rent_roll(uuid), accounting.save_rental_property(uuid, uuid, jsonb), accounting.save_rental_unit(uuid, uuid, jsonb),
  accounting.create_rental_lease(uuid, jsonb), accounting.end_rental_lease(uuid, uuid, date), accounting.run_rent_invoices(uuid, date),
  accounting.move_rental_deposit(uuid, uuid, text, numeric, date, uuid, text), accounting.rental_portal_link(uuid, uuid),
  accounting.lease_detail(uuid, uuid), accounting.unit_board(uuid), accounting.set_unit_sale(uuid, uuid, text, uuid, text),
  accounting.save_loan_product(uuid, uuid, jsonb), accounting.create_loan(uuid, jsonb), accounting.disburse_loan(uuid, uuid, date, uuid),
  accounting.record_loan_repayment(uuid, uuid, numeric, date, uuid, text), accounting.loans_overview(uuid), accounting.loan_detail(uuid, uuid),
  accounting.portfolio_at_risk(uuid, date)
  TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.portal_tenant(text), accounting.portal_tenant_repair(text, jsonb) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
