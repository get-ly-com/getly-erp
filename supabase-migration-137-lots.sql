-- 137: Lot / batch numbers with expiry dates (food, pharma, cosmetics)
-- Additive only. Items opt in with tracks_lots; receiving such items records a lot per line.
-- Items that don't track lots keep the existing receiving path unchanged.

ALTER TABLE inventory.items ADD COLUMN IF NOT EXISTS tracks_lots BOOLEAN NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS inventory.lots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  lot_number TEXT NOT NULL CHECK (length(btrim(lot_number)) BETWEEN 1 AND 60),
  expiry_date DATE,
  received_on DATE NOT NULL DEFAULT current_date,
  quantity INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  location_id UUID REFERENCES inventory.locations(id) ON DELETE SET NULL,
  receipt_id UUID REFERENCES procure.receipts(id) ON DELETE SET NULL,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lots_item_fefo ON inventory.lots (item_id, expiry_date NULLS LAST, received_on);
CREATE INDEX IF NOT EXISTS lots_tenant_expiry ON inventory.lots (tenant_id, expiry_date) WHERE quantity > 0;
-- One lot number per item and place: receiving the same lot again tops it up
CREATE UNIQUE INDEX IF NOT EXISTS lots_unique ON inventory.lots (item_id, lot_number, coalesce(location_id, '00000000-0000-0000-0000-000000000000'::uuid));

ALTER TABLE inventory.lots ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS lots_read ON inventory.lots;
CREATE POLICY lots_read ON inventory.lots FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = lots.tenant_id AND m.user_id = auth.uid()));
REVOKE ALL ON inventory.lots FROM PUBLIC, anon;
GRANT SELECT ON inventory.lots TO authenticated;

ALTER TABLE procure.receipt_lines ADD COLUMN IF NOT EXISTS lot_id UUID REFERENCES inventory.lots(id) ON DELETE SET NULL;
ALTER TABLE inventory.movements ADD COLUMN IF NOT EXISTS lot_id UUID REFERENCES inventory.lots(id) ON DELETE SET NULL;

-- Turn lot tracking on or off for an item
CREATE OR REPLACE FUNCTION inventory.set_tracks_lots(p_tenant UUID, p_item UUID, p_on BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE inventory.items SET tracks_lots = coalesce(p_on, false), updated_at = now() WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  RETURN json_build_object('id', p_item, 'tracks_lots', coalesce(p_on, false));
END $$;

-- Which items track lots (the receiving screen uses this to ask for lot details)
CREATE OR REPLACE FUNCTION inventory.lot_items(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(id) FROM inventory.items WHERE tenant_id = p_tenant AND tracks_lots), '[]'::json);
END $$;

-- Put quantity into a lot (creates it, or tops up the same lot number at the same place). Doesn't move stock itself.
CREATE OR REPLACE FUNCTION inventory.receive_into_lot(p_tenant UUID, p_item UUID, p_lot_number TEXT, p_expiry DATE,
  p_quantity INTEGER, p_location UUID DEFAULT NULL, p_receipt UUID DEFAULT NULL, p_received_on DATE DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_num TEXT := btrim(coalesce(p_lot_number, ''));
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_num = '' THEN RAISE EXCEPTION 'Enter a lot number'; END IF;
  IF length(v_num) > 60 THEN RAISE EXCEPTION 'Keep the lot number under 60 characters'; END IF;
  IF p_quantity IS NULL OR p_quantity < 0 THEN RAISE EXCEPTION 'Enter how many went into the lot'; END IF;
  IF p_location IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  SELECT id INTO saved FROM inventory.lots
    WHERE item_id = p_item AND lot_number = v_num AND location_id IS NOT DISTINCT FROM p_location FOR UPDATE;
  IF saved IS NULL THEN
    INSERT INTO inventory.lots (tenant_id, item_id, lot_number, expiry_date, received_on, quantity, location_id, receipt_id)
      VALUES (p_tenant, p_item, v_num, p_expiry, coalesce(p_received_on, current_date), p_quantity, p_location, p_receipt)
      RETURNING id INTO saved;
  ELSE
    UPDATE inventory.lots SET quantity = quantity + p_quantity, expiry_date = coalesce(p_expiry, expiry_date),
      receipt_id = coalesce(p_receipt, receipt_id) WHERE id = saved;
  END IF;
  -- Lots describe stock already on the shelf, so they can never hold more than is in stock
  IF (SELECT coalesce(sum(quantity), 0) FROM inventory.lots WHERE item_id = p_item) > (SELECT quantity FROM inventory.items WHERE id = p_item) THEN
    RAISE EXCEPTION 'Lots would hold more than is in stock';
  END IF;
  RETURN saved;
END $$;

-- Receive a purchase order with lot details. Runs the normal receive, then records lots, all in one go.
-- p_data is what procure.receive takes; lines can also carry lot_number and expiry_date.
CREATE OR REPLACE FUNCTION inventory.receive_with_lots(p_tenant UUID, p_po UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  po accounting.purchase_orders;
  result JSON;
  rc procure.receipts;
  ln RECORD;
  x JSONB;
  v_lot UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  -- Every arriving line of a lot-tracked item needs a lot number
  FOR x IN SELECT l FROM jsonb_array_elements(coalesce(p_data->'lines', '[]'::jsonb)) l LOOP
    IF coalesce(nullif(x->>'quantity', ''), '0') ~ '^\d{1,9}(\.\d{1,2})?$'
      AND coalesce(nullif(x->>'rejected', ''), '0') ~ '^\d{1,9}(\.\d{1,2})?$'
      AND coalesce(nullif(x->>'quantity', ''), '0')::numeric - coalesce(nullif(x->>'rejected', ''), '0')::numeric > 0
      AND coalesce(x->>'po_line', '') ~ '^\d{1,4}$'
      AND EXISTS (SELECT 1 FROM inventory.items i WHERE i.tracks_lots AND i.tenant_id = p_tenant
        AND procure.is_uuid(po.line_items->((x->>'po_line')::int - 1)->>'item_id')
        AND i.id = (po.line_items->((x->>'po_line')::int - 1)->>'item_id')::uuid) THEN
      IF btrim(coalesce(x->>'lot_number', '')) = '' THEN
        RAISE EXCEPTION '%: enter the lot number', po.line_items->((x->>'po_line')::int - 1)->>'description';
      END IF;
      IF coalesce(x->>'expiry_date', '') <> '' AND x->>'expiry_date' !~ '^\d{4}-\d{2}-\d{2}$' THEN
        RAISE EXCEPTION 'Enter the expiry as a date';
      END IF;
    END IF;
  END LOOP;

  result := procure.receive(p_tenant, p_po, p_data);
  SELECT * INTO rc FROM procure.receipts WHERE id = (result->>'id')::uuid;

  FOR ln IN SELECT rl.id, rl.item_id, rl.po_line, (rl.quantity - rl.rejected)::int AS good
    FROM procure.receipt_lines rl JOIN inventory.items i ON i.id = rl.item_id
    WHERE rl.receipt_id = rc.id AND i.tracks_lots AND rl.quantity - rl.rejected > 0 LOOP
    SELECT l INTO x FROM jsonb_array_elements(p_data->'lines') l WHERE l->>'po_line' = ln.po_line::text LIMIT 1;
    v_lot := inventory.receive_into_lot(p_tenant, ln.item_id, x->>'lot_number', nullif(x->>'expiry_date', '')::date,
      ln.good, rc.location_id, rc.id, rc.received_on);
    UPDATE procure.receipt_lines SET lot_id = v_lot WHERE id = ln.id;
  END LOOP;
  RETURN result;
END $$;

-- Lots for an item, first expiry first (FEFO)
CREATE OR REPLACE FUNCTION inventory.item_lots(p_tenant UUID, p_item UUID, p_include_empty BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'tracks_lots', (SELECT tracks_lots FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant),
    'on_hand', (SELECT quantity FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant),
    'lots', coalesce((SELECT json_agg(json_build_object('id', l.id, 'lot_number', l.lot_number, 'expiry_date', l.expiry_date,
        'received_on', l.received_on, 'quantity', l.quantity, 'location_id', l.location_id, 'location', loc.name,
        'receipt', CASE WHEN r.id IS NOT NULL THEN procure.ref('GR', r.number) END,
        'days_left', l.expiry_date - current_date)
      ORDER BY l.expiry_date NULLS LAST, l.received_on, l.lot_number)
      FROM inventory.lots l LEFT JOIN inventory.locations loc ON loc.id = l.location_id LEFT JOIN procure.receipts r ON r.id = l.receipt_id
      WHERE l.item_id = p_item AND l.tenant_id = p_tenant AND (p_include_empty OR l.quantity > 0)), '[]'::json));
END $$;

-- Which lots to pick for a quantity, FEFO, skipping expired lots
CREATE OR REPLACE FUNCTION inventory.suggest_lots(p_tenant UUID, p_item UUID, p_quantity INTEGER, p_location UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  picks JSON;
  covered INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Enter how many you need'; END IF;
  WITH ordered AS (
    SELECT l.id, l.lot_number, l.expiry_date, l.quantity,
      sum(l.quantity) OVER (ORDER BY l.expiry_date NULLS LAST, l.received_on, l.lot_number, l.id) - l.quantity AS before
    FROM inventory.lots l
    WHERE l.item_id = p_item AND l.tenant_id = p_tenant AND l.quantity > 0
      AND (l.expiry_date IS NULL OR l.expiry_date >= current_date)
      AND (p_location IS NULL OR l.location_id = p_location)
  ), taken AS (
    SELECT *, least(quantity, p_quantity - before) AS take FROM ordered WHERE before < p_quantity
  )
  SELECT coalesce(json_agg(json_build_object('lot_id', id, 'lot_number', lot_number, 'expiry_date', expiry_date, 'available', quantity, 'take', take)
      ORDER BY expiry_date NULLS LAST, before), '[]'::json), coalesce(sum(take), 0)
    INTO picks, covered FROM taken;
  RETURN json_build_object('picks', picks, 'covered', covered, 'short', greatest(p_quantity - covered, 0));
END $$;

-- Take stock out of a lot (used, sold, thrown away). Moves real stock and links the movement to the lot.
CREATE OR REPLACE FUNCTION inventory.consume_lot(p_tenant UUID, p_lot UUID, p_quantity INTEGER, p_reason TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  moved inventory.movements;
  v_reason TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Enter how many to take out'; END IF;
  IF p_quantity > lot.quantity THEN RAISE EXCEPTION 'Only % left in lot %', lot.quantity, lot.lot_number; END IF;
  IF length(p_reason) > 200 THEN RAISE EXCEPTION 'Keep the reason under 200 characters'; END IF;
  v_reason := 'Lot ' || lot.lot_number || coalesce(': ' || nullif(btrim(p_reason), ''), '');
  moved := inventory.move_stock_at(p_tenant, lot.item_id, lot.location_id, -p_quantity, NULL, v_reason, NULL, NULL, NULL);
  UPDATE inventory.movements SET lot_id = lot.id WHERE id = moved.id;
  IF moved.cost <> 0 THEN
    PERFORM accounting.insert_entry(p_tenant, current_date,
      'Stock adjustment: ' || v_reason || ' (' || (SELECT name FROM inventory.items WHERE id = lot.item_id) || ')',
      'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '5100', moved.cost));
  END IF;
  UPDATE inventory.lots SET quantity = quantity - p_quantity WHERE id = lot.id;
  RETURN json_build_object('lot_id', lot.id, 'left', lot.quantity - p_quantity, 'movement_id', moved.id);
END $$;

-- Correct a lot's count without moving stock (e.g. assigning stock already on the shelf to a lot)
CREATE OR REPLACE FUNCTION inventory.adjust_lot(p_tenant UUID, p_lot UUID, p_quantity INTEGER, p_expiry DATE DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  others INT;
  on_hand INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  IF p_quantity IS NULL OR p_quantity < 0 THEN RAISE EXCEPTION 'Enter a quantity of zero or more'; END IF;
  SELECT coalesce(sum(quantity), 0) INTO others FROM inventory.lots WHERE item_id = lot.item_id AND id <> lot.id;
  SELECT quantity INTO on_hand FROM inventory.items WHERE id = lot.item_id;
  IF others + p_quantity > on_hand THEN
    RAISE EXCEPTION 'Lots would hold % but only % are in stock', others + p_quantity, on_hand;
  END IF;
  UPDATE inventory.lots SET quantity = p_quantity, expiry_date = coalesce(p_expiry, expiry_date) WHERE id = lot.id;
  RETURN json_build_object('lot_id', lot.id, 'quantity', p_quantity);
END $$;

-- Expiring and expired stock for the company, valued at average cost
CREATE OR REPLACE FUNCTION inventory.expiring_lots(p_tenant UUID, p_days INTEGER DEFAULT 90)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_days INT := least(greatest(coalesce(p_days, 90), 1), 3650);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (WITH rows AS (
    SELECT l.id, l.lot_number, l.expiry_date, l.quantity, l.received_on, i.id AS item_id, i.name AS item, i.sku, i.unit,
      round(l.quantity * i.avg_cost, 2) AS value, l.expiry_date - current_date AS days_left, loc.name AS location
    FROM inventory.lots l JOIN inventory.items i ON i.id = l.item_id LEFT JOIN inventory.locations loc ON loc.id = l.location_id
    WHERE l.tenant_id = p_tenant AND l.quantity > 0 AND l.expiry_date IS NOT NULL AND l.expiry_date <= current_date + v_days
  )
  SELECT json_build_object(
    'days', v_days,
    'expired', json_build_object('count', count(*) FILTER (WHERE days_left < 0), 'value', coalesce(sum(value) FILTER (WHERE days_left < 0), 0)),
    'd30', json_build_object('count', count(*) FILTER (WHERE days_left BETWEEN 0 AND 30), 'value', coalesce(sum(value) FILTER (WHERE days_left BETWEEN 0 AND 30), 0)),
    'd60', json_build_object('count', count(*) FILTER (WHERE days_left BETWEEN 31 AND 60), 'value', coalesce(sum(value) FILTER (WHERE days_left BETWEEN 31 AND 60), 0)),
    'd90', json_build_object('count', count(*) FILTER (WHERE days_left BETWEEN 61 AND 90), 'value', coalesce(sum(value) FILTER (WHERE days_left BETWEEN 61 AND 90), 0)),
    'lots', coalesce(json_agg(json_build_object('id', id, 'lot_number', lot_number, 'expiry_date', expiry_date, 'quantity', quantity,
      'received_on', received_on, 'item_id', item_id, 'item', item, 'sku', sku, 'unit', unit, 'value', value, 'days_left', days_left,
      'location', location) ORDER BY expiry_date, item), '[]'::json),
    'tracked_items', (SELECT count(*) FROM inventory.items WHERE tenant_id = p_tenant AND tracks_lots))
  FROM rows);
END $$;

REVOKE ALL ON FUNCTION inventory.set_tracks_lots(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.lot_items(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.receive_into_lot(UUID, UUID, TEXT, DATE, INTEGER, UUID, UUID, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.receive_with_lots(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.item_lots(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.suggest_lots(UUID, UUID, INTEGER, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.consume_lot(UUID, UUID, INTEGER, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.adjust_lot(UUID, UUID, INTEGER, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.expiring_lots(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.set_tracks_lots(UUID, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.lot_items(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.receive_into_lot(UUID, UUID, TEXT, DATE, INTEGER, UUID, UUID, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.receive_with_lots(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.item_lots(UUID, UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.suggest_lots(UUID, UUID, INTEGER, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.consume_lot(UUID, UUID, INTEGER, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.adjust_lot(UUID, UUID, INTEGER, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.expiring_lots(UUID, INTEGER) TO authenticated;

NOTIFY pgrst, 'reload schema';
