-- 702: Customer returns (RMA). A return is raised against a delivered, invoiced delivery note,
-- received back into stock (resellable lines restock at their original cost; damaged lines do not),
-- then credited with a credit note on the delivery's invoice (accounting.create_credit_note).

CREATE OR REPLACE FUNCTION revenue.rma_ref(p_number INT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'RMA-' || lpad(p_number::text, 4, '0') $$;

CREATE OR REPLACE FUNCTION revenue.returns_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active), '[]'::json),
    'returnable', coalesce((SELECT json_agg(x ORDER BY x.number DESC, x.line_no) FROM (
      SELECT d.number, dl.line_no, dl.id AS delivery_line_id, d.id AS delivery_id, revenue.dn_ref(d.number) AS delivery,
        'SO-' || lpad(o.number::text, 4, '0') AS "order", coalesce(c.name, 'Customer') AS customer, o.currency,
        inv.invoice_number, inv.status AS invoice_status, dl.description, dl.unit_price, d.delivered_on,
        dl.quantity - coalesce((SELECT sum(rl.quantity) FROM revenue.return_lines rl JOIN revenue.returns r ON r.id = rl.return_id
          WHERE rl.delivery_line_id = dl.id AND r.status <> 'cancelled'), 0) AS can_return
      FROM revenue.delivery_lines dl
      JOIN revenue.deliveries d ON d.id = dl.delivery_id
      JOIN revenue.orders o ON o.id = d.order_id
      JOIN accounting.invoices inv ON inv.id = d.invoice_id AND inv.status <> 'void'
      LEFT JOIN accounting.customers c ON c.id = o.customer_id
      WHERE d.tenant_id = p_tenant AND d.status = 'delivered') x WHERE x.can_return > 0), '[]'::json),
    'returns', coalesce((SELECT json_agg(json_build_object(
        'id', r.id, 'number', revenue.rma_ref(r.number), 'status', r.status, 'reason', r.reason, 'notes', r.notes,
        'requested_on', r.requested_on, 'received_on', r.received_on, 'location', loc.name,
        'restock_value', r.restock_value, 'credit_amount', r.credit_amount, 'credit_note_id', r.credit_note_id,
        'delivery', revenue.dn_ref(d.number), 'order', 'SO-' || lpad(o.number::text, 4, '0'), 'currency', o.currency,
        'customer', coalesce(c.name, 'Customer'), 'invoice_id', r.invoice_id, 'invoice_number', inv.invoice_number,
        'lines', (SELECT coalesce(json_agg(json_build_object('description', rl.description, 'quantity', rl.quantity,
            'unit_price', rl.unit_price, 'condition', rl.condition, 'cost', rl.cost) ORDER BY rl.description), '[]'::json)
          FROM revenue.return_lines rl WHERE rl.return_id = r.id)) ORDER BY r.number DESC)
      FROM revenue.returns r
      JOIN revenue.deliveries d ON d.id = r.delivery_id
      JOIN revenue.orders o ON o.id = r.order_id
      LEFT JOIN accounting.customers c ON c.id = r.customer_id
      LEFT JOIN accounting.invoices inv ON inv.id = r.invoice_id
      LEFT JOIN inventory.locations loc ON loc.id = r.location_id
      WHERE r.tenant_id = p_tenant), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION revenue.create_return(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d revenue.deliveries;
  ord revenue.orders;
  want RECORD;
  next_number INT;
  rid UUID;
  added INT := 0;
  v_reason TEXT := btrim(coalesce(p_data->>'reason', ''));
  v_date DATE := coalesce(nullif(p_data->>'requested_on', '')::date, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT procure.is_uuid(p_data->>'delivery_id') THEN RAISE EXCEPTION 'Choose the delivery being returned'; END IF;
  SELECT * INTO d FROM revenue.deliveries WHERE id = (p_data->>'delivery_id')::uuid AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'delivered' THEN RAISE EXCEPTION 'Only delivered goods can come back'; END IF;
  IF d.invoice_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.invoices WHERE id = d.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'Invoice the delivery note first, so the return can be credited';
  END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Enter why the customer is returning it'; END IF;
  IF length(v_reason) > 300 OR length(p_data->>'notes') > 500 THEN RAISE EXCEPTION 'Keep the reason and notes short'; END IF;
  IF v_date > current_date + 1 THEN RAISE EXCEPTION 'Choose the day the customer asked'; END IF;
  IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose what is coming back'; END IF;
  SELECT * INTO ord FROM revenue.orders WHERE id = d.order_id;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7002));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM revenue.returns WHERE tenant_id = p_tenant;
  INSERT INTO revenue.returns (tenant_id, number, delivery_id, order_id, customer_id, invoice_id, reason, notes, requested_on, created_by)
    VALUES (p_tenant, next_number, d.id, d.order_id, ord.customer_id, d.invoice_id, v_reason,
      nullif(btrim(coalesce(p_data->>'notes', '')), ''), v_date, auth.uid())
    RETURNING id INTO rid;

  FOR want IN
    SELECT dl.*, (l->>'quantity')::numeric AS qty, coalesce(nullif(l->>'condition', ''), 'resell') AS cond,
      dl.quantity - coalesce((SELECT sum(rl.quantity) FROM revenue.return_lines rl JOIN revenue.returns r ON r.id = rl.return_id
        WHERE rl.delivery_line_id = dl.id AND r.status <> 'cancelled'), 0) AS can_return
    FROM jsonb_array_elements(p_data->'lines') l
    JOIN revenue.delivery_lines dl ON procure.is_uuid(l->>'delivery_line_id') AND dl.id = (l->>'delivery_line_id')::uuid AND dl.delivery_id = d.id
    WHERE coalesce((l->>'quantity')::numeric, 0) <> 0
  LOOP
    IF want.qty < 0 THEN RAISE EXCEPTION 'Quantities can''t be negative'; END IF;
    IF want.cond NOT IN ('resell', 'damaged') THEN RAISE EXCEPTION 'Choose resellable or damaged'; END IF;
    IF want.qty > want.can_return THEN RAISE EXCEPTION 'Only % of % can still come back', want.can_return, want.description; END IF;
    IF want.item_id IS NOT NULL AND want.qty <> trunc(want.qty) THEN RAISE EXCEPTION 'Stock items need whole quantities'; END IF;
    INSERT INTO revenue.return_lines (tenant_id, return_id, delivery_line_id, item_id, description, quantity, unit_price, condition)
      VALUES (p_tenant, rid, want.id, want.item_id, want.description, want.qty, want.unit_price, want.cond);
    added := added + 1;
  END LOOP;
  IF added = 0 THEN RAISE EXCEPTION 'Enter a quantity on at least one line'; END IF;
  RETURN json_build_object('id', rid, 'number', revenue.rma_ref(next_number));
END;
$$;

CREATE OR REPLACE FUNCTION revenue.receive_return(p_tenant UUID, p_return UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r revenue.returns;
  place inventory.locations;
  ln RECORD;
  value NUMERIC;
  total NUMERIC := 0;
  v_date DATE := coalesce(nullif(p_data->>'received_on', '')::date, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM revenue.returns WHERE id = p_return AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status <> 'requested' THEN RAISE EXCEPTION 'This return was already %', r.status; END IF;
  IF v_date > current_date + 1 OR v_date < r.requested_on THEN RAISE EXCEPTION 'Choose the day it came back'; END IF;
  IF coalesce(p_data->>'location_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'location_id') THEN RAISE EXCEPTION 'Location not found'; END IF;
    SELECT * INTO place FROM inventory.locations WHERE id = (p_data->>'location_id')::uuid AND tenant_id = p_tenant AND active;
  ELSE
    SELECT * INTO place FROM inventory.locations WHERE id = (SELECT location_id FROM revenue.deliveries WHERE id = r.delivery_id) AND tenant_id = p_tenant;
  END IF;
  IF place.id IS NULL THEN RAISE EXCEPTION 'Location not found'; END IF;

  FOR ln IN
    SELECT rl.*, dl.cost AS dl_cost, dl.quantity AS dl_qty FROM revenue.return_lines rl
    JOIN revenue.delivery_lines dl ON dl.id = rl.delivery_line_id
    WHERE rl.return_id = r.id AND rl.item_id IS NOT NULL AND rl.condition = 'resell'
  LOOP
    value := round(ln.dl_cost * ln.quantity / nullif(ln.dl_qty, 0), 2);
    PERFORM inventory.move_stock_at(p_tenant, ln.item_id, place.id, ln.quantity::int, coalesce(value, 0),
      'Customer return ' || revenue.rma_ref(r.number), NULL, NULL, NULL);
    UPDATE revenue.return_lines SET cost = coalesce(value, 0) WHERE id = ln.id;
    total := total + coalesce(value, 0);
  END LOOP;

  UPDATE revenue.returns SET status = 'received', received_on = v_date, location_id = place.id, restock_value = total WHERE id = r.id;
  PERFORM accounting.sync_entry(p_tenant, 'stock_adjustment', r.id, v_date, 'Customer return ' || revenue.rma_ref(r.number) || ' back in stock',
    accounting.transfer_lines(p_tenant, '1400', '5000', total));
  RETURN json_build_object('status', 'received', 'restock_value', total);
END;
$$;

CREATE OR REPLACE FUNCTION revenue.credit_return(p_tenant UUID, p_return UUID, p_date DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r revenue.returns;
  inv accounting.invoices;
  net NUMERIC;
  amount NUMERIC;
  credit UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM revenue.returns WHERE id = p_return AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status <> 'received' THEN RAISE EXCEPTION 'Receive the goods back before you credit them'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = r.invoice_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'The invoice for this delivery is gone'; END IF;
  SELECT sum(quantity * unit_price) INTO net FROM revenue.return_lines WHERE return_id = r.id;
  -- Credit the same share of the invoice, so tax comes back in proportion
  amount := round(CASE WHEN coalesce(inv.subtotal, 0) = 0 THEN net ELSE inv.amount * net / inv.subtotal END, 2);
  credit := accounting.create_credit_note(p_tenant, inv.id, coalesce(p_date, current_date), amount,
    'Return ' || revenue.rma_ref(r.number) || ': ' || r.reason);
  UPDATE revenue.returns SET status = 'credited', credit_amount = amount, credit_note_id = credit WHERE id = r.id;
  RETURN json_build_object('status', 'credited', 'credit_note_id', credit, 'amount', amount);
END;
$$;

CREATE OR REPLACE FUNCTION revenue.cancel_return(p_tenant UUID, p_return UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE revenue.returns SET status = 'cancelled' WHERE id = p_return AND tenant_id = p_tenant AND status = 'requested';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a return not yet received can be cancelled'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION revenue.returns_list(UUID), revenue.create_return(UUID, JSONB), revenue.receive_return(UUID, UUID, JSONB),
  revenue.credit_return(UUID, UUID, DATE), revenue.cancel_return(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION revenue.returns_list(UUID), revenue.create_return(UUID, JSONB), revenue.receive_return(UUID, UUID, JSONB),
  revenue.credit_return(UUID, UUID, DATE), revenue.cancel_return(UUID, UUID) TO authenticated;
