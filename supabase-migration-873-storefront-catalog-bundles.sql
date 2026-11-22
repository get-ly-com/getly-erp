-- 873: Storefront catalog (collections, search, product pages, order tracking) and product bundles / kits.
-- What already existed and is reused:
--   * The web shop is pages/shop/[slug] with commerce.shop_info and commerce.shop_checkout (064, 140, 806, 855).
--     shop_info is replaced here with the same output plus collections, product keys, extra photos and kit details.
--   * shop_checkout is patched in place (guarded text patch, like 855): one addition, the tracking token in the result.
--     Click and collect (855) keeps its three hooks; its stock check (cc_checkout_lines) is taught to look at kit parts.
--   * Stock leaves on the invoice (accounting.sync_invoice_stock). A kit has no stock of its own: each invoice line for a
--     kit is stamped with its parts (commerce.bundle_stamp_invoice, BEFORE trigger) and sync_invoice_stock takes the
--     parts instead (guarded patch, one call wrapped). Voiding the invoice puts the parts back the same way.
--   * Refunds with restock (commerce.refund_order) put the kit's parts back (guarded patch, one branch added).
--   * The availability check before checkout (commerce.price_lines) counts how many kits the parts can make.
--   * Manufacturing BOMs (mfg.boms) are for building stock ahead of time. A kit here is put together at the moment of sale.
-- New: commerce.collections, collection_items, bundles, bundle_components, order_links, track_attempts, product page
-- columns on commerce.products, staff RPCs, public RPCs.

-- ---------------------------------------------------------------- tables

-- Product page details on the existing products row
ALTER TABLE commerce.products
  ADD COLUMN IF NOT EXISTS slug TEXT CHECK (slug IS NULL OR slug ~ '^[a-z0-9]([a-z0-9-]{0,58}[a-z0-9])?$'),
  ADD COLUMN IF NOT EXISTS seo_title TEXT CHECK (char_length(seo_title) <= 70),
  ADD COLUMN IF NOT EXISTS seo_description TEXT CHECK (char_length(seo_description) <= 300),
  ADD COLUMN IF NOT EXISTS images TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(images) <= 8);
CREATE UNIQUE INDEX IF NOT EXISTS products_tenant_slug ON commerce.products (tenant_id, slug) WHERE slug IS NOT NULL;

-- Collections (categories) shown on the web shop
CREATE TABLE IF NOT EXISTS commerce.collections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  slug TEXT NOT NULL CHECK (slug ~ '^[a-z0-9]([a-z0-9-]{0,58}[a-z0-9])?$'),
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  description TEXT CHECK (char_length(description) <= 1000),
  image_url TEXT CHECK (image_url IS NULL OR (image_url ~ '^https://[^\s<>"'']+$' AND char_length(image_url) <= 500)),
  category_id UUID REFERENCES inventory.categories(id) ON DELETE SET NULL,
  seo_title TEXT CHECK (char_length(seo_title) <= 70),
  seo_description TEXT CHECK (char_length(seo_description) <= 300),
  sort INT NOT NULL DEFAULT 0 CHECK (sort BETWEEN -10000 AND 10000),
  online BOOLEAN NOT NULL DEFAULT true,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, slug)
);
CREATE INDEX IF NOT EXISTS collections_category ON commerce.collections (category_id);

CREATE TABLE IF NOT EXISTS commerce.collection_items (
  collection_id UUID NOT NULL REFERENCES commerce.collections(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sort INT NOT NULL DEFAULT 0,
  PRIMARY KEY (collection_id, item_id)
);
CREATE INDEX IF NOT EXISTS collection_items_item ON commerce.collection_items (item_id);
CREATE INDEX IF NOT EXISTS collection_items_tenant ON commerce.collection_items (tenant_id);

-- Bundles / kits: an Inventory item with no stock of its own, made of other items
CREATE TABLE IF NOT EXISTS commerce.bundles (
  item_id UUID PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pricing TEXT NOT NULL DEFAULT 'fixed' CHECK (pricing IN ('fixed', 'sum_less')),
  discount_kind TEXT NOT NULL DEFAULT 'percent' CHECK (discount_kind IN ('percent', 'amount')),
  discount_value NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (discount_value >= 0),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS bundles_tenant ON commerce.bundles (tenant_id);

CREATE TABLE IF NOT EXISTS commerce.bundle_components (
  bundle_item_id UUID NOT NULL REFERENCES commerce.bundles(item_id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE RESTRICT,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  quantity INT NOT NULL CHECK (quantity BETWEEN 1 AND 999),
  position INT NOT NULL DEFAULT 0,
  PRIMARY KEY (bundle_item_id, item_id),
  CHECK (bundle_item_id <> item_id)
);
CREATE INDEX IF NOT EXISTS bundle_components_item ON commerce.bundle_components (item_id);
CREATE INDEX IF NOT EXISTS bundle_components_tenant ON commerce.bundle_components (tenant_id);

-- Order tracking: a link token per order, and a log of lookups by number and email (for a rate limit)
CREATE TABLE IF NOT EXISTS commerce.order_links (
  order_id UUID PRIMARY KEY REFERENCES commerce.orders(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS order_links_tenant ON commerce.order_links (tenant_id);

CREATE TABLE IF NOT EXISTS commerce.track_attempts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  key TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS track_attempts_key ON commerce.track_attempts (tenant_id, key, created_at);

ALTER TABLE commerce.collections ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.collection_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.bundles ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.bundle_components ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.order_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.track_attempts ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['collections', 'collection_items', 'bundles', 'bundle_components', 'order_links'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON commerce.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON commerce.%I FOR SELECT USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
-- track_attempts: no policy, nobody reads it through the API
REVOKE ALL ON commerce.collections, commerce.collection_items, commerce.bundles, commerce.bundle_components,
  commerce.order_links, commerce.track_attempts FROM anon;
REVOKE ALL ON commerce.track_attempts FROM authenticated;
GRANT SELECT ON commerce.collections, commerce.collection_items, commerce.bundles, commerce.bundle_components TO authenticated;
REVOKE ALL ON commerce.order_links FROM authenticated;

-- ---------------------------------------------------------------- helpers

CREATE OR REPLACE FUNCTION commerce.sf_uuid(p_value text)
RETURNS uuid LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN btrim(coalesce(p_value, '')) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    THEN lower(btrim(p_value))::uuid END;
$$;

CREATE OR REPLACE FUNCTION commerce.sf_slugify(p_value text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT nullif(btrim(left(btrim(regexp_replace(lower(coalesce(p_value, '')), '[^a-z0-9]+', '-', 'g'), '-'), 60), '-'), '');
$$;

-- The parts of a kit as they are now: [{item_id, quantity, name}]
CREATE OR REPLACE FUNCTION commerce.bundle_parts_live(p_item uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_agg(jsonb_build_object('item_id', bc.item_id, 'quantity', bc.quantity, 'name', i.name) ORDER BY bc.position, i.name)
  FROM commerce.bundle_components bc JOIN inventory.items i ON i.id = bc.item_id
  WHERE bc.bundle_item_id = p_item;
$$;

-- The parts of a kit on a sale: as stamped on the invoice line when it was sold, else as the kit is now. NULL for other items.
CREATE OR REPLACE FUNCTION commerce.bundle_parts(p_tenant uuid, p_lines jsonb, p_item uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v JSONB;
BEGIN
  IF jsonb_typeof(p_lines) = 'array' THEN
    SELECT l->'bundle_components' INTO v FROM jsonb_array_elements(p_lines) l
      WHERE jsonb_typeof(l) = 'object' AND lower(l->>'item_id') = p_item::text AND jsonb_typeof(l->'bundle_components') = 'array'
      LIMIT 1;
    IF v IS NOT NULL AND jsonb_array_length(v) > 0 THEN RETURN v; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.bundles WHERE item_id = p_item AND tenant_id = p_tenant) THEN
    RETURN commerce.bundle_parts_live(p_item);
  END IF;
  RETURN NULL;
END $$;

-- How many kits the parts in stock can make. NULL when the item is not a kit.
CREATE OR REPLACE FUNCTION commerce.bundle_available(p_tenant uuid, p_item uuid)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN b.item_id IS NULL THEN NULL ELSE coalesce((
    SELECT min(floor(greatest(coalesce(i.quantity, 0), 0)::numeric / bc.quantity))::int
    FROM commerce.bundle_components bc JOIN inventory.items i ON i.id = bc.item_id
    WHERE bc.bundle_item_id = b.item_id), 0) END
  FROM (SELECT p_item AS q) x LEFT JOIN commerce.bundles b ON b.item_id = x.q AND b.tenant_id = p_tenant;
$$;

-- A kit's price: its own price, or the parts' prices less the discount
CREATE OR REPLACE FUNCTION commerce.bundle_price(p_item uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN b.pricing = 'fixed' THEN round(coalesce(i.price, 0), 2)
    ELSE greatest(round(CASE WHEN b.discount_kind = 'percent' THEN v.total * (1 - b.discount_value / 100) ELSE v.total - b.discount_value END, 2), 0) END
  FROM commerce.bundles b JOIN inventory.items i ON i.id = b.item_id
  CROSS JOIN LATERAL (SELECT coalesce(sum(round(coalesce(ci.price, 0), 2) * bc.quantity), 0) AS total
    FROM commerce.bundle_components bc JOIN inventory.items ci ON ci.id = bc.item_id WHERE bc.bundle_item_id = b.item_id) v
  WHERE b.item_id = p_item;
$$;

-- Invoice lines with each kit line swapped for its parts (for stock only; the invoice itself keeps the kit line)
CREATE OR REPLACE FUNCTION commerce.bundle_expand_lines(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_out JSONB := '[]'::jsonb; l JSONB; parts JSONB; c JSONB;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' THEN RETURN p_lines; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.bundles WHERE tenant_id = p_tenant)
     AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) e WHERE jsonb_typeof(e) = 'object' AND jsonb_typeof(e->'bundle_components') = 'array') THEN
    RETURN p_lines;
  END IF;
  FOR l IN SELECT e FROM jsonb_array_elements(p_lines) e LOOP
    parts := NULL;
    IF jsonb_typeof(l) = 'object' AND coalesce(l->>'item_id', '') <> '' THEN
      IF jsonb_typeof(l->'bundle_components') = 'array' AND jsonb_array_length(l->'bundle_components') > 0 THEN
        parts := l->'bundle_components';
      ELSIF commerce.sf_uuid(l->>'item_id') IS NOT NULL
            AND EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.tenant_id = p_tenant AND b.item_id = commerce.sf_uuid(l->>'item_id')) THEN
        parts := commerce.bundle_parts_live(commerce.sf_uuid(l->>'item_id'));
      END IF;
    END IF;
    IF parts IS NULL OR jsonb_array_length(parts) = 0 THEN
      v_out := v_out || jsonb_build_array(l);
    ELSE
      FOR c IN SELECT * FROM jsonb_array_elements(parts) LOOP
        v_out := v_out || jsonb_build_array(
          jsonb_build_object('item_id', c->>'item_id', 'quantity', (l->>'quantity')::numeric * (c->>'quantity')::numeric,
            'unit_price', 0, 'description', coalesce(c->>'name', l->>'description'), 'name', coalesce(c->>'name', l->>'description'))
          || CASE WHEN l ? 'location_id' THEN jsonb_build_object('location_id', l->'location_id') ELSE '{}'::jsonb END);
      END LOOP;
    END IF;
  END LOOP;
  RETURN v_out;
END $$;

-- BEFORE trigger on invoices: stamp each kit line with its parts, so later edits, voids and refunds use what was sold
CREATE OR REPLACE FUNCTION commerce.bundle_stamp_invoice()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF jsonb_typeof(NEW.line_items) IS DISTINCT FROM 'array' THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.bundles WHERE tenant_id = NEW.tenant_id) THEN RETURN NEW; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(NEW.line_items) l
    JOIN commerce.bundles b ON b.tenant_id = NEW.tenant_id AND b.item_id = commerce.sf_uuid(l->>'item_id')
    WHERE jsonb_typeof(l) = 'object' AND jsonb_typeof(l->'bundle_components') IS DISTINCT FROM 'array'
  ) THEN
    RETURN NEW;
  END IF;
  SELECT jsonb_agg(CASE WHEN b.item_id IS NOT NULL AND jsonb_typeof(l->'bundle_components') IS DISTINCT FROM 'array'
      THEN l || jsonb_build_object('bundle_components', coalesce(commerce.bundle_parts_live(b.item_id), '[]'::jsonb))
      ELSE l END ORDER BY n)
    INTO NEW.line_items
    FROM jsonb_array_elements(NEW.line_items) WITH ORDINALITY x(l, n)
    LEFT JOIN commerce.bundles b ON jsonb_typeof(l) = 'object' AND b.tenant_id = NEW.tenant_id AND b.item_id = commerce.sf_uuid(l->>'item_id');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS a_bundle_lines ON accounting.invoices;
CREATE TRIGGER a_bundle_lines BEFORE INSERT OR UPDATE OF line_items ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION commerce.bundle_stamp_invoice();

-- Put a refunded kit's parts back in stock; returns the stock value put back
CREATE OR REPLACE FUNCTION commerce.bundle_restock(p_tenant uuid, p_invoice uuid, p_parts jsonb, p_qty int, p_number int, p_name text)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c JSONB; v_item UUID; q INT; v_unit NUMERIC; v_cost NUMERIC; mv inventory.movements; v_total NUMERIC := 0;
BEGIN
  FOR c IN SELECT * FROM jsonb_array_elements(coalesce(p_parts, '[]'::jsonb)) LOOP
    v_item := commerce.sf_uuid(c->>'item_id');
    q := p_qty * coalesce((c->>'quantity')::int, 0);
    CONTINUE WHEN v_item IS NULL OR q <= 0;
    SELECT CASE WHEN -sum(change) > 0 THEN -sum(cost) / -sum(change) END INTO v_unit
      FROM inventory.movements WHERE invoice_id = p_invoice AND item_id = v_item;
    v_cost := round(coalesce(v_unit, (SELECT avg_cost FROM inventory.items WHERE id = v_item), 0) * q, 2);
    mv := inventory.move_stock_at(p_tenant, v_item, NULL, q, v_cost, left('Returned on order #' || p_number || ' (' || p_name || ')', 200), NULL, NULL, NULL);
    IF mv.cost <> 0 THEN
      PERFORM accounting.insert_entry(p_tenant, current_date, left('Stock returned on order #' || p_number || ' (' || coalesce(c->>'name', p_name) || ')', 200),
        'stock_adjustment', mv.id, NULL, accounting.transfer_lines(p_tenant, '1400', '5000', mv.cost));
    END IF;
    v_total := v_total + mv.cost;
  END LOOP;
  RETURN v_total;
END $$;

-- A part's price changed: kits priced from their parts follow
CREATE OR REPLACE FUNCTION commerce.bundle_reprice()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE inventory.items b SET price = commerce.bundle_price(b.id), updated_at = now()
    WHERE b.id IN (SELECT bc.bundle_item_id FROM commerce.bundle_components bc
                   JOIN commerce.bundles bu ON bu.item_id = bc.bundle_item_id
                   WHERE bc.item_id = NEW.id AND bu.pricing = 'sum_less')
      AND b.price IS DISTINCT FROM commerce.bundle_price(b.id);
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS zz_bundle_reprice ON inventory.items;
CREATE TRIGGER zz_bundle_reprice AFTER UPDATE OF price ON inventory.items
  FOR EACH ROW WHEN (OLD.price IS DISTINCT FROM NEW.price) EXECUTE FUNCTION commerce.bundle_reprice();

-- Order tracking token (made on first use) and what the tracking page shows
CREATE OR REPLACE FUNCTION commerce.order_track_token(p_order uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT;
BEGIN
  SELECT token INTO v FROM commerce.order_links WHERE order_id = p_order;
  IF v IS NOT NULL THEN RETURN v; END IF;
  INSERT INTO commerce.order_links (order_id, tenant_id)
    SELECT o.id, o.tenant_id FROM commerce.orders o WHERE o.id = p_order
    ON CONFLICT (order_id) DO NOTHING;
  SELECT token INTO v FROM commerce.order_links WHERE order_id = p_order;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.order_track_json(p_order uuid)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object(
    'shop', coalesce(s.shop_name, 'Shop'), 'slug', s.slug, 'logo_url', s.logo_url, 'brand_color', s.brand_color, 'contact_email', s.contact_email,
    'number', o.number, 'created_at', o.created_at, 'status', o.status, 'channel', o.channel,
    'paid_at', o.paid_at, 'packed_at', o.packed_at, 'shipped_at', o.shipped_at, 'cancelled_at', o.cancelled_at,
    'payment_method', o.payment_method, 'currency', o.currency, 'subtotal', o.subtotal, 'discount', o.discount,
    'shipping', o.shipping, 'tax', o.tax, 'total', o.total, 'refunded', o.refunded,
    'to_pay', CASE WHEN o.status IN ('cancelled', 'refunded') THEN 0 ELSE greatest(o.total - o.paid_amount, 0) END,
    'pickup', cc.id IS NOT NULL OR coalesce(o.note, '') LIKE 'PICKUP:%',
    'collect', CASE WHEN cc.id IS NOT NULL THEN json_build_object('token', cc.token, 'status', cc.status, 'store', cc.store_name,
      'slot_start', cc.slot_start, 'slot_end', cc.slot_end) END,
    'city', o.city, 'country', o.country, 'tracking', o.tracking,
    'shipments', (SELECT coalesce(json_agg(json_build_object('courier', co.name, 'awb', sh.awb, 'status', sh.status,
        'created_at', sh.created_at, 'delivered_at', sh.delivered_at) ORDER BY sh.created_at), '[]'::json)
      FROM commerce.shipments sh LEFT JOIN commerce.couriers co ON co.id = sh.courier_id
      WHERE sh.order_id = o.id AND sh.status <> 'cancelled'),
    'bank_details', CASE WHEN o.payment_method = 'bank_transfer' AND o.paid_at IS NULL AND o.status NOT IN ('cancelled', 'refunded') THEN s.bank_details END,
    'pay_token', CASE WHEN o.payment_method = 'card_online' AND o.paid_at IS NULL AND o.status NOT IN ('cancelled', 'refunded')
      THEN (SELECT pl.token FROM accounting.payment_links pl WHERE pl.invoice_id = o.invoice_id) END,
    'items', (SELECT coalesce(json_agg(json_build_object('name', l.name, 'quantity', l.quantity, 'returned', l.returned, 'total', l.total)
      ORDER BY l.position), '[]'::json) FROM commerce.order_lines l WHERE l.order_id = o.id))
  FROM commerce.orders o
  LEFT JOIN commerce.settings s ON s.tenant_id = o.tenant_id
  LEFT JOIN commerce.cc_orders cc ON cc.order_id = o.id
  WHERE o.id = p_order;
$$;

-- ---------------------------------------------------------------- staff RPCs: collections

CREATE OR REPLACE FUNCTION commerce.list_collections(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN json_build_object(
    'shop', json_build_object('slug', s.slug, 'enabled', coalesce(s.enabled, false)),
    'collections', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'slug', c.slug, 'name', c.name, 'description', c.description,
        'image_url', c.image_url, 'category_id', c.category_id, 'category', cat.name, 'seo_title', c.seo_title, 'seo_description', c.seo_description,
        'sort', c.sort, 'online', c.online, 'updated_at', c.updated_at,
        'item_ids', (SELECT coalesce(json_agg(ci.item_id ORDER BY ci.sort), '[]'::json) FROM commerce.collection_items ci WHERE ci.collection_id = c.id),
        'online_count', (SELECT count(*) FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id
          WHERE p.tenant_id = p_tenant AND p.online AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.item_id = i.id AND v.active)
            AND (i.category_id = c.category_id OR EXISTS (SELECT 1 FROM commerce.collection_items ci WHERE ci.collection_id = c.id AND ci.item_id = i.id))))
      ORDER BY c.sort, c.name), '[]'::json)
      FROM commerce.collections c LEFT JOIN inventory.categories cat ON cat.id = c.category_id WHERE c.tenant_id = p_tenant),
    'products', (SELECT coalesce(json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'category_id', i.category_id,
        'online', coalesce(p.online, false), 'photo_url', p.photo_url) ORDER BY coalesce(p.online, false) DESC, i.name), '[]'::json)
      FROM (SELECT * FROM inventory.items i0 WHERE i0.tenant_id = p_tenant
              AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.item_id = i0.id AND v.active)
            ORDER BY i0.name LIMIT 3000) i
      LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id),
    'categories', (SELECT coalesce(json_agg(json_build_object('id', cat.id, 'name', cat.name) ORDER BY cat.name), '[]'::json)
      FROM inventory.categories cat WHERE cat.tenant_id = p_tenant),
    'people', grc.people(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION commerce.save_collection(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID := commerce.sf_uuid(p_data->>'id');
  v_name TEXT := commerce.clean(p_data->>'name', 121);
  v_slug TEXT := commerce.sf_slugify(coalesce(nullif(btrim(coalesce(p_data->>'slug', '')), ''), p_data->>'name'));
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_image TEXT := nullif(btrim(coalesce(p_data->>'image_url', '')), '');
  v_cat UUID := commerce.sf_uuid(p_data->>'category_id');
  v_seo_title TEXT := commerce.clean(p_data->>'seo_title', 71);
  v_seo_desc TEXT := commerce.clean(p_data->>'seo_description', 301);
  v_sort INT := coalesce(commerce.to_int(p_data->'sort', 'position'), 0);
  v_online BOOLEAN := coalesce((p_data->>'online')::boolean, true);
  v_items JSONB := coalesce(p_data->'item_ids', '[]'::jsonb);
  v_bad INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name IS NULL OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Give the collection a name (up to 120 characters)'; END IF;
  IF v_slug IS NULL THEN RAISE EXCEPTION 'Use letters or numbers in the web address'; END IF;
  IF char_length(v_desc) > 1000 THEN RAISE EXCEPTION 'Keep the description under 1,000 characters'; END IF;
  IF v_image IS NOT NULL AND (v_image !~ '^https://[^\s<>"'']+$' OR char_length(v_image) > 500) THEN
    RAISE EXCEPTION 'The picture link must start with https:// and be under 500 characters';
  END IF;
  IF char_length(v_seo_title) > 70 THEN RAISE EXCEPTION 'Keep the search title under 70 characters'; END IF;
  IF char_length(v_seo_desc) > 300 THEN RAISE EXCEPTION 'Keep the search description under 300 characters'; END IF;
  IF v_sort NOT BETWEEN -10000 AND 10000 THEN RAISE EXCEPTION 'Choose a position from -10,000 to 10,000'; END IF;
  IF v_cat IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.categories WHERE id = v_cat AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Category not found';
  END IF;
  IF jsonb_typeof(v_items) <> 'array' THEN RAISE EXCEPTION 'Choose the products in this collection'; END IF;
  IF jsonb_array_length(v_items) > 1000 THEN RAISE EXCEPTION 'A collection can hold up to 1,000 products'; END IF;
  SELECT count(*) INTO v_bad FROM jsonb_array_elements_text(v_items) x
    WHERE NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = commerce.sf_uuid(x) AND i.tenant_id = p_tenant);
  IF v_bad > 0 THEN RAISE EXCEPTION 'A product in this collection was not found. Refresh and try again.'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.collections WHERE tenant_id = p_tenant AND slug = v_slug AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'Another collection already uses the web address %', v_slug;
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO commerce.collections (tenant_id, slug, name, description, image_url, category_id, seo_title, seo_description, sort, online)
      VALUES (p_tenant, v_slug, v_name, v_desc, v_image, v_cat, v_seo_title, v_seo_desc, v_sort, v_online)
      RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.collections SET slug = v_slug, name = v_name, description = v_desc, image_url = v_image, category_id = v_cat,
      seo_title = v_seo_title, seo_description = v_seo_desc, sort = v_sort, online = v_online, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  END IF;
  DELETE FROM commerce.collection_items WHERE collection_id = v_id AND tenant_id = p_tenant;
  INSERT INTO commerce.collection_items (collection_id, item_id, tenant_id, sort)
    SELECT v_id, y.item_id, p_tenant, min(y.n)::int FROM (
      -- A variant is shown under its product, so the product goes in the collection
      SELECT coalesce(commerce.variant_parent(commerce.sf_uuid(e)), commerce.sf_uuid(e)) AS item_id, n
      FROM jsonb_array_elements_text(v_items) WITH ORDINALITY t(e, n)) y
    GROUP BY y.item_id;
  RETURN json_build_object('id', v_id, 'slug', v_slug);
END $$;

CREATE OR REPLACE FUNCTION commerce.delete_collection(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.collections WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
END $$;

-- ---------------------------------------------------------------- staff RPCs: product page (web address, search text, photos)

CREATE OR REPLACE FUNCTION commerce.get_product_page(p_tenant uuid, p_item uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN (SELECT json_build_object('item_id', i.id, 'name', i.name, 'slug', p.slug, 'seo_title', p.seo_title, 'seo_description', p.seo_description,
      'images', coalesce(to_json(p.images), '[]'::json), 'key', coalesce(p.slug, i.id::text), 'shop_slug', s.slug)
    FROM inventory.items i
    LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
    LEFT JOIN commerce.settings s ON s.tenant_id = i.tenant_id
    WHERE i.id = p_item AND i.tenant_id = p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_product_page(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_slug TEXT := commerce.sf_slugify(p_data->>'slug');
  v_title TEXT := commerce.clean(p_data->>'seo_title', 71);
  v_desc TEXT := commerce.clean(p_data->>'seo_description', 301);
  v_images TEXT[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF char_length(v_title) > 70 THEN RAISE EXCEPTION 'Keep the search title under 70 characters'; END IF;
  IF char_length(v_desc) > 300 THEN RAISE EXCEPTION 'Keep the search description under 300 characters'; END IF;
  IF jsonb_typeof(coalesce(p_data->'images', '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Add the photo links one per line'; END IF;
  SELECT coalesce(array_agg(btrim(x) ORDER BY n), '{}') INTO v_images
    FROM jsonb_array_elements_text(coalesce(p_data->'images', '[]'::jsonb)) WITH ORDINALITY t(x, n) WHERE btrim(x) <> '';
  IF cardinality(v_images) > 8 THEN RAISE EXCEPTION 'Add up to 8 more photos'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_images) u WHERE u !~ '^https://[^\s<>"'']+$' OR char_length(u) > 500) THEN
    RAISE EXCEPTION 'Each photo link must start with https:// and be under 500 characters';
  END IF;
  IF v_slug IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.products WHERE tenant_id = p_tenant AND slug = v_slug AND item_id <> p_item) THEN
    RAISE EXCEPTION 'Another product already uses the web address %', v_slug;
  END IF;
  INSERT INTO commerce.products (tenant_id, item_id, slug, seo_title, seo_description, images, updated_at)
    VALUES (p_tenant, p_item, v_slug, v_title, v_desc, v_images, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET slug = EXCLUDED.slug, seo_title = EXCLUDED.seo_title,
      seo_description = EXCLUDED.seo_description, images = EXCLUDED.images, updated_at = now();
  RETURN commerce.get_product_page(p_tenant, p_item);
END $$;

-- ---------------------------------------------------------------- staff RPCs: bundles / kits

CREATE OR REPLACE FUNCTION commerce.list_bundles(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN json_build_object(
    'currency', s.currency, 'shop', json_build_object('slug', s.slug, 'enabled', coalesce(s.enabled, false)),
    'bundles', (SELECT coalesce(json_agg(json_build_object(
        'item_id', i.id, 'name', i.name, 'sku', i.sku, 'price', round(coalesce(i.price, 0), 2),
        'pricing', b.pricing, 'discount_kind', b.discount_kind, 'discount_value', b.discount_value,
        'online', coalesce(p.online, false), 'description', p.description, 'photo_url', p.photo_url, 'key', coalesce(p.slug, i.id::text),
        'available', commerce.bundle_available(p_tenant, i.id),
        'value', (SELECT coalesce(sum(round(coalesce(ci.price, 0), 2) * bc.quantity), 0)
                  FROM commerce.bundle_components bc JOIN inventory.items ci ON ci.id = bc.item_id WHERE bc.bundle_item_id = i.id),
        'components', (SELECT coalesce(json_agg(json_build_object('item_id', ci.id, 'name', ci.name, 'sku', ci.sku, 'quantity', bc.quantity,
                          'price', round(coalesce(ci.price, 0), 2), 'in_stock', ci.quantity) ORDER BY bc.position, ci.name), '[]'::json)
                       FROM commerce.bundle_components bc JOIN inventory.items ci ON ci.id = bc.item_id WHERE bc.bundle_item_id = i.id),
        'sold_30', (SELECT coalesce(sum(ol.quantity - ol.returned), 0) FROM commerce.order_lines ol JOIN commerce.orders o ON o.id = ol.order_id
                    WHERE ol.item_id = i.id AND o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'),
        'updated_at', b.updated_at) ORDER BY i.name), '[]'::json)
      FROM commerce.bundles b JOIN inventory.items i ON i.id = b.item_id
      LEFT JOIN commerce.products p ON p.tenant_id = b.tenant_id AND p.item_id = b.item_id
      WHERE b.tenant_id = p_tenant),
    'items', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'price', round(coalesce(i.price, 0), 2),
        'quantity', i.quantity, 'unit', i.unit) ORDER BY i.name), '[]'::json)
      FROM (SELECT * FROM inventory.items i0 WHERE i0.tenant_id = p_tenant
              AND NOT EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = i0.id)
              AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = i0.id AND v.active)
            ORDER BY i0.name LIMIT 3000) i),
    'people', grc.people(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION commerce.save_bundle(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_item UUID := commerce.sf_uuid(p_data->>'item_id');
  v_name TEXT := commerce.clean(p_data->>'name', 201);
  v_sku TEXT := commerce.clean(p_data->>'sku', 65);
  v_pricing TEXT := coalesce(nullif(p_data->>'pricing', ''), 'fixed');
  v_kind TEXT := coalesce(nullif(p_data->>'discount_kind', ''), 'percent');
  v_online BOOLEAN := coalesce((p_data->>'online')::boolean, false);
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_photo TEXT := nullif(btrim(coalesce(p_data->>'photo_url', '')), '');
  v_value NUMERIC; v_price NUMERIC; v_sum NUMERIC;
  it inventory.items; c JSONB; v_comp UUID; v_q INT; n INT := 0;
  v_parts JSONB := '[]'::jsonb;
  v_new BOOLEAN := false;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF v_pricing NOT IN ('fixed', 'sum_less') THEN RAISE EXCEPTION 'Choose how the kit is priced'; END IF;
  IF v_kind NOT IN ('percent', 'amount') THEN RAISE EXCEPTION 'Choose a percentage or an amount off'; END IF;
  v_value := commerce.to_num(p_data->'discount_value', 'the discount');
  v_price := commerce.to_num(p_data->'price', 'the price');
  IF char_length(v_desc) > 1000 THEN RAISE EXCEPTION 'Keep the description under 1,000 characters'; END IF;
  IF v_photo IS NOT NULL AND (v_photo !~ '^https://[^\s<>"'']+$' OR char_length(v_photo) > 500) THEN
    RAISE EXCEPTION 'The photo link must start with https:// and be under 500 characters';
  END IF;

  IF jsonb_typeof(p_data->'components') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'components') = 0 THEN
    RAISE EXCEPTION 'Add at least one item to the kit';
  END IF;
  IF jsonb_array_length(p_data->'components') > 30 THEN RAISE EXCEPTION 'A kit can have up to 30 different items'; END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(p_data->'components') LOOP
    v_comp := commerce.sf_uuid(c->>'item_id');
    SELECT * INTO it FROM inventory.items WHERE id = v_comp AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose an item for each line of the kit'; END IF;
    v_q := commerce.to_int(c->'quantity', 'quantity');
    IF v_q IS NULL OR v_q < 1 OR v_q > 999 THEN RAISE EXCEPTION 'Enter how many of % go in the kit, from 1 to 999', it.name; END IF;
    IF v_item IS NOT NULL AND v_comp = v_item THEN RAISE EXCEPTION 'A kit cannot contain itself'; END IF;
    IF EXISTS (SELECT 1 FROM commerce.bundles WHERE item_id = v_comp) THEN RAISE EXCEPTION '% is a kit itself. Add its items instead.', it.name; END IF;
    IF EXISTS (SELECT 1 FROM commerce.product_variants WHERE product_item_id = v_comp AND active) THEN
      RAISE EXCEPTION '% has variants. Choose the exact variant instead.', it.name;
    END IF;
    IF v_parts @> jsonb_build_array(jsonb_build_object('item_id', v_comp)) THEN
      RAISE EXCEPTION '% is in the kit twice. Use one line with a higher quantity.', it.name;
    END IF;
    n := n + 1;
    v_parts := v_parts || jsonb_build_array(jsonb_build_object('item_id', v_comp, 'quantity', v_q, 'position', n, 'price', round(coalesce(it.price, 0), 2)));
  END LOOP;
  SELECT coalesce(sum((x->>'price')::numeric * (x->>'quantity')::int), 0) INTO v_sum FROM jsonb_array_elements(v_parts) x;

  IF v_pricing = 'fixed' THEN
    IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'Enter the kit price'; END IF;
    IF v_price > 99999999 THEN RAISE EXCEPTION 'Enter a smaller price'; END IF;
    v_price := round(v_price, 2);
    v_value := 0;
  ELSE
    v_value := round(coalesce(v_value, 0), 2);
    IF v_value < 0 THEN RAISE EXCEPTION 'The discount cannot be below zero'; END IF;
    IF v_kind = 'percent' AND v_value >= 100 THEN RAISE EXCEPTION 'Take off less than 100 percent'; END IF;
    v_price := round(CASE WHEN v_kind = 'percent' THEN v_sum * (1 - v_value / 100) ELSE v_sum - v_value END, 2);
    IF v_price <= 0 THEN
      RAISE EXCEPTION 'With this discount the kit would cost nothing. Lower the discount, or give the items prices in Inventory.';
    END IF;
  END IF;

  IF v_item IS NULL THEN
    IF v_name IS NULL OR char_length(v_name) > 200 THEN RAISE EXCEPTION 'Give the kit a name (up to 200 characters)'; END IF;
    IF char_length(v_sku) > 64 THEN RAISE EXCEPTION 'Keep the SKU under 64 characters'; END IF;
    v_sku := coalesce(v_sku, 'KIT-' || upper(substr(md5(gen_random_uuid()::text), 1, 6)));
    IF EXISTS (SELECT 1 FROM inventory.items WHERE tenant_id = p_tenant AND sku = v_sku) THEN
      RAISE EXCEPTION 'The SKU % is already used by another item', v_sku;
    END IF;
    INSERT INTO inventory.items (tenant_id, sku, name, price, quantity)
      VALUES (p_tenant, v_sku, v_name, v_price, 0) RETURNING id INTO v_item;
    v_new := true;
  ELSE
    SELECT * INTO it FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
    IF NOT EXISTS (SELECT 1 FROM commerce.bundles WHERE item_id = v_item) THEN
      IF coalesce(it.quantity, 0) > 0 THEN
        RAISE EXCEPTION '% has % in stock of its own. Make a new item for the kit, or move that stock first.', it.name, it.quantity;
      END IF;
      IF EXISTS (SELECT 1 FROM commerce.product_variants WHERE (product_item_id = v_item OR item_id = v_item) AND active) THEN
        RAISE EXCEPTION '% has variants, so it cannot be a kit', it.name;
      END IF;
      IF EXISTS (SELECT 1 FROM commerce.bundle_components WHERE item_id = v_item) THEN
        RAISE EXCEPTION '% is part of another kit, so it cannot be a kit itself', it.name;
      END IF;
    END IF;
    IF char_length(v_name) > 200 THEN RAISE EXCEPTION 'Keep the kit name under 200 characters'; END IF;
    UPDATE inventory.items SET name = coalesce(v_name, name), price = v_price, updated_at = now() WHERE id = v_item AND tenant_id = p_tenant;
  END IF;

  INSERT INTO commerce.bundles (item_id, tenant_id, pricing, discount_kind, discount_value, updated_at)
    VALUES (v_item, p_tenant, v_pricing, v_kind, v_value, now())
    ON CONFLICT (item_id) DO UPDATE SET pricing = EXCLUDED.pricing, discount_kind = EXCLUDED.discount_kind,
      discount_value = EXCLUDED.discount_value, updated_at = now();
  DELETE FROM commerce.bundle_components WHERE bundle_item_id = v_item AND tenant_id = p_tenant;
  INSERT INTO commerce.bundle_components (bundle_item_id, item_id, tenant_id, quantity, position)
    SELECT v_item, (x->>'item_id')::uuid, p_tenant, (x->>'quantity')::int, (x->>'position')::int FROM jsonb_array_elements(v_parts) x;
  INSERT INTO commerce.products (tenant_id, item_id, online, photo_url, description, updated_at)
    VALUES (p_tenant, v_item, v_online, v_photo, v_desc, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET online = EXCLUDED.online, photo_url = EXCLUDED.photo_url,
      description = EXCLUDED.description, updated_at = now();
  RETURN json_build_object('item_id', v_item, 'created', v_new, 'price', v_price,
    'available', commerce.bundle_available(p_tenant, v_item));
END $$;

-- Delete path: the kit setup goes and it leaves the web shop. Past sales keep their parts (stamped on the invoice lines).
-- The item stays in Inventory with no stock, so old orders still read; delete it there if it is no longer wanted.
CREATE OR REPLACE FUNCTION commerce.delete_bundle(p_tenant uuid, p_item uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM commerce.bundles WHERE item_id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Kit not found'; END IF;
  UPDATE commerce.products SET online = false, updated_at = now() WHERE tenant_id = p_tenant AND item_id = p_item AND online;
END $$;

-- ---------------------------------------------------------------- public RPCs (no sign-in)

-- Same as before (migrations 064/140), plus collections, product keys, extra photos and kits
CREATE OR REPLACE FUNCTION commerce.shop_info(p_slug text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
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
    'has_codes', EXISTS (SELECT 1 FROM commerce.discount_codes d WHERE d.tenant_id = s.tenant_id AND d.active
                         AND (d.ends_at IS NULL OR d.ends_at > now())),
    'collections', coalesce((
      SELECT json_agg(json_build_object('id', c.id, 'slug', c.slug, 'name', c.name, 'description', c.description, 'image_url', c.image_url)
        ORDER BY c.sort, c.name)
      FROM commerce.collections c WHERE c.tenant_id = s.tenant_id AND c.online
    ), '[]'::json),
    'products', coalesce((
      SELECT json_agg(json_build_object(
        'id', i.id, 'key', coalesce(p.slug, i.id::text), 'name', i.name, 'sku', i.sku,
        'price', CASE WHEN va.n > 0 THEN va.min_price ELSE round(coalesce(i.price, 0), 2) END, 'unit', i.unit,
        'photo_url', p.photo_url, 'images', coalesce(to_json(p.images), '[]'::json), 'description', p.description,
        'available', CASE WHEN va.n > 0 THEN least(va.stock, 99)
                          WHEN bu.item_id IS NOT NULL THEN greatest(least(commerce.bundle_available(s.tenant_id, i.id), 99), 0)
                          ELSE greatest(least(i.quantity, 99), 0) END,
        'tax_rate', CASE WHEN p.no_tax THEN 0 ELSE coalesce(t.rate, 0) END,
        'options', CASE WHEN va.n > 0 THEN (SELECT json_agg(json_build_object('name', o.name, 'values', o."values") ORDER BY o.position)
                        FROM commerce.product_options o WHERE o.item_id = i.id) END,
        'variants', CASE WHEN va.n > 0 THEN va.list END,
        'collections', (SELECT coalesce(json_agg(c.id), '[]'::json) FROM commerce.collections c
          WHERE c.tenant_id = s.tenant_id AND c.online
            AND (c.category_id = i.category_id OR EXISTS (SELECT 1 FROM commerce.collection_items ci WHERE ci.collection_id = c.id AND ci.item_id = i.id))),
        'bundle', CASE WHEN bu.item_id IS NOT NULL THEN (
          SELECT json_build_object('value', coalesce(sum(round(coalesce(ci.price, 0), 2) * bc.quantity), 0),
            'items', json_agg(json_build_object('name', ci.name, 'quantity', bc.quantity) ORDER BY bc.position, ci.name))
          FROM commerce.bundle_components bc JOIN inventory.items ci ON ci.id = bc.item_id WHERE bc.bundle_item_id = i.id) END
      ) ORDER BY p.sort, i.name)
      FROM commerce.products p
      JOIN inventory.items i ON i.id = p.item_id AND i.tenant_id = p.tenant_id
      LEFT JOIN commerce.bundles bu ON bu.item_id = i.id AND bu.tenant_id = s.tenant_id
      LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = s.tenant_id AND t.is_active
      LEFT JOIN LATERAL (
        SELECT count(*) AS n, min(round(vi.price, 2)) AS min_price, sum(greatest(vi.quantity, 0)) AS stock,
          json_agg(json_build_object('id', vi.id, 'title', v.title, 'option1', v.option1, 'option2', v.option2, 'option3', v.option3,
            'price', round(vi.price, 2), 'available', greatest(least(vi.quantity, 99), 0)) ORDER BY v.position) AS list
        FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
        WHERE v.product_item_id = i.id AND v.tenant_id = s.tenant_id AND v.active AND coalesce(vi.price, 0) > 0
      ) va ON true
      WHERE p.tenant_id = s.tenant_id AND p.online
        AND NOT EXISTS (SELECT 1 FROM commerce.product_variants cv WHERE cv.item_id = i.id AND cv.active)
        AND NOT (va.n = 0 AND EXISTS (SELECT 1 FROM commerce.product_variants pv WHERE pv.product_item_id = i.id AND pv.active))
        AND (va.n > 0 OR coalesce(i.price, 0) > 0)
    ), '[]'::json)
  );
END;
$$;

-- What a search engine or a link preview needs for the shop, a product page or a collection page.
-- NULL when the shop is not open; 'missing' when the product or collection is not on the shop.
CREATE OR REPLACE FUNCTION commerce.shop_page_meta(p_slug text, p_product text DEFAULT NULL, p_collection text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings; v_shop JSON; r RECORD; c commerce.collections;
  v_key TEXT := lower(btrim(coalesce(p_product, ''))); v_col TEXT := lower(btrim(coalesce(p_collection, '')));
  v_price NUMERIC; v_avail INT;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RETURN NULL; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_shop := json_build_object('name', s.shop_name, 'slug', s.slug, 'about', s.about, 'logo_url', s.logo_url, 'currency', s.currency);

  IF v_key <> '' THEN
    SELECT i.id, i.name, i.sku, i.price, i.quantity, p.slug, p.seo_title, p.seo_description, p.description, p.photo_url, p.images INTO r
      FROM commerce.products p JOIN inventory.items i ON i.id = p.item_id AND i.tenant_id = p.tenant_id
      WHERE p.tenant_id = s.tenant_id AND p.online
        AND (p.slug = v_key OR (commerce.sf_uuid(v_key) IS NOT NULL AND p.item_id = commerce.sf_uuid(v_key)))
        AND NOT EXISTS (SELECT 1 FROM commerce.product_variants cv WHERE cv.item_id = i.id AND cv.active)
      ORDER BY (p.slug = v_key) DESC LIMIT 1;
    IF NOT FOUND THEN RETURN json_build_object('shop', v_shop, 'missing', true); END IF;
    SELECT min(round(vi.price, 2)), sum(greatest(vi.quantity, 0)) INTO v_price, v_avail
      FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
      WHERE v.product_item_id = r.id AND v.active AND coalesce(vi.price, 0) > 0;
    IF v_price IS NULL THEN
      v_price := round(coalesce(r.price, 0), 2);
      v_avail := coalesce(commerce.bundle_available(s.tenant_id, r.id), r.quantity);
    END IF;
    IF v_price <= 0 THEN RETURN json_build_object('shop', v_shop, 'missing', true); END IF;
    RETURN json_build_object('shop', v_shop, 'kind', 'product', 'key', coalesce(r.slug, r.id::text), 'name', r.name, 'sku', r.sku,
      'title', coalesce(r.seo_title, r.name), 'description', coalesce(r.seo_description, left(r.description, 300), s.about),
      'image', coalesce(r.photo_url, r.images[1]), 'price', v_price, 'available', coalesce(v_avail, 0) > 0);
  END IF;

  IF v_col <> '' THEN
    SELECT * INTO c FROM commerce.collections WHERE tenant_id = s.tenant_id AND slug = v_col AND online;
    IF NOT FOUND THEN RETURN json_build_object('shop', v_shop, 'missing', true); END IF;
    RETURN json_build_object('shop', v_shop, 'kind', 'collection', 'key', c.slug, 'name', c.name,
      'title', coalesce(c.seo_title, c.name), 'description', coalesce(c.seo_description, left(c.description, 300), s.about), 'image', c.image_url);
  END IF;

  RETURN json_build_object('shop', v_shop, 'kind', 'shop', 'name', s.shop_name, 'title', s.shop_name, 'description', s.about, 'image', s.logo_url);
END $$;

-- Track my order: order number and the email used. Counts every try; 8 tries per email per 15 minutes.
CREATE OR REPLACE FUNCTION commerce.shop_track_order(p_slug text, p_number text, p_email text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings; v_email TEXT := lower(btrim(coalesce(p_email, ''))); v_num TEXT := regexp_replace(coalesce(p_number, ''), '[\s#]', '', 'g');
  v_key TEXT; v_order UUID;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  IF v_num !~ '^[0-9]{1,9}$' THEN RAISE EXCEPTION 'Enter your order number, like 1042'; END IF;
  IF char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter the email you used for the order'; END IF;
  v_key := md5(s.tenant_id::text || ':' || v_email);
  IF (SELECT count(*) FROM commerce.track_attempts WHERE tenant_id = s.tenant_id AND key = v_key AND created_at > now() - interval '15 minutes') >= 8
     OR (SELECT count(*) FROM commerce.track_attempts WHERE tenant_id = s.tenant_id AND created_at > now() - interval '10 minutes') >= 400 THEN
    RAISE EXCEPTION 'Too many tries. Please wait 15 minutes and try again.';
  END IF;
  DELETE FROM commerce.track_attempts WHERE tenant_id = s.tenant_id AND created_at < now() - interval '1 day';
  INSERT INTO commerce.track_attempts (tenant_id, key) VALUES (s.tenant_id, v_key);
  SELECT id INTO v_order FROM commerce.orders
    WHERE tenant_id = s.tenant_id AND number = v_num::int AND lower(email) = v_email;
  IF v_order IS NULL THEN
    RETURN json_build_object('found', false);
  END IF;
  RETURN json_build_object('found', true, 'token', commerce.order_track_token(v_order), 'order', commerce.order_track_json(v_order));
END $$;

-- Track my order from the link (token) shown after checkout
CREATE OR REPLACE FUNCTION commerce.shop_track_status(p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_order UUID;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT order_id INTO v_order FROM commerce.order_links WHERE token = p_token;
  IF v_order IS NULL THEN RETURN NULL; END IF;
  RETURN commerce.order_track_json(v_order);
END $$;

-- ---------------------------------------------------------------- guarded patches of live functions
-- Each finds its text exactly once or stops the migration. Each skips when already applied.

-- 1. Checkout result carries the tracking token (keeps 855's 'collect' entry)
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.shop_checkout(text,jsonb)'::regprocedure); a TEXT;
BEGIN
  IF position('order_track_token' IN d) > 0 THEN RETURN; END IF;
  a := '''collect'', commerce.cc_checkout_info(v_order),';
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'shop_checkout: result line not found once'; END IF;
  EXECUTE replace(d, a, a || ' ''track_token'', commerce.order_track_token(v_order),');
END $patch$;

-- 2. Availability before checkout and at the register: a kit counts how many its parts can make
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.price_lines(uuid,jsonb,boolean)'::regprocedure); a TEXT;
BEGIN
  IF position('bundle_available' IN d) > 0 THEN RETURN; END IF;
  a := 'IF v_item.quantity <= 0 THEN';
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'price_lines: stock check not found once'; END IF;
  EXECUTE replace(d, a, 'v_item.quantity := coalesce(commerce.bundle_available(p_tenant, v_item.id), v_item.quantity);' || E'\n    ' || a);
END $patch$;

-- 3. Click and collect stock check (855) looks at a kit's parts at the store
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.cc_checkout_lines(uuid,jsonb,jsonb)'::regprocedure); a TEXT;
BEGIN
  IF position('bundle_expand_lines' IN d) > 0 THEN RETURN; END IF;
  a := 'FROM jsonb_array_elements(p_lines) l WHERE coalesce(l->>''item_id'', '''') <> '''' GROUP BY 1';
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'cc_checkout_lines: stock loop not found once'; END IF;
  EXECUTE replace(d, a, 'FROM jsonb_array_elements(commerce.bundle_expand_lines(p_tenant, p_lines)) l WHERE coalesce(l->>''item_id'', '''') <> '''' GROUP BY 1');
END $patch$;

-- 4. Invoice stock: a kit line takes (and on void gives back) its parts
DO $patch$
DECLARE d TEXT := pg_get_functiondef('accounting.sync_invoice_stock()'::regprocedure); a TEXT;
BEGIN
  IF position('bundle_expand_lines' IN d) > 0 THEN RETURN; END IF;
  a := 'THEN NEW.line_items ELSE ''[]''::jsonb END';
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'sync_invoice_stock: line source not found once'; END IF;
  EXECUTE replace(d, a, 'THEN commerce.bundle_expand_lines(NEW.tenant_id, NEW.line_items) ELSE ''[]''::jsonb END');
END $patch$;

-- 5. Refund with restock puts a kit's parts back, not the kit
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.refund_order(uuid,uuid,jsonb)'::regprocedure); a TEXT;
BEGIN
  IF position('bundle_restock' IN d) > 0 THEN RETURN; END IF;
  a := 'IF v_restock AND ln.item_id IS NOT NULL THEN';
  IF (length(d) - length(replace(d, a, ''))) / length(a) <> 1 THEN RAISE EXCEPTION 'refund_order: restock branch not found once'; END IF;
  EXECUTE replace(d, a,
    'IF v_restock AND ln.item_id IS NOT NULL AND commerce.bundle_parts(p_tenant, inv.line_items, ln.item_id) IS NOT NULL THEN' || E'\n'
    || '      v_cost := v_cost + commerce.bundle_restock(p_tenant, inv.id, commerce.bundle_parts(p_tenant, inv.line_items, ln.item_id), v_qty, o.number, ln.name);' || E'\n'
    || '    ELSIF v_restock AND ln.item_id IS NOT NULL THEN');
END $patch$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION commerce.bundle_parts_live(uuid), commerce.bundle_parts(uuid, jsonb, uuid), commerce.bundle_available(uuid, uuid),
  commerce.bundle_price(uuid), commerce.bundle_expand_lines(uuid, jsonb), commerce.bundle_stamp_invoice(), commerce.bundle_restock(uuid, uuid, jsonb, int, int, text),
  commerce.bundle_reprice(), commerce.order_track_token(uuid), commerce.order_track_json(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.list_collections(uuid), commerce.save_collection(uuid, jsonb), commerce.delete_collection(uuid, uuid),
  commerce.get_product_page(uuid, uuid), commerce.save_product_page(uuid, uuid, jsonb),
  commerce.list_bundles(uuid), commerce.save_bundle(uuid, jsonb), commerce.delete_bundle(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION commerce.list_collections(uuid), commerce.save_collection(uuid, jsonb), commerce.delete_collection(uuid, uuid),
  commerce.get_product_page(uuid, uuid), commerce.save_product_page(uuid, uuid, jsonb),
  commerce.list_bundles(uuid), commerce.save_bundle(uuid, jsonb), commerce.delete_bundle(uuid, uuid) FROM anon;
GRANT EXECUTE ON FUNCTION commerce.shop_info(text), commerce.shop_page_meta(text, text, text), commerce.shop_track_order(text, text, text),
  commerce.shop_track_status(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.sf_uuid(text), commerce.sf_slugify(text) TO authenticated;

-- 873b (applied 2026-11-21): migration 877 (store credit refunds) later replaced commerce.refund_order and dropped patch 5.
-- Patch 5 above was re-run unchanged on top of 877's version (it is guarded and idempotent), keeping store credit.
-- If refund_order is replaced again, run patch 5 again.
