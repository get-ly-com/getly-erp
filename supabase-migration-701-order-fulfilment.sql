-- 701: Order fulfilment. Pick (delivery note in "picking"), deliver (stock out + cost of sales),
-- invoice each delivery note, and backorders: what is still owed on each order line.

CREATE OR REPLACE FUNCTION revenue.fulfil_lines(p_order revenue.orders)
RETURNS TABLE (line_no INT, item_id UUID, description TEXT, ordered NUMERIC, delivered NUMERIC, picking NUMERIC,
  unit_price NUMERIC, tax_rate_id UUID)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT x.n::int, nullif(x.l->>'item_id', '')::uuid, x.l->>'description', (x.l->>'quantity')::numeric,
    coalesce((SELECT sum(dl.quantity) FROM revenue.delivery_lines dl JOIN revenue.deliveries d ON d.id = dl.delivery_id
      WHERE d.order_id = p_order.id AND d.status = 'delivered' AND dl.line_no = x.n), 0),
    coalesce((SELECT sum(dl.quantity) FROM revenue.delivery_lines dl JOIN revenue.deliveries d ON d.id = dl.delivery_id
      WHERE d.order_id = p_order.id AND d.status = 'picking' AND dl.line_no = x.n), 0),
    CASE WHEN coalesce((x.l->>'discount')::numeric, 0) = 0 THEN (x.l->>'unit_price')::numeric
      ELSE round((x.l->>'net')::numeric / nullif((x.l->>'quantity')::numeric, 0), 10) END,
    nullif(x.l->>'tax_rate_id', '')::uuid
  FROM jsonb_array_elements(coalesce(p_order.line_items, '[]'::jsonb)) WITH ORDINALITY x(l, n);
$$;
REVOKE ALL ON FUNCTION revenue.fulfil_lines(revenue.orders) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION revenue.dn_ref(p_number INT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'DN-' || lpad(p_number::text, 4, '0') $$;

CREATE OR REPLACE FUNCTION revenue.fulfilment_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active), '[]'::json),
    'orders', coalesce((SELECT json_agg(o.j ORDER BY o.number DESC) FROM (
      SELECT ord.number, json_build_object(
        'id', ord.id, 'number', ord.number, 'status', ord.status, 'order_date', ord.order_date, 'currency', ord.currency,
        'total', ord.total, 'customer', coalesce(c.name, 'Customer'),
        'whole_invoice', ord.invoice_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.deliveries d WHERE d.order_id = ord.id AND d.status <> 'cancelled'),
        'lines', (SELECT coalesce(json_agg(json_build_object('line_no', f.line_no, 'item_id', f.item_id, 'sku', i.sku,
            'description', f.description, 'ordered', f.ordered, 'delivered', f.delivered, 'picking', f.picking,
            'owed', greatest(f.ordered - f.delivered, 0), 'in_stock', i.quantity, 'unit_price', f.unit_price) ORDER BY f.line_no), '[]'::json)
          FROM revenue.fulfil_lines(ord) f LEFT JOIN inventory.items i ON i.id = f.item_id),
        'deliveries', (SELECT coalesce(json_agg(json_build_object('id', d.id, 'number', revenue.dn_ref(d.number), 'status', d.status,
            'delivered_on', d.delivered_on, 'carrier', d.carrier, 'tracking_number', d.tracking_number, 'received_by', d.received_by,
            'notes', d.notes, 'location', loc.name, 'stock_cost', d.stock_cost, 'created_at', d.created_at,
            'invoice_id', d.invoice_id, 'invoice_number', inv.invoice_number, 'invoice_status', inv.status,
            'lines', (SELECT coalesce(json_agg(json_build_object('line_no', dl.line_no, 'description', dl.description, 'quantity', dl.quantity,
                'item_id', dl.item_id, 'bin', b.code) ORDER BY dl.line_no), '[]'::json)
              FROM revenue.delivery_lines dl
              LEFT JOIN procure.item_bins ib ON ib.item_id = dl.item_id AND ib.location_id = d.location_id
              LEFT JOIN procure.bins b ON b.id = ib.bin_id
              WHERE dl.delivery_id = d.id)) ORDER BY d.number), '[]'::json)
          FROM revenue.deliveries d LEFT JOIN inventory.locations loc ON loc.id = d.location_id
          LEFT JOIN accounting.invoices inv ON inv.id = d.invoice_id
          WHERE d.order_id = ord.id)) AS j
      FROM revenue.orders ord LEFT JOIN accounting.customers c ON c.id = ord.customer_id
      WHERE ord.tenant_id = p_tenant AND ord.status <> 'cancelled') o), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION revenue.create_delivery(p_tenant UUID, p_order UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ord revenue.orders;
  place inventory.locations;
  want RECORD;
  here INT;
  next_number INT;
  dn UUID;
  added INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ord FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF ord.status = 'cancelled' THEN RAISE EXCEPTION 'This order was cancelled'; END IF;
  IF ord.invoice_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM revenue.deliveries WHERE order_id = ord.id AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'This order was invoiced in full, so its stock already left with the invoice';
  END IF;
  IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose what to pick'; END IF;
  IF length(p_data->>'notes') > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;

  IF coalesce(p_data->>'location_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'location_id') THEN RAISE EXCEPTION 'Location not found'; END IF;
    SELECT * INTO place FROM inventory.locations WHERE id = (p_data->>'location_id')::uuid AND tenant_id = p_tenant AND active;
  ELSE
    SELECT * INTO place FROM inventory.locations WHERE id = inventory.main_location(p_tenant) AND tenant_id = p_tenant;
  END IF;
  IF place.id IS NULL THEN RAISE EXCEPTION 'Location not found'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7001));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM revenue.deliveries WHERE tenant_id = p_tenant;
  INSERT INTO revenue.deliveries (tenant_id, number, order_id, location_id, notes, created_by)
    VALUES (p_tenant, next_number, ord.id, place.id, nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO dn;

  FOR want IN
    SELECT f.*, (l->>'quantity')::numeric AS qty
    FROM jsonb_array_elements(p_data->'lines') l
    JOIN revenue.fulfil_lines(ord) f ON f.line_no = (l->>'line_no')::int
    WHERE coalesce((l->>'quantity')::numeric, 0) <> 0
  LOOP
    IF want.qty < 0 THEN RAISE EXCEPTION 'Quantities can''t be negative'; END IF;
    IF want.qty > want.ordered - want.delivered - want.picking THEN
      RAISE EXCEPTION 'Only % of % is still owed', greatest(want.ordered - want.delivered - want.picking, 0), want.description;
    END IF;
    IF want.item_id IS NOT NULL THEN
      IF want.qty <> trunc(want.qty) THEN RAISE EXCEPTION 'Stock items need whole quantities'; END IF;
      SELECT quantity INTO here FROM inventory.stock_levels WHERE item_id = want.item_id AND location_id = place.id;
      IF coalesce(here, 0) < want.qty THEN
        RAISE EXCEPTION 'Only % of % at %. Deliver less now and the rest stays on backorder.', coalesce(here, 0), want.description, place.name;
      END IF;
    END IF;
    INSERT INTO revenue.delivery_lines (tenant_id, delivery_id, line_no, item_id, description, quantity, unit_price, tax_rate_id)
      VALUES (p_tenant, dn, want.line_no, want.item_id, want.description, want.qty, coalesce(want.unit_price, 0), want.tax_rate_id);
    added := added + 1;
  END LOOP;
  IF added = 0 THEN RAISE EXCEPTION 'Enter a quantity on at least one line'; END IF;
  RETURN json_build_object('id', dn, 'number', revenue.dn_ref(next_number));
END;
$$;

CREATE OR REPLACE FUNCTION revenue.confirm_delivery(p_tenant UUID, p_delivery UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d revenue.deliveries;
  ord revenue.orders;
  ln RECORD;
  moved inventory.movements;
  total NUMERIC := 0;
  v_date DATE := coalesce(nullif(p_data->>'delivered_on', '')::date, current_date);
  label TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM revenue.deliveries WHERE id = p_delivery AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'picking' THEN RAISE EXCEPTION 'This delivery note was already %', d.status; END IF;
  IF v_date > current_date + 1 OR v_date < d.created_at::date - 1 THEN RAISE EXCEPTION 'Choose the day it was delivered'; END IF;
  IF length(p_data->>'carrier') > 80 OR length(p_data->>'tracking_number') > 100 OR length(p_data->>'received_by') > 120 THEN
    RAISE EXCEPTION 'Keep the carrier, tracking number and signature short';
  END IF;
  SELECT * INTO ord FROM revenue.orders WHERE id = d.order_id FOR UPDATE;
  IF ord.status = 'cancelled' THEN RAISE EXCEPTION 'This order was cancelled'; END IF;
  label := 'Delivery ' || revenue.dn_ref(d.number) || ' for SO-' || lpad(ord.number::text, 4, '0');

  FOR ln IN SELECT * FROM revenue.delivery_lines WHERE delivery_id = d.id AND item_id IS NOT NULL ORDER BY line_no LOOP
    moved := inventory.move_stock_at(p_tenant, ln.item_id, d.location_id, -ln.quantity::int, NULL, label, NULL, NULL, NULL);
    UPDATE revenue.delivery_lines SET cost = -moved.cost WHERE id = ln.id;
    total := total - moved.cost;
  END LOOP;

  UPDATE revenue.deliveries SET status = 'delivered', delivered_on = v_date, delivered_at = now(), stock_cost = total,
      carrier = nullif(btrim(coalesce(p_data->>'carrier', '')), ''),
      tracking_number = nullif(btrim(coalesce(p_data->>'tracking_number', '')), ''),
      received_by = nullif(btrim(coalesce(p_data->>'received_by', '')), '')
    WHERE id = d.id;
  PERFORM accounting.sync_entry(p_tenant, 'stock_adjustment', d.id, v_date, 'Cost of sales, ' || label,
    accounting.transfer_lines(p_tenant, '5000', '1400', total));
  RETURN json_build_object('status', 'delivered', 'stock_cost', total);
END;
$$;

CREATE OR REPLACE FUNCTION revenue.cancel_delivery(p_tenant UUID, p_delivery UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE revenue.deliveries SET status = 'cancelled' WHERE id = p_delivery AND tenant_id = p_tenant AND status = 'picking';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a delivery note still being picked can be cancelled'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION revenue.invoice_delivery(p_tenant UUID, p_delivery UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d revenue.deliveries;
  ord revenue.orders;
  lines JSONB;
  inv UUID;
  ref TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM revenue.deliveries WHERE id = p_delivery AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'delivered' THEN RAISE EXCEPTION 'Deliver it before you invoice it'; END IF;
  IF d.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = d.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'This delivery note already has an invoice';
  END IF;
  SELECT * INTO ord FROM revenue.orders WHERE id = d.order_id FOR UPDATE;
  ref := revenue.dn_ref(d.number);
  -- Stock already left on the delivery note, so the invoice lines carry no item and move no stock again
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', dl.description || ' (' || ref || ')',
      'quantity', dl.quantity,
      'unit_price', dl.unit_price,
      'tax_rate_id', dl.tax_rate_id)) ORDER BY dl.line_no)
    INTO lines FROM revenue.delivery_lines dl WHERE dl.delivery_id = d.id;
  inv := accounting.issue_invoice_from_lines(p_tenant, ord.customer_id, current_date, current_date + coalesce(ord.due_days, 30), ord.currency,
    NULL, NULL, lines, 'Delivery ' || ref || ' for order SO-' || lpad(ord.number::text, 4, '0'), false);
  UPDATE revenue.deliveries SET invoice_id = inv WHERE id = d.id;

  IF NOT EXISTS (SELECT 1 FROM revenue.fulfil_lines(ord) f WHERE f.ordered > f.delivered)
     AND NOT EXISTS (SELECT 1 FROM revenue.deliveries x WHERE x.order_id = ord.id AND x.status = 'picking')
     AND NOT EXISTS (SELECT 1 FROM revenue.deliveries x WHERE x.order_id = ord.id AND x.status = 'delivered'
       AND (x.invoice_id IS NULL OR EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = x.invoice_id AND i.status = 'void'))) THEN
    UPDATE revenue.orders SET status = 'invoiced', invoice_id = inv WHERE id = ord.id;
  END IF;
  RETURN inv;
END;
$$;

-- Whole-order invoicing would take the stock a second time once deliveries exist
CREATE OR REPLACE FUNCTION revenue.invoice_order(p_tenant uuid, p_order uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  ord revenue.orders;
  q crm.quotes;
  lines JSONB;
  inv UUID;
  label TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO ord FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF ord.status = 'cancelled' THEN RAISE EXCEPTION 'This order was cancelled'; END IF;
  IF EXISTS (SELECT 1 FROM revenue.deliveries WHERE order_id = ord.id AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'This order is being delivered in parts. Invoice each delivery note from Fulfilment.';
  END IF;
  IF ord.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = ord.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'This order already has an invoice';
  END IF;
  label := 'SO-' || lpad(ord.number::text, 4, '0');
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', l->>'description',
      'quantity', (l->>'quantity')::numeric,
      'unit_price', CASE WHEN coalesce((l->>'discount')::numeric, 0) = 0 THEN (l->>'unit_price')::numeric
        ELSE round((l->>'net')::numeric / (l->>'quantity')::numeric, 10) END,
      'tax_rate_id', nullif(l->>'tax_rate_id', ''),
      'item_id', nullif(l->>'item_id', ''))))
    INTO lines FROM jsonb_array_elements(ord.line_items) l;
  inv := accounting.issue_invoice_from_lines(p_tenant, ord.customer_id, current_date, current_date + ord.due_days, ord.currency, NULL, NULL,
    lines, 'From order ' || label, false);
  UPDATE revenue.orders SET invoice_id = inv, status = 'invoiced' WHERE id = ord.id;
  IF ord.quote_id IS NOT NULL THEN
    UPDATE crm.quotes SET invoice_id = inv, updated_at = now() WHERE id = ord.quote_id;
    SELECT * INTO q FROM crm.quotes WHERE id = ord.quote_id;
    INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, contact_id, company_id)
    VALUES (p_tenant, 'note', 'Invoice drafted from order ' || label, q.deal_id, q.contact_id, q.company_id);
  END IF;
  RETURN inv;
END;
$function$;

REVOKE ALL ON FUNCTION revenue.fulfilment_list(UUID), revenue.create_delivery(UUID, UUID, JSONB),
  revenue.confirm_delivery(UUID, UUID, JSONB), revenue.cancel_delivery(UUID, UUID), revenue.invoice_delivery(UUID, UUID),
  revenue.invoice_order(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION revenue.fulfilment_list(UUID), revenue.create_delivery(UUID, UUID, JSONB),
  revenue.confirm_delivery(UUID, UUID, JSONB), revenue.cancel_delivery(UUID, UUID), revenue.invoice_delivery(UUID, UUID),
  revenue.invoice_order(UUID, UUID) TO authenticated;
