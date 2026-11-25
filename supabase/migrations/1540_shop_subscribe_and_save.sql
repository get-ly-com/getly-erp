-- 1540 Shop subscribe and save.
-- A shop product can be bought once or on a repeat ("Subscribe and save N%, every 2 weeks / month / 2 months").
-- The first delivery is a normal online order at the subscribe price. Checkout then opens a billing subscription
-- (the same billing.subscriptions the Subscriptions module runs), and each renewal invoice billing raises becomes a
-- new shop order to pack and ship. Shoppers manage or cancel through the billing portal (/billing/<token>).

ALTER TABLE commerce.products
  ADD COLUMN IF NOT EXISTS subscribe boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS subscribe_discount numeric(5,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS subscribe_every text[] NOT NULL DEFAULT ARRAY['month:1'];

DO $$ BEGIN
  ALTER TABLE commerce.products ADD CONSTRAINT products_subscribe_discount_chk CHECK (subscribe_discount >= 0 AND subscribe_discount <= 50);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE commerce.products ADD CONSTRAINT products_subscribe_every_chk
    CHECK (cardinality(subscribe_every) BETWEEN 1 AND 6 AND subscribe_every <@ ARRAY['week:1','week:2','week:4','month:1','month:2','month:3']);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Which billing subscriptions came from the shop, and the order that started each one
CREATE TABLE IF NOT EXISTS commerce.shop_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  subscription_id uuid NOT NULL UNIQUE REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  order_id uuid NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  every text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS shop_subscriptions_tenant_idx ON commerce.shop_subscriptions (tenant_id, created_at DESC);
ALTER TABLE commerce.shop_subscriptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.shop_subscriptions FROM PUBLIC, anon, authenticated;

-- 'month:2' -> words for shoppers
CREATE OR REPLACE FUNCTION commerce.sub_every_label(p_every text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_every
    WHEN 'week:1' THEN 'every week' WHEN 'week:2' THEN 'every 2 weeks' WHEN 'week:4' THEN 'every 4 weeks'
    WHEN 'month:1' THEN 'every month' WHEN 'month:2' THEN 'every 2 months' WHEN 'month:3' THEN 'every 3 months' END
$$;

-- Price of one unit bought on subscription. Raises if the product does not offer that repeat.
CREATE OR REPLACE FUNCTION commerce.sub_price(p_tenant uuid, p_item uuid, p_price numeric, p_every text)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE p commerce.products;
BEGIN
  SELECT * INTO p FROM commerce.products
    WHERE tenant_id = p_tenant AND item_id = coalesce(commerce.variant_parent(p_item), p_item);
  IF NOT FOUND OR NOT p.subscribe OR NOT (p_every = ANY (p.subscribe_every)) THEN
    RAISE EXCEPTION 'That repeat delivery is no longer offered. Please choose again.';
  END IF;
  RETURN round(p_price * (1 - p.subscribe_discount / 100), 2);
END $$;

-- Sale, pre-order and subscribe facts for the storefront (adds 'subscribe' to 913's offer)
CREATE OR REPLACE FUNCTION commerce.sf_offer(p_tenant uuid, p_item uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE p commerce.products; v_base NUMERIC; v_qty INT; v_now NUMERIC; v_pre BOOLEAN; v_sub BOOLEAN;
BEGIN
  SELECT round(coalesce(price, 0), 2), quantity INTO v_base, v_qty FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF v_base IS NULL THEN RETURN NULL; END IF;
  p := commerce.sf_product_of(p_tenant, p_item);
  v_now := commerce.online_price(p_tenant, p_item);
  v_pre := commerce.preorder_ok(p_tenant, p_item, 1);
  v_sub := coalesce(p.subscribe, false);
  IF v_now >= v_base AND NOT v_pre AND NOT v_sub THEN RETURN NULL; END IF;
  RETURN json_build_object(
    'was', CASE WHEN v_now < v_base THEN v_base END,
    'sale_ends', CASE WHEN v_now < v_base THEN p.sale_ends_at END,
    'preorder', CASE WHEN v_pre THEN json_build_object('ships_on', p.preorder_ships_on, 'note', p.preorder_note) END,
    'subscribe', CASE WHEN v_sub THEN json_build_object(
        'discount', p.subscribe_discount, 'price', round(v_now * (1 - p.subscribe_discount / 100), 2),
        'options', (SELECT json_agg(json_build_object('key', e, 'label', commerce.sub_every_label(e)) ORDER BY o)
                    FROM unnest(p.subscribe_every) WITH ORDINALITY u(e, o))) END,
    'in_stock', greatest(least(coalesce(v_qty, 0) - commerce.preorder_open_qty(p_tenant, p_item), 99), 0));
END $function$;

-- price_lines: online lines may carry "subscribe": "month:1"; the unit price is then the subscribe price,
-- and the line keeps the key so checkout can open the subscription.
DO $$
DECLARE src text := pg_get_functiondef('commerce.price_lines(uuid,jsonb,boolean)'::regprocedure); n text;
BEGIN
  IF position('commerce.sub_price' in src) > 0 THEN RETURN; END IF;
  n := replace(src, $a$'price', CASE WHEN p_online THEN l->'price' END,$a$,
    $b$'price', CASE WHEN p_online THEN l->'price' END,
      'subscribe', CASE WHEN p_online AND jsonb_typeof(l->'subscribe') = 'string' THEN l->'subscribe' END,$b$);
  n := replace(n, $a$ELSE round(coalesce(v_item.price, 0), 2) END;$a$,
    $b$ELSE round(coalesce(v_item.price, 0), 2) END;
    IF p_online AND jsonb_typeof(l->'subscribe') = 'string' THEN
      v_price := commerce.sub_price(p_tenant, v_item.id, v_price, l->>'subscribe');
    END IF;$b$);
  n := replace(n, $a$      || CASE WHEN v_mod IS NOT NULL$a$,
    $b$      || CASE WHEN p_online AND jsonb_typeof(l->'subscribe') = 'string' THEN jsonb_build_object('subscribe', l->>'subscribe') ELSE '{}'::jsonb END
      || CASE WHEN v_mod IS NOT NULL$b$);
  IF (length(n) - length(src)) < 300 OR position('commerce.sub_price' in n) = 0 OR position($c$jsonb_build_object('subscribe'$c$ in n) = 0
     OR position($c$'subscribe', CASE WHEN p_online$c$ in n) = 0 THEN
    RAISE EXCEPTION 'price_lines patch did not apply';
  END IF;
  EXECUTE n;
END $$;

-- Open one billing subscription per repeat chosen in an order
CREATE OR REPLACE FUNCTION commerce.sub_after_checkout(p_tenant uuid, p_order uuid, p_totals jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  o commerce.orders; e text; v_unit text; v_count int; v_start date; v_sub uuid; v_num int; l jsonb; v_plan uuid; v_item uuid; v_name text;
BEGIN
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND OR o.customer_id IS NULL THEN RETURN; END IF;
  FOR e IN SELECT DISTINCT x->>'subscribe' FROM jsonb_array_elements(p_totals->'lines') x WHERE coalesce(x->>'subscribe', '') <> '' LOOP
    v_unit := split_part(e, ':', 1); v_count := split_part(e, ':', 2)::int;
    v_start := CASE v_unit WHEN 'week' THEN current_date + v_count * 7 ELSE (current_date + make_interval(months => v_count))::date END;
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 5601));
    SELECT coalesce(max(number), 0) + 1 INTO v_num FROM billing.subscriptions WHERE tenant_id = p_tenant;
    INSERT INTO billing.subscriptions (tenant_id, number, customer_id, currency, interval_unit, interval_count, status, start_date,
        billing_day, next_billing_date, auto_renew, pay_link, due_days, portal_token, notes)
      VALUES (p_tenant, v_num, o.customer_id, o.currency, v_unit, v_count, 'active', v_start,
        extract(day FROM v_start)::int, v_start, true, CASE WHEN o.payment_method = 'card_online' THEN 'online' ELSE 'none' END,
        CASE WHEN o.payment_method = 'card_online' THEN 0 ELSE 7 END, encode(extensions.gen_random_bytes(32), 'hex'),
        'Subscribe and save from online order #' || o.number || ', ' || commerce.sub_every_label(e))
      RETURNING id INTO v_sub;
    FOR l IN SELECT x FROM jsonb_array_elements(p_totals->'lines') x WHERE x->>'subscribe' = e LOOP
      v_item := (l->>'item_id')::uuid;
      SELECT name INTO v_name FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant;
      v_plan := NULL;
      SELECT id INTO v_plan FROM billing.plans WHERE tenant_id = p_tenant AND item_id = v_item AND interval_unit = v_unit
        AND interval_count = v_count AND description = 'shop:subscribe' LIMIT 1;
      IF v_plan IS NULL THEN
        INSERT INTO billing.plans (tenant_id, name, description, interval_unit, interval_count, trial_days, item_id, tax_rate_id, portal_quantity, is_active)
          VALUES (p_tenant, left(v_name || ', ' || commerce.sub_every_label(e), 120), 'shop:subscribe', v_unit, v_count, 0, v_item,
            nullif(l->>'tax_rate_id', '')::uuid, true, true)
          RETURNING id INTO v_plan;
      END IF;
      INSERT INTO billing.subscription_lines (tenant_id, subscription_id, plan_id, quantity, unit_price, setup_fee)
        VALUES (p_tenant, v_sub, v_plan, (l->>'quantity')::int, (l->>'unit_price')::numeric, 0);
    END LOOP;
    INSERT INTO commerce.shop_subscriptions (tenant_id, subscription_id, order_id, every) VALUES (p_tenant, v_sub, p_order, e);
    PERFORM billing.log_event(v_sub, 'created', jsonb_build_object('source', 'shop', 'order', o.number, 'every', e), 'customer');
  END LOOP;
END $$;

-- What the confirmation screen shows
CREATE OR REPLACE FUNCTION commerce.sf_order_subscriptions(p_order uuid)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT json_agg(json_build_object('every', commerce.sub_every_label(ss.every), 'next', s.next_billing_date, 'portal', s.portal_token,
      'items', (SELECT json_agg(i.name ORDER BY i.name) FROM billing.subscription_lines sl JOIN billing.plans p ON p.id = sl.plan_id
                JOIN inventory.items i ON i.id = p.item_id WHERE sl.subscription_id = s.id)) ORDER BY s.next_billing_date)
  FROM commerce.shop_subscriptions ss JOIN billing.subscriptions s ON s.id = ss.subscription_id WHERE ss.order_id = p_order;
$$;

-- sf_after_checkout also opens the subscriptions
DO $$
DECLARE src text := pg_get_functiondef('commerce.sf_after_checkout(uuid,uuid,uuid,jsonb)'::regprocedure); n text;
BEGIN
  IF position('commerce.sub_after_checkout' in src) > 0 THEN RETURN; END IF;
  n := regexp_replace(src, 'END \$function\$', E'  PERFORM commerce.sub_after_checkout(p_tenant, p_order, p_totals);\nEND $function$');
  IF position('commerce.sub_after_checkout' in n) = 0 THEN RAISE EXCEPTION 'sf_after_checkout patch did not apply'; END IF;
  EXECUTE n;
END $$;

-- shop_checkout returns the subscriptions it opened
DO $$
DECLARE src text := pg_get_functiondef('commerce.shop_checkout(text,jsonb)'::regprocedure); n text;
BEGIN
  IF position('sf_order_subscriptions' in src) > 0 THEN RETURN; END IF;
  n := replace(src, $a$'preorders', commerce.sf_order_preorders(v_order),$a$,
    $b$'preorders', commerce.sf_order_preorders(v_order), 'subscriptions', commerce.sf_order_subscriptions(v_order),$b$);
  IF position('sf_order_subscriptions' in n) = 0 THEN RAISE EXCEPTION 'shop_checkout patch did not apply'; END IF;
  EXECUTE n;
END $$;

-- Each renewal invoice billing raises for a shop subscription becomes a shop order to pack and ship
CREATE OR REPLACE FUNCTION commerce.sub_renewal_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE ss commerce.shop_subscriptions; o commerce.orders; v_new uuid; v_num int;
BEGIN
  IF NEW.kind <> 'period' OR NEW.invoice_id IS NULL THEN RETURN NEW; END IF;
  SELECT * INTO ss FROM commerce.shop_subscriptions WHERE subscription_id = NEW.subscription_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  BEGIN
    SELECT * INTO o FROM commerce.orders WHERE id = ss.order_id;
    v_num := commerce.next_number(o.tenant_id);
    WITH l AS (
      SELECT round(sl.quantity * sl.unit_price, 2) net, coalesce(t.rate, 0) rate
      FROM billing.subscription_lines sl JOIN billing.plans p ON p.id = sl.plan_id
      LEFT JOIN accounting.tax_rates t ON t.id = p.tax_rate_id
      WHERE sl.subscription_id = NEW.subscription_id)
    INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone,
        address_line1, address_line2, city, postcode, country, note, currency, subtotal, discount, shipping, tax, total, invoice_id, shipping_method)
      SELECT o.tenant_id, v_num, 'online', 'new', o.payment_method, o.customer_id, o.customer_name, o.email, o.phone,
        o.address_line1, o.address_line2, o.city, o.postcode, o.country,
        left('SUBSCRIPTION: repeat delivery from order #' || o.number || ', ' || commerce.sub_every_label(ss.every) || '.', 500),
        o.currency, sum(net), 0, 0, sum(round(net * rate / 100, 2)), sum(net + round(net * rate / 100, 2)), NEW.invoice_id, o.shipping_method
      FROM l
      RETURNING id INTO v_new;
    INSERT INTO commerce.order_lines (tenant_id, order_id, position, item_id, name, sku, quantity, unit_price, discount, tax_rate_id, tax_rate, net, tax, total)
      SELECT o.tenant_id, v_new, row_number() OVER (ORDER BY i.name), i.id, i.name, i.sku, sl.quantity, sl.unit_price, 0, t.id, coalesce(t.rate, 0),
        round(sl.quantity * sl.unit_price, 2), round(round(sl.quantity * sl.unit_price, 2) * coalesce(t.rate, 0) / 100, 2),
        round(sl.quantity * sl.unit_price, 2) + round(round(sl.quantity * sl.unit_price, 2) * coalesce(t.rate, 0) / 100, 2)
      FROM billing.subscription_lines sl JOIN billing.plans p ON p.id = sl.plan_id JOIN inventory.items i ON i.id = p.item_id
      LEFT JOIN accounting.tax_rates t ON t.id = p.tax_rate_id
      WHERE sl.subscription_id = NEW.subscription_id;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'shop subscription renewal order failed for %: %', NEW.subscription_id, SQLERRM;
  END;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS shop_sub_renewal_order ON billing.subscription_invoices;
CREATE TRIGGER shop_sub_renewal_order AFTER INSERT ON billing.subscription_invoices
  FOR EACH ROW EXECUTE FUNCTION commerce.sub_renewal_order();

-- Admin: turn subscribe and save on for a product
CREATE OR REPLACE FUNCTION commerce.save_product_subscribe(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE p commerce.products; v_on boolean := coalesce((p_data->>'subscribe')::boolean, false);
  v_disc numeric := coalesce(commerce.to_num(p_data->'subscribe_discount', 'the discount'), 0); v_every text[];
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  SELECT array_agg(DISTINCT x) INTO v_every FROM jsonb_array_elements_text(coalesce(p_data->'subscribe_every', '[]'::jsonb)) x;
  IF v_on THEN
    IF EXISTS (SELECT 1 FROM commerce.bundles b WHERE b.item_id = p_item) THEN RAISE EXCEPTION 'Kits cannot be sold on subscription yet'; END IF;
    IF v_disc < 0 OR v_disc > 50 THEN RAISE EXCEPTION 'The subscribe discount must be from 0 to 50 percent'; END IF;
    IF v_every IS NULL OR cardinality(v_every) = 0 THEN RAISE EXCEPTION 'Choose at least one delivery repeat'; END IF;
    IF NOT v_every <@ ARRAY['week:1','week:2','week:4','month:1','month:2','month:3'] THEN RAISE EXCEPTION 'Choose repeats from the list'; END IF;
  END IF;
  UPDATE commerce.products SET subscribe = v_on, subscribe_discount = CASE WHEN v_on THEN round(v_disc, 2) ELSE 0 END,
      subscribe_every = CASE WHEN v_on THEN v_every ELSE subscribe_every END, updated_at = now()
    WHERE tenant_id = p_tenant AND item_id = p_item RETURNING * INTO p;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add this item to the shop first (Shop > Products)'; END IF;
  RETURN json_build_object('item_id', p.item_id, 'subscribe', p.subscribe);
END $$;

-- offers_overview also lists subscribe settings and live shop subscriptions
DO $$
DECLARE src text := pg_get_functiondef('commerce.offers_overview(uuid)'::regprocedure); n text;
BEGIN
  IF position('subscribe_every' in src) > 0 THEN RETURN; END IF;
  n := replace(src, $a$'preorder_note', p.preorder_note,$a$,
    $b$'preorder_note', p.preorder_note, 'subscribe', p.subscribe, 'subscribe_discount', p.subscribe_discount, 'subscribe_every', p.subscribe_every,
        'subscribers', (SELECT count(*) FROM commerce.shop_subscriptions ss JOIN billing.subscriptions bs ON bs.id = ss.subscription_id
                        JOIN billing.subscription_lines sl ON sl.subscription_id = bs.id JOIN billing.plans bp ON bp.id = sl.plan_id
                        WHERE ss.tenant_id = p_tenant AND bs.status IN ('active', 'trial', 'past_due') AND (bp.item_id = i.id OR commerce.variant_parent(bp.item_id) = i.id)),$b$);
  n := replace(n, $a$    'wishlists', (SELECT count(*)$a$,
    $b$    'subscriptions', coalesce((SELECT json_agg(json_build_object('id', bs.id, 'number', bs.number, 'order_number', o.number, 'customer', o.customer_name,
        'email', o.email, 'every', commerce.sub_every_label(ss.every), 'status', bs.status, 'next', bs.next_billing_date, 'mrr', bs.mrr) ORDER BY bs.status, bs.next_billing_date)
      FROM commerce.shop_subscriptions ss JOIN billing.subscriptions bs ON bs.id = ss.subscription_id JOIN commerce.orders o ON o.id = ss.order_id
      WHERE ss.tenant_id = p_tenant), '[]'::json),
    'wishlists', (SELECT count(*)$b$);
  IF position('subscribe_every' in n) = 0 OR position($c$'subscriptions', coalesce$c$ in n) = 0 THEN RAISE EXCEPTION 'offers_overview patch did not apply'; END IF;
  EXECUTE n;
END $$;

REVOKE ALL ON FUNCTION commerce.sub_price(uuid, uuid, numeric, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.sub_after_checkout(uuid, uuid, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.sf_order_subscriptions(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.sub_renewal_order() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.save_product_subscribe(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.save_product_subscribe(uuid, uuid, jsonb) TO authenticated;
