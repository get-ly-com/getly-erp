-- Run after supabase-migration-062.
-- Shop: an online store and a till (point of sale), built on Inventory and Accounting.
-- * Products are inventory items. A company marks which ones are sold online and can add a photo
--   and a short description. Price and stock always come from the inventory item.
-- * Every order, online or at the till, becomes a normal invoice through
--   accounting.issue_invoice_from_lines. That invoice posts the sale, the tax and the cost of sales,
--   and takes the stock off the shelf, exactly as an invoice typed in Accounting would.
-- * The public checkout re-prices every line from the database, refuses a changed price, a changed
--   total or more than is in stock, and is rate limited per shop and per email address.
-- * Card payments online use the existing pay links (migration 049) when the company has set up
--   online payments. Demo companies never get a card option.
-- * Till sales are paid in cash, by card (recorded, no card reader) or both. Each cash or card
--   amount is recorded with accounting.record_payment. Loyalty points redeemed become a credit
--   note, so revenue and tax go down by the same share.
-- * The cash drawer works in shifts: open with a float, close with the counted cash. Any
--   difference is posted between the drawer's cash account and General Expenses (6000).
-- * Refunds use accounting.create_refund. Returned stock goes back to the main location at the
--   cost it left at, and the cost of sales is reversed (Dr 1400 Inventory, Cr 5000) as a
--   stock adjustment entry per returned line. The till over/short entry is a manual entry.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
CREATE TABLE commerce.settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  shop_name TEXT NOT NULL CHECK (char_length(btrim(shop_name)) BETWEEN 1 AND 120),
  slug TEXT NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  enabled BOOLEAN NOT NULL DEFAULT false,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  shipping_fee NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (shipping_fee >= 0 AND shipping_fee < 100000),
  free_shipping_over NUMERIC(12, 2) CHECK (free_shipping_over IS NULL OR (free_shipping_over > 0 AND free_shipping_over < 10000000)),
  tax_rate_id UUID REFERENCES accounting.tax_rates(id) ON DELETE SET NULL,
  about TEXT CHECK (char_length(about) <= 500),
  contact_email TEXT CHECK (contact_email IS NULL OR (contact_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND char_length(contact_email) <= 254)),
  pay_on_delivery BOOLEAN NOT NULL DEFAULT true,
  bank_transfer BOOLEAN NOT NULL DEFAULT false,
  bank_details TEXT CHECK (char_length(bank_details) <= 500),
  cash_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  card_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  bank_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  points_per_unit NUMERIC(8, 2) NOT NULL DEFAULT 0 CHECK (points_per_unit BETWEEN 0 AND 100),
  point_value NUMERIC(10, 4) NOT NULL DEFAULT 0.01 CHECK (point_value > 0 AND point_value <= 100),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE commerce.products (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  online BOOLEAN NOT NULL DEFAULT false,
  photo_url TEXT CHECK (photo_url IS NULL OR (photo_url ~ '^https://[^\s<>"'']+$' AND char_length(photo_url) <= 500)),
  description TEXT CHECK (char_length(description) <= 1000),
  tax_rate_id UUID REFERENCES accounting.tax_rates(id) ON DELETE SET NULL,
  no_tax BOOLEAN NOT NULL DEFAULT false,
  sort INT NOT NULL DEFAULT 0 CHECK (sort BETWEEN -10000 AND 10000),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, item_id)
);

CREATE TABLE commerce.shifts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  register TEXT NOT NULL DEFAULT 'Main register' CHECK (char_length(register) BETWEEN 1 AND 60),
  opened_by UUID,
  opened_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  opening_float NUMERIC(12, 2) NOT NULL CHECK (opening_float >= 0),
  closed_by UUID,
  closed_at TIMESTAMPTZ,
  counted_cash NUMERIC(12, 2),
  expected_cash NUMERIC(12, 2),
  over_short NUMERIC(12, 2),
  note TEXT CHECK (char_length(note) <= 500),
  entry_id UUID,
  UNIQUE (tenant_id, number)
);
CREATE UNIQUE INDEX idx_commerce_one_open_shift ON commerce.shifts (tenant_id) WHERE closed_at IS NULL;

CREATE TABLE commerce.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  channel TEXT NOT NULL CHECK (channel IN ('online', 'pos')),
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'paid', 'packed', 'shipped', 'cancelled', 'refunded')),
  payment_method TEXT NOT NULL CHECK (payment_method IN ('card_online', 'bank_transfer', 'pay_on_delivery', 'register')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  customer_name TEXT NOT NULL CHECK (char_length(customer_name) <= 120),
  email TEXT CHECK (char_length(email) <= 254),
  phone TEXT CHECK (char_length(phone) <= 40),
  address_line1 TEXT CHECK (char_length(address_line1) <= 200),
  address_line2 TEXT CHECK (char_length(address_line2) <= 200),
  city TEXT CHECK (char_length(city) <= 100),
  postcode TEXT CHECK (char_length(postcode) <= 20),
  country TEXT CHECK (char_length(country) <= 60),
  note TEXT CHECK (char_length(note) <= 500),
  currency TEXT NOT NULL,
  subtotal NUMERIC(14, 2) NOT NULL DEFAULT 0,
  discount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  shipping NUMERIC(14, 2) NOT NULL DEFAULT 0,
  tax NUMERIC(14, 2) NOT NULL DEFAULT 0,
  total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  points_redeemed INT NOT NULL DEFAULT 0 CHECK (points_redeemed >= 0),
  points_value NUMERIC(14, 2) NOT NULL DEFAULT 0,
  points_earned INT NOT NULL DEFAULT 0 CHECK (points_earned >= 0),
  paid_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  refunded NUMERIC(14, 2) NOT NULL DEFAULT 0,
  shipping_refunded BOOLEAN NOT NULL DEFAULT false,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  shift_id UUID REFERENCES commerce.shifts(id) ON DELETE SET NULL,
  tracking TEXT CHECK (char_length(tracking) <= 200),
  cancel_reason TEXT CHECK (char_length(cancel_reason) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  paid_at TIMESTAMPTZ,
  packed_at TIMESTAMPTZ,
  shipped_at TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_commerce_orders_tenant ON commerce.orders (tenant_id, created_at DESC);
CREATE INDEX idx_commerce_orders_email ON commerce.orders (tenant_id, lower(email), created_at DESC);

CREATE TABLE commerce.order_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  position INT NOT NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  name TEXT NOT NULL,
  sku TEXT,
  quantity INT NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC(14, 2) NOT NULL CHECK (unit_price >= 0),
  discount NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (discount >= 0),
  tax_rate_id UUID,
  tax_rate NUMERIC(8, 3) NOT NULL DEFAULT 0,
  net NUMERIC(14, 2) NOT NULL,
  tax NUMERIC(14, 2) NOT NULL,
  total NUMERIC(14, 2) NOT NULL,
  returned INT NOT NULL DEFAULT 0 CHECK (returned >= 0 AND returned <= quantity),
  refunded NUMERIC(14, 2) NOT NULL DEFAULT 0
);
CREATE INDEX idx_commerce_lines_order ON commerce.order_lines (order_id, position);
CREATE INDEX idx_commerce_lines_tenant ON commerce.order_lines (tenant_id, item_id);

CREATE TABLE commerce.order_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  shift_id UUID REFERENCES commerce.shifts(id) ON DELETE SET NULL,
  method TEXT NOT NULL CHECK (method IN ('cash', 'card', 'bank', 'online')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  tendered NUMERIC(14, 2),
  change NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (change >= 0),
  payment_id UUID REFERENCES accounting.payments(id) ON DELETE SET NULL,
  reference TEXT CHECK (char_length(reference) <= 200),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_commerce_payments_order ON commerce.order_payments (order_id);
CREATE INDEX idx_commerce_payments_shift ON commerce.order_payments (shift_id);

CREATE TABLE commerce.refunds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  shift_id UUID REFERENCES commerce.shifts(id) ON DELETE SET NULL,
  method TEXT NOT NULL CHECK (method IN ('cash', 'card', 'bank')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  restocked BOOLEAN NOT NULL DEFAULT false,
  stock_cost NUMERIC(14, 2) NOT NULL DEFAULT 0,
  lines JSONB NOT NULL DEFAULT '[]',
  shipping NUMERIC(14, 2) NOT NULL DEFAULT 0,
  reason TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 300),
  credit_note_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_commerce_refunds_order ON commerce.refunds (order_id);
CREATE INDEX idx_commerce_refunds_shift ON commerce.refunds (shift_id);

CREATE TABLE commerce.loyalty (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  points INT NOT NULL DEFAULT 0 CHECK (points >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, customer_id)
);

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['settings', 'products', 'shifts', 'orders', 'order_lines', 'order_payments', 'refunds', 'loyalty'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY tenant_rows ON commerce.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON commerce.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- Helpers (not callable from the API)
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.require_reader(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- A number from a JSON value, or NULL when it is empty. Anything else is a plain error.
CREATE FUNCTION commerce.to_num(p_value JSONB, p_label TEXT)
RETURNS NUMERIC
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v TEXT := btrim(p_value #>> '{}');
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) = 'null' OR v = '' THEN
    RETURN NULL;
  END IF;
  IF jsonb_typeof(p_value) NOT IN ('number', 'string') OR v !~ '^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)$' OR length(v) > 20 THEN
    RAISE EXCEPTION 'Enter a number for %', p_label;
  END IF;
  RETURN v::numeric;
END;
$$;

CREATE FUNCTION commerce.to_int(p_value JSONB, p_label TEXT)
RETURNS INT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v NUMERIC := commerce.to_num(p_value, p_label);
BEGIN
  IF v IS NULL THEN
    RETURN NULL;
  END IF;
  IF v <> trunc(v) OR abs(v) > 1000000000 THEN
    RAISE EXCEPTION 'Enter a whole number for %', p_label;
  END IF;
  RETURN v::int;
END;
$$;

CREATE FUNCTION commerce.clean(p_value TEXT, p_max INT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT nullif(left(regexp_replace(btrim(coalesce(p_value, '')), '\s+', ' ', 'g'), p_max), '');
$$;

-- The saved settings, or the defaults when the company hasn't saved any yet
CREATE FUNCTION commerce.settings_or_default(p_tenant UUID)
RETURNS commerce.settings
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    s.tenant_id := p_tenant;
    s.shop_name := coalesce(left(regexp_replace((SELECT name FROM public.tenants WHERE id = p_tenant), '\s*\(Demo\)$', ''), 120), 'Shop');
    s.enabled := false;
    s.currency := accounting.base_currency(p_tenant);
    s.shipping_fee := 0;
    s.pay_on_delivery := true;
    s.bank_transfer := false;
    s.points_per_unit := 0;
    s.point_value := 0.01;
  END IF;
  RETURN s;
END;
$$;

-- The cash or bank account a kind of payment goes into. Falls back to 1000 Cash.
CREATE FUNCTION commerce.account_for(p_tenant UUID, p_method TEXT)
RETURNS UUID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  v_id UUID;
BEGIN
  v_id := CASE p_method WHEN 'cash' THEN s.cash_account_id WHEN 'card' THEN s.card_account_id ELSE s.bank_account_id END;
  IF v_id IS NULL THEN
    SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = '1000';
  END IF;
  IF v_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM accounting.accounts WHERE id = v_id AND tenant_id = p_tenant AND is_cash AND is_active
  ) THEN
    RAISE EXCEPTION 'Choose the account % payments go into, in Shop settings',
      CASE p_method WHEN 'cash' THEN 'cash' WHEN 'card' THEN 'card' ELSE 'bank' END;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.next_number(p_tenant UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v INT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6400));
  SELECT coalesce(max(number), 1000) + 1 INTO v FROM commerce.orders WHERE tenant_id = p_tenant;
  RETURN v;
END;
$$;

-- The rate an invoice's payments and refunds use: none for the home currency, else the invoice's own
CREATE FUNCTION commerce.pay_rate(p_tenant UUID, p_invoice accounting.invoices)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN p_invoice.currency = accounting.base_currency(p_tenant) THEN NULL ELSE p_invoice.exchange_rate END;
$$;

-- Prices a cart from the database. Locks the items, checks stock and (online) refuses a price the
-- shopper didn't see. Returns the priced lines; tax is rounded per line exactly as the invoice does.
CREATE FUNCTION commerce.price_lines(p_tenant UUID, p_lines JSONB, p_online BOOLEAN)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  l JSONB;
  v_norm JSONB := '[]';
  v_out JSONB := '[]';
  v_item inventory.items;
  v_prod commerce.products;
  v_want RECORD;
  v_qty INT;
  v_disc NUMERIC;
  v_seen NUMERIC;
  v_price NUMERIC;
  v_tax_id UUID;
  v_rate NUMERIC;
  v_gross NUMERIC;
  v_tax NUMERIC;
BEGIN
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one product';
  END IF;
  IF jsonb_array_length(p_lines) > 50 THEN
    RAISE EXCEPTION 'An order can have up to 50 lines';
  END IF;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF jsonb_typeof(l) <> 'object' OR coalesce(l->>'item_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'A product in the cart is no longer available';
    END IF;
    v_qty := commerce.to_int(l->'quantity', 'quantity');
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 999 THEN
      RAISE EXCEPTION 'Choose a quantity from 1 to 999';
    END IF;
    v_norm := v_norm || jsonb_build_object('item_id', lower(l->>'item_id'), 'quantity', v_qty,
      'discount', CASE WHEN p_online THEN NULL ELSE l->'discount' END,
      'price', CASE WHEN p_online THEN l->'price' END);
  END LOOP;

  -- Locked in a fixed order so two checkouts can't wait on each other
  PERFORM 1 FROM inventory.items i
    WHERE i.tenant_id = p_tenant AND i.id IN (SELECT (x->>'item_id')::uuid FROM jsonb_array_elements(v_norm) x)
    ORDER BY i.id FOR UPDATE;

  FOR v_want IN
    SELECT (x->>'item_id')::uuid AS item_id, sum((x->>'quantity')::int) AS qty
    FROM jsonb_array_elements(v_norm) x GROUP BY 1
  LOOP
    SELECT * INTO v_item FROM inventory.items WHERE id = v_want.item_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'A product in the cart is no longer available';
    END IF;
    IF p_online AND NOT EXISTS (
      SELECT 1 FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = v_item.id AND p.online
    ) THEN
      RAISE EXCEPTION '% is no longer sold online. Please remove it from your cart.', v_item.name;
    END IF;
    IF v_item.quantity <= 0 THEN
      RAISE EXCEPTION 'Sorry, % is out of stock. Please remove it from your cart.', v_item.name;
    END IF;
    IF v_item.quantity < v_want.qty THEN
      RAISE EXCEPTION 'Only % of % left. Please lower the quantity.', v_item.quantity, v_item.name;
    END IF;
  END LOOP;

  FOR l IN SELECT * FROM jsonb_array_elements(v_norm) LOOP
    SELECT * INTO v_item FROM inventory.items WHERE id = (l->>'item_id')::uuid AND tenant_id = p_tenant;
    v_qty := (l->>'quantity')::int;
    v_price := round(coalesce(v_item.price, 0), 2);
    IF v_price < 0 THEN
      RAISE EXCEPTION '% has no price yet', v_item.name;
    END IF;

    IF p_online THEN
      v_seen := commerce.to_num(l->'price', 'price');
      IF v_seen IS NULL OR round(v_seen, 2) <> v_price THEN
        RAISE EXCEPTION 'The price of % is now % %. Please check your cart and try again.',
          v_item.name, s.currency, to_char(v_price, 'FM999999990.00');
      END IF;
      v_disc := 0;
    ELSE
      v_disc := round(coalesce(commerce.to_num(l->'discount', 'discount'), 0), 2);
      IF v_disc < 0 OR v_disc > round(v_qty * v_price, 2) THEN
        RAISE EXCEPTION 'The discount on % must be between 0 and the line price', v_item.name;
      END IF;
    END IF;

    SELECT * INTO v_prod FROM commerce.products WHERE tenant_id = p_tenant AND item_id = v_item.id;
    v_tax_id := CASE WHEN coalesce(v_prod.no_tax, false) THEN NULL ELSE coalesce(v_prod.tax_rate_id, s.tax_rate_id) END;
    v_rate := NULL;
    SELECT t.id, t.rate INTO v_tax_id, v_rate FROM accounting.tax_rates t
      WHERE t.id = v_tax_id AND t.tenant_id = p_tenant AND t.is_active;
    IF NOT FOUND THEN
      v_tax_id := NULL;
      v_rate := 0;
    END IF;

    v_gross := round(v_qty * v_price, 2);
    v_tax := round(v_gross * v_rate / 100, 2) - round(v_disc * v_rate / 100, 2);
    v_out := v_out || jsonb_build_object(
      'item_id', v_item.id, 'name', v_item.name, 'sku', v_item.sku, 'quantity', v_qty, 'unit_price', v_price,
      'discount', v_disc, 'tax_rate_id', v_tax_id, 'tax_rate', v_rate,
      'net', v_gross - v_disc, 'tax', v_tax, 'total', v_gross - v_disc + v_tax);
  END LOOP;
  RETURN v_out;
END;
$$;

-- The invoice lines for priced lines: each product, its discount as its own line, then shipping
CREATE FUNCTION commerce.invoice_lines(p_lines JSONB, p_shipping NUMERIC)
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(line ORDER BY n, k), '[]'::jsonb)
  FROM (
    SELECT n, 0 AS k, jsonb_build_object('item_id', l->>'item_id', 'description', l->>'name', 'quantity', (l->>'quantity')::int,
      'unit_price', (l->>'unit_price')::numeric, 'tax_rate_id', l->>'tax_rate_id') AS line
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n)
    UNION ALL
    SELECT n, 1, jsonb_build_object('description', 'Discount on ' || (l->>'name'), 'quantity', 1,
      'unit_price', -(l->>'discount')::numeric, 'tax_rate_id', l->>'tax_rate_id')
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n)
    WHERE (l->>'discount')::numeric > 0
    UNION ALL
    SELECT 100000, 0, jsonb_build_object('description', 'Shipping', 'quantity', 1, 'unit_price', p_shipping, 'tax_rate_id', NULL)
    WHERE coalesce(p_shipping, 0) > 0
  ) lines;
$$;

CREATE FUNCTION commerce.save_lines(p_tenant UUID, p_order UUID, p_lines JSONB)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO commerce.order_lines (tenant_id, order_id, position, item_id, name, sku, quantity, unit_price, discount,
      tax_rate_id, tax_rate, net, tax, total)
    SELECT p_tenant, p_order, n, (l->>'item_id')::uuid, l->>'name', l->>'sku', (l->>'quantity')::int, (l->>'unit_price')::numeric,
      (l->>'discount')::numeric, nullif(l->>'tax_rate_id', '')::uuid, (l->>'tax_rate')::numeric,
      (l->>'net')::numeric, (l->>'tax')::numeric, (l->>'total')::numeric
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n);
$$;

-- Finds the customer by email, or adds them
CREATE FUNCTION commerce.customer_for(p_tenant UUID, p_name TEXT, p_email TEXT, p_phone TEXT, p_address TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  SELECT id INTO v_id FROM accounting.customers
    WHERE tenant_id = p_tenant AND lower(email) = lower(p_email) AND is_active
    ORDER BY created_at LIMIT 1;
  IF v_id IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone, address)
      VALUES (p_tenant, p_name, p_email, p_phone, p_address) RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.walk_in_customer(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  SELECT id INTO v_id FROM accounting.customers
    WHERE tenant_id = p_tenant AND name = 'Walk-in customer' AND email IS NULL AND is_active
    ORDER BY created_at LIMIT 1;
  IF v_id IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name) VALUES (p_tenant, 'Walk-in customer') RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Adds points for money paid on an order, when the company runs a loyalty scheme
CREATE FUNCTION commerce.award_points(p_tenant UUID, p_order UUID, p_amount NUMERIC)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  o commerce.orders;
  v_points INT;
BEGIN
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND OR o.customer_id IS NULL OR s.points_per_unit <= 0 OR coalesce(p_amount, 0) <= 0 THEN
    RETURN 0;
  END IF;
  v_points := floor(p_amount * s.points_per_unit)::int;
  IF v_points <= 0 THEN
    RETURN 0;
  END IF;
  INSERT INTO commerce.loyalty (tenant_id, customer_id, points) VALUES (p_tenant, o.customer_id, v_points)
    ON CONFLICT (tenant_id, customer_id) DO UPDATE SET points = commerce.loyalty.points + v_points, updated_at = now();
  UPDATE commerce.orders SET points_earned = points_earned + v_points WHERE id = p_order;
  RETURN v_points;
END;
$$;

-- Online orders paid through their pay link (or recorded in Accounting) show as paid here too
CREATE FUNCTION commerce.sync_paid(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT o.id, i.id AS invoice_id, i.amount_paid,
      EXISTS (SELECT 1 FROM accounting.online_payments op WHERE op.invoice_id = i.id AND op.status = 'paid') AS online
    FROM commerce.orders o JOIN accounting.invoices i ON i.id = o.invoice_id AND i.tenant_id = o.tenant_id
    WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.paid_at IS NULL
      AND o.status IN ('new', 'packed', 'shipped') AND i.status = 'paid' AND i.amount_paid > 0
    FOR UPDATE OF o
  LOOP
    UPDATE commerce.orders SET paid_at = now(), paid_amount = r.amount_paid,
      status = CASE WHEN status = 'new' THEN 'paid' ELSE status END
      WHERE id = r.id;
    INSERT INTO commerce.order_payments (tenant_id, order_id, method, amount, reference)
      VALUES (p_tenant, r.id, CASE WHEN r.online THEN 'online' ELSE 'bank' END, r.amount_paid,
        CASE WHEN r.online THEN 'Paid online by card' ELSE 'Recorded in Accounting' END);
    PERFORM commerce.award_points(p_tenant, r.id, r.amount_paid);
  END LOOP;
END;
$$;

-- What went through the drawer in a shift
CREATE FUNCTION commerce.shift_summary(p_shift UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'id', sh.id, 'number', sh.number, 'register', sh.register, 'opened_at', sh.opened_at, 'closed_at', sh.closed_at,
    'opened_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = sh.opened_by),
    'closed_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = sh.closed_by),
    'opening_float', sh.opening_float, 'counted_cash', sh.counted_cash, 'over_short', sh.over_short, 'note', sh.note,
    'sales', (SELECT count(*) FROM commerce.orders o WHERE o.shift_id = sh.id AND o.channel = 'pos'),
    'sales_total', coalesce((SELECT sum(o.total) FROM commerce.orders o WHERE o.shift_id = sh.id AND o.channel = 'pos'), 0),
    'cash_in', p.cash_in, 'card_in', p.card_in, 'cash_out', r.cash_out, 'card_out', r.card_out,
    'expected_cash', coalesce(sh.expected_cash, sh.opening_float + p.cash_in - r.cash_out)
  )
  FROM commerce.shifts sh,
    LATERAL (SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0) AS cash_in,
                    coalesce(sum(amount) FILTER (WHERE method = 'card'), 0) AS card_in
             FROM commerce.order_payments WHERE shift_id = sh.id) p,
    LATERAL (SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0) AS cash_out,
                    coalesce(sum(amount) FILTER (WHERE method = 'card'), 0) AS card_out
             FROM commerce.refunds WHERE shift_id = sh.id) r
  WHERE sh.id = p_shift;
$$;

-- ---------------------------------------------------------------------------
-- Public storefront (no sign-in)
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.shop_info(p_slug TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    RAISE EXCEPTION 'This shop is not open right now';
  END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This shop is not open right now';
  END IF;

  RETURN json_build_object(
    'name', s.shop_name, 'slug', s.slug, 'about', s.about, 'contact_email', s.contact_email, 'currency', s.currency,
    'shipping_fee', s.shipping_fee, 'free_shipping_over', s.free_shipping_over,
    'payment', json_build_object(
      'card', accounting.online_payments_on(s.tenant_id) AND NOT demo.is_demo_tenant(s.tenant_id),
      'bank_transfer', s.bank_transfer, 'pay_on_delivery', s.pay_on_delivery),
    'demo', demo.is_demo_tenant(s.tenant_id),
    'products', coalesce((
      SELECT json_agg(json_build_object(
        'id', i.id, 'name', i.name, 'price', round(coalesce(i.price, 0), 2), 'unit', i.unit,
        'photo_url', p.photo_url, 'description', p.description,
        'available', greatest(least(i.quantity, 99), 0),
        'tax_rate', CASE WHEN p.no_tax THEN 0 ELSE coalesce(t.rate, 0) END
      ) ORDER BY p.sort, i.name)
      FROM commerce.products p
      JOIN inventory.items i ON i.id = p.item_id AND i.tenant_id = p.tenant_id
      LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = s.tenant_id AND t.is_active
      WHERE p.tenant_id = s.tenant_id AND p.online AND coalesce(i.price, 0) > 0
    ), '[]'::json)
  );
END;
$$;

CREATE FUNCTION commerce.shop_checkout(p_slug TEXT, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
  v_tenant UUID;
  v_name TEXT := commerce.clean(p_data->>'name', 121);
  v_email TEXT := lower(commerce.clean(p_data->>'email', 255));
  v_phone TEXT := commerce.clean(p_data->>'phone', 41);
  v_line1 TEXT := commerce.clean(p_data->>'address_line1', 201);
  v_line2 TEXT := commerce.clean(p_data->>'address_line2', 201);
  v_city TEXT := commerce.clean(p_data->>'city', 101);
  v_postcode TEXT := commerce.clean(p_data->>'postcode', 21);
  v_country TEXT := commerce.clean(p_data->>'country', 61);
  v_note TEXT := commerce.clean(p_data->>'note', 501);
  v_method TEXT := coalesce(p_data->>'payment_method', '');
  v_card BOOLEAN;
  v_lines JSONB;
  v_subtotal NUMERIC;
  v_tax NUMERIC;
  v_shipping NUMERIC;
  v_total NUMERIC;
  v_expected NUMERIC;
  v_customer UUID;
  v_number INT;
  v_order UUID;
  v_invoice UUID;
  inv accounting.invoices;
  v_token TEXT;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN
    RAISE EXCEPTION 'Something went wrong. Please try again.';
  END IF;
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    RAISE EXCEPTION 'This shop is not open right now';
  END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This shop is not open right now';
  END IF;
  v_tenant := s.tenant_id;

  -- A hidden field people never see; only bots fill it in
  IF coalesce(btrim(p_data->>'website'), '') <> '' THEN
    RAISE EXCEPTION 'Something went wrong. Please try again.';
  END IF;

  IF v_name IS NULL OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Enter your name (up to 120 characters)'; END IF;
  IF v_email IS NULL OR char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF char_length(v_phone) > 40 THEN RAISE EXCEPTION 'Enter a phone number up to 40 characters'; END IF;
  IF v_line1 IS NULL OR char_length(v_line1) > 200 OR char_length(v_line2) > 200 THEN RAISE EXCEPTION 'Enter your street address'; END IF;
  IF v_city IS NULL OR char_length(v_city) > 100 THEN RAISE EXCEPTION 'Enter your town or city'; END IF;
  IF char_length(v_postcode) > 20 THEN RAISE EXCEPTION 'Enter a postcode up to 20 characters'; END IF;
  IF char_length(v_country) > 60 THEN RAISE EXCEPTION 'Enter a country up to 60 characters'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;

  v_card := accounting.online_payments_on(v_tenant) AND NOT demo.is_demo_tenant(v_tenant);
  IF NOT ((v_method = 'card_online' AND v_card) OR (v_method = 'bank_transfer' AND s.bank_transfer)
          OR (v_method = 'pay_on_delivery' AND s.pay_on_delivery)) THEN
    RAISE EXCEPTION 'Choose how you would like to pay';
  END IF;

  -- Rate limits: per shop and per email address
  IF (SELECT count(*) FROM commerce.orders WHERE tenant_id = v_tenant AND channel = 'online' AND created_at > now() - interval '1 hour') >= 60 THEN
    RAISE EXCEPTION 'This shop is taking a lot of orders right now. Please try again in a few minutes.';
  END IF;
  IF (SELECT count(*) FROM commerce.orders WHERE tenant_id = v_tenant AND lower(email) = v_email AND created_at > now() - interval '10 minutes') >= 3 THEN
    RAISE EXCEPTION 'You have just placed a few orders. Please wait a few minutes before you place another.';
  END IF;

  v_lines := commerce.price_lines(v_tenant, p_data->'lines', true);
  SELECT sum((l->>'net')::numeric), sum((l->>'tax')::numeric) INTO v_subtotal, v_tax FROM jsonb_array_elements(v_lines) l;
  v_shipping := CASE WHEN s.free_shipping_over IS NOT NULL AND v_subtotal >= s.free_shipping_over THEN 0 ELSE s.shipping_fee END;
  v_total := v_subtotal + v_tax + v_shipping;

  v_expected := commerce.to_num(p_data->'expected_total', 'the total');
  IF v_expected IS NULL OR round(v_expected, 2) <> v_total THEN
    RAISE EXCEPTION 'Your total is now % %. Please check your cart and try again.', s.currency, to_char(v_total, 'FM999999990.00');
  END IF;

  v_customer := commerce.customer_for(v_tenant, v_name, v_email, v_phone,
    concat_ws(', ', v_line1, v_line2, v_city, v_postcode, v_country));
  v_number := commerce.next_number(v_tenant);

  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone,
      address_line1, address_line2, city, postcode, country, note, currency, subtotal, discount, shipping, tax, total)
    VALUES (v_tenant, v_number, 'online', 'new', v_method, v_customer, v_name, v_email, v_phone,
      v_line1, v_line2, v_city, v_postcode, v_country, v_note, s.currency, v_subtotal, 0, v_shipping, v_tax, v_total)
    RETURNING id INTO v_order;
  PERFORM commerce.save_lines(v_tenant, v_order, v_lines);

  -- The invoice posts the sale and takes the stock
  v_invoice := accounting.issue_invoice_from_lines(v_tenant, v_customer, current_date,
    current_date + CASE WHEN v_method = 'card_online' THEN 0 ELSE 14 END, s.currency, NULL, NULL,
    commerce.invoice_lines(v_lines, v_shipping), 'Online order #' || v_number, true);
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_invoice;
  IF inv.amount <> v_total THEN
    RAISE EXCEPTION 'The order total did not add up. Please try again.';
  END IF;
  UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;

  IF v_method = 'card_online' THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token, created_by)
      VALUES (v_tenant, v_invoice, encode(extensions.gen_random_bytes(32), 'hex'), NULL)
      ON CONFLICT (invoice_id) DO NOTHING;
    SELECT token INTO v_token FROM accounting.payment_links WHERE invoice_id = v_invoice;
  END IF;

  RETURN json_build_object(
    'number', v_number, 'currency', s.currency, 'subtotal', v_subtotal, 'shipping', v_shipping, 'tax', v_tax, 'total', v_total,
    'payment_method', v_method, 'pay_token', v_token, 'email', v_email,
    'bank_details', CASE WHEN v_method = 'bank_transfer' THEN s.bank_details END,
    'lines', (SELECT json_agg(json_build_object('name', l->>'name', 'quantity', (l->>'quantity')::int, 'total', (l->>'total')::numeric))
              FROM jsonb_array_elements(v_lines) l)
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- Settings and products
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.get_settings(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN json_build_object(
    'saved', EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant),
    'settings', to_json(s),
    'suggested_slug', coalesce(s.slug, left(trim(BOTH '-' FROM regexp_replace(lower(s.shop_name), '[^a-z0-9]+', '-', 'g')), 40)),
    'base_currency', accounting.base_currency(p_tenant),
    'online_payments', accounting.online_payments_on(p_tenant),
    'demo', demo.is_demo_tenant(p_tenant),
    'tax_rates', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'rate', rate) ORDER BY name)
      FROM accounting.tax_rates WHERE tenant_id = p_tenant AND is_active), '[]'::json),
    'accounts', coalesce((SELECT json_agg(json_build_object('id', id, 'code', code, 'name', name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::json)
  );
END;
$$;

CREATE FUNCTION commerce.save_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := commerce.clean(p_data->>'shop_name', 121);
  v_slug TEXT := lower(btrim(coalesce(p_data->>'slug', '')));
  v_currency TEXT := upper(btrim(coalesce(p_data->>'currency', '')));
  v_fee NUMERIC := coalesce(commerce.to_num(p_data->'shipping_fee', 'the shipping fee'), 0);
  v_free NUMERIC := commerce.to_num(p_data->'free_shipping_over', 'free shipping');
  v_tax UUID := CASE WHEN coalesce(p_data->>'tax_rate_id', '') ~* '^[0-9a-f-]{36}$' THEN (p_data->>'tax_rate_id')::uuid END;
  v_email TEXT := commerce.clean(p_data->>'contact_email', 255);
  v_ppu NUMERIC := coalesce(commerce.to_num(p_data->'points_per_unit', 'points'), 0);
  v_pv NUMERIC := coalesce(commerce.to_num(p_data->'point_value', 'point value'), 0.01);
  v_acc UUID;
  k TEXT;
  v_ids UUID[] := ARRAY[]::UUID[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name IS NULL OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Enter a shop name (up to 120 characters)'; END IF;
  IF v_slug !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    RAISE EXCEPTION 'The web address needs 3 to 40 lowercase letters, numbers or dashes, and can''t start or end with a dash';
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.settings WHERE slug = v_slug AND tenant_id <> p_tenant) THEN
    RAISE EXCEPTION 'That web address is taken. Try another one.';
  END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code'; END IF;
  IF v_currency <> accounting.base_currency(p_tenant) AND NOT EXISTS (
    SELECT 1 FROM accounting.exchange_rates WHERE tenant_id = p_tenant AND currency = v_currency
  ) THEN
    RAISE EXCEPTION 'Add an exchange rate for % under Accounting, Currencies first', v_currency;
  END IF;
  IF v_fee < 0 OR v_fee >= 100000 THEN RAISE EXCEPTION 'Enter a shipping fee from 0 to 99,999'; END IF;
  IF v_free IS NOT NULL AND (v_free <= 0 OR v_free >= 10000000) THEN RAISE EXCEPTION 'Enter an amount above 0 for free shipping, or leave it empty'; END IF;
  IF v_tax IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = v_tax AND tenant_id = p_tenant AND is_active) THEN
    RAISE EXCEPTION 'Tax rate not found';
  END IF;
  IF v_email IS NOT NULL AND (char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Enter a valid contact email address';
  END IF;
  IF char_length(p_data->>'about') > 500 THEN RAISE EXCEPTION 'Keep the description under 500 characters'; END IF;
  IF char_length(p_data->>'bank_details') > 500 THEN RAISE EXCEPTION 'Keep the bank details under 500 characters'; END IF;
  IF coalesce((p_data->>'bank_transfer')::boolean, false) AND commerce.clean(p_data->>'bank_details', 500) IS NULL THEN
    RAISE EXCEPTION 'Add the bank details shoppers should pay into';
  END IF;
  IF v_ppu < 0 OR v_ppu > 100 THEN RAISE EXCEPTION 'Points per % must be from 0 to 100', v_currency; END IF;
  IF v_pv <= 0 OR v_pv > 100 THEN RAISE EXCEPTION 'Each point must be worth more than 0'; END IF;

  FOREACH k IN ARRAY ARRAY['cash_account_id', 'card_account_id', 'bank_account_id'] LOOP
    v_acc := CASE WHEN coalesce(p_data->>k, '') ~* '^[0-9a-f-]{36}$' THEN (p_data->>k)::uuid END;
    IF v_acc IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM accounting.accounts WHERE id = v_acc AND tenant_id = p_tenant AND is_cash AND is_active
    ) THEN
      RAISE EXCEPTION 'Choose a cash or bank account';
    END IF;
    v_ids := v_ids || v_acc;
  END LOOP;

  INSERT INTO commerce.settings (tenant_id, shop_name, slug, enabled, currency, shipping_fee, free_shipping_over, tax_rate_id,
      about, contact_email, pay_on_delivery, bank_transfer, bank_details, cash_account_id, card_account_id, bank_account_id,
      points_per_unit, point_value, updated_at)
    VALUES (p_tenant, v_name, v_slug, coalesce((p_data->>'enabled')::boolean, false), v_currency, round(v_fee, 2), round(v_free, 2), v_tax,
      commerce.clean(p_data->>'about', 500), v_email, coalesce((p_data->>'pay_on_delivery')::boolean, true),
      coalesce((p_data->>'bank_transfer')::boolean, false), nullif(btrim(coalesce(p_data->>'bank_details', '')), ''),
      v_ids[1], v_ids[2], v_ids[3], round(v_ppu, 2), round(v_pv, 4), now())
    ON CONFLICT (tenant_id) DO UPDATE SET
      shop_name = EXCLUDED.shop_name, slug = EXCLUDED.slug, enabled = EXCLUDED.enabled, currency = EXCLUDED.currency,
      shipping_fee = EXCLUDED.shipping_fee, free_shipping_over = EXCLUDED.free_shipping_over, tax_rate_id = EXCLUDED.tax_rate_id,
      about = EXCLUDED.about, contact_email = EXCLUDED.contact_email, pay_on_delivery = EXCLUDED.pay_on_delivery,
      bank_transfer = EXCLUDED.bank_transfer, bank_details = EXCLUDED.bank_details, cash_account_id = EXCLUDED.cash_account_id,
      card_account_id = EXCLUDED.card_account_id, bank_account_id = EXCLUDED.bank_account_id,
      points_per_unit = EXCLUDED.points_per_unit, point_value = EXCLUDED.point_value, updated_at = now();

  RETURN commerce.get_settings(p_tenant);
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'That web address is taken. Try another one.';
END;
$$;

CREATE FUNCTION commerce.list_products(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'item_id', i.id, 'name', i.name, 'sku', i.sku, 'barcode', i.barcode, 'unit', i.unit,
      'price', round(coalesce(i.price, 0), 2), 'quantity', i.quantity, 'reorder_level', i.reorder_level,
      'online', coalesce(p.online, false), 'photo_url', p.photo_url, 'description', p.description,
      'tax_rate_id', p.tax_rate_id, 'no_tax', coalesce(p.no_tax, false), 'sort', coalesce(p.sort, 0),
      'tax_name', CASE WHEN coalesce(p.no_tax, false) THEN 'No tax' ELSE t.name END,
      'tax_rate', CASE WHEN coalesce(p.no_tax, false) THEN 0 ELSE coalesce(t.rate, 0) END,
      'sold_30', coalesce(sold.qty, 0)
    ) ORDER BY coalesce(p.online, false) DESC, coalesce(p.sort, 0), i.name)
    FROM inventory.items i
    LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
    LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = i.tenant_id AND t.is_active
    LEFT JOIN LATERAL (
      SELECT sum(ol.quantity - ol.returned) AS qty FROM commerce.order_lines ol JOIN commerce.orders o ON o.id = ol.order_id
      WHERE ol.item_id = i.id AND o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'
    ) sold ON true
    WHERE i.tenant_id = p_tenant
  ), '[]'::json);
END;
$$;

CREATE FUNCTION commerce.save_product(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_photo TEXT := nullif(btrim(coalesce(p_data->>'photo_url', '')), '');
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_tax UUID := CASE WHEN coalesce(p_data->>'tax_rate_id', '') ~* '^[0-9a-f-]{36}$' THEN (p_data->>'tax_rate_id')::uuid END;
  v_sort INT := coalesce(commerce.to_int(p_data->'sort', 'order'), 0);
  v_online BOOLEAN := coalesce((p_data->>'online')::boolean, false);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF v_photo IS NOT NULL AND (v_photo !~ '^https://[^\s<>"'']+$' OR char_length(v_photo) > 500) THEN
    RAISE EXCEPTION 'The photo link must start with https:// and be under 500 characters';
  END IF;
  IF char_length(v_desc) > 1000 THEN RAISE EXCEPTION 'Keep the description under 1,000 characters'; END IF;
  IF v_tax IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = v_tax AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Tax rate not found';
  END IF;
  IF v_sort NOT BETWEEN -10000 AND 10000 THEN RAISE EXCEPTION 'Choose a position from -10,000 to 10,000'; END IF;
  IF v_online AND coalesce((SELECT price FROM inventory.items WHERE id = p_item), 0) <= 0 THEN
    RAISE EXCEPTION 'Give this item a price in Inventory before you sell it online';
  END IF;

  INSERT INTO commerce.products (tenant_id, item_id, online, photo_url, description, tax_rate_id, no_tax, sort, updated_at)
    VALUES (p_tenant, p_item, v_online, v_photo, v_desc, v_tax, coalesce((p_data->>'no_tax')::boolean, false), v_sort, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET online = EXCLUDED.online, photo_url = EXCLUDED.photo_url,
      description = EXCLUDED.description, tax_rate_id = EXCLUDED.tax_rate_id, no_tax = EXCLUDED.no_tax,
      sort = EXCLUDED.sort, updated_at = now();
END;
$$;

-- ---------------------------------------------------------------------------
-- Orders
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.list_orders(p_tenant UUID, p_status TEXT DEFAULT NULL, p_channel TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_search TEXT := commerce.clean(p_search, 100);
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  PERFORM commerce.sync_paid(p_tenant);
  RETURN coalesce((
    SELECT json_agg(r ORDER BY r.created_at DESC) FROM (
      SELECT o.id, o.number, o.channel, o.status, o.payment_method, o.customer_name, o.email, o.city, o.currency,
        o.total, o.paid_amount, o.refunded, o.paid_at, o.created_at, o.shipped_at, o.tracking,
        i.invoice_number, i.status AS invoice_status,
        (SELECT coalesce(sum(quantity), 0) FROM commerce.order_lines ol WHERE ol.order_id = o.id) AS items
      FROM commerce.orders o
      LEFT JOIN accounting.invoices i ON i.id = o.invoice_id
      WHERE o.tenant_id = p_tenant
        AND (p_channel IS NULL OR o.channel = p_channel)
        AND (p_status IS NULL OR o.status = p_status
             OR (p_status = 'to_ship' AND o.channel = 'online' AND o.status IN ('new', 'paid', 'packed'))
             OR (p_status = 'unpaid' AND o.paid_at IS NULL AND o.status NOT IN ('cancelled', 'refunded')))
        AND (v_search IS NULL OR o.customer_name ILIKE '%' || v_search || '%' OR o.email ILIKE '%' || v_search || '%'
             OR o.number::text = ltrim(v_search, '#'))
      ORDER BY o.created_at DESC
      LIMIT 300
    ) r
  ), '[]'::json);
END;
$$;

CREATE FUNCTION commerce.get_order(p_tenant UUID, p_order UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  PERFORM commerce.sync_paid(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant;

  RETURN json_build_object(
    'order', to_json(o),
    'shop_name', (commerce.settings_or_default(p_tenant)).shop_name,
    'invoice', CASE WHEN inv.id IS NOT NULL THEN json_build_object('id', inv.id, 'number', inv.invoice_number, 'status', inv.status,
      'amount', inv.amount, 'amount_paid', inv.amount_paid, 'amount_credited', inv.amount_credited,
      'balance', inv.amount - inv.amount_paid - inv.amount_credited) END,
    'pay_token', (SELECT token FROM accounting.payment_links WHERE invoice_id = o.invoice_id AND o.payment_method = 'card_online' AND o.paid_at IS NULL),
    'shift_number', (SELECT number FROM commerce.shifts WHERE id = o.shift_id),
    'created_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = o.created_by),
    'lines', coalesce((SELECT json_agg(json_build_object('id', l.id, 'item_id', l.item_id, 'name', l.name, 'sku', l.sku,
        'quantity', l.quantity, 'unit_price', l.unit_price, 'discount', l.discount, 'tax_rate', l.tax_rate, 'net', l.net,
        'tax', l.tax, 'total', l.total, 'returned', l.returned, 'refunded', l.refunded) ORDER BY l.position)
      FROM commerce.order_lines l WHERE l.order_id = o.id), '[]'::json),
    'payments', coalesce((SELECT json_agg(json_build_object('id', p.id, 'method', p.method, 'amount', p.amount, 'tendered', p.tendered,
        'change', p.change, 'reference', p.reference, 'created_at', p.created_at) ORDER BY p.created_at)
      FROM commerce.order_payments p WHERE p.order_id = o.id), '[]'::json),
    'refunds', coalesce((SELECT json_agg(json_build_object('id', r.id, 'method', r.method, 'amount', r.amount, 'restocked', r.restocked,
        'reason', r.reason, 'lines', r.lines, 'shipping', r.shipping, 'created_at', r.created_at) ORDER BY r.created_at)
      FROM commerce.refunds r WHERE r.order_id = o.id), '[]'::json),
    'points_balance', (SELECT points FROM commerce.loyalty WHERE tenant_id = p_tenant AND customer_id = o.customer_id)
  );
END;
$$;

-- Records the rest of an online order's balance as paid (bank transfer arrived, paid on delivery)
CREATE FUNCTION commerce.mark_order_paid(p_tenant UUID, p_order UUID, p_method TEXT, p_reference TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
  v_balance NUMERIC;
  v_payment UUID;
  v_ref TEXT := commerce.clean(p_reference, 200);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_method NOT IN ('cash', 'card', 'bank') THEN RAISE EXCEPTION 'Choose how it was paid'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order is %', o.status; END IF;
  IF o.paid_at IS NOT NULL THEN RAISE EXCEPTION 'This order is already paid'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This order has no invoice, so it can''t be marked paid here'; END IF;

  v_balance := inv.amount - inv.amount_paid - inv.amount_credited;
  IF v_balance > 0 THEN
    v_payment := accounting.record_payment(p_tenant, inv.id, NULL, commerce.account_for(p_tenant, p_method), current_date,
      v_balance, coalesce(v_ref, 'Online order #' || o.number), commerce.pay_rate(p_tenant, inv));
    INSERT INTO commerce.order_payments (tenant_id, order_id, method, amount, payment_id, reference, created_by)
      VALUES (p_tenant, o.id, p_method, v_balance, v_payment, v_ref, auth.uid());
  END IF;
  UPDATE commerce.orders SET paid_at = now(), paid_amount = paid_amount + greatest(v_balance, 0),
    status = CASE WHEN status = 'new' THEN 'paid' ELSE status END
    WHERE id = o.id;
  PERFORM commerce.award_points(p_tenant, o.id, v_balance);
END;
$$;

CREATE FUNCTION commerce.set_order_status(p_tenant UUID, p_order UUID, p_status TEXT, p_tracking TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o commerce.orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.channel <> 'online' THEN RAISE EXCEPTION 'Till sales are handed over at the counter'; END IF;
  IF char_length(p_tracking) > 200 THEN RAISE EXCEPTION 'Keep the tracking details under 200 characters'; END IF;
  IF p_status = 'packed' THEN
    IF o.status NOT IN ('new', 'paid') THEN RAISE EXCEPTION 'Only new or paid orders can be packed'; END IF;
    UPDATE commerce.orders SET status = 'packed', packed_at = now() WHERE id = o.id;
  ELSIF p_status = 'shipped' THEN
    IF o.status NOT IN ('new', 'paid', 'packed') THEN RAISE EXCEPTION 'This order can''t be shipped now'; END IF;
    UPDATE commerce.orders SET status = 'shipped', packed_at = coalesce(packed_at, now()), shipped_at = now(),
      tracking = coalesce(commerce.clean(p_tracking, 200), tracking) WHERE id = o.id;
  ELSE
    RAISE EXCEPTION 'Choose packed or shipped';
  END IF;
END;
$$;

-- Cancels an unpaid order. Voiding its invoice puts the stock back and reverses the sale.
CREATE FUNCTION commerce.cancel_order(p_tenant UUID, p_order UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
  v_reason TEXT := commerce.clean(p_reason, 301);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_reason IS NULL OR char_length(v_reason) > 300 THEN RAISE EXCEPTION 'Add a reason (up to 300 characters)'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order is already %', o.status; END IF;
  IF o.status = 'shipped' THEN RAISE EXCEPTION 'This order has shipped. Refund it instead when it comes back.'; END IF;
  IF o.paid_amount > 0 THEN RAISE EXCEPTION 'This order has been paid. Refund it instead.'; END IF;

  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant FOR UPDATE;
  IF FOUND AND inv.status <> 'void' THEN
    IF inv.amount_paid > 0 OR inv.amount_credited > 0 THEN
      RAISE EXCEPTION 'Money has been recorded on invoice %. Refund the order instead.', inv.invoice_number;
    END IF;
    UPDATE accounting.invoices SET status = 'void', updated_at = now() WHERE id = inv.id;
  END IF;
  UPDATE commerce.orders SET status = 'cancelled', cancelled_at = now(), cancel_reason = v_reason WHERE id = o.id;
END;
$$;

-- Refunds some or all of a paid order. p_data: { lines: [{ line_id, quantity }], shipping: bool,
-- restock: bool, method: cash|card|bank, reason }. Cash refunds come out of the open till.
CREATE FUNCTION commerce.refund_order(p_tenant UUID, p_order UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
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
  s commerce.settings := commerce.settings_or_default(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_method NOT IN ('cash', 'card', 'bank') THEN RAISE EXCEPTION 'Choose how the money goes back'; END IF;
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
      -- The cost of sales comes back off, the same way a stock adjustment posts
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

  -- Money back can't be more than was paid in money (points paid for the rest)
  v_amount := least(v_amount, o.paid_amount - o.refunded, inv.amount_paid);
  IF v_amount <= 0 THEN RAISE EXCEPTION 'Nothing paid in money is left to refund on this order'; END IF;

  v_credit := accounting.create_refund(p_tenant, inv.id, current_date, v_amount, commerce.account_for(p_tenant, v_method),
    'Order #' || o.number || ': ' || v_reason, commerce.pay_rate(p_tenant, inv));

  INSERT INTO commerce.refunds (id, tenant_id, order_id, shift_id, method, amount, restocked, stock_cost, lines, shipping, reason, credit_note_id, created_by)
    VALUES (v_refund, p_tenant, o.id, v_shift, v_method, v_amount, v_restock AND v_cost >= 0 AND jsonb_array_length(v_done) > 0,
      v_cost, v_done, v_ship, v_reason, v_credit, auth.uid());

  -- Points earned on the money refunded come off again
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

  RETURN json_build_object('amount', v_amount, 'stock_cost', v_cost);
END;
$$;

-- ---------------------------------------------------------------------------
-- Till (point of sale)
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.register_data(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
  v_shift UUID;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
  RETURN json_build_object(
    'currency', s.currency, 'shop_name', s.shop_name,
    'loyalty', json_build_object('points_per_unit', s.points_per_unit, 'point_value', s.point_value),
    'card_reader', 'not_connected',
    'shift', CASE WHEN v_shift IS NOT NULL THEN commerce.shift_summary(v_shift) END,
    'items', coalesce((
      SELECT json_agg(json_build_object(
        'id', i.id, 'name', i.name, 'sku', i.sku, 'barcode', i.barcode, 'unit', i.unit,
        'price', round(coalesce(i.price, 0), 2), 'quantity', i.quantity, 'photo_url', p.photo_url,
        'tax_rate', CASE WHEN coalesce(p.no_tax, false) THEN 0 ELSE coalesce(t.rate, 0) END
      ) ORDER BY i.name)
      FROM inventory.items i
      LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
      LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = i.tenant_id AND t.is_active
      WHERE i.tenant_id = p_tenant
      LIMIT 3000
    ), '[]'::json)
  );
END;
$$;

CREATE FUNCTION commerce.find_customers(p_tenant UUID, p_search TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_search TEXT := commerce.clean(p_search, 100);
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((
    SELECT json_agg(r) FROM (
      SELECT c.id, c.name, c.email, c.phone, coalesce(l.points, 0) AS points
      FROM accounting.customers c
      LEFT JOIN commerce.loyalty l ON l.tenant_id = c.tenant_id AND l.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND c.is_active AND c.name <> 'Walk-in customer'
        AND (v_search IS NULL OR c.name ILIKE '%' || v_search || '%' OR c.email ILIKE '%' || v_search || '%' OR c.phone ILIKE '%' || v_search || '%')
      ORDER BY coalesce(l.points, 0) DESC, c.name
      LIMIT 20
    ) r
  ), '[]'::json);
END;
$$;

CREATE FUNCTION commerce.add_customer(p_tenant UUID, p_name TEXT, p_email TEXT, p_phone TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := commerce.clean(p_name, 121);
  v_email TEXT := lower(commerce.clean(p_email, 255));
  v_phone TEXT := commerce.clean(p_phone, 41);
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name IS NULL OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Enter a name (up to 120 characters)'; END IF;
  IF v_email IS NOT NULL AND (char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF char_length(v_phone) > 40 THEN RAISE EXCEPTION 'Enter a phone number up to 40 characters'; END IF;
  IF v_email IS NOT NULL THEN
    SELECT id INTO v_id FROM accounting.customers WHERE tenant_id = p_tenant AND lower(email) = v_email AND is_active LIMIT 1;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, v_name, v_email, v_phone) RETURNING id INTO v_id;
  END IF;
  RETURN (SELECT json_build_object('id', c.id, 'name', c.name, 'email', c.email, 'phone', c.phone,
      'points', coalesce((SELECT points FROM commerce.loyalty WHERE tenant_id = p_tenant AND customer_id = c.id), 0))
    FROM accounting.customers c WHERE c.id = v_id);
END;
$$;

-- A till sale. p_data: { lines: [{ item_id, quantity, discount }], customer_id, redeem_points,
-- payments: [{ method: card, amount } | { method: cash, tendered }], note }
CREATE FUNCTION commerce.register_sale(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  sh commerce.shifts;
  inv accounting.invoices;
  v_lines JSONB;
  v_customer UUID;
  v_invoice_customer UUID;
  v_cust_name TEXT := 'Walk-in customer';
  v_redeem INT := coalesce(commerce.to_int(p_data->'redeem_points', 'points'), 0);
  v_points_value NUMERIC := 0;
  v_balance INT;
  v_subtotal NUMERIC;
  v_discount NUMERIC;
  v_tax NUMERIC;
  v_total NUMERIC;
  v_due NUMERIC;
  v_card NUMERIC := 0;
  v_cash_entries INT := 0;
  v_tendered NUMERIC;
  v_cash NUMERIC;
  v_change NUMERIC := 0;
  v_number INT;
  v_order UUID;
  v_invoice UUID;
  v_payment UUID;
  v_amount NUMERIC;
  p JSONB;
  v_note TEXT := commerce.clean(p_data->>'note', 501);
  v_earned INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Add at least one product'; END IF;
  SELECT * INTO sh FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Open the till before you take a sale'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;

  IF coalesce(p_data->>'customer_id', '') <> '' THEN
    IF p_data->>'customer_id' !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Customer not found'; END IF;
    SELECT id, name INTO v_customer, v_cust_name FROM accounting.customers
      WHERE id = (p_data->>'customer_id')::uuid AND tenant_id = p_tenant AND is_active;
    IF v_customer IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
  END IF;
  v_invoice_customer := coalesce(v_customer, commerce.walk_in_customer(p_tenant));

  v_lines := commerce.price_lines(p_tenant, p_data->'lines', false);
  SELECT sum((l->>'net')::numeric), sum((l->>'discount')::numeric), sum((l->>'tax')::numeric)
    INTO v_subtotal, v_discount, v_tax FROM jsonb_array_elements(v_lines) l;
  v_total := v_subtotal + v_tax;

  IF v_redeem < 0 THEN RAISE EXCEPTION 'Enter the points to use'; END IF;
  IF v_redeem > 0 THEN
    IF s.points_per_unit <= 0 THEN RAISE EXCEPTION 'Loyalty points are turned off in Shop settings'; END IF;
    IF v_customer IS NULL THEN RAISE EXCEPTION 'Choose the customer whose points to use'; END IF;
    SELECT points INTO v_balance FROM commerce.loyalty WHERE tenant_id = p_tenant AND customer_id = v_customer FOR UPDATE;
    IF coalesce(v_balance, 0) < v_redeem THEN RAISE EXCEPTION '% has % points', v_cust_name, coalesce(v_balance, 0); END IF;
    v_points_value := round(v_redeem * s.point_value, 2);
    IF v_points_value <= 0 THEN RAISE EXCEPTION 'Use more points. They are worth less than one cent.'; END IF;
    IF v_points_value > v_total THEN
      RAISE EXCEPTION 'Those points are worth more than the sale. Use up to % points.', floor(v_total / s.point_value);
    END IF;
  END IF;
  v_due := v_total - v_points_value;

  IF jsonb_typeof(coalesce(p_data->'payments', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(p_data->'payments', '[]'::jsonb)) > 10 THEN
    RAISE EXCEPTION 'Add how the customer paid';
  END IF;
  FOR p IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'payments', '[]'::jsonb)) LOOP
    IF p->>'method' = 'card' THEN
      v_amount := round(commerce.to_num(p->'amount', 'the card amount'), 2);
      IF coalesce(v_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the card amount'; END IF;
      v_card := v_card + v_amount;
    ELSIF p->>'method' = 'cash' THEN
      v_cash_entries := v_cash_entries + 1;
      v_tendered := round(commerce.to_num(p->'tendered', 'the cash taken'), 2);
      IF coalesce(v_tendered, -1) < 0 THEN RAISE EXCEPTION 'Enter the cash taken'; END IF;
    ELSE
      RAISE EXCEPTION 'Payments can be cash or card';
    END IF;
  END LOOP;
  IF v_cash_entries > 1 THEN RAISE EXCEPTION 'Add cash once, with the total taken'; END IF;
  IF v_card > v_due THEN RAISE EXCEPTION 'The card payments are more than the % due', to_char(v_due, 'FM999999990.00'); END IF;
  v_cash := v_due - v_card;
  IF v_cash > 0 AND coalesce(v_tendered, 0) < v_cash THEN
    RAISE EXCEPTION '% more is needed to cover the sale', to_char(v_cash - coalesce(v_tendered, 0), 'FM999999990.00');
  END IF;
  IF v_cash = 0 AND coalesce(v_tendered, 0) > 0 THEN RAISE EXCEPTION 'No cash is needed for this sale'; END IF;
  v_change := CASE WHEN v_cash > 0 THEN v_tendered - v_cash ELSE 0 END;

  v_number := commerce.next_number(p_tenant);
  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone, note,
      currency, subtotal, discount, shipping, tax, total, points_redeemed, points_value, paid_amount, shift_id, created_by, paid_at)
    SELECT p_tenant, v_number, 'pos', 'paid', 'register', v_customer, v_cust_name, c.email, c.phone, v_note,
      s.currency, v_subtotal, v_discount, 0, v_tax, v_total, v_redeem, v_points_value, v_due, sh.id, auth.uid(), now()
    FROM accounting.customers c WHERE c.id = v_invoice_customer
    RETURNING id INTO v_order;
  PERFORM commerce.save_lines(p_tenant, v_order, v_lines);

  v_invoice := accounting.issue_invoice_from_lines(p_tenant, v_invoice_customer, current_date, current_date, s.currency, NULL, NULL,
    commerce.invoice_lines(v_lines, 0), 'Till sale #' || v_number, true);
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_invoice;
  IF inv.amount <> v_total THEN RAISE EXCEPTION 'The sale total did not add up. Please try again.'; END IF;
  UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;

  IF v_redeem > 0 THEN
    PERFORM accounting.issue_credit(p_tenant, inv, current_date, v_points_value,
      'Loyalty points used on till sale #' || v_number, NULL, NULL);
    UPDATE commerce.loyalty SET points = points - v_redeem, updated_at = now() WHERE tenant_id = p_tenant AND customer_id = v_customer;
  END IF;

  FOR p IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'payments', '[]'::jsonb)) WHERE value->>'method' = 'card' LOOP
    v_amount := round(commerce.to_num(p->'amount', 'the card amount'), 2);
    v_payment := accounting.record_payment(p_tenant, v_invoice, NULL, commerce.account_for(p_tenant, 'card'), current_date,
      v_amount, 'Till sale #' || v_number || ' card', commerce.pay_rate(p_tenant, inv));
    INSERT INTO commerce.order_payments (tenant_id, order_id, shift_id, method, amount, payment_id, reference, created_by)
      VALUES (p_tenant, v_order, sh.id, 'card', v_amount, v_payment, 'Card reader not connected, recorded by hand', auth.uid());
  END LOOP;
  IF v_cash > 0 THEN
    v_payment := accounting.record_payment(p_tenant, v_invoice, NULL, commerce.account_for(p_tenant, 'cash'), current_date,
      v_cash, 'Till sale #' || v_number || ' cash', commerce.pay_rate(p_tenant, inv));
    INSERT INTO commerce.order_payments (tenant_id, order_id, shift_id, method, amount, tendered, change, payment_id, created_by)
      VALUES (p_tenant, v_order, sh.id, 'cash', v_cash, v_tendered, v_change, v_payment, auth.uid());
  END IF;

  v_earned := commerce.award_points(p_tenant, v_order, v_due);
  RETURN json_build_object('id', v_order, 'number', v_number, 'total', v_total, 'due', v_due, 'change', v_change,
    'points_earned', v_earned, 'invoice_number', inv.invoice_number);
END;
$$;

CREATE FUNCTION commerce.open_shift(p_tenant UUID, p_float NUMERIC, p_register TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_open INT;
  v_id UUID;
  v_number INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_float IS NULL OR p_float < 0 OR p_float >= 1000000 THEN RAISE EXCEPTION 'Enter the cash in the drawer, from 0 to 999,999'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6401));
  SELECT number INTO v_open FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
  IF v_open IS NOT NULL THEN RAISE EXCEPTION 'The till is already open (shift %)', v_open; END IF;
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM commerce.shifts WHERE tenant_id = p_tenant;
  INSERT INTO commerce.shifts (tenant_id, number, register, opened_by, opening_float)
    VALUES (p_tenant, v_number, coalesce(commerce.clean(p_register, 60), 'Main register'), auth.uid(), round(p_float, 2))
    RETURNING id INTO v_id;
  RETURN commerce.shift_summary(v_id);
END;
$$;

-- Closes the till. Any difference between the counted and expected cash is posted, so the cash
-- account matches the drawer: over is Dr cash, Cr 6000; short is Dr 6000, Cr cash.
CREATE FUNCTION commerce.close_shift(p_tenant UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  sh commerce.shifts;
  v_summary JSON;
  v_expected NUMERIC;
  v_diff NUMERIC;
  v_cash UUID;
  v_expense UUID;
  v_entry UUID;
  v_note TEXT := commerce.clean(p_note, 501);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_counted IS NULL OR p_counted < 0 OR p_counted >= 10000000 THEN RAISE EXCEPTION 'Enter the cash you counted'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO sh FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The till is not open'; END IF;

  v_summary := commerce.shift_summary(sh.id);
  v_expected := (v_summary->>'expected_cash')::numeric;
  v_diff := round(p_counted, 2) - v_expected;

  IF v_diff <> 0 THEN
    v_cash := commerce.account_for(p_tenant, 'cash');
    SELECT id INTO v_expense FROM accounting.accounts WHERE tenant_id = p_tenant AND code = '6000';
    IF v_expense IS NULL THEN RAISE EXCEPTION 'Add a General Expenses account (6000) to post the difference'; END IF;
    v_entry := accounting.insert_entry(p_tenant, current_date,
      CASE WHEN v_diff > 0 THEN 'Cash over' ELSE 'Cash short' END || ' on till shift ' || sh.number, 'manual', NULL, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', CASE WHEN v_diff > 0 THEN v_cash ELSE v_expense END, 'debit', abs(v_diff)),
        jsonb_build_object('account_id', CASE WHEN v_diff > 0 THEN v_expense ELSE v_cash END, 'credit', abs(v_diff))));
  END IF;

  UPDATE commerce.shifts SET closed_at = now(), closed_by = auth.uid(), counted_cash = round(p_counted, 2),
    expected_cash = v_expected, over_short = v_diff, note = v_note, entry_id = v_entry
    WHERE id = sh.id;
  RETURN commerce.shift_summary(sh.id);
END;
$$;

CREATE FUNCTION commerce.list_shifts(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((
    SELECT json_agg(commerce.shift_summary(sh.id) ORDER BY sh.opened_at DESC)
    FROM (SELECT id, opened_at FROM commerce.shifts WHERE tenant_id = p_tenant ORDER BY opened_at DESC LIMIT 60) sh
  ), '[]'::json);
END;
$$;

-- ---------------------------------------------------------------------------
-- Overview
-- ---------------------------------------------------------------------------
CREATE FUNCTION commerce.overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s commerce.settings;
  v_shift UUID;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  PERFORM commerce.sync_paid(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;

  RETURN json_build_object(
    'currency', s.currency,
    'shop', json_build_object('saved', EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant),
      'enabled', s.enabled, 'slug', s.slug, 'name', s.shop_name,
      'online_products', (SELECT count(*) FROM commerce.products WHERE tenant_id = p_tenant AND online)),
    'today', (SELECT json_build_object(
        'online_sales', coalesce(sum(total) FILTER (WHERE channel = 'online'), 0),
        'online_orders', count(*) FILTER (WHERE channel = 'online'),
        'store_sales', coalesce(sum(total) FILTER (WHERE channel = 'pos'), 0),
        'store_sales_count', count(*) FILTER (WHERE channel = 'pos'))
      FROM commerce.orders WHERE tenant_id = p_tenant AND status <> 'cancelled' AND created_at >= date_trunc('day', now())),
    'refunds_today', coalesce((SELECT sum(amount) FROM commerce.refunds WHERE tenant_id = p_tenant AND created_at >= date_trunc('day', now())), 0),
    'to_ship', (SELECT count(*) FROM commerce.orders WHERE tenant_id = p_tenant AND channel = 'online' AND status IN ('new', 'paid', 'packed')),
    'unpaid', (SELECT count(*) FROM commerce.orders WHERE tenant_id = p_tenant AND paid_at IS NULL AND status NOT IN ('cancelled', 'refunded')),
    'week', coalesce((
      SELECT json_agg(json_build_object('day', d::date, 'online', coalesce(x.online, 0), 'store', coalesce(x.store, 0)) ORDER BY d)
      FROM generate_series(current_date - 13, current_date, interval '1 day') d
      LEFT JOIN (
        SELECT created_at::date AS day, sum(total) FILTER (WHERE channel = 'online') AS online, sum(total) FILTER (WHERE channel = 'pos') AS store
        FROM commerce.orders WHERE tenant_id = p_tenant AND status <> 'cancelled' AND created_at >= current_date - 13
        GROUP BY 1
      ) x ON x.day = d::date
    ), '[]'::json),
    'top_products', coalesce((
      SELECT json_agg(r) FROM (
        SELECT l.name, l.item_id, sum(l.quantity - l.returned) AS quantity, sum(l.net) - sum(round(l.net * l.returned / l.quantity, 2)) AS revenue
        FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
        WHERE o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'
        GROUP BY l.name, l.item_id
        HAVING sum(l.quantity - l.returned) > 0
        ORDER BY 4 DESC LIMIT 5
      ) r
    ), '[]'::json),
    'low_stock', coalesce((
      SELECT json_agg(r) FROM (
        SELECT i.id, i.name, i.quantity, i.reorder_level, i.unit, coalesce(p.online, false) AS online
        FROM inventory.items i LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
        WHERE i.tenant_id = p_tenant AND (i.quantity <= coalesce(i.reorder_level, 0) OR (coalesce(p.online, false) AND i.quantity <= 0))
          AND (coalesce(i.reorder_level, 0) > 0 OR coalesce(p.online, false))
        ORDER BY i.quantity, i.name LIMIT 8
      ) r
    ), '[]'::json),
    'recent', coalesce((
      SELECT json_agg(r) FROM (
        SELECT id, number, channel, status, customer_name, total, paid_at, created_at
        FROM commerce.orders WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 8
      ) r
    ), '[]'::json),
    'shift', CASE WHEN v_shift IS NOT NULL THEN commerce.shift_summary(v_shift) END
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  commerce.require_reader(UUID), commerce.to_num(JSONB, TEXT), commerce.to_int(JSONB, TEXT), commerce.clean(TEXT, INT),
  commerce.settings_or_default(UUID), commerce.account_for(UUID, TEXT), commerce.next_number(UUID),
  commerce.pay_rate(UUID, accounting.invoices), commerce.price_lines(UUID, JSONB, BOOLEAN), commerce.invoice_lines(JSONB, NUMERIC),
  commerce.save_lines(UUID, UUID, JSONB), commerce.customer_for(UUID, TEXT, TEXT, TEXT, TEXT), commerce.walk_in_customer(UUID),
  commerce.award_points(UUID, UUID, NUMERIC), commerce.sync_paid(UUID), commerce.shift_summary(UUID),
  commerce.shop_info(TEXT), commerce.shop_checkout(TEXT, JSONB),
  commerce.get_settings(UUID), commerce.save_settings(UUID, JSONB), commerce.list_products(UUID), commerce.save_product(UUID, UUID, JSONB),
  commerce.list_orders(UUID, TEXT, TEXT, TEXT), commerce.get_order(UUID, UUID), commerce.mark_order_paid(UUID, UUID, TEXT, TEXT),
  commerce.set_order_status(UUID, UUID, TEXT, TEXT), commerce.cancel_order(UUID, UUID, TEXT), commerce.refund_order(UUID, UUID, JSONB),
  commerce.register_data(UUID), commerce.find_customers(UUID, TEXT), commerce.add_customer(UUID, TEXT, TEXT, TEXT),
  commerce.register_sale(UUID, JSONB), commerce.open_shift(UUID, NUMERIC, TEXT), commerce.close_shift(UUID, NUMERIC, TEXT),
  commerce.list_shifts(UUID), commerce.overview(UUID)
  FROM PUBLIC, anon, authenticated;

-- The storefront: anyone may look at an open shop and place an order
GRANT EXECUTE ON FUNCTION commerce.shop_info(TEXT), commerce.shop_checkout(TEXT, JSONB) TO anon, authenticated;

GRANT EXECUTE ON FUNCTION
  commerce.get_settings(UUID), commerce.save_settings(UUID, JSONB), commerce.list_products(UUID), commerce.save_product(UUID, UUID, JSONB),
  commerce.list_orders(UUID, TEXT, TEXT, TEXT), commerce.get_order(UUID, UUID), commerce.mark_order_paid(UUID, UUID, TEXT, TEXT),
  commerce.set_order_status(UUID, UUID, TEXT, TEXT), commerce.cancel_order(UUID, UUID, TEXT), commerce.refund_order(UUID, UUID, JSONB),
  commerce.register_data(UUID), commerce.find_customers(UUID, TEXT), commerce.add_customer(UUID, TEXT, TEXT, TEXT),
  commerce.register_sale(UUID, JSONB), commerce.open_shift(UUID, NUMERIC, TEXT), commerce.close_shift(UUID, NUMERIC, TEXT),
  commerce.list_shifts(UUID), commerce.overview(UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
