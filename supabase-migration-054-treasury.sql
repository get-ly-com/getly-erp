-- Run after supabase-migration-053b.
-- Treasury, worked out from the company's own books.
-- * Cash is the ledger balance of every cash or bank account.
-- * The 13-week forecast uses open invoices and bills, by due date. Each customer's invoices are
--   moved by how late that customer has paid before, so the forecast learns from history.
-- * Loans and credit lines, FX hedges and the minimum cash buffer are kept here, per company.
-- * Live FX rates, Treasury yields and SOFR come from the app's /api/finance/market route.
-- Everyone in the company can read; viewers can't change anything (accounting.require_member).

CREATE SCHEMA treasury;
GRANT USAGE ON SCHEMA treasury TO authenticated;

CREATE TABLE treasury.settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_cash NUMERIC(16, 2) NOT NULL DEFAULT 0 CHECK (min_cash >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE treasury.facilities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lender TEXT NOT NULL CHECK (char_length(btrim(lender)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL CHECK (kind IN ('term_loan', 'revolver', 'overdraft', 'note', 'lease')),
  limit_amount NUMERIC(16, 2) CHECK (limit_amount IS NULL OR limit_amount > 0),
  drawn NUMERIC(16, 2) NOT NULL DEFAULT 0 CHECK (drawn >= 0),
  rate_type TEXT NOT NULL DEFAULT 'fixed' CHECK (rate_type IN ('fixed', 'floating')),
  -- Fixed: the annual rate in %. Floating: the margin over SOFR in %.
  rate NUMERIC(7, 4) NOT NULL CHECK (rate BETWEEN -5 AND 50),
  maturity DATE,
  notes TEXT CHECK (char_length(notes) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (limit_amount IS NULL OR drawn <= limit_amount)
);
CREATE INDEX idx_treasury_facilities_tenant ON treasury.facilities (tenant_id);

CREATE TABLE treasury.hedges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  -- sell: the company will sell the foreign currency (covers money owed to it)
  -- buy: the company will buy it (covers bills it owes)
  side TEXT NOT NULL CHECK (side IN ('sell', 'buy')),
  notional NUMERIC(16, 2) NOT NULL CHECK (notional > 0),
  -- Base currency per one unit of the foreign currency
  contract_rate NUMERIC(18, 8) NOT NULL CHECK (contract_rate > 0),
  value_date DATE NOT NULL,
  counterparty TEXT CHECK (char_length(counterparty) <= 120),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_treasury_hedges_tenant ON treasury.hedges (tenant_id, value_date);

ALTER TABLE treasury.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.facilities ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.hedges ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.facilities FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.hedges FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.settings, treasury.facilities, treasury.hedges TO authenticated;

-- =====================================================================================
-- Reading
-- =====================================================================================
CREATE FUNCTION treasury.require_reader(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- Everything the Treasury screens need in one call
CREATE FUNCTION treasury.overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT;
  result JSON;
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  base := accounting.base_currency(p_tenant);

  WITH cash AS (
    SELECT a.id, a.code, a.name,
      coalesce(sum(l.debit - l.credit), 0) AS balance,
      max(e.entry_date) AS last_movement,
      (SELECT max(b.line_date) FROM accounting.bank_lines b WHERE b.account_id = a.id) AS last_statement
    FROM accounting.accounts a
    LEFT JOIN accounting.journal_lines l ON l.account_id = a.id
    LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active
    GROUP BY a.id
  ),
  -- How many days late each customer has paid, on average, over the last two years
  lateness AS (
    SELECT i.customer_id,
      round(avg(greatest(i.paid_at::date - i.due_date, 0)))::int AS days_late,
      count(*) AS paid_invoices
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at IS NOT NULL AND i.due_date IS NOT NULL
      AND i.paid_at > now() - interval '2 years'
    GROUP BY i.customer_id
  ),
  items AS (
    SELECT 'in' AS direction, i.id, i.invoice_number AS number,
      coalesce(c.name, i.customer_name) AS party,
      coalesce(i.due_date, i.invoice_date) AS due_date,
      coalesce(lt.days_late, 0) AS days_late,
      coalesce(i.due_date, i.invoice_date) + coalesce(lt.days_late, 0) AS expected_date,
      i.base_amount - i.base_settled AS base_open,
      coalesce(nullif(i.currency, ''), base) AS currency,
      CASE WHEN i.base_amount > 0 THEN round(i.amount * (i.base_amount - i.base_settled) / i.base_amount, 2)
        ELSE i.amount - i.amount_paid - i.amount_credited END AS open_amount
    FROM accounting.invoices i
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    LEFT JOIN lateness lt ON lt.customer_id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.base_amount > i.base_settled
    UNION ALL
    SELECT 'out', b.id, b.bill_number, v.name,
      coalesce(b.due_date, b.bill_date), 0, coalesce(b.due_date, b.bill_date),
      b.base_amount - b.base_settled,
      coalesce(nullif(b.currency, ''), base),
      CASE WHEN b.base_amount > 0 THEN round(b.amount * (b.base_amount - b.base_settled) / b.base_amount, 2)
        ELSE b.amount - b.amount_paid END
    FROM accounting.bills b
    JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.base_amount > b.base_settled
  )
  SELECT json_build_object(
    'base', base,
    'as_of', current_date,
    'min_cash', coalesce((SELECT min_cash FROM treasury.settings WHERE tenant_id = p_tenant), 0),
    'cash', coalesce((SELECT json_agg(c ORDER BY c.code) FROM cash c), '[]'::json),
    'items', coalesce((SELECT json_agg(i ORDER BY i.expected_date, i.number) FROM items i), '[]'::json),
    'customers_with_history', (SELECT count(*) FROM lateness),
    'facilities', coalesce((
      SELECT json_agg(f ORDER BY f.maturity NULLS LAST, f.lender)
      FROM (SELECT id, lender, kind, limit_amount, drawn, rate_type, rate, maturity, notes FROM treasury.facilities WHERE tenant_id = p_tenant) f
    ), '[]'::json),
    'hedges', coalesce((
      SELECT json_agg(h ORDER BY h.value_date, h.currency)
      FROM (SELECT id, currency, side, notional, contract_rate, value_date, counterparty FROM treasury.hedges WHERE tenant_id = p_tenant) h
    ), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- =====================================================================================
-- Changing (owners, admins and accountants: anyone accounting.require_member lets write)
-- =====================================================================================
CREATE FUNCTION treasury.set_min_cash(p_tenant UUID, p_amount NUMERIC)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_amount IS NULL OR p_amount < 0 THEN
    RAISE EXCEPTION 'Enter a minimum cash amount of zero or more';
  END IF;
  INSERT INTO treasury.settings (tenant_id, min_cash) VALUES (p_tenant, round(p_amount, 2))
  ON CONFLICT (tenant_id) DO UPDATE SET min_cash = excluded.min_cash, updated_at = now();
END;
$$;

CREATE FUNCTION treasury.save_facility(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_lender TEXT := nullif(btrim(coalesce(p_data->>'lender', '')), '');
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'term_loan');
  v_limit NUMERIC := nullif(p_data->>'limit_amount', '')::numeric;
  v_drawn NUMERIC := coalesce(nullif(p_data->>'drawn', '')::numeric, 0);
  v_rate_type TEXT := coalesce(nullif(p_data->>'rate_type', ''), 'fixed');
  v_rate NUMERIC := nullif(p_data->>'rate', '')::numeric;
  v_maturity DATE := nullif(p_data->>'maturity', '')::date;
  v_notes TEXT := nullif(btrim(coalesce(p_data->>'notes', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_lender IS NULL THEN RAISE EXCEPTION 'Enter the lender'; END IF;
  IF v_rate IS NULL THEN RAISE EXCEPTION 'Enter the interest rate'; END IF;
  IF v_drawn < 0 THEN RAISE EXCEPTION 'The amount drawn can''t be below zero'; END IF;
  IF v_limit IS NOT NULL AND v_drawn > v_limit THEN RAISE EXCEPTION 'The amount drawn is above the limit'; END IF;
  IF v_kind NOT IN ('term_loan', 'revolver', 'overdraft', 'note', 'lease') THEN RAISE EXCEPTION 'Choose a type of borrowing'; END IF;
  IF v_rate_type NOT IN ('fixed', 'floating') THEN RAISE EXCEPTION 'Choose fixed or floating'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO treasury.facilities (tenant_id, lender, kind, limit_amount, drawn, rate_type, rate, maturity, notes)
    VALUES (p_tenant, left(v_lender, 120), v_kind, v_limit, v_drawn, v_rate_type, v_rate, v_maturity, left(v_notes, 500))
    RETURNING id INTO v_id;
  ELSE
    UPDATE treasury.facilities SET lender = left(v_lender, 120), kind = v_kind, limit_amount = v_limit, drawn = v_drawn,
      rate_type = v_rate_type, rate = v_rate, maturity = v_maturity, notes = left(v_notes, 500), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION treasury.delete_facility(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.facilities WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

CREATE FUNCTION treasury.save_hedge(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_currency TEXT := upper(btrim(coalesce(p_data->>'currency', '')));
  v_side TEXT := coalesce(nullif(p_data->>'side', ''), 'sell');
  v_notional NUMERIC := nullif(p_data->>'notional', '')::numeric;
  v_rate NUMERIC := nullif(p_data->>'contract_rate', '')::numeric;
  v_date DATE := nullif(p_data->>'value_date', '')::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Choose a currency'; END IF;
  IF v_currency = accounting.base_currency(p_tenant) THEN RAISE EXCEPTION 'Choose a currency other than your base currency'; END IF;
  IF v_side NOT IN ('sell', 'buy') THEN RAISE EXCEPTION 'Choose sell or buy'; END IF;
  IF v_notional IS NULL OR v_notional <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF v_rate IS NULL OR v_rate <= 0 THEN RAISE EXCEPTION 'Enter the contract rate'; END IF;
  IF v_date IS NULL THEN RAISE EXCEPTION 'Enter the value date'; END IF;
  INSERT INTO treasury.hedges (tenant_id, currency, side, notional, contract_rate, value_date, counterparty)
  VALUES (p_tenant, v_currency, v_side, round(v_notional, 2), v_rate, v_date, left(nullif(btrim(coalesce(p_data->>'counterparty', '')), ''), 120))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION treasury.delete_hedge(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.hedges WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA treasury FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.overview(UUID), treasury.set_min_cash(UUID, NUMERIC),
  treasury.save_facility(UUID, UUID, JSONB), treasury.delete_facility(UUID, UUID),
  treasury.save_hedge(UUID, JSONB), treasury.delete_hedge(UUID, UUID) TO authenticated;

-- Add treasury to the API's schema list, keeping every schema other apps have already added
DO $$
DECLARE
  current_list TEXT;
BEGIN
  SELECT substr(setting, length('pgrst.db_schemas=') + 1) INTO current_list
  FROM pg_roles, unnest(rolconfig) AS setting
  WHERE rolname = 'authenticator' AND setting LIKE 'pgrst.db_schemas=%';
  current_list := coalesce(nullif(current_list, ''), 'public, graphql_public');
  IF NOT ('treasury' = ANY (SELECT trim(s) FROM unnest(string_to_array(current_list, ',')) AS s)) THEN
    EXECUTE format('ALTER ROLE authenticator SET pgrst.db_schemas = %L', current_list || ', treasury');
  END IF;
END;
$$;
NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';
