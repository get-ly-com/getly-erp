-- 140: Shop product variants (options like Size / Colour) and discount codes for the online shop.
--
-- Variants: each variant is its own inventory.items row (own SKU, barcode, price and stock), so stock
-- moves, invoices, the register, counts and reorder all keep working with no changes. The product the
-- shopper sees is the "parent" item; commerce.product_options holds its option names and values and
-- commerce.product_variants links each option combination to its inventory item.
-- A product with no active variants behaves exactly as before.
--
-- Discount codes: commerce.discount_codes + commerce.discount_redemptions (separate from billing.coupons).
-- Rules ported from the Meridian engine: one code per order (no stacking), percent rounds half-up to
-- the cent, a fixed amount is clamped to the eligible subtotal, the minimum is checked on the
-- pre-discount subtotal, tax is charged on the discounted amount, and free shipping removes shipping.

-- ---------------------------------------------------------------- tables

CREATE TABLE IF NOT EXISTS commerce.product_options (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  position INT NOT NULL CHECK (position BETWEEN 1 AND 3),
  name TEXT NOT NULL CHECK (btrim(name) <> '' AND char_length(name) <= 40),
  "values" TEXT[] NOT NULL CHECK (cardinality("values") >= 1),
  PRIMARY KEY (item_id, position)
);
CREATE INDEX IF NOT EXISTS product_options_tenant ON commerce.product_options (tenant_id);

CREATE TABLE IF NOT EXISTS commerce.product_variants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  item_id UUID NOT NULL UNIQUE REFERENCES inventory.items(id) ON DELETE CASCADE,
  option1 TEXT, option2 TEXT, option3 TEXT,
  title TEXT NOT NULL,
  position INT NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (item_id <> product_item_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS product_variants_combo
  ON commerce.product_variants (product_item_id, coalesce(option1, ''), coalesce(option2, ''), coalesce(option3, ''));
CREATE INDEX IF NOT EXISTS product_variants_tenant ON commerce.product_variants (tenant_id, product_item_id);

CREATE TABLE IF NOT EXISTS commerce.discount_codes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[A-Z0-9][A-Z0-9_-]{1,31}$'),
  kind TEXT NOT NULL CHECK (kind IN ('percent', 'fixed', 'free_shipping')),
  value NUMERIC NOT NULL DEFAULT 0 CHECK (value >= 0),
  min_subtotal NUMERIC CHECK (min_subtotal IS NULL OR min_subtotal >= 0),
  starts_at TIMESTAMPTZ,
  ends_at TIMESTAMPTZ,
  usage_limit INT CHECK (usage_limit IS NULL OR usage_limit >= 1),
  per_customer_limit INT CHECK (per_customer_limit IS NULL OR per_customer_limit >= 1),
  applies_to TEXT NOT NULL DEFAULT 'all' CHECK (applies_to IN ('all', 'products')),
  item_ids UUID[] NOT NULL DEFAULT '{}',
  active BOOLEAN NOT NULL DEFAULT true,
  note TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (kind <> 'percent' OR value <= 100),
  CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at),
  UNIQUE (tenant_id, code)
);

CREATE TABLE IF NOT EXISTS commerce.discount_redemptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code_id UUID NOT NULL REFERENCES commerce.discount_codes(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  email TEXT,
  customer_id UUID,
  amount NUMERIC NOT NULL DEFAULT 0,
  shipping_saved NUMERIC NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (code_id, order_id)
);
CREATE INDEX IF NOT EXISTS discount_redemptions_email ON commerce.discount_redemptions (code_id, lower(email));

ALTER TABLE commerce.orders ADD COLUMN IF NOT EXISTS discount_code TEXT;
ALTER TABLE commerce.orders ADD COLUMN IF NOT EXISTS discount_code_id UUID REFERENCES commerce.discount_codes(id) ON DELETE SET NULL;

ALTER TABLE commerce.product_options ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.product_variants ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.discount_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.discount_redemptions ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['product_options', 'product_variants', 'discount_codes', 'discount_redemptions'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS members_read ON commerce.%I', t);
    EXECUTE format('CREATE POLICY members_read ON commerce.%I FOR SELECT TO authenticated USING (EXISTS (
      SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = %I.tenant_id AND m.user_id = auth.uid()))', t, t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON commerce.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- variants: pure combination builder

-- Port of generateVariants: up to 3 options, trimmed, no duplicate names or values (case-insensitive),
-- at most 100 combinations, odometer order (last option changes fastest). No options = no variants.
CREATE OR REPLACE FUNCTION commerce.generate_variants(p_options JSONB)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  o JSONB;
  v JSONB;
  v_name TEXT;
  v_val TEXT;
  v_names TEXT[] := '{}';
  v_seen TEXT[];
  v_clean JSONB := '[]';
  v_vals JSONB;
  v_total INT := 1;
  v_combos JSONB := '[[]]';
  v_next JSONB;
  c JSONB;
  v_out JSONB := '[]';
  v_map JSONB;
  i INT;
BEGIN
  IF p_options IS NULL OR jsonb_typeof(p_options) <> 'array' OR jsonb_array_length(p_options) = 0 THEN
    RETURN '[]';
  END IF;
  IF jsonb_array_length(p_options) > 3 THEN RAISE EXCEPTION 'A product can have up to 3 options'; END IF;

  FOR o IN SELECT * FROM jsonb_array_elements(p_options) LOOP
    v_name := btrim(coalesce(o->>'name', ''));
    IF v_name = '' THEN RAISE EXCEPTION 'Give each option a name, like Size or Colour'; END IF;
    IF char_length(v_name) > 40 THEN RAISE EXCEPTION 'Keep option names under 40 characters'; END IF;
    IF lower(v_name) = ANY (v_names) THEN RAISE EXCEPTION 'You have two options called %', v_name; END IF;
    v_names := v_names || lower(v_name);
    IF jsonb_typeof(o->'values') IS DISTINCT FROM 'array' OR jsonb_array_length(o->'values') = 0 THEN
      RAISE EXCEPTION 'Add at least one value for %', v_name;
    END IF;
    v_seen := '{}';
    v_vals := '[]';
    FOR v IN SELECT * FROM jsonb_array_elements(o->'values') LOOP
      v_val := btrim(coalesce(v #>> '{}', ''));
      IF v_val = '' THEN RAISE EXCEPTION '% has an empty value', v_name; END IF;
      IF char_length(v_val) > 40 THEN RAISE EXCEPTION 'Keep option values under 40 characters'; END IF;
      IF lower(v_val) = ANY (v_seen) THEN RAISE EXCEPTION '% is listed twice in %', v_val, v_name; END IF;
      v_seen := v_seen || lower(v_val);
      v_vals := v_vals || to_jsonb(v_val);
    END LOOP;
    v_total := v_total * jsonb_array_length(v_vals);
    v_clean := v_clean || jsonb_build_object('name', v_name, 'values', v_vals);
  END LOOP;

  IF v_total > 100 THEN RAISE EXCEPTION 'These options make % variants. The most is 100.', v_total; END IF;

  FOR o IN SELECT * FROM jsonb_array_elements(v_clean) LOOP
    v_next := '[]';
    FOR c IN SELECT * FROM jsonb_array_elements(v_combos) LOOP
      FOR v IN SELECT * FROM jsonb_array_elements(o->'values') LOOP
        v_next := v_next || jsonb_build_array(c || jsonb_build_array(jsonb_build_object('name', o->>'name', 'value', v #>> '{}')));
      END LOOP;
    END LOOP;
    v_combos := v_next;
  END LOOP;

  FOR c IN SELECT * FROM jsonb_array_elements(v_combos) LOOP
    v_map := '{}';
    FOR i IN 0 .. jsonb_array_length(c) - 1 LOOP
      v_map := v_map || jsonb_build_object(c->i->>'name', c->i->>'value');
    END LOOP;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'options', v_map,
      'option1', c->0->>'value', 'option2', c->1->>'value', 'option3', c->2->>'value',
      'title', (SELECT string_agg(e->>'value', ' / ' ORDER BY n) FROM jsonb_array_elements(c) WITH ORDINALITY x(e, n))));
  END LOOP;
  RETURN v_out;
END;
$$;

-- The parent product an item belongs to, when it is an active variant
CREATE OR REPLACE FUNCTION commerce.variant_parent(p_item UUID)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT product_item_id FROM commerce.product_variants WHERE item_id = p_item AND active;
$$;

CREATE OR REPLACE FUNCTION commerce.get_variants(p_tenant UUID, p_item UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  RETURN json_build_object(
    'variant_of', (SELECT json_build_object('item_id', i.id, 'name', i.name) FROM commerce.product_variants v
                   JOIN inventory.items i ON i.id = v.product_item_id WHERE v.item_id = p_item AND v.active),
    'options', coalesce((SELECT json_agg(json_build_object('name', o.name, 'values', o."values") ORDER BY o.position)
      FROM commerce.product_options o WHERE o.item_id = p_item AND o.tenant_id = p_tenant), '[]'::json),
    'variants', coalesce((SELECT json_agg(json_build_object('id', v.id, 'item_id', v.item_id, 'title', v.title,
        'option1', v.option1, 'option2', v.option2, 'option3', v.option3, 'active', v.active,
        'sku', i.sku, 'barcode', i.barcode, 'price', round(coalesce(i.price, 0), 2), 'quantity', i.quantity)
        ORDER BY v.active DESC, v.position)
      FROM commerce.product_variants v JOIN inventory.items i ON i.id = v.item_id
      WHERE v.product_item_id = p_item AND v.tenant_id = p_tenant), '[]'::json)
  );
END;
$$;

-- Save the options and the variant rows. New combinations become new inventory items (stock 0, added
-- in Inventory). Combinations that are no longer listed are switched off, never deleted, because
-- their item may have stock history. Saving no options switches every variant off.
CREATE OR REPLACE FUNCTION commerce.save_variants(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_parent inventory.items;
  v_combos JSONB;
  c JSONB;
  v_in JSONB;
  v_row commerce.product_variants;
  v_price NUMERIC;
  v_sku TEXT;
  v_barcode TEXT;
  v_active BOOLEAN;
  v_new UUID;
  v_keep UUID[] := '{}';
  n INT := 0;
  o JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  SELECT * INTO v_parent FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.product_variants WHERE item_id = p_item) THEN
    RAISE EXCEPTION '% is itself a variant, so it can''t have its own options', v_parent.name;
  END IF;

  v_combos := commerce.generate_variants(p_data->'options');
  IF jsonb_typeof(coalesce(p_data->'variants', '[]')) <> 'array' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;

  DELETE FROM commerce.product_options WHERE item_id = p_item AND tenant_id = p_tenant;
  INSERT INTO commerce.product_options (tenant_id, item_id, position, name, "values")
    SELECT p_tenant, p_item, k, btrim(x->>'name'), ARRAY(SELECT btrim(v #>> '{}') FROM jsonb_array_elements(x->'values') v)
    FROM jsonb_array_elements(CASE WHEN jsonb_array_length(v_combos) > 0 THEN p_data->'options' ELSE '[]' END) WITH ORDINALITY t(x, k);

  FOR c IN SELECT * FROM jsonb_array_elements(v_combos) LOOP
    n := n + 1;
    SELECT x INTO v_in FROM jsonb_array_elements(coalesce(p_data->'variants', '[]')) x
      WHERE coalesce(btrim(x->>'option1'), '') = coalesce(c->>'option1', '')
        AND coalesce(btrim(x->>'option2'), '') = coalesce(c->>'option2', '')
        AND coalesce(btrim(x->>'option3'), '') = coalesce(c->>'option3', '')
      LIMIT 1;
    SELECT * INTO v_row FROM commerce.product_variants
      WHERE product_item_id = p_item AND coalesce(option1, '') = coalesce(c->>'option1', '')
        AND coalesce(option2, '') = coalesce(c->>'option2', '') AND coalesce(option3, '') = coalesce(c->>'option3', '');

    v_price := commerce.to_num(v_in->'price', 'price');
    IF v_price IS NULL THEN
      v_price := coalesce((SELECT price FROM inventory.items WHERE id = v_row.item_id), v_parent.price, 0);
    END IF;
    v_price := round(v_price, 2);
    IF v_price < 0 OR v_price > 100000000 THEN RAISE EXCEPTION 'Enter a price of 0 or more for %', c->>'title'; END IF;
    v_sku := nullif(btrim(coalesce(v_in->>'sku', '')), '');
    v_barcode := nullif(btrim(coalesce(v_in->>'barcode', '')), '');
    -- inventory needs a SKU: keep the one it has, or make one from the product's SKU and the option values
    IF v_sku IS NULL THEN
      v_sku := coalesce((SELECT sku FROM inventory.items WHERE id = v_row.item_id),
        left(coalesce(v_parent.sku, 'ITEM') || '-' || upper(btrim(regexp_replace(c->>'title', '[^A-Za-z0-9]+', '-', 'g'), '-')), 64));
    END IF;
    IF char_length(v_sku) > 64 OR char_length(v_barcode) > 64 THEN RAISE EXCEPTION 'Keep SKUs and barcodes under 64 characters'; END IF;
    v_active := coalesce((v_in->>'active')::boolean, true);

    BEGIN
      IF v_row.id IS NOT NULL THEN
        UPDATE inventory.items SET name = left(v_parent.name || ' - ' || (c->>'title'), 200), sku = v_sku, barcode = v_barcode,
            price = v_price, updated_at = now()
          WHERE id = v_row.item_id AND tenant_id = p_tenant;
        UPDATE commerce.product_variants SET title = c->>'title', position = n, active = v_active WHERE id = v_row.id;
        v_keep := v_keep || v_row.id;
      ELSE
        INSERT INTO inventory.items (tenant_id, name, sku, barcode, price, unit, category_id, vendor_id, quantity, reorder_level)
          VALUES (p_tenant, left(v_parent.name || ' - ' || (c->>'title'), 200), v_sku, v_barcode, v_price, v_parent.unit,
            v_parent.category_id, v_parent.vendor_id, 0, 0)
          RETURNING id INTO v_new;
        INSERT INTO commerce.product_variants (tenant_id, product_item_id, item_id, option1, option2, option3, title, position, active)
          VALUES (p_tenant, p_item, v_new, c->>'option1', c->>'option2', c->>'option3', c->>'title', n, v_active)
          RETURNING id INTO v_new;
        v_keep := v_keep || v_new;
      END IF;
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION 'The SKU or barcode for % is already used by another item', c->>'title';
    END;
    v_row := NULL;
    v_in := NULL;
  END LOOP;

  UPDATE commerce.product_variants SET active = false
    WHERE product_item_id = p_item AND tenant_id = p_tenant AND NOT (id = ANY (v_keep));

  RETURN commerce.get_variants(p_tenant, p_item);
END;
$$;

-- ---------------------------------------------------------------- discounts: pure verdict

-- Port of evaluateDiscount. p_subtotal is the whole cart before discount (for the minimum),
-- p_eligible is the part of it the code covers. Returns ok/reason/message/amount/free_shipping.
CREATE OR REPLACE FUNCTION commerce.discount_verdict(d commerce.discount_codes, p_subtotal NUMERIC, p_eligible NUMERIC,
  p_used INT, p_customer_used INT, p_now TIMESTAMPTZ, p_currency TEXT)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  v_amount NUMERIC := 0;
BEGIN
  IF d.id IS NULL OR NOT d.active THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'inactive', 'message', 'That code isn''t valid');
  END IF;
  IF d.starts_at IS NOT NULL AND p_now < d.starts_at THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_started', 'message', 'That code can''t be used yet');
  END IF;
  IF d.ends_at IS NOT NULL AND p_now >= d.ends_at THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'expired', 'message', 'That code has expired');
  END IF;
  IF d.usage_limit IS NOT NULL AND coalesce(p_used, 0) >= d.usage_limit THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'usage_limit_reached', 'message', 'That code has been used up');
  END IF;
  IF d.per_customer_limit IS NOT NULL AND coalesce(p_customer_used, 0) >= d.per_customer_limit THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_used', 'message', 'You have already used this code');
  END IF;
  IF d.min_subtotal IS NOT NULL AND coalesce(p_subtotal, 0) < d.min_subtotal THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'below_minimum', 'message',
      format('Spend %s %s or more to use this code', p_currency, to_char(d.min_subtotal, 'FM999999990.00')));
  END IF;
  IF d.kind <> 'free_shipping' AND coalesce(p_eligible, 0) <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_eligible', 'message', 'That code doesn''t cover anything in your cart');
  END IF;

  IF d.kind = 'percent' THEN
    IF d.value < 0 OR d.value > 100 THEN RAISE EXCEPTION 'Discount percent out of range'; END IF;
    v_amount := round(p_eligible * d.value / 100, 2);   -- half-up to the cent
  ELSIF d.kind = 'fixed' THEN
    v_amount := least(round(d.value, 2), p_eligible);   -- never more than what it covers
  END IF;
  RETURN jsonb_build_object('ok', true, 'code', d.code, 'kind', d.kind, 'amount', v_amount,
    'free_shipping', d.kind = 'free_shipping');
END;
$$;

-- Spread an order discount over the eligible lines in proportion to their price, cent-exact
-- (largest remainder), then recompute each line's tax on the discounted amount.
CREATE OR REPLACE FUNCTION commerce.spread_discount(p_lines JSONB, p_amount NUMERIC)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  v_total_cents BIGINT := round(coalesce(p_amount, 0) * 100);
  v_base BIGINT;
  v_left BIGINT;
  r RECORD;
  v_out JSONB := '[]';
  v_share JSONB := '{}';
  l JSONB;
  v_disc NUMERIC;
  v_gross NUMERIC;
  v_rate NUMERIC;
  k INT := 0;
BEGIN
  IF v_total_cents <= 0 THEN RETURN p_lines; END IF;
  SELECT coalesce(sum((round((x->>'net')::numeric * 100))::bigint), 0) INTO v_base
    FROM jsonb_array_elements(p_lines) x WHERE coalesce((x->>'eligible')::boolean, true);
  IF v_base <= 0 THEN RETURN p_lines; END IF;
  v_total_cents := least(v_total_cents, v_base);

  v_left := v_total_cents;
  FOR r IN
    SELECT n, (v_total_cents * (round((x->>'net')::numeric * 100))::bigint) / v_base AS whole,
           (v_total_cents * (round((x->>'net')::numeric * 100))::bigint) % v_base AS rest
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY t(x, n)
    WHERE coalesce((x->>'eligible')::boolean, true)
  LOOP
    v_share := v_share || jsonb_build_object(r.n::text, r.whole);
    v_left := v_left - r.whole;
  END LOOP;
  FOR r IN
    SELECT n FROM jsonb_array_elements(p_lines) WITH ORDINALITY t(x, n)
    WHERE coalesce((x->>'eligible')::boolean, true)
    ORDER BY (v_total_cents * (round((x->>'net')::numeric * 100))::bigint) % v_base DESC, n
  LOOP
    EXIT WHEN v_left <= 0;
    v_share := jsonb_set(v_share, ARRAY[r.n::text], to_jsonb((v_share->>r.n::text)::bigint + 1));
    v_left := v_left - 1;
  END LOOP;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    k := k + 1;
    IF v_share ? k::text THEN
      v_gross := round((l->>'quantity')::int * (l->>'unit_price')::numeric, 2);
      v_disc := coalesce((l->>'discount')::numeric, 0) + (v_share->>k::text)::bigint / 100.0;
      v_rate := coalesce((l->>'tax_rate')::numeric, 0);
      l := l || jsonb_build_object('discount', v_disc, 'net', v_gross - v_disc,
        'tax', round(v_gross * v_rate / 100, 2) - round(v_disc * v_rate / 100, 2),
        'total', v_gross - v_disc + round(v_gross * v_rate / 100, 2) - round(v_disc * v_rate / 100, 2));
    END IF;
    v_out := v_out || jsonb_build_array(l - 'eligible');
  END LOOP;
  RETURN v_out;
END;
$$;

-- Prices an online cart with an optional code. Used by both the preview and the checkout so they agree.
-- p_lock locks the code row so the usage limit holds when two people check out at once.
CREATE OR REPLACE FUNCTION commerce.online_totals(p_tenant UUID, p_lines JSONB, p_code TEXT, p_email TEXT, p_lock BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  v_lines JSONB;
  d commerce.discount_codes;
  v_code TEXT := upper(btrim(coalesce(p_code, '')));
  v_subtotal NUMERIC;
  v_eligible NUMERIC;
  v_used INT;
  v_cust INT;
  v_verdict JSONB;
  v_tax NUMERIC;
  v_shipping NUMERIC;
  v_free BOOLEAN := false;
  v_disc NUMERIC := 0;
  v_saved NUMERIC := 0;
BEGIN
  v_lines := commerce.price_lines(p_tenant, p_lines, true);
  SELECT sum((l->>'net')::numeric) INTO v_subtotal FROM jsonb_array_elements(v_lines) l;

  IF v_code <> '' THEN
    IF v_code !~ '^[A-Z0-9][A-Z0-9_-]{1,31}$' THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
    IF p_lock THEN
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code FOR UPDATE;
    ELSE
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code;
    END IF;
    IF NOT FOUND THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;

    -- Mark which lines the code covers: chosen products include all their variants
    v_lines := (SELECT jsonb_agg(l || jsonb_build_object('eligible', d.applies_to = 'all'
        OR (l->>'item_id')::uuid = ANY (d.item_ids)
        OR coalesce(commerce.variant_parent((l->>'item_id')::uuid) = ANY (d.item_ids), false)) ORDER BY n)
      FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
    SELECT coalesce(sum((l->>'net')::numeric), 0) INTO v_eligible FROM jsonb_array_elements(v_lines) l WHERE (l->>'eligible')::boolean;

    SELECT count(*) INTO v_used FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.code_id = d.id AND o.status <> 'cancelled';
    SELECT count(*) INTO v_cust FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.code_id = d.id AND o.status <> 'cancelled' AND lower(r.email) = lower(btrim(coalesce(p_email, '')));

    v_verdict := commerce.discount_verdict(d, v_subtotal, v_eligible, v_used, v_cust, now(), s.currency);
    IF NOT (v_verdict->>'ok')::boolean THEN RAISE EXCEPTION '%', v_verdict->>'message'; END IF;
    v_disc := (v_verdict->>'amount')::numeric;
    v_free := (v_verdict->>'free_shipping')::boolean;
    v_lines := commerce.spread_discount(v_lines, v_disc);
    v_lines := (SELECT jsonb_agg(l - 'eligible' ORDER BY n) FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
  END IF;

  SELECT sum((l->>'tax')::numeric) INTO v_tax FROM jsonb_array_elements(v_lines) l;
  -- Free shipping over a threshold is judged on the cart before any code, as shoppers see it
  v_shipping := CASE WHEN s.free_shipping_over IS NOT NULL AND v_subtotal >= s.free_shipping_over THEN 0 ELSE s.shipping_fee END;
  IF v_free THEN v_saved := v_shipping; v_shipping := 0; END IF;

  RETURN jsonb_build_object('lines', v_lines, 'subtotal', v_subtotal, 'discount', v_disc, 'tax', v_tax,
    'shipping', v_shipping, 'shipping_saved', v_saved, 'total', v_subtotal - v_disc + v_tax + v_shipping,
    'code', CASE WHEN d.id IS NOT NULL THEN d.code END, 'code_id', d.id, 'kind', d.kind, 'currency', s.currency);
END;
$$;

-- Public preview for the storefront's code box
CREATE OR REPLACE FUNCTION commerce.shop_check_discount(p_slug TEXT, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings;
  t JSONB;
BEGIN
  IF p_slug IS NULL OR lower(p_slug) !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(p_slug) AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This shop is not open right now'; END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  t := commerce.online_totals(s.tenant_id, p_data->'lines', p_data->>'code', p_data->>'email', false);
  RETURN json_build_object('code', t->'code', 'kind', t->'kind', 'subtotal', t->'subtotal', 'discount', t->'discount',
    'tax', t->'tax', 'shipping', t->'shipping', 'shipping_saved', t->'shipping_saved', 'total', t->'total');
END;
$$;

-- ---------------------------------------------------------------- discounts: merchant side

CREATE OR REPLACE FUNCTION commerce.list_discount_codes(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', d.id, 'code', d.code, 'kind', d.kind, 'value', d.value,
      'min_subtotal', d.min_subtotal, 'starts_at', d.starts_at, 'ends_at', d.ends_at, 'usage_limit', d.usage_limit,
      'per_customer_limit', d.per_customer_limit, 'applies_to', d.applies_to, 'item_ids', d.item_ids, 'active', d.active,
      'note', d.note, 'created_at', d.created_at,
      'status', CASE WHEN NOT d.active THEN 'off' WHEN d.starts_at > now() THEN 'scheduled'
                     WHEN d.ends_at <= now() THEN 'expired'
                     WHEN d.usage_limit IS NOT NULL AND u.used >= d.usage_limit THEN 'used_up' ELSE 'live' END,
      'used', u.used, 'saved', u.saved,
      'products', (SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name)) FROM inventory.items i
                   WHERE i.id = ANY (d.item_ids) AND i.tenant_id = p_tenant))
    ORDER BY d.active DESC, d.created_at DESC)
    FROM commerce.discount_codes d
    LEFT JOIN LATERAL (SELECT count(*)::int AS used, coalesce(sum(r.amount + r.shipping_saved), 0) AS saved
      FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
      WHERE r.code_id = d.id AND o.status <> 'cancelled') u ON true
    WHERE d.tenant_id = p_tenant), '[]'::json);
END;
$$;

CREATE OR REPLACE FUNCTION commerce.save_discount_code(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_code TEXT := upper(btrim(coalesce(p_data->>'code', '')));
  v_kind TEXT := coalesce(p_data->>'kind', '');
  v_value NUMERIC := coalesce(commerce.to_num(p_data->'value', 'value'), 0);
  v_min NUMERIC := commerce.to_num(p_data->'min_subtotal', 'minimum order');
  v_start TIMESTAMPTZ := nullif(p_data->>'starts_at', '')::timestamptz;
  v_end TIMESTAMPTZ := nullif(p_data->>'ends_at', '')::timestamptz;
  v_limit INT := commerce.to_int(p_data->'usage_limit', 'usage limit');
  v_per INT := commerce.to_int(p_data->'per_customer_limit', 'per customer limit');
  v_applies TEXT := coalesce(nullif(p_data->>'applies_to', ''), 'all');
  v_items UUID[];
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF v_code !~ '^[A-Z0-9][A-Z0-9_-]{1,31}$' THEN
    RAISE EXCEPTION 'Use 2 to 32 letters, numbers, dashes or underscores for the code';
  END IF;
  IF v_kind NOT IN ('percent', 'fixed', 'free_shipping') THEN RAISE EXCEPTION 'Choose what the code gives'; END IF;
  IF v_kind = 'percent' AND (v_value <= 0 OR v_value > 100) THEN RAISE EXCEPTION 'Enter a percent from 1 to 100'; END IF;
  IF v_kind = 'fixed' AND v_value <= 0 THEN RAISE EXCEPTION 'Enter an amount above 0'; END IF;
  IF v_kind = 'free_shipping' THEN v_value := 0; END IF;
  IF v_min IS NOT NULL AND v_min < 0 THEN RAISE EXCEPTION 'The minimum order can''t be below 0'; END IF;
  IF v_min = 0 THEN v_min := NULL; END IF;
  IF v_start IS NOT NULL AND v_end IS NOT NULL AND v_end <= v_start THEN RAISE EXCEPTION 'The end must be after the start'; END IF;
  IF v_limit IS NOT NULL AND v_limit < 1 THEN RAISE EXCEPTION 'The usage limit must be 1 or more'; END IF;
  IF v_per IS NOT NULL AND v_per < 1 THEN RAISE EXCEPTION 'The per customer limit must be 1 or more'; END IF;
  IF v_applies NOT IN ('all', 'products') THEN RAISE EXCEPTION 'Choose what the code applies to'; END IF;
  IF char_length(v_note) > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;

  v_items := ARRAY(SELECT DISTINCT (x #>> '{}')::uuid FROM jsonb_array_elements(coalesce(p_data->'item_ids', '[]')) x
                   WHERE (x #>> '{}') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  IF v_applies = 'products' THEN
    IF cardinality(v_items) = 0 THEN RAISE EXCEPTION 'Pick at least one product'; END IF;
    IF EXISTS (SELECT 1 FROM unnest(v_items) u WHERE NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = u AND tenant_id = p_tenant)) THEN
      RAISE EXCEPTION 'A product you picked was not found';
    END IF;
  ELSE
    v_items := '{}';
  END IF;

  BEGIN
    IF p_id IS NULL THEN
      INSERT INTO commerce.discount_codes (tenant_id, code, kind, value, min_subtotal, starts_at, ends_at, usage_limit,
          per_customer_limit, applies_to, item_ids, active, note, created_by)
        VALUES (p_tenant, v_code, v_kind, v_value, v_min, v_start, v_end, v_limit, v_per, v_applies, v_items,
          coalesce((p_data->>'active')::boolean, true), v_note, auth.uid())
        RETURNING id INTO v_id;
    ELSE
      UPDATE commerce.discount_codes SET code = v_code, kind = v_kind, value = v_value, min_subtotal = v_min, starts_at = v_start,
          ends_at = v_end, usage_limit = v_limit, per_customer_limit = v_per, applies_to = v_applies, item_ids = v_items,
          active = coalesce((p_data->>'active')::boolean, active), note = v_note, updated_at = now()
        WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Code not found'; END IF;
    END IF;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'You already have a code called %', v_code;
  END;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION commerce.set_discount_active(p_tenant UUID, p_id UUID, p_active BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE commerce.discount_codes SET active = coalesce(p_active, false), updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Code not found'; END IF;
END;
$$;

-- ---------------------------------------------------------------- existing functions, extended

-- Same as before, plus: a variant of an online product is sold online, a product with variants needs
-- an option chosen, and a variant takes its tax setting from its product.
CREATE OR REPLACE FUNCTION commerce.price_lines(p_tenant uuid, p_lines jsonb, p_online boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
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
    ) AND NOT EXISTS (
      SELECT 1 FROM commerce.product_variants v JOIN commerce.products p ON p.tenant_id = v.tenant_id AND p.item_id = v.product_item_id
      WHERE v.item_id = v_item.id AND v.tenant_id = p_tenant AND v.active AND p.online
    ) THEN
      RAISE EXCEPTION '% is no longer sold online. Please remove it from your cart.', v_item.name;
    END IF;
    IF p_online AND EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = v_item.id AND v.active) THEN
      RAISE EXCEPTION 'Please choose an option for % before you check out', v_item.name;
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

    v_prod := NULL;
    SELECT * INTO v_prod FROM commerce.products WHERE tenant_id = p_tenant
      AND item_id = coalesce(commerce.variant_parent(v_item.id), v_item.id);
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
$function$;

-- Same as before, plus a discount code. With no code the totals are exactly what they were.
CREATE OR REPLACE FUNCTION commerce.shop_checkout(p_slug text, p_data jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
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
  v_totals JSONB;
  v_lines JSONB;
  v_subtotal NUMERIC;
  v_discount NUMERIC;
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

  IF (SELECT count(*) FROM commerce.orders WHERE tenant_id = v_tenant AND channel = 'online' AND created_at > now() - interval '1 hour') >= 60 THEN
    RAISE EXCEPTION 'This shop is taking a lot of orders right now. Please try again in a few minutes.';
  END IF;
  IF (SELECT count(*) FROM commerce.orders WHERE tenant_id = v_tenant AND lower(email) = v_email AND created_at > now() - interval '10 minutes') >= 3 THEN
    RAISE EXCEPTION 'You have just placed a few orders. Please wait a few minutes before you place another.';
  END IF;

  v_totals := commerce.online_totals(v_tenant, p_data->'lines', p_data->>'discount_code', v_email, true);
  v_lines := v_totals->'lines';
  v_subtotal := (v_totals->>'subtotal')::numeric;
  v_discount := (v_totals->>'discount')::numeric;
  v_tax := (v_totals->>'tax')::numeric;
  v_shipping := (v_totals->>'shipping')::numeric;
  v_total := (v_totals->>'total')::numeric;

  v_expected := commerce.to_num(p_data->'expected_total', 'the total');
  IF v_expected IS NULL OR round(v_expected, 2) <> v_total THEN
    RAISE EXCEPTION 'Your total is now % %. Please check your cart and try again.', s.currency, to_char(v_total, 'FM999999990.00');
  END IF;

  v_customer := commerce.customer_for(v_tenant, v_name, v_email, v_phone,
    concat_ws(', ', v_line1, v_line2, v_city, v_postcode, v_country));
  v_number := commerce.next_number(v_tenant);

  -- subtotal stays the sum of line nets (after any code), matching how register orders store it
  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone,
      address_line1, address_line2, city, postcode, country, note, currency, subtotal, discount, shipping, tax, total,
      discount_code, discount_code_id)
    VALUES (v_tenant, v_number, 'online', 'new', v_method, v_customer, v_name, v_email, v_phone,
      v_line1, v_line2, v_city, v_postcode, v_country, v_note, s.currency, v_subtotal - v_discount, v_discount, v_shipping, v_tax, v_total,
      v_totals->>'code', nullif(v_totals->>'code_id', '')::uuid)
    RETURNING id INTO v_order;
  PERFORM commerce.save_lines(v_tenant, v_order, v_lines);

  IF nullif(v_totals->>'code_id', '') IS NOT NULL THEN
    INSERT INTO commerce.discount_redemptions (tenant_id, code_id, order_id, code, email, customer_id, amount, shipping_saved)
      VALUES (v_tenant, (v_totals->>'code_id')::uuid, v_order, v_totals->>'code', v_email, v_customer, v_discount,
        (v_totals->>'shipping_saved')::numeric);
  END IF;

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
    'number', v_number, 'currency', s.currency, 'subtotal', v_subtotal, 'discount', v_discount, 'discount_code', v_totals->>'code',
    'shipping', v_shipping, 'tax', v_tax, 'total', v_total,
    'payment_method', v_method, 'pay_token', v_token, 'email', v_email,
    'bank_details', CASE WHEN v_method = 'bank_transfer' THEN s.bank_details END,
    'lines', (SELECT json_agg(json_build_object('name', l->>'name', 'quantity', (l->>'quantity')::int, 'total', (l->>'total')::numeric))
              FROM jsonb_array_elements(v_lines) l)
  );
END;
$function$;

-- Same as before, plus variants (options, combinations, stock per combination) and whether codes exist.
-- Variant items are not listed on their own.
CREATE OR REPLACE FUNCTION commerce.shop_info(p_slug text)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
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
    'products', coalesce((
      SELECT json_agg(json_build_object(
        'id', i.id, 'name', i.name,
        'price', CASE WHEN va.n > 0 THEN va.min_price ELSE round(coalesce(i.price, 0), 2) END, 'unit', i.unit,
        'photo_url', p.photo_url, 'description', p.description,
        'available', CASE WHEN va.n > 0 THEN least(va.stock, 99) ELSE greatest(least(i.quantity, 99), 0) END,
        'tax_rate', CASE WHEN p.no_tax THEN 0 ELSE coalesce(t.rate, 0) END,
        'options', CASE WHEN va.n > 0 THEN (SELECT json_agg(json_build_object('name', o.name, 'values', o."values") ORDER BY o.position)
                        FROM commerce.product_options o WHERE o.item_id = i.id) END,
        'variants', CASE WHEN va.n > 0 THEN va.list END
      ) ORDER BY p.sort, i.name)
      FROM commerce.products p
      JOIN inventory.items i ON i.id = p.item_id AND i.tenant_id = p.tenant_id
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
$function$;

-- Same as before, plus a product whose variants have prices can go online without a price of its own
CREATE OR REPLACE FUNCTION commerce.save_product(p_tenant uuid, p_item uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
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
  IF v_online AND coalesce((SELECT price FROM inventory.items WHERE id = p_item), 0) <= 0
     AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
                     WHERE v.product_item_id = p_item AND v.active AND coalesce(vi.price, 0) > 0) THEN
    RAISE EXCEPTION 'Give this item a price in Inventory before you sell it online';
  END IF;

  INSERT INTO commerce.products (tenant_id, item_id, online, photo_url, description, tax_rate_id, no_tax, sort, updated_at)
    VALUES (p_tenant, p_item, v_online, v_photo, v_desc, v_tax, coalesce((p_data->>'no_tax')::boolean, false), v_sort, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET online = EXCLUDED.online, photo_url = EXCLUDED.photo_url,
      description = EXCLUDED.description, tax_rate_id = EXCLUDED.tax_rate_id, no_tax = EXCLUDED.no_tax,
      sort = EXCLUDED.sort, updated_at = now();
END;
$function$;

-- Same as before, plus variant_of / variant_count / variant_stock so the Products page can group them
CREATE OR REPLACE FUNCTION commerce.list_products(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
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
      'sold_30', coalesce(sold.qty, 0),
      'variant_of', (SELECT v.product_item_id FROM commerce.product_variants v WHERE v.item_id = i.id AND v.active),
      'variant_count', va.n, 'variant_stock', va.stock, 'variant_min_price', va.min_price, 'variant_max_price', va.max_price
    ) ORDER BY coalesce(p.online, false) DESC, coalesce(p.sort, 0), i.name)
    FROM inventory.items i
    LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
    LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = i.tenant_id AND t.is_active
    LEFT JOIN LATERAL (
      SELECT sum(ol.quantity - ol.returned) AS qty FROM commerce.order_lines ol JOIN commerce.orders o ON o.id = ol.order_id
      WHERE ol.item_id = i.id AND o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'
    ) sold ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::int AS n, coalesce(sum(vi.quantity), 0) AS stock, min(round(vi.price, 2)) AS min_price, max(round(vi.price, 2)) AS max_price
      FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
      WHERE v.product_item_id = i.id AND v.active
    ) va ON true
    WHERE i.tenant_id = p_tenant
  ), '[]'::json);
END;
$function$;

-- ---------------------------------------------------------------- grants

REVOKE ALL ON FUNCTION commerce.generate_variants(JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.variant_parent(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.get_variants(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.save_variants(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.discount_verdict(commerce.discount_codes, NUMERIC, NUMERIC, INT, INT, TIMESTAMPTZ, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.spread_discount(JSONB, NUMERIC) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.online_totals(UUID, JSONB, TEXT, TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.list_discount_codes(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.save_discount_code(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.set_discount_active(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.shop_check_discount(TEXT, JSONB) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION commerce.generate_variants(JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.get_variants(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_variants(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.list_discount_codes(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_discount_code(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.set_discount_active(UUID, UUID, BOOLEAN) TO authenticated;
-- public storefront, like shop_info and shop_checkout
GRANT EXECUTE ON FUNCTION commerce.shop_check_discount(TEXT, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
