-- 184: Trade and logistics industry features
--   Import/export: letters of credit (with margin posting) and HS customs codes (duty spread as a landed cost)
--   Warehousing: client-owned stock kept off the balance sheet, and monthly storage billing by pallet/bin-days
--   Courier/transport: vehicle register and maintenance, proof of delivery with photo, signature, time and place
--   Commodity trading: moisture and grade adjustment tables, warehouse receipts with pledge status
-- Additive only: new tables, one new column on inventory.items, new functions.

-- =====================================================================================
-- Shared helper: a member who isn't a viewer
-- =====================================================================================
CREATE OR REPLACE FUNCTION inventory.tl_require_editor(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role can only view this company'; END IF;
  RETURN r;
END $$;

-- =====================================================================================
-- 1. HS customs codes
-- =====================================================================================
CREATE TABLE IF NOT EXISTS inventory.hs_codes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[0-9]{4,12}$'),
  description TEXT NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 300),
  duty_rate NUMERIC(7,3) NOT NULL DEFAULT 0 CHECK (duty_rate >= 0 AND duty_rate <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
ALTER TABLE inventory.items ADD COLUMN IF NOT EXISTS hs_code_id UUID REFERENCES inventory.hs_codes(id) ON DELETE SET NULL;

CREATE OR REPLACE FUNCTION inventory.hs_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'codes', coalesce((SELECT json_agg(json_build_object('id', h.id, 'code', h.code, 'description', h.description, 'duty_rate', h.duty_rate,
        'items', (SELECT count(*) FROM inventory.items i WHERE i.hs_code_id = h.id)) ORDER BY h.code)
      FROM inventory.hs_codes h WHERE h.tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'hs_code_id', i.hs_code_id) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'),
    'receipts', coalesce((SELECT json_agg(json_build_object('id', r.id, 'number', r.number, 'received_on', r.received_on,
        'po_number', po.po_number) ORDER BY r.received_on DESC, r.number DESC)
      FROM (SELECT * FROM procure.receipts WHERE tenant_id = p_tenant ORDER BY received_on DESC, number DESC LIMIT 60) r
      LEFT JOIN accounting.purchase_orders po ON po.id = r.po_id), '[]'),
    'can_post', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner','admin'))
  );
END $$;

CREATE OR REPLACE FUNCTION inventory.save_hs_code(p_tenant UUID, p_id UUID, p_code TEXT, p_description TEXT, p_duty_rate NUMERIC)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_code TEXT := regexp_replace(coalesce(p_code, ''), '[^0-9]', '', 'g'); saved UUID;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF length(v_code) < 4 OR length(v_code) > 12 THEN RAISE EXCEPTION 'An HS code is 4 to 12 digits, like 8471.30'; END IF;
  IF btrim(coalesce(p_description, '')) = '' THEN RAISE EXCEPTION 'Say what the code covers'; END IF;
  IF p_duty_rate IS NULL OR p_duty_rate < 0 OR p_duty_rate > 500 THEN RAISE EXCEPTION 'Enter a duty rate between 0 and 500 percent'; END IF;
  IF EXISTS (SELECT 1 FROM inventory.hs_codes WHERE tenant_id = p_tenant AND code = v_code AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'You already have HS code %', v_code;
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO inventory.hs_codes (tenant_id, code, description, duty_rate) VALUES (p_tenant, v_code, left(btrim(p_description), 300), p_duty_rate)
      RETURNING id INTO saved;
  ELSE
    UPDATE inventory.hs_codes SET code = v_code, description = left(btrim(p_description), 300), duty_rate = p_duty_rate
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'HS code not found'; END IF;
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION inventory.set_item_hs_code(p_tenant UUID, p_item UUID, p_hs UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF p_hs IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.hs_codes WHERE id = p_hs AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'HS code not found';
  END IF;
  UPDATE inventory.items SET hs_code_id = p_hs, updated_at = now() WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
END $$;

-- Expected duty on a receipt: each line's value times its item's duty rate
CREATE OR REPLACE FUNCTION inventory.receipt_duty(p_tenant UUID, p_receipt UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r procure.receipts; po accounting.purchase_orders; v_lines JSON;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  SELECT * INTO r FROM procure.receipts WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = r.po_id;
  SELECT coalesce(json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'quantity', x.qty, 'value', x.value,
      'hs_code', h.code, 'duty_rate', h.duty_rate, 'duty', round(x.value * coalesce(h.duty_rate, 0) / 100, 2)) ORDER BY i.name), '[]')
    INTO v_lines
    FROM (SELECT rl.item_id, sum(rl.quantity - coalesce(rl.rejected, 0)) qty,
            round(sum((rl.quantity - coalesce(rl.rejected, 0)) * coalesce(
              (SELECT (l->>'unit_price')::numeric FROM jsonb_array_elements(po.line_items) WITH ORDINALITY x(l, n) WHERE n = rl.po_line), 0)
              * coalesce(po.exchange_rate, 1)), 2) value
          FROM procure.receipt_lines rl WHERE rl.receipt_id = r.id AND rl.item_id IS NOT NULL
          GROUP BY 1 HAVING sum(rl.quantity - coalesce(rl.rejected, 0)) > 0) x
    JOIN inventory.items i ON i.id = x.item_id
    LEFT JOIN inventory.hs_codes h ON h.id = i.hs_code_id;
  RETURN json_build_object('receipt', json_build_object('id', r.id, 'number', r.number, 'po_number', po.po_number), 'lines', v_lines,
    'total_duty', (SELECT coalesce(sum((l->>'duty')::numeric), 0) FROM json_array_elements(v_lines) l),
    'missing', (SELECT count(*) FROM json_array_elements(v_lines) l WHERE l->>'hs_code' IS NULL));
END $$;

-- Spread a customs duty bill over a receipt in proportion to each line's expected duty (value x HS rate).
-- Same books effect as a landed cost: stock on the shelf gets dearer, sold units go to cost of sales.
CREATE OR REPLACE FUNCTION inventory.allocate_duty(p_tenant UUID, p_receipt UUID, p_charges JSONB, p_date DATE DEFAULT current_date)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r procure.receipts; po accounting.purchase_orders; total NUMERIC; basis_total NUMERIC; lc_id UUID; next_no INT;
  line RECORD; given NUMERIC := 0; share NUMERIC; onhand NUMERIC; stock_part NUMERIC; sold_part NUMERIC;
  sum_stock NUMERIC := 0; sum_sold NUMERIC := 0; stock inventory.items; n_lines INT; i INT := 0;
  entry JSONB := '[]'::jsonb; je_id UUID; ch RECORD;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM procure.receipts WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = r.po_id;
  IF jsonb_typeof(p_charges) IS DISTINCT FROM 'array' OR jsonb_array_length(p_charges) = 0 THEN RAISE EXCEPTION 'Pick the duty bill line'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 17501));

  CREATE TEMP TABLE IF NOT EXISTS tl_charges (bill_id UUID, line_no INT, account_id UUID, description TEXT, amount NUMERIC) ON COMMIT DROP;
  TRUNCATE pg_temp.tl_charges;
  INSERT INTO pg_temp.tl_charges
    SELECT b.id, n::int, (l->>'account_id')::uuid, l->>'description', round((l->>'amount')::numeric * coalesce(b.exchange_rate, 1), 2)
    FROM jsonb_array_elements(p_charges) c
    JOIN accounting.bills b ON b.id::text = c->>'bill_id' AND b.tenant_id = p_tenant AND b.status IN ('open','partial','paid')
    CROSS JOIN LATERAL jsonb_array_elements(b.line_items) WITH ORDINALITY x(l, n)
    WHERE n::text = c->>'line_no' AND coalesce(l->>'item_id', '') = '' AND coalesce(l->>'account_id', '') <> '';
  IF (SELECT count(*) FROM pg_temp.tl_charges) <> jsonb_array_length(p_charges) THEN RAISE EXCEPTION 'Some of those charges were not found on a posted bill'; END IF;
  IF EXISTS (SELECT 1 FROM pg_temp.tl_charges c JOIN inventory.landed_cost_charges lc ON lc.bill_id = c.bill_id AND lc.line_no = c.line_no) THEN
    RAISE EXCEPTION 'One of those charges has already been spread';
  END IF;
  SELECT sum(amount) INTO total FROM pg_temp.tl_charges;
  IF coalesce(total, 0) <= 0 THEN RAISE EXCEPTION 'The charges add up to nothing'; END IF;

  CREATE TEMP TABLE IF NOT EXISTS tl_lines (item_id UUID, qty NUMERIC, basis NUMERIC) ON COMMIT DROP;
  TRUNCATE pg_temp.tl_lines;
  INSERT INTO pg_temp.tl_lines
    SELECT (l->>'item_id')::uuid, (l->>'quantity')::numeric, (l->>'duty')::numeric
    FROM json_array_elements((inventory.receipt_duty(p_tenant, p_receipt))->'lines') l;
  SELECT sum(basis) INTO basis_total FROM pg_temp.tl_lines;
  IF coalesce(basis_total, 0) <= 0 THEN RAISE EXCEPTION 'None of the items on this receipt have an HS code with a duty rate yet'; END IF;

  SELECT coalesce(max(number), 0) + 1 INTO next_no FROM inventory.landed_costs WHERE tenant_id = p_tenant;
  INSERT INTO inventory.landed_costs (tenant_id, number, receipt_id, method, total, to_stock, to_cost_of_sales, entry_date, note, created_by)
    VALUES (p_tenant, next_no, r.id, 'value', total, 0, 0, coalesce(p_date, current_date), 'Customs duty spread by HS code duty rates', auth.uid())
    RETURNING id INTO lc_id;
  INSERT INTO inventory.landed_cost_charges (tenant_id, landed_cost_id, bill_id, line_no, account_id, description, amount)
    SELECT p_tenant, lc_id, bill_id, line_no, account_id, description, amount FROM pg_temp.tl_charges;

  SELECT count(*) INTO n_lines FROM pg_temp.tl_lines WHERE basis > 0;
  FOR line IN SELECT * FROM pg_temp.tl_lines WHERE basis > 0 ORDER BY item_id LOOP
    i := i + 1;
    share := CASE WHEN i = n_lines THEN total - given ELSE round(total * line.basis / basis_total, 2) END;
    given := given + share;
    SELECT * INTO stock FROM inventory.items WHERE id = line.item_id FOR UPDATE;
    onhand := least(greatest(stock.quantity, 0), line.qty);
    stock_part := CASE WHEN onhand = line.qty THEN share ELSE round(share * onhand / line.qty, 2) END;
    sold_part := share - stock_part;
    IF stock_part <> 0 THEN
      UPDATE inventory.items SET stock_value = stock_value + stock_part,
        avg_cost = CASE WHEN quantity > 0 THEN round((stock_value + stock_part) / quantity, 4) ELSE avg_cost END, updated_at = now()
        WHERE id = stock.id;
      INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
        VALUES (p_tenant, stock.id, 0, stock_part, 'Customs duty ' || next_no || ' (receipt ' || r.number || ')');
    END IF;
    INSERT INTO inventory.landed_cost_lines (tenant_id, landed_cost_id, item_id, quantity, basis, share, to_stock, to_cost_of_sales, cost_before, cost_after)
      VALUES (p_tenant, lc_id, stock.id, line.qty, line.basis, share, stock_part, sold_part, stock.avg_cost, (SELECT avg_cost FROM inventory.items WHERE id = stock.id));
    sum_stock := sum_stock + stock_part; sum_sold := sum_sold + sold_part;
  END LOOP;

  IF sum_stock > 0 THEN entry := entry || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1400'), 'debit', sum_stock); END IF;
  IF sum_sold > 0 THEN entry := entry || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '5000'), 'debit', sum_sold); END IF;
  FOR ch IN SELECT account_id, sum(amount) amount FROM pg_temp.tl_charges GROUP BY 1 LOOP
    entry := entry || jsonb_build_object('account_id', ch.account_id, 'credit', ch.amount);
  END LOOP;
  je_id := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'Customs duty ' || next_no || ' spread over receipt ' || r.number,
    'stock_adjustment', lc_id, NULL, entry);
  UPDATE inventory.landed_costs SET to_stock = sum_stock, to_cost_of_sales = sum_sold, entry_id = je_id WHERE id = lc_id;
  RETURN json_build_object('id', lc_id, 'number', next_no, 'total', total, 'to_stock', sum_stock, 'to_cost_of_sales', sum_sold);
END $$;

-- =====================================================================================
-- 2. Letters of credit
-- =====================================================================================
CREATE TABLE IF NOT EXISTS inventory.letters_of_credit (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  direction TEXT NOT NULL DEFAULT 'import' CHECK (direction IN ('import','export')),
  bank TEXT NOT NULL CHECK (length(btrim(bank)) BETWEEN 1 AND 200),
  bank_ref TEXT CHECK (length(bank_ref) <= 80),
  counterparty TEXT CHECK (length(counterparty) <= 200),
  amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
  currency TEXT NOT NULL,
  issue_date DATE NOT NULL DEFAULT current_date,
  expiry_date DATE NOT NULL,
  latest_shipment DATE,
  purchase_order_id UUID REFERENCES accounting.purchase_orders(id) ON DELETE SET NULL,
  sales_order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','presented','settled','expired','cancelled')),
  documents JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(documents) = 'array'),
  margin_pct NUMERIC(6,2) NOT NULL DEFAULT 0 CHECK (margin_pct >= 0 AND margin_pct <= 100),
  margin_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
  margin_entry_id UUID,
  margin_release_entry_id UUID,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (expiry_date >= issue_date)
);
CREATE INDEX IF NOT EXISTS loc_tenant_expiry ON inventory.letters_of_credit (tenant_id, expiry_date);

CREATE OR REPLACE FUNCTION inventory.lc_json(l inventory.letters_of_credit)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object('id', l.id, 'number', l.number, 'direction', l.direction, 'bank', l.bank, 'bank_ref', l.bank_ref,
    'counterparty', l.counterparty, 'amount', l.amount, 'currency', l.currency, 'issue_date', l.issue_date, 'expiry_date', l.expiry_date,
    'latest_shipment', l.latest_shipment, 'purchase_order_id', l.purchase_order_id, 'sales_order_id', l.sales_order_id,
    'po_number', (SELECT po_number FROM accounting.purchase_orders WHERE id = l.purchase_order_id),
    'order_number', (SELECT number FROM commerce.orders WHERE id = l.sales_order_id),
    'status', l.status, 'documents', l.documents, 'margin_pct', l.margin_pct, 'margin_amount', l.margin_amount,
    'margin_posted', l.margin_entry_id IS NOT NULL, 'margin_released', l.margin_release_entry_id IS NOT NULL,
    'days_left', l.expiry_date - current_date, 'notes', l.notes,
    'docs_done', (SELECT count(*) FROM jsonb_array_elements(l.documents) d WHERE (d->>'done')::boolean),
    'docs_total', jsonb_array_length(l.documents));
$$;

CREATE OR REPLACE FUNCTION inventory.lc_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  -- Letters past expiry that weren't settled show as expired
  RETURN json_build_object(
    'letters', coalesce((SELECT json_agg(inventory.lc_json(l) ORDER BY l.status = 'open' DESC, l.expiry_date) FROM inventory.letters_of_credit l WHERE l.tenant_id = p_tenant), '[]'),
    'purchase_orders', coalesce((SELECT json_agg(json_build_object('id', id, 'label', po_number || coalesce(' · ' || (SELECT name FROM accounting.vendors v WHERE v.id = vendor_id), ''))) FROM
      (SELECT * FROM accounting.purchase_orders WHERE tenant_id = p_tenant ORDER BY order_date DESC NULLS LAST LIMIT 200) p), '[]'),
    'sales_orders', coalesce((SELECT json_agg(json_build_object('id', id, 'label', '#' || number || coalesce(' · ' || customer_name, ''))) FROM
      (SELECT * FROM commerce.orders WHERE tenant_id = p_tenant AND status <> 'cancelled' ORDER BY created_at DESC LIMIT 200) o), '[]'),
    'cash_accounts', coalesce((SELECT json_agg(json_build_object('id', id, 'name', code || ' ' || name) ORDER BY code) FROM accounting.accounts
      WHERE tenant_id = p_tenant AND is_cash AND coalesce(is_active, true)), '[]'),
    'base_currency', accounting.base_currency(p_tenant),
    'can_post', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner','admin'))
  );
END $$;

CREATE OR REPLACE FUNCTION inventory.save_lc(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l inventory.letters_of_credit; v_po UUID := nullif(p_data->>'purchase_order_id', '')::uuid; v_so UUID := nullif(p_data->>'sales_order_id', '')::uuid;
  v_docs JSONB := coalesce(p_data->'documents', '[]'::jsonb);
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF btrim(coalesce(p_data->>'bank', '')) = '' THEN RAISE EXCEPTION 'Enter the bank'; END IF;
  IF coalesce((p_data->>'amount')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount of the letter of credit'; END IF;
  IF nullif(p_data->>'expiry_date', '') IS NULL THEN RAISE EXCEPTION 'Enter the expiry date'; END IF;
  IF v_po IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.purchase_orders WHERE id = v_po AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF v_so IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.orders WHERE id = v_so AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Sales order not found'; END IF;
  IF jsonb_typeof(v_docs) <> 'array' OR jsonb_array_length(v_docs) > 40 THEN RAISE EXCEPTION 'Keep the documents list under 40'; END IF;
  v_docs := coalesce((SELECT jsonb_agg(jsonb_build_object('name', left(btrim(d->>'name'), 120), 'done', coalesce((d->>'done')::boolean, false)))
    FROM jsonb_array_elements(v_docs) d WHERE btrim(coalesce(d->>'name', '')) <> ''), '[]'::jsonb);
  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 18401));
    INSERT INTO inventory.letters_of_credit (tenant_id, number, direction, bank, bank_ref, counterparty, amount, currency, issue_date, expiry_date,
        latest_shipment, purchase_order_id, sales_order_id, documents, margin_pct, notes, created_by)
      VALUES (p_tenant, (SELECT coalesce(max(number), 0) + 1 FROM inventory.letters_of_credit WHERE tenant_id = p_tenant),
        coalesce(nullif(p_data->>'direction', ''), 'import'), btrim(p_data->>'bank'), nullif(btrim(p_data->>'bank_ref'), ''),
        nullif(btrim(p_data->>'counterparty'), ''), (p_data->>'amount')::numeric,
        upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant))),
        coalesce(nullif(p_data->>'issue_date', '')::date, current_date), (p_data->>'expiry_date')::date, nullif(p_data->>'latest_shipment', '')::date,
        v_po, v_so, v_docs, coalesce(nullif(p_data->>'margin_pct', '')::numeric, 0), nullif(btrim(p_data->>'notes'), ''), auth.uid())
      RETURNING * INTO l;
  ELSE
    SELECT * INTO l FROM inventory.letters_of_credit WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Letter of credit not found'; END IF;
    -- Once margin is posted, the money side is fixed
    IF l.margin_entry_id IS NOT NULL AND ((p_data->>'amount')::numeric <> l.amount OR coalesce(nullif(p_data->>'margin_pct', '')::numeric, 0) <> l.margin_pct
        OR upper(coalesce(nullif(btrim(p_data->>'currency'), ''), l.currency)) <> l.currency) THEN
      RAISE EXCEPTION 'The margin is already posted, so the amount, currency and margin can''t change';
    END IF;
    UPDATE inventory.letters_of_credit SET direction = coalesce(nullif(p_data->>'direction', ''), direction), bank = btrim(p_data->>'bank'),
      bank_ref = nullif(btrim(p_data->>'bank_ref'), ''), counterparty = nullif(btrim(p_data->>'counterparty'), ''), amount = (p_data->>'amount')::numeric,
      currency = upper(coalesce(nullif(btrim(p_data->>'currency'), ''), currency)), issue_date = coalesce(nullif(p_data->>'issue_date', '')::date, issue_date),
      expiry_date = (p_data->>'expiry_date')::date, latest_shipment = nullif(p_data->>'latest_shipment', '')::date,
      purchase_order_id = v_po, sales_order_id = v_so, documents = v_docs, margin_pct = coalesce(nullif(p_data->>'margin_pct', '')::numeric, 0),
      notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = l.id RETURNING * INTO l;
  END IF;
  RETURN inventory.lc_json(l);
END $$;

CREATE OR REPLACE FUNCTION inventory.lc_set_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l inventory.letters_of_credit;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF p_status NOT IN ('open','presented','settled','expired','cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO l FROM inventory.letters_of_credit WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Letter of credit not found'; END IF;
  IF p_status = 'presented' AND EXISTS (SELECT 1 FROM jsonb_array_elements(l.documents) d WHERE NOT coalesce((d->>'done')::boolean, false)) THEN
    RAISE EXCEPTION 'Tick off every document on the checklist before presenting to the bank';
  END IF;
  UPDATE inventory.letters_of_credit SET status = p_status WHERE id = l.id RETURNING * INTO l;
  RETURN inventory.lc_json(l);
END $$;

CREATE OR REPLACE FUNCTION inventory.lc_toggle_document(p_tenant UUID, p_id UUID, p_index INT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l inventory.letters_of_credit;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  SELECT * INTO l FROM inventory.letters_of_credit WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Letter of credit not found'; END IF;
  IF p_index IS NULL OR p_index < 0 OR p_index >= jsonb_array_length(l.documents) THEN RAISE EXCEPTION 'Document not found'; END IF;
  UPDATE inventory.letters_of_credit SET documents = jsonb_set(documents, ARRAY[p_index::text, 'done'],
      to_jsonb(NOT coalesce((documents->p_index->>'done')::boolean, false)))
    WHERE id = l.id RETURNING * INTO l;
  RETURN inventory.lc_json(l);
END $$;

-- The deposit account for LC margins (added to the chart the first time it's needed)
CREATE OR REPLACE FUNCTION inventory.lc_margin_account(p_tenant UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v UUID := accounting.account_by_code(p_tenant, '1460');
BEGIN
  IF v IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active)
      VALUES (p_tenant, '1460', 'LC Margin Deposits', 'asset', false, true) RETURNING id INTO v;
  END IF;
  RETURN v;
END $$;

-- Post (or release) the cash margin the bank holds against the LC. Owners and admins only.
CREATE OR REPLACE FUNCTION inventory.lc_post_margin(p_tenant UUID, p_id UUID, p_cash_account UUID, p_date DATE, p_release BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l inventory.letters_of_credit; v_amount NUMERIC; v_rate NUMERIC; v_base NUMERIC; v_dep UUID; je UUID; home TEXT := accounting.base_currency(p_tenant);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM inventory.letters_of_credit WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Letter of credit not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash) THEN
    RAISE EXCEPTION 'Choose the bank account the margin comes from';
  END IF;
  v_dep := inventory.lc_margin_account(p_tenant);
  IF NOT coalesce(p_release, false) THEN
    IF l.margin_entry_id IS NOT NULL THEN RAISE EXCEPTION 'The margin is already posted'; END IF;
    IF l.margin_pct <= 0 THEN RAISE EXCEPTION 'Set a margin percentage on the letter of credit first'; END IF;
    v_amount := round(l.amount * l.margin_pct / 100, 2);
    IF l.currency = home THEN v_rate := 1; ELSE
      SELECT rate INTO v_rate FROM accounting.exchange_rates WHERE tenant_id = p_tenant AND currency = l.currency AND rate_date <= coalesce(p_date, current_date)
        ORDER BY rate_date DESC LIMIT 1;
      IF coalesce(v_rate, 0) <= 0 THEN RAISE EXCEPTION 'Add an exchange rate for % under Accounting, Currencies first', l.currency; END IF;
    END IF;
    v_base := round(v_amount * v_rate, 2);
    je := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'LC ' || l.number || ' margin with ' || l.bank, 'manual', l.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_dep, 'debit', v_base), jsonb_build_object('account_id', p_cash_account, 'credit', v_base)));
    UPDATE inventory.letters_of_credit SET margin_amount = v_base, margin_entry_id = je WHERE id = l.id RETURNING * INTO l;
  ELSE
    IF l.margin_entry_id IS NULL THEN RAISE EXCEPTION 'No margin has been posted yet'; END IF;
    IF l.margin_release_entry_id IS NOT NULL THEN RAISE EXCEPTION 'The margin is already released'; END IF;
    je := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'LC ' || l.number || ' margin released by ' || l.bank, 'manual', l.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', p_cash_account, 'debit', l.margin_amount), jsonb_build_object('account_id', v_dep, 'credit', l.margin_amount)));
    UPDATE inventory.letters_of_credit SET margin_release_entry_id = je WHERE id = l.id RETURNING * INTO l;
  END IF;
  RETURN inventory.lc_json(l);
END $$;

-- =====================================================================================
-- 3. Client-owned stock (never touches inventory.items, so never in your stock value)
-- =====================================================================================
CREATE TABLE IF NOT EXISTS inventory.client_stock_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE RESTRICT,
  moved_on DATE NOT NULL DEFAULT current_date,
  sku TEXT NOT NULL CHECK (length(btrim(sku)) BETWEEN 1 AND 80),
  description TEXT CHECK (length(description) <= 200),
  quantity NUMERIC(14,3) NOT NULL CHECK (quantity <> 0),
  pallets NUMERIC(10,2) NOT NULL DEFAULT 0,
  bins NUMERIC(10,2) NOT NULL DEFAULT 0,
  location_id UUID REFERENCES inventory.locations(id) ON DELETE SET NULL,
  reference TEXT CHECK (length(reference) <= 120),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS csm_tenant_customer ON inventory.client_stock_moves (tenant_id, customer_id, moved_on);

CREATE TABLE IF NOT EXISTS inventory.storage_rates (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  per_pallet_day NUMERIC(12,4) NOT NULL DEFAULT 0 CHECK (per_pallet_day >= 0),
  per_bin_day NUMERIC(12,4) NOT NULL DEFAULT 0 CHECK (per_bin_day >= 0),
  PRIMARY KEY (tenant_id, customer_id)
);

CREATE TABLE IF NOT EXISTS inventory.storage_bills (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE RESTRICT,
  month DATE NOT NULL,
  pallet_days NUMERIC(14,2) NOT NULL,
  bin_days NUMERIC(14,2) NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, customer_id, month)
);

-- Pallet-days and bin-days a client used in a month: each day's closing space, added up
CREATE OR REPLACE FUNCTION inventory.storage_usage(p_tenant UUID, p_customer UUID, p_month DATE)
RETURNS TABLE (pallet_days NUMERIC, bin_days NUMERIC) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(greatest(b.p, 0)), 0), coalesce(sum(greatest(b.b, 0)), 0)
  FROM generate_series(date_trunc('month', p_month)::date, (date_trunc('month', p_month) + interval '1 month - 1 day')::date, interval '1 day') d(day)
  CROSS JOIN LATERAL (SELECT coalesce(sum(m.pallets), 0) p, coalesce(sum(m.bins), 0) b FROM inventory.client_stock_moves m
    WHERE m.tenant_id = p_tenant AND m.customer_id = p_customer AND m.moved_on <= d.day::date) b
  WHERE d.day::date <= current_date;
$$;

CREATE OR REPLACE FUNCTION inventory.client_stock_overview(p_tenant UUID, p_month DATE DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_month DATE := date_trunc('month', coalesce(p_month, current_date - 1))::date;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'month', v_month,
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND coalesce(is_active, true)), '[]'),
    'locations', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.locations WHERE tenant_id = p_tenant AND coalesce(active, true)), '[]'),
    'balances', coalesce((SELECT json_agg(x ORDER BY x.customer, x.sku) FROM (
        SELECT c.id customer_id, c.name customer, m.sku, max(m.description) description, sum(m.quantity) quantity, sum(m.pallets) pallets, sum(m.bins) bins
        FROM inventory.client_stock_moves m JOIN accounting.customers c ON c.id = m.customer_id
        WHERE m.tenant_id = p_tenant GROUP BY c.id, c.name, m.sku HAVING sum(m.quantity) <> 0 OR sum(m.pallets) <> 0 OR sum(m.bins) <> 0) x), '[]'),
    'moves', coalesce((SELECT json_agg(json_build_object('id', m.id, 'customer', c.name, 'moved_on', m.moved_on, 'sku', m.sku, 'description', m.description,
        'quantity', m.quantity, 'pallets', m.pallets, 'bins', m.bins, 'reference', m.reference, 'location', lo.name) ORDER BY m.moved_on DESC, m.created_at DESC)
      FROM (SELECT * FROM inventory.client_stock_moves WHERE tenant_id = p_tenant ORDER BY moved_on DESC, created_at DESC LIMIT 50) m
      JOIN accounting.customers c ON c.id = m.customer_id LEFT JOIN inventory.locations lo ON lo.id = m.location_id), '[]'),
    'billing', coalesce((SELECT json_agg(json_build_object('customer_id', c.id, 'customer', c.name, 'per_pallet_day', r.per_pallet_day, 'per_bin_day', r.per_bin_day,
        'pallet_days', u.pallet_days, 'bin_days', u.bin_days,
        'amount', round(u.pallet_days * coalesce(r.per_pallet_day, 0) + u.bin_days * coalesce(r.per_bin_day, 0), 2),
        'billed', b.amount, 'invoice_id', b.invoice_id) ORDER BY c.name)
      FROM accounting.customers c
      LEFT JOIN inventory.storage_rates r ON r.tenant_id = p_tenant AND r.customer_id = c.id
      LEFT JOIN inventory.storage_bills b ON b.tenant_id = p_tenant AND b.customer_id = c.id AND b.month = v_month
      CROSS JOIN LATERAL inventory.storage_usage(p_tenant, c.id, v_month) u
      WHERE c.tenant_id = p_tenant AND (r.customer_id IS NOT NULL OR EXISTS (SELECT 1 FROM inventory.client_stock_moves m WHERE m.customer_id = c.id))), '[]'),
    'can_bill', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner','admin'))
  );
END $$;

-- Book client goods in (positive) or out (negative). Can't take out more than the client has here.
CREATE OR REPLACE FUNCTION inventory.client_stock_move(p_tenant UUID, p_customer UUID, p_sku TEXT, p_description TEXT, p_quantity NUMERIC,
  p_pallets NUMERIC, p_bins NUMERIC, p_location UUID, p_reference TEXT, p_date DATE)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_sku TEXT := upper(btrim(coalesce(p_sku, ''))); saved UUID; bal RECORD;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the client who owns the goods'; END IF;
  IF v_sku = '' THEN RAISE EXCEPTION 'Enter the client''s item code'; END IF;
  IF coalesce(p_quantity, 0) = 0 THEN RAISE EXCEPTION 'Enter how many came in or went out'; END IF;
  IF p_location IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Warehouse not found'; END IF;
  IF coalesce(p_date, current_date) > current_date THEN RAISE EXCEPTION 'The date can''t be in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_customer::text || v_sku, 18402));
  INSERT INTO inventory.client_stock_moves (tenant_id, customer_id, moved_on, sku, description, quantity, pallets, bins, location_id, reference, created_by)
    VALUES (p_tenant, p_customer, coalesce(p_date, current_date), v_sku, nullif(btrim(p_description), ''), p_quantity,
      coalesce(p_pallets, 0), coalesce(p_bins, 0), p_location, nullif(btrim(p_reference), ''), auth.uid())
    RETURNING id INTO saved;
  SELECT sum(quantity) q, sum(pallets) p, sum(bins) b INTO bal FROM inventory.client_stock_moves WHERE customer_id = p_customer AND sku = v_sku;
  IF bal.q < 0 THEN RAISE EXCEPTION 'That''s more than this client has here (% left)', bal.q - p_quantity; END IF;
  IF bal.p < 0 OR bal.b < 0 THEN RAISE EXCEPTION 'That frees more pallets or bins than the client is using'; END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION inventory.save_storage_rate(p_tenant UUID, p_customer UUID, p_per_pallet_day NUMERIC, p_per_bin_day NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Client not found'; END IF;
  IF coalesce(p_per_pallet_day, 0) < 0 OR coalesce(p_per_bin_day, 0) < 0 THEN RAISE EXCEPTION 'Rates can''t be negative'; END IF;
  INSERT INTO inventory.storage_rates (tenant_id, customer_id, per_pallet_day, per_bin_day) VALUES (p_tenant, p_customer, coalesce(p_per_pallet_day, 0), coalesce(p_per_bin_day, 0))
    ON CONFLICT (tenant_id, customer_id) DO UPDATE SET per_pallet_day = excluded.per_pallet_day, per_bin_day = excluded.per_bin_day;
END $$;

-- Monthly storage billing run: one draft invoice per client per month. Running it again skips clients already billed.
CREATE OR REPLACE FUNCTION inventory.run_storage_billing(p_tenant UUID, p_month DATE)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_month DATE := date_trunc('month', p_month)::date;
  v_last DATE := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  c RECORD; u RECORD; v_amount NUMERIC; v_lines JSONB; v_inv UUID; made INT := 0; total NUMERIC := 0; skipped INT := 0;
  v_label TEXT := to_char(p_month, 'FMMonth YYYY');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_month IS NULL THEN RAISE EXCEPTION 'Choose the month'; END IF;
  IF v_last >= current_date THEN RAISE EXCEPTION 'Bill a month once it has ended'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 18403));
  FOR c IN SELECT r.*, cu.name FROM inventory.storage_rates r JOIN accounting.customers cu ON cu.id = r.customer_id
      WHERE r.tenant_id = p_tenant AND (r.per_pallet_day > 0 OR r.per_bin_day > 0) ORDER BY cu.name LOOP
    IF EXISTS (SELECT 1 FROM inventory.storage_bills WHERE tenant_id = p_tenant AND customer_id = c.customer_id AND month = v_month) THEN
      skipped := skipped + 1; CONTINUE;
    END IF;
    SELECT * INTO u FROM inventory.storage_usage(p_tenant, c.customer_id, v_month);
    v_amount := round(u.pallet_days * c.per_pallet_day + u.bin_days * c.per_bin_day, 2);
    IF v_amount <= 0 THEN CONTINUE; END IF;
    v_lines := '[]'::jsonb;
    IF u.pallet_days > 0 AND c.per_pallet_day > 0 THEN
      v_lines := v_lines || jsonb_build_object('description', 'Pallet storage, ' || v_label || ' (' || u.pallet_days || ' pallet-days)', 'quantity', u.pallet_days, 'unit_price', c.per_pallet_day);
    END IF;
    IF u.bin_days > 0 AND c.per_bin_day > 0 THEN
      v_lines := v_lines || jsonb_build_object('description', 'Bin storage, ' || v_label || ' (' || u.bin_days || ' bin-days)', 'quantity', u.bin_days, 'unit_price', c.per_bin_day);
    END IF;
    v_inv := accounting.issue_invoice_from_lines(p_tenant, c.customer_id, v_last + 1, v_last + 15, NULL, NULL, NULL, v_lines, 'Storage, ' || v_label, false);
    INSERT INTO inventory.storage_bills (tenant_id, customer_id, month, pallet_days, bin_days, amount, invoice_id)
      VALUES (p_tenant, c.customer_id, v_month, u.pallet_days, u.bin_days, v_amount, v_inv);
    made := made + 1; total := total + v_amount;
  END LOOP;
  RETURN json_build_object('invoices', made, 'total', total, 'already_billed', skipped);
END $$;

-- =====================================================================================
-- 4. Commodity: moisture and grade tables, warehouse receipts with pledges
-- =====================================================================================
CREATE TABLE IF NOT EXISTS inventory.quality_tables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  base_moisture NUMERIC(5,2) NOT NULL DEFAULT 14 CHECK (base_moisture BETWEEN 0 AND 100),
  -- [{"from":14,"to":16,"weight_pct":1.5,"price_pct":0}] moisture bands; [{"grade":"A","weight_pct":0,"price_pct":2}] grades
  moisture_bands JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(moisture_bands) = 'array'),
  grades JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(grades) = 'array'),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory.warehouse_receipts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  lot_id UUID REFERENCES inventory.lots(id) ON DELETE SET NULL,
  lot_ref TEXT NOT NULL CHECK (length(btrim(lot_ref)) BETWEEN 1 AND 60),
  depositor_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  location_id UUID REFERENCES inventory.locations(id) ON DELETE SET NULL,
  quality_table_id UUID REFERENCES inventory.quality_tables(id) ON DELETE SET NULL,
  gross_kg NUMERIC(14,3) NOT NULL CHECK (gross_kg > 0),
  moisture_pct NUMERIC(5,2),
  grade TEXT,
  weight_deduct_pct NUMERIC(7,3) NOT NULL DEFAULT 0,
  net_kg NUMERIC(14,3) NOT NULL,
  base_price NUMERIC(14,4),
  price_adjust_pct NUMERIC(7,3) NOT NULL DEFAULT 0,
  adjusted_price NUMERIC(14,4),
  issued_on DATE NOT NULL DEFAULT current_date,
  status TEXT NOT NULL DEFAULT 'issued' CHECK (status IN ('issued','delivered','cancelled')),
  pledge_status TEXT NOT NULL DEFAULT 'free' CHECK (pledge_status IN ('free','pledged','released')),
  pledgee TEXT CHECK (length(pledgee) <= 200),
  pledge_ref TEXT CHECK (length(pledge_ref) <= 80),
  pledge_amount NUMERIC(18,2),
  pledged_on DATE,
  released_on DATE,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

-- Work out the weight and price adjustment for a moisture % and grade on a table
CREATE OR REPLACE FUNCTION inventory.quality_adjust(p_tenant UUID, p_table UUID, p_gross NUMERIC, p_moisture NUMERIC, p_grade TEXT, p_price NUMERIC)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t inventory.quality_tables; w NUMERIC := 0; p NUMERIC := 0; band JSONB; g JSONB;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  IF p_table IS NOT NULL THEN
    SELECT * INTO t FROM inventory.quality_tables WHERE id = p_table AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Quality table not found'; END IF;
    IF p_moisture IS NOT NULL THEN
      SELECT b INTO band FROM jsonb_array_elements(t.moisture_bands) b
        WHERE p_moisture >= (b->>'from')::numeric AND p_moisture < (b->>'to')::numeric ORDER BY (b->>'from')::numeric DESC LIMIT 1;
      IF band IS NOT NULL THEN
        w := w + coalesce((band->>'weight_pct')::numeric, 0); p := p + coalesce((band->>'price_pct')::numeric, 0);
      ELSIF p_moisture > t.base_moisture AND jsonb_array_length(t.moisture_bands) > 0
        AND p_moisture >= (SELECT max((b->>'to')::numeric) FROM jsonb_array_elements(t.moisture_bands) b) THEN
        RAISE EXCEPTION 'Moisture of % percent is above the highest band on this table. Reject the lot or add a band.', p_moisture;
      END IF;
    END IF;
    IF nullif(btrim(p_grade), '') IS NOT NULL THEN
      SELECT x INTO g FROM jsonb_array_elements(t.grades) x WHERE upper(x->>'grade') = upper(btrim(p_grade)) LIMIT 1;
      IF g IS NULL THEN RAISE EXCEPTION 'Grade % isn''t on this table', p_grade; END IF;
      w := w + coalesce((g->>'weight_pct')::numeric, 0); p := p + coalesce((g->>'price_pct')::numeric, 0);
    END IF;
  END IF;
  RETURN json_build_object('weight_deduct_pct', w, 'net_kg', round(coalesce(p_gross, 0) * (1 - w / 100), 3),
    'price_adjust_pct', p, 'adjusted_price', CASE WHEN p_price IS NULL THEN NULL ELSE round(p_price * (1 + p / 100), 4) END);
END $$;

CREATE OR REPLACE FUNCTION inventory.save_quality_table(p_tenant UUID, p_id UUID, p_name TEXT, p_base_moisture NUMERIC, p_bands JSONB, p_grades JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; b JSONB;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF btrim(coalesce(p_name, '')) = '' THEN RAISE EXCEPTION 'Name the table, for example Maize 2026'; END IF;
  IF jsonb_typeof(coalesce(p_bands, '[]')) <> 'array' OR jsonb_typeof(coalesce(p_grades, '[]')) <> 'array' THEN RAISE EXCEPTION 'Bands and grades must be lists'; END IF;
  FOR b IN SELECT * FROM jsonb_array_elements(coalesce(p_bands, '[]')) LOOP
    IF (b->>'from') IS NULL OR (b->>'to') IS NULL OR (b->>'to')::numeric <= (b->>'from')::numeric THEN
      RAISE EXCEPTION 'Each moisture band needs a from and a higher to';
    END IF;
  END LOOP;
  IF p_id IS NULL THEN
    INSERT INTO inventory.quality_tables (tenant_id, name, base_moisture, moisture_bands, grades)
      VALUES (p_tenant, btrim(p_name), coalesce(p_base_moisture, 14), coalesce(p_bands, '[]'), coalesce(p_grades, '[]')) RETURNING id INTO saved;
  ELSE
    UPDATE inventory.quality_tables SET name = btrim(p_name), base_moisture = coalesce(p_base_moisture, 14), moisture_bands = coalesce(p_bands, '[]'), grades = coalesce(p_grades, '[]')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Quality table not found'; END IF;
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION inventory.commodity_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'tables', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'base_moisture', base_moisture, 'moisture_bands', moisture_bands, 'grades', grades) ORDER BY name)
      FROM inventory.quality_tables WHERE tenant_id = p_tenant), '[]'),
    'receipts', coalesce((SELECT json_agg(json_build_object('id', w.id, 'number', w.number, 'item', i.name, 'lot_ref', w.lot_ref, 'depositor', c.name,
        'location', lo.name, 'gross_kg', w.gross_kg, 'moisture_pct', w.moisture_pct, 'grade', w.grade, 'weight_deduct_pct', w.weight_deduct_pct,
        'net_kg', w.net_kg, 'base_price', w.base_price, 'price_adjust_pct', w.price_adjust_pct, 'adjusted_price', w.adjusted_price,
        'issued_on', w.issued_on, 'status', w.status, 'pledge_status', w.pledge_status, 'pledgee', w.pledgee, 'pledge_ref', w.pledge_ref,
        'pledge_amount', w.pledge_amount, 'pledged_on', w.pledged_on, 'released_on', w.released_on, 'table', q.name) ORDER BY w.number DESC)
      FROM inventory.warehouse_receipts w LEFT JOIN inventory.items i ON i.id = w.item_id LEFT JOIN accounting.customers c ON c.id = w.depositor_id
      LEFT JOIN inventory.locations lo ON lo.id = w.location_id LEFT JOIN inventory.quality_tables q ON q.id = w.quality_table_id
      WHERE w.tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.items WHERE tenant_id = p_tenant), '[]'),
    'lots', coalesce((SELECT json_agg(json_build_object('id', l.id, 'item_id', l.item_id, 'lot_number', l.lot_number) ORDER BY l.received_on DESC)
      FROM inventory.lots l WHERE l.tenant_id = p_tenant AND l.quantity > 0), '[]'),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND coalesce(is_active, true)), '[]'),
    'locations', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.locations WHERE tenant_id = p_tenant AND coalesce(active, true)), '[]')
  );
END $$;

CREATE OR REPLACE FUNCTION inventory.issue_warehouse_receipt(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE adj JSON; v_item UUID := nullif(p_data->>'item_id', '')::uuid; v_lot UUID := nullif(p_data->>'lot_id', '')::uuid;
  v_dep UUID := nullif(p_data->>'depositor_id', '')::uuid; v_loc UUID := nullif(p_data->>'location_id', '')::uuid;
  v_table UUID := nullif(p_data->>'quality_table_id', '')::uuid; v_ref TEXT := btrim(coalesce(p_data->>'lot_ref', '')); w inventory.warehouse_receipts;
BEGIN
  PERFORM inventory.tl_require_editor(p_tenant);
  IF v_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_lot IS NOT NULL THEN
    SELECT coalesce(nullif(v_ref, ''), lot_number) INTO v_ref FROM inventory.lots WHERE id = v_lot AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  END IF;
  IF v_ref = '' THEN RAISE EXCEPTION 'Enter the lot reference'; END IF;
  IF v_dep IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_dep AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Depositor not found'; END IF;
  IF v_loc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = v_loc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Warehouse not found'; END IF;
  IF coalesce((p_data->>'gross_kg')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the gross weight in kg'; END IF;
  adj := inventory.quality_adjust(p_tenant, v_table, (p_data->>'gross_kg')::numeric, nullif(p_data->>'moisture_pct', '')::numeric,
    nullif(p_data->>'grade', ''), nullif(p_data->>'base_price', '')::numeric);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 18404));
  INSERT INTO inventory.warehouse_receipts (tenant_id, number, item_id, lot_id, lot_ref, depositor_id, location_id, quality_table_id, gross_kg, moisture_pct, grade,
      weight_deduct_pct, net_kg, base_price, price_adjust_pct, adjusted_price, issued_on, notes, created_by)
    VALUES (p_tenant, (SELECT coalesce(max(number), 0) + 1 FROM inventory.warehouse_receipts WHERE tenant_id = p_tenant), v_item, v_lot, left(v_ref, 60), v_dep, v_loc, v_table,
      (p_data->>'gross_kg')::numeric, nullif(p_data->>'moisture_pct', '')::numeric, nullif(upper(btrim(p_data->>'grade')), ''),
      (adj->>'weight_deduct_pct')::numeric, (adj->>'net_kg')::numeric, nullif(p_data->>'base_price', '')::numeric, (adj->>'price_adjust_pct')::numeric,
      nullif(adj->>'adjusted_price', '')::numeric, coalesce(nullif(p_data->>'issued_on', '')::date, current_date), nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING * INTO w;
  RETURN json_build_object('id', w.id, 'number', w.number, 'net_kg', w.net_kg, 'adjusted_price', w.adjusted_price);
END $$;

-- Pledge to a lender, release, mark delivered or cancel. Pledging and releasing are owner/admin only.
CREATE OR REPLACE FUNCTION inventory.warehouse_receipt_action(p_tenant UUID, p_id UUID, p_action TEXT, p_pledgee TEXT DEFAULT NULL, p_ref TEXT DEFAULT NULL, p_amount NUMERIC DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE w inventory.warehouse_receipts;
BEGIN
  IF p_action IN ('pledge','release') THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM inventory.tl_require_editor(p_tenant); END IF;
  SELECT * INTO w FROM inventory.warehouse_receipts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Warehouse receipt not found'; END IF;
  IF w.status <> 'issued' THEN RAISE EXCEPTION 'This receipt is already %', w.status; END IF;
  IF p_action = 'pledge' THEN
    IF w.pledge_status = 'pledged' THEN RAISE EXCEPTION 'Already pledged to %', w.pledgee; END IF;
    IF btrim(coalesce(p_pledgee, '')) = '' THEN RAISE EXCEPTION 'Enter who the receipt is pledged to'; END IF;
    UPDATE inventory.warehouse_receipts SET pledge_status = 'pledged', pledgee = left(btrim(p_pledgee), 200), pledge_ref = nullif(left(btrim(p_ref), 80), ''),
      pledge_amount = p_amount, pledged_on = current_date, released_on = NULL WHERE id = w.id;
  ELSIF p_action = 'release' THEN
    IF w.pledge_status <> 'pledged' THEN RAISE EXCEPTION 'This receipt isn''t pledged'; END IF;
    UPDATE inventory.warehouse_receipts SET pledge_status = 'released', released_on = current_date WHERE id = w.id;
  ELSIF p_action IN ('deliver','cancel') THEN
    IF w.pledge_status = 'pledged' THEN RAISE EXCEPTION 'Release the pledge with % before the goods leave', w.pledgee; END IF;
    UPDATE inventory.warehouse_receipts SET status = CASE p_action WHEN 'deliver' THEN 'delivered' ELSE 'cancelled' END WHERE id = w.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
END $$;

-- =====================================================================================
-- 5. Vehicle register and maintenance (field)
-- =====================================================================================
CREATE TABLE IF NOT EXISTS field.vehicles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  registration TEXT NOT NULL CHECK (length(btrim(registration)) BETWEEN 1 AND 30),
  make_model TEXT CHECK (length(make_model) <= 120),
  year SMALLINT CHECK (year BETWEEN 1950 AND 2100),
  kind TEXT NOT NULL DEFAULT 'van' CHECK (kind IN ('van','truck','car','motorbike','bicycle','other')),
  technician_id UUID REFERENCES field.technicians(id) ON DELETE SET NULL,
  odometer_km INTEGER NOT NULL DEFAULT 0 CHECK (odometer_km >= 0),
  insurance_expiry DATE,
  inspection_due DATE,
  service_every_km INTEGER CHECK (service_every_km > 0),
  service_every_months SMALLINT CHECK (service_every_months > 0),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','in_workshop','retired')),
  notes TEXT CHECK (length(notes) <= 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, registration)
);
CREATE TABLE IF NOT EXISTS field.vehicle_services (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id UUID NOT NULL REFERENCES field.vehicles(id) ON DELETE CASCADE,
  service_date DATE NOT NULL,
  odometer_km INTEGER CHECK (odometer_km >= 0),
  kind TEXT NOT NULL DEFAULT 'service' CHECK (kind IN ('service','repair','tyres','inspection','other')),
  description TEXT CHECK (length(description) <= 500),
  cost NUMERIC(12,2) CHECK (cost >= 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS vehicle_services_vehicle ON field.vehicle_services (vehicle_id, service_date DESC);

CREATE OR REPLACE FUNCTION field.vehicles_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN json_build_object(
    'vehicles', coalesce((SELECT json_agg(x ORDER BY x.registration) FROM (
      SELECT v.id, v.registration, v.make_model, v.year, v.kind, v.technician_id, t.display_name driver, v.odometer_km, v.insurance_expiry, v.inspection_due,
        v.service_every_km, v.service_every_months, v.status, v.notes, ls.service_date last_service, ls.odometer_km last_service_km,
        CASE WHEN v.service_every_months IS NOT NULL THEN (coalesce(ls.service_date, v.created_at::date) + make_interval(months => v.service_every_months))::date END next_service_date,
        CASE WHEN v.service_every_km IS NOT NULL THEN coalesce(ls.odometer_km, 0) + v.service_every_km END next_service_km,
        (SELECT coalesce(sum(cost), 0) FROM field.vehicle_services s WHERE s.vehicle_id = v.id AND s.service_date > current_date - 365) cost_12m,
        (SELECT coalesce(json_agg(json_build_object('id', s.id, 'service_date', s.service_date, 'odometer_km', s.odometer_km, 'kind', s.kind,
            'description', s.description, 'cost', s.cost) ORDER BY s.service_date DESC), '[]') FROM (SELECT * FROM field.vehicle_services s WHERE s.vehicle_id = v.id ORDER BY service_date DESC LIMIT 20) s) history
      FROM field.vehicles v LEFT JOIN field.technicians t ON t.id = v.technician_id
      LEFT JOIN LATERAL (SELECT service_date, odometer_km FROM field.vehicle_services s WHERE s.vehicle_id = v.id AND s.kind IN ('service','inspection') ORDER BY service_date DESC LIMIT 1) ls ON true
      WHERE v.tenant_id = p_tenant) x), '[]'),
    'technicians', coalesce((SELECT json_agg(json_build_object('id', id, 'name', display_name) ORDER BY display_name) FROM field.technicians WHERE tenant_id = p_tenant AND active), '[]')
  );
END $$;

CREATE OR REPLACE FUNCTION field.save_vehicle(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID; v_reg TEXT := upper(btrim(coalesce(p_data->>'registration', ''))); v_tech UUID := nullif(p_data->>'technician_id', '')::uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF v_reg = '' THEN RAISE EXCEPTION 'Enter the registration'; END IF;
  IF v_tech IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.technicians WHERE id = v_tech AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Driver not found'; END IF;
  IF EXISTS (SELECT 1 FROM field.vehicles WHERE tenant_id = p_tenant AND registration = v_reg AND id IS DISTINCT FROM p_id) THEN RAISE EXCEPTION 'You already have %', v_reg; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.vehicles (tenant_id, registration, make_model, year, kind, technician_id, odometer_km, insurance_expiry, inspection_due, service_every_km, service_every_months, status, notes)
      VALUES (p_tenant, v_reg, nullif(btrim(p_data->>'make_model'), ''), nullif(p_data->>'year', '')::smallint, coalesce(nullif(p_data->>'kind', ''), 'van'), v_tech,
        coalesce(nullif(p_data->>'odometer_km', '')::int, 0), nullif(p_data->>'insurance_expiry', '')::date, nullif(p_data->>'inspection_due', '')::date,
        nullif(p_data->>'service_every_km', '')::int, nullif(p_data->>'service_every_months', '')::smallint, coalesce(nullif(p_data->>'status', ''), 'active'), nullif(btrim(p_data->>'notes'), ''))
      RETURNING id INTO saved;
  ELSE
    UPDATE field.vehicles SET registration = v_reg, make_model = nullif(btrim(p_data->>'make_model'), ''), year = nullif(p_data->>'year', '')::smallint,
      kind = coalesce(nullif(p_data->>'kind', ''), kind), technician_id = v_tech, odometer_km = greatest(odometer_km, coalesce(nullif(p_data->>'odometer_km', '')::int, 0)),
      insurance_expiry = nullif(p_data->>'insurance_expiry', '')::date, inspection_due = nullif(p_data->>'inspection_due', '')::date,
      service_every_km = nullif(p_data->>'service_every_km', '')::int, service_every_months = nullif(p_data->>'service_every_months', '')::smallint,
      status = coalesce(nullif(p_data->>'status', ''), status), notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  END IF;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION field.log_vehicle_service(p_tenant UUID, p_vehicle UUID, p_date DATE, p_odometer INT, p_kind TEXT, p_description TEXT, p_cost NUMERIC)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.vehicles WHERE id = p_vehicle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF p_date IS NULL OR p_date > current_date THEN RAISE EXCEPTION 'Enter the date it was done'; END IF;
  INSERT INTO field.vehicle_services (tenant_id, vehicle_id, service_date, odometer_km, kind, description, cost, created_by)
    VALUES (p_tenant, p_vehicle, p_date, p_odometer, coalesce(nullif(p_kind, ''), 'service'), nullif(btrim(p_description), ''), p_cost, auth.uid())
    RETURNING id INTO saved;
  IF p_odometer IS NOT NULL THEN UPDATE field.vehicles SET odometer_km = greatest(odometer_km, p_odometer) WHERE id = p_vehicle; END IF;
  IF p_kind = 'inspection' THEN UPDATE field.vehicles SET inspection_due = (p_date + interval '1 year')::date WHERE id = p_vehicle AND (inspection_due IS NULL OR inspection_due <= p_date + 30); END IF;
  RETURN saved;
END $$;

-- =====================================================================================
-- 6. Proof of delivery (photo + signature + time + location) on a field job
-- =====================================================================================
CREATE TABLE IF NOT EXISTS field.proofs_of_delivery (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id UUID NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  photo_path TEXT NOT NULL CHECK (length(photo_path) <= 500),
  signature_path TEXT CHECK (length(signature_path) <= 500),
  received_by TEXT CHECK (length(received_by) <= 200),
  note TEXT CHECK (length(note) <= 1000),
  lat NUMERIC(9,6) CHECK (lat BETWEEN -90 AND 90),
  lng NUMERIC(9,6) CHECK (lng BETWEEN -180 AND 180),
  accuracy_m NUMERIC(10,1),
  delivered_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID,
  UNIQUE (job_id)
);
CREATE INDEX IF NOT EXISTS pod_tenant_time ON field.proofs_of_delivery (tenant_id, delivered_at DESC);

-- The driver's list: today's (and overdue) jobs assigned to them, or every open job for a manager
CREATE OR REPLACE FUNCTION field.delivery_runs(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := field.require_member(p_tenant); v_tech UUID;
BEGIN
  SELECT id INTO v_tech FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid();
  RETURN json_build_object('is_driver', v_tech IS NOT NULL, 'is_manager', r IN ('owner','admin'),
    'jobs', coalesce((SELECT json_agg(json_build_object('id', j.id, 'number', j.number, 'title', j.title, 'customer_name', j.customer_name,
        'customer_phone', j.customer_phone, 'site_address', j.site_address, 'status', j.status, 'scheduled_start', j.scheduled_start,
        'pod', (SELECT json_build_object('delivered_at', p.delivered_at, 'received_by', p.received_by) FROM field.proofs_of_delivery p WHERE p.job_id = j.id))
        ORDER BY j.scheduled_start NULLS LAST, j.number)
      FROM field.jobs j WHERE j.tenant_id = p_tenant AND j.status NOT IN ('cancelled')
        AND (j.status <> 'completed' OR j.completed_at > now() - interval '1 day')
        AND ((v_tech IS NOT NULL AND j.technician_id = v_tech) OR (v_tech IS NULL AND r IN ('owner','admin')))
        AND (j.scheduled_start IS NULL OR j.scheduled_start < current_date + 1)), '[]'),
    'recent', coalesce((SELECT json_agg(json_build_object('job_id', p.job_id, 'number', j.number, 'customer_name', j.customer_name, 'delivered_at', p.delivered_at,
        'received_by', p.received_by, 'lat', p.lat, 'lng', p.lng, 'photo_path', p.photo_path, 'signature_path', p.signature_path) ORDER BY p.delivered_at DESC)
      FROM (SELECT * FROM field.proofs_of_delivery WHERE tenant_id = p_tenant ORDER BY delivered_at DESC LIMIT 30) p JOIN field.jobs j ON j.id = p.job_id
      WHERE r IN ('owner','admin') OR p.created_by = auth.uid()), '[]'));
END $$;

CREATE OR REPLACE FUNCTION field.record_delivery(p_tenant UUID, p_job UUID, p_photo TEXT, p_signature TEXT, p_received_by TEXT, p_note TEXT,
  p_lat NUMERIC, p_lng NUMERIC, p_accuracy NUMERIC)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := field.require_editor(p_tenant); j field.jobs; v_tech UUID; saved field.proofs_of_delivery;
BEGIN
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status = 'cancelled' THEN RAISE EXCEPTION 'This job is cancelled'; END IF;
  SELECT id INTO v_tech FROM field.technicians WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r NOT IN ('owner','admin') AND (v_tech IS NULL OR j.technician_id IS DISTINCT FROM v_tech) THEN RAISE EXCEPTION 'This delivery is assigned to another driver'; END IF;
  IF EXISTS (SELECT 1 FROM field.proofs_of_delivery WHERE job_id = j.id) THEN RAISE EXCEPTION 'Proof of delivery is already recorded for this job'; END IF;
  PERFORM field.check_file(p_tenant, j.id, p_photo);
  IF p_signature IS NOT NULL THEN PERFORM field.check_file(p_tenant, j.id, p_signature); END IF;
  IF p_signature IS NULL AND btrim(coalesce(p_received_by, '')) = '' THEN RAISE EXCEPTION 'Get a signature or write who took the parcel'; END IF;
  INSERT INTO field.proofs_of_delivery (tenant_id, job_id, photo_path, signature_path, received_by, note, lat, lng, accuracy_m, created_by)
    VALUES (p_tenant, j.id, p_photo, p_signature, nullif(left(btrim(p_received_by), 200), ''), nullif(left(btrim(p_note), 1000), ''),
      round(p_lat, 6), round(p_lng, 6), p_accuracy, auth.uid())
    RETURNING * INTO saved;
  -- Keep the photo with the job's other photos too
  INSERT INTO field.job_photos (tenant_id, job_id, storage_path, caption, created_by)
    SELECT p_tenant, j.id, p_photo, 'Proof of delivery', auth.uid() WHERE NOT EXISTS (SELECT 1 FROM field.job_photos WHERE storage_path = p_photo);
  RETURN json_build_object('id', saved.id, 'delivered_at', saved.delivered_at);
END $$;

-- =====================================================================================
-- Security: RLS on, read for members, writes only through the functions above
-- =====================================================================================
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['inventory.hs_codes','inventory.letters_of_credit','inventory.client_stock_moves','inventory.storage_rates','inventory.storage_bills',
    'inventory.quality_tables','inventory.warehouse_receipts','field.vehicles','field.vehicle_services','field.proofs_of_delivery'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tl_read ON %s', t);
    EXECUTE format('CREATE POLICY tl_read ON %s FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = %s.tenant_id AND m.user_id = auth.uid()))', t, t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON %s TO authenticated', t);
  END LOOP;
END $$;

DO $$
DECLARE f RECORD;
BEGIN
  FOR f IN SELECT p.oid::regprocedure sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'inventory' AND p.proname IN ('tl_require_editor','hs_overview','save_hs_code','set_item_hs_code','receipt_duty','allocate_duty','lc_json','lc_overview','save_lc',
        'lc_set_status','lc_toggle_document','lc_margin_account','lc_post_margin','storage_usage','client_stock_overview','client_stock_move','save_storage_rate',
        'run_storage_billing','quality_adjust','save_quality_table','commodity_overview','issue_warehouse_receipt','warehouse_receipt_action'))
       OR (n.nspname = 'field' AND p.proname IN ('vehicles_overview','save_vehicle','log_vehicle_service','delivery_runs','record_delivery')) LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
  END LOOP;
END $$;
-- Internal helpers aren't for calling from the browser
REVOKE EXECUTE ON FUNCTION inventory.lc_margin_account(UUID) FROM authenticated;
REVOKE EXECUTE ON FUNCTION inventory.lc_json(inventory.letters_of_credit) FROM authenticated;
REVOKE EXECUTE ON FUNCTION inventory.storage_usage(UUID, UUID, DATE) FROM authenticated;

NOTIFY pgrst, 'reload schema';
