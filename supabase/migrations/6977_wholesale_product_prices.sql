-- 6977 Wholesale per-product prices, and trade pricing only for signed-in shoppers.
-- * commerce.wholesale_prices: a trade price per product on a wholesale price list.
-- * Checkout pricing (commerce.online_totals) gives a member each listed product at its trade price, as a
--   line discount (the same line discount the till uses, so tax and invoices work unchanged). Those lines
--   are left out of discount codes, so the list's percent-off covers the other products, never on top.
-- * Trade pricing now needs a signed-in shop session for that email (6976 trusted the typed email).
--   shop_check_discount and shop_checkout pass p_data->>'session' on in the request setting
--   commerce.shop_session; draft orders (owner-made) get shop prices.
-- * A list may now be 0% (product prices only).

CREATE TABLE IF NOT EXISTS commerce.wholesale_prices (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  list_id uuid NOT NULL REFERENCES commerce.wholesale_lists(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  price numeric(14,2) NOT NULL CHECK (price >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (list_id, item_id)
);
ALTER TABLE commerce.wholesale_prices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.wholesale_prices FROM PUBLIC, anon, authenticated;

ALTER TABLE commerce.wholesale_lists DROP CONSTRAINT IF EXISTS wholesale_lists_percent_check;
ALTER TABLE commerce.wholesale_lists ADD CONSTRAINT wholesale_lists_percent_check CHECK (percent >= 0 AND percent <= 90);

-- The wholesale list for this checkout: only when the shopper is signed in as that email
CREATE OR REPLACE FUNCTION commerce.wholesale_list_for(p_tenant uuid, p_email text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_email text := lower(btrim(coalesce(p_email, ''))); v_session text := coalesce(current_setting('commerce.shop_session', true), '');
BEGIN
  IF v_email = '' OR v_session = '' THEN RETURN NULL; END IF;
  IF commerce.shop_session_email(p_tenant, v_session) IS DISTINCT FROM v_email THEN RETURN NULL; END IF;
  RETURN (SELECT wl.id FROM commerce.wholesale_lists wl JOIN commerce.discount_codes dc ON dc.id = wl.code_id
    WHERE wl.tenant_id = p_tenant AND wl.active AND dc.active AND v_email = ANY (dc.emails)
    ORDER BY wl.percent DESC, wl.created_at LIMIT 1);
END $$;
REVOKE ALL ON FUNCTION commerce.wholesale_list_for(uuid, text) FROM PUBLIC, anon, authenticated;

-- Lines priced by commerce.price_lines -> listed products down to their trade price (never up), marked 'trade'
CREATE OR REPLACE FUNCTION commerce.wholesale_line_prices(p_tenant uuid, p_lines jsonb, p_list uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE l jsonb; v_out jsonb := '[]'; v_trade numeric; v_qty int; v_unit numeric; v_rate numeric; v_gross numeric; v_disc numeric; v_tax numeric;
BEGIN
  FOR l IN SELECT x FROM jsonb_array_elements(p_lines) WITH ORDINALITY t(x, n) ORDER BY n LOOP
    SELECT wp.price INTO v_trade FROM commerce.wholesale_prices wp
      WHERE wp.list_id = p_list AND wp.item_id IN ((l->>'item_id')::uuid, commerce.variant_parent((l->>'item_id')::uuid))
      ORDER BY wp.item_id = (l->>'item_id')::uuid DESC LIMIT 1;
    v_unit := (l->>'unit_price')::numeric;
    IF v_trade IS NULL OR v_trade >= v_unit OR jsonb_typeof(l->'subscribe') = 'string' THEN
      v_out := v_out || jsonb_build_array(l);
      CONTINUE;
    END IF;
    v_qty := (l->>'quantity')::int;
    v_rate := coalesce((l->>'tax_rate')::numeric, 0);
    v_gross := round(v_qty * v_unit, 2);
    v_disc := round(v_qty * (v_unit - v_trade), 2);
    -- Same tax rule as commerce.price_lines for a discounted line
    v_tax := round(v_gross * v_rate / 100, 2) - round(v_disc * v_rate / 100, 2);
    v_out := v_out || jsonb_build_array(l || jsonb_build_object('discount', v_disc, 'net', v_gross - v_disc, 'tax', v_tax,
      'total', v_gross - v_disc + v_tax, 'trade', true));
  END LOOP;
  RETURN v_out;
END $$;
REVOKE ALL ON FUNCTION commerce.wholesale_line_prices(uuid, jsonb, uuid) FROM PUBLIC, anon, authenticated;

-- Checkout pricing: as before, plus trade prices and the trade-code rules above
CREATE OR REPLACE FUNCTION commerce.online_totals(p_tenant uuid, p_lines jsonb, p_code text, p_email text, p_lock boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_ws UUID;
  v_ws_code UUID;
BEGIN
  v_lines := commerce.price_lines(p_tenant, p_lines, true);
  v_ws := commerce.wholesale_list_for(p_tenant, p_email);
  IF v_ws IS NOT NULL THEN
    v_lines := commerce.wholesale_line_prices(p_tenant, v_lines, v_ws);
  END IF;
  SELECT sum((l->>'net')::numeric) INTO v_subtotal FROM jsonb_array_elements(v_lines) l;

  IF v_code <> '' THEN
    IF v_code !~ '^[A-Z0-9][A-Z0-9_-]{1,31}$' THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
    IF p_lock THEN
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code FOR UPDATE;
    ELSE
      SELECT * INTO d FROM commerce.discount_codes WHERE tenant_id = p_tenant AND code = v_code;
    END IF;
    IF NOT FOUND THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
    -- A wholesale list's code works only for its signed-in members
    SELECT id INTO v_ws_code FROM commerce.wholesale_lists WHERE code_id = d.id;
    IF v_ws_code IS NOT NULL AND v_ws_code IS DISTINCT FROM v_ws THEN
      RAISE EXCEPTION 'Sign in to your account to get your trade prices';
    END IF;

    v_lines := (SELECT jsonb_agg(l || jsonb_build_object('eligible', NOT coalesce((l->>'trade')::boolean, false) AND (d.applies_to = 'all'
        OR (l->>'item_id')::uuid = ANY (d.item_ids)
        OR coalesce(commerce.variant_parent((l->>'item_id')::uuid) = ANY (d.item_ids), false))) ORDER BY n)
      FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
    SELECT coalesce(sum((l->>'net')::numeric), 0) INTO v_eligible FROM jsonb_array_elements(v_lines) l WHERE (l->>'eligible')::boolean;

    IF v_ws_code IS NOT NULL AND (v_eligible <= 0 OR d.value = 0) THEN
      -- Every item already has its trade price (or the list is product prices only): nothing more to take off
      IF d.min_subtotal IS NOT NULL AND v_subtotal < d.min_subtotal THEN
        RAISE EXCEPTION 'Spend % % or more to use this code', s.currency, to_char(d.min_subtotal, 'FM999999990.00');
      END IF;
      v_disc := 0;
    ELSE
      SELECT count(*) INTO v_used FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
        WHERE r.code_id = d.id AND o.status <> 'cancelled';
      SELECT count(*) INTO v_cust FROM commerce.discount_redemptions r JOIN commerce.orders o ON o.id = r.order_id
        WHERE r.code_id = d.id AND o.status <> 'cancelled' AND lower(r.email) = lower(btrim(coalesce(p_email, '')));

      v_verdict := commerce.discount_verdict(d, v_subtotal, v_eligible, v_used, v_cust, now(), s.currency);
      IF NOT (v_verdict->>'ok')::boolean THEN RAISE EXCEPTION '%', v_verdict->>'message'; END IF;
      v_disc := (v_verdict->>'amount')::numeric;
      v_disc := commerce.discount_rules_check(d, p_tenant, p_email, v_lines, v_disc, p_lock);
      v_free := (v_verdict->>'free_shipping')::boolean;
      v_lines := commerce.spread_discount(v_lines, v_disc);
    END IF;
    v_lines := (SELECT jsonb_agg(l - 'eligible' ORDER BY n) FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));
  END IF;
  v_lines := (SELECT jsonb_agg(l - 'trade' ORDER BY n) FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n));

  SELECT sum((l->>'tax')::numeric) INTO v_tax FROM jsonb_array_elements(v_lines) l;
  v_shipping := CASE WHEN s.free_shipping_over IS NOT NULL AND v_subtotal >= s.free_shipping_over THEN 0 ELSE s.shipping_fee END;
  IF v_free THEN v_saved := v_shipping; v_shipping := 0; END IF;

  RETURN jsonb_build_object('lines', v_lines, 'subtotal', v_subtotal, 'discount', v_disc, 'tax', v_tax,
    'shipping', v_shipping, 'shipping_saved', v_saved, 'total', v_subtotal - v_disc + v_tax + v_shipping,
    'code', CASE WHEN d.id IS NOT NULL THEN d.code END, 'code_id', d.id, 'kind', d.kind, 'currency', s.currency);
END;
$function$;

-- Pass the shopper's session into checkout pricing. These two functions are long and owned elsewhere, so this
-- adds one line at the top of their bodies instead of restating them; it runs once (it checks for itself).
DO $$
DECLARE f text; d text;
BEGIN
  FOREACH f IN ARRAY ARRAY['commerce.shop_checkout(text,jsonb)', 'commerce.shop_check_discount(text,jsonb)'] LOOP
    d := pg_get_functiondef(f::regprocedure);
    IF position('commerce.shop_session' IN d) = 0 THEN
      d := regexp_replace(d, E'\nBEGIN\n',
        E'\nBEGIN\n  PERFORM set_config(''commerce.shop_session'', left(coalesce(p_data->>''session'', ''''), 64), true);\n');
      IF position('commerce.shop_session' IN d) = 0 THEN RAISE EXCEPTION 'Could not add the session line to %', f; END IF;
      EXECUTE d;
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------- owner screens

CREATE OR REPLACE FUNCTION commerce.list_wholesale(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.list_wholesale', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  RETURN jsonb_build_object(
    'lists', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'group_id', w.group_id, 'group', g.name,
        'percent', w.percent, 'min_subtotal', w.min_subtotal, 'active', w.active,
        'members', (SELECT count(*) FROM revenue.customer_group_members m WHERE m.group_id = w.group_id AND m.tenant_id = p_tenant),
        'with_email', cardinality(commerce.wholesale_emails(p_tenant, w.group_id)),
        'orders', (SELECT count(*) FROM commerce.discount_redemptions r WHERE r.code_id = w.code_id),
        'saved', (SELECT coalesce(sum(r.amount), 0) FROM commerce.discount_redemptions r WHERE r.code_id = w.code_id),
        'prices', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', wp.item_id, 'name', i.name, 'sku', i.sku,
            'price', wp.price, 'shop_price', commerce.online_price(p_tenant, wp.item_id)) ORDER BY i.name)
          FROM commerce.wholesale_prices wp JOIN inventory.items i ON i.id = wp.item_id WHERE wp.list_id = w.id), '[]')) ORDER BY w.name)
      FROM commerce.wholesale_lists w JOIN revenue.customer_groups g ON g.id = w.group_id WHERE w.tenant_id = p_tenant), '[]'),
    'groups', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name,
        'members', (SELECT count(*) FROM revenue.customer_group_members m WHERE m.group_id = g.id)) ORDER BY g.name)
      FROM revenue.customer_groups g WHERE g.tenant_id = p_tenant), '[]'));
END $$;

-- Same as 6976, but 0% is allowed (a list of product prices only)
CREATE OR REPLACE FUNCTION commerce.save_wholesale(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_name text := commerce.clean(p_data->>'name', 81);
  v_group uuid := commerce.sf_uuid(p_data->>'group_id');
  v_pct numeric := coalesce(commerce.to_num(p_data->'percent', 'percent'), 0);
  v_min numeric;
  v_active boolean := coalesce((p_data->>'active')::boolean, true);
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_wholesale', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF v_name IS NULL OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Give the price list a name (up to 80 characters)'; END IF;
  IF v_group IS NULL OR NOT EXISTS (SELECT 1 FROM revenue.customer_groups WHERE id = v_group AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a customer group';
  END IF;
  IF v_pct < 0 OR v_pct > 90 THEN RAISE EXCEPTION 'Enter a discount from 0%% to 90%%'; END IF;
  IF nullif(btrim(coalesce(p_data->>'min_subtotal', '')), '') IS NOT NULL THEN
    v_min := commerce.to_num(p_data->'min_subtotal', 'minimum order');
    IF v_min IS NULL OR v_min < 0 THEN RAISE EXCEPTION 'Enter a minimum order of zero or more'; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.wholesale_lists WHERE tenant_id = p_tenant AND group_id = v_group AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'That group already has a price list';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.wholesale_lists (tenant_id, name, group_id, percent, min_subtotal, active, created_by)
      VALUES (p_tenant, v_name, v_group, round(v_pct, 2), v_min, v_active, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.wholesale_lists SET name = v_name, group_id = v_group, percent = round(v_pct, 2), min_subtotal = v_min,
      active = v_active, updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM commerce.wholesale_sync(v_id);
  RETURN commerce.list_wholesale(p_tenant);
END $$;

-- Replace a list's product prices with p_prices = [{item_id, price}] (empty list clears them)
CREATE OR REPLACE FUNCTION commerce.save_wholesale_prices(p_tenant uuid, p_list uuid, p_prices jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE l jsonb; v_item uuid; v_price numeric; v_seen uuid[] := '{}'; i inventory.items;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_wholesale_prices', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF NOT EXISTS (SELECT 1 FROM commerce.wholesale_lists WHERE id = p_list AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF jsonb_typeof(p_prices) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF jsonb_array_length(p_prices) > 2000 THEN RAISE EXCEPTION 'A price list can have up to 2,000 product prices'; END IF;
  DELETE FROM commerce.wholesale_prices WHERE list_id = p_list;
  FOR l IN SELECT * FROM jsonb_array_elements(p_prices) LOOP
    v_item := commerce.sf_uuid(l->>'item_id');
    SELECT * INTO i FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'One of the products is no longer in your catalogue'; END IF;
    IF v_item = ANY (v_seen) THEN RAISE EXCEPTION '% is in the list twice', i.name; END IF;
    v_seen := v_seen || v_item;
    v_price := commerce.to_num(l->'price', 'price');
    IF v_price IS NULL OR v_price < 0 OR v_price > 100000000 THEN RAISE EXCEPTION 'Enter a trade price of zero or more for %', i.name; END IF;
    INSERT INTO commerce.wholesale_prices (tenant_id, list_id, item_id, price) VALUES (p_tenant, p_list, v_item, round(v_price, 2));
  END LOOP;
  UPDATE commerce.wholesale_lists SET updated_at = now() WHERE id = p_list;
  RETURN commerce.list_wholesale(p_tenant);
END $$;

-- The account also lists the shopper's trade prices (so the shop can show them)
CREATE OR REPLACE FUNCTION commerce.shop_trade_prices(p_slug text, p_session text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; v_email text; v_list uuid;
BEGIN
  s := commerce.sf_shop(p_slug);
  v_email := commerce.shop_session_email(s.tenant_id, p_session);
  IF v_email IS NULL THEN RETURN '{}'::jsonb; END IF;
  PERFORM set_config('commerce.shop_session', p_session, true);
  v_list := commerce.wholesale_list_for(s.tenant_id, v_email);
  IF v_list IS NULL THEN RETURN '{}'::jsonb; END IF;
  RETURN coalesce((SELECT jsonb_object_agg(wp.item_id, wp.price) FROM commerce.wholesale_prices wp
    WHERE wp.list_id = v_list AND wp.price < coalesce(commerce.online_price(s.tenant_id, wp.item_id), 0)), '{}'::jsonb);
END $$;

REVOKE ALL ON FUNCTION commerce.save_wholesale_prices(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.save_wholesale_prices(uuid, uuid, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION commerce.shop_trade_prices(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_trade_prices(text, text) TO anon, authenticated;
