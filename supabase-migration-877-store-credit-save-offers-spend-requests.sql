-- 877: three small features in one migration (rounds 8-9, builders 877/878/879 merged here)
--
-- A. Store credit as a refund method (shop)
--    Store credit reuses gift cards: each customer gets one gift_cards row with kind = 'store_credit' (a reusable
--    wallet with its own code). The balance sits in the same liability account as gift cards (2250), so every
--    existing redemption path (POS register_gift_card_sale) works. Changes:
--      * commerce.gift_cards.kind ('gift' or 'store_credit'), one wallet per customer
--      * gift_card_ledger kinds get 'credit' and 'adjust'; refunds.method gets 'store_credit' (appended, not rebuilt)
--      * commerce.refund_order accepts method 'store_credit' (named customer only): the credit note is made as before,
--        the money goes into the wallet instead of out of the till (Dr card clearing, Cr 2250, net zero on clearing)
--      * commerce.register_gift_card_sale: a store credit wallet can only be spent on a sale for its own customer,
--        and the payment reference says "Store credit"
--      * commerce.list_gift_cards shows gift cards only (store credit has its own list)
--      * commerce.sync_paid records only what is left after earlier order payments (so store credit is not double counted)
--      * new: customer_store_credit, list_store_credit, adjust_store_credit, apply_store_credit_to_order,
--        shop_store_credit_balance (public, for the web shop checkout, needs code + email)
--
-- B. Retention offers in the subscription cancel flow (billing)
--      * billing.save_offers: offers chosen by cancel reason: a % discount for N months, a pause for N months, or a
--        downgrade to a cheaper plan
--      * billing.save_offer_responses: every accepted or declined offer
--      * public (token) RPCs for the customer page /billing/[token]: portal_cancel_info, portal_cancel_offer,
--        portal_cancel_respond (declining cancels the same way portal_cancel does)
--      * team RPCs: save_offers_overview, save_save_offer, set_save_offer_active, delete_save_offer
--      * daily job resumes subscriptions paused by an offer when the pause ends
--
-- C. Spend requests with approval (spend)
--      * spend.requests: an employee asks for a card, a budget or a limit increase
--      * spend handlers (owners, admins, accountants) approve or decline. Approving a card calls spend.save_card;
--        approving a limit calls spend.save_card (manual cards) or spend.set_card_limits (Stripe cards, whose limits
--        Get-ly enforces in spend.issuing_decide); a budget is recorded as approved on the request
--      * pending requests are added to core.approvals_inbox (builder 888 had not added spend requests)

-- =====================================================================================================
-- A. STORE CREDIT
-- =====================================================================================================

ALTER TABLE commerce.gift_cards ADD COLUMN IF NOT EXISTS kind TEXT NOT NULL DEFAULT 'gift';
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'commerce.gift_cards'::regclass AND conname = 'gift_cards_kind_check') THEN
    ALTER TABLE commerce.gift_cards ADD CONSTRAINT gift_cards_kind_check CHECK (kind IN ('gift', 'store_credit'));
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS gift_cards_one_store_credit ON commerce.gift_cards (tenant_id, customer_id) WHERE kind = 'store_credit';

-- Append values to a text IN-list check constraint without dropping values someone else added
CREATE OR REPLACE FUNCTION public.m877_append_check(p_table regclass, p_name text, p_column text, p_add text[])
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE v_vals text[]; v_new text[];
BEGIN
  SELECT array_agg(m[1]) INTO v_vals FROM pg_constraint c, regexp_matches(pg_get_constraintdef(c.oid), '''([^'']+)''::text', 'g') m
    WHERE c.conrelid = p_table AND c.conname = p_name;
  IF v_vals IS NULL THEN RAISE EXCEPTION 'Constraint % not found', p_name; END IF;
  SELECT array_agg(x ORDER BY o) INTO v_new FROM (
    SELECT DISTINCT ON (x) x, o FROM unnest(v_vals || p_add) WITH ORDINALITY u(x, o) ORDER BY x, o) q;
  IF v_new <@ v_vals THEN RETURN; END IF;
  EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', p_table, p_name);
  EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I CHECK (%I = ANY (%L::text[]))', p_table, p_name, p_column, v_new);
END $$;
SELECT public.m877_append_check('commerce.gift_card_ledger', 'gift_card_ledger_kind_check', 'kind', ARRAY['credit', 'adjust']);
SELECT public.m877_append_check('commerce.refunds', 'refunds_method_check', 'method', ARRAY['store_credit']);
DROP FUNCTION public.m877_append_check(regclass, text, text, text[]);

ALTER TABLE commerce.gift_card_ledger ADD COLUMN IF NOT EXISTS note TEXT CHECK (char_length(note) <= 300);

-- Internal: put money on a customer's wallet (creates it the first time)
CREATE OR REPLACE FUNCTION commerce.store_credit_add(p_tenant uuid, p_customer uuid, p_amount numeric, p_order uuid,
  p_entry uuid, p_kind text, p_note text)
RETURNS commerce.gift_cards LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.gift_cards; v_code text;
BEGIN
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND customer_id = p_customer AND kind = 'store_credit' FOR UPDATE;
  IF NOT FOUND THEN
    LOOP
      v_code := 'SC' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 14));
      EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = v_code);
    END LOOP;
    INSERT INTO commerce.gift_cards (tenant_id, code, initial_balance, current_balance, currency, customer_id, paid_by,
        journal_entry_id, note, created_by, kind)
      VALUES (p_tenant, v_code, p_amount, p_amount, accounting.base_currency(p_tenant), p_customer, 'card', p_entry,
        'Store credit', auth.uid(), 'store_credit')
      RETURNING * INTO g;
  ELSE
    UPDATE commerce.gift_cards SET initial_balance = initial_balance + p_amount, current_balance = current_balance + p_amount,
        status = 'active'
      WHERE id = g.id RETURNING * INTO g;
  END IF;
  INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, order_id, journal_entry_id, created_by, note)
    VALUES (p_tenant, g.id, p_kind, p_amount, g.current_balance, p_order, p_entry, auth.uid(), left(p_note, 300));
  RETURN g;
END $$;

-- Internal: true for the shared walk-in customer (store credit needs a named customer)
CREATE OR REPLACE FUNCTION commerce.is_walk_in(p_customer uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND name = 'Walk-in customer' AND email IS NULL);
$$;

-- refund_order: same as before plus method 'store_credit'
CREATE OR REPLACE FUNCTION commerce.refund_order(p_tenant uuid, p_order uuid, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
  ln commerce.order_lines;
  l JSONB;
  v_method TEXT := coalesce(p_data->>'method', '');
  v_reason TEXT := commerce.clean(p_data->>'reason', 301);
  v_restock BOOLEAN := coalesce((p_data->>'restock')::boolean, true);
  v_shift UUID;
  v_qty INT;
  v_piece NUMERIC;
  v_amount NUMERIC := 0;
  v_ship NUMERIC := 0;
  v_unit_cost NUMERIC;
  v_cost NUMERIC := 0;
  v_line_cost NUMERIC;
  v_moved inventory.movements;
  v_done JSONB := '[]';
  v_refund UUID := gen_random_uuid();
  v_credit UUID;
  v_points INT;
  v_clearing UUID;
  v_entry UUID;
  v_wallet commerce.gift_cards;
  s commerce.settings := commerce.settings_or_default(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_method NOT IN ('cash', 'card', 'bank', 'store_credit') THEN RAISE EXCEPTION 'Choose how the money goes back'; END IF;
  IF v_reason IS NULL OR char_length(v_reason) > 300 THEN RAISE EXCEPTION 'Add a reason (up to 300 characters)'; END IF;

  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order is already %', o.status; END IF;
  IF o.paid_amount - o.refunded <= 0 THEN RAISE EXCEPTION 'Nothing has been paid on this order yet. Cancel it instead.'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This order has no invoice, so it can''t be refunded here'; END IF;

  IF v_method = 'cash' THEN
    SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
    IF v_shift IS NULL THEN RAISE EXCEPTION 'Open the till to give cash back, or refund to card or bank'; END IF;
  END IF;
  IF v_method = 'store_credit' THEN
    IF o.customer_id IS NULL OR commerce.is_walk_in(o.customer_id) THEN
      RAISE EXCEPTION 'Store credit needs a named customer on the order. Refund to cash, card or bank instead.';
    END IF;
    IF o.currency <> accounting.base_currency(p_tenant) THEN
      RAISE EXCEPTION 'Store credit works when the order is in your company currency';
    END IF;
  END IF;

  IF jsonb_typeof(coalesce(p_data->'lines', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Choose what to refund'; END IF;
  FOR l IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'lines', '[]'::jsonb)) LOOP
    v_qty := commerce.to_int(l->'quantity', 'quantity');
    CONTINUE WHEN coalesce(v_qty, 0) = 0;
    IF coalesce(l->>'line_id', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Line not found'; END IF;
    SELECT * INTO ln FROM commerce.order_lines WHERE id = (l->>'line_id')::uuid AND order_id = o.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line not found'; END IF;
    IF v_qty < 0 OR v_qty > ln.quantity - ln.returned THEN
      RAISE EXCEPTION 'You can refund up to % of %', ln.quantity - ln.returned, ln.name;
    END IF;
    v_piece := CASE WHEN ln.returned + v_qty = ln.quantity THEN ln.total - ln.refunded
      ELSE round(ln.total * v_qty / ln.quantity, 2) END;
    v_line_cost := 0;
    IF v_restock AND ln.item_id IS NOT NULL THEN
      SELECT CASE WHEN -sum(change) > 0 THEN -sum(cost) / -sum(change) END INTO v_unit_cost
        FROM inventory.movements WHERE invoice_id = inv.id AND item_id = ln.item_id;
      v_line_cost := round(coalesce(v_unit_cost, (SELECT avg_cost FROM inventory.items WHERE id = ln.item_id), 0) * v_qty, 2);
      v_moved := inventory.move_stock_at(p_tenant, ln.item_id, NULL, v_qty, v_line_cost,
        'Returned on order #' || o.number, NULL, NULL, NULL);
      IF v_moved.cost <> 0 THEN
        PERFORM accounting.insert_entry(p_tenant, current_date, 'Stock returned on order #' || o.number || ' (' || ln.name || ')',
          'stock_adjustment', v_moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '5000', v_moved.cost));
      END IF;
      v_cost := v_cost + v_moved.cost;
    END IF;
    UPDATE commerce.order_lines SET returned = returned + v_qty, refunded = refunded + v_piece WHERE id = ln.id;
    v_amount := v_amount + v_piece;
    v_done := v_done || jsonb_build_object('line_id', ln.id, 'name', ln.name, 'quantity', v_qty, 'amount', v_piece);
  END LOOP;

  IF coalesce((p_data->>'shipping')::boolean, false) AND o.shipping > 0 AND NOT o.shipping_refunded THEN
    v_ship := o.shipping;
    v_amount := v_amount + v_ship;
  END IF;
  IF v_amount <= 0 THEN RAISE EXCEPTION 'Choose what to refund'; END IF;

  v_amount := least(v_amount, o.paid_amount - o.refunded, inv.amount_paid);
  IF v_amount <= 0 THEN RAISE EXCEPTION 'Nothing paid in money is left to refund on this order'; END IF;

  -- Store credit: the credit note pays out through the card clearing account, then the same amount moves
  -- from clearing into the store credit liability, so nothing leaves the business
  v_clearing := commerce.account_for(p_tenant, CASE WHEN v_method = 'store_credit' THEN 'card' ELSE v_method END);
  v_credit := accounting.create_refund(p_tenant, inv.id, current_date, v_amount, v_clearing,
    'Order #' || o.number || ': ' || v_reason, commerce.pay_rate(p_tenant, inv));

  IF v_method = 'store_credit' THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, 'Store credit for order #' || o.number, 'manual', NULL, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', v_clearing, 'debit', v_amount),
        jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'credit', v_amount)));
    v_wallet := commerce.store_credit_add(p_tenant, o.customer_id, v_amount, o.id, v_entry, 'credit', 'Refund on order #' || o.number);
  END IF;

  INSERT INTO commerce.refunds (id, tenant_id, order_id, shift_id, method, amount, restocked, stock_cost, lines, shipping, reason, credit_note_id, created_by)
    VALUES (v_refund, p_tenant, o.id, v_shift, v_method, v_amount, v_restock AND v_cost >= 0 AND jsonb_array_length(v_done) > 0,
      v_cost, v_done, v_ship, v_reason, v_credit, auth.uid());

  IF o.customer_id IS NOT NULL AND o.points_earned > 0 AND s.points_per_unit > 0 THEN
    v_points := least(o.points_earned, floor(v_amount * s.points_per_unit)::int);
    UPDATE commerce.loyalty SET points = greatest(points - v_points, 0), updated_at = now()
      WHERE tenant_id = p_tenant AND customer_id = o.customer_id;
    UPDATE commerce.orders SET points_earned = points_earned - v_points WHERE id = o.id;
  END IF;

  UPDATE commerce.orders SET refunded = refunded + v_amount, shipping_refunded = shipping_refunded OR v_ship > 0,
    status = CASE
      WHEN NOT EXISTS (SELECT 1 FROM commerce.order_lines WHERE order_id = o.id AND returned < quantity)
        AND (shipping = 0 OR shipping_refunded OR v_ship > 0) THEN 'refunded'
      ELSE status END
    WHERE id = o.id;

  RETURN json_build_object('amount', v_amount, 'stock_cost', v_cost,
    'store_credit_balance', v_wallet.current_balance, 'store_credit_code', v_wallet.code);
END;
$function$;

-- register_gift_card_sale: same as before; a store credit wallet only pays for its own customer's sale
CREATE OR REPLACE FUNCTION commerce.register_gift_card_sale(p_tenant uuid, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  g commerce.gift_cards;
  v_use NUMERIC := round(commerce.to_num(p_data->'gift_amount', 'the gift card amount'), 2);
  v_result JSON;
  v_order UUID;
  op commerce.order_payments;
  pay accounting.payments;
  v_entry UUID;
  v_left NUMERIC;
  v_label TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Add at least one product'; END IF;
  IF coalesce(v_use, 0) <= 0 THEN RAISE EXCEPTION 'Enter how much to take off the gift card'; END IF;
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND code = commerce.gift_code(p_data->>'gift_code') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No gift card with that code'; END IF;
  IF g.kind = 'store_credit' AND (coalesce(p_data->>'customer_id', '') <> coalesce(g.customer_id::text, '-')) THEN
    RAISE EXCEPTION 'Store credit can only be used on a sale for the customer it belongs to';
  END IF;
  v_label := CASE WHEN g.kind = 'store_credit' THEN 'Store credit' ELSE 'Gift card' END;
  IF g.status = 'void' THEN RAISE EXCEPTION 'That gift card was cancelled'; END IF;
  IF g.status = 'used' OR g.current_balance <= 0 THEN RAISE EXCEPTION 'That % has nothing left on it', lower(v_label); END IF;
  IF g.expires_on < current_date THEN RAISE EXCEPTION 'That gift card expired on %', to_char(g.expires_on, 'FMDD Mon YYYY'); END IF;
  IF g.currency <> (commerce.settings_or_default(p_tenant)).currency THEN RAISE EXCEPTION 'That gift card is in %', g.currency; END IF;
  IF v_use > g.current_balance THEN
    RAISE EXCEPTION 'The % has % left', lower(v_label), to_char(g.current_balance, 'FM999999990.00');
  END IF;
  IF jsonb_typeof(coalesce(p_data->'payments', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Add how the customer paid'; END IF;

  v_result := commerce.register_sale(p_tenant, (p_data - 'gift_code' - 'gift_amount')
    || jsonb_build_object('payments', coalesce(p_data->'payments', '[]'::jsonb) || jsonb_build_array(jsonb_build_object('method', 'card', 'amount', v_use))));
  v_order := (v_result->>'id')::uuid;

  SELECT * INTO op FROM commerce.order_payments
    WHERE order_id = v_order AND tenant_id = p_tenant AND method = 'card' AND amount = v_use
    ORDER BY created_at DESC, id LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The gift card payment did not save. Please try again.'; END IF;
  SELECT * INTO pay FROM accounting.payments WHERE id = op.payment_id;

  v_entry := accounting.insert_entry(p_tenant, current_date,
    v_label || ' ' || right(g.code, 4) || ' used on till sale #' || (v_result->>'number'), 'manual', NULL, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'debit', pay.base_amount),
      jsonb_build_object('account_id', pay.account_id, 'credit', pay.base_amount)));

  UPDATE commerce.order_payments SET method = 'gift_card',
    reference = CASE WHEN g.kind = 'store_credit' THEN 'Store credit' ELSE 'Gift card ending ' || right(g.code, 4) END WHERE id = op.id;
  v_left := g.current_balance - v_use;
  UPDATE commerce.gift_cards SET current_balance = v_left, status = CASE WHEN v_left = 0 THEN 'used' ELSE status END WHERE id = g.id;
  INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, order_id, journal_entry_id, created_by)
    VALUES (p_tenant, g.id, 'redeem', -v_use, v_left, v_order, v_entry, auth.uid());

  RETURN (v_result::jsonb || jsonb_build_object('gift_card_used', v_use, 'gift_card_left', v_left))::json;
END;
$function$;

-- list_gift_cards: gift cards only (store credit wallets are listed by list_store_credit)
CREATE OR REPLACE FUNCTION commerce.list_gift_cards(p_tenant uuid, p_search text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'cards', coalesce((SELECT json_agg(commerce.gift_card_json(g) ORDER BY g.created_at DESC) FROM (
      SELECT g.* FROM commerce.gift_cards g LEFT JOIN accounting.customers c ON c.id = g.customer_id
      WHERE g.tenant_id = p_tenant AND g.kind = 'gift' AND (coalesce(btrim(p_search), '') = ''
        OR g.code LIKE '%' || commerce.gift_code(p_search) || '%' OR c.name ILIKE '%' || btrim(p_search) || '%')
      ORDER BY g.created_at DESC LIMIT 300) g), '[]'::json),
    'outstanding', coalesce((SELECT sum(current_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'gift' AND status = 'active'), 0),
    'sold', coalesce((SELECT sum(initial_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'gift'), 0),
    'active', (SELECT count(*) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'gift' AND status = 'active'
      AND (expires_on IS NULL OR expires_on >= current_date)),
    'store_credit_outstanding', coalesce((SELECT sum(current_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'store_credit'), 0),
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'base_currency', accounting.base_currency(p_tenant));
END;
$function$;

-- sync_paid: same as before, but only the part not already recorded as an order payment (store credit) is added
CREATE OR REPLACE FUNCTION commerce.sync_paid(p_tenant uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r RECORD;
  v_rest NUMERIC;
BEGIN
  FOR r IN
    SELECT o.id, i.id AS invoice_id, i.amount_paid,
      EXISTS (SELECT 1 FROM accounting.online_payments op WHERE op.invoice_id = i.id AND op.status = 'paid') AS online
    FROM commerce.orders o JOIN accounting.invoices i ON i.id = o.invoice_id AND i.tenant_id = o.tenant_id
    WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.paid_at IS NULL
      AND o.status IN ('new', 'packed', 'shipped') AND i.status = 'paid' AND i.amount_paid > 0
    FOR UPDATE OF o
  LOOP
    v_rest := r.amount_paid - coalesce((SELECT sum(amount) FROM commerce.order_payments WHERE order_id = r.id), 0);
    UPDATE commerce.orders SET paid_at = now(), paid_amount = r.amount_paid,
      status = CASE WHEN status = 'new' THEN 'paid' ELSE status END
      WHERE id = r.id;
    IF v_rest > 0 THEN
      INSERT INTO commerce.order_payments (tenant_id, order_id, method, amount, reference)
        VALUES (p_tenant, r.id, CASE WHEN r.online THEN 'online' ELSE 'bank' END, v_rest,
          CASE WHEN r.online THEN 'Paid online by card' ELSE 'Recorded in Accounting' END);
      PERFORM commerce.award_points(p_tenant, r.id, v_rest);
    END IF;
  END LOOP;
END;
$function$;

-- One customer's store credit: balance, code and history
CREATE OR REPLACE FUNCTION commerce.customer_store_credit(p_tenant uuid, p_customer uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.gift_cards; c accounting.customers;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO c FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND customer_id = p_customer AND kind = 'store_credit';
  RETURN json_build_object('customer_id', c.id, 'customer_name', c.name, 'email', c.email,
    'balance', coalesce(g.current_balance, 0), 'code', g.code, 'currency', coalesce(g.currency, accounting.base_currency(p_tenant)),
    'history', coalesce((SELECT json_agg(json_build_object('id', l.id, 'kind', l.kind, 'amount', l.amount, 'balance_after', l.balance_after,
        'order_id', l.order_id, 'order_number', o.number, 'note', l.note, 'created_at', l.created_at) ORDER BY l.created_at DESC)
      FROM commerce.gift_card_ledger l LEFT JOIN commerce.orders o ON o.id = l.order_id
      WHERE l.gift_card_id = g.id AND l.tenant_id = p_tenant), '[]'::json));
END $$;

-- Every customer with store credit
CREATE OR REPLACE FUNCTION commerce.list_store_credit(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_search text := commerce.clean(p_search, 100);
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN json_build_object(
    'wallets', coalesce((SELECT json_agg(r ORDER BY r.balance DESC, r.customer_name) FROM (
      SELECT g.id, g.code, g.customer_id, c.name AS customer_name, c.email, g.current_balance AS balance, g.initial_balance AS credited,
        g.initial_balance - g.current_balance AS used, g.currency,
        (SELECT max(l.created_at) FROM commerce.gift_card_ledger l WHERE l.gift_card_id = g.id) AS last_activity
      FROM commerce.gift_cards g JOIN accounting.customers c ON c.id = g.customer_id
      WHERE g.tenant_id = p_tenant AND g.kind = 'store_credit'
        AND (v_search IS NULL OR c.name ILIKE '%' || v_search || '%' OR c.email ILIKE '%' || v_search || '%' OR g.code LIKE '%' || commerce.gift_code(v_search) || '%')
      LIMIT 500) r), '[]'::json),
    'outstanding', coalesce((SELECT sum(current_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'store_credit'), 0),
    'credited', coalesce((SELECT sum(initial_balance) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'store_credit'), 0),
    'customers', (SELECT count(*) FROM commerce.gift_cards WHERE tenant_id = p_tenant AND kind = 'store_credit' AND current_balance > 0),
    'currency', accounting.base_currency(p_tenant),
    'can_adjust', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')));
END $$;

-- Goodwill credit (positive) or a correction (negative). Owners and admins only.
-- Goodwill is an expense (6950 Customer goodwill credit); a correction reverses it.
CREATE OR REPLACE FUNCTION commerce.adjust_store_credit(p_tenant uuid, p_customer uuid, p_amount numeric, p_note text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_amount numeric := round(p_amount, 2);
  v_note text := commerce.clean(p_note, 301);
  v_expense uuid;
  v_entry uuid;
  g commerce.gift_cards;
BEGIN
  PERFORM access.check(p_tenant, true,
    EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'Only owners and admins can change store credit by hand');
  IF coalesce(v_amount, 0) = 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF abs(v_amount) > 100000 THEN RAISE EXCEPTION 'Store credit changes can be up to 100,000'; END IF;
  IF v_note IS NULL OR char_length(v_note) > 300 THEN RAISE EXCEPTION 'Add a reason (up to 300 characters)'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant AND is_active) OR commerce.is_walk_in(p_customer) THEN
    RAISE EXCEPTION 'Choose a named customer';
  END IF;

  v_expense := accounting.account_by_code(p_tenant, '6950');
  IF v_expense IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system)
      VALUES (p_tenant, '6950', 'Customer goodwill credit', 'expense', true)
      ON CONFLICT (tenant_id, code) DO NOTHING RETURNING id INTO v_expense;
    v_expense := coalesce(v_expense, accounting.account_by_code(p_tenant, '6950'));
  END IF;

  IF v_amount > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, 'Store credit given: ' || v_note, 'manual', NULL, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_expense, 'debit', v_amount),
                        jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'credit', v_amount)));
    g := commerce.store_credit_add(p_tenant, p_customer, v_amount, NULL, v_entry, 'adjust', v_note);
  ELSE
    SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND customer_id = p_customer AND kind = 'store_credit' FOR UPDATE;
    IF NOT FOUND OR g.current_balance < -v_amount THEN
      RAISE EXCEPTION 'The customer has % store credit', to_char(coalesce(g.current_balance, 0), 'FM999999990.00');
    END IF;
    v_entry := accounting.insert_entry(p_tenant, current_date, 'Store credit taken off: ' || v_note, 'manual', NULL, NULL,
      jsonb_build_array(jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'debit', -v_amount),
                        jsonb_build_object('account_id', v_expense, 'credit', -v_amount)));
    UPDATE commerce.gift_cards SET current_balance = current_balance + v_amount,
        status = CASE WHEN current_balance + v_amount = 0 THEN 'used' ELSE status END
      WHERE id = g.id RETURNING * INTO g;
    INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, journal_entry_id, created_by, note)
      VALUES (p_tenant, g.id, 'adjust', v_amount, g.current_balance, v_entry, auth.uid(), v_note);
  END IF;
  RETURN commerce.customer_store_credit(p_tenant, p_customer);
END $$;

-- Pay an open order (for example a web shop order) with the customer's store credit
CREATE OR REPLACE FUNCTION commerce.apply_store_credit_to_order(p_tenant uuid, p_order uuid, p_amount numeric)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
  g commerce.gift_cards;
  v_amount numeric := round(p_amount, 2);
  v_owed numeric;
  v_clearing uuid;
  v_payment uuid;
  v_entry uuid;
  v_left numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order is %', o.status; END IF;
  IF o.customer_id IS NULL OR commerce.is_walk_in(o.customer_id) THEN RAISE EXCEPTION 'This order has no named customer'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This order has no invoice yet'; END IF;
  v_owed := inv.amount - inv.amount_paid - inv.amount_credited;
  IF v_owed <= 0 THEN RAISE EXCEPTION 'This order is already paid'; END IF;
  IF inv.currency <> accounting.base_currency(p_tenant) THEN RAISE EXCEPTION 'Store credit works when the order is in your company currency'; END IF;
  SELECT * INTO g FROM commerce.gift_cards WHERE tenant_id = p_tenant AND customer_id = o.customer_id AND kind = 'store_credit' FOR UPDATE;
  IF NOT FOUND OR g.current_balance <= 0 THEN RAISE EXCEPTION 'This customer has no store credit'; END IF;
  v_amount := coalesce(v_amount, least(g.current_balance, v_owed));
  IF v_amount <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF v_amount > g.current_balance THEN RAISE EXCEPTION 'The customer has % store credit', to_char(g.current_balance, 'FM999999990.00'); END IF;
  IF v_amount > v_owed THEN RAISE EXCEPTION 'Only % is still owed on this order', to_char(v_owed, 'FM999999990.00'); END IF;

  v_clearing := commerce.account_for(p_tenant, 'card');
  v_payment := accounting.record_payment(p_tenant, inv.id, NULL, v_clearing, current_date, v_amount, 'Store credit', 1);
  v_entry := accounting.insert_entry(p_tenant, current_date, 'Store credit used on order #' || o.number, 'manual', NULL, NULL,
    jsonb_build_array(jsonb_build_object('account_id', commerce.gift_card_account(p_tenant), 'debit', v_amount),
                      jsonb_build_object('account_id', v_clearing, 'credit', v_amount)));
  INSERT INTO commerce.order_payments (tenant_id, order_id, shift_id, method, amount, payment_id, reference, created_by)
    VALUES (p_tenant, o.id, NULL, 'gift_card', v_amount, v_payment, 'Store credit', auth.uid());
  v_left := g.current_balance - v_amount;
  UPDATE commerce.gift_cards SET current_balance = v_left, status = CASE WHEN v_left = 0 THEN 'used' ELSE status END WHERE id = g.id;
  INSERT INTO commerce.gift_card_ledger (tenant_id, gift_card_id, kind, amount, balance_after, order_id, journal_entry_id, created_by)
    VALUES (p_tenant, g.id, 'redeem', -v_amount, v_left, o.id, v_entry, auth.uid());

  IF v_amount = v_owed AND o.paid_at IS NULL THEN
    UPDATE commerce.orders SET paid_at = now(), paid_amount = paid_amount + v_amount,
      status = CASE WHEN status = 'new' THEN 'paid' ELSE status END WHERE id = o.id;
  ELSE
    UPDATE commerce.orders SET paid_amount = paid_amount + v_amount WHERE id = o.id;
  END IF;
  RETURN json_build_object('used', v_amount, 'left', v_left, 'still_owed', v_owed - v_amount, 'order_number', o.number);
END $$;

-- Public, for the web shop: what is left on a store credit code (code and the customer's email must both match)
CREATE OR REPLACE FUNCTION commerce.shop_store_credit_balance(p_slug text, p_email text, p_code text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings; g commerce.gift_cards;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT g2.* INTO g FROM commerce.gift_cards g2 JOIN accounting.customers c ON c.id = g2.customer_id
    WHERE g2.tenant_id = s.tenant_id AND g2.kind = 'store_credit' AND g2.code = commerce.gift_code(p_code)
      AND lower(c.email) = lower(btrim(coalesce(p_email, '')));
  IF NOT FOUND THEN RAISE EXCEPTION 'That store credit code and email don''t match'; END IF;
  RETURN json_build_object('balance', g.current_balance, 'currency', g.currency);
END $$;

-- =====================================================================================================
-- B. RETENTION (SAVE) OFFERS
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS billing.save_offers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 120),
  reasons TEXT[] NOT NULL DEFAULT '{}',
  offer_type TEXT NOT NULL CHECK (offer_type IN ('discount', 'pause', 'downgrade')),
  percent_off NUMERIC CHECK (percent_off > 0 AND percent_off <= 100),
  discount_months INT CHECK (discount_months BETWEEN 1 AND 24),
  pause_months INT CHECK (pause_months BETWEEN 1 AND 6),
  downgrade_plan_id UUID REFERENCES billing.plans(id) ON DELETE SET NULL,
  headline TEXT CHECK (char_length(headline) <= 160),
  message TEXT CHECK (char_length(message) <= 600),
  coupon_ids JSONB NOT NULL DEFAULT '{}'::jsonb,
  is_active BOOLEAN NOT NULL DEFAULT true,
  position INT NOT NULL DEFAULT 0,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (reasons <@ ARRAY['too_expensive', 'missing_features', 'switched', 'not_using', 'support', 'temporary', 'business_closed', 'other']::text[]),
  CHECK (offer_type <> 'discount' OR (percent_off IS NOT NULL AND discount_months IS NOT NULL)),
  CHECK (offer_type <> 'pause' OR pause_months IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS save_offers_tenant ON billing.save_offers (tenant_id, is_active, position);

CREATE TABLE IF NOT EXISTS billing.save_offer_responses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  offer_id UUID REFERENCES billing.save_offers(id) ON DELETE SET NULL,
  offer_name TEXT NOT NULL CHECK (char_length(offer_name) <= 120),
  offer_type TEXT NOT NULL CHECK (offer_type IN ('discount', 'pause', 'downgrade')),
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  reason TEXT NOT NULL,
  outcome TEXT NOT NULL CHECK (outcome IN ('accepted', 'declined')),
  mrr_before NUMERIC,
  detail JSONB NOT NULL DEFAULT '{}'::jsonb,
  resume_on DATE,
  resumed_at TIMESTAMPTZ,
  actor TEXT NOT NULL DEFAULT 'customer' CHECK (actor IN ('customer', 'team')),
  note TEXT CHECK (char_length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS save_offer_responses_tenant ON billing.save_offer_responses (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS save_offer_responses_sub ON billing.save_offer_responses (subscription_id, created_at DESC);
CREATE INDEX IF NOT EXISTS save_offer_responses_offer ON billing.save_offer_responses (offer_id);
CREATE INDEX IF NOT EXISTS save_offer_responses_resume ON billing.save_offer_responses (resume_on) WHERE resume_on IS NOT NULL AND resumed_at IS NULL;

ALTER TABLE billing.save_offers ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.save_offer_responses ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['save_offers', 'save_offer_responses'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON billing.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON billing.%I FOR SELECT USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
REVOKE ALL ON billing.save_offers, billing.save_offer_responses FROM anon;
GRANT SELECT ON billing.save_offers, billing.save_offer_responses TO authenticated;

CREATE OR REPLACE FUNCTION billing.reason_label(p_reason text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_reason WHEN 'too_expensive' THEN 'It costs too much' WHEN 'missing_features' THEN 'It is missing something I need'
    WHEN 'switched' THEN 'I am moving to another provider' WHEN 'not_using' THEN 'I don''t use it enough'
    WHEN 'support' THEN 'I had a problem with support' WHEN 'temporary' THEN 'I only need a break'
    WHEN 'business_closed' THEN 'My business is closing' ELSE 'Something else' END;
$$;

-- Internal: the subscription behind a portal token
CREATE OR REPLACE FUNCTION billing.portal_sub(p_token text)
RETURNS billing.subscriptions LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This billing page is not available'; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This billing page is not available'; END IF;
  RETURN sub;
END $$;

-- Internal: the new lines if the most expensive line is swapped for p_plan (same quantity), or NULL if not possible
CREATE OR REPLACE FUNCTION billing.downgrade_lines(p_sub billing.subscriptions, p_plan uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_top uuid; v_lines jsonb; v_checked jsonb; v_new numeric;
BEGIN
  IF p_plan IS NULL OR EXISTS (SELECT 1 FROM billing.subscription_lines WHERE subscription_id = p_sub.id AND plan_id = p_plan) THEN RETURN NULL; END IF;
  SELECT id INTO v_top FROM billing.subscription_lines WHERE subscription_id = p_sub.id ORDER BY quantity * unit_price DESC, id LIMIT 1;
  IF v_top IS NULL THEN RETURN NULL; END IF;
  SELECT jsonb_agg(jsonb_build_object('plan_id', CASE WHEN l.id = v_top THEN p_plan ELSE l.plan_id END, 'quantity', l.quantity))
    INTO v_lines FROM billing.subscription_lines l WHERE l.subscription_id = p_sub.id;
  BEGIN
    v_checked := billing.check_lines(p_sub.tenant_id, p_sub.currency, v_lines, p_sub.id);
  EXCEPTION WHEN OTHERS THEN RETURN NULL;
  END;
  IF v_checked->0->>'interval_unit' <> p_sub.interval_unit OR (v_checked->0->>'interval_count')::int <> p_sub.interval_count THEN RETURN NULL; END IF;
  SELECT coalesce(sum((l->>'quantity')::int * (l->>'unit_price')::numeric), 0) INTO v_new FROM jsonb_array_elements(v_checked) l;
  IF v_new >= billing.period_amount(p_sub.id) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('lines', v_lines, 'new_amount', v_new, 'plan_name', (SELECT name FROM billing.plans WHERE id = p_plan));
END $$;

-- Internal: the offer this subscription would get for this reason (NULL if none)
CREATE OR REPLACE FUNCTION billing.pick_save_offer(p_sub billing.subscriptions, p_reason text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE o billing.save_offers; v_down jsonb; v_amount numeric := billing.period_amount(p_sub.id); v_months numeric;
BEGIN
  IF p_sub.status NOT IN ('trial', 'active', 'past_due') OR p_sub.cancel_at_period_end THEN RETURN NULL; END IF;
  -- One accepted save offer a year per subscription
  IF EXISTS (SELECT 1 FROM billing.save_offer_responses WHERE subscription_id = p_sub.id AND outcome = 'accepted'
             AND created_at > now() - interval '365 days') THEN RETURN NULL; END IF;
  FOR o IN SELECT * FROM billing.save_offers WHERE tenant_id = p_sub.tenant_id AND is_active
             AND (cardinality(reasons) = 0 OR p_reason = ANY (reasons))
           ORDER BY (cardinality(reasons) > 0) DESC, position, created_at LOOP
    IF o.offer_type = 'discount' THEN
      CONTINUE WHEN v_amount <= 0 OR EXISTS (SELECT 1 FROM billing.subscription_coupons WHERE subscription_id = p_sub.id
        AND removed_at IS NULL AND (remaining IS NULL OR remaining > 0));
      v_months := billing.period_months(p_sub.interval_unit, p_sub.interval_count);
      RETURN json_build_object('id', o.id, 'type', 'discount', 'headline', coalesce(o.headline, 'Stay and save ' || trim(to_char(o.percent_off, 'FM990.##')) || '%'),
        'message', o.message, 'percent_off', o.percent_off, 'months', o.discount_months,
        'bills', greatest(1, ceil(o.discount_months / greatest(v_months, 0.01)))::int,
        'current_amount', v_amount, 'new_amount', round(v_amount * (100 - o.percent_off) / 100, 2), 'currency', p_sub.currency);
    ELSIF o.offer_type = 'pause' THEN
      CONTINUE WHEN p_sub.status <> 'active';
      RETURN json_build_object('id', o.id, 'type', 'pause', 'headline', coalesce(o.headline, 'Take a break instead'),
        'message', o.message, 'months', o.pause_months, 'resume_on', (current_date + make_interval(months => o.pause_months))::date,
        'currency', p_sub.currency);
    ELSE
      CONTINUE WHEN p_sub.status = 'trial';
      v_down := billing.downgrade_lines(p_sub, o.downgrade_plan_id);
      CONTINUE WHEN v_down IS NULL;
      RETURN json_build_object('id', o.id, 'type', 'downgrade', 'headline', coalesce(o.headline, 'Switch to ' || (v_down->>'plan_name')),
        'message', o.message, 'plan_name', v_down->>'plan_name', 'current_amount', v_amount,
        'new_amount', (v_down->>'new_amount')::numeric, 'currency', p_sub.currency);
    END IF;
  END LOOP;
  RETURN NULL;
END $$;

-- Public: what the customer sees before cancelling
CREATE OR REPLACE FUNCTION billing.portal_cancel_info(p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions := billing.portal_sub(p_token);
BEGIN
  RETURN json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = sub.tenant_id),
    'number', 'SUB-' || lpad(sub.number::text, 4, '0'),
    'customer_name', (SELECT name FROM accounting.customers WHERE id = sub.customer_id),
    'status', sub.status, 'currency', sub.currency, 'interval_unit', sub.interval_unit, 'interval_count', sub.interval_count,
    'next_billing_date', sub.next_billing_date, 'cancel_at_period_end', sub.cancel_at_period_end,
    'ends_at_period_end', sub.current_period_start IS NOT NULL,
    'period_amount', billing.period_amount(sub.id),
    'lines', coalesce((SELECT json_agg(json_build_object('name', p.name, 'quantity', l.quantity, 'unit_price', l.unit_price) ORDER BY p.name)
      FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id WHERE l.subscription_id = sub.id), '[]'),
    'can_cancel', sub.status IN ('trial', 'active', 'past_due') AND NOT sub.cancel_at_period_end,
    'reasons', (SELECT json_agg(json_build_object('value', r, 'label', billing.reason_label(r)) ORDER BY o)
      FROM unnest(ARRAY['too_expensive', 'not_using', 'missing_features', 'temporary', 'switched', 'support', 'business_closed', 'other']) WITH ORDINALITY u(r, o)));
END $$;

-- Public: the save offer for this reason, or null
CREATE OR REPLACE FUNCTION billing.portal_cancel_offer(p_token text, p_reason text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions := billing.portal_sub(p_token);
BEGIN
  IF p_reason IS NULL OR p_reason NOT IN ('too_expensive', 'missing_features', 'switched', 'not_using', 'support', 'temporary', 'business_closed', 'other') THEN
    RAISE EXCEPTION 'Choose why you are leaving';
  END IF;
  RETURN billing.pick_save_offer(sub, p_reason);
END $$;

-- Internal: carry out an accepted offer. Returns a message for the customer.
CREATE OR REPLACE FUNCTION billing.accept_save_offer(p_sub uuid, p_offer uuid, p_reason text, p_actor text, p_note text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
  o billing.save_offers;
  v_pick json;
  v_bills int;
  v_coupon uuid;
  v_code text;
  v_down jsonb;
  v_resume date;
  v_msg text;
  v_detail jsonb;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub FOR UPDATE;
  v_pick := billing.pick_save_offer(sub, p_reason);
  IF v_pick IS NULL OR (v_pick->>'id')::uuid IS DISTINCT FROM p_offer THEN
    RAISE EXCEPTION 'That offer is no longer available. Please reload the page.';
  END IF;
  SELECT * INTO o FROM billing.save_offers WHERE id = p_offer FOR UPDATE;

  IF o.offer_type = 'discount' THEN
    v_bills := (v_pick->>'bills')::int;
    v_coupon := nullif(o.coupon_ids->>v_bills::text, '')::uuid;
    IF v_coupon IS NULL OR NOT EXISTS (SELECT 1 FROM billing.coupons WHERE id = v_coupon) THEN
      LOOP
        v_code := 'SAVE-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
        EXIT WHEN NOT EXISTS (SELECT 1 FROM billing.coupons WHERE tenant_id = sub.tenant_id AND code = v_code);
      END LOOP;
      -- Switched off so it can't be typed in by anyone else; save offers attach it directly
      INSERT INTO billing.coupons (tenant_id, code, name, discount_type, percent_off, duration, duration_periods, is_active, created_by)
        VALUES (sub.tenant_id, v_code, left('Save offer: ' || o.name, 120), 'percent', o.percent_off, 'repeating', v_bills, false, o.created_by)
        RETURNING id INTO v_coupon;
      UPDATE billing.save_offers SET coupon_ids = coupon_ids || jsonb_build_object(v_bills::text, v_coupon) WHERE id = o.id;
    END IF;
    INSERT INTO billing.subscription_coupons (tenant_id, subscription_id, coupon_id, remaining)
      VALUES (sub.tenant_id, sub.id, v_coupon, v_bills);
    PERFORM billing.log_event(sub.id, 'coupon_applied', jsonb_build_object('code', (SELECT code FROM billing.coupons WHERE id = v_coupon),
      'name', o.name, 'save_offer', true), p_actor);
    v_detail := jsonb_build_object('percent_off', o.percent_off, 'months', o.discount_months, 'bills', v_bills, 'coupon_id', v_coupon);
    v_msg := format('Done. You get %s%% off your next %s %s.', trim(to_char(o.percent_off, 'FM990.##')), v_bills, CASE WHEN v_bills = 1 THEN 'bill' ELSE 'bills' END);
  ELSIF o.offer_type = 'pause' THEN
    v_resume := (current_date + make_interval(months => o.pause_months))::date;
    UPDATE billing.subscriptions SET status = 'paused', paused_at = now() WHERE id = sub.id;
    PERFORM billing.log_event(sub.id, 'paused', jsonb_build_object('note', 'Save offer: paused until ' || to_char(v_resume, 'DD Mon YYYY'),
      'was', sub.status, 'resume_on', v_resume), p_actor);
    v_detail := jsonb_build_object('months', o.pause_months);
    v_msg := format('Done. Your subscription is paused and starts again on %s. You won''t be billed until then.', to_char(v_resume, 'FMDD Mon YYYY'));
  ELSE
    v_down := billing.downgrade_lines(sub, o.downgrade_plan_id);
    PERFORM billing.apply_change(sub.id, v_down->'lines', current_date, false, p_actor);
    v_detail := jsonb_build_object('plan_id', o.downgrade_plan_id, 'plan_name', v_down->>'plan_name',
      'old_amount', (v_pick->>'current_amount')::numeric, 'new_amount', (v_down->>'new_amount')::numeric);
    v_msg := format('Done. You are now on %s.', v_down->>'plan_name');
  END IF;

  INSERT INTO billing.save_offer_responses (tenant_id, offer_id, offer_name, offer_type, subscription_id, reason, outcome, mrr_before,
      detail, resume_on, actor, note)
    VALUES (sub.tenant_id, o.id, o.name, o.offer_type, sub.id, p_reason, 'accepted', sub.mrr, v_detail, v_resume, p_actor, left(p_note, 500));
  RETURN json_build_object('outcome', 'accepted', 'message', v_msg);
END $$;

-- Public: accept the offer, or decline it and cancel (the same way portal_cancel does)
CREATE OR REPLACE FUNCTION billing.portal_cancel_respond(p_token text, p_offer uuid, p_reason text, p_accept boolean, p_note text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions := billing.portal_sub(p_token); o billing.save_offers; v_note text := left(btrim(coalesce(p_note, '')), 500);
BEGIN
  IF p_reason IS NULL OR p_reason NOT IN ('too_expensive', 'missing_features', 'switched', 'not_using', 'support', 'temporary', 'business_closed', 'other') THEN
    RAISE EXCEPTION 'Choose why you are leaving';
  END IF;
  IF sub.status NOT IN ('trial', 'active', 'past_due') THEN RAISE EXCEPTION 'This subscription isn''t running'; END IF;
  IF coalesce(p_accept, false) THEN
    IF p_offer IS NULL THEN RAISE EXCEPTION 'Choose an offer'; END IF;
    RETURN billing.accept_save_offer(sub.id, p_offer, p_reason, 'customer', v_note);
  END IF;

  IF p_offer IS NOT NULL THEN
    SELECT * INTO o FROM billing.save_offers WHERE id = p_offer AND tenant_id = sub.tenant_id;
    IF FOUND THEN
      INSERT INTO billing.save_offer_responses (tenant_id, offer_id, offer_name, offer_type, subscription_id, reason, outcome, mrr_before, actor, note)
        VALUES (sub.tenant_id, o.id, o.name, o.offer_type, sub.id, p_reason, 'declined', sub.mrr, 'customer', nullif(v_note, ''));
    END IF;
  END IF;
  PERFORM billing.end_subscription(sub.id, CASE WHEN sub.current_period_start IS NULL THEN 'now' ELSE 'period_end' END,
    p_reason, nullif(v_note, ''), 'customer');
  SELECT * INTO sub FROM billing.subscriptions WHERE id = sub.id;
  RETURN json_build_object('outcome', 'cancelled', 'ends_on', CASE WHEN sub.cancel_at_period_end THEN sub.next_billing_date END,
    'message', CASE WHEN sub.cancel_at_period_end THEN format('Your subscription ends on %s. You won''t be billed again.', to_char(sub.next_billing_date, 'FMDD Mon YYYY'))
      ELSE 'Your subscription is cancelled.' END);
END $$;

-- Daily: start subscriptions again when a save offer pause ends
CREATE OR REPLACE FUNCTION billing.resume_offer_pauses()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; sub billing.subscriptions; v_next date; n int := 0;
BEGIN
  FOR r IN SELECT * FROM billing.save_offer_responses WHERE resume_on <= current_date AND resumed_at IS NULL AND outcome = 'accepted' AND offer_type = 'pause'
           ORDER BY resume_on LIMIT 500 LOOP
    SELECT * INTO sub FROM billing.subscriptions WHERE id = r.subscription_id FOR UPDATE;
    IF sub.status = 'paused' AND sub.paused_at <= r.created_at + interval '1 minute' THEN
      v_next := greatest(sub.next_billing_date, current_date);
      UPDATE billing.subscriptions SET
          status = CASE WHEN trial_end IS NOT NULL AND trial_end > current_date AND periods_billed = 0 THEN 'trial' ELSE 'active' END,
          paused_at = NULL, next_billing_date = v_next,
          billing_day = CASE WHEN v_next <> sub.next_billing_date THEN extract(day FROM v_next)::int ELSE billing_day END
        WHERE id = sub.id;
      PERFORM billing.log_event(sub.id, 'resumed', jsonb_build_object('next_billing_date', v_next,
        'paused_days', current_date - sub.paused_at::date, 'save_offer', true), 'billing');
      n := n + 1;
    END IF;
    UPDATE billing.save_offer_responses SET resumed_at = now() WHERE id = r.id;
  END LOOP;
  RETURN n;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'billing-save-offer-resume';
    PERFORM cron.schedule('billing-save-offer-resume', '15 2 * * *', 'SELECT billing.resume_offer_pauses()');
  END IF;
END $$;

-- Team: offers, stats and recent answers
CREATE OR REPLACE FUNCTION billing.save_offers_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN json_build_object(
    'offers', coalesce((SELECT json_agg(json_build_object('id', o.id, 'name', o.name, 'reasons', o.reasons, 'offer_type', o.offer_type,
        'percent_off', o.percent_off, 'discount_months', o.discount_months, 'pause_months', o.pause_months,
        'downgrade_plan_id', o.downgrade_plan_id, 'downgrade_plan_name', (SELECT name FROM billing.plans WHERE id = o.downgrade_plan_id),
        'headline', o.headline, 'message', o.message, 'is_active', o.is_active, 'position', o.position, 'created_at', o.created_at,
        'accepted', (SELECT count(*) FROM billing.save_offer_responses r WHERE r.offer_id = o.id AND r.outcome = 'accepted'),
        'declined', (SELECT count(*) FROM billing.save_offer_responses r WHERE r.offer_id = o.id AND r.outcome = 'declined'))
      ORDER BY o.is_active DESC, o.position, o.created_at) FROM billing.save_offers o WHERE o.tenant_id = p_tenant), '[]'::json),
    'stats', (SELECT json_build_object(
        'accepted', count(*) FILTER (WHERE outcome = 'accepted'),
        'declined', count(*) FILTER (WHERE outcome = 'declined'),
        'accepted_90', count(*) FILTER (WHERE outcome = 'accepted' AND created_at > now() - interval '90 days'),
        'declined_90', count(*) FILTER (WHERE outcome = 'declined' AND created_at > now() - interval '90 days'),
        'mrr_saved', coalesce(sum(mrr_before) FILTER (WHERE outcome = 'accepted'), 0),
        'still_active', count(*) FILTER (WHERE outcome = 'accepted' AND EXISTS (SELECT 1 FROM billing.subscriptions s
          WHERE s.id = r.subscription_id AND s.status IN ('trial', 'active', 'past_due', 'paused') AND NOT s.cancel_at_period_end)))
      FROM billing.save_offer_responses r WHERE r.tenant_id = p_tenant),
    'by_reason', coalesce((SELECT json_agg(json_build_object('reason', reason, 'label', billing.reason_label(reason),
        'accepted', a, 'declined', d) ORDER BY a + d DESC) FROM (
      SELECT reason, count(*) FILTER (WHERE outcome = 'accepted') a, count(*) FILTER (WHERE outcome = 'declined') d
      FROM billing.save_offer_responses WHERE tenant_id = p_tenant GROUP BY reason) q), '[]'::json),
    'by_type', coalesce((SELECT json_agg(json_build_object('offer_type', offer_type, 'accepted', a, 'declined', d)) FROM (
      SELECT offer_type, count(*) FILTER (WHERE outcome = 'accepted') a, count(*) FILTER (WHERE outcome = 'declined') d
      FROM billing.save_offer_responses WHERE tenant_id = p_tenant GROUP BY offer_type) q), '[]'::json),
    'cancels_without_offer_90', (SELECT count(*) FROM billing.events e WHERE e.tenant_id = p_tenant AND e.actor = 'customer'
      AND e.kind IN ('cancelled', 'cancel_scheduled') AND e.at > now() - interval '90 days'
      AND NOT EXISTS (SELECT 1 FROM billing.save_offer_responses r WHERE r.subscription_id = e.subscription_id AND r.outcome = 'declined'
        AND r.created_at BETWEEN e.at - interval '5 minutes' AND e.at + interval '5 minutes')),
    'recent', coalesce((SELECT json_agg(x ORDER BY (x->>'created_at') DESC) FROM (
      SELECT json_build_object('id', r.id, 'offer_name', r.offer_name, 'offer_type', r.offer_type, 'reason', r.reason,
        'reason_label', billing.reason_label(r.reason), 'outcome', r.outcome, 'detail', r.detail, 'note', r.note, 'actor', r.actor,
        'created_at', r.created_at, 'resume_on', r.resume_on, 'subscription_id', r.subscription_id,
        'subscription', 'SUB-' || lpad(s.number::text, 4, '0'), 'customer_name', c.name, 'status', s.status, 'currency', s.currency,
        'mrr_before', r.mrr_before)::jsonb AS x
      FROM billing.save_offer_responses r JOIN billing.subscriptions s ON s.id = r.subscription_id
      LEFT JOIN accounting.customers c ON c.id = s.customer_id
      WHERE r.tenant_id = p_tenant ORDER BY r.created_at DESC LIMIT 100) q), '[]'::json),
    'plans', coalesce((SELECT json_agg(json_build_object('id', p.id, 'name', p.name, 'interval_unit', p.interval_unit,
        'interval_count', p.interval_count) ORDER BY p.name) FROM billing.plans p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::json),
    'reasons', (SELECT json_agg(json_build_object('value', r, 'label', billing.reason_label(r)) ORDER BY o)
      FROM unnest(ARRAY['too_expensive', 'not_using', 'missing_features', 'temporary', 'switched', 'support', 'business_closed', 'other']) WITH ORDINALITY u(r, o)),
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')));
END $$;

CREATE OR REPLACE FUNCTION billing.require_offer_admin(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true,
    EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'Only owners and admins can set up save offers');
END $$;

CREATE OR REPLACE FUNCTION billing.save_save_offer(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_type text := p_data->>'offer_type';
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_reasons text[];
  v_pct numeric; v_months int; v_pause int; v_plan uuid;
  v_id uuid := p_id;
BEGIN
  PERFORM billing.require_offer_admin(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Fill in the offer'; END IF;
  IF v_name = '' OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Give the offer a name (up to 120 characters)'; END IF;
  IF v_type IS NULL OR v_type NOT IN ('discount', 'pause', 'downgrade') THEN RAISE EXCEPTION 'Choose a discount, a pause or a downgrade'; END IF;
  IF jsonb_typeof(coalesce(p_data->'reasons', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Choose the cancel reasons'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_reasons FROM jsonb_array_elements_text(coalesce(p_data->'reasons', '[]'::jsonb)) x;
  IF NOT v_reasons <@ ARRAY['too_expensive', 'missing_features', 'switched', 'not_using', 'support', 'temporary', 'business_closed', 'other'] THEN
    RAISE EXCEPTION 'One of the cancel reasons isn''t known';
  END IF;
  IF char_length(p_data->>'headline') > 160 THEN RAISE EXCEPTION 'Keep the headline under 160 characters'; END IF;
  IF char_length(p_data->>'message') > 600 THEN RAISE EXCEPTION 'Keep the message under 600 characters'; END IF;
  IF v_type = 'discount' THEN
    BEGIN v_pct := round((p_data->>'percent_off')::numeric, 2); v_months := (p_data->>'discount_months')::int;
    EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the percent off and the number of months'; END;
    IF v_pct IS NULL OR v_pct <= 0 OR v_pct > 100 THEN RAISE EXCEPTION 'The percent off must be between 1 and 100'; END IF;
    IF v_months IS NULL OR v_months NOT BETWEEN 1 AND 24 THEN RAISE EXCEPTION 'The discount can last 1 to 24 months'; END IF;
  ELSIF v_type = 'pause' THEN
    BEGIN v_pause := (p_data->>'pause_months')::int; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter how many months the pause lasts'; END;
    IF v_pause IS NULL OR v_pause NOT BETWEEN 1 AND 6 THEN RAISE EXCEPTION 'A pause can last 1 to 6 months'; END IF;
  ELSE
    IF coalesce(p_data->>'downgrade_plan_id', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose the plan to offer'; END IF;
    SELECT id INTO v_plan FROM billing.plans WHERE id = (p_data->>'downgrade_plan_id')::uuid AND tenant_id = p_tenant AND is_active;
    IF v_plan IS NULL THEN RAISE EXCEPTION 'Choose an active plan to offer'; END IF;
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO billing.save_offers (tenant_id, name, reasons, offer_type, percent_off, discount_months, pause_months, downgrade_plan_id,
        headline, message, is_active, position)
      VALUES (p_tenant, v_name, v_reasons, v_type, v_pct, v_months, v_pause, v_plan, nullif(btrim(p_data->>'headline'), ''),
        nullif(btrim(p_data->>'message'), ''), coalesce((p_data->>'is_active')::boolean, true), coalesce((p_data->>'position')::int, 0))
      RETURNING id INTO v_id;
  ELSE
    UPDATE billing.save_offers SET name = v_name, reasons = v_reasons, offer_type = v_type, percent_off = v_pct, discount_months = v_months,
        pause_months = v_pause, downgrade_plan_id = v_plan, headline = nullif(btrim(p_data->>'headline'), ''),
        message = nullif(btrim(p_data->>'message'), ''), is_active = coalesce((p_data->>'is_active')::boolean, is_active),
        position = coalesce((p_data->>'position')::int, position),
        coupon_ids = CASE WHEN percent_off IS DISTINCT FROM v_pct THEN '{}'::jsonb ELSE coupon_ids END, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION billing.set_save_offer_active(p_tenant uuid, p_id uuid, p_active boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_offer_admin(p_tenant);
  UPDATE billing.save_offers SET is_active = coalesce(p_active, false), updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found'; END IF;
END $$;

-- Delete an offer. Its answers stay in the stats (they keep the offer name).
CREATE OR REPLACE FUNCTION billing.delete_save_offer(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_offer_admin(p_tenant);
  DELETE FROM billing.save_offers WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found'; END IF;
END $$;

-- =====================================================================================================
-- C. SPEND REQUESTS
-- =====================================================================================================

CREATE TABLE IF NOT EXISTS spend.requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('card', 'budget', 'limit')),
  card_id UUID REFERENCES spend.cards(id) ON DELETE SET NULL,
  amount NUMERIC NOT NULL CHECK (amount > 0 AND amount < 100000000),
  period TEXT NOT NULL DEFAULT 'month' CHECK (period IN ('one_off', 'month', 'quarter', 'year')),
  purpose TEXT NOT NULL CHECK (char_length(btrim(purpose)) BETWEEN 1 AND 500),
  needed_by DATE,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'declined', 'withdrawn')),
  approved_amount NUMERIC CHECK (approved_amount > 0 AND approved_amount < 100000000),
  decision_note TEXT CHECK (char_length(decision_note) <= 500),
  result JSONB NOT NULL DEFAULT '{}'::jsonb,
  requested_by UUID DEFAULT auth.uid(),
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (kind <> 'limit' OR card_id IS NOT NULL OR status <> 'pending')
);
CREATE INDEX IF NOT EXISTS spend_requests_tenant ON spend.requests (tenant_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS spend_requests_employee ON spend.requests (employee_id);
CREATE INDEX IF NOT EXISTS spend_requests_card ON spend.requests (card_id);

ALTER TABLE spend.requests ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON spend.requests;
CREATE POLICY tenant_rows ON spend.requests FOR SELECT USING (
  tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid()))
  AND spend.sees(tenant_id, employee_id));
REVOKE ALL ON spend.requests FROM anon;
GRANT SELECT ON spend.requests TO authenticated;

-- Set limits on a card. Manual cards have one limit; Stripe cards also have per-purchase and monthly limits,
-- which spend.issuing_decide checks on every authorization.
CREATE OR REPLACE FUNCTION spend.set_card_limits(p_tenant uuid, p_card uuid, p_card_limit numeric, p_per_txn numeric, p_monthly numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c spend.cards;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  SELECT * INTO c FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Card not found'; END IF;
  IF coalesce(p_card_limit, 1) <= 0 OR coalesce(p_per_txn, 1) <= 0 OR coalesce(p_monthly, 1) <= 0 THEN RAISE EXCEPTION 'Limits must be above zero'; END IF;
  IF c.provider IS NULL AND (p_per_txn IS NOT NULL OR p_monthly IS NOT NULL) THEN
    RAISE EXCEPTION 'Per-purchase and monthly limits are for issued virtual cards. Set the card limit instead.';
  END IF;
  UPDATE spend.cards SET card_limit = p_card_limit, per_txn_limit = CASE WHEN c.provider IS NULL THEN per_txn_limit ELSE p_per_txn END,
      monthly_limit = CASE WHEN c.provider IS NULL THEN monthly_limit ELSE p_monthly END
    WHERE id = c.id RETURNING * INTO c;
  RETURN jsonb_build_object('card_limit', c.card_limit, 'per_txn_limit', c.per_txn_limit, 'monthly_limit', c.monthly_limit);
END $$;

CREATE OR REPLACE FUNCTION spend.request_json(r spend.requests)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', r.id, 'number', r.number, 'employee_id', r.employee_id, 'employee_name', spend.person_name(r.employee_id),
    'kind', r.kind, 'card_id', r.card_id,
    'card_name', (SELECT c.name || ' ••' || c.last4 FROM spend.cards c WHERE c.id = r.card_id),
    'card_limit', (SELECT coalesce(c.monthly_limit, c.card_limit) FROM spend.cards c WHERE c.id = r.card_id),
    'card_is_issued', (SELECT c.provider IS NOT NULL FROM spend.cards c WHERE c.id = r.card_id),
    'amount', r.amount, 'period', r.period, 'purpose', r.purpose, 'needed_by', r.needed_by, 'status', r.status,
    'approved_amount', r.approved_amount, 'decision_note', r.decision_note, 'result', r.result,
    'requested_by', r.requested_by, 'requested_by_name', discuss.display_name(r.tenant_id, r.requested_by),
    'decided_by_name', CASE WHEN r.decided_by IS NOT NULL THEN discuss.display_name(r.tenant_id, r.decided_by) END,
    'decided_at', r.decided_at, 'created_at', r.created_at,
    'mine', r.requested_by = auth.uid() OR EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = r.employee_id AND e.user_id = auth.uid()));
$$;

-- The page: requests I can see, the people I can ask for, their cards, and whether I decide
CREATE OR REPLACE FUNCTION spend.spend_requests(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_handler boolean := hr.handles_expenses(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), 'Not found');
  RETURN jsonb_build_object(
    'requests', coalesce((SELECT jsonb_agg(spend.request_json(r) ORDER BY (r.status = 'pending') DESC, r.created_at DESC)
      FROM spend.requests r WHERE r.tenant_id = p_tenant AND (spend.sees(p_tenant, r.employee_id) OR r.requested_by = auth.uid())), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', spend.person_name(e.id), 'me', e.user_id = auth.uid())
        ORDER BY e.user_id = auth.uid() DESC, e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND spend.acts_for(p_tenant, e.id)
        AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb),
    'cards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'employee_id', c.employee_id, 'name', c.name, 'last4', c.last4,
        'card_limit', c.card_limit, 'monthly_limit', c.monthly_limit, 'per_txn_limit', c.per_txn_limit, 'issued', c.provider IS NOT NULL,
        'is_active', c.is_active) ORDER BY c.name)
      FROM spend.cards c WHERE c.tenant_id = p_tenant AND (spend.acts_for(p_tenant, c.employee_id) OR v_handler)
        AND coalesce(c.provider_status, 'active') <> 'canceled'), '[]'::jsonb),
    'can_decide', v_handler,
    'currency', accounting.base_currency(p_tenant));
END $$;

CREATE OR REPLACE FUNCTION spend.save_spend_request(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_emp uuid; v_kind text := p_data->>'kind'; v_card uuid; v_amount numeric; v_period text := coalesce(p_data->>'period', 'month');
  v_purpose text := btrim(coalesce(p_data->>'purpose', '')); v_needed date; r spend.requests; v_number int; v_handler record;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Fill in the request'; END IF;
  IF coalesce(p_data->>'employee_id', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose who the request is for'; END IF;
  SELECT id INTO v_emp FROM hr.employees WHERE id = (p_data->>'employee_id')::uuid AND tenant_id = p_tenant;
  IF v_emp IS NULL OR NOT spend.acts_for(p_tenant, v_emp) THEN RAISE EXCEPTION 'You can only ask for yourself'; END IF;
  IF v_kind IS NULL OR v_kind NOT IN ('card', 'budget', 'limit') THEN RAISE EXCEPTION 'Choose a card, a budget or a higher limit'; END IF;
  BEGIN v_amount := round((p_data->>'amount')::numeric, 2); EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the amount'; END;
  IF v_amount IS NULL OR v_amount <= 0 OR v_amount >= 100000000 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF v_period NOT IN ('one_off', 'month', 'quarter', 'year') THEN RAISE EXCEPTION 'Choose how often the amount applies'; END IF;
  IF v_purpose = '' OR char_length(v_purpose) > 500 THEN RAISE EXCEPTION 'Say what it is for (up to 500 characters)'; END IF;
  IF coalesce(p_data->>'needed_by', '') <> '' THEN
    BEGIN v_needed := (p_data->>'needed_by')::date; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter a valid date'; END;
    IF v_needed < current_date THEN RAISE EXCEPTION 'Pick a date from today onwards'; END IF;
  END IF;
  IF v_kind = 'limit' THEN
    IF coalesce(p_data->>'card_id', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose the card'; END IF;
    SELECT id INTO v_card FROM spend.cards WHERE id = (p_data->>'card_id')::uuid AND tenant_id = p_tenant AND employee_id = v_emp
      AND coalesce(provider_status, 'active') <> 'canceled';
    IF v_card IS NULL THEN RAISE EXCEPTION 'Choose one of this person''s cards'; END IF;
    IF EXISTS (SELECT 1 FROM spend.cards WHERE id = v_card AND coalesce(monthly_limit, card_limit) >= v_amount) THEN
      RAISE EXCEPTION 'The card''s limit is already that high or higher';
    END IF;
    v_period := CASE WHEN EXISTS (SELECT 1 FROM spend.cards WHERE id = v_card AND provider IS NOT NULL) THEN 'month' ELSE 'one_off' END;
  END IF;

  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM spend.requests WHERE tenant_id = p_tenant AND requested_by = auth.uid() AND status = 'pending') >= 20 THEN
      RAISE EXCEPTION 'You have 20 requests waiting. Wait for some to be decided first.';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('spend.requests:' || p_tenant::text));
    SELECT coalesce(max(number), 0) + 1 INTO v_number FROM spend.requests WHERE tenant_id = p_tenant;
    INSERT INTO spend.requests (tenant_id, number, employee_id, kind, card_id, amount, period, purpose, needed_by)
      VALUES (p_tenant, v_number, v_emp, v_kind, v_card, v_amount, v_period, v_purpose, v_needed) RETURNING * INTO r;
    FOR v_handler IN SELECT user_id FROM public.tenant_members WHERE tenant_id = p_tenant AND role IN ('owner', 'admin', 'accountant') LOOP
      PERFORM spend.notify(p_tenant, v_handler.user_id, 'Spend request from ' || spend.person_name(v_emp),
        CASE v_kind WHEN 'card' THEN 'A new card' WHEN 'budget' THEN 'A budget' ELSE 'A higher card limit' END || ': ' || spend.money_text(p_tenant, v_amount),
        '/saas/spend/requests', 'spend_request:' || r.id);
    END LOOP;
  ELSE
    SELECT * INTO r FROM spend.requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
    IF r.status <> 'pending' THEN RAISE EXCEPTION 'Only a waiting request can be changed'; END IF;
    IF r.requested_by IS DISTINCT FROM auth.uid() AND NOT spend.acts_for(p_tenant, r.employee_id) THEN RAISE EXCEPTION 'Request not found'; END IF;
    UPDATE spend.requests SET employee_id = v_emp, kind = v_kind, card_id = v_card, amount = v_amount, period = v_period,
        purpose = v_purpose, needed_by = v_needed, updated_at = now()
      WHERE id = r.id RETURNING * INTO r;
  END IF;
  RETURN spend.request_json(r);
END $$;

CREATE OR REPLACE FUNCTION spend.withdraw_spend_request(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r spend.requests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM spend.requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR (r.requested_by IS DISTINCT FROM auth.uid() AND NOT spend.acts_for(p_tenant, r.employee_id)) THEN RAISE EXCEPTION 'Request not found'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'Only a waiting request can be withdrawn'; END IF;
  UPDATE spend.requests SET status = 'withdrawn', updated_at = now() WHERE id = r.id;
END $$;

-- Approve or decline. Approving a card adds it (spend.save_card) or links a card already issued to the person;
-- approving a limit raises it (spend.save_card or spend.set_card_limits); approving a budget records it.
CREATE OR REPLACE FUNCTION spend.decide_spend_request(p_tenant uuid, p_id uuid, p_decision text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r spend.requests; c spend.cards; v_amount numeric; v_note text := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_card uuid; v_result jsonb := '{}'::jsonb; v_user uuid; v_limits jsonb;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF p_decision NOT IN ('approve', 'decline') THEN RAISE EXCEPTION 'Choose approve or decline'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO r FROM spend.requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request was already %', r.status; END IF;
  IF r.requested_by = auth.uid() OR EXISTS (SELECT 1 FROM hr.employees WHERE id = r.employee_id AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Someone else has to decide your own request';
  END IF;

  IF p_decision = 'decline' THEN
    IF v_note IS NULL THEN RAISE EXCEPTION 'Say why it is declined'; END IF;
    UPDATE spend.requests SET status = 'declined', decision_note = v_note, decided_by = auth.uid(), decided_at = now(), updated_at = now()
      WHERE id = r.id RETURNING * INTO r;
  ELSE
    v_amount := r.amount;
    IF coalesce(p_data->>'amount', '') <> '' THEN
      BEGIN v_amount := round((p_data->>'amount')::numeric, 2); EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the amount you approve'; END;
      IF v_amount IS NULL OR v_amount <= 0 OR v_amount >= 100000000 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
    END IF;

    IF r.kind = 'card' THEN
      IF coalesce(p_data->>'card_id', '') ~* '^[0-9a-f-]{36}$' THEN
        SELECT * INTO c FROM spend.cards WHERE id = (p_data->>'card_id')::uuid AND tenant_id = p_tenant AND employee_id = r.employee_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'Choose one of this person''s cards'; END IF;
        v_card := c.id;
        IF c.provider IS NOT NULL THEN
          v_limits := spend.set_card_limits(p_tenant, c.id, c.card_limit, c.per_txn_limit, v_amount);
        ELSE
          PERFORM spend.save_card(p_tenant, c.id, c.employee_id, c.name, c.last4, c.network, v_amount, true);
        END IF;
      ELSE
        IF coalesce(btrim(p_data->>'name'), '') = '' OR coalesce(p_data->>'last4', '') !~ '^[0-9]{4}$' THEN
          RAISE EXCEPTION 'Add the card name and its last 4 digits, or pick a card already issued to this person';
        END IF;
        v_card := spend.save_card(p_tenant, NULL, r.employee_id, left(btrim(p_data->>'name'), 60), p_data->>'last4',
          CASE WHEN p_data->>'network' IN ('visa', 'mastercard', 'amex', 'other') THEN p_data->>'network' ELSE 'other' END, v_amount, true);
      END IF;
      v_result := jsonb_build_object('card_id', v_card, 'limit', v_amount);
    ELSIF r.kind = 'limit' THEN
      SELECT * INTO c FROM spend.cards WHERE id = r.card_id AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'The card on this request no longer exists. Decline it instead.'; END IF;
      v_card := c.id;
      IF c.provider IS NOT NULL THEN
        v_limits := spend.set_card_limits(p_tenant, c.id, c.card_limit, c.per_txn_limit, v_amount);
        v_result := jsonb_build_object('card_id', c.id, 'before', c.monthly_limit, 'after', v_amount, 'which', 'monthly_limit');
      ELSE
        PERFORM spend.save_card(p_tenant, c.id, c.employee_id, c.name, c.last4, c.network, v_amount, c.is_active);
        v_result := jsonb_build_object('card_id', c.id, 'before', c.card_limit, 'after', v_amount, 'which', 'card_limit');
      END IF;
    ELSE
      v_result := jsonb_build_object('budget', v_amount, 'period', r.period);
    END IF;
    UPDATE spend.requests SET status = 'approved', approved_amount = v_amount, card_id = coalesce(v_card, card_id), result = v_result,
        decision_note = v_note, decided_by = auth.uid(), decided_at = now(), updated_at = now()
      WHERE id = r.id RETURNING * INTO r;
  END IF;

  SELECT user_id INTO v_user FROM hr.employees WHERE id = r.employee_id;
  PERFORM spend.notify(p_tenant, coalesce(v_user, r.requested_by), 'Spend request ' || CASE WHEN r.status = 'approved' THEN 'approved' ELSE 'declined' END,
    CASE r.kind WHEN 'card' THEN 'Card' WHEN 'budget' THEN 'Budget' ELSE 'Higher limit' END
      || CASE WHEN r.status = 'approved' THEN ': ' || spend.money_text(p_tenant, r.approved_amount) ELSE coalesce(': ' || v_note, '') END,
    '/saas/spend/requests', 'spend_request_decided:' || r.id);
  RETURN spend.request_json(r);
END $$;

-- Delete: the person who asked can delete a request that was not approved; spend handlers can delete any.
-- An approved request is a record of a decision, so only handlers can delete it; the card itself stays.
CREATE OR REPLACE FUNCTION spend.delete_spend_request(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r spend.requests;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM spend.requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
  IF NOT hr.handles_expenses(p_tenant) THEN
    IF r.requested_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Request not found'; END IF;
    IF r.status = 'approved' THEN RAISE EXCEPTION 'An approved request can only be deleted by an owner, admin or accountant'; END IF;
  END IF;
  DELETE FROM spend.requests WHERE id = r.id AND tenant_id = p_tenant;
END $$;

-- Approvals inbox: add pending spend requests. A guarded text patch of the LIVE function (builder 888 edits it too),
-- so whatever else is in it stays. Skipped if spend requests are already there.
DO $patch$
DECLARE d text; o text;
BEGIN
  d := pg_get_functiondef('core.approvals_inbox'::regproc);
  IF position('spend_request' in d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, E'  RETURN json_build_object(\n    ''items'',', E'  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object(''key'', ''spend_request:'' || r.id, ''kind'', ''spend_request'',
      ''title'', spend.person_name(r.employee_id) || CASE r.kind WHEN ''card'' THEN '' asks for a company card'' WHEN ''budget'' THEN '' asks for a budget'' ELSE '' asks for a higher card limit'' END,
      ''detail'', ''Request '' || r.number::text || '' · '' || left(r.purpose, 120),
      ''link'', ''/saas/spend/requests'', ''since'', r.created_at, ''amount'', r.amount)), ''[]''::jsonb) INTO part
    FROM spend.requests r
    WHERE r.tenant_id = p_tenant AND r.status = ''pending'' AND r.requested_by IS DISTINCT FROM me
      AND NOT EXISTS (SELECT 1 FROM hr.employees se WHERE se.id = r.employee_id AND se.user_id = me)
      AND hr.handles_expenses(p_tenant);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || ''spend requests''::text;
  END;

  RETURN json_build_object(
    ''items'',');
  IF d = o THEN RAISE EXCEPTION 'approvals_inbox: return anchor not found'; END IF;
  EXECUTE d;
END $patch$;

-- =====================================================================================================
-- Grants
-- =====================================================================================================
REVOKE ALL ON FUNCTION commerce.store_credit_add(uuid, uuid, numeric, uuid, uuid, text, text), commerce.is_walk_in(uuid),
  billing.portal_sub(text), billing.downgrade_lines(billing.subscriptions, uuid), billing.pick_save_offer(billing.subscriptions, text),
  billing.accept_save_offer(uuid, uuid, text, text, text), billing.resume_offer_pauses(), billing.require_offer_admin(uuid),
  spend.request_json(spend.requests)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.customer_store_credit(uuid, uuid), commerce.list_store_credit(uuid, text),
  commerce.adjust_store_credit(uuid, uuid, numeric, text), commerce.apply_store_credit_to_order(uuid, uuid, numeric),
  billing.save_offers_overview(uuid), billing.save_save_offer(uuid, uuid, jsonb), billing.set_save_offer_active(uuid, uuid, boolean),
  billing.delete_save_offer(uuid, uuid), spend.set_card_limits(uuid, uuid, numeric, numeric, numeric), spend.spend_requests(uuid),
  spend.save_spend_request(uuid, uuid, jsonb), spend.withdraw_spend_request(uuid, uuid), spend.decide_spend_request(uuid, uuid, text, jsonb),
  spend.delete_spend_request(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.customer_store_credit(uuid, uuid), commerce.list_store_credit(uuid, text),
  commerce.adjust_store_credit(uuid, uuid, numeric, text), commerce.apply_store_credit_to_order(uuid, uuid, numeric),
  billing.save_offers_overview(uuid), billing.save_save_offer(uuid, uuid, jsonb), billing.set_save_offer_active(uuid, uuid, boolean),
  billing.delete_save_offer(uuid, uuid), spend.set_card_limits(uuid, uuid, numeric, numeric, numeric), spend.spend_requests(uuid),
  spend.save_spend_request(uuid, uuid, jsonb), spend.withdraw_spend_request(uuid, uuid), spend.decide_spend_request(uuid, uuid, text, jsonb),
  spend.delete_spend_request(uuid, uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shop_store_credit_balance(text, text, text) TO anon, authenticated;

-- anon has no USAGE on schema billing, so the public subscription page (/billing/[token]) calls these accounting wrappers
CREATE OR REPLACE FUNCTION accounting.sub_portal_cancel_info(p_token text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT billing.portal_cancel_info(p_token); $$;
CREATE OR REPLACE FUNCTION accounting.sub_portal_cancel_offer(p_token text, p_reason text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT billing.portal_cancel_offer(p_token, p_reason); $$;
CREATE OR REPLACE FUNCTION accounting.sub_portal_cancel_respond(p_token text, p_offer uuid, p_reason text, p_accept boolean, p_note text)
RETURNS json LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$ SELECT billing.portal_cancel_respond(p_token, p_offer, p_reason, p_accept, p_note); $$;
REVOKE ALL ON FUNCTION accounting.sub_portal_cancel_info(text), accounting.sub_portal_cancel_offer(text, text),
  accounting.sub_portal_cancel_respond(text, uuid, text, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.sub_portal_cancel_info(text), accounting.sub_portal_cancel_offer(text, text),
  accounting.sub_portal_cancel_respond(text, uuid, text, boolean, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION billing.portal_cancel_info(text), billing.portal_cancel_offer(text, text),
  billing.portal_cancel_respond(text, uuid, text, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.portal_cancel_info(text), billing.portal_cancel_offer(text, text),
  billing.portal_cancel_respond(text, uuid, text, boolean, text) TO authenticated, service_role;

-- After applying: SELECT access.apply_view_policies(); SELECT access.apply_own_policies();
