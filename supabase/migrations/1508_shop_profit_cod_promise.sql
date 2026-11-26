-- 1508: The shop that knows the whole business
--  * commerce.order_insight: true profit on one order (revenue before tax, minus the cost of the goods from the stock
--    movements posted against its invoice, minus refunds), and the shopper's cash-on-delivery history
--    (earlier pay-on-delivery online orders that were cancelled without payment).
--  * commerce.product_costs: average cost per item, for the margin column on Products.
--  * commerce.shop_promise: public, per product: in stock, pickup details and the delivery options with days,
--    so the product page can show the total to the door and an arrival window before checkout.

CREATE OR REPLACE FUNCTION commerce.order_insight(p_tenant uuid, p_order uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE o commerce.orders; v_cogs numeric := 0; v_est boolean := false; v_rev numeric; v_refunded numeric;
  v_refused int := 0; v_paid_cod int := 0;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;

  -- Cost of goods: the stock movements posted with this order's invoice (sales are negative changes)
  IF o.invoice_id IS NOT NULL THEN
    SELECT coalesce(sum(abs(m.cost)), 0) INTO v_cogs FROM inventory.movements m
    WHERE m.tenant_id = p_tenant AND m.invoice_id = o.invoice_id AND m.change < 0;
  END IF;
  -- No movement cost yet (an unpaid or unshipped order): estimate from today's average cost
  IF v_cogs = 0 THEN
    SELECT coalesce(sum((l.quantity - l.returned) * coalesce(i.avg_cost, 0)), 0) INTO v_cogs
    FROM commerce.order_lines l JOIN inventory.items i ON i.id = l.item_id
    WHERE l.order_id = o.id AND l.tenant_id = p_tenant;
    v_est := true;
  END IF;

  v_refunded := coalesce(o.refunded, 0);
  v_rev := coalesce(o.subtotal, 0) - coalesce(o.discount, 0) + coalesce(o.shipping, 0) - coalesce(o.points_value, 0);

  IF o.channel = 'online' AND (nullif(o.email, '') IS NOT NULL OR nullif(o.phone, '') IS NOT NULL) THEN
    SELECT count(*) FILTER (WHERE x.status = 'cancelled' AND x.paid_at IS NULL),
           count(*) FILTER (WHERE x.paid_at IS NOT NULL)
      INTO v_refused, v_paid_cod
    FROM commerce.orders x
    WHERE x.tenant_id = p_tenant AND x.id <> o.id AND x.channel = 'online' AND x.payment_method = 'pay_on_delivery'
      AND ((nullif(o.email, '') IS NOT NULL AND lower(x.email) = lower(o.email))
        OR (nullif(o.phone, '') IS NOT NULL AND regexp_replace(x.phone, '\D', '', 'g') = regexp_replace(o.phone, '\D', '', 'g')));
  END IF;

  RETURN jsonb_build_object(
    'revenue', round(v_rev, 2),
    'cost_of_goods', round(v_cogs, 2),
    'cost_estimated', v_est,
    'refunded', round(v_refunded, 2),
    'profit', round(v_rev - v_cogs - v_refunded, 2),
    'margin_pct', CASE WHEN v_rev > 0 THEN round((v_rev - v_cogs - v_refunded) / v_rev * 100, 1) END,
    'cod_unpaid_cancelled', v_refused,
    'cod_paid', v_paid_cod);
END $$;

CREATE OR REPLACE FUNCTION commerce.product_costs(p_tenant uuid)
  RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN commerce.require_reader_ok(p_tenant)
    THEN coalesce(jsonb_object_agg(i.id::text, round(coalesce(i.avg_cost, 0), 2)), '{}'::jsonb) END
  FROM inventory.items i WHERE i.tenant_id = p_tenant;
$$;

-- A boolean wrapper so a SQL function can use the reader check
CREATE OR REPLACE FUNCTION commerce.require_reader_ok(p_tenant uuid)
  RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN true;
END $$;

-- Public: what the product page needs to promise delivery. Open shops only, on-sale products only.
CREATE OR REPLACE FUNCTION commerce.shop_promise(p_slug text, p_item uuid)
  RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; v_stock numeric; v_online boolean;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RETURN NULL; END IF;
  SELECT coalesce(p.online, false) INTO v_online FROM commerce.products p WHERE p.tenant_id = s.tenant_id AND p.item_id = p_item;
  IF NOT coalesce(v_online, false) THEN RETURN NULL; END IF;
  SELECT CASE WHEN EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = i.id AND v.active)
           THEN (SELECT coalesce(sum(vi.quantity), 0) FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id WHERE v.product_item_id = i.id AND v.active)
           ELSE i.quantity END
    INTO v_stock FROM inventory.items i WHERE i.id = p_item AND i.tenant_id = s.tenant_id;
  RETURN json_build_object(
    'in_stock', greatest(coalesce(v_stock, 0), 0),
    'pickup', coalesce(s.pickup_enabled, false), 'pickup_note', s.pickup_note,
    'delivery', coalesce(s.delivery_enabled, true),
    'flat_fee', s.shipping_fee, 'free_over', s.free_shipping_over,
    'zones', commerce.shipping_zones_on(s.tenant_id),
    'options', coalesce((
      SELECT json_agg(json_build_object('zone', z.name, 'countries', z.countries, 'name', r.name, 'price', r.price,
        'free_over', r.free_over, 'days_min', r.days_min, 'days_max', r.days_max) ORDER BY z.sort, r.sort, r.price)
      FROM commerce.shipping_rates r JOIN commerce.shipping_zones z ON z.id = r.zone_id
      WHERE r.tenant_id = s.tenant_id AND r.active AND z.active), '[]'::json));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.order_insight(uuid,uuid)', 'commerce.product_costs(uuid)', 'commerce.require_reader_ok(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_promise(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_promise(text, uuid) TO anon, authenticated;
