-- 703: Return to supplier (RTV). A debit note against an approved bill: stock goes out at its
-- current cost, the supplier owes us a vendor credit (accounting.create_vendor_credit against 1400),
-- and any gap between the billed cost and the stock cost lands in 5100 Stock adjustments.

CREATE OR REPLACE FUNCTION inventory.rtv_ref(p_number INT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'RTV-' || lpad(p_number::text, 4, '0') $$;

CREATE OR REPLACE FUNCTION inventory.bill_returnable(p_tenant UUID)
RETURNS TABLE (bill_id UUID, bill_number TEXT, vendor_id UUID, vendor TEXT, currency TEXT, bill_status TEXT, balance NUMERIC,
  item_id UUID, description TEXT, billed NUMERIC, unit_cost NUMERIC, returned NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT b.id, b.bill_number, b.vendor_id, v.name, b.currency, b.status, b.amount - b.amount_paid,
    w.item_id, w.description, w.qty, round(w.amount / nullif(w.qty, 0), 4),
    coalesce((SELECT sum(sl.quantity) FROM inventory.supplier_return_lines sl JOIN inventory.supplier_returns sr ON sr.id = sl.return_id
      WHERE sr.bill_id = b.id AND sl.item_id = w.item_id AND sr.status <> 'cancelled'), 0)
  FROM accounting.bills b
  LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
  JOIN LATERAL (
    SELECT (l->>'item_id')::uuid AS item_id, min(l->>'description') AS description, sum((l->>'quantity')::numeric) AS qty,
      sum((l->>'amount')::numeric) AS amount
    FROM jsonb_array_elements(b.line_items) l
    WHERE coalesce(l->>'item_id', '') <> '' AND coalesce((l->>'quantity')::numeric, 0) > 0
    GROUP BY 1) w ON true
  WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial');
$$;
REVOKE ALL ON FUNCTION inventory.bill_returnable(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION inventory.supplier_returns_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active), '[]'::json),
    'returnable', coalesce((SELECT json_agg(json_build_object('bill_id', r.bill_id, 'bill_number', r.bill_number, 'vendor', coalesce(r.vendor, 'Supplier'),
        'currency', r.currency, 'balance', r.balance, 'item_id', r.item_id, 'description', r.description, 'billed', r.billed,
        'unit_cost', r.unit_cost, 'returned', r.returned, 'can_return', r.billed - r.returned, 'in_stock', i.quantity)
        ORDER BY r.bill_number DESC, r.description)
      FROM inventory.bill_returnable(p_tenant) r JOIN inventory.items i ON i.id = r.item_id WHERE r.billed > r.returned), '[]'::json),
    'returns', coalesce((SELECT json_agg(json_build_object(
        'id', s.id, 'number', inventory.rtv_ref(s.number), 'status', s.status, 'reason', s.reason,
        'bill_id', s.bill_id, 'bill_number', b.bill_number, 'vendor', coalesce(v.name, 'Supplier'), 'currency', b.currency,
        'location', loc.name, 'shipped_on', s.shipped_on, 'carrier', s.carrier, 'tracking_number', s.tracking_number,
        'stock_cost', s.stock_cost, 'credit_amount', s.credit_amount, 'vendor_credit_id', s.vendor_credit_id,
        'credit_number', vc.credit_number, 'created_at', s.created_at,
        'lines', (SELECT coalesce(json_agg(json_build_object('description', sl.description, 'quantity', sl.quantity,
            'unit_cost', sl.unit_cost, 'stock_cost', sl.stock_cost) ORDER BY sl.description), '[]'::json)
          FROM inventory.supplier_return_lines sl WHERE sl.return_id = s.id)) ORDER BY s.number DESC)
      FROM inventory.supplier_returns s
      JOIN accounting.bills b ON b.id = s.bill_id
      LEFT JOIN accounting.vendors v ON v.id = s.vendor_id
      LEFT JOIN accounting.vendor_credits vc ON vc.id = s.vendor_credit_id
      LEFT JOIN inventory.locations loc ON loc.id = s.location_id
      WHERE s.tenant_id = p_tenant), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION inventory.create_supplier_return(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b accounting.bills;
  place inventory.locations;
  want RECORD;
  here INT;
  next_number INT;
  rid UUID;
  added INT := 0;
  v_reason TEXT := btrim(coalesce(p_data->>'reason', ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT procure.is_uuid(p_data->>'bill_id') THEN RAISE EXCEPTION 'Choose the bill the goods came on'; END IF;
  SELECT * INTO b FROM accounting.bills WHERE id = (p_data->>'bill_id')::uuid AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status NOT IN ('open', 'partial') THEN RAISE EXCEPTION 'Returns need an approved bill that still has a balance'; END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Enter why the goods are going back'; END IF;
  IF length(v_reason) > 300 THEN RAISE EXCEPTION 'Keep the reason under 300 characters'; END IF;
  IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose what is going back'; END IF;
  IF coalesce(p_data->>'location_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'location_id') THEN RAISE EXCEPTION 'Location not found'; END IF;
    SELECT * INTO place FROM inventory.locations WHERE id = (p_data->>'location_id')::uuid AND tenant_id = p_tenant AND active;
  ELSE
    SELECT * INTO place FROM inventory.locations WHERE id = inventory.main_location(p_tenant) AND tenant_id = p_tenant;
  END IF;
  IF place.id IS NULL THEN RAISE EXCEPTION 'Location not found'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7003));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM inventory.supplier_returns WHERE tenant_id = p_tenant;
  INSERT INTO inventory.supplier_returns (tenant_id, number, bill_id, vendor_id, reason, location_id, created_by)
    VALUES (p_tenant, next_number, b.id, b.vendor_id, v_reason, place.id, auth.uid())
    RETURNING id INTO rid;

  FOR want IN
    SELECT r.*, (l->>'quantity')::numeric AS qty
    FROM jsonb_array_elements(p_data->'lines') l
    JOIN inventory.bill_returnable(p_tenant) r ON r.bill_id = b.id AND procure.is_uuid(l->>'item_id') AND r.item_id = (l->>'item_id')::uuid
    WHERE coalesce((l->>'quantity')::numeric, 0) <> 0
  LOOP
    IF want.qty <= 0 OR want.qty <> trunc(want.qty) THEN RAISE EXCEPTION 'Enter whole quantities above zero'; END IF;
    IF want.qty > want.billed - want.returned THEN
      RAISE EXCEPTION 'Only % of % is left to send back on %', want.billed - want.returned, want.description, want.bill_number;
    END IF;
    SELECT quantity INTO here FROM inventory.stock_levels WHERE item_id = want.item_id AND location_id = place.id;
    IF coalesce(here, 0) < want.qty THEN RAISE EXCEPTION 'Only % of % at %', coalesce(here, 0), want.description, place.name; END IF;
    INSERT INTO inventory.supplier_return_lines (tenant_id, return_id, item_id, description, quantity, unit_cost)
      VALUES (p_tenant, rid, want.item_id, want.description, want.qty::int, want.unit_cost);
    added := added + 1;
  END LOOP;
  IF added = 0 THEN RAISE EXCEPTION 'Enter a quantity on at least one line'; END IF;
  RETURN json_build_object('id', rid, 'number', inventory.rtv_ref(next_number));
END;
$$;

CREATE OR REPLACE FUNCTION inventory.ship_supplier_return(p_tenant UUID, p_return UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s inventory.supplier_returns;
  b accounting.bills;
  ln RECORD;
  moved inventory.movements;
  cost_total NUMERIC := 0;
  amount NUMERIC;
  credit UUID;
  gap NUMERIC;
  label TEXT;
  v_date DATE := coalesce(nullif(p_data->>'shipped_on', '')::date, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM inventory.supplier_returns WHERE id = p_return AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF s.status <> 'draft' THEN RAISE EXCEPTION 'This return was already %', s.status; END IF;
  IF v_date > current_date + 1 OR v_date < s.created_at::date - 1 THEN RAISE EXCEPTION 'Choose the day it went out'; END IF;
  IF length(p_data->>'carrier') > 80 OR length(p_data->>'tracking_number') > 100 THEN RAISE EXCEPTION 'Keep the carrier and tracking number short'; END IF;
  SELECT * INTO b FROM accounting.bills WHERE id = s.bill_id;
  label := 'Return to supplier ' || inventory.rtv_ref(s.number) || ' (' || b.bill_number || ')';

  FOR ln IN SELECT * FROM inventory.supplier_return_lines WHERE return_id = s.id ORDER BY description LOOP
    moved := inventory.move_stock_at(p_tenant, ln.item_id, s.location_id, -ln.quantity, NULL, label, NULL, NULL, NULL);
    UPDATE inventory.supplier_return_lines SET stock_cost = -moved.cost WHERE id = ln.id;
    cost_total := cost_total - moved.cost;
  END LOOP;

  SELECT round(sum(quantity * unit_cost), 2) INTO amount FROM inventory.supplier_return_lines WHERE return_id = s.id;
  credit := accounting.create_vendor_credit(p_tenant, b.id, v_date, amount, accounting.account_by_code(p_tenant, '1400'),
    label || ': ' || s.reason);
  -- The vendor credit takes the billed value off 1400; the stock left at its own cost
  gap := round(amount * coalesce(b.exchange_rate, 1), 2) - cost_total;
  PERFORM accounting.sync_entry(p_tenant, 'stock_adjustment', s.id, v_date, label || ', cost difference',
    accounting.transfer_lines(p_tenant, '1400', '5100', gap));

  UPDATE inventory.supplier_returns SET status = 'shipped', shipped_on = v_date, stock_cost = cost_total, credit_amount = amount,
      vendor_credit_id = credit, carrier = nullif(btrim(coalesce(p_data->>'carrier', '')), ''),
      tracking_number = nullif(btrim(coalesce(p_data->>'tracking_number', '')), '')
    WHERE id = s.id;
  RETURN json_build_object('status', 'shipped', 'vendor_credit_id', credit, 'amount', amount, 'stock_cost', cost_total);
END;
$$;

CREATE OR REPLACE FUNCTION inventory.cancel_supplier_return(p_tenant UUID, p_return UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE inventory.supplier_returns SET status = 'cancelled' WHERE id = p_return AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a return not yet shipped can be cancelled'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION inventory.supplier_returns_list(UUID), inventory.create_supplier_return(UUID, JSONB),
  inventory.ship_supplier_return(UUID, UUID, JSONB), inventory.cancel_supplier_return(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.supplier_returns_list(UUID), inventory.create_supplier_return(UUID, JSONB),
  inventory.ship_supplier_return(UUID, UUID, JSONB), inventory.cancel_supplier_return(UUID, UUID) TO authenticated;
