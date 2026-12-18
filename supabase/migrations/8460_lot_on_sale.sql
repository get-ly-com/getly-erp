-- 8460: Sales take stock from lots, earliest expiry first (FEFO), and never from expired lots.
--
-- Before this, invoices, POS and delivery notes lowered the item's stock but never its lots,
-- so lots drifted above the shelf, the expiry screen overstated stock, and expired lots could be sold.
--
-- How it works: every stock movement out of a lot-tracked item that has no lot yet is spread
-- over its lots by a trigger, and each piece is written to inventory.movement_lots.
--   * Sales (an invoice, or a delivery note) take unexpired lots, earliest expiry first.
--     If the unexpired lots plus stock never put in a lot cannot cover the sale, it is refused.
--   * Other stock out (write-offs, recipe use) takes expired lots first, then the same order,
--     so throwing away expired stock empties the expired lots.
--   * Stock coming back on an invoice (edit, void, credit) goes back into the lots it came from.
-- Transfers, stock counts and supplier bills are left alone; consume_lot already picks its own lot.

CREATE TABLE IF NOT EXISTS inventory.movement_lots (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL,
  movement_id uuid NOT NULL REFERENCES inventory.movements(id) ON DELETE CASCADE,
  lot_id      uuid NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  item_id     uuid NOT NULL,
  invoice_id  uuid,
  quantity    integer NOT NULL CHECK (quantity <> 0),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS movement_lots_movement ON inventory.movement_lots (movement_id);
CREATE INDEX IF NOT EXISTS movement_lots_lot ON inventory.movement_lots (lot_id);
CREATE INDEX IF NOT EXISTS movement_lots_invoice ON inventory.movement_lots (tenant_id, invoice_id, item_id) WHERE invoice_id IS NOT NULL;

ALTER TABLE inventory.movement_lots ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS movement_lots_read ON inventory.movement_lots;
CREATE POLICY movement_lots_read ON inventory.movement_lots FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
REVOKE ALL ON inventory.movement_lots FROM anon, authenticated;
GRANT SELECT ON inventory.movement_lots TO authenticated;

-- Put stock coming back on an invoice into the lots it was sold from, newest pick first.
CREATE OR REPLACE FUNCTION inventory.return_to_lots(m inventory.movements)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  remaining integer := m.change;
  pick record;
  piece integer;
BEGIN
  FOR pick IN
    SELECT ml.lot_id, -sum(ml.quantity)::int AS still_out, max(ml.created_at) AS last_at
    FROM inventory.movement_lots ml
    WHERE ml.tenant_id = m.tenant_id AND ml.invoice_id = m.invoice_id AND ml.item_id = m.item_id
    GROUP BY ml.lot_id HAVING -sum(ml.quantity) > 0
    ORDER BY last_at DESC
  LOOP
    EXIT WHEN remaining = 0;
    piece := least(remaining, pick.still_out);
    UPDATE inventory.lots SET quantity = quantity + piece WHERE id = pick.lot_id;
    INSERT INTO inventory.movement_lots (tenant_id, movement_id, lot_id, item_id, invoice_id, quantity)
      VALUES (m.tenant_id, m.id, pick.lot_id, m.item_id, m.invoice_id, piece);
    remaining := remaining - piece;
  END LOOP;
END $$;

-- Spread one stock-out movement over the item's lots.
CREATE OR REPLACE FUNCTION inventory.take_from_lots(m inventory.movements, p_is_sale boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  need integer := -m.change;
  item inventory.items;
  in_lots integer;
  untracked integer;
  good integer;
  expired integer;
  lot record;
  piece integer;
  first_lot uuid;
BEGIN
  SELECT * INTO item FROM inventory.items WHERE id = m.item_id;
  -- items.quantity is already lowered by this movement
  SELECT coalesce(sum(quantity), 0) INTO in_lots FROM inventory.lots WHERE item_id = m.item_id AND tenant_id = m.tenant_id;
  untracked := greatest(item.quantity + need - in_lots, 0);

  IF p_is_sale THEN
    SELECT coalesce(sum(quantity) FILTER (WHERE expiry_date IS NULL OR expiry_date >= current_date), 0),
           coalesce(sum(quantity) FILTER (WHERE expiry_date < current_date), 0)
      INTO good, expired
      FROM inventory.lots
      WHERE item_id = m.item_id AND tenant_id = m.tenant_id AND quantity > 0
        AND (location_id IS NULL OR location_id = m.location_id);
    IF good + untracked < need THEN
      IF expired > 0 THEN
        RAISE EXCEPTION 'Only % of % can be sold: % more are in expired lots. Write the expired stock off first.',
          good + untracked, item.name, expired;
      END IF;
      RAISE EXCEPTION 'Only % of % are in lots at this location', good + untracked, item.name;
    END IF;
  END IF;

  FOR lot IN
    SELECT l.id, l.quantity
    FROM inventory.lots l
    WHERE l.item_id = m.item_id AND l.tenant_id = m.tenant_id AND l.quantity > 0
      AND (l.location_id IS NULL OR l.location_id = m.location_id)
      AND (NOT p_is_sale OR l.expiry_date IS NULL OR l.expiry_date >= current_date)
    ORDER BY (l.expiry_date < current_date) DESC NULLS LAST, l.expiry_date NULLS LAST, l.received_on, l.lot_number, l.id
    FOR UPDATE
  LOOP
    EXIT WHEN need = 0;
    piece := least(need, lot.quantity);
    UPDATE inventory.lots SET quantity = quantity - piece WHERE id = lot.id;
    INSERT INTO inventory.movement_lots (tenant_id, movement_id, lot_id, item_id, invoice_id, quantity)
      VALUES (m.tenant_id, m.id, lot.id, m.item_id, m.invoice_id, -piece);
    first_lot := coalesce(first_lot, lot.id);
    need := need - piece;
  END LOOP;
  -- whatever is left came from stock that was never put in a lot

  IF first_lot IS NOT NULL THEN
    UPDATE inventory.movements SET lot_id = first_lot WHERE id = m.id;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION inventory.on_movement_lots()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF current_setting('inventory.lot_picked', true) = 'on' THEN
    RETURN NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = NEW.item_id AND tracks_lots) THEN
    RETURN NULL;
  END IF;
  IF NEW.change < 0 THEN
    PERFORM inventory.take_from_lots(NEW, NEW.invoice_id IS NOT NULL OR NEW.reason LIKE 'Delivery %');
  ELSIF NEW.change > 0 AND NEW.invoice_id IS NOT NULL THEN
    PERFORM inventory.return_to_lots(NEW);
  END IF;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS lots_follow_stock ON inventory.movements;
CREATE TRIGGER lots_follow_stock AFTER INSERT ON inventory.movements
  FOR EACH ROW
  WHEN (NEW.lot_id IS NULL AND NEW.change <> 0 AND NEW.transfer_id IS NULL AND NEW.count_id IS NULL AND NEW.bill_id IS NULL)
  EXECUTE FUNCTION inventory.on_movement_lots();

-- consume_lot names its own lot, so the trigger must not pick another one too.
DO $$
DECLARE src text;
BEGIN
  SELECT pg_get_functiondef('inventory.consume_lot'::regproc) INTO src;
  IF position('inventory.lot_picked' in src) = 0 THEN
    src := replace(src, '  moved := inventory.move_stock_at(',
      '  PERFORM set_config(''inventory.lot_picked'', ''on'', true);' || chr(10) || '  moved := inventory.move_stock_at(');
    src := replace(src, '  UPDATE inventory.movements SET lot_id = lot.id WHERE id = moved.id;',
      '  PERFORM set_config(''inventory.lot_picked'', ''off'', true);' || chr(10) || '  UPDATE inventory.movements SET lot_id = lot.id WHERE id = moved.id;');
    IF position('inventory.lot_picked' in src) = 0 THEN
      RAISE EXCEPTION 'consume_lot has changed; update 8460 by hand';
    END IF;
    EXECUTE src;
  END IF;
END $$;

-- The manual "record which lot was sold" (manufacturing) would now take the lot down twice.
DO $$
DECLARE src text;
BEGIN
  SELECT pg_get_functiondef('mfg.record_lot_sale'::regproc) INTO src;
  IF position('movement_lots' in src) = 0 THEN
    src := replace(src, '  UPDATE inventory.lots SET quantity = quantity - p_quantity WHERE id = lot.id;',
      '  IF EXISTS (SELECT 1 FROM inventory.movement_lots WHERE invoice_id = p_invoice AND item_id = lot.item_id) THEN' || chr(10) ||
      '    RAISE EXCEPTION ''The lots for this invoice were already picked when it was posted'';' || chr(10) ||
      '  END IF;' || chr(10) ||
      '  UPDATE inventory.lots SET quantity = quantity - p_quantity WHERE id = lot.id;');
    IF position('movement_lots' in src) = 0 THEN
      RAISE EXCEPTION 'record_lot_sale has changed; update 8460 by hand';
    END IF;
    EXECUTE src;
  END IF;
END $$;

-- Which lots an invoice's items came from (for recalls and the invoice screen).
CREATE OR REPLACE FUNCTION inventory.invoice_lots(p_tenant uuid, p_invoice uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object('item_id', x.item_id, 'item', i.name, 'lot_id', x.lot_id,
        'lot_number', l.lot_number, 'expiry_date', l.expiry_date, 'quantity', x.qty)
      ORDER BY i.name, l.expiry_date NULLS LAST)
    FROM (SELECT item_id, lot_id, -sum(quantity)::int AS qty FROM inventory.movement_lots
          WHERE tenant_id = p_tenant AND invoice_id = p_invoice GROUP BY item_id, lot_id HAVING sum(quantity) < 0) x
    JOIN inventory.items i ON i.id = x.item_id
    JOIN inventory.lots l ON l.id = x.lot_id), '[]'::json);
END $$;

-- Who got a lot (recall list).
CREATE OR REPLACE FUNCTION inventory.lot_customers(p_tenant uuid, p_lot uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object('invoice_id', x.invoice_id, 'number', inv.invoice_number, 'customer', inv.customer_name, 'customer_id', inv.customer_id,
        'date', inv.invoice_date, 'quantity', x.qty) ORDER BY inv.invoice_date DESC)
    FROM (SELECT invoice_id, -sum(quantity)::int AS qty FROM inventory.movement_lots
          WHERE tenant_id = p_tenant AND lot_id = p_lot AND invoice_id IS NOT NULL
          GROUP BY invoice_id HAVING sum(quantity) < 0) x
    JOIN accounting.invoices inv ON inv.id = x.invoice_id), '[]'::json);
END $$;

REVOKE ALL ON FUNCTION inventory.return_to_lots(inventory.movements), inventory.take_from_lots(inventory.movements, boolean),
  inventory.on_movement_lots() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.invoice_lots(uuid, uuid), inventory.lot_customers(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.invoice_lots(uuid, uuid), inventory.lot_customers(uuid, uuid) TO authenticated;
