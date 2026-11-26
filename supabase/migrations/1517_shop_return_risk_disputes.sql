-- 1517: Return risk and chargeback evidence, rules only.
--  * commerce.customer_return_risk(p_tenant, p_order): for the order's shopper (matched by email, phone or customer
--    record, like commerce.order_insight in 1508), their orders, refunds (commerce.refunds by order) and the refunded
--    share of what they paid. Level, on the shopper's orders placed in the last 180 days:
--      high   = 3 or more refunds AND refunded share 50% or more
--      medium = 2 or more refunds OR refunded share 30% or more
--      low    = anything else
--    It only informs. Nothing here blocks or slows a refund.
--  * commerce.customer_return_risks(p_tenant, p_orders uuid[]): the same for up to 200 orders at once, keyed by
--    order id, so the Returns desk can label every row with one call.
--  * commerce.dispute_evidence(p_tenant, p_order): everything a card dispute (chargeback) reply needs on one page:
--    order and invoice numbers, dates, customer, delivery address or pickup, items and totals, payment method and
--    card payment references (commerce.card_payments), shipped date and tracking, courier bookings
--    (commerce.shipments) and pickup events (commerce.cc_orders, cc_events), the shopper's earlier orders, refunds,
--    return requests, emails sent and the order note.
-- Columns checked against the live schema on 2026-11-24.

-- Internal: the risk numbers without the reader check (called only by the guarded functions below)
CREATE OR REPLACE FUNCTION commerce.return_risk_core(p_tenant uuid, p_order uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE o commerce.orders; v_email text; v_phone text;
  v_orders int := 0; v_orders_180 int := 0;
  v_spend numeric := 0; v_spend_180 numeric := 0;
  v_refunds int := 0; v_refunds_180 int := 0;
  v_refunded numeric := 0; v_refunded_180 numeric := 0;
  v_share numeric; v_share_180 numeric; v_level text; v_matched text[] := '{}';
  v_since timestamptz := now() - interval '180 days';
BEGIN
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RETURN NULL; END IF;
  v_email := lower(nullif(btrim(o.email), ''));
  v_phone := nullif(regexp_replace(coalesce(o.phone, ''), '\D', '', 'g'), '');
  IF length(v_phone) < 6 THEN v_phone := NULL; END IF;
  IF v_email IS NOT NULL THEN v_matched := array_append(v_matched, 'email'); END IF;
  IF v_phone IS NOT NULL THEN v_matched := array_append(v_matched, 'phone'); END IF;
  IF o.customer_id IS NOT NULL THEN v_matched := array_append(v_matched, 'customer record'); END IF;

  WITH mine AS (
    SELECT x.id, x.created_at, x.paid_amount
    FROM commerce.orders x
    WHERE x.tenant_id = p_tenant AND x.status <> 'cancelled'
      AND (x.id = o.id
        OR (v_email IS NOT NULL AND lower(x.email) = v_email)
        OR (v_phone IS NOT NULL AND regexp_replace(coalesce(x.phone, ''), '\D', '', 'g') = v_phone)
        OR (o.customer_id IS NOT NULL AND x.customer_id = o.customer_id))
  ), refs AS (
    SELECT r.amount, m.created_at AS ordered_at
    FROM commerce.refunds r JOIN mine m ON m.id = r.order_id
    WHERE r.tenant_id = p_tenant
  )
  SELECT (SELECT count(*) FROM mine),
         (SELECT count(*) FROM mine WHERE created_at >= v_since),
         (SELECT coalesce(sum(paid_amount), 0) FROM mine),
         (SELECT coalesce(sum(paid_amount), 0) FROM mine WHERE created_at >= v_since),
         (SELECT count(*) FROM refs),
         (SELECT count(*) FROM refs WHERE ordered_at >= v_since),
         (SELECT coalesce(sum(amount), 0) FROM refs),
         (SELECT coalesce(sum(amount), 0) FROM refs WHERE ordered_at >= v_since)
    INTO v_orders, v_orders_180, v_spend, v_spend_180, v_refunds, v_refunds_180, v_refunded, v_refunded_180;

  v_share := CASE WHEN v_spend > 0 THEN round(least(v_refunded / v_spend, 1) * 100, 1) END;
  v_share_180 := CASE WHEN v_spend_180 > 0 THEN round(least(v_refunded_180 / v_spend_180, 1) * 100, 1) END;
  v_level := CASE
    WHEN v_refunds_180 >= 3 AND coalesce(v_share_180, 0) >= 50 THEN 'high'
    WHEN v_refunds_180 >= 2 OR coalesce(v_share_180, 0) >= 30 THEN 'medium'
    ELSE 'low' END;

  RETURN jsonb_build_object(
    'level', v_level,
    'matched_by', to_jsonb(v_matched),
    'orders', v_orders, 'orders_180', v_orders_180,
    'refunds', v_refunds, 'refunds_180', v_refunds_180,
    'spend', round(v_spend, 2), 'spend_180', round(v_spend_180, 2),
    'refunded', round(v_refunded, 2), 'refunded_180', round(v_refunded_180, 2),
    'refunded_share_pct', v_share, 'refunded_share_180_pct', v_share_180,
    'currency', o.currency,
    'rule', CASE v_level
      WHEN 'high' THEN 'High: 3 or more refunds and at least half of what they paid refunded, on orders from the last 180 days.'
      WHEN 'medium' THEN 'Medium: 2 or more refunds, or at least 30% of what they paid refunded, on orders from the last 180 days.'
      ELSE 'Low: fewer than 2 refunds and under 30% refunded on orders from the last 180 days.' END);
END $$;

CREATE OR REPLACE FUNCTION commerce.customer_return_risk(p_tenant uuid, p_order uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  v := commerce.return_risk_core(p_tenant, p_order);
  IF v IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.customer_return_risks(p_tenant uuid, p_orders uuid[])
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_out jsonb := '{}'::jsonb; v_id uuid; v jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF coalesce(cardinality(p_orders), 0) > 200 THEN RAISE EXCEPTION 'Ask for 200 orders or fewer at a time'; END IF;
  FOR v_id IN SELECT DISTINCT u FROM unnest(coalesce(p_orders, '{}'::uuid[])) u LOOP
    v := commerce.return_risk_core(p_tenant, v_id);
    IF v IS NOT NULL THEN v_out := v_out || jsonb_build_object(v_id::text, v); END IF;
  END LOOP;
  RETURN v_out;
END $$;

CREATE OR REPLACE FUNCTION commerce.dispute_evidence(p_tenant uuid, p_order uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE o commerce.orders; v_email text; v_phone text; v_pickup boolean; v_prev jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  v_email := lower(nullif(btrim(o.email), ''));
  v_phone := nullif(regexp_replace(coalesce(o.phone, ''), '\D', '', 'g'), '');
  IF length(v_phone) < 6 THEN v_phone := NULL; END IF;
  v_pickup := coalesce(o.note, '') ~* '^PICKUP'
    OR EXISTS (SELECT 1 FROM commerce.cc_orders c WHERE c.order_id = o.id AND c.tenant_id = p_tenant);

  -- The shopper's other orders placed before this one
  SELECT jsonb_build_object(
      'count', count(*),
      'paid', count(*) FILTER (WHERE x.paid_at IS NOT NULL),
      'delivered_or_collected', count(*) FILTER (WHERE x.status = 'shipped'),
      'refunded', count(*) FILTER (WHERE x.refunded > 0),
      'cancelled', count(*) FILTER (WHERE x.status = 'cancelled'),
      'first_at', min(x.created_at))
    INTO v_prev
  FROM commerce.orders x
  WHERE x.tenant_id = p_tenant AND x.id <> o.id AND x.created_at < o.created_at
    AND ((v_email IS NOT NULL AND lower(x.email) = v_email)
      OR (v_phone IS NOT NULL AND regexp_replace(coalesce(x.phone, ''), '\D', '', 'g') = v_phone)
      OR (o.customer_id IS NOT NULL AND x.customer_id = o.customer_id));

  RETURN jsonb_build_object(
    'generated_at', now(),
    'shop', (SELECT jsonb_build_object('name', coalesce(nullif(st.shop_name, ''), t.name), 'company', t.name,
               'email', st.contact_email, 'slug', st.slug)
             FROM public.tenants t LEFT JOIN commerce.settings st ON st.tenant_id = t.id WHERE t.id = p_tenant),
    'order', jsonb_build_object(
      'id', o.id, 'number', o.number, 'channel', o.channel, 'status', o.status,
      'payment_method', o.payment_method, 'shipping_method', o.shipping_method, 'currency', o.currency,
      'subtotal', o.subtotal, 'discount', o.discount, 'discount_code', o.discount_code, 'shipping', o.shipping,
      'tax', o.tax, 'total', o.total, 'points_value', o.points_value, 'paid_amount', o.paid_amount,
      'refunded', o.refunded, 'created_at', o.created_at, 'paid_at', o.paid_at, 'packed_at', o.packed_at,
      'shipped_at', o.shipped_at, 'cancelled_at', o.cancelled_at, 'cancel_reason', o.cancel_reason,
      'tracking', o.tracking, 'note', o.note),
    'customer', jsonb_build_object('name', o.customer_name, 'email', o.email, 'phone', o.phone,
      'customer_id', o.customer_id),
    'fulfilment', CASE WHEN v_pickup THEN 'pickup' WHEN o.channel = 'pos' THEN 'in_store' ELSE 'delivery' END,
    'address', jsonb_build_object('line1', o.address_line1, 'line2', o.address_line2, 'city', o.city,
      'postcode', o.postcode, 'country', o.country),
    'pickup', (SELECT jsonb_build_object('store', c.store_name, 'status', c.status, 'slot_start', c.slot_start,
                 'slot_end', c.slot_end, 'ready_at', c.ready_at, 'message_sent_at', c.message_sent_at,
                 'collected_at', c.collected_at, 'collected_name', c.collected_name, 'closed_reason', c.closed_reason,
                 'events', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', e.kind, 'detail', e.detail, 'at', e.created_at) ORDER BY e.created_at)
                                     FROM commerce.cc_events e WHERE e.cc_id = c.id AND e.tenant_id = p_tenant), '[]'::jsonb))
               FROM commerce.cc_orders c WHERE c.order_id = o.id AND c.tenant_id = p_tenant
               ORDER BY c.created_at DESC LIMIT 1),
    'invoice', (SELECT jsonb_build_object('number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date),
                  'status', i.status, 'amount', i.amount, 'paid_at', i.paid_at)
                FROM accounting.invoices i WHERE i.id = o.invoice_id AND i.tenant_id = p_tenant),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('name', l.name, 'sku', l.sku, 'quantity', l.quantity,
                 'unit_price', l.unit_price, 'discount', l.discount, 'net', l.net, 'tax', l.tax, 'total', l.total,
                 'returned', l.returned) ORDER BY l.position)
               FROM commerce.order_lines l WHERE l.order_id = o.id AND l.tenant_id = p_tenant), '[]'::jsonb),
    'payments', coalesce((SELECT jsonb_agg(jsonb_build_object('method', p.method, 'amount', p.amount,
                 'reference', p.reference, 'at', p.created_at) ORDER BY p.created_at)
               FROM commerce.order_payments p WHERE p.order_id = o.id AND p.tenant_id = p_tenant), '[]'::jsonb),
    'card_payments', coalesce((SELECT jsonb_agg(jsonb_build_object('provider', cp.provider, 'mode', cp.mode,
                 'amount', cp.amount, 'currency', cp.currency, 'reference', cp.reference, 'provider_ref', cp.provider_ref,
                 'status', cp.status, 'detail', cp.detail, 'at', cp.created_at, 'updated_at', cp.updated_at) ORDER BY cp.created_at)
               FROM commerce.card_payments cp WHERE cp.order_id = o.id AND cp.tenant_id = p_tenant), '[]'::jsonb),
    'shipments', coalesce((SELECT jsonb_agg(jsonb_build_object('courier', cr.name, 'awb', sh.awb, 'status', sh.status,
                 'pieces', sh.pieces, 'weight_kg', sh.weight_kg, 'cod_amount', sh.cod_amount,
                 'booked_at', sh.created_at, 'delivered_at', sh.delivered_at) ORDER BY sh.created_at)
               FROM commerce.shipments sh LEFT JOIN commerce.couriers cr ON cr.id = sh.courier_id
               WHERE sh.order_id = o.id AND sh.tenant_id = p_tenant), '[]'::jsonb),
    'refunds', coalesce((SELECT jsonb_agg(jsonb_build_object('amount', r.amount, 'method', r.method, 'reason', r.reason,
                 'restocked', r.restocked, 'at', r.created_at) ORDER BY r.created_at)
               FROM commerce.refunds r WHERE r.order_id = o.id AND r.tenant_id = p_tenant), '[]'::jsonb),
    'return_requests', coalesce((SELECT jsonb_agg(jsonb_build_object('code', q.code, 'reason', q.reason, 'how', q.how,
                 'status', q.status, 'note', q.note, 'at', q.created_at) ORDER BY q.created_at)
               FROM commerce.return_requests q WHERE q.order_id = o.id AND q.tenant_id = p_tenant), '[]'::jsonb),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', m.kind, 'to', m.address, 'status', m.status,
                 'at', m.created_at) ORDER BY m.created_at)
               FROM commerce.order_emails m WHERE m.order_id = o.id AND m.tenant_id = p_tenant), '[]'::jsonb),
    'previous_orders', v_prev,
    'risk', commerce.return_risk_core(p_tenant, o.id));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.customer_return_risk(uuid,uuid)', 'commerce.customer_return_risks(uuid,uuid[])',
                           'commerce.dispute_evidence(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
-- The core skips the reader check, so only the guarded functions above may call it
REVOKE ALL ON FUNCTION commerce.return_risk_core(uuid, uuid) FROM PUBLIC, anon, authenticated;
