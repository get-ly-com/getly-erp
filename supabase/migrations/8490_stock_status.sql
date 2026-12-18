-- 8490: stock status (NetSuite "inventory status")
--
-- Stock at a place is good unless part of it is marked damaged, in quarantine
-- or on hold. Held stock stays on hand and keeps its value, but sales and
-- deliveries cannot take it. Rules, no AI:
--   good at a place  = on hand there - damaged - quarantine - on hold
--   a sale or delivery that would dig into held stock is refused
--   take_stock (which picks places itself) takes good stock first for sales
--   any other stock out (write-off, count, transfer) that leaves less on hand
--   than is held shrinks the held quantities to fit: damaged first, then
--   quarantine, then on hold
-- Access: anyone in the company can look and change a status; it is logged.

CREATE TABLE IF NOT EXISTS inventory.stock_status_levels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id uuid NOT NULL REFERENCES inventory.locations(id) ON DELETE CASCADE,
  status text NOT NULL CHECK (status IN ('damaged', 'quarantine', 'on_hold')),
  quantity integer NOT NULL CHECK (quantity > 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (item_id, location_id, status)
);
CREATE INDEX IF NOT EXISTS stock_status_levels_tenant_idx ON inventory.stock_status_levels (tenant_id);

CREATE TABLE IF NOT EXISTS inventory.stock_status_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id uuid REFERENCES inventory.locations(id) ON DELETE SET NULL,
  from_status text NOT NULL,
  to_status text NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0),
  note text CHECK (note IS NULL OR length(note) <= 500),
  movement_id uuid REFERENCES inventory.movements(id) ON DELETE SET NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS stock_status_moves_item_idx ON inventory.stock_status_moves (item_id, created_at DESC);
CREATE INDEX IF NOT EXISTS stock_status_moves_tenant_idx ON inventory.stock_status_moves (tenant_id);

ALTER TABLE inventory.stock_status_levels ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.stock_status_moves ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS stock_status_levels_read ON inventory.stock_status_levels;
CREATE POLICY stock_status_levels_read ON inventory.stock_status_levels FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
DROP POLICY IF EXISTS stock_status_moves_read ON inventory.stock_status_moves;
CREATE POLICY stock_status_moves_read ON inventory.stock_status_moves FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('inventory.view')));
REVOKE ALL ON inventory.stock_status_levels, inventory.stock_status_moves FROM anon, authenticated;
GRANT SELECT ON inventory.stock_status_levels, inventory.stock_status_moves TO authenticated;

CREATE OR REPLACE FUNCTION inventory.status_word(p_status text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_status WHEN 'good' THEN 'good' WHEN 'damaged' THEN 'damaged'
    WHEN 'quarantine' THEN 'in quarantine' WHEN 'on_hold' THEN 'on hold' ELSE p_status END;
$$;

CREATE OR REPLACE FUNCTION inventory.held_at(p_item uuid, p_location uuid)
RETURNS integer LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(quantity), 0)::int FROM inventory.stock_status_levels
  WHERE item_id = p_item AND location_id = p_location;
$$;

-- After stock goes out of a place: refuse sales that took held stock, shrink held stock for anything else.
CREATE OR REPLACE FUNCTION inventory.on_movement_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  level integer;
  held integer;
  over integer;
  bucket record;
  piece integer;
  place text;
  what text;
BEGIN
  held := inventory.held_at(NEW.item_id, NEW.location_id);
  IF held = 0 THEN
    RETURN NULL;
  END IF;
  SELECT coalesce(quantity, 0) INTO level FROM inventory.stock_levels
    WHERE item_id = NEW.item_id AND location_id = NEW.location_id;
  level := coalesce(level, 0);
  IF level >= held THEN
    RETURN NULL;
  END IF;
  over := held - level;

  IF NEW.invoice_id IS NOT NULL OR NEW.reason LIKE 'Delivery %' THEN
    SELECT name INTO place FROM inventory.locations WHERE id = NEW.location_id;
    SELECT string_agg(s.quantity || ' ' || inventory.status_word(s.status), ', ' ORDER BY s.status) INTO what
      FROM inventory.stock_status_levels s WHERE s.item_id = NEW.item_id AND s.location_id = NEW.location_id;
    RAISE EXCEPTION 'Only % good of % at %: % (% held). Mark them good first or sell from another place.',
      greatest(level - NEW.change - held, 0), (SELECT name FROM inventory.items WHERE id = NEW.item_id),
      coalesce(place, 'this place'), what, held;
  END IF;

  FOR bucket IN
    SELECT id, status, quantity FROM inventory.stock_status_levels
    WHERE item_id = NEW.item_id AND location_id = NEW.location_id
    ORDER BY CASE status WHEN 'damaged' THEN 1 WHEN 'quarantine' THEN 2 ELSE 3 END
    FOR UPDATE
  LOOP
    EXIT WHEN over <= 0;
    piece := least(over, bucket.quantity);
    IF piece = bucket.quantity THEN
      DELETE FROM inventory.stock_status_levels WHERE id = bucket.id;
    ELSE
      UPDATE inventory.stock_status_levels SET quantity = quantity - piece, updated_at = now() WHERE id = bucket.id;
    END IF;
    INSERT INTO inventory.stock_status_moves (tenant_id, item_id, location_id, from_status, to_status, quantity, note, movement_id, created_by)
      VALUES (NEW.tenant_id, NEW.item_id, NEW.location_id, bucket.status, 'gone', piece, NEW.reason, NEW.id, auth.uid());
    over := over - piece;
  END LOOP;
  RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS status_follows_stock ON inventory.movements;
CREATE TRIGGER status_follows_stock AFTER INSERT ON inventory.movements
  FOR EACH ROW WHEN (NEW.change < 0 AND NEW.location_id IS NOT NULL)
  EXECUTE FUNCTION inventory.on_movement_status();

-- take_stock picks places itself: for a sale, take only good stock at each place.
CREATE OR REPLACE FUNCTION inventory.take_stock(p_tenant uuid, p_item uuid, p_quantity integer, p_cost numeric, p_reason text, p_invoice uuid, p_bill uuid, p_prefer uuid, p_count uuid)
 RETURNS inventory.movements
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
  spot RECORD;
  moved inventory.movements;
  piece INT;
  remaining INT := p_quantity;
  cost_left NUMERIC := p_cost;
  total NUMERIC := 0;
  is_sale BOOLEAN := p_invoice IS NOT NULL OR coalesce(p_reason, '') LIKE 'Delivery %';
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Quantity must be more than zero';
  END IF;
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF stock.quantity < p_quantity THEN
    RAISE EXCEPTION 'Only % of % in stock', stock.quantity, stock.name;
  END IF;

  FOR spot IN
    SELECT s.location_id,
      CASE WHEN is_sale THEN s.quantity - inventory.held_at(s.item_id, s.location_id) ELSE s.quantity END AS quantity
    FROM inventory.stock_levels s JOIN inventory.locations l ON l.id = s.location_id
    WHERE s.item_id = stock.id AND s.quantity > 0 AND l.kind <> 'transit'
    ORDER BY coalesce(s.location_id = p_prefer, false) DESC, l.is_main DESC, l.name
  LOOP
    EXIT WHEN remaining = 0;
    CONTINUE WHEN spot.quantity <= 0;
    piece := least(remaining, spot.quantity);
    moved := inventory.move_stock_at(p_tenant, stock.id, spot.location_id, -piece,
      CASE WHEN p_cost IS NULL THEN NULL WHEN piece = remaining THEN cost_left
        ELSE round(p_cost * piece / p_quantity, 2) END,
      p_reason, p_invoice, p_bill, p_count);
    remaining := remaining - piece;
    total := total + moved.cost;
    cost_left := cost_left - moved.cost;
  END LOOP;

  IF remaining > 0 THEN
    IF is_sale THEN
      RAISE EXCEPTION 'Only % good of % in stock: the rest is damaged, in quarantine or on hold', p_quantity - remaining, stock.name;
    END IF;
    RAISE EXCEPTION 'Only % of % in stock', p_quantity - remaining, stock.name;
  END IF;
  moved.change := -p_quantity;
  moved.cost := total;
  RETURN moved;
END;
$function$;

-- Move units between good and a held status at one place.
CREATE OR REPLACE FUNCTION inventory.change_stock_status(p_tenant uuid, p_item uuid, p_location uuid, p_from text, p_to text, p_quantity integer, p_note text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  stock inventory.items;
  level integer;
  have integer;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from NOT IN ('good', 'damaged', 'quarantine', 'on_hold') OR p_to NOT IN ('good', 'damaged', 'quarantine', 'on_hold') THEN
    RAISE EXCEPTION 'Choose good, damaged, quarantine or on hold';
  END IF;
  IF p_from = p_to THEN
    RAISE EXCEPTION 'Choose a different status';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Quantity must be more than zero';
  END IF;
  IF length(coalesce(p_note, '')) > 500 THEN
    RAISE EXCEPTION 'Keep the note under 500 characters';
  END IF;
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  SELECT coalesce(quantity, 0) INTO level FROM inventory.stock_levels WHERE item_id = p_item AND location_id = p_location;
  level := coalesce(level, 0);

  IF p_from = 'good' THEN
    have := level - inventory.held_at(p_item, p_location);
  ELSE
    SELECT coalesce(quantity, 0) INTO have FROM inventory.stock_status_levels
      WHERE item_id = p_item AND location_id = p_location AND status = p_from;
    have := coalesce(have, 0);
  END IF;
  IF have < p_quantity THEN
    RAISE EXCEPTION 'Only % % here', have, inventory.status_word(p_from);
  END IF;

  IF p_from <> 'good' THEN
    IF have = p_quantity THEN
      DELETE FROM inventory.stock_status_levels
        WHERE item_id = p_item AND location_id = p_location AND status = p_from;
    ELSE
      UPDATE inventory.stock_status_levels SET quantity = quantity - p_quantity, updated_at = now()
        WHERE item_id = p_item AND location_id = p_location AND status = p_from;
    END IF;
  END IF;
  IF p_to <> 'good' THEN
    INSERT INTO inventory.stock_status_levels (tenant_id, item_id, location_id, status, quantity)
      VALUES (p_tenant, p_item, p_location, p_to, p_quantity)
      ON CONFLICT (item_id, location_id, status)
      DO UPDATE SET quantity = inventory.stock_status_levels.quantity + EXCLUDED.quantity, updated_at = now();
  END IF;
  INSERT INTO inventory.stock_status_moves (tenant_id, item_id, location_id, from_status, to_status, quantity, note, created_by)
    VALUES (p_tenant, p_item, p_location, p_from, p_to, p_quantity, nullif(trim(p_note), ''), auth.uid());
  RETURN inventory.item_statuses(p_tenant, p_item);
END;
$function$;

-- What the item drawer shows: good and held stock at each place, and the latest status changes.
CREATE OR REPLACE FUNCTION inventory.item_statuses(p_tenant uuid, p_item uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  RETURN jsonb_build_object(
    'places', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'location_id', l.id, 'location', l.name, 'on_hand', s.quantity,
        'damaged', coalesce(h.damaged, 0), 'quarantine', coalesce(h.quarantine, 0), 'on_hold', coalesce(h.on_hold, 0),
        'good', s.quantity - coalesce(h.damaged, 0) - coalesce(h.quarantine, 0) - coalesce(h.on_hold, 0))
        ORDER BY l.is_main DESC, l.name)
      FROM inventory.stock_levels s
      JOIN inventory.locations l ON l.id = s.location_id
      LEFT JOIN LATERAL (
        SELECT sum(quantity) FILTER (WHERE status = 'damaged') AS damaged,
               sum(quantity) FILTER (WHERE status = 'quarantine') AS quarantine,
               sum(quantity) FILTER (WHERE status = 'on_hold') AS on_hold
        FROM inventory.stock_status_levels x WHERE x.item_id = s.item_id AND x.location_id = s.location_id) h ON true
      WHERE s.item_id = p_item AND (s.quantity > 0 OR h.damaged IS NOT NULL OR h.quarantine IS NOT NULL OR h.on_hold IS NOT NULL)), '[]'::jsonb),
    'moves', coalesce((
      SELECT jsonb_agg(jsonb_build_object('at', m.created_at, 'location', l.name, 'from', m.from_status, 'to', m.to_status,
               'quantity', m.quantity, 'note', m.note) ORDER BY m.created_at DESC)
      FROM (SELECT * FROM inventory.stock_status_moves WHERE item_id = p_item ORDER BY created_at DESC LIMIT 15) m
      LEFT JOIN inventory.locations l ON l.id = m.location_id), '[]'::jsonb));
END;
$function$;

REVOKE ALL ON FUNCTION inventory.on_movement_status() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.held_at(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.change_stock_status(uuid, uuid, uuid, text, text, integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.item_statuses(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.change_stock_status(uuid, uuid, uuid, text, text, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.item_statuses(uuid, uuid) TO authenticated;
