-- 893: units of measure (buy by the case, stock and sell by the unit) and committed vs available stock.
--
-- Units of measure
-- * inventory.items.unit stays the base (stock) unit. Stock, costs and every movement stay in base units.
-- * inventory.item_units: optional alternate units per item with a factor in base units ("case" = 12). Items with no
--   rows behave exactly as before (one unit, factor 1).
-- * Lines on purchase orders, invoices, quotes and sales orders may carry "uom" (the unit the person picked) with
--   quantity and unit_price in that unit. A BEFORE trigger (a_0_uom_lines, fires before every other BEFORE trigger)
--   converts the line to base units and keeps what was typed for display:
--     in:  { item_id, uom: 'case', quantity: 2, unit_price: 10 }
--     out: { item_id, quantity: 24, unit_price: 0.8333333333, uom: 'case', uom_factor: 12, uom_quantity: 2, uom_price: 10 }
--   The line total is unchanged, so totals, tax, GRNI, bills, three-way match and stock costing all keep working in
--   base units without any change. Saving a converted line again leaves it alone; if its base quantity was edited
--   since, the display fields are dropped and the base quantity wins.
-- * Goods in: procure.receive accepts an optional "unit" per line. The quantity and rejected count are multiplied by
--   the PO line's own factor (when the unit matches the one ordered in) or the item's unit factor, so receiving
--   2 cases of 12 puts 24 on the shelf at the PO's base cost. procure.po_lines_json now also returns uom and uom_factor.
-- * inventory.convert_lines(p_tenant, p_lines): the same conversion as an RPC for pages that want a preview.
--
-- Committed vs available
-- * No reservation table: committed stock is worked out from the orders themselves, so it can never drift.
--   inventory.committed_lines(p_tenant) is the one place that says what is promised:
--     - revenue sales orders with status 'open': ordered - delivered - drop shipped, per stock line. Picking notes
--       still count as committed (the stock has not moved yet). Delivery (confirm_delivery), invoicing
--       (invoice_order sets 'invoiced') and cancel_order release it with no extra code.
--     - shop orders: checkout already takes the stock when it issues the invoice (migration 855, accounting.sync_invoice_stock,
--       click and collect from the store's location), so a shop order only counts while its invoice is still a
--       draft and no stock has moved for it. Cancel and refund keep putting stock back exactly as before.
--   Available = on hand - committed.
-- * inventory.stock_settings.short_orders: 'warn' (default) or 'block'. revenue.order_from_quote (quote accepted ->
--   sales order) now calls inventory.enforce_order_stock, which refuses the order only in block mode.
--   inventory.check_order_stock returns the shortfall for any lines so pages can warn first.
-- * Bundles (873) were not live when this was written. If bundle lines get their own item_id on sales orders,
--   committed counts the bundle item; 873 can add its components to committed_lines later.
--
-- Shop checkout belongs to builder 873, so it is not touched here. Follow-up for 873: call
-- PERFORM inventory.enforce_order_stock(v_tenant, <lines with item_id and quantity>, NULL) before the invoice is issued.

-- Tables ------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS inventory.item_units (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (btrim(name) <> '' AND length(name) <= 20),
  factor NUMERIC(14, 6) NOT NULL CHECK (factor > 0 AND factor <= 1000000),
  buy_default BOOLEAN NOT NULL DEFAULT false,
  sell_default BOOLEAN NOT NULL DEFAULT false,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS item_units_name_uq ON inventory.item_units (item_id, lower(name));
CREATE UNIQUE INDEX IF NOT EXISTS item_units_buy_uq ON inventory.item_units (item_id) WHERE buy_default;
CREATE UNIQUE INDEX IF NOT EXISTS item_units_sell_uq ON inventory.item_units (item_id) WHERE sell_default;
CREATE INDEX IF NOT EXISTS item_units_tenant_idx ON inventory.item_units (tenant_id);
CREATE INDEX IF NOT EXISTS item_units_created_by_idx ON inventory.item_units (created_by);

CREATE TABLE IF NOT EXISTS inventory.stock_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  short_orders TEXT NOT NULL DEFAULT 'warn' CHECK (short_orders IN ('warn', 'block')),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS stock_settings_updated_by_idx ON inventory.stock_settings (updated_by);

ALTER TABLE inventory.item_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.stock_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON inventory.item_units, inventory.stock_settings FROM anon, authenticated;

-- Units helpers -----------------------------------------------------------------------------------------

-- How many base units one p_unit of the item is. 1 for the base unit or no unit; NULL when the item has no such unit.
CREATE OR REPLACE FUNCTION inventory.uom_factor(p_tenant UUID, p_item UUID, p_unit TEXT)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN nullif(btrim(coalesce(p_unit, '')), '') IS NULL OR lower(btrim(p_unit)) = lower(i.unit) THEN 1::numeric
    ELSE (SELECT u.factor FROM inventory.item_units u WHERE u.item_id = i.id AND lower(u.name) = lower(btrim(p_unit))) END
  FROM inventory.items i WHERE i.id = p_item AND i.tenant_id = p_tenant
$$;

-- Turns lines that carry "uom" into base units, keeping what was typed. Lines without "uom" are returned untouched.
CREATE OR REPLACE FUNCTION inventory.uom_normalise_lines(p_tenant UUID, p_lines JSONB)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  num CONSTANT TEXT := '^\s*[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)\s*$';
  l JSONB;
  result JSONB := '[]'::jsonb;
  it inventory.items;
  u TEXT;
  unit_name TEXT;
  f NUMERIC;
  q NUMERIC;
  pr NUMERIC;
  base_q NUMERIC;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR position('"uom' IN p_lines::text) = 0 THEN
    RETURN p_lines;
  END IF;
  FOR l IN SELECT x FROM jsonb_array_elements(p_lines) WITH ORDINALITY t(x, n) ORDER BY n LOOP
    IF jsonb_typeof(l) IS DISTINCT FROM 'object' OR NOT (l ? 'uom' OR l ? 'uom_quantity') THEN
      result := result || jsonb_build_array(l);
      CONTINUE;
    END IF;
    u := nullif(btrim(coalesce(l->>'uom', '')), '');

    -- Already converted: keep it, unless the base quantity was changed since (then the base quantity wins)
    IF l ? 'uom_quantity' THEN
      IF u IS NOT NULL AND coalesce(l->>'uom_quantity', '') ~ num AND coalesce(l->>'uom_factor', '') ~ num AND coalesce(l->>'quantity', '') ~ num
         AND (l->>'uom_quantity')::numeric * (l->>'uom_factor')::numeric = (l->>'quantity')::numeric THEN
        result := result || jsonb_build_array(l);
      ELSE
        result := result || jsonb_build_array(l - 'uom' - 'uom_factor' - 'uom_quantity' - 'uom_price');
      END IF;
      CONTINUE;
    END IF;

    -- No unit, a line that is not a stock item, or an unknown item (the caller reports that): nothing to convert
    IF u IS NULL OR NOT procure.is_uuid(l->>'item_id') THEN
      result := result || jsonb_build_array(l - 'uom' - 'uom_factor');
      CONTINUE;
    END IF;
    SELECT * INTO it FROM inventory.items WHERE id = (l->>'item_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      result := result || jsonb_build_array(l - 'uom' - 'uom_factor');
      CONTINUE;
    END IF;
    f := inventory.uom_factor(p_tenant, it.id, u);
    IF f IS NULL THEN
      RAISE EXCEPTION '% has no unit called "%". Add it on the item first.', it.name, u;
    END IF;
    IF f = 1 OR coalesce(l->>'quantity', '') !~ num OR coalesce(nullif(l->>'unit_price', ''), '0') !~ num THEN
      result := result || jsonb_build_array(l - 'uom' - 'uom_factor');
      CONTINUE;
    END IF;
    SELECT name INTO unit_name FROM inventory.item_units WHERE item_id = it.id AND lower(name) = lower(u);
    q := (l->>'quantity')::numeric;
    pr := coalesce(nullif(l->>'unit_price', '')::numeric, 0);
    base_q := q * f;
    IF base_q <> trunc(base_q) THEN
      RAISE EXCEPTION '% % of % is % %, which is not a whole number', trim_scale(q), coalesce(unit_name, u), it.name, trim_scale(base_q), it.unit;
    END IF;
    result := result || jsonb_build_array(l || jsonb_build_object(
      'quantity', trim_scale(base_q),
      'unit_price', trim_scale(round(pr / f, 10)),
      'uom', coalesce(unit_name, u),
      'uom_factor', trim_scale(f),
      'uom_quantity', trim_scale(q),
      'uom_price', pr));
  END LOOP;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION inventory.uom_lines_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NEW.line_items IS NOT NULL AND position('"uom' IN NEW.line_items::text) > 0 THEN
    NEW.line_items := inventory.uom_normalise_lines(NEW.tenant_id, NEW.line_items);
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS a_0_uom_lines ON accounting.purchase_orders;
CREATE TRIGGER a_0_uom_lines BEFORE INSERT OR UPDATE OF line_items ON accounting.purchase_orders
  FOR EACH ROW EXECUTE FUNCTION inventory.uom_lines_trigger();
DROP TRIGGER IF EXISTS a_0_uom_lines ON accounting.invoices;
CREATE TRIGGER a_0_uom_lines BEFORE INSERT OR UPDATE OF line_items ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION inventory.uom_lines_trigger();
DROP TRIGGER IF EXISTS a_0_uom_lines ON crm.quotes;
CREATE TRIGGER a_0_uom_lines BEFORE INSERT OR UPDATE OF line_items ON crm.quotes
  FOR EACH ROW EXECUTE FUNCTION inventory.uom_lines_trigger();
DROP TRIGGER IF EXISTS a_0_uom_lines ON revenue.orders;
CREATE TRIGGER a_0_uom_lines BEFORE INSERT OR UPDATE OF line_items ON revenue.orders
  FOR EACH ROW EXECUTE FUNCTION inventory.uom_lines_trigger();

-- Goods in: lines may say which unit they were counted in. Quantities come back in base units.
CREATE OR REPLACE FUNCTION inventory.uom_receipt_lines(p_tenant UUID, p_po accounting.purchase_orders, p_lines JSONB)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  num CONSTANT TEXT := '^\d{1,9}(\.\d{1,4})?$';
  x JSONB;
  ol JSONB;
  result JSONB := '[]'::jsonb;
  u TEXT;
  f NUMERIC;
  q NUMERIC;
  rj NUMERIC;
  it inventory.items;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR position('"unit"' IN p_lines::text) = 0 THEN
    RETURN p_lines;
  END IF;
  FOR x IN SELECT l FROM jsonb_array_elements(p_lines) WITH ORDINALITY t(l, n) ORDER BY n LOOP
    u := CASE WHEN jsonb_typeof(x) = 'object' THEN nullif(btrim(coalesce(x->>'unit', '')), '') END;
    IF u IS NULL OR coalesce(x->>'po_line', '') !~ '^\d{1,4}$' OR (x->>'po_line')::int NOT BETWEEN 1 AND jsonb_array_length(p_po.line_items) THEN
      result := result || jsonb_build_array(CASE WHEN jsonb_typeof(x) = 'object' THEN x - 'unit' ELSE x END);
      CONTINUE;
    END IF;
    ol := p_po.line_items->((x->>'po_line')::int - 1);
    IF NOT procure.is_uuid(ol->>'item_id') THEN
      result := result || jsonb_build_array(x - 'unit');
      CONTINUE;
    END IF;
    SELECT * INTO it FROM inventory.items WHERE id = (ol->>'item_id')::uuid AND tenant_id = p_tenant;
    -- The unit the order was placed in keeps the factor it had then, even if the item's unit changed later
    f := CASE WHEN lower(u) = lower(coalesce(ol->>'uom', '')) AND coalesce(ol->>'uom_factor', '') ~ '^[0-9]+(\.[0-9]+)?$'
      THEN (ol->>'uom_factor')::numeric ELSE inventory.uom_factor(p_tenant, it.id, u) END;
    IF f IS NULL THEN
      RAISE EXCEPTION '% has no unit called "%"', coalesce(it.name, ol->>'description'), u;
    END IF;
    IF coalesce(nullif(x->>'quantity', ''), '0') !~ num OR coalesce(nullif(x->>'rejected', ''), '0') !~ num THEN
      result := result || jsonb_build_array(x - 'unit');   -- procure.receive explains what is wrong
      CONTINUE;
    END IF;
    q := coalesce(nullif(x->>'quantity', ''), '0')::numeric * f;
    rj := coalesce(nullif(x->>'rejected', ''), '0')::numeric * f;
    IF q <> trunc(q) OR rj <> trunc(rj) THEN
      RAISE EXCEPTION '%: % % is % %, which is not a whole number', coalesce(it.name, ol->>'description'),
        trim_scale(coalesce(nullif(x->>'quantity', ''), '0')::numeric), u, trim_scale(q), it.unit;
    END IF;
    result := result || jsonb_build_array((x - 'unit') || jsonb_build_object(
      'quantity', trim_scale(q)::text, 'rejected', trim_scale(rj)::text,
      'unit_entered', u, 'quantity_entered', x->>'quantity'));
  END LOOP;
  RETURN result;
END $$;

-- Units RPCs ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.item_units_json(p_item UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(json_agg(json_build_object('id', u.id, 'name', u.name, 'factor', trim_scale(u.factor),
      'buy_default', u.buy_default, 'sell_default', u.sell_default) ORDER BY u.factor, u.name), '[]'::json)
  FROM inventory.item_units u WHERE u.item_id = p_item
$$;

-- One item's base unit and alternate units
CREATE OR REPLACE FUNCTION inventory.item_units(p_tenant UUID, p_item UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE it inventory.items;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  RETURN json_build_object('item_id', it.id, 'base', it.unit, 'units', inventory.item_units_json(it.id));
END $$;

-- For unit pickers on order lines: every item that has alternate units (or just the ones asked for)
CREATE OR REPLACE FUNCTION inventory.units_for_items(p_tenant UUID, p_items UUID[] DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'base', i.unit, 'units', inventory.item_units_json(i.id)))
    FROM inventory.items i
    WHERE i.tenant_id = p_tenant AND (p_items IS NULL OR i.id = ANY (p_items))
      AND EXISTS (SELECT 1 FROM inventory.item_units u WHERE u.item_id = i.id)), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION inventory.save_item_unit(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  it inventory.items;
  v_id UUID := CASE WHEN procure.is_uuid(p_data->>'id') THEN (p_data->>'id')::uuid END;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_factor NUMERIC;
  v_buy BOOLEAN := coalesce((p_data->>'buy_default')::boolean, false);
  v_sell BOOLEAN := coalesce((p_data->>'sell_default')::boolean, false);
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT procure.is_uuid(p_data->>'item_id') THEN RAISE EXCEPTION 'Item not found'; END IF;
  SELECT * INTO it FROM inventory.items WHERE id = (p_data->>'item_id')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Name the unit, for example case'; END IF;
  IF length(v_name) > 20 THEN RAISE EXCEPTION 'Keep the unit name under 20 characters'; END IF;
  IF lower(v_name) = lower(it.unit) THEN RAISE EXCEPTION '% is already counted in %', it.name, it.unit; END IF;
  IF coalesce(p_data->>'factor', '') !~ '^\s*\d{1,7}(\.\d{1,6})?\s*$' THEN
    RAISE EXCEPTION 'Enter how many % are in one %', it.unit, v_name;
  END IF;
  v_factor := (p_data->>'factor')::numeric;
  IF v_factor <= 0 OR v_factor > 1000000 THEN RAISE EXCEPTION 'Enter how many % are in one %', it.unit, v_name; END IF;
  IF v_factor = 1 THEN RAISE EXCEPTION 'One % is the same as one %, so it isn''t needed', v_name, it.unit; END IF;
  IF EXISTS (SELECT 1 FROM inventory.item_units WHERE item_id = it.id AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION '% already has a unit called %', it.name, v_name;
  END IF;

  IF v_buy THEN UPDATE inventory.item_units SET buy_default = false WHERE item_id = it.id AND buy_default AND id IS DISTINCT FROM v_id; END IF;
  IF v_sell THEN UPDATE inventory.item_units SET sell_default = false WHERE item_id = it.id AND sell_default AND id IS DISTINCT FROM v_id; END IF;

  IF v_id IS NULL THEN
    INSERT INTO inventory.item_units (tenant_id, item_id, name, factor, buy_default, sell_default, created_by)
      VALUES (p_tenant, it.id, v_name, v_factor, v_buy, v_sell, auth.uid())
      RETURNING id INTO saved;
  ELSE
    UPDATE inventory.item_units SET name = v_name, factor = v_factor, buy_default = v_buy, sell_default = v_sell, updated_at = now()
      WHERE id = v_id AND item_id = it.id AND tenant_id = p_tenant
      RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Unit not found'; END IF;
  END IF;
  RETURN json_build_object('id', saved, 'item_id', it.id, 'base', it.unit, 'units', inventory.item_units_json(it.id));
END $$;

-- Orders already placed keep the factor they were placed with, so removing a unit never changes them
CREATE OR REPLACE FUNCTION inventory.delete_item_unit(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_item UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM inventory.item_units WHERE id = p_id AND tenant_id = p_tenant RETURNING item_id INTO v_item;
  IF v_item IS NULL THEN RAISE EXCEPTION 'Unit not found'; END IF;
  RETURN json_build_object('item_id', v_item, 'units', inventory.item_units_json(v_item));
END $$;

-- The same conversion the order triggers do, for pages that want to show it before saving
CREATE OR REPLACE FUNCTION inventory.convert_lines(p_tenant UUID, p_lines JSONB)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN inventory.uom_normalise_lines(p_tenant, p_lines);
END $$;

-- Committed and available -----------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.stock_cfg(p_tenant UUID)
RETURNS inventory.stock_settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((SELECT s FROM inventory.stock_settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, 'warn', NULL, now())::inventory.stock_settings)
$$;

-- Every open promise of stock, one row per order and item, in base units
CREATE OR REPLACE FUNCTION inventory.committed_lines(p_tenant UUID)
RETURNS TABLE (item_id UUID, source TEXT, order_id UUID, ref TEXT, party TEXT, order_date DATE, quantity NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT f.item_id, 'sales_order', o.id, 'SO-' || lpad(o.number::text, 4, '0'), c.name, o.order_date,
    sum(f.ordered - f.delivered - coalesce(ds.q, 0))
  FROM revenue.orders o
  CROSS JOIN LATERAL revenue.fulfil_lines(o) f
  LEFT JOIN accounting.customers c ON c.id = o.customer_id
  LEFT JOIN LATERAL (
    SELECT sum(dl.quantity) AS q FROM inventory.drop_ship_lines dl JOIN inventory.drop_ships d ON d.id = dl.drop_ship_id
    WHERE d.revenue_order_id = o.id AND d.status <> 'cancelled' AND dl.order_line = f.line_no
  ) ds ON true
  WHERE o.tenant_id = p_tenant AND o.status = 'open' AND f.item_id IS NOT NULL
  GROUP BY f.item_id, o.id, o.number, c.name, o.order_date
  HAVING sum(f.ordered - f.delivered - coalesce(ds.q, 0)) > 0
  UNION ALL
  SELECT l.item_id, 'shop_order', o.id, '#' || o.number, o.customer_name, o.created_at::date, sum(l.quantity - coalesce(l.returned, 0))
  FROM commerce.orders o
  JOIN commerce.order_lines l ON l.order_id = o.id
  JOIN accounting.invoices i ON i.id = o.invoice_id
  WHERE o.tenant_id = p_tenant AND o.status IN ('new', 'paid', 'packed') AND l.item_id IS NOT NULL AND i.status = 'draft'
    AND NOT EXISTS (SELECT 1 FROM inventory.movements m WHERE m.invoice_id = o.invoice_id)
  GROUP BY l.item_id, o.id, o.number, o.customer_name, o.created_at
  HAVING sum(l.quantity - coalesce(l.returned, 0)) > 0
$$;

-- On hand, committed and available for every item that has something committed (the stock list)
CREATE OR REPLACE FUNCTION inventory.stock_availability(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN json_build_object(
    'short_orders', (inventory.stock_cfg(p_tenant)).short_orders,
    'items', coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'on_hand', i.quantity, 'committed', trim_scale(c.q),
        'available', trim_scale(i.quantity - c.q), 'orders', c.orders))
      FROM (SELECT cl.item_id, sum(cl.quantity) AS q, count(*) AS orders FROM inventory.committed_lines(p_tenant) cl GROUP BY 1) c
      JOIN inventory.items i ON i.id = c.item_id AND i.tenant_id = p_tenant), '[]'::json));
END $$;

-- One item: the numbers and which orders hold its stock
CREATE OR REPLACE FUNCTION inventory.item_availability(p_tenant UUID, p_item UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE it inventory.items; v_committed NUMERIC;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  SELECT coalesce(sum(quantity), 0) INTO v_committed FROM inventory.committed_lines(p_tenant) WHERE item_id = it.id;
  RETURN json_build_object('item_id', it.id, 'unit', it.unit, 'on_hand', it.quantity, 'committed', trim_scale(v_committed),
    'available', trim_scale(it.quantity - v_committed), 'short_orders', (inventory.stock_cfg(p_tenant)).short_orders,
    'orders', coalesce((SELECT json_agg(json_build_object('source', cl.source, 'order_id', cl.order_id, 'ref', cl.ref, 'party', cl.party,
        'order_date', cl.order_date, 'quantity', trim_scale(cl.quantity)) ORDER BY cl.order_date, cl.ref)
      FROM inventory.committed_lines(p_tenant) cl WHERE cl.item_id = it.id), '[]'::json),
    'units', inventory.item_units_json(it.id));
END $$;

-- What would be short if these lines were confirmed (lines may use alternate units). p_exclude: the order itself.
CREATE OR REPLACE FUNCTION inventory.order_shortfall(p_tenant UUID, p_lines JSONB, p_exclude UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH lines AS (
    SELECT (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS wanted
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_lines) = 'array' THEN inventory.uom_normalise_lines(p_tenant, p_lines) ELSE '[]'::jsonb END) l
    WHERE jsonb_typeof(l) = 'object' AND procure.is_uuid(l->>'item_id') AND coalesce(l->>'quantity', '') ~ '^\s*\d+(\.\d+)?\s*$'
    GROUP BY 1
  ), held AS (
    SELECT cl.item_id, sum(cl.quantity) AS q FROM inventory.committed_lines(p_tenant) cl
    WHERE cl.order_id IS DISTINCT FROM p_exclude AND cl.item_id IN (SELECT item_id FROM lines) GROUP BY 1
  )
  SELECT coalesce(json_agg(json_build_object('item_id', i.id, 'name', i.name, 'unit', i.unit, 'wanted', trim_scale(w.wanted),
      'on_hand', i.quantity, 'committed', trim_scale(coalesce(h.q, 0)), 'available', trim_scale(i.quantity - coalesce(h.q, 0)),
      'short', trim_scale(w.wanted - greatest(i.quantity - coalesce(h.q, 0), 0))) ORDER BY i.name), '[]'::json)
  FROM lines w JOIN inventory.items i ON i.id = w.item_id AND i.tenant_id = p_tenant
  LEFT JOIN held h ON h.item_id = w.item_id
  WHERE w.wanted > i.quantity - coalesce(h.q, 0)
$$;

CREATE OR REPLACE FUNCTION inventory.check_order_stock(p_tenant UUID, p_lines JSONB, p_exclude UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN json_build_object('short_orders', (inventory.stock_cfg(p_tenant)).short_orders,
    'short', inventory.order_shortfall(p_tenant, p_lines, p_exclude));
END $$;

-- Called when an order is confirmed. Refuses it only when the company chose to block short orders.
CREATE OR REPLACE FUNCTION inventory.enforce_order_stock(p_tenant UUID, p_lines JSONB, p_exclude UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE short JSON; first JSON; more INT;
BEGIN
  IF (inventory.stock_cfg(p_tenant)).short_orders <> 'block' THEN RETURN '[]'::json; END IF;
  short := inventory.order_shortfall(p_tenant, p_lines, p_exclude);
  IF json_array_length(short) = 0 THEN RETURN short; END IF;
  first := short->0;
  more := json_array_length(short) - 1;
  RAISE EXCEPTION 'Not enough %: % % wanted, % available (% on hand, % already promised to other orders).%',
    first->>'name', first->>'wanted', first->>'unit', greatest((first->>'available')::numeric, 0), first->>'on_hand', first->>'committed',
    CASE WHEN more > 0 THEN ' ' || more || ' more ' || CASE WHEN more = 1 THEN 'item is' ELSE 'items are' END || ' short too.' ELSE '' END
    || ' Order less, receive stock first, or switch short orders to warn in inventory settings.';
END $$;

CREATE OR REPLACE FUNCTION inventory.save_stock_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_mode TEXT := coalesce(p_data->>'short_orders', 'warn');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_mode NOT IN ('warn', 'block') THEN RAISE EXCEPTION 'Choose warn or block'; END IF;
  INSERT INTO inventory.stock_settings (tenant_id, short_orders, updated_by, updated_at)
    VALUES (p_tenant, v_mode, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET short_orders = EXCLUDED.short_orders, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN json_build_object('short_orders', v_mode);
END $$;

-- Patches to live functions (in place, so other builders' changes are kept) -----------------------------------

-- procure.receive: convert per-line units after the lines are checked to be an array
DO $patch$
DECLARE d TEXT := pg_get_functiondef('procure.receive(uuid,uuid,jsonb)'::regprocedure); o TEXT;
BEGIN
  IF position('uom_receipt_lines' IN d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, 'IF jsonb_typeof(v_lines) IS DISTINCT FROM ''array'' THEN RAISE EXCEPTION ''Enter what arrived''; END IF;',
    'IF jsonb_typeof(v_lines) IS DISTINCT FROM ''array'' THEN RAISE EXCEPTION ''Enter what arrived''; END IF;'
    || E'\n  v_lines := inventory.uom_receipt_lines(p_tenant, po, v_lines);');
  IF d = o THEN RAISE EXCEPTION 'procure.receive: lines check not found'; END IF;
  EXECUTE d;
END $patch$;

-- procure.po_lines_json: say which unit each line was ordered in
DO $patch$
DECLARE d TEXT := pg_get_functiondef('procure.po_lines_json(uuid)'::regprocedure); o TEXT;
BEGIN
  IF position('uom_factor' IN d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, '''unit'', i.unit,',
    '''unit'', i.unit, ''uom'', nullif(l->>''uom'', ''''), ''uom_factor'', CASE WHEN l->>''uom_factor'' ~ ''^[0-9]+(\.[0-9]+)?$'' THEN (l->>''uom_factor'')::numeric ELSE 1 END,');
  IF d = o THEN RAISE EXCEPTION 'procure.po_lines_json: unit field not found'; END IF;
  EXECUTE d;
END $patch$;

-- revenue.order_from_quote: refuse a short order when the company blocks them
DO $patch$
DECLARE d TEXT := pg_get_functiondef('revenue.order_from_quote(uuid,uuid)'::regprocedure); o TEXT;
BEGIN
  IF position('enforce_order_stock' IN d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, 'chk := revenue.quote_check(q);',
    'chk := revenue.quote_check(q);' || E'\n  PERFORM inventory.enforce_order_stock(p_tenant, q.line_items, NULL);');
  IF d = o THEN RAISE EXCEPTION 'revenue.order_from_quote: quote_check line not found'; END IF;
  EXECUTE d;
END $patch$;

-- Grants -------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION inventory.uom_factor(UUID, UUID, TEXT), inventory.uom_normalise_lines(UUID, JSONB), inventory.uom_lines_trigger(),
  inventory.uom_receipt_lines(UUID, accounting.purchase_orders, JSONB), inventory.item_units_json(UUID), inventory.stock_cfg(UUID),
  inventory.committed_lines(UUID), inventory.order_shortfall(UUID, JSONB, UUID), inventory.enforce_order_stock(UUID, JSONB, UUID),
  inventory.item_units(UUID, UUID), inventory.units_for_items(UUID, UUID[]), inventory.save_item_unit(UUID, JSONB),
  inventory.delete_item_unit(UUID, UUID), inventory.convert_lines(UUID, JSONB), inventory.stock_availability(UUID),
  inventory.item_availability(UUID, UUID), inventory.check_order_stock(UUID, JSONB, UUID), inventory.save_stock_settings(UUID, JSONB)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION inventory.item_units(UUID, UUID), inventory.units_for_items(UUID, UUID[]), inventory.save_item_unit(UUID, JSONB),
  inventory.delete_item_unit(UUID, UUID), inventory.convert_lines(UUID, JSONB), inventory.stock_availability(UUID),
  inventory.item_availability(UUID, UUID), inventory.check_order_stock(UUID, JSONB, UUID), inventory.save_stock_settings(UUID, JSONB)
  TO authenticated;
-- procure.receive, procure.po_lines_json and revenue.order_from_quote keep their grants (CREATE OR REPLACE keeps them)

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
