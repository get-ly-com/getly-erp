-- 8496: supplier-owned stock (NetSuite inbound consignment)
--
-- A supplier leaves stock at one of your places but still owns it. You pay only for what you use.
--   received  units arrive; they are counted here, not in your stock, and not on your books
--   bought    you use some: a draft bill to the supplier is made at the agreed price; when someone
--             approves the bill, the units move into your stock through the normal bill path (1400 / payables)
--   returned  you send unused units back; nothing is booked
-- Stock placed AT customers is already covered by ws_consignments; this is the other direction.
-- Rules, no AI.

CREATE TABLE IF NOT EXISTS inventory.supplier_stock (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id),
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id uuid NOT NULL REFERENCES inventory.locations(id),
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_cost numeric(14,2) NOT NULL CHECK (unit_cost >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, vendor_id, item_id, location_id)
);

CREATE TABLE IF NOT EXISTS inventory.supplier_stock_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id),
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id uuid NOT NULL REFERENCES inventory.locations(id),
  kind text NOT NULL CHECK (kind IN ('received', 'bought', 'returned')),
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_cost numeric(14,2) NOT NULL,
  bill_id uuid REFERENCES accounting.bills(id) ON DELETE SET NULL,
  note text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS supplier_stock_moves_tenant_idx ON inventory.supplier_stock_moves (tenant_id, created_at DESC);

ALTER TABLE inventory.supplier_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.supplier_stock_moves ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS supplier_stock_read ON inventory.supplier_stock;
CREATE POLICY supplier_stock_read ON inventory.supplier_stock FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
DROP POLICY IF EXISTS supplier_stock_moves_read ON inventory.supplier_stock_moves;
CREATE POLICY supplier_stock_moves_read ON inventory.supplier_stock_moves FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
REVOKE ALL ON inventory.supplier_stock, inventory.supplier_stock_moves FROM anon;
GRANT SELECT ON inventory.supplier_stock, inventory.supplier_stock_moves TO authenticated;

-- Supplier's stock arrives.
CREATE OR REPLACE FUNCTION inventory.supplier_stock_receive(p_tenant uuid, p_vendor uuid, p_item uuid, p_location uuid,
  p_quantity integer, p_unit_cost numeric, p_note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE r inventory.supplier_stock;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many arrived'; END IF;
  IF p_unit_cost IS NULL OR p_unit_cost < 0 THEN RAISE EXCEPTION 'Enter the agreed price per unit'; END IF;
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Place not found'; END IF;

  -- One price per supplier, item and place: new units at a new price re-average the price.
  INSERT INTO inventory.supplier_stock AS s (tenant_id, vendor_id, item_id, location_id, quantity, unit_cost)
    VALUES (p_tenant, p_vendor, p_item, p_location, p_quantity, round(p_unit_cost, 2))
  ON CONFLICT (tenant_id, vendor_id, item_id, location_id) DO UPDATE
    SET unit_cost = round((s.quantity * s.unit_cost + EXCLUDED.quantity * EXCLUDED.unit_cost) / (s.quantity + EXCLUDED.quantity), 2),
        quantity = s.quantity + EXCLUDED.quantity, updated_at = now()
  RETURNING * INTO r;

  INSERT INTO inventory.supplier_stock_moves (tenant_id, vendor_id, item_id, location_id, kind, quantity, unit_cost, note, created_by)
    VALUES (p_tenant, p_vendor, p_item, p_location, 'received', p_quantity, round(p_unit_cost, 2), p_note, auth.uid());
  RETURN json_build_object('id', r.id, 'quantity', r.quantity, 'unit_cost', r.unit_cost);
END;
$function$;

-- Use some: make a draft bill to the supplier. The units join your stock when the bill is approved.
CREATE OR REPLACE FUNCTION inventory.supplier_stock_buy(p_tenant uuid, p_id uuid, p_quantity integer, p_note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  r inventory.supplier_stock;
  item_name text;
  bill accounting.bills;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many you used'; END IF;
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO r FROM inventory.supplier_stock WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_quantity > r.quantity THEN RAISE EXCEPTION 'Only % of the supplier''s units are here', r.quantity; END IF;
  SELECT name INTO item_name FROM inventory.items WHERE id = r.item_id;

  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, currency, exchange_rate, line_items, amount, notes)
  VALUES (p_tenant, r.vendor_id, 'Consignment', current_date, accounting.base_currency(p_tenant), 1,
    jsonb_build_array(jsonb_build_object(
      'description', item_name || ' x ' || p_quantity || ' (supplier''s stock used)',
      'item_id', r.item_id, 'quantity', p_quantity, 'location_id', r.location_id,
      'amount', round(p_quantity * r.unit_cost, 2))),
    greatest(round(p_quantity * r.unit_cost, 2), 0.01),
    coalesce(p_note, 'Supplier''s stock used. Approve to add it to your stock.'))
  RETURNING * INTO bill;

  IF p_quantity = r.quantity THEN
    DELETE FROM inventory.supplier_stock WHERE id = r.id;
  ELSE
    UPDATE inventory.supplier_stock SET quantity = quantity - p_quantity, updated_at = now() WHERE id = r.id;
  END IF;
  INSERT INTO inventory.supplier_stock_moves (tenant_id, vendor_id, item_id, location_id, kind, quantity, unit_cost, bill_id, note, created_by)
    VALUES (p_tenant, r.vendor_id, r.item_id, r.location_id, 'bought', p_quantity, r.unit_cost, bill.id, p_note, auth.uid());
  RETURN json_build_object('bill_id', bill.id, 'bill_number', bill.bill_number, 'amount', bill.amount);
END;
$function$;

-- Send unused units back to the supplier. Nothing is booked.
CREATE OR REPLACE FUNCTION inventory.supplier_stock_return(p_tenant uuid, p_id uuid, p_quantity integer, p_note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE r inventory.supplier_stock;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many went back'; END IF;
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO r FROM inventory.supplier_stock WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_quantity > r.quantity THEN RAISE EXCEPTION 'Only % of the supplier''s units are here', r.quantity; END IF;
  IF p_quantity = r.quantity THEN
    DELETE FROM inventory.supplier_stock WHERE id = r.id;
  ELSE
    UPDATE inventory.supplier_stock SET quantity = quantity - p_quantity, updated_at = now() WHERE id = r.id;
  END IF;
  INSERT INTO inventory.supplier_stock_moves (tenant_id, vendor_id, item_id, location_id, kind, quantity, unit_cost, note, created_by)
    VALUES (p_tenant, r.vendor_id, r.item_id, r.location_id, 'returned', p_quantity, r.unit_cost, p_note, auth.uid());
  RETURN json_build_object('left', r.quantity - p_quantity);
END;
$function$;

-- Everything a supplier has here, plus recent moves.
CREATE OR REPLACE FUNCTION inventory.supplier_stock_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'stock', coalesce((SELECT json_agg(x ORDER BY x.vendor, x.item) FROM (
      SELECT s.id, s.quantity, s.unit_cost, round(s.quantity * s.unit_cost, 2) AS value,
        v.name AS vendor, i.name AS item, i.sku, l.name AS place, s.updated_at
      FROM inventory.supplier_stock s
      JOIN accounting.vendors v ON v.id = s.vendor_id
      JOIN inventory.items i ON i.id = s.item_id
      JOIN inventory.locations l ON l.id = s.location_id
      WHERE s.tenant_id = p_tenant) x), '[]'::json),
    'moves', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT m.id, m.kind, m.quantity, m.unit_cost, m.note, m.created_at, m.bill_id, b.bill_number, b.status AS bill_status,
        v.name AS vendor, i.name AS item, l.name AS place
      FROM inventory.supplier_stock_moves m
      JOIN accounting.vendors v ON v.id = m.vendor_id
      JOIN inventory.items i ON i.id = m.item_id
      JOIN inventory.locations l ON l.id = m.location_id
      LEFT JOIN accounting.bills b ON b.id = m.bill_id
      WHERE m.tenant_id = p_tenant
      ORDER BY m.created_at DESC LIMIT 50) x), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.vendors WHERE tenant_id = p_tenant), '[]'::json),
    'items', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
      SELECT id, name, sku FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 3000) x), '[]'::json),
    'places', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM inventory.locations WHERE tenant_id = p_tenant AND active), '[]'::json));
END;
$function$;

REVOKE ALL ON FUNCTION inventory.supplier_stock_receive(uuid, uuid, uuid, uuid, integer, numeric, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.supplier_stock_buy(uuid, uuid, integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.supplier_stock_return(uuid, uuid, integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.supplier_stock_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.supplier_stock_receive(uuid, uuid, uuid, uuid, integer, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.supplier_stock_buy(uuid, uuid, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.supplier_stock_return(uuid, uuid, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.supplier_stock_overview(uuid) TO authenticated;
