-- Shop: gift cards.
-- * Selling a gift card is not revenue. The money taken is debited to the cash, card or bank account
--   and credited to 2250 Gift Cards Outstanding (a liability, created per company on first use).
-- * Using a card at the till goes through commerce.register_gift_card_sale, a wrapper around the
--   unchanged commerce.register_sale. The sale is invoiced exactly as any till sale (revenue, tax,
--   cost of sales). The gift card part is passed to register_sale as one extra card payment, so the
--   invoice is settled in full by the existing code; the wrapper then posts
--   Dr 2250 Gift Cards Outstanding / Cr <that card account> for the same amount, which nets the card
--   account back to zero for that part and takes the amount off the liability. The order payment row
--   is relabelled 'gift_card' so the drawer and card totals stay right.
--   Why a wrapper: register_sale accepts only cash and card tenders and requires them to cover the
--   whole amount due, and accounting.record_payment only accepts cash accounts, so redeeming inside
--   register_sale would mean rewriting it.
-- * Gift cards are in the company's base currency.

ALTER TABLE commerce.order_payments DROP CONSTRAINT order_payments_method_check;
ALTER TABLE commerce.order_payments ADD CONSTRAINT order_payments_method_check
  CHECK (method IN ('cash', 'card', 'bank', 'online', 'gift_card'));

CREATE TABLE commerce.gift_cards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[A-Z0-9]{6,24}$'),
  initial_balance NUMERIC(14, 2) NOT NULL CHECK (initial_balance > 0),
  current_balance NUMERIC(14, 2) NOT NULL CHECK (current_balance >= 0 AND current_balance <= initial_balance),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'used', 'void')),
  expires_on DATE,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  issued_in_order UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  paid_by TEXT NOT NULL CHECK (paid_by IN ('cash', 'card', 'bank')),
  journal_entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  note TEXT CHECK (char_length(note) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE INDEX idx_commerce_gift_cards_customer ON commerce.gift_cards (customer_id);

CREATE TABLE commerce.gift_card_ledger (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  gift_card_id UUID NOT NULL REFERENCES commerce.gift_cards(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('issue', 'redeem')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount <> 0),
  balance_after NUMERIC(14, 2) NOT NULL CHECK (balance_after >= 0),
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  journal_entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_commerce_gift_ledger_card ON commerce.gift_card_ledger (gift_card_id, created_at);

ALTER TABLE commerce.gift_cards ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.gift_card_ledger ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON commerce.gift_cards FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
CREATE POLICY tenant_rows ON commerce.gift_card_ledger FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
REVOKE ALL ON commerce.gift_cards, commerce.gift_card_ledger FROM PUBLIC, anon;
GRANT SELECT ON commerce.gift_cards, commerce.gift_card_ledger TO authenticated;

-- 2250 Gift Cards Outstanding, created on first use
CREATE FUNCTION commerce.gift_card_account(p_tenant UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := accounting.account_by_code(p_tenant, '2250');
BEGIN
  IF v_id IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system)
      VALUES (p_tenant, '2250', 'Gift Cards Outstanding', 'liability', true)
      ON CONFLICT (tenant_id, code) DO NOTHING RETURNING id INTO v_id;
    v_id := coalesce(v_id, accounting.account_by_code(p_tenant, '2250'));
  ELSIF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_id AND type = 'liability' AND is_active) THEN
    RAISE EXCEPTION 'Account 2250 is used for something else. Gift cards need it as an active liability account.';
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.gift_code(p_code TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
$$;

CREATE FUNCTION commerce.gift_card_json(g commerce.gift_cards)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object('id', g.id, 'code', g.code, 'initial_balance', g.initial_balance,
    'current_balance', g.current_balance, 'currency', g.currency,
    'status', CASE WHEN g.status = 'active' AND g.expires_on < current_date THEN 'expired' ELSE g.status END,
    'expires_on', g.expires_on, 'customer_id', g.customer_id,
    'customer_name', (SELECT name FROM accounting.customers c WHERE c.id = g.customer_id),
    'issued_in_order', g.issued_in_order, 'paid_by', g.paid_by, 'note', g.note, 'created_at', g.created_at);
$$;

-- Sell a gift card: { amount, paid_by: cash|card|bank, code?, customer_id?, expires_on?, note? }
CREATE FUNCTION commerce.issue_gift_card(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  v_amount NUMERIC := round(commerce.to_num(p_data->'amount', 'the amount'), 2);
  v_method TEXT := coalesce(p_data->>'paid_by', 'cash');
  v_code TEXT := commerce.gift_code(p_data->>'code');
  v_customer UUID;
  v_expires DATE;
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_entry UUID;
  g commerce.gift_cards;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(v_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount to put on the card'; END IF;
  IF v_amount > 100000 THEN RAISE EXCEPTION 'Gift cards can hold up to 100,000'; END IF;
  IF v_method NOT IN ('cash', 'card', 'bank') THEN RAISE EXCEPTION 'Choose how the customer paid'; END IF;
  IF s.currency <> accounting.base_currency(p_tenant) THEN
    RAISE EXCEPTION 'Gift cards work when the shop sells in your company currency';
  END IF;
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the note under 300 characters'; END IF;
  IF coalesce(p_data->>'expires_on', '') <> '' THEN
    BEGIN v_expires := (p_data->>'expires_on')::date;
    EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter a valid expiry date'; END;
    IF v_expires <= current_date THEN RAISE EXCEPTION 'Pick an expiry date in the future'; END IF;
  END IF;
  IF coalesce(p_data->>'customer_id', '') <> '' THEN
    IF p_data->>'customer_id' !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Customer not found'; END IF;
    SELECT id INTO v_customer FROM accounting.customers
      WHERE id = (p_data->>'customer_id')::uuid AND tenant_id = p_tenant AND is_active;
    IF v_customer IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
  END IF;
  IF v_code = '' THEN
    LOOP
      v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
      EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = v_code);
    END LOOP;
  ELSIF v_code !~ '^[A-Z0-9]{6,24}$' THEN
    RAISE EXCEPTION 'Gift card codes are 6 to 24 letters and numbers';
  ELSIF EXISTS (SELECT 1 FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = v_code) THEN
    RAISE EXCEPTION 'That code is already on another gift card';
  END IF;

  v_entry := accounting.insert_entry(p_tenant, current_date, 'Gift card sold ' || right(v_code, 4), 'manual', NULL, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', commerce.account_for(p_tenant, v_method), 'debit', v_amount),
      jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'credit', v_amount)));

  INSERT INTO commerce.gift_cards (tenant_id, code, initial_balance, current_balance, currency, expires_on, customer_id,
      paid_by, journal_entry_id, note, created_by)
    VALUES (p_tenant, v_code, v_amount, v_amount, s.currency, v_expires, v_customer, v_method, v_entry, v_note, auth.uid())
    RETURNING * INTO g;
  INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, journal_entry_id, created_by)
    VALUES (p_tenant, g.id, 'issue', v_amount, v_amount, v_entry, auth.uid());
  RETURN commerce.gift_card_json(g);
END;
$$;

CREATE FUNCTION commerce.gift_card_balance(p_tenant UUID, p_code TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.gift_cards;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = commerce.gift_code(p_code);
  IF NOT FOUND THEN RAISE EXCEPTION 'No gift card with that code'; END IF;
  RETURN commerce.gift_card_json(g);
END;
$$;

CREATE FUNCTION commerce.list_gift_cards(p_tenant UUID, p_search TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'cards', coalesce((SELECT json_agg(commerce.gift_card_json(g) ORDER BY g.created_at DESC) FROM (
      SELECT g.* FROM commerce.gift_cards g LEFT JOIN accounting.customers c ON c.id = g.customer_id
      WHERE g.tenant_id = p_tenant AND (coalesce(btrim(p_search), '') = ''
        OR g.code LIKE '%' || commerce.gift_code(p_search) || '%' OR c.name ILIKE '%' || btrim(p_search) || '%')
      ORDER BY g.created_at DESC LIMIT 300) g), '[]'::json),
    'outstanding', coalesce((SELECT sum(current_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND status = 'active'), 0),
    'sold', coalesce((SELECT sum(initial_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant), 0),
    'active', (SELECT count(*) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND status = 'active'
      AND (expires_on IS NULL OR expires_on >= current_date)),
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'base_currency', accounting.base_currency(p_tenant));
END;
$$;

CREATE FUNCTION commerce.gift_card_history(p_tenant UUID, p_card UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.gift_cards WHERE id = p_card AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('id', l.id, 'kind', l.kind, 'amount', l.amount, 'balance_after', l.balance_after,
      'order_id', l.order_id, 'order_number', o.number, 'created_at', l.created_at) ORDER BY l.created_at DESC, l.kind DESC)
    FROM commerce.gift_card_ledger l LEFT JOIN commerce.orders o ON o.id = l.order_id
    WHERE l.gift_card_id = p_card AND l.tenant_id = p_tenant), '[]'::json);
END;
$$;

-- A till sale part-paid (or fully paid) by gift card: the register_sale payload plus
-- gift_code and gift_amount. Cash and card cover whatever the gift card does not.
CREATE FUNCTION commerce.register_gift_card_sale(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  g commerce.gift_cards;
  v_use NUMERIC := round(commerce.to_num(p_data->'gift_amount', 'the gift card amount'), 2);
  v_result JSON;
  v_order UUID;
  op commerce.order_payments;
  pay accounting.payments;
  v_entry UUID;
  v_left NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Add at least one product'; END IF;
  IF coalesce(v_use, 0) <= 0 THEN RAISE EXCEPTION 'Enter how much to take off the gift card'; END IF;
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = commerce.gift_code(p_data->>'gift_code') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No gift card with that code'; END IF;
  IF g.status = 'void' THEN RAISE EXCEPTION 'That gift card was cancelled'; END IF;
  IF g.status = 'used' OR g.current_balance <= 0 THEN RAISE EXCEPTION 'That gift card has nothing left on it'; END IF;
  IF g.expires_on < current_date THEN RAISE EXCEPTION 'That gift card expired on %', to_char(g.expires_on, 'FMDD Mon YYYY'); END IF;
  IF g.currency <> (commerce.settings_or_default(p_tenant)).currency THEN RAISE EXCEPTION 'That gift card is in %', g.currency; END IF;
  IF v_use > g.current_balance THEN
    RAISE EXCEPTION 'The gift card has % left', to_char(g.current_balance, 'FM999999990.00');
  END IF;
  IF jsonb_typeof(coalesce(p_data->'payments', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Add how the customer paid'; END IF;

  -- register_sale settles the invoice; the gift part rides along as the last card payment
  v_result := commerce.register_sale(p_tenant, (p_data - 'gift_code' - 'gift_amount')
    || jsonb_build_object('payments', coalesce(p_data->'payments', '[]'::jsonb) || jsonb_build_array(jsonb_build_object('method', 'card', 'amount', v_use))));
  v_order := (v_result->>'id')::uuid;

  SELECT * INTO op FROM commerce.order_payments
    WHERE order_id = v_order AND tenant_id = p_tenant AND method = 'card' AND amount = v_use
    ORDER BY created_at DESC, id LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The gift card payment did not save. Please try again.'; END IF;
  SELECT * INTO pay FROM accounting.payments WHERE id = op.payment_id;

  -- Move the gift part from the card account to the gift card liability
  v_entry := accounting.insert_entry(p_tenant, current_date,
    'Gift card ' || right(g.code, 4) || ' used on till sale #' || (v_result->>'number'), 'manual', NULL, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'debit', pay.base_amount),
      jsonb_build_object('account_id', pay.account_id, 'credit', pay.base_amount)));

  UPDATE commerce.order_payments SET method = 'gift_card', reference = 'Gift card ending ' || right(g.code, 4) WHERE id = op.id;
  v_left := g.current_balance - v_use;
  UPDATE commerce.gift_cards SET current_balance = v_left, status = CASE WHEN v_left = 0 THEN 'used' ELSE status END WHERE id = g.id;
  INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, order_id, journal_entry_id, created_by)
    VALUES (p_tenant, g.id, 'redeem', -v_use, v_left, v_order, v_entry, auth.uid());

  RETURN (v_result::jsonb || jsonb_build_object('gift_card_used', v_use, 'gift_card_left', v_left))::json;
END;
$$;

REVOKE ALL ON FUNCTION commerce.gift_card_account(UUID), commerce.gift_card_json(commerce.gift_cards) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.gift_code(TEXT), commerce.issue_gift_card(UUID, JSONB), commerce.gift_card_balance(UUID, TEXT),
  commerce.list_gift_cards(UUID, TEXT), commerce.gift_card_history(UUID, UUID), commerce.register_gift_card_sale(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.gift_code(TEXT), commerce.issue_gift_card(UUID, JSONB), commerce.gift_card_balance(UUID, TEXT),
  commerce.list_gift_cards(UUID, TEXT), commerce.gift_card_history(UUID, UUID), commerce.register_gift_card_sale(UUID, JSONB) TO authenticated;

NOTIFY pgrst, 'reload schema';
