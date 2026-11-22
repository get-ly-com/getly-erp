-- 848: Drop shipping. A sales order line (revenue order or online shop order) goes to the supplier on a
-- purchase order made with the existing accounting.save_purchase_order, and the supplier ships straight to
-- the customer. Nothing is received into stock and no stock leaves the shelf.
--
-- * inventory.drop_ship_rules: "drop ship from supplier X", per item, or per supplier for every item whose
--   preferred supplier (inventory.items.vendor_id) is X. A new table, so the item tables stay as they are.
-- * inventory.drop_ships + drop_ship_lines: the link between the sales order and the PO, the ship-to address,
--   status (draft PO, sent, supplier confirmed, shipped with carrier and tracking, delivered) and the margin.
-- * PO lines carry no item_id and post to 5000 Cost of goods sold, so the existing receipt, bill and stock
--   triggers never move stock for them. The item is kept on drop_ship_lines.
-- * Shipping a revenue order writes a delivered delivery note with no stock lines, so the existing
--   Fulfilment screen shows it delivered and revenue.invoice_delivery bills it as usual.
-- * Guards: goods in is refused on a drop-ship PO, receiving_overview leaves them out, a bill on a drop-ship PO
--   is held when it bills more than the supplier shipped (released with the existing procure.release_bill),
--   and invoice lines for items set to drop ship keep the item as drop_ship_item_id instead of item_id, so the
--   invoice stock trigger does not take them off the shelf.

-- Tables ------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS inventory.drop_ship_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID REFERENCES inventory.items(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  unit_cost NUMERIC(14, 4) CHECK (unit_cost IS NULL OR unit_cost >= 0),
  lead_days INT CHECK (lead_days IS NULL OR lead_days BETWEEN 0 AND 365),
  active BOOLEAN NOT NULL DEFAULT true,
  notes TEXT CHECK (char_length(notes) <= 500),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS drop_ship_rules_item_uq ON inventory.drop_ship_rules (tenant_id, item_id) WHERE item_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS drop_ship_rules_vendor_uq ON inventory.drop_ship_rules (tenant_id, vendor_id) WHERE item_id IS NULL;
CREATE INDEX IF NOT EXISTS drop_ship_rules_item_idx ON inventory.drop_ship_rules (item_id);
CREATE INDEX IF NOT EXISTS drop_ship_rules_vendor_idx ON inventory.drop_ship_rules (vendor_id);
CREATE INDEX IF NOT EXISTS drop_ship_rules_created_by_idx ON inventory.drop_ship_rules (created_by);

CREATE TABLE IF NOT EXISTS inventory.drop_ships (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('revenue', 'shop')),
  revenue_order_id UUID REFERENCES revenue.orders(id) ON DELETE CASCADE,
  shop_order_id UUID REFERENCES commerce.orders(id) ON DELETE CASCADE,
  po_id UUID REFERENCES accounting.purchase_orders(id) ON DELETE SET NULL,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'confirmed', 'shipped', 'delivered', 'cancelled')),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  ship_to_name TEXT NOT NULL CHECK (char_length(ship_to_name) BETWEEN 1 AND 200),
  ship_to_address TEXT NOT NULL CHECK (char_length(ship_to_address) BETWEEN 1 AND 600),
  ship_to_phone TEXT CHECK (char_length(ship_to_phone) <= 40),
  ship_to_email TEXT CHECK (char_length(ship_to_email) <= 254),
  supplier_ref TEXT CHECK (char_length(supplier_ref) <= 100),
  promised_on DATE,
  confirmed_at TIMESTAMPTZ,
  sent_at TIMESTAMPTZ,
  shipped_on DATE,
  carrier TEXT CHECK (char_length(carrier) <= 80),
  tracking_number TEXT CHECK (char_length(tracking_number) <= 100),
  delivered_on DATE,
  received_by TEXT CHECK (char_length(received_by) <= 120),
  delivery_id UUID REFERENCES revenue.deliveries(id) ON DELETE SET NULL,
  notes TEXT CHECK (char_length(notes) <= 500),
  cancel_reason TEXT CHECK (char_length(cancel_reason) <= 300),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK ((source = 'revenue' AND revenue_order_id IS NOT NULL AND shop_order_id IS NULL)
      OR (source = 'shop' AND shop_order_id IS NOT NULL AND revenue_order_id IS NULL)),
  CHECK (status NOT IN ('shipped', 'delivered') OR shipped_on IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS drop_ships_revenue_order_idx ON inventory.drop_ships (revenue_order_id);
CREATE INDEX IF NOT EXISTS drop_ships_shop_order_idx ON inventory.drop_ships (shop_order_id);
CREATE INDEX IF NOT EXISTS drop_ships_po_idx ON inventory.drop_ships (po_id);
CREATE INDEX IF NOT EXISTS drop_ships_vendor_idx ON inventory.drop_ships (vendor_id);
CREATE INDEX IF NOT EXISTS drop_ships_delivery_idx ON inventory.drop_ships (delivery_id);
CREATE INDEX IF NOT EXISTS drop_ships_created_by_idx ON inventory.drop_ships (created_by);
CREATE INDEX IF NOT EXISTS drop_ships_status_idx ON inventory.drop_ships (tenant_id, status);

CREATE TABLE IF NOT EXISTS inventory.drop_ship_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  drop_ship_id UUID NOT NULL REFERENCES inventory.drop_ships(id) ON DELETE CASCADE,
  order_line INT NOT NULL CHECK (order_line > 0),
  po_line INT NOT NULL CHECK (po_line > 0),
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  description TEXT NOT NULL CHECK (char_length(description) BETWEEN 1 AND 300),
  po_description TEXT NOT NULL,
  quantity NUMERIC(14, 3) NOT NULL CHECK (quantity > 0),
  shipped_qty NUMERIC(14, 3) NOT NULL DEFAULT 0 CHECK (shipped_qty >= 0 AND shipped_qty <= quantity),
  sale_unit NUMERIC(14, 4) NOT NULL DEFAULT 0,
  unit_cost NUMERIC(14, 4) NOT NULL CHECK (unit_cost >= 0),
  UNIQUE (drop_ship_id, order_line)
);
CREATE INDEX IF NOT EXISTS drop_ship_lines_item_idx ON inventory.drop_ship_lines (item_id);
CREATE INDEX IF NOT EXISTS drop_ship_lines_tenant_idx ON inventory.drop_ship_lines (tenant_id);

ALTER TABLE inventory.drop_ship_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.drop_ships ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.drop_ship_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON inventory.drop_ship_rules, inventory.drop_ships, inventory.drop_ship_lines FROM anon, authenticated;

-- Helpers ----------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.ds_ref(p_number INT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'DS-' || lpad(p_number::text, 4, '0') $$;

-- The rule that applies to an item: its own rule first, else a rule on its preferred supplier
CREATE OR REPLACE FUNCTION inventory.drop_ship_rule_for(p_tenant UUID, p_item UUID)
RETURNS TABLE (rule_id UUID, vendor_id UUID, unit_cost NUMERIC, lead_days INT, level TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT r.id, r.vendor_id, r.unit_cost, r.lead_days, CASE WHEN r.item_id IS NULL THEN 'supplier' ELSE 'item' END
  FROM inventory.drop_ship_rules r
  LEFT JOIN inventory.items i ON i.id = p_item AND i.tenant_id = p_tenant
  WHERE r.tenant_id = p_tenant AND r.active AND p_item IS NOT NULL
    AND (r.item_id = p_item OR (r.item_id IS NULL AND r.vendor_id = i.vendor_id))
  ORDER BY (r.item_id IS NULL), r.created_at
  LIMIT 1
$$;

-- Shipped value against billed amount, per PO line, for one drop ship. p_bill/p_lines stand in for a
-- bill that is being approved, the same way procure.match_rows does it.
CREATE OR REPLACE FUNCTION inventory.drop_ship_bill_rows(p_tenant UUID, p_ds UUID, p_bill UUID, p_lines JSONB)
RETURNS TABLE (description TEXT, ordered NUMERIC, shipped NUMERIC, unit_cost NUMERIC, shipped_value NUMERIC, allowed NUMERIC,
  billed NUMERIC, on_this_bill BOOLEAN, over BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH ds AS (SELECT * FROM inventory.drop_ships WHERE id = p_ds AND tenant_id = p_tenant),
  tol AS (SELECT coalesce((SELECT s.price_tolerance_pct FROM procure.cfg(p_tenant) s), 0) AS pct),
  dl AS (
    SELECT lower(btrim(l.po_description)) AS k, min(l.po_description) AS description, sum(l.quantity) AS q,
      sum(CASE WHEN ds.status IN ('shipped', 'delivered') THEN l.shipped_qty ELSE 0 END) AS shipped,
      sum(CASE WHEN ds.status IN ('shipped', 'delivered') THEN round(l.shipped_qty * l.unit_cost, 2) ELSE 0 END) AS value,
      round(sum(l.unit_cost * l.quantity) / nullif(sum(l.quantity), 0), 4) AS unit_cost
    FROM inventory.drop_ship_lines l JOIN ds ON ds.id = l.drop_ship_id GROUP BY 1
  ),
  bl AS (
    SELECT false AS mine, l FROM ds, accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.po_id = ds.po_id AND b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid') AND b.id IS DISTINCT FROM p_bill
    UNION ALL
    SELECT true, l FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_lines) = 'array' THEN p_lines ELSE '[]'::jsonb END) l
  ),
  bil AS (SELECT lower(btrim(coalesce(l->>'description', ''))) AS k, sum(round((l->>'amount')::numeric, 2)) AS amt, bool_or(mine) AS mine FROM bl GROUP BY 1)
  SELECT d.description, d.q, d.shipped, d.unit_cost, d.value, round(d.value * (1 + tol.pct / 100), 2), coalesce(b.amt, 0), coalesce(b.mine, false),
    coalesce(b.amt, 0) > d.value * (1 + tol.pct / 100) + 0.005
  FROM dl d CROSS JOIN tol LEFT JOIN bil b ON b.k = d.k
  ORDER BY d.description
$$;

REVOKE ALL ON FUNCTION inventory.ds_ref(INT), inventory.drop_ship_rule_for(UUID, UUID),
  inventory.drop_ship_bill_rows(UUID, UUID, UUID, JSONB) FROM PUBLIC, anon, authenticated;

-- Guards on the existing flows -------------------------------------------------------------------------

-- Invoice lines for drop-ship items keep the item as drop_ship_item_id, so the invoice stock trigger
-- (accounting.sync_invoice_stock) leaves the shelf alone. Only on invoices that have not moved stock yet.
CREATE OR REPLACE FUNCTION inventory.drop_ship_invoice_lines()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF jsonb_typeof(NEW.line_items) IS DISTINCT FROM 'array' THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.drop_ship_rules r WHERE r.tenant_id = NEW.tenant_id AND r.active) THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND EXISTS (SELECT 1 FROM inventory.movements m WHERE m.invoice_id = NEW.id) THEN RETURN NEW; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(NEW.line_items) l
    WHERE procure.is_uuid(l->>'item_id') AND EXISTS (SELECT 1 FROM inventory.drop_ship_rule_for(NEW.tenant_id, (l->>'item_id')::uuid))
  ) THEN
    RETURN NEW;
  END IF;
  SELECT jsonb_agg(CASE WHEN procure.is_uuid(l->>'item_id')
        AND EXISTS (SELECT 1 FROM inventory.drop_ship_rule_for(NEW.tenant_id, (l->>'item_id')::uuid))
      THEN (l - 'item_id' - 'location_id') || jsonb_build_object('drop_ship_item_id', l->>'item_id')
      ELSE l END ORDER BY n)
    INTO NEW.line_items
    FROM jsonb_array_elements(NEW.line_items) WITH ORDINALITY x(l, n);
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS a_drop_ship_lines ON accounting.invoices;
CREATE TRIGGER a_drop_ship_lines BEFORE INSERT OR UPDATE OF line_items, status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION inventory.drop_ship_invoice_lines();

-- No goods in against a drop-ship PO
CREATE OR REPLACE FUNCTION inventory.drop_ship_block_receipt()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ref TEXT;
BEGIN
  SELECT inventory.ds_ref(d.number) INTO ref FROM inventory.drop_ships d WHERE d.po_id = NEW.po_id AND d.tenant_id = NEW.tenant_id LIMIT 1;
  IF ref IS NOT NULL THEN
    RAISE EXCEPTION 'This order is drop ship %. The supplier sends it straight to the customer, so nothing is received into stock. Record the shipment under Inventory, Drop shipping.', ref;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS a_drop_ship_no_receipt ON procure.receipts;
CREATE TRIGGER a_drop_ship_no_receipt BEFORE INSERT ON procure.receipts
  FOR EACH ROW EXECUTE FUNCTION inventory.drop_ship_block_receipt();

-- A bill on a drop-ship PO is matched against what the supplier shipped, not what was received
CREATE OR REPLACE FUNCTION inventory.drop_ship_bill_check()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  ds inventory.drop_ships;
  bad RECORD;
BEGIN
  IF OLD.status <> 'draft' OR NEW.status IN ('draft', 'void') OR NEW.po_id IS NULL THEN RETURN NEW; END IF;
  SELECT * INTO ds FROM inventory.drop_ships WHERE po_id = NEW.po_id AND tenant_id = NEW.tenant_id ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN NEW; END IF;
  IF NOT coalesce((SELECT s.hold_bills FROM procure.cfg(NEW.tenant_id) s), true) THEN RETURN NEW; END IF;
  IF EXISTS (SELECT 1 FROM procure.bill_holds h WHERE h.bill_id = NEW.id AND h.lines_hash = md5(NEW.line_items::text)) THEN RETURN NEW; END IF;
  SELECT * INTO bad FROM inventory.drop_ship_bill_rows(NEW.tenant_id, ds.id, NEW.id, NEW.line_items) r WHERE r.on_this_bill AND r.over LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '% is on hold: % billed % but the supplier has shipped only % (worth %) on drop ship %. An owner or admin can release it under Inventory, Drop shipping.',
      NEW.bill_number, bad.description, bad.billed, procure.num(bad.shipped), bad.shipped_value, inventory.ds_ref(ds.number);
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS zz_drop_ship_hold ON accounting.bills;
CREATE TRIGGER zz_drop_ship_hold BEFORE UPDATE ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION inventory.drop_ship_bill_check();

REVOKE ALL ON FUNCTION inventory.drop_ship_invoice_lines(), inventory.drop_ship_block_receipt(), inventory.drop_ship_bill_check()
  FROM PUBLIC, anon, authenticated;

-- Goods in: same as before, without drop-ship orders
CREATE OR REPLACE FUNCTION procure.receiving_overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'settings', (SELECT row_to_json(s) FROM procure.cfg(p_tenant) s),
    'grni', (SELECT coalesce(sum(cost), 0) FROM procure.grni_moves WHERE tenant_id = p_tenant),
    'orders', coalesce((SELECT json_agg(x ORDER BY x.expected_date NULLS LAST, x.po_number) FROM (
      SELECT p.id, p.po_number, p.status, p.order_date, p.expected_date, p.currency, p.amount, v.name AS vendor,
        p.expected_date IS NOT NULL AND p.expected_date < current_date AS late, procure.po_lines_json(p.id) AS lines,
        EXISTS (SELECT 1 FROM procure.receipts rc WHERE rc.po_id = p.id) AS partly
      FROM accounting.purchase_orders p JOIN accounting.vendors v ON v.id = p.vendor_id
      WHERE p.tenant_id = p_tenant AND p.status IN ('approved', 'billed')
        AND NOT EXISTS (SELECT 1 FROM inventory.drop_ships ds WHERE ds.po_id = p.id)
        AND EXISTS (SELECT 1 FROM jsonb_array_elements(procure.po_lines_json(p.id)) l WHERE (l->>'outstanding')::numeric > 0)
        AND NOT (p.status = 'billed' AND NOT EXISTS (SELECT 1 FROM procure.receipts rc WHERE rc.po_id = p.id)
          AND EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = p.id AND b.status IN ('open', 'partial', 'paid')))
    ) x), '[]'::json),
    'receipts', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT rc.id, procure.ref('GR', rc.number) AS number, rc.received_on, rc.delivery_ref, rc.notes, rc.created_at,
        p.po_number, v.name AS vendor, l.name AS location, procure.user_name(rc.received_by) AS received_by,
        (SELECT json_agg(json_build_object('description', rl.description, 'quantity', rl.quantity, 'rejected', rl.rejected,
            'reason', rl.reject_reason, 'bin', b.code) ORDER BY rl.po_line)
          FROM procure.receipt_lines rl LEFT JOIN procure.bins b ON b.id = rl.bin_id WHERE rl.receipt_id = rc.id) AS lines
      FROM procure.receipts rc JOIN accounting.purchase_orders p ON p.id = rc.po_id JOIN accounting.vendors v ON v.id = p.vendor_id
      LEFT JOIN inventory.locations l ON l.id = rc.location_id
      WHERE rc.tenant_id = p_tenant ORDER BY rc.created_at DESC LIMIT 100) x), '[]'::json),
    'bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code, 'location_id', b.location_id) ORDER BY b.sort_order, b.code)
      FROM procure.bins b WHERE b.tenant_id = p_tenant AND b.active), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$;

-- What is still owed on each sales line --------------------------------------------------------------

-- Every open sales line with what is already on a drop ship. queued = has a rule, so it waits for a PO.
CREATE OR REPLACE FUNCTION inventory.drop_ship_order_lines_all(p_tenant UUID)
RETURNS TABLE (source TEXT, order_id UUID, order_label TEXT, order_date DATE, customer TEXT, currency TEXT, order_line INT,
  item_id UUID, sku TEXT, description TEXT, ordered NUMERIC, open_qty NUMERIC, sale_unit NUMERIC, stock_taken BOOLEAN,
  rule_vendor UUID, rule_cost NUMERIC, rule_level TEXT, avg_cost NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH on_ds AS (
    SELECT d.source, coalesce(d.revenue_order_id, d.shop_order_id) AS order_id, l.order_line,
      sum(CASE WHEN d.status IN ('shipped', 'delivered') THEN l.shipped_qty ELSE l.quantity END) AS q,
      sum(CASE WHEN d.status IN ('draft', 'sent', 'confirmed') THEN l.quantity ELSE 0 END) AS q_open
    FROM inventory.drop_ships d JOIN inventory.drop_ship_lines l ON l.drop_ship_id = d.id
    WHERE d.tenant_id = p_tenant AND d.status <> 'cancelled' GROUP BY 1, 2, 3
  ),
  rev AS (
    SELECT 'revenue'::text AS source, o.id AS order_id, 'SO-' || lpad(o.number::text, 4, '0') AS order_label, o.order_date,
      c.name AS customer, o.currency, f.line_no AS order_line, f.item_id, f.description, f.ordered,
      -- drop-ship deliveries are already in f.delivered, so only open drop ships are taken off here
      f.ordered - f.delivered - f.picking - coalesce(x.q_open, 0) AS open_qty, f.unit_price AS sale_unit, false AS stock_taken
    FROM revenue.orders o
    LEFT JOIN accounting.customers c ON c.id = o.customer_id
    CROSS JOIN LATERAL revenue.fulfil_lines(o) f
    LEFT JOIN on_ds x ON x.source = 'revenue' AND x.order_id = o.id AND x.order_line = f.line_no
    WHERE o.tenant_id = p_tenant AND o.status = 'open'
  ),
  shop AS (
    SELECT 'shop'::text, o.id, 'Shop #' || o.number, o.created_at::date, o.customer_name, o.currency, ol.position, ol.item_id, ol.name,
      ol.quantity::numeric, ol.quantity - ol.returned - coalesce(x.q, 0), round(ol.net / nullif(ol.quantity, 0), 4),
      -- stock already left with the shop invoice (orders taken before the item was set to drop ship)
      ol.item_id IS NOT NULL AND EXISTS (SELECT 1 FROM inventory.movements m WHERE m.invoice_id = o.invoice_id AND m.item_id = ol.item_id)
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    LEFT JOIN on_ds x ON x.source = 'shop' AND x.order_id = o.id AND x.order_line = ol.position
    WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.status IN ('new', 'paid', 'packed')
  ),
  allx AS (SELECT * FROM rev UNION ALL SELECT * FROM shop)
  SELECT a.source, a.order_id, a.order_label, a.order_date, a.customer, a.currency, a.order_line, a.item_id, i.sku, a.description,
    a.ordered, greatest(a.open_qty, 0), coalesce(a.sale_unit, 0), a.stock_taken, r.vendor_id, r.unit_cost, r.level, i.avg_cost
  FROM allx a
  LEFT JOIN inventory.items i ON i.id = a.item_id
  LEFT JOIN LATERAL inventory.drop_ship_rule_for(p_tenant, a.item_id) r ON true
$$;
REVOKE ALL ON FUNCTION inventory.drop_ship_order_lines_all(UUID) FROM PUBLIC, anon, authenticated;

-- Read -------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.drop_ship_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  my TEXT := procure.require_read(p_tenant);
  result JSON;
BEGIN
  WITH ds AS (
    SELECT d.*, v.name AS vendor, p.po_number, p.status AS po_status, p.currency AS po_currency,
      (SELECT coalesce(sum(l.quantity * l.sale_unit), 0) FROM inventory.drop_ship_lines l WHERE l.drop_ship_id = d.id) AS sale_ordered,
      (SELECT coalesce(sum(l.quantity * l.unit_cost), 0) FROM inventory.drop_ship_lines l WHERE l.drop_ship_id = d.id) AS cost_ordered,
      (SELECT coalesce(sum(l.shipped_qty * l.sale_unit), 0) FROM inventory.drop_ship_lines l WHERE l.drop_ship_id = d.id) AS sale_shipped,
      (SELECT coalesce(sum(l.shipped_qty * l.unit_cost), 0) FROM inventory.drop_ship_lines l WHERE l.drop_ship_id = d.id) AS cost_shipped
    FROM inventory.drop_ships d
    JOIN accounting.vendors v ON v.id = d.vendor_id
    LEFT JOIN accounting.purchase_orders p ON p.id = d.po_id
    WHERE d.tenant_id = p_tenant
  ),
  q AS (SELECT * FROM inventory.drop_ship_order_lines_all(p_tenant) WHERE rule_vendor IS NOT NULL AND open_qty > 0)
  SELECT json_build_object(
    'role', my,
    'can_manage', my IN ('owner', 'admin'),
    'base_currency', accounting.base_currency(p_tenant),
    'stats', json_build_object(
      'waiting_lines', (SELECT count(*) FROM q),
      'waiting_value', (SELECT coalesce(sum(open_qty * sale_unit), 0) FROM q),
      'po_to_approve', (SELECT count(*) FROM ds WHERE status = 'draft'),
      'with_supplier', (SELECT count(*) FROM ds WHERE status IN ('sent', 'confirmed')),
      'in_transit', (SELECT count(*) FROM ds WHERE status = 'shipped'),
      'delivered_30d', (SELECT count(*) FROM ds WHERE status = 'delivered' AND delivered_on >= current_date - 30),
      'late', (SELECT count(*) FROM ds WHERE status IN ('sent', 'confirmed') AND promised_on < current_date),
      'margin_90d', (SELECT coalesce(json_agg(json_build_object('currency', currency, 'sale', sale, 'cost', cost, 'margin', sale - cost,
          'pct', round((sale - cost) / nullif(sale, 0) * 100, 1))), '[]'::json)
        FROM (SELECT currency, sum(sale_shipped) AS sale, sum(cost_shipped) AS cost FROM ds
          WHERE status IN ('shipped', 'delivered') AND shipped_on >= current_date - 90 GROUP BY currency) m)
    ),
    'queue', coalesce((SELECT json_agg(json_build_object('source', q.source, 'order_id', q.order_id, 'order', q.order_label, 'order_date', q.order_date,
        'customer', q.customer, 'currency', q.currency, 'order_line', q.order_line, 'item_id', q.item_id, 'sku', q.sku, 'description', q.description,
        'ordered', q.ordered, 'open_qty', q.open_qty, 'sale_unit', q.sale_unit, 'stock_taken', q.stock_taken, 'vendor_id', q.rule_vendor,
        'vendor', v.name, 'rule_level', q.rule_level, 'unit_cost', coalesce(q.rule_cost, q.avg_cost, 0))
        ORDER BY q.order_date, q.order_label, q.order_line)
      FROM q JOIN accounting.vendors v ON v.id = q.rule_vendor), '[]'::json),
    'drop_ships', coalesce((SELECT json_agg(json_build_object('id', d.id, 'number', inventory.ds_ref(d.number), 'source', d.source,
        'order_id', coalesce(d.revenue_order_id, d.shop_order_id),
        'order', CASE WHEN d.source = 'revenue' THEN (SELECT 'SO-' || lpad(o.number::text, 4, '0') FROM revenue.orders o WHERE o.id = d.revenue_order_id)
          ELSE (SELECT 'Shop #' || o.number FROM commerce.orders o WHERE o.id = d.shop_order_id) END,
        'order_status', CASE WHEN d.source = 'revenue' THEN (SELECT o.status FROM revenue.orders o WHERE o.id = d.revenue_order_id)
          ELSE (SELECT o.status FROM commerce.orders o WHERE o.id = d.shop_order_id) END,
        'vendor_id', d.vendor_id, 'vendor', d.vendor, 'po_id', d.po_id, 'po_number', d.po_number, 'po_status', d.po_status,
        'status', d.status, 'currency', d.currency, 'ship_to_name', d.ship_to_name, 'ship_to_address', d.ship_to_address,
        'ship_to_phone', d.ship_to_phone, 'ship_to_email', d.ship_to_email, 'supplier_ref', d.supplier_ref, 'promised_on', d.promised_on,
        'late', d.status IN ('sent', 'confirmed') AND d.promised_on < current_date,
        'confirmed_at', d.confirmed_at, 'sent_at', d.sent_at, 'shipped_on', d.shipped_on, 'carrier', d.carrier, 'tracking_number', d.tracking_number,
        'delivered_on', d.delivered_on, 'received_by', d.received_by, 'notes', d.notes, 'cancel_reason', d.cancel_reason,
        'delivery_id', d.delivery_id,
        'delivery_number', (SELECT revenue.dn_ref(x.number) FROM revenue.deliveries x WHERE x.id = d.delivery_id),
        'invoice_id', CASE WHEN d.source = 'revenue' THEN (SELECT x.invoice_id FROM revenue.deliveries x WHERE x.id = d.delivery_id)
          ELSE (SELECT o.invoice_id FROM commerce.orders o WHERE o.id = d.shop_order_id) END,
        'created_by', procure.user_name(d.created_by), 'created_at', d.created_at,
        'sale', CASE WHEN d.status IN ('shipped', 'delivered') THEN d.sale_shipped ELSE d.sale_ordered END,
        'cost', CASE WHEN d.status IN ('shipped', 'delivered') THEN d.cost_shipped ELSE d.cost_ordered END,
        'margin', CASE WHEN d.status IN ('shipped', 'delivered') THEN d.sale_shipped - d.cost_shipped ELSE d.sale_ordered - d.cost_ordered END,
        'lines', (SELECT coalesce(json_agg(json_build_object('id', l.id, 'order_line', l.order_line, 'description', l.description, 'quantity', l.quantity,
            'shipped_qty', l.shipped_qty, 'sale_unit', l.sale_unit, 'unit_cost', l.unit_cost, 'sku', i.sku) ORDER BY l.po_line), '[]'::json)
          FROM inventory.drop_ship_lines l LEFT JOIN inventory.items i ON i.id = l.item_id WHERE l.drop_ship_id = d.id),
        'bills', (SELECT coalesce(json_agg(json_build_object('id', b.id, 'number', b.bill_number, 'status', b.status, 'amount', b.amount,
            'released', h.bill_id IS NOT NULL AND h.lines_hash = md5(b.line_items::text)) ORDER BY b.created_at), '[]'::json)
          FROM accounting.bills b LEFT JOIN procure.bill_holds h ON h.bill_id = b.id WHERE b.po_id = d.po_id AND b.status <> 'void'),
        'match', (SELECT coalesce(json_agg(row_to_json(m)), '[]'::json)
          FROM inventory.drop_ship_bill_rows(p_tenant, d.id,
            (SELECT b.id FROM accounting.bills b WHERE b.po_id = d.po_id AND b.status = 'draft' ORDER BY b.created_at DESC LIMIT 1),
            (SELECT b.line_items FROM accounting.bills b WHERE b.po_id = d.po_id AND b.status = 'draft' ORDER BY b.created_at DESC LIMIT 1)) m)
      ) ORDER BY (d.status IN ('delivered', 'cancelled')), d.created_at DESC)
      FROM ds d), '[]'::json),
    'rules', coalesce((SELECT json_agg(json_build_object('id', r.id, 'item_id', r.item_id, 'item', i.name, 'sku', i.sku, 'vendor_id', r.vendor_id,
        'vendor', v.name, 'unit_cost', r.unit_cost, 'lead_days', r.lead_days, 'active', r.active, 'notes', r.notes,
        'items_covered', CASE WHEN r.item_id IS NULL THEN (SELECT count(*) FROM inventory.items x WHERE x.tenant_id = p_tenant AND x.vendor_id = r.vendor_id) END)
        ORDER BY (r.item_id IS NULL), v.name, i.name)
      FROM inventory.drop_ship_rules r JOIN accounting.vendors v ON v.id = r.vendor_id LEFT JOIN inventory.items i ON i.id = r.item_id
      WHERE r.tenant_id = p_tenant), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND v.is_active), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'avg_cost', i.avg_cost, 'vendor_id', i.vendor_id) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json),
    'open_orders', coalesce((SELECT json_agg(json_build_object('source', x.source, 'order_id', x.order_id, 'order', x.order_label, 'customer', x.customer,
        'currency', x.currency) ORDER BY x.order_date DESC)
      FROM (SELECT DISTINCT source, order_id, order_label, customer, currency, order_date FROM inventory.drop_ship_order_lines_all(p_tenant) WHERE open_qty > 0) x), '[]'::json),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

-- Lines of one sales order, for drop shipping a line that has no rule
CREATE OR REPLACE FUNCTION inventory.drop_ship_order_lines(p_tenant UUID, p_source TEXT, p_order UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('order_line', a.order_line, 'item_id', a.item_id, 'sku', a.sku, 'description', a.description,
      'ordered', a.ordered, 'open_qty', a.open_qty, 'sale_unit', a.sale_unit, 'stock_taken', a.stock_taken, 'vendor_id', a.rule_vendor,
      'unit_cost', coalesce(a.rule_cost, a.avg_cost, 0), 'currency', a.currency) ORDER BY a.order_line)
    FROM inventory.drop_ship_order_lines_all(p_tenant) a WHERE a.source = p_source AND a.order_id = p_order), '[]'::json);
END;
$$;

-- Settings ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.drop_ship_save_rule(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := CASE WHEN procure.is_uuid(p_data->>'id') THEN (p_data->>'id')::uuid END;
  v_item UUID := CASE WHEN procure.is_uuid(p_data->>'item_id') THEN (p_data->>'item_id')::uuid END;
  v_vendor UUID := CASE WHEN procure.is_uuid(p_data->>'vendor_id') THEN (p_data->>'vendor_id')::uuid END;
  v_cost NUMERIC := nullif(p_data->>'unit_cost', '')::numeric;
  v_lead INT := nullif(p_data->>'lead_days', '')::int;
  v_notes TEXT := nullif(btrim(coalesce(p_data->>'notes', '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the supplier who ships it';
  END IF;
  IF coalesce(p_data->>'item_id', '') <> '' AND (v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF v_cost IS NOT NULL AND v_cost < 0 THEN RAISE EXCEPTION 'The supplier price can''t be negative'; END IF;
  IF v_lead IS NOT NULL AND (v_lead < 0 OR v_lead > 365) THEN RAISE EXCEPTION 'Lead time is between 0 and 365 days'; END IF;
  IF char_length(v_notes) > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;
  IF EXISTS (SELECT 1 FROM inventory.drop_ship_rules r WHERE r.tenant_id = p_tenant AND r.id IS DISTINCT FROM v_id
      AND ((v_item IS NOT NULL AND r.item_id = v_item) OR (v_item IS NULL AND r.item_id IS NULL AND r.vendor_id = v_vendor))) THEN
    RAISE EXCEPTION '%', CASE WHEN v_item IS NULL THEN 'This supplier already has a drop-ship setting' ELSE 'This item already has a drop-ship setting' END;
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO inventory.drop_ship_rules (tenant_id, item_id, vendor_id, unit_cost, lead_days, active, notes, created_by)
      VALUES (p_tenant, v_item, v_vendor, v_cost, v_lead, coalesce((p_data->>'active')::boolean, true), v_notes, auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE inventory.drop_ship_rules SET item_id = v_item, vendor_id = v_vendor, unit_cost = v_cost, lead_days = v_lead,
        active = coalesce((p_data->>'active')::boolean, active), notes = v_notes, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.drop_ship_delete_rule(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM inventory.drop_ship_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- The cycle --------------------------------------------------------------------------------------------

-- p_data: { source: 'revenue'|'shop', order_id, vendor_id, lines: [{ order_line, quantity, unit_cost }],
--   expected_date, exchange_rate, notes, ship_to: { name, address, phone, email } }
CREATE OR REPLACE FUNCTION inventory.drop_ship_create(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_source TEXT := p_data->>'source';
  v_order UUID := CASE WHEN procure.is_uuid(p_data->>'order_id') THEN (p_data->>'order_id')::uuid END;
  v_vendor UUID := CASE WHEN procure.is_uuid(p_data->>'vendor_id') THEN (p_data->>'vendor_id')::uuid END;
  v_cogs UUID := accounting.account_by_code(p_tenant, '5000');
  ro revenue.orders;
  so commerce.orders;
  cust accounting.customers;
  v_label TEXT;
  v_currency TEXT;
  v_name TEXT;
  v_address TEXT;
  v_phone TEXT;
  v_email TEXT;
  v_next INT;
  v_ds UUID;
  v_ref TEXT;
  v_po UUID;
  v_po_lines JSONB := '[]'::jsonb;
  v_n INT := 0;
  want RECORD;
  v_qty NUMERIC;
  v_cost NUMERIC;
  v_desc TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_source NOT IN ('revenue', 'shop') OR v_order IS NULL THEN RAISE EXCEPTION 'Choose the sales order'; END IF;
  IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the supplier who ships it';
  END IF;
  IF v_cogs IS NULL THEN RAISE EXCEPTION 'Add account 5000 Cost of goods sold to your chart of accounts first'; END IF;
  IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'lines') = 0 THEN
    RAISE EXCEPTION 'Choose at least one line to drop ship';
  END IF;
  IF char_length(p_data->>'notes') > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;

  IF v_source = 'revenue' THEN
    SELECT * INTO ro FROM revenue.orders WHERE id = v_order AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
    IF ro.status <> 'open' THEN RAISE EXCEPTION 'Only open orders can be drop shipped. This one is %', ro.status; END IF;
    SELECT * INTO cust FROM accounting.customers WHERE id = ro.customer_id;
    v_label := 'SO-' || lpad(ro.number::text, 4, '0');
    v_currency := ro.currency;
    v_name := cust.name; v_address := cust.address; v_phone := cust.phone; v_email := cust.email;
  ELSE
    SELECT * INTO so FROM commerce.orders WHERE id = v_order AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
    IF so.channel <> 'online' THEN RAISE EXCEPTION 'Till sales are handed over at the counter, so they can''t be drop shipped'; END IF;
    IF so.status NOT IN ('new', 'paid', 'packed') THEN RAISE EXCEPTION 'This shop order is already %', so.status; END IF;
    v_label := 'Shop #' || so.number;
    v_currency := so.currency;
    v_name := so.customer_name;
    v_address := concat_ws(', ', nullif(so.address_line1, ''), nullif(so.address_line2, ''), nullif(so.city, ''), nullif(so.postcode, ''), nullif(so.country, ''));
    v_phone := so.phone; v_email := so.email;
  END IF;

  -- The ship-to can be corrected on the way in
  IF jsonb_typeof(p_data->'ship_to') = 'object' THEN
    v_name := coalesce(nullif(btrim(p_data->'ship_to'->>'name'), ''), v_name);
    v_address := coalesce(nullif(btrim(p_data->'ship_to'->>'address'), ''), v_address);
    v_phone := coalesce(nullif(btrim(p_data->'ship_to'->>'phone'), ''), v_phone);
    v_email := coalesce(nullif(btrim(p_data->'ship_to'->>'email'), ''), v_email);
  END IF;
  IF coalesce(btrim(v_name), '') = '' THEN RAISE EXCEPTION 'Enter who it ships to'; END IF;
  IF coalesce(btrim(v_address), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s delivery address'; END IF;
  IF char_length(v_name) > 200 OR char_length(v_address) > 600 OR char_length(v_phone) > 40 OR char_length(v_email) > 254 THEN
    RAISE EXCEPTION 'Keep the ship-to details shorter';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8480));
  SELECT coalesce(max(number), 0) + 1 INTO v_next FROM inventory.drop_ships WHERE tenant_id = p_tenant;
  v_ref := inventory.ds_ref(v_next);
  INSERT INTO inventory.drop_ships (tenant_id, number, source, revenue_order_id, shop_order_id, vendor_id, currency,
      ship_to_name, ship_to_address, ship_to_phone, ship_to_email, notes, created_by)
    VALUES (p_tenant, v_next, v_source, CASE WHEN v_source = 'revenue' THEN v_order END, CASE WHEN v_source = 'shop' THEN v_order END,
      v_vendor, v_currency, btrim(v_name), btrim(v_address), nullif(btrim(coalesce(v_phone, '')), ''), nullif(btrim(coalesce(v_email, '')), ''),
      nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO v_ds;

  FOR want IN
    SELECT a.*, l.value AS req
    FROM jsonb_array_elements(p_data->'lines') l
    LEFT JOIN inventory.drop_ship_order_lines_all(p_tenant) a
      ON a.source = v_source AND a.order_id = v_order AND a.order_line = (l.value->>'order_line')::int
    ORDER BY (l.value->>'order_line')::int
  LOOP
    IF want.order_line IS NULL THEN RAISE EXCEPTION 'That line is not on %', v_label; END IF;
    IF want.open_qty <= 0 THEN RAISE EXCEPTION 'Nothing is left to send on %. It is already on a drop ship or delivered.', want.description; END IF;
    v_qty := coalesce(nullif(want.req->>'quantity', '')::numeric, want.open_qty);
    v_cost := coalesce(nullif(want.req->>'unit_cost', '')::numeric, want.rule_cost, want.avg_cost, 0);
    IF v_qty <= 0 THEN RAISE EXCEPTION 'Enter a quantity for %', want.description; END IF;
    IF v_qty > want.open_qty THEN
      RAISE EXCEPTION 'Only % of % is still waiting to be sent', procure.num(want.open_qty), want.description;
    END IF;
    IF want.stock_taken THEN
      RAISE EXCEPTION '% already left stock with the shop invoice, so it can''t also be drop shipped', want.description;
    END IF;
    IF v_cost < 0 THEN RAISE EXCEPTION 'The supplier price can''t be negative'; END IF;
    v_n := v_n + 1;
    v_desc := left(want.description, 240) || ' (drop ship ' || v_ref || ')';
    INSERT INTO inventory.drop_ship_lines (tenant_id, drop_ship_id, order_line, po_line, item_id, description, po_description, quantity,
        sale_unit, unit_cost)
      VALUES (p_tenant, v_ds, want.order_line, v_n, want.item_id, left(want.description, 300), v_desc, v_qty, want.sale_unit, v_cost);
    -- No item_id on the PO line: it is not stock, it is cost of sales
    v_po_lines := v_po_lines || jsonb_build_object('description', v_desc, 'account_id', v_cogs, 'quantity', v_qty, 'unit_price', v_cost);
  END LOOP;

  v_po := accounting.save_purchase_order(p_tenant, NULL, v_vendor, current_date,
    coalesce(nullif(p_data->>'expected_date', '')::date,
      current_date + (SELECT max(r.lead_days) FROM inventory.drop_ship_lines l
        CROSS JOIN LATERAL inventory.drop_ship_rule_for(p_tenant, l.item_id) r WHERE l.drop_ship_id = v_ds)),
    v_currency, nullif(p_data->>'exchange_rate', '')::numeric, v_po_lines,
    left('Drop ship ' || v_ref || ' for ' || v_label || '. Deliver direct to the customer: ' || btrim(v_name) || ', ' || btrim(v_address)
      || coalesce(', tel ' || nullif(btrim(coalesce(v_phone, '')), ''), '') || '. Do not deliver to our warehouse.', 2000));
  PERFORM accounting.submit_purchase_order(p_tenant, v_po);
  UPDATE inventory.drop_ships SET po_id = v_po WHERE id = v_ds;

  RETURN json_build_object('id', v_ds, 'number', v_ref, 'po_id', v_po,
    'po_number', (SELECT po_number FROM accounting.purchase_orders WHERE id = v_po));
END;
$$;

CREATE OR REPLACE FUNCTION inventory.drop_ship_mark_sent(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d inventory.drop_ships; v_po TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'This drop ship was already sent'; END IF;
  SELECT status INTO v_po FROM accounting.purchase_orders WHERE id = d.po_id;
  IF v_po IS NULL OR v_po NOT IN ('approved', 'billed') THEN
    RAISE EXCEPTION 'The purchase order needs approval before it goes to the supplier';
  END IF;
  UPDATE inventory.drop_ships SET status = 'sent', sent_at = now(), updated_at = now() WHERE id = d.id;
END;
$$;

-- p_data: { supplier_ref, promised_on, note }
CREATE OR REPLACE FUNCTION inventory.drop_ship_confirm(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d inventory.drop_ships; v_date DATE := nullif(p_data->>'promised_on', '')::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status NOT IN ('sent', 'confirmed') THEN RAISE EXCEPTION 'Send the purchase order to the supplier first'; END IF;
  IF char_length(p_data->>'supplier_ref') > 100 OR char_length(p_data->>'note') > 500 THEN RAISE EXCEPTION 'Keep the reference and note short'; END IF;
  IF v_date IS NOT NULL AND v_date < current_date - 30 THEN RAISE EXCEPTION 'Choose the date the supplier promised'; END IF;
  UPDATE inventory.drop_ships SET status = 'confirmed', confirmed_at = now(), promised_on = v_date,
      supplier_ref = nullif(btrim(coalesce(p_data->>'supplier_ref', '')), ''), updated_at = now()
    WHERE id = d.id;
  -- The PO keeps the same supplier confirmation the supplier portal records
  UPDATE accounting.purchase_orders SET supplier_confirmed_at = now(), supplier_promised_date = v_date,
      supplier_note = coalesce(nullif(btrim(coalesce(p_data->>'note', '')), ''), supplier_note)
    WHERE id = d.po_id;
END;
$$;

-- p_data: { shipped_on, carrier, tracking_number, lines: [{ id, shipped_qty }] } (lines left out ship in full)
CREATE OR REPLACE FUNCTION inventory.drop_ship_ship(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d inventory.drop_ships;
  ro revenue.orders;
  so commerce.orders;
  v_date DATE := coalesce(nullif(p_data->>'shipped_on', '')::date, current_date);
  v_carrier TEXT := nullif(btrim(coalesce(p_data->>'carrier', '')), '');
  v_track TEXT := nullif(btrim(coalesce(p_data->>'tracking_number', '')), '');
  ln RECORD;
  v_qty NUMERIC;
  v_next INT;
  v_dn UUID;
  v_total NUMERIC := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status NOT IN ('sent', 'confirmed') THEN
    RAISE EXCEPTION '%', CASE WHEN d.status = 'draft' THEN 'Send the purchase order to the supplier first' ELSE 'This drop ship is already ' || d.status END;
  END IF;
  IF v_carrier IS NULL THEN RAISE EXCEPTION 'Enter the carrier'; END IF;
  IF v_track IS NULL THEN RAISE EXCEPTION 'Enter the tracking number'; END IF;
  IF char_length(v_carrier) > 80 OR char_length(v_track) > 100 THEN RAISE EXCEPTION 'Keep the carrier and tracking number short'; END IF;
  IF v_date > current_date + 1 OR v_date < d.created_at::date - 1 THEN RAISE EXCEPTION 'Choose the day the supplier shipped it'; END IF;

  FOR ln IN SELECT * FROM inventory.drop_ship_lines WHERE drop_ship_id = d.id ORDER BY po_line LOOP
    SELECT nullif(x->>'shipped_qty', '')::numeric INTO v_qty FROM jsonb_array_elements(coalesce(p_data->'lines', '[]'::jsonb)) x WHERE x->>'id' = ln.id::text;
    v_qty := coalesce(v_qty, ln.quantity);
    IF v_qty < 0 OR v_qty > ln.quantity THEN RAISE EXCEPTION 'Shipped for % is between 0 and %', ln.description, procure.num(ln.quantity); END IF;
    UPDATE inventory.drop_ship_lines SET shipped_qty = v_qty WHERE id = ln.id;
    v_total := v_total + v_qty;
  END LOOP;
  IF v_total = 0 THEN RAISE EXCEPTION 'Enter what the supplier shipped'; END IF;

  IF d.source = 'revenue' THEN
    SELECT * INTO ro FROM revenue.orders WHERE id = d.revenue_order_id FOR UPDATE;
    IF ro.status = 'cancelled' THEN RAISE EXCEPTION 'The sales order was cancelled'; END IF;
    -- A delivered delivery note with no stock lines: Fulfilment shows it delivered and it invoices as usual
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7001));
    SELECT coalesce(max(number), 0) + 1 INTO v_next FROM revenue.deliveries WHERE tenant_id = p_tenant;
    INSERT INTO revenue.deliveries (tenant_id, number, order_id, status, location_id, delivered_on, delivered_at, carrier, tracking_number,
        notes, stock_cost, created_by)
      VALUES (p_tenant, v_next, ro.id, 'delivered', NULL, v_date, now(), v_carrier, v_track,
        'Drop shipped by the supplier on ' || inventory.ds_ref(d.number) || '. No stock moved.', 0, auth.uid())
      RETURNING id INTO v_dn;
    INSERT INTO revenue.delivery_lines (tenant_id, delivery_id, line_no, item_id, description, quantity, unit_price, tax_rate_id, cost)
      SELECT p_tenant, v_dn, f.line_no, NULL, f.description, l.shipped_qty, coalesce(f.unit_price, 0), f.tax_rate_id, 0
      FROM inventory.drop_ship_lines l JOIN revenue.fulfil_lines(ro) f ON f.line_no = l.order_line
      WHERE l.drop_ship_id = d.id AND l.shipped_qty > 0;
  ELSE
    SELECT * INTO so FROM commerce.orders WHERE id = d.shop_order_id FOR UPDATE;
    IF so.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'The shop order was %', so.status; END IF;
    IF so.status IN ('new', 'paid', 'packed') THEN
      PERFORM commerce.set_order_status(p_tenant, so.id, 'shipped', left(v_carrier || ' ' || v_track, 200));
    END IF;
  END IF;

  UPDATE inventory.drop_ships SET status = 'shipped', shipped_on = v_date, carrier = v_carrier, tracking_number = v_track,
      delivery_id = v_dn, updated_at = now()
    WHERE id = d.id;
  RETURN json_build_object('status', 'shipped', 'delivery_id', v_dn, 'delivery_number', CASE WHEN v_dn IS NOT NULL THEN revenue.dn_ref(v_next) END);
END;
$$;

-- p_data: { delivered_on, received_by }
CREATE OR REPLACE FUNCTION inventory.drop_ship_deliver(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d inventory.drop_ships; v_date DATE := coalesce(nullif(p_data->>'delivered_on', '')::date, current_date);
  v_by TEXT := nullif(btrim(coalesce(p_data->>'received_by', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'shipped' THEN RAISE EXCEPTION 'Only a shipped drop ship can be marked delivered'; END IF;
  IF v_date < d.shipped_on OR v_date > current_date + 1 THEN RAISE EXCEPTION 'Choose the day it was delivered'; END IF;
  IF char_length(v_by) > 120 THEN RAISE EXCEPTION 'Keep the name under 120 characters'; END IF;
  UPDATE inventory.drop_ships SET status = 'delivered', delivered_on = v_date, received_by = v_by, updated_at = now() WHERE id = d.id;
  IF d.delivery_id IS NOT NULL THEN
    UPDATE revenue.deliveries SET delivered_on = v_date, received_by = coalesce(v_by, received_by) WHERE id = d.delivery_id;
  END IF;
END;
$$;

-- Bill the supplier for what they shipped, through the existing accounting.bill_purchase_order
CREATE OR REPLACE FUNCTION inventory.drop_ship_bill(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d inventory.drop_ships; v_bill UUID; v_lines JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status NOT IN ('shipped', 'delivered') THEN RAISE EXCEPTION 'Bill it once the supplier has shipped it'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.purchase_orders WHERE id = d.po_id AND status = 'approved') THEN
    RAISE EXCEPTION 'This purchase order is already billed. Open it under Accounting, Bills.';
  END IF;
  v_bill := accounting.bill_purchase_order(p_tenant, d.po_id);
  -- Short shipments: bill only what went
  IF EXISTS (SELECT 1 FROM inventory.drop_ship_lines WHERE drop_ship_id = d.id AND shipped_qty < quantity) THEN
    SELECT jsonb_agg(CASE WHEN l.id IS NULL THEN b ELSE b || jsonb_build_object('amount', round(l.shipped_qty * l.unit_cost, 2)) END ORDER BY n)
      INTO v_lines
      FROM accounting.bills x CROSS JOIN LATERAL jsonb_array_elements(x.line_items) WITH ORDINALITY y(b, n)
      LEFT JOIN inventory.drop_ship_lines l ON l.drop_ship_id = d.id AND lower(btrim(l.po_description)) = lower(btrim(b->>'description'))
      WHERE x.id = v_bill;
    SELECT jsonb_agg(b) INTO v_lines FROM jsonb_array_elements(v_lines) b WHERE (b->>'amount')::numeric > 0;
    UPDATE accounting.bills SET line_items = v_lines WHERE id = v_bill;
  END IF;
  RETURN json_build_object('bill_id', v_bill, 'bill_number', (SELECT bill_number FROM accounting.bills WHERE id = v_bill));
END;
$$;

-- Release a drop-ship bill that bills more than was shipped (same release as the three-way match)
CREATE OR REPLACE FUNCTION inventory.drop_ship_release_bill(p_tenant UUID, p_bill UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.bills b JOIN inventory.drop_ships d ON d.po_id = b.po_id
      WHERE b.id = p_bill AND b.tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  PERFORM procure.release_bill(p_tenant, p_bill, p_note);
END;
$$;

CREATE OR REPLACE FUNCTION inventory.drop_ship_cancel(p_tenant UUID, p_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d inventory.drop_ships; po accounting.purchase_orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status IN ('shipped', 'delivered') THEN RAISE EXCEPTION 'It has shipped already. Raise a customer return instead.'; END IF;
  IF d.status = 'cancelled' THEN RAISE EXCEPTION 'This drop ship is already cancelled'; END IF;
  IF btrim(coalesce(p_reason, '')) = '' THEN RAISE EXCEPTION 'Say why it is cancelled'; END IF;
  IF char_length(p_reason) > 300 THEN RAISE EXCEPTION 'Keep the reason under 300 characters'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = d.po_id FOR UPDATE;
  IF FOUND THEN
    IF po.status = 'billed' THEN RAISE EXCEPTION 'The supplier has billed this order. Void the bill first.'; END IF;
    IF po.status = 'pending' THEN
      PERFORM accounting.decide_purchase_order(p_tenant, po.id, false, 'Drop ship cancelled: ' || btrim(p_reason));
    END IF;
    IF po.status IN ('draft', 'pending', 'rejected') THEN
      UPDATE inventory.drop_ships SET po_id = NULL WHERE id = d.id;
      PERFORM accounting.delete_purchase_order(p_tenant, po.id);
    END IF;
  END IF;
  UPDATE inventory.drop_ships SET status = 'cancelled', cancel_reason = btrim(p_reason), updated_at = now() WHERE id = d.id;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.drop_ship_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant AND status = 'cancelled';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a cancelled drop ship can be deleted'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION inventory.drop_ship_overview(UUID), inventory.drop_ship_order_lines(UUID, TEXT, UUID),
  inventory.drop_ship_save_rule(UUID, JSONB), inventory.drop_ship_delete_rule(UUID, UUID), inventory.drop_ship_create(UUID, JSONB),
  inventory.drop_ship_mark_sent(UUID, UUID), inventory.drop_ship_confirm(UUID, UUID, JSONB), inventory.drop_ship_ship(UUID, UUID, JSONB),
  inventory.drop_ship_deliver(UUID, UUID, JSONB), inventory.drop_ship_bill(UUID, UUID), inventory.drop_ship_release_bill(UUID, UUID, TEXT),
  inventory.drop_ship_cancel(UUID, UUID, TEXT), inventory.drop_ship_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.drop_ship_overview(UUID), inventory.drop_ship_order_lines(UUID, TEXT, UUID),
  inventory.drop_ship_save_rule(UUID, JSONB), inventory.drop_ship_delete_rule(UUID, UUID), inventory.drop_ship_create(UUID, JSONB),
  inventory.drop_ship_mark_sent(UUID, UUID), inventory.drop_ship_confirm(UUID, UUID, JSONB), inventory.drop_ship_ship(UUID, UUID, JSONB),
  inventory.drop_ship_deliver(UUID, UUID, JSONB), inventory.drop_ship_bill(UUID, UUID), inventory.drop_ship_release_bill(UUID, UUID, TEXT),
  inventory.drop_ship_cancel(UUID, UUID, TEXT), inventory.drop_ship_delete(UUID, UUID) TO authenticated;
