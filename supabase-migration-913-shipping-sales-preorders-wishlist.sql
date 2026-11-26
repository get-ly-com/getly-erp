-- 913: web shop shipping zones and rates, was/now sale prices with dates, pre-orders, back-in-stock alerts, wishlist
--
-- Shipping zones and rates
--   * commerce.shipping_zones: a zone is a list of countries (empty = everywhere) and optional postcode starts
--     (empty = the whole country). The most specific zone wins: postcode zones, then country zones, then everywhere.
--   * commerce.shipping_rates: options inside a zone (Standard, Express, ...): price, free over an order value,
--     order value and weight bands (inventory.items.weight_kg), delivery days.
--   * When a shop has at least one active zone with an active rate, zones replace the flat fee from Settings.
--     With no zones the shop works exactly as before (flat fee, free over).
--   * Checkout: commerce.storefront_fulfilment_totals (855) now ends in commerce.sf_shipping_apply, which checks the
--     chosen shipping_rate_id against the address and prices it. A free shipping code (140) still makes it free.
--   * Public quote for the storefront: commerce.shop_shipping_quote(slug, {country, postcode, lines}).
--
-- Was/now sale prices
--   * commerce.products gets sale_kind ('price' or 'percent'), sale_value, sale_starts_at, sale_ends_at.
--     A percent sale also covers every option (variant) of the product; a sale price never goes above the list price.
--   * commerce.online_price(tenant, item) is the web shop price. The shop list (shop_info), product meta
--     (shop_page_meta), saved carts (shop_save_cart) and the checkout price check (price_lines, online only) use it.
--     The register and invoices keep the Inventory price (sales are web shop only).
--
-- Pre-orders
--   * commerce.products gets preorder, preorder_limit, preorder_ships_on, preorder_note.
--   * price_lines lets an online line past the stock check when the product takes pre-orders and the limit has room.
--   * At checkout commerce.preorder_invoice_lines turns a line that stock cannot cover into a pre-order line on the
--     invoice (item_id moved to preorder_item_id, like drop-ship lines in 833), so no stock is taken yet.
--   * commerce.preorders: one row per order and item. Releasing it (commerce.release_preorder, or automatically when
--     the order is marked shipped) puts item_id back on the invoice line, so the normal invoice stock sync takes the
--     stock and books cost of sales. Cancel or refund of the order cancels open pre-orders.
--   * Stock waiting for open pre-orders is held back from new buyers in the web shop.
--
-- Back-in-stock alerts
--   * commerce.stock_alerts: a shopper leaves an email on a sold-out product (shop_notify_stock).
--   * commerce.stock_alert_tick (cron every 10 minutes) queues one email per alert through marketing.sends once the
--     item has stock again. Demo companies never send; unsubscribed emails are skipped.
--
-- Wishlist
--   * The storefront keeps the wishlist in the browser and saves an anonymous copy (commerce.wishlists, token only,
--     no personal data) so it can be shared by link (?wishlist=<token>) and the shop sees which products are wanted.
--
-- shop_checkout is patched in place (guarded text patches like 855/873): keeps click and collect (855), bundles and
-- the tracking token (873). Store credit (877) and affiliate attach (876) do not touch shop_checkout.
-- Staff RPCs: shipping_setup, save_shipping_zone, delete_shipping_zone, save_shipping_rate, delete_shipping_rate,
--   shipping_try, offers_overview, save_product_offer, release_preorder, cancel_stock_alert.
-- Public RPCs: shop_shipping_quote, shop_notify_stock, shop_save_wishlist, shop_wishlist.

-- =====================================================================================================
-- Tables
-- =====================================================================================================

ALTER TABLE commerce.products
  ADD COLUMN IF NOT EXISTS sale_kind TEXT CHECK (sale_kind IS NULL OR sale_kind IN ('price', 'percent')),
  ADD COLUMN IF NOT EXISTS sale_value NUMERIC(12, 2) CHECK (sale_value IS NULL OR (sale_value > 0 AND sale_value < 1000000)),
  ADD COLUMN IF NOT EXISTS sale_starts_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS sale_ends_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS preorder BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS preorder_limit INT CHECK (preorder_limit IS NULL OR preorder_limit BETWEEN 1 AND 100000),
  ADD COLUMN IF NOT EXISTS preorder_ships_on DATE,
  ADD COLUMN IF NOT EXISTS preorder_note TEXT CHECK (char_length(preorder_note) <= 200);

ALTER TABLE commerce.orders ADD COLUMN IF NOT EXISTS shipping_method TEXT CHECK (char_length(shipping_method) <= 80);

CREATE TABLE IF NOT EXISTS commerce.shipping_zones (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  countries TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(countries) <= 300),
  postcodes TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(postcodes) <= 500),
  sort INT NOT NULL DEFAULT 0 CHECK (sort BETWEEN -10000 AND 10000),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS commerce.shipping_rates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  zone_id UUID NOT NULL REFERENCES commerce.shipping_zones(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  price NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (price >= 0 AND price < 100000),
  free_over NUMERIC(12, 2) CHECK (free_over IS NULL OR free_over > 0),
  min_order NUMERIC(12, 2) CHECK (min_order IS NULL OR min_order >= 0),
  max_order NUMERIC(12, 2) CHECK (max_order IS NULL OR max_order > 0),
  min_weight NUMERIC(10, 3) CHECK (min_weight IS NULL OR min_weight >= 0),
  max_weight NUMERIC(10, 3) CHECK (max_weight IS NULL OR max_weight > 0),
  days_min INT CHECK (days_min IS NULL OR days_min BETWEEN 0 AND 365),
  days_max INT CHECK (days_max IS NULL OR days_max BETWEEN 0 AND 365),
  sort INT NOT NULL DEFAULT 0 CHECK (sort BETWEEN -10000 AND 10000),
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (max_order IS NULL OR min_order IS NULL OR max_order > min_order),
  CHECK (max_weight IS NULL OR min_weight IS NULL OR max_weight > min_weight),
  CHECK (days_max IS NULL OR days_min IS NULL OR days_max >= days_min)
);
CREATE INDEX IF NOT EXISTS shipping_rates_zone ON commerce.shipping_rates (zone_id);
CREATE INDEX IF NOT EXISTS shipping_rates_tenant ON commerce.shipping_rates (tenant_id);

CREATE TABLE IF NOT EXISTS commerce.preorders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  invoice_id UUID,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT,
  quantity INT NOT NULL CHECK (quantity > 0),
  ships_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'released', 'cancelled')),
  released_at TIMESTAMPTZ,
  released_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (order_id, item_id)
);
CREATE INDEX IF NOT EXISTS preorders_open ON commerce.preorders (tenant_id, item_id) WHERE status = 'open';

CREATE TABLE IF NOT EXISTS commerce.stock_alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  email TEXT NOT NULL CHECK (char_length(email) <= 254),
  status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'sent', 'cancelled')),
  send_id BIGINT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX IF NOT EXISTS stock_alerts_one_waiting ON commerce.stock_alerts (tenant_id, item_id, lower(email)) WHERE status = 'waiting';
CREATE INDEX IF NOT EXISTS stock_alerts_waiting ON commerce.stock_alerts (item_id) WHERE status = 'waiting';

CREATE TABLE IF NOT EXISTS commerce.wishlists (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  items UUID[] NOT NULL DEFAULT '{}' CHECK (cardinality(items) <= 100),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS wishlists_tenant ON commerce.wishlists (tenant_id, updated_at);

ALTER TABLE commerce.shipping_zones ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.shipping_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.preorders ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.stock_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.wishlists ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['shipping_zones', 'shipping_rates', 'preorders', 'stock_alerts'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON commerce.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON commerce.%I FOR SELECT USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
-- wishlists: no policy, read only through the RPCs
REVOKE ALL ON commerce.shipping_zones, commerce.shipping_rates, commerce.preorders, commerce.stock_alerts, commerce.wishlists FROM anon;
REVOKE ALL ON commerce.wishlists FROM authenticated;
GRANT SELECT ON commerce.shipping_zones, commerce.shipping_rates, commerce.preorders, commerce.stock_alerts TO authenticated;

-- =====================================================================================================
-- Sale prices
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.sale_active(p commerce.products)
RETURNS boolean LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT p.sale_kind IS NOT NULL AND p.sale_value IS NOT NULL
    AND (p.sale_starts_at IS NULL OR p.sale_starts_at <= now())
    AND (p.sale_ends_at IS NULL OR p.sale_ends_at > now());
$$;

-- The web shop price of an item (a product, a kit or one option of a product)
CREATE OR REPLACE FUNCTION commerce.online_price(p_tenant uuid, p_item uuid)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_base NUMERIC; v_parent UUID; p commerce.products; v_now NUMERIC;
BEGIN
  SELECT round(coalesce(price, 0), 2) INTO v_base FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF v_base IS NULL THEN RETURN NULL; END IF;
  v_parent := commerce.variant_parent(p_item);
  SELECT * INTO p FROM commerce.products WHERE tenant_id = p_tenant AND item_id = coalesce(v_parent, p_item);
  IF NOT FOUND OR NOT commerce.sale_active(p) OR v_base <= 0 THEN RETURN v_base; END IF;
  IF p.sale_kind = 'percent' THEN
    IF p.sale_value <= 0 OR p.sale_value >= 100 THEN RETURN v_base; END IF;
    v_now := round(v_base * (100 - p.sale_value) / 100, 2);
  ELSIF v_parent IS NULL THEN
    v_now := round(p.sale_value, 2);
  ELSE
    -- a fixed sale price is set for the product; each option keeps its own price unless that is higher
    v_now := least(v_base, round(p.sale_value, 2));
  END IF;
  IF v_now <= 0 OR v_now >= v_base THEN RETURN v_base; END IF;
  RETURN v_now;
END $$;

-- =====================================================================================================
-- Pre-orders
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.preorder_open_qty(p_tenant uuid, p_item uuid)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(quantity), 0)::int FROM commerce.preorders WHERE tenant_id = p_tenant AND item_id = p_item AND status = 'open';
$$;

-- The product row that holds sale and pre-order settings for an item
CREATE OR REPLACE FUNCTION commerce.sf_product_of(p_tenant uuid, p_item uuid)
RETURNS commerce.products LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = coalesce(commerce.variant_parent(p_item), p_item);
$$;

-- Can p_qty more of this item be pre-ordered? Kits are never pre-ordered.
CREATE OR REPLACE FUNCTION commerce.preorder_ok(p_tenant uuid, p_item uuid, p_qty int)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.products;
BEGIN
  p := commerce.sf_product_of(p_tenant, p_item);
  IF p.item_id IS NULL OR NOT coalesce(p.preorder, false) THEN RETURN false; END IF;
  IF EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = p_item) THEN RETURN false; END IF;
  IF p.preorder_limit IS NOT NULL AND commerce.preorder_open_qty(p_tenant, p_item) + coalesce(p_qty, 1) > p.preorder_limit THEN RETURN false; END IF;
  RETURN true;
END $$;

-- How many a shopper can put in the cart (stock not held for pre-orders, plus pre-order room), up to 99
CREATE OR REPLACE FUNCTION commerce.sf_available(p_tenant uuid, p_item uuid, p_quantity int)
RETURNS int LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.products; v_open INT; v_in INT; v_room INT;
BEGIN
  p := commerce.sf_product_of(p_tenant, p_item);
  IF p.item_id IS NULL OR NOT coalesce(p.preorder, false) OR EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = p_item) THEN
    RETURN greatest(least(coalesce(p_quantity, 0), 99), 0);
  END IF;
  v_open := commerce.preorder_open_qty(p_tenant, p_item);
  v_in := greatest(coalesce(p_quantity, 0) - v_open, 0);
  v_room := CASE WHEN p.preorder_limit IS NULL THEN 99 ELSE greatest(p.preorder_limit - v_open, 0) END;
  RETURN least(v_in + v_room, 99);
END $$;

-- Sale and pre-order facts the storefront shows for one item
CREATE OR REPLACE FUNCTION commerce.sf_offer(p_tenant uuid, p_item uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.products; v_base NUMERIC; v_qty INT; v_now NUMERIC; v_pre BOOLEAN;
BEGIN
  SELECT round(coalesce(price, 0), 2), quantity INTO v_base, v_qty FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF v_base IS NULL THEN RETURN NULL; END IF;
  p := commerce.sf_product_of(p_tenant, p_item);
  v_now := commerce.online_price(p_tenant, p_item);
  v_pre := commerce.preorder_ok(p_tenant, p_item, 1);
  IF v_now >= v_base AND NOT v_pre THEN RETURN NULL; END IF;
  RETURN json_build_object(
    'was', CASE WHEN v_now < v_base THEN v_base END,
    'sale_ends', CASE WHEN v_now < v_base THEN p.sale_ends_at END,
    'preorder', CASE WHEN v_pre THEN json_build_object('ships_on', p.preorder_ships_on, 'note', p.preorder_note) END,
    'in_stock', greatest(least(coalesce(v_qty, 0) - commerce.preorder_open_qty(p_tenant, p_item), 99), 0));
END $$;

-- At checkout: a line that stock cannot cover becomes a pre-order line (no stock taken until it is released)
CREATE OR REPLACE FUNCTION commerce.preorder_invoice_lines(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; v_have INT; v_pre UUID[] := '{}'; p commerce.products;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' THEN RETURN p_lines; END IF;
  FOR r IN
    SELECT (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric)::int AS q, min(l->>'description') AS nm
    FROM jsonb_array_elements(p_lines) l WHERE coalesce(l->>'item_id', '') <> '' GROUP BY 1
  LOOP
    IF EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = r.item_id) THEN CONTINUE; END IF;
    p := commerce.sf_product_of(p_tenant, r.item_id);
    IF p.item_id IS NULL OR NOT coalesce(p.preorder, false) THEN CONTINUE; END IF;
    SELECT quantity INTO v_have FROM inventory.items WHERE id = r.item_id AND tenant_id = p_tenant;
    IF coalesce(v_have, 0) - commerce.preorder_open_qty(p_tenant, r.item_id) >= r.q THEN CONTINUE; END IF;
    IF NOT commerce.preorder_ok(p_tenant, r.item_id, r.q) THEN
      RAISE EXCEPTION 'Sorry, % is sold out and has no pre-order places left. Please remove it from your cart.', r.nm;
    END IF;
    v_pre := v_pre || r.item_id;
  END LOOP;
  IF cardinality(v_pre) = 0 THEN RETURN p_lines; END IF;
  RETURN (SELECT jsonb_agg(CASE WHEN coalesce(l->>'item_id', '') <> '' AND (l->>'item_id')::uuid = ANY (v_pre)
      THEN (l - 'item_id' - 'location_id') || jsonb_build_object('preorder_item_id', l->>'item_id',
        'description', left(coalesce(l->>'description', '') || ' (pre-order)', 300))
      ELSE l END ORDER BY n)
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n));
END $$;

-- After checkout: remember the shipping option and the pre-order lines
CREATE OR REPLACE FUNCTION commerce.sf_after_checkout(p_tenant uuid, p_order uuid, p_invoice uuid, p_totals jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_n INT;
BEGIN
  IF coalesce(p_totals->>'shipping_rate', '') <> '' THEN
    UPDATE commerce.orders SET shipping_method = left(p_totals->>'shipping_rate', 80) WHERE id = p_order AND tenant_id = p_tenant;
  END IF;
  INSERT INTO commerce.preorders (tenant_id, order_id, invoice_id, item_id, name, quantity, ships_on)
  SELECT p_tenant, p_order, p_invoice, (l->>'preorder_item_id')::uuid, min(i.name), sum((l->>'quantity')::numeric)::int,
    min((commerce.sf_product_of(p_tenant, (l->>'preorder_item_id')::uuid)).preorder_ships_on)
  FROM accounting.invoices inv
  CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
  JOIN inventory.items i ON i.id = (l->>'preorder_item_id')::uuid AND i.tenant_id = p_tenant
  WHERE inv.id = p_invoice AND inv.tenant_id = p_tenant AND coalesce(l->>'preorder_item_id', '') <> ''
  GROUP BY (l->>'preorder_item_id')::uuid;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n > 0 THEN
    UPDATE commerce.orders SET note = left('PRE-ORDER: some items ship when they arrive. ' || coalesce(note, ''), 528)
      WHERE id = p_order AND tenant_id = p_tenant;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION commerce.sf_order_preorders(p_order uuid)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_agg(json_build_object('name', name, 'quantity', quantity, 'ships_on', ships_on) ORDER BY name)
  FROM commerce.preorders WHERE order_id = p_order AND status <> 'cancelled';
$$;

-- Put the item back on the invoice line, so the invoice stock sync takes the stock and books the cost
CREATE OR REPLACE FUNCTION commerce.preorder_release_row(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pr commerce.preorders; inv accounting.invoices; v_have INT; v_name TEXT; v_lines JSONB;
BEGIN
  SELECT * INTO pr FROM commerce.preorders WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pr.status <> 'open' THEN RAISE EXCEPTION 'This pre-order is already %', pr.status; END IF;
  SELECT quantity, name INTO v_have, v_name FROM inventory.items WHERE id = pr.item_id AND tenant_id = pr.tenant_id FOR UPDATE;
  IF coalesce(v_have, 0) < pr.quantity THEN
    RAISE EXCEPTION 'Only % of % in stock for the pre-order of %. Receive the stock first.', greatest(coalesce(v_have, 0), 0), v_name, pr.quantity;
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = pr.invoice_id AND tenant_id = pr.tenant_id FOR UPDATE;
  IF FOUND AND inv.status <> 'void' THEN
    SELECT jsonb_agg(CASE WHEN l->>'preorder_item_id' = pr.item_id::text
        THEN (l - 'preorder_item_id') || jsonb_build_object('item_id', pr.item_id::text,
          'description', regexp_replace(coalesce(l->>'description', ''), ' \(pre-order\)$', ''))
        ELSE l END ORDER BY n)
      INTO v_lines FROM jsonb_array_elements(inv.line_items) WITH ORDINALITY x(l, n);
    UPDATE accounting.invoices SET line_items = v_lines, updated_at = now() WHERE id = inv.id;
  END IF;
  UPDATE commerce.preorders SET status = 'released', released_at = now(), released_by = auth.uid() WHERE id = pr.id;
END $$;

CREATE OR REPLACE FUNCTION commerce.release_preorder(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pr commerce.preorders; o commerce.orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pr FROM commerce.preorders WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = pr.order_id;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'Order #% is %', o.number, o.status; END IF;
  PERFORM commerce.preorder_release_row(pr.id);
  RETURN json_build_object('id', pr.id, 'order', o.number, 'status', 'released');
END $$;

-- Order status: shipping releases open pre-orders (needs the stock); cancel or refund cancels them
CREATE OR REPLACE FUNCTION commerce.preorder_on_order_status()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NULL; END IF;
  IF NEW.status IN ('cancelled', 'refunded') THEN
    UPDATE commerce.preorders SET status = 'cancelled' WHERE order_id = NEW.id AND status = 'open';
  ELSIF NEW.status = 'shipped' THEN
    FOR r IN SELECT id FROM commerce.preorders WHERE order_id = NEW.id AND status = 'open' ORDER BY created_at LOOP
      PERFORM commerce.preorder_release_row(r.id);
    END LOOP;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS preorder_order_status ON commerce.orders;
CREATE TRIGGER preorder_order_status AFTER UPDATE OF status ON commerce.orders
  FOR EACH ROW EXECUTE FUNCTION commerce.preorder_on_order_status();

-- =====================================================================================================
-- Shipping zones and rates
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.shipping_zones_on(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM commerce.shipping_zones z JOIN commerce.shipping_rates r ON r.zone_id = z.id AND r.active
                 WHERE z.tenant_id = p_tenant AND z.active);
$$;

-- The options for an address: the most specific matching zone, then its rates that fit the order value and weight
CREATE OR REPLACE FUNCTION commerce.shipping_options(p_tenant uuid, p_country text, p_postcode text, p_subtotal numeric, p_weight numeric)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE z commerce.shipping_zones; v_country TEXT := lower(btrim(coalesce(p_country, ''))); v_pc TEXT := upper(regexp_replace(coalesce(p_postcode, ''), '\s', '', 'g'));
BEGIN
  IF NOT commerce.shipping_zones_on(p_tenant) THEN RETURN jsonb_build_object('zones_on', false, 'zone', NULL, 'rates', '[]'::jsonb); END IF;
  SELECT * INTO z FROM commerce.shipping_zones sz
  WHERE sz.tenant_id = p_tenant AND sz.active
    AND EXISTS (SELECT 1 FROM commerce.shipping_rates r WHERE r.zone_id = sz.id AND r.active)
    AND (cardinality(sz.countries) = 0 OR v_country = ANY (SELECT lower(btrim(c)) FROM unnest(sz.countries) c))
    AND (cardinality(sz.postcodes) = 0 OR (v_pc <> '' AND EXISTS (SELECT 1 FROM unnest(sz.postcodes) pc
          WHERE btrim(pc) <> '' AND v_pc LIKE upper(regexp_replace(pc, '\s', '', 'g')) || '%')))
  ORDER BY (cardinality(sz.postcodes) = 0), (cardinality(sz.countries) = 0), sz.sort, sz.name
  LIMIT 1;
  IF z.id IS NULL THEN RETURN jsonb_build_object('zones_on', true, 'zone', NULL, 'rates', '[]'::jsonb); END IF;
  RETURN jsonb_build_object('zones_on', true, 'zone', z.name, 'rates', coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name,
        'price', CASE WHEN r.free_over IS NOT NULL AND coalesce(p_subtotal, 0) >= r.free_over THEN 0 ELSE r.price END,
        'list_price', r.price, 'free_over', r.free_over, 'days_min', r.days_min, 'days_max', r.days_max)
      ORDER BY r.sort, CASE WHEN r.free_over IS NOT NULL AND coalesce(p_subtotal, 0) >= r.free_over THEN 0 ELSE r.price END, r.name)
    FROM commerce.shipping_rates r
    WHERE r.zone_id = z.id AND r.active
      AND (r.min_order IS NULL OR coalesce(p_subtotal, 0) >= r.min_order)
      AND (r.max_order IS NULL OR coalesce(p_subtotal, 0) <= r.max_order)
      AND (r.min_weight IS NULL OR coalesce(p_weight, 0) >= r.min_weight)
      AND (r.max_weight IS NULL OR coalesce(p_weight, 0) <= r.max_weight)), '[]'::jsonb));
END $$;

-- Weight of cart lines in kg (items without a weight count as 0)
CREATE OR REPLACE FUNCTION commerce.sf_lines_weight(p_tenant uuid, p_lines jsonb)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(coalesce(i.weight_kg, 0) * (l->>'quantity')::numeric), 0)
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_lines) = 'array' THEN p_lines ELSE '[]'::jsonb END) l
  JOIN inventory.items i ON i.tenant_id = p_tenant AND i.id::text = lower(l->>'item_id')
  WHERE l->>'quantity' ~ '^[0-9]{1,4}$';
$$;

-- Checkout (delivery): price the chosen shipping option. With no zones the totals stay as they are (flat fee).
CREATE OR REPLACE FUNCTION commerce.sf_shipping_apply(p_tenant uuid, p_data jsonb, p_totals jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_opts JSONB; v_rate JSONB; v_old NUMERIC; v_ship NUMERIC; v_saved NUMERIC := 0; v_id TEXT := coalesce(p_data->>'shipping_rate_id', '');
BEGIN
  IF NOT commerce.shipping_zones_on(p_tenant) THEN RETURN p_totals; END IF;
  v_opts := commerce.shipping_options(p_tenant, p_data->>'country', p_data->>'postcode',
    coalesce((p_totals->>'subtotal')::numeric, 0), commerce.sf_lines_weight(p_tenant, p_totals->'lines'));
  IF jsonb_array_length(v_opts->'rates') = 0 THEN
    RAISE EXCEPTION 'We do not deliver to this address yet. Check the country and postcode, or choose pickup if the shop offers it.';
  END IF;
  SELECT r INTO v_rate FROM jsonb_array_elements(v_opts->'rates') r WHERE r->>'id' = v_id;
  IF v_rate IS NULL AND jsonb_array_length(v_opts->'rates') = 1 AND v_id = '' THEN v_rate := v_opts->'rates'->0; END IF;
  IF v_rate IS NULL THEN RAISE EXCEPTION 'Choose a delivery option for this address'; END IF;
  v_old := coalesce((p_totals->>'shipping')::numeric, 0);
  v_ship := (v_rate->>'price')::numeric;
  IF p_totals->>'kind' = 'free_shipping' AND coalesce(p_totals->>'code_id', '') <> '' THEN v_saved := v_ship; v_ship := 0; END IF;
  RETURN p_totals || jsonb_build_object('shipping', v_ship, 'shipping_saved', v_saved,
    'total', coalesce((p_totals->>'total')::numeric, 0) - v_old + v_ship,
    'shipping_rate', v_rate->>'name', 'shipping_rate_id', v_rate->>'id');
END $$;

-- =====================================================================================================
-- Staff RPCs: shipping
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.shipping_setup(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN json_build_object(
    'currency', s.currency, 'shipping_fee', s.shipping_fee, 'free_shipping_over', s.free_shipping_over,
    'zones_on', commerce.shipping_zones_on(p_tenant),
    'no_weight', (SELECT count(*) FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
                  WHERE p.tenant_id = p_tenant AND p.online AND i.weight_kg IS NULL),
    'zones', coalesce((SELECT json_agg(json_build_object('id', z.id, 'name', z.name, 'countries', z.countries, 'postcodes', z.postcodes,
        'sort', z.sort, 'active', z.active,
        'rates', coalesce((SELECT json_agg(json_build_object('id', r.id, 'zone_id', r.zone_id, 'name', r.name, 'price', r.price,
            'free_over', r.free_over, 'min_order', r.min_order, 'max_order', r.max_order, 'min_weight', r.min_weight,
            'max_weight', r.max_weight, 'days_min', r.days_min, 'days_max', r.days_max, 'sort', r.sort, 'active', r.active)
            ORDER BY r.sort, r.price, r.name) FROM commerce.shipping_rates r WHERE r.zone_id = z.id), '[]'::json),
        'orders_30d', (SELECT count(*) FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.channel = 'online'
          AND o.created_at > now() - interval '30 days' AND o.shipping_method IN (SELECT r2.name FROM commerce.shipping_rates r2 WHERE r2.zone_id = z.id)))
      ORDER BY (cardinality(z.postcodes) = 0), (cardinality(z.countries) = 0), z.sort, z.name)
      FROM commerce.shipping_zones z WHERE z.tenant_id = p_tenant), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION commerce.sf_text_list(p jsonb, p_max int, p_len int, p_what text)
RETURNS text[] LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v TEXT[];
BEGIN
  IF p IS NULL OR jsonb_typeof(p) = 'null' THEN RETURN '{}'; END IF;
  IF jsonb_typeof(p) = 'string' THEN
    SELECT coalesce(array_agg(DISTINCT btrim(x)), '{}') INTO v FROM regexp_split_to_table(p #>> '{}', '[,\n;]') x WHERE btrim(x) <> '';
  ELSIF jsonb_typeof(p) = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT btrim(x)), '{}') INTO v FROM jsonb_array_elements_text(p) x WHERE btrim(x) <> '';
  ELSE
    RAISE EXCEPTION 'Check the %', p_what;
  END IF;
  IF cardinality(v) > p_max THEN RAISE EXCEPTION 'Add up to % %', p_max, p_what; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v) x WHERE char_length(x) > p_len) THEN RAISE EXCEPTION 'Each of the % can be up to % characters', p_what, p_len; END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.save_shipping_zone(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := commerce.sf_uuid(p_data->>'id'); v_name TEXT := commerce.clean(p_data->>'name', 81); z commerce.shipping_zones;
  v_countries TEXT[]; v_postcodes TEXT[];
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF v_name IS NULL OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Give the zone a name (up to 80 characters)'; END IF;
  v_countries := commerce.sf_text_list(p_data->'countries', 300, 60, 'countries');
  v_postcodes := commerce.sf_text_list(p_data->'postcodes', 500, 12, 'postcode starts');
  IF EXISTS (SELECT 1 FROM commerce.shipping_zones WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a zone called %', v_name;
  END IF;
  IF v_id IS NULL THEN
    IF (SELECT count(*) FROM commerce.shipping_zones WHERE tenant_id = p_tenant) >= 100 THEN RAISE EXCEPTION 'A shop can have up to 100 zones'; END IF;
    INSERT INTO commerce.shipping_zones (tenant_id, name, countries, postcodes, sort, active)
      VALUES (p_tenant, v_name, v_countries, v_postcodes, coalesce(commerce.to_int(p_data->'sort', 'the order'), 0), coalesce((p_data->>'active')::boolean, true))
      RETURNING * INTO z;
  ELSE
    UPDATE commerce.shipping_zones SET name = v_name, countries = v_countries, postcodes = v_postcodes,
        sort = coalesce(commerce.to_int(p_data->'sort', 'the order'), sort), active = coalesce((p_data->>'active')::boolean, active), updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO z;
    IF z.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN json_build_object('id', z.id, 'name', z.name);
END $$;

CREATE OR REPLACE FUNCTION commerce.delete_shipping_zone(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.shipping_zones WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION commerce.save_shipping_rate(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := commerce.sf_uuid(p_data->>'id'); v_zone UUID := commerce.sf_uuid(p_data->>'zone_id');
  v_name TEXT := commerce.clean(p_data->>'name', 81); r commerce.shipping_rates;
  v_price NUMERIC := coalesce(commerce.to_num(p_data->'price', 'the price'), 0);
  v_free NUMERIC := commerce.to_num(p_data->'free_over', 'the free over amount');
  v_min NUMERIC := commerce.to_num(p_data->'min_order', 'the smallest order');
  v_max NUMERIC := commerce.to_num(p_data->'max_order', 'the largest order');
  v_wmin NUMERIC := commerce.to_num(p_data->'min_weight', 'the lowest weight');
  v_wmax NUMERIC := commerce.to_num(p_data->'max_weight', 'the highest weight');
  v_dmin INT := commerce.to_int(p_data->'days_min', 'the fastest days');
  v_dmax INT := commerce.to_int(p_data->'days_max', 'the slowest days');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF v_name IS NULL OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Name the option, for example Standard or Express'; END IF;
  IF v_price < 0 OR v_price >= 100000 THEN RAISE EXCEPTION 'Enter a price from 0 to 99999'; END IF;
  IF v_free IS NOT NULL AND v_free <= 0 THEN RAISE EXCEPTION 'Free over must be more than 0, or leave it empty'; END IF;
  IF v_min IS NOT NULL AND v_min < 0 OR v_max IS NOT NULL AND v_max <= 0 THEN RAISE EXCEPTION 'Order values must be more than 0'; END IF;
  IF v_min IS NOT NULL AND v_max IS NOT NULL AND v_max <= v_min THEN RAISE EXCEPTION 'The largest order must be more than the smallest'; END IF;
  IF v_wmin IS NOT NULL AND v_wmin < 0 OR v_wmax IS NOT NULL AND v_wmax <= 0 THEN RAISE EXCEPTION 'Weights must be more than 0'; END IF;
  IF v_wmin IS NOT NULL AND v_wmax IS NOT NULL AND v_wmax <= v_wmin THEN RAISE EXCEPTION 'The highest weight must be more than the lowest'; END IF;
  IF v_dmin IS NOT NULL AND (v_dmin < 0 OR v_dmin > 365) OR v_dmax IS NOT NULL AND (v_dmax < 0 OR v_dmax > 365) THEN RAISE EXCEPTION 'Delivery days must be from 0 to 365'; END IF;
  IF v_dmin IS NOT NULL AND v_dmax IS NOT NULL AND v_dmax < v_dmin THEN RAISE EXCEPTION 'The slowest days must be the same or more than the fastest'; END IF;
  IF v_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM commerce.shipping_zones WHERE id = v_zone AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a zone'; END IF;
    IF (SELECT count(*) FROM commerce.shipping_rates WHERE zone_id = v_zone) >= 30 THEN RAISE EXCEPTION 'A zone can have up to 30 options'; END IF;
    INSERT INTO commerce.shipping_rates (tenant_id, zone_id, name, price, free_over, min_order, max_order, min_weight, max_weight, days_min, days_max, sort, active)
      VALUES (p_tenant, v_zone, v_name, round(v_price, 2), round(v_free, 2), round(v_min, 2), round(v_max, 2), v_wmin, v_wmax, v_dmin, v_dmax,
        coalesce(commerce.to_int(p_data->'sort', 'the order'), 0), coalesce((p_data->>'active')::boolean, true))
      RETURNING * INTO r;
  ELSE
    UPDATE commerce.shipping_rates SET name = v_name, price = round(v_price, 2), free_over = round(v_free, 2), min_order = round(v_min, 2),
        max_order = round(v_max, 2), min_weight = v_wmin, max_weight = v_wmax, days_min = v_dmin, days_max = v_dmax,
        sort = coalesce(commerce.to_int(p_data->'sort', 'the order'), sort), active = coalesce((p_data->>'active')::boolean, active), updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN json_build_object('id', r.id, 'name', r.name);
END $$;

CREATE OR REPLACE FUNCTION commerce.delete_shipping_rate(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.shipping_rates WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- "Try an address" on the setup page
CREATE OR REPLACE FUNCTION commerce.shipping_try(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN commerce.shipping_options(p_tenant, left(p_data->>'country', 60), left(p_data->>'postcode', 20),
    coalesce(commerce.to_num(p_data->'subtotal', 'the order value'), 0), coalesce(commerce.to_num(p_data->'weight', 'the weight'), 0));
END $$;

-- =====================================================================================================
-- Staff RPCs: sale prices, pre-orders, stock alerts, wishlists
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.offers_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN json_build_object(
    'currency', s.currency, 'shop', json_build_object('slug', s.slug, 'enabled', s.enabled),
    'email_connected', accounting.email_connected(),
    'products', coalesce((SELECT json_agg(json_build_object(
        'item_id', i.id, 'name', i.name, 'sku', i.sku, 'price', round(coalesce(i.price, 0), 2), 'quantity', i.quantity, 'online', p.online,
        'has_options', EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = i.id AND v.active),
        'kit', EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = i.id),
        'sale_kind', p.sale_kind, 'sale_value', p.sale_value, 'sale_starts_at', p.sale_starts_at, 'sale_ends_at', p.sale_ends_at,
        'sale_live', commerce.sale_active(p), 'now_price', commerce.online_price(p_tenant, i.id),
        'preorder', p.preorder, 'preorder_limit', p.preorder_limit, 'preorder_ships_on', p.preorder_ships_on, 'preorder_note', p.preorder_note,
        'open_preorders', (SELECT coalesce(sum(pr.quantity), 0) FROM commerce.preorders pr WHERE pr.tenant_id = p_tenant AND pr.status = 'open'
                           AND (pr.item_id = i.id OR commerce.variant_parent(pr.item_id) = i.id)),
        'alerts', (SELECT count(*) FROM commerce.stock_alerts a WHERE a.tenant_id = p_tenant AND a.status = 'waiting'
                   AND (a.item_id = i.id OR commerce.variant_parent(a.item_id) = i.id)),
        'wished', (SELECT count(*) FROM commerce.wishlists w WHERE w.tenant_id = p_tenant AND i.id = ANY (w.items) AND w.updated_at > now() - interval '180 days'))
      ORDER BY p.sort, i.name)
      FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id AND i.tenant_id = p.tenant_id
      WHERE p.tenant_id = p_tenant AND NOT EXISTS (SELECT 1 FROM commerce.product_variants cv WHERE cv.item_id = i.id AND cv.active)), '[]'::json),
    'preorders', coalesce((SELECT json_agg(json_build_object(
        'id', pr.id, 'order_id', pr.order_id, 'number', o.number, 'customer', o.customer_name, 'email', o.email, 'order_status', o.status,
        'name', pr.name, 'item_id', pr.item_id, 'quantity', pr.quantity, 'ships_on', pr.ships_on, 'status', pr.status,
        'in_stock', greatest(i.quantity, 0), 'can_release', pr.status = 'open' AND i.quantity >= pr.quantity,
        'created_at', pr.created_at, 'released_at', pr.released_at)
      ORDER BY (pr.status = 'open') DESC, pr.created_at)
      FROM commerce.preorders pr JOIN commerce.orders o ON o.id = pr.order_id JOIN inventory.items i ON i.id = pr.item_id
      WHERE pr.tenant_id = p_tenant AND (pr.status = 'open' OR pr.created_at > now() - interval '60 days')), '[]'::json),
    'alerts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'item_id', a.item_id, 'name', i.name, 'email', a.email,
        'status', a.status, 'in_stock', greatest(i.quantity, 0), 'created_at', a.created_at, 'sent_at', a.sent_at)
      ORDER BY (a.status = 'waiting') DESC, a.created_at DESC)
      FROM (SELECT * FROM commerce.stock_alerts WHERE tenant_id = p_tenant AND (status = 'waiting' OR created_at > now() - interval '60 days')
            ORDER BY created_at DESC LIMIT 500) a JOIN inventory.items i ON i.id = a.item_id), '[]'::json),
    'wishlists', (SELECT count(*) FROM commerce.wishlists w WHERE w.tenant_id = p_tenant AND cardinality(w.items) > 0 AND w.updated_at > now() - interval '180 days'));
END $$;

CREATE OR REPLACE FUNCTION commerce.save_product_offer(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.products; v_kind TEXT := nullif(btrim(coalesce(p_data->>'sale_kind', '')), '');
  v_value NUMERIC := commerce.to_num(p_data->'sale_value', 'the sale');
  v_start TIMESTAMPTZ; v_end TIMESTAMPTZ; v_ships DATE; v_limit INT := commerce.to_int(p_data->'preorder_limit', 'the pre-order limit');
  v_note TEXT := commerce.clean(p_data->>'preorder_note', 201); v_pre BOOLEAN := coalesce((p_data->>'preorder')::boolean, false); v_price NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  SELECT * INTO p FROM commerce.products WHERE tenant_id = p_tenant AND item_id = p_item FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add this item to the shop first (Shop > Products)'; END IF;
  SELECT round(coalesce(price, 0), 2) INTO v_price FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  BEGIN
    v_start := nullif(p_data->>'sale_starts_at', '')::timestamptz;
    v_end := nullif(p_data->>'sale_ends_at', '')::timestamptz;
    v_ships := nullif(p_data->>'preorder_ships_on', '')::date;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Check the dates';
  END;
  IF v_kind IS NULL THEN
    v_value := NULL; v_start := NULL; v_end := NULL;
  ELSE
    IF v_kind NOT IN ('price', 'percent') THEN RAISE EXCEPTION 'Choose a sale price or a percent off'; END IF;
    IF v_value IS NULL OR v_value <= 0 THEN RAISE EXCEPTION 'Enter the sale price or percent off'; END IF;
    IF v_kind = 'percent' AND (v_value < 1 OR v_value > 90) THEN RAISE EXCEPTION 'Percent off must be from 1 to 90'; END IF;
    IF v_kind = 'price' AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = p_item AND v.active) AND v_value >= v_price THEN
      RAISE EXCEPTION 'The sale price must be less than the normal price (%)', to_char(v_price, 'FM999999990.00');
    END IF;
    IF v_end IS NOT NULL AND v_start IS NOT NULL AND v_end <= v_start THEN RAISE EXCEPTION 'The sale must end after it starts'; END IF;
    IF v_end IS NOT NULL AND v_end <= now() THEN RAISE EXCEPTION 'The end date has passed. Pick a later one, or turn the sale off.'; END IF;
  END IF;
  IF v_pre THEN
    IF EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = p_item) THEN RAISE EXCEPTION 'Kits cannot be pre-ordered. Turn on pre-orders for the items in it instead.'; END IF;
    IF v_limit IS NOT NULL AND (v_limit < 1 OR v_limit > 100000) THEN RAISE EXCEPTION 'The pre-order limit must be from 1 to 100000, or empty for no limit'; END IF;
    IF char_length(v_note) > 200 THEN RAISE EXCEPTION 'Keep the pre-order note under 200 characters'; END IF;
  ELSE
    v_limit := NULL;
  END IF;
  UPDATE commerce.products SET sale_kind = v_kind, sale_value = round(v_value, 2), sale_starts_at = v_start, sale_ends_at = v_end,
      preorder = v_pre, preorder_limit = v_limit, preorder_ships_on = CASE WHEN v_pre THEN v_ships END, preorder_note = CASE WHEN v_pre THEN v_note END,
      updated_at = now()
    WHERE tenant_id = p_tenant AND item_id = p_item RETURNING * INTO p;
  RETURN json_build_object('item_id', p.item_id, 'now_price', commerce.online_price(p_tenant, p_item), 'sale_live', commerce.sale_active(p), 'preorder', p.preorder);
END $$;

CREATE OR REPLACE FUNCTION commerce.cancel_stock_alert(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE commerce.stock_alerts SET status = 'cancelled' WHERE id = p_id AND tenant_id = p_tenant AND status = 'waiting';
  IF NOT FOUND THEN RAISE EXCEPTION 'This alert is not waiting any more'; END IF;
END $$;

-- =====================================================================================================
-- Public (storefront) RPCs
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.sf_shop(p_slug text)
RETURNS commerce.settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  RETURN s;
END $$;

-- Delivery options for an address and cart, before checkout
CREATE OR REPLACE FUNCTION commerce.shop_shipping_quote(p_slug text, p_data jsonb)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); v_lines JSONB; v_sub NUMERIC; v_opts JSONB;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RETURN json_build_object('zones_on', false, 'rates', '[]'::json); END IF;
  IF NOT commerce.shipping_zones_on(s.tenant_id) THEN RETURN json_build_object('zones_on', false, 'rates', '[]'::json); END IF;
  v_lines := CASE WHEN jsonb_typeof(p_data->'lines') = 'array' THEN p_data->'lines' ELSE '[]'::jsonb END;
  SELECT coalesce(sum(commerce.online_price(s.tenant_id, i.id) * (x.l->>'quantity')::int), 0) INTO v_sub
  FROM (SELECT l FROM jsonb_array_elements(v_lines) l LIMIT 50) x
  JOIN inventory.items i ON i.tenant_id = s.tenant_id AND i.id::text = lower(x.l->>'item_id')
  WHERE x.l->>'quantity' ~ '^[0-9]{1,3}$';
  v_opts := commerce.shipping_options(s.tenant_id, left(p_data->>'country', 60), left(p_data->>'postcode', 20), v_sub, commerce.sf_lines_weight(s.tenant_id, v_lines));
  RETURN json_build_object('zones_on', true, 'matched', v_opts->>'zone' IS NOT NULL,
    'rates', (SELECT coalesce(json_agg(json_build_object('id', r->>'id', 'name', r->>'name', 'price', (r->>'price')::numeric,
        'free_over', (r->>'free_over')::numeric, 'days_min', (r->>'days_min')::int, 'days_max', (r->>'days_max')::int)), '[]'::json)
      FROM jsonb_array_elements(v_opts->'rates') r));
END $$;

-- "Email me when it is back"
CREATE OR REPLACE FUNCTION commerce.shop_notify_stock(p_slug text, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); v_email TEXT := lower(commerce.clean(p_data->>'email', 255));
  v_item UUID := commerce.sf_uuid(p_data->>'item_id');
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' OR coalesce(btrim(p_data->>'website'), '') <> '' THEN
    RAISE EXCEPTION 'Something went wrong. Please try again.';
  END IF;
  IF v_email IS NULL OR char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF v_item IS NULL OR NOT (
       EXISTS (SELECT 1 FROM commerce.products p WHERE p.tenant_id = s.tenant_id AND p.item_id = v_item AND p.online)
    OR EXISTS (SELECT 1 FROM commerce.product_variants v JOIN commerce.products p ON p.tenant_id = v.tenant_id AND p.item_id = v.product_item_id
               WHERE v.tenant_id = s.tenant_id AND v.item_id = v_item AND v.active AND p.online)) THEN
    RAISE EXCEPTION 'This product is no longer sold here';
  END IF;
  IF (SELECT count(*) FROM commerce.stock_alerts WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 300
     OR (SELECT count(*) FROM commerce.stock_alerts WHERE tenant_id = s.tenant_id AND lower(email) = v_email AND status = 'waiting') >= 20 THEN
    RAISE EXCEPTION 'You have asked for a lot of alerts. Please try again later.';
  END IF;
  IF NOT coalesce(marketing.suppressed(s.tenant_id, v_email), false) THEN
    INSERT INTO commerce.stock_alerts (tenant_id, item_id, email) VALUES (s.tenant_id, v_item, v_email)
      ON CONFLICT (tenant_id, item_id, lower(email)) WHERE status = 'waiting' DO NOTHING;
  END IF;
  RETURN json_build_object('ok', true);
END $$;

-- Wishlist copy for sharing (anonymous, token only)
CREATE OR REPLACE FUNCTION commerce.shop_save_wishlist(p_slug text, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); v_token TEXT := p_data->>'token'; v_items UUID[]; w commerce.wishlists;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RETURN json_build_object('token', NULL); END IF;
  SELECT coalesce(array_agg(DISTINCT p.item_id), '{}') INTO v_items
  FROM (SELECT x FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'items') = 'array' THEN p_data->'items' ELSE '[]'::jsonb END) x LIMIT 100) l
  JOIN commerce.products p ON p.tenant_id = s.tenant_id AND p.online AND p.item_id::text = lower(l.x);
  IF coalesce(v_token, '') ~ '^[0-9a-f]{32}$' THEN
    UPDATE commerce.wishlists SET items = v_items, updated_at = now() WHERE token = v_token AND tenant_id = s.tenant_id RETURNING * INTO w;
  END IF;
  IF w.id IS NULL THEN
    IF cardinality(v_items) = 0 THEN RETURN json_build_object('token', NULL); END IF;
    IF (SELECT count(*) FROM commerce.wishlists WHERE tenant_id = s.tenant_id AND created_at > now() - interval '1 hour') >= 300 THEN
      RETURN json_build_object('token', NULL);
    END IF;
    INSERT INTO commerce.wishlists (tenant_id, items) VALUES (s.tenant_id, v_items) RETURNING * INTO w;
  END IF;
  RETURN json_build_object('token', w.token, 'items', w.items);
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_wishlist(p_slug text, p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.sf_shop(p_slug); w commerce.wishlists;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO w FROM commerce.wishlists WHERE token = p_token AND tenant_id = s.tenant_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN json_build_object('token', w.token, 'items', w.items);
END $$;

-- =====================================================================================================
-- Back-in-stock emails (cron)
-- =====================================================================================================

CREATE OR REPLACE FUNCTION commerce.stock_alert_tick()
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a RECORD; v_send BIGINT; v_url TEXT; v_msg TEXT; v_subject TEXT; n INT := 0;
BEGIN
  UPDATE commerce.stock_alerts SET status = 'cancelled' WHERE status = 'waiting' AND created_at < now() - interval '180 days';
  IF NOT accounting.email_connected() THEN RETURN json_build_object('sent', 0, 'connected', false); END IF;
  FOR a IN
    SELECT al.*, i.name AS item_name, s.slug, coalesce(s.shop_name, marketing.company_name(al.tenant_id)) AS shop,
      coalesce(pp.slug, pp.item_id::text) AS product_key
    FROM commerce.stock_alerts al
    JOIN inventory.items i ON i.id = al.item_id
    JOIN commerce.settings s ON s.tenant_id = al.tenant_id AND s.enabled
    JOIN commerce.products pp ON pp.tenant_id = al.tenant_id AND pp.item_id = coalesce(commerce.variant_parent(al.item_id), al.item_id) AND pp.online
    WHERE al.status = 'waiting'
      AND coalesce(commerce.bundle_available(al.tenant_id, i.id), i.quantity) - commerce.preorder_open_qty(al.tenant_id, i.id) > 0
    ORDER BY al.created_at LIMIT 500
    FOR UPDATE OF al SKIP LOCKED
  LOOP
    BEGIN
      IF coalesce(demo.is_demo_tenant(a.tenant_id), false) OR marketing.suppressed(a.tenant_id, a.email) THEN
        UPDATE commerce.stock_alerts SET status = 'cancelled' WHERE id = a.id;
        CONTINUE;
      END IF;
      v_url := accounting.app_url() || '/shop/' || a.slug || '/p/' || a.product_key;
      v_subject := left(a.item_name || ' is back in stock at ' || a.shop, 200);
      v_msg := 'Hi,' || E'\n\n' || 'You asked us to tell you when ' || a.item_name || ' was back. It is in stock at ' || a.shop
        || ' now. Stock can go quickly, so order soon if you still want it.';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, html, text_body, links, created_by)
      VALUES (a.tenant_id, 'campaign', 'email', a.email, NULL, v_subject,
        commerce.growth_email(a.tenant_id, 'Back in stock', v_msg, '', 'See ' || left(a.item_name, 60)),
        v_msg || E'\n\n' || 'See it: {{link:0}}' || E'\n\n' || 'Unsubscribe: {{unsubscribe}}',
        jsonb_build_array(jsonb_build_object('url', v_url, 'label', 'See ' || left(a.item_name, 60))), NULL)
      RETURNING id INTO v_send;
      UPDATE commerce.stock_alerts SET status = 'sent', send_id = v_send, sent_at = now() WHERE id = a.id;
      n := n + 1;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Stock alert % skipped: %', a.id, SQLERRM;
    END;
  END LOOP;
  RETURN json_build_object('sent', n, 'connected', true);
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'shop-stock-alerts') THEN
    PERFORM cron.unschedule('shop-stock-alerts');
  END IF;
  PERFORM cron.schedule('shop-stock-alerts', '*/10 * * * *', 'SELECT commerce.stock_alert_tick()');
END $$;

-- =====================================================================================================
-- Guarded patches of live functions (each text must be found exactly once; skipped when already applied)
-- =====================================================================================================

CREATE OR REPLACE FUNCTION public.m913_patch(p_fn regprocedure, p_marker text, p_pairs text[])
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE d TEXT := pg_get_functiondef(p_fn); i INT; a TEXT;
BEGIN
  IF position(p_marker IN d) > 0 THEN RETURN; END IF;
  FOR i IN 1 .. array_length(p_pairs, 1) BY 2 LOOP
    a := p_pairs[i];
    IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION '%: text not found once: %', p_fn, a; END IF;
    d := replace(d, a, p_pairs[i + 1]);
  END LOOP;
  EXECUTE d;
END $$;

-- 1. Checkout: pre-order lines on the invoice, then the shipping option and pre-orders recorded, both in the result
SELECT public.m913_patch('commerce.shop_checkout(text,jsonb)'::regprocedure, 'preorder_invoice_lines', ARRAY[
  'commerce.cc_checkout_lines(v_tenant, p_data, commerce.invoice_lines(v_lines, v_shipping))',
  'commerce.preorder_invoice_lines(v_tenant, commerce.cc_checkout_lines(v_tenant, p_data, commerce.invoice_lines(v_lines, v_shipping)))',
  'PERFORM commerce.cc_after_checkout(v_tenant, v_order, p_data);',
  'PERFORM commerce.cc_after_checkout(v_tenant, v_order, p_data);' || E'\n' || '  PERFORM commerce.sf_after_checkout(v_tenant, v_order, v_invoice, v_totals);',
  '''track_token'', commerce.order_track_token(v_order),',
  '''track_token'', commerce.order_track_token(v_order), ''preorders'', commerce.sf_order_preorders(v_order), ''shipping_method'', v_totals->>''shipping_rate'','
]);

-- 2. Delivery totals: shipping zones and rates
SELECT public.m913_patch('commerce.storefront_fulfilment_totals(uuid,jsonb,jsonb)'::regprocedure, 'sf_shipping_apply', ARRAY[
  'RETURN p_totals;', 'RETURN commerce.sf_shipping_apply(p_tenant, p_data, p_totals);'
]);

-- 3. Price and stock check: sale price online, pre-orders past the stock check
SELECT public.m913_patch('commerce.price_lines(uuid,jsonb,boolean)'::regprocedure, 'online_price', ARRAY[
  'v_price := round(coalesce(v_item.price, 0), 2);',
  'v_price := CASE WHEN p_online THEN commerce.online_price(p_tenant, v_item.id) ELSE round(coalesce(v_item.price, 0), 2) END;',
  'IF v_item.quantity <= 0 THEN',
  'IF v_item.quantity <= 0 AND NOT (p_online AND commerce.preorder_ok(p_tenant, v_item.id, v_want.qty::int)) THEN',
  'IF v_item.quantity < v_want.qty THEN',
  'IF v_item.quantity < v_want.qty AND NOT (p_online AND commerce.preorder_ok(p_tenant, v_item.id, v_want.qty::int)) THEN'
]);

-- 4. Shop list: sale prices, pre-order room, offer facts, zones flag
SELECT public.m913_patch('commerce.shop_info(text)'::regprocedure, 'sf_offer', ARRAY[
  '''shipping_fee'', s.shipping_fee, ''free_shipping_over'', s.free_shipping_over,',
  '''shipping_fee'', s.shipping_fee, ''free_shipping_over'', s.free_shipping_over, ''zones'', commerce.shipping_zones_on(s.tenant_id),',
  'ELSE round(coalesce(i.price, 0), 2) END, ''unit''',
  'ELSE commerce.online_price(s.tenant_id, i.id) END, ''unit''',
  'ELSE greatest(least(i.quantity, 99), 0) END,',
  'ELSE commerce.sf_available(s.tenant_id, i.id, i.quantity) END,',
  '''tax_rate'', CASE WHEN p.no_tax',
  '''offer'', commerce.sf_offer(s.tenant_id, i.id), ''tax_rate'', CASE WHEN p.no_tax',
  'min(round(vi.price, 2)) AS min_price, sum(greatest(vi.quantity, 0)) AS stock,',
  'min(commerce.online_price(s.tenant_id, vi.id)) AS min_price, sum(commerce.sf_available(s.tenant_id, vi.id, vi.quantity)) AS stock,',
  '''price'', round(vi.price, 2), ''available'', greatest(least(vi.quantity, 99), 0))',
  '''price'', commerce.online_price(s.tenant_id, vi.id), ''available'', commerce.sf_available(s.tenant_id, vi.id, vi.quantity), ''offer'', commerce.sf_offer(s.tenant_id, vi.id))'
]);

-- 5. Product meta (search engines, link previews): sale price
SELECT public.m913_patch('commerce.shop_page_meta(text,text,text)'::regprocedure, 'online_price', ARRAY[
  'SELECT min(round(vi.price, 2)), sum(greatest(vi.quantity, 0)) INTO v_price, v_avail',
  'SELECT min(commerce.online_price(s.tenant_id, vi.id)), sum(greatest(vi.quantity, 0)) INTO v_price, v_avail',
  'v_price := round(coalesce(r.price, 0), 2);',
  'v_price := commerce.online_price(s.tenant_id, r.id);'
]);

-- 6. Saved carts keep the price the shopper saw
SELECT public.m913_patch('commerce.shop_save_cart(text,jsonb)'::regprocedure, 'online_price', ARRAY[
  '''price'', round(i.price, 2)', '''price'', commerce.online_price(s.tenant_id, i.id)'
]);

DROP FUNCTION public.m913_patch(regprocedure, text, text[]);

-- =====================================================================================================
-- Grants
-- =====================================================================================================

REVOKE ALL ON FUNCTION commerce.sale_active(commerce.products), commerce.online_price(uuid, uuid), commerce.preorder_open_qty(uuid, uuid),
  commerce.sf_product_of(uuid, uuid), commerce.preorder_ok(uuid, uuid, int), commerce.sf_available(uuid, uuid, int), commerce.sf_offer(uuid, uuid),
  commerce.preorder_invoice_lines(uuid, jsonb), commerce.sf_after_checkout(uuid, uuid, uuid, jsonb), commerce.sf_order_preorders(uuid),
  commerce.preorder_release_row(uuid), commerce.preorder_on_order_status(), commerce.shipping_zones_on(uuid),
  commerce.shipping_options(uuid, text, text, numeric, numeric), commerce.sf_lines_weight(uuid, jsonb), commerce.sf_shipping_apply(uuid, jsonb, jsonb),
  commerce.sf_text_list(jsonb, int, int, text), commerce.sf_shop(text), commerce.stock_alert_tick() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shipping_setup(uuid), commerce.save_shipping_zone(uuid, jsonb), commerce.delete_shipping_zone(uuid, uuid),
  commerce.save_shipping_rate(uuid, jsonb), commerce.delete_shipping_rate(uuid, uuid), commerce.shipping_try(uuid, jsonb),
  commerce.offers_overview(uuid), commerce.save_product_offer(uuid, uuid, jsonb), commerce.release_preorder(uuid, uuid),
  commerce.cancel_stock_alert(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.shipping_setup(uuid), commerce.save_shipping_zone(uuid, jsonb), commerce.delete_shipping_zone(uuid, uuid),
  commerce.save_shipping_rate(uuid, jsonb), commerce.delete_shipping_rate(uuid, uuid), commerce.shipping_try(uuid, jsonb),
  commerce.offers_overview(uuid), commerce.save_product_offer(uuid, uuid, jsonb), commerce.release_preorder(uuid, uuid),
  commerce.cancel_stock_alert(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION commerce.shop_shipping_quote(text, jsonb), commerce.shop_notify_stock(text, jsonb), commerce.shop_save_wishlist(text, jsonb),
  commerce.shop_wishlist(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_shipping_quote(text, jsonb), commerce.shop_notify_stock(text, jsonb), commerce.shop_save_wishlist(text, jsonb),
  commerce.shop_wishlist(text, text) TO anon, authenticated;
