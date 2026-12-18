-- 8480: costing methods per item (average, FIFO, standard)
--
-- Until now every item was valued at weighted average cost. Each item can now
-- choose its method:
--   average  - as before: each unit out costs the running average.
--   fifo     - stock is kept in cost layers; units out cost the oldest layer first.
--   standard - stock is held at a fixed standard cost. When stock comes in at a
--              different cost, the difference is posted as a purchase price
--              variance (Inventory 1400 against Stock Adjustments 5100).
--
-- All stock movement goes through inventory.move_stock_at, so that is the one
-- place the method is applied. Transfers between places do not change cost.

ALTER TABLE inventory.items
  ADD COLUMN IF NOT EXISTS cost_method text NOT NULL DEFAULT 'average',
  ADD COLUMN IF NOT EXISTS standard_cost numeric;

DO $$ BEGIN
  ALTER TABLE inventory.items ADD CONSTRAINT items_cost_method_check
    CHECK (cost_method IN ('average', 'fifo', 'standard'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  ALTER TABLE inventory.items ADD CONSTRAINT items_standard_cost_check
    CHECK (standard_cost IS NULL OR standard_cost >= 0);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS inventory.cost_layers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seq bigint GENERATED ALWAYS AS IDENTITY,
  tenant_id uuid NOT NULL,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  movement_id uuid REFERENCES inventory.movements(id) ON DELETE SET NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  quantity_in numeric NOT NULL CHECK (quantity_in > 0),
  quantity_left numeric NOT NULL CHECK (quantity_left >= 0),
  unit_cost numeric NOT NULL CHECK (unit_cost >= 0)
);
CREATE INDEX IF NOT EXISTS cost_layers_open_idx
  ON inventory.cost_layers (item_id, seq) WHERE quantity_left > 0;
CREATE INDEX IF NOT EXISTS cost_layers_tenant_idx ON inventory.cost_layers (tenant_id);

ALTER TABLE inventory.cost_layers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cost_layers_read ON inventory.cost_layers;
CREATE POLICY cost_layers_read ON inventory.cost_layers FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
REVOKE ALL ON inventory.cost_layers FROM anon, authenticated;
GRANT SELECT ON inventory.cost_layers TO authenticated;

-- Take p_qty units from the oldest open layers. Returns their cost (positive).
-- Units with no layer left are costed at p_fallback each.
CREATE OR REPLACE FUNCTION inventory.consume_cost_layers(p_item uuid, p_qty numeric, p_fallback numeric)
RETURNS numeric
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  layer record;
  need numeric := p_qty;
  piece numeric;
  total numeric := 0;
BEGIN
  FOR layer IN
    SELECT id, quantity_left, unit_cost FROM inventory.cost_layers
    WHERE item_id = p_item AND quantity_left > 0
    ORDER BY seq
    FOR UPDATE
  LOOP
    EXIT WHEN need <= 0;
    piece := least(need, layer.quantity_left);
    UPDATE inventory.cost_layers SET quantity_left = quantity_left - piece WHERE id = layer.id;
    total := total + piece * layer.unit_cost;
    need := need - piece;
  END LOOP;
  IF need > 0 THEN
    total := total + need * coalesce(p_fallback, 0);
  END IF;
  RETURN total;
END;
$function$;

-- Replace all layers of an item with one layer holding what is on hand now.
CREATE OR REPLACE FUNCTION inventory.reset_cost_layers(p_item uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
BEGIN
  SELECT * INTO stock FROM inventory.items WHERE id = p_item;
  DELETE FROM inventory.cost_layers WHERE item_id = p_item;
  IF stock.cost_method = 'fifo' AND stock.quantity > 0 THEN
    INSERT INTO inventory.cost_layers (tenant_id, item_id, quantity_in, quantity_left, unit_cost)
      VALUES (stock.tenant_id, stock.id, stock.quantity, stock.quantity,
              greatest(round(stock.stock_value / stock.quantity, 4), 0));
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION inventory.move_stock_at(p_tenant uuid, p_item uuid, p_location uuid, p_change integer, p_cost numeric, p_reason text, p_invoice uuid, p_bill uuid, p_count uuid)
 RETURNS inventory.movements
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
  moved inventory.movements;
  extra UUID;
  place inventory.locations;
  here INT;
  value NUMERIC;
  booked NUMERIC;
  variance NUMERIC := 0;
  left_over NUMERIC := 0;
BEGIN
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF stock.quantity + p_change < 0 THEN
    RAISE EXCEPTION 'Only % of % in stock', stock.quantity, stock.name;
  END IF;

  IF p_change <> 0 THEN
    SELECT * INTO place FROM inventory.locations
      WHERE id = coalesce(p_location, inventory.main_location(p_tenant)) AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Location not found';
    END IF;
    SELECT quantity INTO here FROM inventory.stock_levels WHERE item_id = stock.id AND location_id = place.id FOR UPDATE;
    IF coalesce(here, 0) + p_change < 0 THEN
      RAISE EXCEPTION 'Only % of % at %', coalesce(here, 0), stock.name, place.name;
    END IF;
    -- The item row is locked, so nobody else can add this level row in the meantime
    IF here IS NULL THEN
      INSERT INTO inventory.stock_levels (tenant_id, item_id, location_id, quantity)
        VALUES (p_tenant, stock.id, place.id, p_change);
    ELSE
      UPDATE inventory.stock_levels SET quantity = quantity + p_change
        WHERE item_id = stock.id AND location_id = place.id;
    END IF;
  END IF;

  IF stock.cost_method = 'standard' AND stock.standard_cost IS NOT NULL AND p_change <> 0 THEN
    -- Stock is held at standard. Out: standard unless the caller names a cost.
    -- In: the movement keeps the real cost (so bills and returns still match),
    -- and the gap to standard is taken out of stock as a variance.
    IF p_change < 0 THEN
      value := round(coalesce(p_cost, p_change * stock.standard_cost), 2);
      booked := value;
    ELSE
      value := round(coalesce(p_cost, p_change * stock.standard_cost), 2);
      booked := round(p_change * stock.standard_cost, 2);
      variance := value - booked;
    END IF;
  ELSIF stock.cost_method = 'fifo' AND p_change < 0 THEN
    booked := -round(inventory.consume_cost_layers(stock.id, -p_change, stock.avg_cost), 2);
    value := round(coalesce(p_cost, booked), 2);
    booked := value;
  ELSE
    value := round(coalesce(p_cost, CASE
      WHEN p_change >= 0 THEN p_change * stock.avg_cost
      WHEN stock.quantity + p_change = 0 THEN -stock.stock_value
      ELSE stock.stock_value * p_change / stock.quantity
    END), 2);
    booked := value;
  END IF;

  IF stock.quantity + p_change = 0 THEN
    left_over := stock.stock_value + booked;
  END IF;

  UPDATE inventory.items SET
    quantity = quantity + p_change,
    stock_value = stock_value + booked - left_over,
    avg_cost = CASE
      WHEN stock.cost_method = 'standard' AND stock.standard_cost IS NOT NULL THEN stock.standard_cost
      WHEN quantity + p_change > 0
      THEN greatest(round((stock_value + booked - left_over) / (quantity + p_change), 4), 0) ELSE avg_cost END,
    updated_at = now()
  WHERE id = stock.id;

  INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason, invoice_id, bill_id, location_id, count_id)
    VALUES (p_tenant, stock.id, p_change, value, p_reason, p_invoice, p_bill, place.id, p_count)
    RETURNING * INTO moved;

  IF stock.cost_method = 'fifo' THEN
    IF p_change > 0 THEN
      INSERT INTO inventory.cost_layers (tenant_id, item_id, movement_id, quantity_in, quantity_left, unit_cost)
        VALUES (p_tenant, stock.id, moved.id, p_change, p_change, greatest(round(value / p_change, 4), 0));
    END IF;
    IF stock.quantity + p_change = 0 THEN
      DELETE FROM inventory.cost_layers WHERE item_id = stock.id;
    END IF;
  END IF;

  IF variance <> 0 THEN
    INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
      VALUES (p_tenant, stock.id, 0, -variance, 'Price variance against standard cost')
      RETURNING id INTO extra;
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Purchase price variance (' || stock.name || ')',
      'stock_adjustment', extra, NULL,
      CASE WHEN variance > 0
        THEN accounting.transfer_lines(p_tenant, '5100', '1400', variance)
        ELSE accounting.transfer_lines(p_tenant, '1400', '5100', -variance) END);
  END IF;

  IF left_over <> 0 THEN
    INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
      VALUES (p_tenant, stock.id, 0, -left_over, 'Value left when it ran out')
      RETURNING id INTO extra;
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Stock value left when ' || stock.name || ' ran out',
      'stock_adjustment', extra, NULL, accounting.transfer_lines(p_tenant, '5100', '1400', left_over));
  END IF;
  RETURN moved;
END;
$function$;

-- Setting a cost by hand also resets FIFO layers and, for standard items, the standard.
CREATE OR REPLACE FUNCTION inventory.set_item_cost(p_tenant uuid, p_item uuid, p_unit_cost numeric)
 RETURNS inventory.items
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
  moved inventory.movements;
  difference NUMERIC;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('inventory.set_item_cost', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF p_unit_cost IS NULL OR p_unit_cost < 0 OR p_unit_cost >= 1e10 THEN
    RAISE EXCEPTION 'Enter a valid unit cost';
  END IF;
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;

  difference := round(stock.quantity * p_unit_cost, 2) - stock.stock_value;
  IF difference <> 0 THEN
    UPDATE inventory.items SET stock_value = stock_value + difference, updated_at = now() WHERE id = stock.id;
    INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
      VALUES (p_tenant, stock.id, 0, difference, 'Cost set to ' || round(p_unit_cost, 4)::text)
      RETURNING * INTO moved;
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Cost of stock on hand set (' || stock.name || ')',
      'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '3000', difference));
  END IF;

  UPDATE inventory.items SET avg_cost = round(p_unit_cost, 4),
    standard_cost = CASE WHEN cost_method = 'standard' THEN round(p_unit_cost, 4) ELSE standard_cost END,
    updated_at = now()
  WHERE id = stock.id;
  PERFORM inventory.reset_cost_layers(stock.id);
  SELECT * INTO stock FROM inventory.items WHERE id = p_item;
  RETURN stock;
END;
$function$;

-- Choose how an item is costed. Switching to standard revalues what is on hand
-- to the standard, with the difference going to Stock Adjustments (5100).
CREATE OR REPLACE FUNCTION inventory.set_cost_method(p_tenant uuid, p_item uuid, p_method text, p_standard numeric DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
  extra uuid;
  difference numeric := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_method NOT IN ('average', 'fifo', 'standard') THEN
    RAISE EXCEPTION 'Choose average, FIFO or standard';
  END IF;
  IF p_method = 'standard' AND (p_standard IS NULL OR p_standard < 0 OR p_standard >= 1e10) THEN
    RAISE EXCEPTION 'Enter a standard cost';
  END IF;
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;

  IF p_method = 'standard' THEN
    difference := round(stock.quantity * p_standard, 2) - stock.stock_value;
    IF difference <> 0 THEN
      UPDATE inventory.items SET stock_value = stock_value + difference WHERE id = stock.id;
      INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
        VALUES (p_tenant, stock.id, 0, difference, 'Revalued to standard cost ' || round(p_standard, 4)::text)
        RETURNING id INTO extra;
      PERFORM accounting.insert_entry(p_tenant, current_date, 'Revalued to standard cost (' || stock.name || ')',
        'stock_adjustment', extra, NULL,
        CASE WHEN difference > 0
          THEN accounting.transfer_lines(p_tenant, '1400', '5100', difference)
          ELSE accounting.transfer_lines(p_tenant, '5100', '1400', -difference) END);
    END IF;
  END IF;

  UPDATE inventory.items SET
    cost_method = p_method,
    standard_cost = CASE WHEN p_method = 'standard' THEN round(p_standard, 4) ELSE standard_cost END,
    avg_cost = CASE WHEN p_method = 'standard' THEN round(p_standard, 4) ELSE avg_cost END,
    updated_at = now()
  WHERE id = stock.id;
  PERFORM inventory.reset_cost_layers(stock.id);
  RETURN inventory.cost_layers_of(p_tenant, p_item) || jsonb_build_object('revalued_by', difference);
END;
$function$;

-- What the item drawer shows: method, standard, and open FIFO layers.
CREATE OR REPLACE FUNCTION inventory.cost_layers_of(p_tenant uuid, p_item uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  RETURN jsonb_build_object(
    'method', stock.cost_method,
    'standard_cost', stock.standard_cost,
    'avg_cost', stock.avg_cost,
    'quantity', stock.quantity,
    'stock_value', stock.stock_value,
    'layers', coalesce((
      SELECT jsonb_agg(jsonb_build_object('received_at', l.received_at, 'quantity_in', l.quantity_in,
               'quantity_left', l.quantity_left, 'unit_cost', l.unit_cost) ORDER BY l.seq)
      FROM inventory.cost_layers l WHERE l.item_id = stock.id AND l.quantity_left > 0), '[]'::jsonb));
END;
$function$;

REVOKE ALL ON FUNCTION inventory.consume_cost_layers(uuid, numeric, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.reset_cost_layers(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.set_cost_method(uuid, uuid, text, numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.cost_layers_of(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.set_cost_method(uuid, uuid, text, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.cost_layers_of(uuid, uuid) TO authenticated;
