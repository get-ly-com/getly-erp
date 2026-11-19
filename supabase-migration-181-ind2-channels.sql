-- 181: Sales channels (Amazon, Daraz, Noon, Foodpanda, Uber Eats, Talabat), courier labels,
-- cash-on-delivery reconciliation and franchise royalty invoicing.
--
-- What works without partner keys: a channel record per marketplace, an inbound order webhook
-- (token in the URL) and CSV import that create real shop orders and invoices once per platform
-- order number, the channel's commission booked to the books, a stock push queue that fills when
-- stock changes (download it as a file for the seller centre until keys are added), printable
-- courier labels with AWB and COD amount, and COD remittance matching that clears the courier
-- receivable. Franchise agreements bill royalty % of reported sales plus fixed fees each month.

-- ---------- tables ----------
CREATE TABLE commerce.sales_channels (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  platform TEXT NOT NULL CHECK (platform IN ('amazon', 'daraz', 'noon', 'foodpanda', 'ubereats', 'talabat', 'other')),
  kind TEXT NOT NULL CHECK (kind IN ('marketplace', 'food')),
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  commission_pct NUMERIC(6, 3) NOT NULL DEFAULT 0 CHECK (commission_pct BETWEEN 0 AND 100),
  fee_per_order NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fee_per_order >= 0),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  inbound_token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(24), 'hex'),
  acting_user UUID NOT NULL,
  keys_saved BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  last_order_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_sales_channels_tenant ON commerce.sales_channels (tenant_id);

CREATE TABLE commerce.channel_listings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES commerce.sales_channels(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  external_sku TEXT NOT NULL CHECK (char_length(external_sku) BETWEEN 1 AND 80),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel_id, external_sku),
  UNIQUE (channel_id, item_id)
);
CREATE INDEX idx_channel_listings_item ON commerce.channel_listings (item_id);

CREATE TABLE commerce.channel_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES commerce.sales_channels(id) ON DELETE CASCADE,
  external_ref TEXT NOT NULL CHECK (char_length(external_ref) BETWEEN 1 AND 80),
  source TEXT NOT NULL CHECK (source IN ('webhook', 'csv', 'manual')),
  status TEXT NOT NULL CHECK (status IN ('created', 'failed')),
  error TEXT,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  delivery_order_id UUID REFERENCES commerce.delivery_orders(id) ON DELETE SET NULL,
  gross NUMERIC(14, 2) NOT NULL DEFAULT 0,
  commission NUMERIC(14, 2) NOT NULL DEFAULT 0,
  commission_entry_id UUID,
  raw JSONB,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel_id, external_ref)
);
CREATE INDEX idx_channel_orders_tenant ON commerce.channel_orders (tenant_id, received_at DESC);

CREATE TABLE commerce.channel_payouts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES commerce.sales_channels(id) ON DELETE CASCADE,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  paid_on DATE NOT NULL,
  reference TEXT CHECK (char_length(reference) <= 80),
  entry_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE commerce.stock_push_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES commerce.sales_channels(id) ON DELETE CASCADE,
  listing_id UUID NOT NULL REFERENCES commerce.channel_listings(id) ON DELETE CASCADE,
  quantity NUMERIC NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent')),
  queued_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ,
  sent_how TEXT
);
CREATE UNIQUE INDEX idx_stock_push_one_pending ON commerce.stock_push_queue (listing_id) WHERE status = 'pending';
CREATE INDEX idx_stock_push_tenant ON commerce.stock_push_queue (tenant_id, status, queued_at DESC);

CREATE TABLE commerce.couriers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  account_number TEXT CHECK (char_length(account_number) <= 60),
  awb_prefix TEXT NOT NULL DEFAULT 'AWB' CHECK (awb_prefix ~ '^[A-Z0-9]{1,8}$'),
  next_awb BIGINT NOT NULL DEFAULT 100001,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE commerce.shipments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  courier_id UUID NOT NULL REFERENCES commerce.couriers(id),
  awb TEXT NOT NULL CHECK (char_length(awb) BETWEEN 3 AND 40),
  cod_amount NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (cod_amount >= 0),
  weight_kg NUMERIC(8, 3) CHECK (weight_kg >= 0),
  pieces INT NOT NULL DEFAULT 1 CHECK (pieces BETWEEN 1 AND 99),
  status TEXT NOT NULL DEFAULT 'booked' CHECK (status IN ('booked', 'delivered', 'returned', 'cancelled')),
  collected_payment_id UUID,
  remitted NUMERIC(14, 2) NOT NULL DEFAULT 0,
  courier_fee NUMERIC(14, 2) NOT NULL DEFAULT 0,
  remittance_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  delivered_at TIMESTAMPTZ,
  UNIQUE (courier_id, awb)
);
CREATE UNIQUE INDEX idx_shipments_one_live ON commerce.shipments (order_id) WHERE status IN ('booked', 'delivered');
CREATE INDEX idx_shipments_tenant ON commerce.shipments (tenant_id, created_at DESC);

CREATE TABLE commerce.cod_remittances (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  courier_id UUID NOT NULL REFERENCES commerce.couriers(id),
  reference TEXT NOT NULL CHECK (char_length(reference) BETWEEN 1 AND 80),
  remit_date DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'posted')),
  bank_account_id UUID,
  entry_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  posted_at TIMESTAMPTZ,
  UNIQUE (courier_id, reference)
);

CREATE TABLE commerce.cod_remittance_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  remittance_id UUID NOT NULL REFERENCES commerce.cod_remittances(id) ON DELETE CASCADE,
  awb TEXT NOT NULL,
  paid NUMERIC(14, 2) NOT NULL DEFAULT 0,
  fee NUMERIC(14, 2) NOT NULL DEFAULT 0,
  shipment_id UUID REFERENCES commerce.shipments(id) ON DELETE SET NULL,
  expected NUMERIC(14, 2),
  flag TEXT NOT NULL CHECK (flag IN ('ok', 'short', 'over', 'unknown', 'already_paid', 'duplicate', 'returned'))
);
CREATE INDEX idx_cod_lines_remit ON commerce.cod_remittance_lines (remittance_id);

CREATE TABLE billing.franchisees (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id),
  territory TEXT CHECK (char_length(territory) <= 120),
  royalty_pct NUMERIC(6, 3) NOT NULL DEFAULT 0 CHECK (royalty_pct BETWEEN 0 AND 100),
  marketing_pct NUMERIC(6, 3) NOT NULL DEFAULT 0 CHECK (marketing_pct BETWEEN 0 AND 100),
  fixed_fee NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fixed_fee >= 0),
  fixed_fee_label TEXT NOT NULL DEFAULT 'Monthly franchise fee' CHECK (char_length(fixed_fee_label) BETWEEN 1 AND 80),
  due_days INT NOT NULL DEFAULT 15 CHECK (due_days BETWEEN 0 AND 120),
  starts_on DATE NOT NULL,
  ends_on DATE,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, customer_id),
  CHECK (ends_on IS NULL OR ends_on >= starts_on)
);

CREATE TABLE billing.franchise_sales (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  franchisee_id UUID NOT NULL REFERENCES billing.franchisees(id) ON DELETE CASCADE,
  period DATE NOT NULL CHECK (extract(day FROM period) = 1),
  reported_sales NUMERIC(14, 2) NOT NULL CHECK (reported_sales >= 0),
  note TEXT CHECK (char_length(note) <= 300),
  created_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (franchisee_id, period)
);

CREATE TABLE billing.royalty_invoices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  franchisee_id UUID NOT NULL REFERENCES billing.franchisees(id) ON DELETE CASCADE,
  period DATE NOT NULL,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  sales NUMERIC(14, 2) NOT NULL,
  royalty NUMERIC(14, 2) NOT NULL,
  marketing NUMERIC(14, 2) NOT NULL,
  fixed_fee NUMERIC(14, 2) NOT NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (franchisee_id, period)
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['commerce.sales_channels', 'commerce.channel_listings', 'commerce.channel_orders', 'commerce.channel_payouts',
    'commerce.stock_push_queue', 'commerce.couriers', 'commerce.shipments', 'commerce.cod_remittances', 'commerce.cod_remittance_lines',
    'billing.franchisees', 'billing.franchise_sales', 'billing.royalty_invoices'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY tenant_rows ON %s FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
-- The inbound token is a secret: never readable straight from the table
GRANT SELECT (id, tenant_id, platform, kind, name, commission_pct, fee_per_order, customer_id, keys_saved, is_active, last_order_at, created_at)
  ON commerce.sales_channels TO authenticated;
GRANT SELECT ON commerce.channel_listings, commerce.channel_orders, commerce.channel_payouts, commerce.stock_push_queue, commerce.couriers,
  commerce.shipments, commerce.cod_remittances, commerce.cod_remittance_lines, billing.franchisees, billing.franchise_sales, billing.royalty_invoices TO authenticated;

-- ---------- helpers ----------
CREATE FUNCTION commerce.ch_require_admin(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only an owner or admin can do this';
  END IF;
END;
$$;

-- Finds or adds a ledger account by code
CREATE FUNCTION commerce.ch_account(p_tenant UUID, p_code TEXT, p_name TEXT, p_type TEXT, p_cash BOOLEAN)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v UUID;
BEGIN
  SELECT id INTO v FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF v IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_cash) VALUES (p_tenant, p_code, p_name, p_type, p_cash) RETURNING id INTO v;
  END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION commerce.ch_label(p_platform TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_platform WHEN 'amazon' THEN 'Amazon' WHEN 'daraz' THEN 'Daraz' WHEN 'noon' THEN 'Noon' WHEN 'foodpanda' THEN 'Foodpanda'
    WHEN 'ubereats' THEN 'Uber Eats' WHEN 'talabat' THEN 'Talabat' ELSE 'Other' END;
$$;

-- Stock changes queue a push for every channel listing of that item (one pending row per listing)
CREATE FUNCTION commerce.ch_queue_stock()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.quantity IS DISTINCT FROM OLD.quantity THEN
    INSERT INTO commerce.stock_push_queue (tenant_id, channel_id, listing_id, quantity)
      SELECT l.tenant_id, l.channel_id, l.id, greatest(NEW.quantity, 0)
      FROM commerce.channel_listings l JOIN commerce.sales_channels c ON c.id = l.channel_id AND c.is_active
      WHERE l.item_id = NEW.id
    ON CONFLICT (listing_id) WHERE status = 'pending' DO UPDATE SET quantity = EXCLUDED.quantity, queued_at = now();
  END IF;
  RETURN NULL;
END;
$$;
CREATE TRIGGER zz_channel_stock_push AFTER UPDATE OF quantity ON inventory.items FOR EACH ROW EXECUTE FUNCTION commerce.ch_queue_stock();

-- Creates one channel order. Caller has checked access. Raises on bad data.
-- p_order: {external_ref, customer_name, email, phone, address, city, country, shipping, commission,
--           items: [{sku, name, quantity, unit_price}]}
CREATE FUNCTION commerce.ch_create_order(p_channel commerce.sales_channels, p_order JSONB, p_source TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t UUID := p_channel.tenant_id;
  s commerce.settings := commerce.settings_or_default(t);
  v_ref TEXT := btrim(coalesce(p_order->>'external_ref', ''));
  v_existing commerce.channel_orders;
  l JSONB;
  v_lines JSONB := '[]';
  v_inv_lines JSONB := '[]';
  v_kitchen JSONB := '[]';
  v_item inventory.items;
  v_qty INT;
  v_price NUMERIC;
  v_sku TEXT;
  v_name TEXT;
  v_sub NUMERIC := 0;
  v_ship NUMERIC := round(coalesce(commerce.to_num(p_order->'shipping', 'shipping'), 0), 2);
  v_gross NUMERIC;
  v_comm NUMERIC;
  v_number INT;
  v_order UUID;
  v_invoice UUID;
  inv accounting.invoices;
  v_customer UUID := p_channel.customer_id;
  v_buyer TEXT := left(coalesce(nullif(btrim(p_order->>'customer_name'), ''), commerce.ch_label(p_channel.platform) || ' customer'), 120);
  v_clearing UUID;
  v_fee_acct UUID;
  v_entry UUID;
  v_delivery UUID;
  v_id UUID;
BEGIN
  IF v_ref = '' OR char_length(v_ref) > 80 THEN RAISE EXCEPTION 'Each order needs the platform''s order number'; END IF;
  SELECT * INTO v_existing FROM commerce.channel_orders WHERE channel_id = p_channel.id AND external_ref = v_ref FOR UPDATE;
  IF FOUND AND v_existing.status = 'created' THEN
    RETURN jsonb_build_object('result', 'duplicate', 'external_ref', v_ref, 'order_id', v_existing.order_id);
  END IF;
  IF jsonb_typeof(p_order->'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p_order->'items') = 0 OR jsonb_array_length(p_order->'items') > 100 THEN
    RAISE EXCEPTION 'Order % has no items', v_ref;
  END IF;
  IF v_ship < 0 THEN RAISE EXCEPTION 'Shipping can''t be negative'; END IF;

  FOR l IN SELECT * FROM jsonb_array_elements(p_order->'items') LOOP
    v_qty := commerce.to_int(l->'quantity', 'quantity');
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 9999 THEN RAISE EXCEPTION 'Order %: each item needs a quantity', v_ref; END IF;
    v_price := round(commerce.to_num(l->'unit_price', 'price'), 2);
    IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Order %: each item needs a price', v_ref; END IF;
    v_sku := nullif(btrim(coalesce(l->>'sku', '')), '');
    v_item := NULL;
    IF v_sku IS NOT NULL THEN
      SELECT i.* INTO v_item FROM commerce.channel_listings cl JOIN inventory.items i ON i.id = cl.item_id
        WHERE cl.channel_id = p_channel.id AND cl.external_sku = v_sku;
      IF v_item.id IS NULL THEN
        SELECT * INTO v_item FROM inventory.items WHERE tenant_id = t AND (sku = v_sku OR barcode = v_sku) LIMIT 1;
      END IF;
    END IF;
    IF v_item.id IS NULL AND nullif(btrim(l->>'name'), '') IS NOT NULL THEN
      SELECT * INTO v_item FROM inventory.items WHERE tenant_id = t AND lower(name) = lower(btrim(l->>'name')) LIMIT 1;
    END IF;
    v_name := left(coalesce(nullif(btrim(l->>'name'), ''), v_item.name, v_sku, 'Item'), 200);
    v_lines := v_lines || jsonb_build_object('item_id', v_item.id, 'name', v_name, 'sku', coalesce(v_sku, v_item.sku), 'quantity', v_qty,
      'unit_price', v_price, 'discount', 0, 'tax_rate_id', NULL, 'tax_rate', 0, 'net', v_qty * v_price, 'tax', 0, 'total', v_qty * v_price);
    v_inv_lines := v_inv_lines || jsonb_build_object('item_id', v_item.id, 'description', v_name, 'quantity', v_qty, 'unit_price', v_price, 'tax_rate_id', NULL);
    v_kitchen := v_kitchen || jsonb_build_object('name', left(v_name, 120), 'quantity', least(v_qty, 99), 'item_id', v_item.id, 'note', left(l->>'note', 200));
    v_sub := v_sub + v_qty * v_price;
  END LOOP;
  IF v_ship > 0 THEN
    v_inv_lines := v_inv_lines || jsonb_build_object('description', 'Shipping', 'quantity', 1, 'unit_price', v_ship, 'tax_rate_id', NULL);
  END IF;
  v_gross := v_sub + v_ship;
  IF v_gross <= 0 THEN RAISE EXCEPTION 'Order % has no amount', v_ref; END IF;
  v_comm := CASE WHEN p_order ? 'commission' AND nullif(p_order->>'commission', '') IS NOT NULL
    THEN round(commerce.to_num(p_order->'commission', 'commission'), 2)
    ELSE round(v_gross * p_channel.commission_pct / 100 + p_channel.fee_per_order, 2) END;
  IF v_comm < 0 OR v_comm > v_gross THEN RAISE EXCEPTION 'Order %: the commission must be between zero and the order total', v_ref; END IF;

  IF v_customer IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_customer AND tenant_id = t AND is_active) THEN
    INSERT INTO accounting.customers (tenant_id, name) VALUES (t, left(p_channel.name, 120)) RETURNING id INTO v_customer;
    UPDATE commerce.sales_channels SET customer_id = v_customer WHERE id = p_channel.id;
  END IF;

  v_number := commerce.next_number(t);
  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone,
      address_line1, city, country, note, currency, subtotal, discount, shipping, tax, total, paid_amount, created_by, paid_at)
    VALUES (t, v_number, 'online', 'paid', 'card_online', v_customer, v_buyer, left(nullif(p_order->>'email', ''), 254), left(nullif(p_order->>'phone', ''), 40),
      left(nullif(p_order->>'address', ''), 200), left(nullif(p_order->>'city', ''), 100), left(nullif(p_order->>'country', ''), 60),
      left(p_channel.name || ' order ' || v_ref, 500), s.currency, v_sub, 0, v_ship, 0, v_gross, v_gross, auth.uid(), now())
    RETURNING id INTO v_order;
  PERFORM commerce.save_lines(t, v_order, v_lines);

  v_invoice := accounting.issue_invoice_from_lines(t, v_customer, current_date, current_date, s.currency, NULL, NULL, v_inv_lines,
    p_channel.name || ' order ' || v_ref || ' (#' || v_number || ')', true);
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_invoice;
  UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;

  -- The channel collects from the buyer, so the sale is settled into its clearing account
  v_clearing := commerce.ch_account(t, '1280', 'Marketplace Clearing', 'asset', true);
  PERFORM accounting.record_payment(t, v_invoice, NULL, v_clearing, current_date, inv.amount, p_channel.name || ' order ' || v_ref, commerce.pay_rate(t, inv));
  INSERT INTO commerce.order_payments (tenant_id, order_id, method, amount, reference, created_by)
    VALUES (t, v_order, 'online', inv.amount, 'Collected by ' || p_channel.name, auth.uid());

  IF v_comm > 0 THEN
    v_fee_acct := commerce.ch_account(t, '6400', 'Marketplace Commission', 'expense', false);
    v_entry := accounting.insert_entry(t, current_date, p_channel.name || ' commission on order ' || v_ref, 'manual', NULL, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_fee_acct, 'debit', v_comm), jsonb_build_object('account_id', v_clearing, 'credit', v_comm)));
  END IF;

  IF p_channel.kind = 'food' THEN
    INSERT INTO commerce.delivery_orders (tenant_id, platform, external_ref, customer_name, items, total, currency, raw, created_by)
      VALUES (t, p_channel.platform, v_ref, v_buyer, v_kitchen, v_gross, s.currency,
        jsonb_build_object('billed', true, 'order_number', v_number), auth.uid())
      ON CONFLICT (tenant_id, platform, external_ref) DO NOTHING RETURNING id INTO v_delivery;
  END IF;

  INSERT INTO commerce.channel_orders (tenant_id, channel_id, external_ref, source, status, error, order_id, delivery_order_id, gross, commission, commission_entry_id, raw)
    VALUES (t, p_channel.id, v_ref, p_source, 'created', NULL, v_order, v_delivery, v_gross, v_comm, v_entry, p_order)
    ON CONFLICT (channel_id, external_ref) DO UPDATE SET source = EXCLUDED.source, status = 'created', error = NULL, order_id = EXCLUDED.order_id,
      delivery_order_id = EXCLUDED.delivery_order_id, gross = EXCLUDED.gross, commission = EXCLUDED.commission,
      commission_entry_id = EXCLUDED.commission_entry_id, raw = EXCLUDED.raw, received_at = now()
    RETURNING id INTO v_id;
  UPDATE commerce.sales_channels SET last_order_at = now() WHERE id = p_channel.id;
  RETURN jsonb_build_object('result', 'created', 'external_ref', v_ref, 'order_id', v_order, 'number', v_number, 'gross', v_gross, 'commission', v_comm);
END;
$$;

-- Runs a batch: each order on its own, so one bad row never blocks the rest
CREATE FUNCTION commerce.ch_ingest(p_channel commerce.sales_channels, p_orders JSONB, p_source TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o JSONB; r JSONB; v_out JSONB := '[]'; v_ref TEXT;
BEGIN
  IF jsonb_typeof(p_orders) IS DISTINCT FROM 'array' OR jsonb_array_length(p_orders) = 0 THEN RAISE EXCEPTION 'No orders were sent'; END IF;
  IF jsonb_array_length(p_orders) > 500 THEN RAISE EXCEPTION 'Send up to 500 orders at a time'; END IF;
  IF NOT p_channel.is_active THEN RAISE EXCEPTION 'This channel is paused'; END IF;
  FOR o IN SELECT * FROM jsonb_array_elements(p_orders) LOOP
    v_ref := left(btrim(coalesce(o->>'external_ref', '')), 80);
    BEGIN
      r := commerce.ch_create_order(p_channel, o, p_source);
    EXCEPTION WHEN OTHERS THEN
      r := jsonb_build_object('result', 'failed', 'external_ref', v_ref, 'error', SQLERRM);
      IF v_ref <> '' THEN
        INSERT INTO commerce.channel_orders (tenant_id, channel_id, external_ref, source, status, error, raw)
          VALUES (p_channel.tenant_id, p_channel.id, v_ref, p_source, 'failed', left(SQLERRM, 300), o)
          ON CONFLICT (channel_id, external_ref) DO UPDATE SET error = EXCLUDED.error, raw = EXCLUDED.raw, received_at = now()
            WHERE commerce.channel_orders.status = 'failed';
      END IF;
    END;
    v_out := v_out || r;
  END LOOP;
  RETURN jsonb_build_object('created', (SELECT count(*) FROM jsonb_array_elements(v_out) x WHERE x->>'result' = 'created'),
    'duplicates', (SELECT count(*) FROM jsonb_array_elements(v_out) x WHERE x->>'result' = 'duplicate'),
    'failed', (SELECT count(*) FROM jsonb_array_elements(v_out) x WHERE x->>'result' = 'failed'), 'results', v_out);
END;
$$;

-- ---------- channels: app functions ----------
CREATE FUNCTION commerce.channels_data(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin BOOLEAN;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  v_admin := EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
  RETURN jsonb_build_object(
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'channels', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'platform', c.platform, 'kind', c.kind, 'name', c.name,
        'commission_pct', c.commission_pct, 'fee_per_order', c.fee_per_order, 'is_active', c.is_active, 'keys_saved', c.keys_saved,
        'last_order_at', c.last_order_at, 'token', CASE WHEN v_admin THEN c.inbound_token END,
        'orders', (SELECT count(*) FROM commerce.channel_orders o WHERE o.channel_id = c.id AND o.status = 'created'),
        'failed', (SELECT count(*) FROM commerce.channel_orders o WHERE o.channel_id = c.id AND o.status = 'failed'),
        'listings', (SELECT count(*) FROM commerce.channel_listings l WHERE l.channel_id = c.id),
        'pending_push', (SELECT count(*) FROM commerce.stock_push_queue q WHERE q.channel_id = c.id AND q.status = 'pending'),
        'owed', (SELECT coalesce(sum(gross - commission), 0) FROM commerce.channel_orders o WHERE o.channel_id = c.id AND o.status = 'created')
               - (SELECT coalesce(sum(amount), 0) FROM commerce.channel_payouts p WHERE p.channel_id = c.id)
      ) ORDER BY c.created_at) FROM commerce.sales_channels c WHERE c.tenant_id = p_tenant), '[]'),
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'channel_id', o.channel_id, 'external_ref', o.external_ref, 'source', o.source,
        'status', o.status, 'error', o.error, 'gross', o.gross, 'commission', o.commission, 'received_at', o.received_at,
        'number', so.number, 'order_id', o.order_id) ORDER BY o.received_at DESC)
      FROM (SELECT * FROM commerce.channel_orders WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 200) o
      LEFT JOIN commerce.orders so ON so.id = o.order_id), '[]'),
    'is_admin', v_admin);
END;
$$;

CREATE FUNCTION commerce.save_channel(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_platform TEXT := lower(coalesce(p_data->>'platform', ''));
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_pct NUMERIC := coalesce(commerce.to_num(p_data->'commission_pct', 'commission'), 0);
  v_fee NUMERIC := round(coalesce(commerce.to_num(p_data->'fee_per_order', 'fee per order'), 0), 2);
  v_id UUID;
BEGIN
  PERFORM commerce.ch_require_admin(p_tenant);
  IF v_pct < 0 OR v_pct > 100 THEN RAISE EXCEPTION 'Commission must be from 0 to 100 percent'; END IF;
  IF v_fee < 0 THEN RAISE EXCEPTION 'The fee per order can''t be negative'; END IF;
  IF p_id IS NULL THEN
    IF v_platform NOT IN ('amazon', 'daraz', 'noon', 'foodpanda', 'ubereats', 'talabat', 'other') THEN RAISE EXCEPTION 'Choose a platform'; END IF;
    IF v_name = '' THEN v_name := commerce.ch_label(v_platform); END IF;
    INSERT INTO commerce.sales_channels (tenant_id, platform, kind, name, commission_pct, fee_per_order, acting_user)
      VALUES (p_tenant, v_platform, CASE WHEN v_platform IN ('foodpanda', 'ubereats', 'talabat') THEN 'food'
        WHEN v_platform = 'other' AND p_data->>'kind' = 'food' THEN 'food' ELSE 'marketplace' END,
        left(v_name, 80), v_pct, v_fee, auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.sales_channels SET name = CASE WHEN v_name = '' THEN name ELSE left(v_name, 80) END,
      commission_pct = v_pct, fee_per_order = v_fee,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Channel not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- A new token stops the old webhook address working; orders then arrive as the person who rotated it
CREATE FUNCTION commerce.rotate_channel_token(p_tenant UUID, p_id UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT;
BEGIN
  PERFORM commerce.ch_require_admin(p_tenant);
  UPDATE commerce.sales_channels SET inbound_token = encode(extensions.gen_random_bytes(24), 'hex'), acting_user = auth.uid()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING inbound_token INTO v;
  IF v IS NULL THEN RAISE EXCEPTION 'Channel not found'; END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION commerce.import_channel_orders(p_tenant UUID, p_channel UUID, p_orders JSONB, p_source TEXT DEFAULT 'csv')
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.sales_channels;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.sales_channels WHERE id = p_channel AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Channel not found'; END IF;
  RETURN commerce.ch_ingest(c, p_orders, CASE WHEN p_source = 'manual' THEN 'manual' ELSE 'csv' END);
END;
$$;

CREATE FUNCTION commerce.retry_channel_order(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.channel_orders; c commerce.sales_channels;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.channel_orders WHERE id = p_id AND tenant_id = p_tenant AND status = 'failed';
  IF NOT FOUND THEN RAISE EXCEPTION 'That order isn''t waiting to be retried'; END IF;
  SELECT * INTO c FROM commerce.sales_channels WHERE id = o.channel_id;
  RETURN commerce.ch_ingest(c, jsonb_build_array(o.raw), o.source);
END;
$$;

CREATE FUNCTION commerce.save_channel_listing(p_tenant UUID, p_channel UUID, p_item UUID, p_sku TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v UUID; v_sku TEXT := btrim(coalesce(p_sku, ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.sales_channels WHERE id = p_channel AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Channel not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_sku = '' THEN
    DELETE FROM commerce.channel_listings WHERE channel_id = p_channel AND item_id = p_item;
    RETURN NULL;
  END IF;
  IF char_length(v_sku) > 80 THEN RAISE EXCEPTION 'Keep the platform SKU under 80 characters'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.channel_listings WHERE channel_id = p_channel AND external_sku = v_sku AND item_id <> p_item) THEN
    RAISE EXCEPTION 'That SKU is already linked to another item on this channel';
  END IF;
  INSERT INTO commerce.channel_listings (tenant_id, channel_id, item_id, external_sku) VALUES (p_tenant, p_channel, p_item, v_sku)
    ON CONFLICT (channel_id, item_id) DO UPDATE SET external_sku = EXCLUDED.external_sku RETURNING id INTO v;
  -- Queue the current stock so the platform starts in step
  INSERT INTO commerce.stock_push_queue (tenant_id, channel_id, listing_id, quantity)
    SELECT p_tenant, p_channel, v, greatest(quantity, 0) FROM inventory.items WHERE id = p_item
    ON CONFLICT (listing_id) WHERE status = 'pending' DO UPDATE SET quantity = EXCLUDED.quantity, queued_at = now();
  RETURN v;
END;
$$;

CREATE FUNCTION commerce.channel_stock(p_tenant UUID, p_channel UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'quantity', i.quantity,
        'external_sku', l.external_sku) ORDER BY l.external_sku NULLS LAST, i.name)
      FROM inventory.items i LEFT JOIN commerce.channel_listings l ON l.item_id = i.id AND l.channel_id = p_channel
      WHERE i.tenant_id = p_tenant), '[]'),
    'queue', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'external_sku', l.external_sku, 'name', i.name, 'quantity', q.quantity,
        'status', q.status, 'queued_at', q.queued_at, 'sent_at', q.sent_at) ORDER BY q.queued_at DESC)
      FROM (SELECT * FROM commerce.stock_push_queue WHERE tenant_id = p_tenant AND channel_id = p_channel ORDER BY queued_at DESC LIMIT 300) q
      JOIN commerce.channel_listings l ON l.id = q.listing_id JOIN inventory.items i ON i.id = l.item_id), '[]'));
END;
$$;

-- After the stock file is uploaded to the seller centre, mark those rows sent
CREATE FUNCTION commerce.mark_stock_pushed(p_tenant UUID, p_channel UUID, p_ids UUID[])
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE commerce.stock_push_queue SET status = 'sent', sent_at = now(), sent_how = 'file'
    WHERE tenant_id = p_tenant AND channel_id = p_channel AND status = 'pending' AND id = ANY (p_ids);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- Money the channel paid out to the bank clears what it owed
CREATE FUNCTION commerce.record_channel_payout(p_tenant UUID, p_channel UUID, p_amount NUMERIC, p_account UUID, p_date DATE, p_reference TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.sales_channels; v_amt NUMERIC := round(coalesce(p_amount, 0), 2); v_entry UUID; v UUID;
BEGIN
  PERFORM commerce.ch_require_admin(p_tenant);
  SELECT * INTO c FROM commerce.sales_channels WHERE id = p_channel AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Channel not found'; END IF;
  IF v_amt <= 0 THEN RAISE EXCEPTION 'Enter the amount paid out'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active AND code <> '1280') THEN
    RAISE EXCEPTION 'Choose the bank account the money arrived in';
  END IF;
  v_entry := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), c.name || ' payout' || coalesce(' ' || nullif(btrim(p_reference), ''), ''), 'manual', NULL, NULL,
    jsonb_build_array(jsonb_build_object('account_id', p_account, 'debit', v_amt),
      jsonb_build_object('account_id', commerce.ch_account(p_tenant, '1280', 'Marketplace Clearing', 'asset', true), 'credit', v_amt)));
  INSERT INTO commerce.channel_payouts (tenant_id, channel_id, amount, paid_on, reference, entry_id, created_by)
    VALUES (p_tenant, p_channel, v_amt, coalesce(p_date, current_date), left(nullif(btrim(p_reference), ''), 80), v_entry, auth.uid()) RETURNING id INTO v;
  RETURN v;
END;
$$;

-- ---------- channels: webhook (anon key + secret token) ----------
CREATE FUNCTION marketing.channel_inbound(p_token TEXT, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.sales_channels; v_orders JSONB; r JSONB;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Unknown channel' USING ERRCODE = '28000'; END IF;
  SELECT * INTO c FROM commerce.sales_channels WHERE inbound_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown channel' USING ERRCODE = '28000'; END IF;
  -- The person who connected the channel must still be an owner or admin
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = c.tenant_id AND user_id = c.acting_user AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'This channel needs reconnecting by an owner or admin' USING ERRCODE = '28000';
  END IF;
  v_orders := CASE WHEN jsonb_typeof(p_payload->'orders') = 'array' THEN p_payload->'orders'
    WHEN jsonb_typeof(p_payload) = 'array' THEN p_payload ELSE jsonb_build_array(p_payload) END;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c.acting_user, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', c.acting_user::text, true);
  r := commerce.ch_ingest(c, v_orders, 'webhook');
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN r - 'results' || jsonb_build_object('results', (SELECT jsonb_agg(x - 'order_id') FROM jsonb_array_elements(r->'results') x));
END;
$$;

-- ---------- couriers and labels ----------
CREATE FUNCTION commerce.courier_data(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'shop_name', coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'Shop'),
    'couriers', coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.name) FROM commerce.couriers c WHERE c.tenant_id = p_tenant), '[]'),
    'shipments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'awb', s.awb, 'courier_id', s.courier_id, 'courier', c.name,
        'cod_amount', s.cod_amount, 'weight_kg', s.weight_kg, 'pieces', s.pieces, 'status', s.status, 'remitted', s.remitted,
        'courier_fee', s.courier_fee, 'created_at', s.created_at, 'delivered_at', s.delivered_at,
        'order_id', o.id, 'number', o.number, 'customer_name', o.customer_name, 'phone', o.phone, 'address_line1', o.address_line1,
        'address_line2', o.address_line2, 'city', o.city, 'postcode', o.postcode, 'country', o.country, 'total', o.total,
        'items', (SELECT string_agg(l.quantity || ' x ' || l.name, ', ' ORDER BY l.position) FROM commerce.order_lines l WHERE l.order_id = o.id))
        ORDER BY s.created_at DESC)
      FROM (SELECT * FROM commerce.shipments WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) s
      JOIN commerce.couriers c ON c.id = s.courier_id JOIN commerce.orders o ON o.id = s.order_id), '[]'),
    'to_ship', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'number', o.number, 'customer_name', o.customer_name, 'city', o.city,
        'payment_method', o.payment_method, 'total', o.total,
        'balance', coalesce((SELECT i.amount - i.amount_paid - i.amount_credited FROM accounting.invoices i WHERE i.id = o.invoice_id), 0))
        ORDER BY o.number DESC)
      FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.status IN ('new', 'paid', 'packed')
        AND NOT EXISTS (SELECT 1 FROM commerce.shipments s WHERE s.order_id = o.id AND s.status IN ('booked', 'delivered'))), '[]'),
    'remittances', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'courier', c.name, 'reference', r.reference, 'remit_date', r.remit_date,
        'status', r.status, 'lines', (SELECT count(*) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id),
        'paid', (SELECT coalesce(sum(paid), 0) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id),
        'problems', (SELECT count(*) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id AND x.flag <> 'ok')) ORDER BY r.created_at DESC)
      FROM commerce.cod_remittances r JOIN commerce.couriers c ON c.id = r.courier_id WHERE r.tenant_id = p_tenant), '[]'),
    'cod_outstanding', (SELECT coalesce(sum(cod_amount - remitted - courier_fee), 0) FROM commerce.shipments
      WHERE tenant_id = p_tenant AND status = 'delivered' AND cod_amount > 0));
END;
$$;

CREATE FUNCTION commerce.save_courier(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v UUID; v_name TEXT := btrim(coalesce(p_data->>'name', '')); v_prefix TEXT := upper(coalesce(nullif(btrim(p_data->>'awb_prefix'), ''), 'AWB'));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Enter the courier''s name'; END IF;
  IF v_prefix !~ '^[A-Z0-9]{1,8}$' THEN RAISE EXCEPTION 'The tracking prefix can be up to 8 letters or numbers'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.couriers (tenant_id, name, account_number, awb_prefix) VALUES (p_tenant, v_name, left(nullif(btrim(p_data->>'account_number'), ''), 60), v_prefix)
      ON CONFLICT (tenant_id, name) DO NOTHING RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'You already have a courier called %', v_name; END IF;
  ELSE
    UPDATE commerce.couriers SET name = v_name, account_number = left(nullif(btrim(p_data->>'account_number'), ''), 60), awb_prefix = v_prefix,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Courier not found'; END IF;
  END IF;
  RETURN v;
END;
$$;

-- Books a shipment. The AWB is the courier's if typed in, otherwise one is numbered here.
-- COD is what is still owed on a pay-on-delivery order.
CREATE FUNCTION commerce.book_shipment(p_tenant UUID, p_order UUID, p_courier UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o commerce.orders; c commerce.couriers; v_awb TEXT := upper(btrim(coalesce(p_data->>'awb', '')));
  v_cod NUMERIC; v_balance NUMERIC; v_id UUID; v_pieces INT := coalesce(commerce.to_int(p_data->'pieces', 'pieces'), 1);
  v_weight NUMERIC := commerce.to_num(p_data->'weight_kg', 'weight');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF o.status IN ('cancelled', 'refunded', 'shipped') THEN RAISE EXCEPTION 'This order is % already', o.status; END IF;
  SELECT * INTO c FROM commerce.couriers WHERE id = p_courier AND tenant_id = p_tenant AND is_active FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a courier'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.shipments WHERE order_id = p_order AND status IN ('booked', 'delivered')) THEN RAISE EXCEPTION 'This order already has a label'; END IF;
  IF v_pieces < 1 OR v_pieces > 99 THEN RAISE EXCEPTION 'Pieces must be from 1 to 99'; END IF;
  IF v_weight IS NOT NULL AND v_weight < 0 THEN RAISE EXCEPTION 'Weight can''t be negative'; END IF;
  IF v_awb = '' THEN
    v_awb := c.awb_prefix || c.next_awb;
    UPDATE commerce.couriers SET next_awb = next_awb + 1 WHERE id = c.id;
  ELSIF v_awb !~ '^[A-Z0-9-]{3,40}$' THEN RAISE EXCEPTION 'Tracking numbers use letters, numbers and dashes';
  END IF;
  SELECT i.amount - i.amount_paid - i.amount_credited INTO v_balance FROM accounting.invoices i WHERE i.id = o.invoice_id;
  v_cod := CASE WHEN o.payment_method = 'pay_on_delivery' THEN greatest(coalesce(v_balance, 0), 0) ELSE 0 END;
  INSERT INTO commerce.shipments (tenant_id, order_id, courier_id, awb, cod_amount, weight_kg, pieces, created_by)
    VALUES (p_tenant, p_order, c.id, v_awb, v_cod, v_weight, v_pieces, auth.uid()) RETURNING id INTO v_id;
  UPDATE commerce.orders SET status = 'shipped', shipped_at = now(), tracking = left(c.name || ' ' || v_awb, 200) WHERE id = p_order;
  RETURN jsonb_build_object('id', v_id, 'awb', v_awb, 'cod_amount', v_cod);
END;
$$;

-- Delivered: the courier now holds the cash, so the invoice is settled into Courier COD Clearing
CREATE FUNCTION commerce.ch_collect(p_tenant UUID, p_shipment UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.shipments; o commerce.orders; inv accounting.invoices; v_pay UUID; v_due NUMERIC;
BEGIN
  SELECT * INTO s FROM commerce.shipments WHERE id = p_shipment AND tenant_id = p_tenant FOR UPDATE;
  IF s.status <> 'booked' THEN RETURN; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = s.order_id;
  IF s.cod_amount > 0 AND o.invoice_id IS NOT NULL THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id;
    v_due := least(s.cod_amount, inv.amount - inv.amount_paid - inv.amount_credited);
    IF v_due > 0 THEN
      v_pay := accounting.record_payment(p_tenant, inv.id, NULL, commerce.ch_account(p_tenant, '1270', 'Courier COD Clearing', 'asset', true),
        current_date, v_due, 'Cash on delivery ' || s.awb, commerce.pay_rate(p_tenant, inv));
      INSERT INTO commerce.order_payments (tenant_id, order_id, method, amount, payment_id, reference, created_by)
        VALUES (p_tenant, o.id, 'cash', v_due, v_pay, 'Collected by courier, AWB ' || s.awb, auth.uid());
      UPDATE commerce.orders SET paid_amount = paid_amount + v_due, paid_at = coalesce(paid_at, now()) WHERE id = o.id;
    END IF;
  END IF;
  UPDATE commerce.shipments SET status = 'delivered', delivered_at = now(), collected_payment_id = v_pay WHERE id = s.id;
END;
$$;

CREATE FUNCTION commerce.shipment_action(p_tenant UUID, p_id UUID, p_action TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.shipments;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM commerce.shipments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipment not found'; END IF;
  IF s.status <> 'booked' THEN RAISE EXCEPTION 'Only a booked shipment can change'; END IF;
  IF p_action = 'delivered' THEN
    PERFORM commerce.ch_collect(p_tenant, p_id);
  ELSIF p_action IN ('returned', 'cancelled') THEN
    UPDATE commerce.shipments SET status = p_action WHERE id = p_id;
    UPDATE commerce.orders SET status = CASE WHEN paid_at IS NULL THEN 'new' ELSE 'paid' END, shipped_at = NULL WHERE id = s.order_id AND status = 'shipped';
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
END;
$$;

-- ---------- COD remittance matching ----------
-- p_lines: [{awb, paid, fee}] from the courier's remittance file. Saves a draft with each line flagged.
CREATE FUNCTION commerce.import_cod_remittance(p_tenant UUID, p_courier UUID, p_reference TEXT, p_date DATE, p_lines JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID; l JSONB; v_awb TEXT; v_paid NUMERIC; v_fee NUMERIC; sh commerce.shipments; v_flag TEXT; v_seen TEXT[] := '{}';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.couriers WHERE id = p_courier AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a courier'; END IF;
  IF btrim(coalesce(p_reference, '')) = '' THEN RAISE EXCEPTION 'Enter the remittance reference'; END IF;
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 OR jsonb_array_length(p_lines) > 2000 THEN
    RAISE EXCEPTION 'The file has no lines we can read';
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.cod_remittances WHERE courier_id = p_courier AND reference = btrim(p_reference)) THEN
    RAISE EXCEPTION 'Remittance % is already here', btrim(p_reference);
  END IF;
  INSERT INTO commerce.cod_remittances (tenant_id, courier_id, reference, remit_date, created_by)
    VALUES (p_tenant, p_courier, left(btrim(p_reference), 80), coalesce(p_date, current_date), auth.uid()) RETURNING id INTO v_id;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    v_awb := upper(btrim(coalesce(l->>'awb', '')));
    IF v_awb = '' THEN CONTINUE; END IF;
    v_paid := round(coalesce(commerce.to_num(l->'paid', 'amount paid'), 0), 2);
    v_fee := round(coalesce(commerce.to_num(l->'fee', 'courier fee'), 0), 2);
    IF v_paid < 0 OR v_fee < 0 THEN RAISE EXCEPTION 'AWB %: amounts can''t be negative', v_awb; END IF;
    SELECT * INTO sh FROM commerce.shipments WHERE tenant_id = p_tenant AND courier_id = p_courier AND awb = v_awb;
    v_flag := CASE
      WHEN v_awb = ANY (v_seen) THEN 'duplicate'
      WHEN sh.id IS NULL THEN 'unknown'
      WHEN sh.status IN ('returned', 'cancelled') THEN 'returned'
      WHEN sh.remittance_id IS NOT NULL THEN 'already_paid'
      WHEN v_paid + v_fee < sh.cod_amount THEN 'short'
      WHEN v_paid + v_fee > sh.cod_amount THEN 'over'
      ELSE 'ok' END;
    v_seen := v_seen || v_awb;
    INSERT INTO commerce.cod_remittance_lines (tenant_id, remittance_id, awb, paid, fee, shipment_id, expected, flag)
      VALUES (p_tenant, v_id, left(v_awb, 40), v_paid, v_fee, sh.id, sh.cod_amount, v_flag);
  END LOOP;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.cod_remittance(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN (SELECT jsonb_build_object('remittance', to_jsonb(r), 'courier', c.name,
      'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'awb', x.awb, 'paid', x.paid, 'fee', x.fee, 'expected', x.expected,
        'flag', x.flag, 'number', o.number, 'customer_name', o.customer_name) ORDER BY x.flag <> 'ok' DESC, x.awb)
        FROM commerce.cod_remittance_lines x LEFT JOIN commerce.shipments s ON s.id = x.shipment_id LEFT JOIN commerce.orders o ON o.id = s.order_id
        WHERE x.remittance_id = r.id), '[]'))
    FROM commerce.cod_remittances r JOIN commerce.couriers c ON c.id = r.courier_id WHERE r.id = p_id AND r.tenant_id = p_tenant);
END;
$$;

-- Posts the matched (ok and short) lines: Dr bank (paid), Dr courier fees, Cr Courier COD Clearing.
-- A short line clears only what came in; the rest stays in clearing as money the courier still owes.
CREATE FUNCTION commerce.post_cod_remittance(p_tenant UUID, p_id UUID, p_account UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.cod_remittances; x RECORD; v_paid NUMERIC := 0; v_fee NUMERIC := 0; v_lines JSONB; v_entry UUID; v_clear UUID; v_count INT := 0;
BEGIN
  PERFORM commerce.ch_require_admin(p_tenant);
  SELECT * INTO r FROM commerce.cod_remittances WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Remittance not found'; END IF;
  IF r.status = 'posted' THEN RAISE EXCEPTION 'This remittance is already posted'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active AND code NOT IN ('1270', '1280')) THEN
    RAISE EXCEPTION 'Choose the bank account the courier paid into';
  END IF;
  v_clear := commerce.ch_account(p_tenant, '1270', 'Courier COD Clearing', 'asset', true);
  FOR x IN SELECT l.*, s.status AS s_status FROM commerce.cod_remittance_lines l JOIN commerce.shipments s ON s.id = l.shipment_id
    WHERE l.remittance_id = p_id AND l.flag IN ('ok', 'short') AND s.remittance_id IS NULL FOR UPDATE OF s
  LOOP
    -- A delivery the shop never marked is marked now, which settles its invoice into clearing
    IF x.s_status = 'booked' THEN PERFORM commerce.ch_collect(p_tenant, x.shipment_id); END IF;
    UPDATE commerce.shipments SET remitted = x.paid, courier_fee = x.fee, remittance_id = p_id WHERE id = x.shipment_id;
    v_paid := v_paid + x.paid; v_fee := v_fee + x.fee; v_count := v_count + 1;
  END LOOP;
  IF v_count = 0 THEN RAISE EXCEPTION 'No lines match a delivery to post'; END IF;
  v_lines := jsonb_build_array(jsonb_build_object('account_id', v_clear, 'credit', v_paid + v_fee));
  IF v_paid > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', p_account, 'debit', v_paid); END IF;
  IF v_fee > 0 THEN v_lines := v_lines || jsonb_build_object('account_id', commerce.ch_account(p_tenant, '6410', 'Courier Fees', 'expense', false), 'debit', v_fee); END IF;
  IF v_paid + v_fee > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, r.remit_date, 'COD remittance ' || r.reference, 'manual', NULL, NULL, v_lines);
  END IF;
  UPDATE commerce.cod_remittances SET status = 'posted', bank_account_id = p_account, entry_id = v_entry, posted_at = now() WHERE id = p_id;
  RETURN jsonb_build_object('posted', v_count, 'paid', v_paid, 'fees', v_fee,
    'shortfall', (SELECT coalesce(sum(expected - paid - fee), 0) FROM commerce.cod_remittance_lines WHERE remittance_id = p_id AND flag = 'short'));
END;
$$;

-- ---------- franchise royalties ----------
CREATE FUNCTION billing.franchise_data(p_tenant UUID, p_period DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_p DATE := date_trunc('month', coalesce(p_period, current_date))::date;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object('period', v_p, 'currency', accounting.base_currency(p_tenant),
    'franchisees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'customer_id', f.customer_id, 'name', c.name, 'email', c.email,
        'territory', f.territory, 'royalty_pct', f.royalty_pct, 'marketing_pct', f.marketing_pct, 'fixed_fee', f.fixed_fee,
        'fixed_fee_label', f.fixed_fee_label, 'due_days', f.due_days, 'starts_on', f.starts_on, 'ends_on', f.ends_on, 'is_active', f.is_active,
        'sales', fs.reported_sales, 'sales_note', fs.note,
        'invoice_id', ri.invoice_id, 'invoice_number', i.invoice_number, 'invoiced', ri.royalty + ri.marketing + ri.fixed_fee,
        'in_term', f.is_active AND f.starts_on <= (v_p + interval '1 month - 1 day')::date AND (f.ends_on IS NULL OR f.ends_on >= v_p))
        ORDER BY c.name)
      FROM billing.franchisees f JOIN accounting.customers c ON c.id = f.customer_id
      LEFT JOIN billing.franchise_sales fs ON fs.franchisee_id = f.id AND fs.period = v_p
      LEFT JOIN billing.royalty_invoices ri ON ri.franchisee_id = f.id AND ri.period = v_p
      LEFT JOIN accounting.invoices i ON i.id = ri.invoice_id
      WHERE f.tenant_id = p_tenant), '[]'),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers
      WHERE tenant_id = p_tenant AND is_active), '[]'));
END;
$$;

CREATE FUNCTION billing.save_franchisee(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v UUID; v_customer UUID;
  v_roy NUMERIC := coalesce(commerce.to_num(p_data->'royalty_pct', 'royalty'), 0);
  v_mkt NUMERIC := coalesce(commerce.to_num(p_data->'marketing_pct', 'marketing fee'), 0);
  v_fixed NUMERIC := round(coalesce(commerce.to_num(p_data->'fixed_fee', 'fixed fee'), 0), 2);
  v_due INT := coalesce(commerce.to_int(p_data->'due_days', 'days to pay'), 15);
  v_start DATE := nullif(p_data->>'starts_on', '')::date;
  v_end DATE := nullif(p_data->>'ends_on', '')::date;
BEGIN
  PERFORM commerce.ch_require_admin(p_tenant);
  IF v_roy < 0 OR v_roy > 100 OR v_mkt < 0 OR v_mkt > 100 THEN RAISE EXCEPTION 'Percentages must be from 0 to 100'; END IF;
  IF v_fixed < 0 THEN RAISE EXCEPTION 'The fixed fee can''t be negative'; END IF;
  IF v_roy = 0 AND v_mkt = 0 AND v_fixed = 0 THEN RAISE EXCEPTION 'Add a royalty, a marketing fee or a fixed fee'; END IF;
  IF v_due < 0 OR v_due > 120 THEN RAISE EXCEPTION 'Days to pay must be from 0 to 120'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Enter the agreement start date'; END IF;
  IF v_end IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF coalesce(p_data->>'customer_id', '') ~* '^[0-9a-f-]{36}$' THEN
    SELECT id INTO v_customer FROM accounting.customers WHERE id = (p_data->>'customer_id')::uuid AND tenant_id = p_tenant AND is_active;
  ELSIF btrim(coalesce(p_data->>'new_name', '')) <> '' AND p_id IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email) VALUES (p_tenant, left(btrim(p_data->>'new_name'), 120), nullif(btrim(p_data->>'new_email'), ''))
      RETURNING id INTO v_customer;
  END IF;
  IF p_id IS NULL THEN
    IF v_customer IS NULL THEN RAISE EXCEPTION 'Choose the franchisee'; END IF;
    INSERT INTO billing.franchisees (tenant_id, customer_id, territory, royalty_pct, marketing_pct, fixed_fee, fixed_fee_label, due_days, starts_on, ends_on)
      VALUES (p_tenant, v_customer, left(nullif(btrim(p_data->>'territory'), ''), 120), v_roy, v_mkt, v_fixed,
        coalesce(nullif(left(btrim(p_data->>'fixed_fee_label'), 80), ''), 'Monthly franchise fee'), v_due, v_start, v_end)
      ON CONFLICT (tenant_id, customer_id) DO NOTHING RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'That franchisee already has an agreement'; END IF;
  ELSE
    UPDATE billing.franchisees SET territory = left(nullif(btrim(p_data->>'territory'), ''), 120), royalty_pct = v_roy, marketing_pct = v_mkt,
      fixed_fee = v_fixed, fixed_fee_label = coalesce(nullif(left(btrim(p_data->>'fixed_fee_label'), 80), ''), 'Monthly franchise fee'),
      due_days = v_due, starts_on = v_start, ends_on = v_end, is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Agreement not found'; END IF;
  END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION billing.report_franchise_sales(p_tenant UUID, p_franchisee UUID, p_period DATE, p_sales NUMERIC, p_note TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_p DATE := date_trunc('month', p_period)::date; v_sales NUMERIC := round(p_sales, 2);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.franchisees WHERE id = p_franchisee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Agreement not found'; END IF;
  IF v_p IS NULL THEN RAISE EXCEPTION 'Choose the month'; END IF;
  IF v_sales IS NULL OR v_sales < 0 THEN RAISE EXCEPTION 'Enter the sales reported'; END IF;
  IF EXISTS (SELECT 1 FROM billing.royalty_invoices WHERE franchisee_id = p_franchisee AND period = v_p) THEN
    RAISE EXCEPTION 'This month is already invoiced. Raise a credit note or a new invoice for any change.';
  END IF;
  INSERT INTO billing.franchise_sales (tenant_id, franchisee_id, period, reported_sales, note, created_by)
    VALUES (p_tenant, p_franchisee, v_p, v_sales, left(nullif(btrim(p_note), ''), 300), auth.uid())
    ON CONFLICT (franchisee_id, period) DO UPDATE SET reported_sales = EXCLUDED.reported_sales, note = EXCLUDED.note, updated_at = now(), created_by = auth.uid();
END;
$$;

-- p_confirm false previews; true creates one real invoice per franchisee in term for the month.
-- Percent fees need that month's sales report; without one the franchisee is skipped and listed.
CREATE FUNCTION billing.run_royalties(p_tenant UUID, p_period DATE, p_confirm BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_p DATE := date_trunc('month', p_period)::date;
  v_end DATE;
  f RECORD;
  v_roy NUMERIC; v_mkt NUMERIC; v_lines JSONB; v_inv UUID; v_label TEXT;
  v_out JSONB := '[]'; v_made INT := 0; v_total NUMERIC := 0;
BEGIN
  IF p_confirm THEN PERFORM commerce.ch_require_admin(p_tenant); ELSE PERFORM commerce.require_reader(p_tenant); END IF;
  IF v_p IS NULL THEN RAISE EXCEPTION 'Choose the month'; END IF;
  IF v_p > date_trunc('month', current_date)::date THEN RAISE EXCEPTION 'You can''t bill a month that hasn''t started'; END IF;
  v_end := (v_p + interval '1 month - 1 day')::date;
  v_label := to_char(v_p, 'FMMonth YYYY');
  FOR f IN SELECT fr.*, c.name, fs.reported_sales,
      EXISTS (SELECT 1 FROM billing.royalty_invoices ri WHERE ri.franchisee_id = fr.id AND ri.period = v_p) AS done
    FROM billing.franchisees fr JOIN accounting.customers c ON c.id = fr.customer_id
    LEFT JOIN billing.franchise_sales fs ON fs.franchisee_id = fr.id AND fs.period = v_p
    WHERE fr.tenant_id = p_tenant AND fr.is_active AND fr.starts_on <= v_end AND (fr.ends_on IS NULL OR fr.ends_on >= v_p)
    ORDER BY c.name FOR UPDATE OF fr
  LOOP
    IF f.done THEN
      v_out := v_out || jsonb_build_object('name', f.name, 'result', 'already_invoiced');
      CONTINUE;
    END IF;
    IF (f.royalty_pct > 0 OR f.marketing_pct > 0) AND f.reported_sales IS NULL THEN
      v_out := v_out || jsonb_build_object('name', f.name, 'result', 'no_sales_report');
      CONTINUE;
    END IF;
    v_roy := round(coalesce(f.reported_sales, 0) * f.royalty_pct / 100, 2);
    v_mkt := round(coalesce(f.reported_sales, 0) * f.marketing_pct / 100, 2);
    v_lines := '[]';
    IF v_roy > 0 THEN v_lines := v_lines || jsonb_build_object('description', 'Royalty ' || f.royalty_pct || '% of ' || to_char(f.reported_sales, 'FM999999999990.00') || ' sales, ' || v_label, 'quantity', 1, 'unit_price', v_roy); END IF;
    IF v_mkt > 0 THEN v_lines := v_lines || jsonb_build_object('description', 'Marketing fund ' || f.marketing_pct || '% of sales, ' || v_label, 'quantity', 1, 'unit_price', v_mkt); END IF;
    IF f.fixed_fee > 0 THEN v_lines := v_lines || jsonb_build_object('description', f.fixed_fee_label || ', ' || v_label, 'quantity', 1, 'unit_price', f.fixed_fee); END IF;
    IF jsonb_array_length(v_lines) = 0 THEN
      v_out := v_out || jsonb_build_object('name', f.name, 'result', 'nothing_due', 'sales', f.reported_sales);
      CONTINUE;
    END IF;
    v_inv := NULL;
    IF p_confirm THEN
      v_inv := accounting.issue_invoice_from_lines(p_tenant, f.customer_id, least(current_date, v_end + 1), least(current_date, v_end + 1) + f.due_days,
        accounting.base_currency(p_tenant), NULL, NULL, v_lines, 'Franchise fees ' || v_label, true);
      INSERT INTO billing.royalty_invoices (tenant_id, franchisee_id, period, invoice_id, sales, royalty, marketing, fixed_fee, created_by)
        VALUES (p_tenant, f.id, v_p, v_inv, coalesce(f.reported_sales, 0), v_roy, v_mkt, f.fixed_fee, auth.uid());
      v_made := v_made + 1;
    END IF;
    v_total := v_total + v_roy + v_mkt + f.fixed_fee;
    v_out := v_out || jsonb_build_object('name', f.name, 'result', CASE WHEN p_confirm THEN 'invoiced' ELSE 'will_invoice' END,
      'sales', f.reported_sales, 'royalty', v_roy, 'marketing', v_mkt, 'fixed_fee', f.fixed_fee, 'total', v_roy + v_mkt + f.fixed_fee,
      'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = v_inv));
  END LOOP;
  RETURN jsonb_build_object('period', v_p, 'confirmed', p_confirm, 'invoices', v_made, 'total', v_total, 'rows', v_out);
END;
$$;

-- ---------- grants ----------
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'commerce.ch_require_admin(uuid)', 'commerce.ch_account(uuid,text,text,text,boolean)', 'commerce.ch_label(text)', 'commerce.ch_queue_stock()',
    'commerce.ch_create_order(commerce.sales_channels,jsonb,text)', 'commerce.ch_ingest(commerce.sales_channels,jsonb,text)', 'commerce.ch_collect(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'commerce.channels_data(uuid)', 'commerce.save_channel(uuid,uuid,jsonb)', 'commerce.rotate_channel_token(uuid,uuid)',
    'commerce.import_channel_orders(uuid,uuid,jsonb,text)', 'commerce.retry_channel_order(uuid,uuid)', 'commerce.save_channel_listing(uuid,uuid,uuid,text)',
    'commerce.channel_stock(uuid,uuid)', 'commerce.mark_stock_pushed(uuid,uuid,uuid[])', 'commerce.record_channel_payout(uuid,uuid,numeric,uuid,date,text)',
    'commerce.courier_data(uuid)', 'commerce.save_courier(uuid,uuid,jsonb)', 'commerce.book_shipment(uuid,uuid,uuid,jsonb)', 'commerce.shipment_action(uuid,uuid,text)',
    'commerce.import_cod_remittance(uuid,uuid,text,date,jsonb)', 'commerce.cod_remittance(uuid,uuid)', 'commerce.post_cod_remittance(uuid,uuid,uuid)',
    'billing.franchise_data(uuid,date)', 'billing.save_franchisee(uuid,uuid,jsonb)', 'billing.report_franchise_sales(uuid,uuid,date,numeric,text)',
    'billing.run_royalties(uuid,date,boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
-- The webhook is reached with the anon key and checks its own secret token
REVOKE ALL ON FUNCTION marketing.channel_inbound(TEXT, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.channel_inbound(TEXT, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
