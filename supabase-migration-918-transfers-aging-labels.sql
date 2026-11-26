-- 918: Inventory transfers with an in-transit stage, a stock aging and slow-moving report, and barcode labels.
--
-- What already existed and is kept:
-- * inventory.transfers + inventory.transfer_stock (migration 043/043a): an instant move between two places, used by the
--   Warehouses page (Railway inventory-service POST /transfers) and by put-away (858, procure.putaway_confirm). Its
--   signature and behaviour stay the same. It now also refuses the in-transit place as a source or target.
--   Old transfers keep working: the new status column defaults to 'done'.
-- * Stock lives per place in inventory.stock_levels and the sum of the levels is the item quantity. To keep that true
--   while goods are on the road, each company gets one hidden place of kind 'transit' ("In transit"). Dispatch moves
--   stock from the source into it and receiving moves it on to the target, so value and the books stay unchanged.
--   * inventory.list_locations leaves the transit place out (warehouse pickers, counts, goods in never see it).
--   * inventory.take_stock no longer draws from it, so sales and issues cannot use stock that is on the road.
--   * Movements on the transit legs carry no transfer_id, so the Warehouses page "Recent moves" list (which shows the
--     positive movements of a transfer) shows what arrived, once.
--
-- New tables: inventory.transfer_lines (sent, received, returned, lost per item) and inventory.transfer_events.
-- New RPCs (all inventory schema, tenant first):
--   transfer_overview, transfer_get, transfer_stock_at, transfer_save, transfer_dispatch, transfer_receive,
--   transfer_close_short, transfer_cancel, transfer_delete, stock_aging, label_sources.
-- Lost in transit is written off like a stock adjustment (Dr 5100 / Cr 1400) and needs a manager.

-- Tables ------------------------------------------------------------------------------------------------

ALTER TABLE inventory.locations ADD COLUMN IF NOT EXISTS kind TEXT NOT NULL DEFAULT 'site';
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'locations_kind_check' AND conrelid = 'inventory.locations'::regclass) THEN
    ALTER TABLE inventory.locations ADD CONSTRAINT locations_kind_check CHECK (kind IN ('site', 'transit'));
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS locations_one_transit ON inventory.locations (tenant_id) WHERE kind = 'transit';

ALTER TABLE inventory.transfers
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'done',
  ADD COLUMN IF NOT EXISTS expected_on DATE,
  ADD COLUMN IF NOT EXISTS carrier TEXT,
  ADD COLUMN IF NOT EXISTS tracking_ref TEXT,
  ADD COLUMN IF NOT EXISTS shipped_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS shipped_by UUID,
  ADD COLUMN IF NOT EXISTS received_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS received_by UUID,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'transfers_status_check' AND conrelid = 'inventory.transfers'::regclass) THEN
    ALTER TABLE inventory.transfers ADD CONSTRAINT transfers_status_check CHECK (status IN ('draft', 'in_transit', 'done', 'cancelled'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'transfers_carrier_check' AND conrelid = 'inventory.transfers'::regclass) THEN
    ALTER TABLE inventory.transfers ADD CONSTRAINT transfers_carrier_check CHECK (length(carrier) <= 80 AND length(tracking_ref) <= 120);
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_transfers_tenant_status ON inventory.transfers (tenant_id, status);

CREATE TABLE IF NOT EXISTS inventory.transfer_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  transfer_id UUID NOT NULL REFERENCES inventory.transfers(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  quantity INT NOT NULL CHECK (quantity > 0),
  received INT NOT NULL DEFAULT 0 CHECK (received >= 0),
  returned INT NOT NULL DEFAULT 0 CHECK (returned >= 0),
  lost INT NOT NULL DEFAULT 0 CHECK (lost >= 0),
  CHECK (received + returned + lost <= quantity),
  UNIQUE (transfer_id, item_id)
);
CREATE INDEX IF NOT EXISTS transfer_lines_tenant_idx ON inventory.transfer_lines (tenant_id);
CREATE INDEX IF NOT EXISTS transfer_lines_item_idx ON inventory.transfer_lines (item_id);

CREATE TABLE IF NOT EXISTS inventory.transfer_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  transfer_id UUID NOT NULL REFERENCES inventory.transfers(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('created', 'updated', 'dispatched', 'received', 'returned', 'lost', 'cancelled')),
  lines JSONB,
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS transfer_events_transfer_idx ON inventory.transfer_events (transfer_id, created_at);
CREATE INDEX IF NOT EXISTS transfer_events_tenant_idx ON inventory.transfer_events (tenant_id);

ALTER TABLE inventory.transfer_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.transfer_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON inventory.transfer_lines, inventory.transfer_events FROM anon, authenticated;
GRANT SELECT ON inventory.transfer_lines, inventory.transfer_events TO authenticated;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['transfer_lines', 'transfer_events'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON inventory.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON inventory.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;

-- Existing functions, kept with one small change each ---------------------------------------------------------------

-- Same as before, without the hidden in-transit place
CREATE OR REPLACE FUNCTION inventory.list_locations(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  PERFORM inventory.main_location(p_tenant);
  RETURN (
    SELECT coalesce(json_agg(r ORDER BY r.is_main DESC, r.active DESC, r.name), '[]'::json) FROM (
      SELECT l.id, l.name, l.is_main, l.active, l.created_at,
        count(s.item_id) FILTER (WHERE s.quantity > 0) AS items,
        coalesce(sum(s.quantity), 0) AS quantity,
        coalesce(round(sum(CASE WHEN i.quantity > 0 THEN i.stock_value * s.quantity / i.quantity ELSE 0 END), 2), 0) AS value
      FROM inventory.locations l
      LEFT JOIN inventory.stock_levels s ON s.location_id = l.id
      LEFT JOIN inventory.items i ON i.id = s.item_id
      WHERE l.tenant_id = p_tenant AND l.kind <> 'transit'
      GROUP BY l.id
    ) r
  );
END;
$function$;

-- Same as before; stock on the road is not drawn for sales or issues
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
    SELECT s.location_id, s.quantity
    FROM inventory.stock_levels s JOIN inventory.locations l ON l.id = s.location_id
    WHERE s.item_id = stock.id AND s.quantity > 0 AND l.kind <> 'transit'
    ORDER BY coalesce(s.location_id = p_prefer, false) DESC, l.is_main DESC, l.name
  LOOP
    EXIT WHEN remaining = 0;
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
    RAISE EXCEPTION 'Only % of % in stock', p_quantity - remaining, stock.name;
  END IF;
  moved.change := -p_quantity;
  moved.cost := total;
  RETURN moved;
END;
$function$;

-- Same as before (put-away 858 calls it); the in-transit place can't be picked
CREATE OR REPLACE FUNCTION inventory.transfer_stock(p_tenant uuid, p_from uuid, p_to uuid, p_lines jsonb, p_note text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  source inventory.locations;
  target inventory.locations;
  line RECORD;
  here INT;
  wanted INT;
  found_count INT;
  next_number INT;
  moved_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO source FROM inventory.locations WHERE id = p_from AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Choose where the stock is moving from';
  END IF;
  SELECT * INTO target FROM inventory.locations WHERE id = p_to AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Choose where the stock is going';
  END IF;
  IF source.kind = 'transit' OR target.kind = 'transit' THEN
    RAISE EXCEPTION 'Stock in transit moves with its transfer. Receive it on the Transfers page';
  END IF;
  IF source.id = target.id THEN
    RAISE EXCEPTION 'Choose two different places';
  END IF;
  IF NOT target.active THEN
    RAISE EXCEPTION '% is archived', target.name;
  END IF;
  IF length(p_note) > 500 THEN
    RAISE EXCEPTION 'Keep the note under 500 characters';
  END IF;
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one item';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    WHERE coalesce(l->>'item_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      OR coalesce(l->>'quantity', '') !~ '^\d{1,9}$' OR (l->>'quantity')::int <= 0
  ) THEN
    RAISE EXCEPTION 'Each line needs an item and a whole quantity above zero';
  END IF;

  -- Items are locked in a fixed order, the same way stock changes lock them
  SELECT count(DISTINCT l->>'item_id') INTO wanted FROM jsonb_array_elements(p_lines) l;
  SELECT count(*) INTO found_count FROM (
    SELECT id FROM inventory.items
    WHERE tenant_id = p_tenant AND id IN (SELECT (l->>'item_id')::uuid FROM jsonb_array_elements(p_lines) l)
    ORDER BY id FOR UPDATE
  ) locked;
  IF found_count <> wanted THEN
    RAISE EXCEPTION 'Item not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4301));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM inventory.transfers WHERE tenant_id = p_tenant;
  INSERT INTO inventory.transfers (tenant_id, number, from_location, to_location, note, created_by)
    VALUES (p_tenant, next_number, source.id, target.id, nullif(btrim(p_note), ''), auth.uid())
    RETURNING id INTO moved_id;

  FOR line IN
    SELECT i.id, i.name, sum((l->>'quantity')::int)::int AS quantity
    FROM jsonb_array_elements(p_lines) l JOIN inventory.items i ON i.id = (l->>'item_id')::uuid
    GROUP BY i.id ORDER BY i.id
  LOOP
    SELECT quantity INTO here FROM inventory.stock_levels WHERE item_id = line.id AND location_id = source.id FOR UPDATE;
    IF coalesce(here, 0) < line.quantity THEN
      RAISE EXCEPTION 'Only % of % at %', coalesce(here, 0), line.name, source.name;
    END IF;
    UPDATE inventory.stock_levels SET quantity = quantity - line.quantity WHERE item_id = line.id AND location_id = source.id;
    INSERT INTO inventory.stock_levels AS s (tenant_id, item_id, location_id, quantity)
      VALUES (p_tenant, line.id, target.id, line.quantity)
      ON CONFLICT (item_id, location_id) DO UPDATE SET quantity = s.quantity + EXCLUDED.quantity;
    INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason, location_id, transfer_id) VALUES
      (p_tenant, line.id, -line.quantity, 0, 'Transfer ' || next_number || ': moved to ' || target.name, source.id, moved_id),
      (p_tenant, line.id, line.quantity, 0, 'Transfer ' || next_number || ': moved from ' || source.name, target.id, moved_id);
  END LOOP;

  RETURN json_build_object('id', moved_id, 'number', next_number, 'items', wanted);
END;
$function$;

-- Helpers -------------------------------------------------------------------------------------------------

-- The company's hidden in-transit place, made the first time it is needed
CREATE OR REPLACE FUNCTION inventory.transit_location(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  SELECT id INTO v_id FROM inventory.locations WHERE tenant_id = p_tenant AND kind = 'transit';
  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4918));
    SELECT id INTO v_id FROM inventory.locations WHERE tenant_id = p_tenant AND kind = 'transit';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO inventory.locations (tenant_id, name, is_main, active, kind)
      SELECT p_tenant, CASE WHEN EXISTS (SELECT 1 FROM inventory.locations WHERE tenant_id = p_tenant AND lower(name) = 'in transit')
        THEN 'In transit ' || substr(gen_random_uuid()::text, 1, 4) ELSE 'In transit' END, false, true, 'transit'
      RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Moves stock between two places for a transfer leg. Callers lock the items first, in id order.
CREATE OR REPLACE FUNCTION inventory.tr_move(p_tenant UUID, p_item UUID, p_from UUID, p_to UUID, p_qty INT,
  p_reason_out TEXT, p_reason_in TEXT, p_link_out UUID, p_link_in UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE here INT; v_name TEXT; v_place TEXT;
BEGIN
  IF p_qty <= 0 THEN RETURN; END IF;
  SELECT quantity INTO here FROM inventory.stock_levels WHERE item_id = p_item AND location_id = p_from FOR UPDATE;
  IF coalesce(here, 0) < p_qty THEN
    SELECT name INTO v_name FROM inventory.items WHERE id = p_item;
    SELECT name INTO v_place FROM inventory.locations WHERE id = p_from;
    RAISE EXCEPTION 'Only % of % at %', coalesce(here, 0), v_name, v_place;
  END IF;
  UPDATE inventory.stock_levels SET quantity = quantity - p_qty WHERE item_id = p_item AND location_id = p_from;
  INSERT INTO inventory.stock_levels AS s (tenant_id, item_id, location_id, quantity)
    VALUES (p_tenant, p_item, p_to, p_qty)
    ON CONFLICT (item_id, location_id) DO UPDATE SET quantity = s.quantity + EXCLUDED.quantity;
  INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason, location_id, transfer_id) VALUES
    (p_tenant, p_item, -p_qty, 0, p_reason_out, p_from, p_link_out),
    (p_tenant, p_item, p_qty, 0, p_reason_in, p_to, p_link_in);
END;
$$;

-- Parses [{item_id, quantity}] into one row per item (quantities added up); raises on bad input
CREATE OR REPLACE FUNCTION inventory.tr_lines(p_lines JSONB)
RETURNS TABLE (item_id UUID, quantity INT)
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one item';
  END IF;
  IF jsonb_array_length(p_lines) > 500 THEN RAISE EXCEPTION 'Add up to 500 lines at a time'; END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) l
    WHERE coalesce(l->>'item_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      OR coalesce(l->>'quantity', '') !~ '^\d{1,9}$'
  ) THEN
    RAISE EXCEPTION 'Each line needs an item and a whole quantity';
  END IF;
  RETURN QUERY SELECT (l->>'item_id')::uuid, sum((l->>'quantity')::int)::int
    FROM jsonb_array_elements(p_lines) l GROUP BY 1 HAVING sum((l->>'quantity')::int) > 0;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.tr_lock_items(p_transfer UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM 1 FROM inventory.items i
  WHERE i.id IN (SELECT tl.item_id FROM inventory.transfer_lines tl WHERE tl.transfer_id = p_transfer)
  ORDER BY i.id FOR UPDATE;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.tr_event(p_tenant UUID, p_transfer UUID, p_kind TEXT, p_lines JSONB, p_note TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO inventory.transfer_events (tenant_id, transfer_id, kind, lines, note, created_by)
  VALUES (p_tenant, p_transfer, p_kind, p_lines, nullif(btrim(coalesce(p_note, '')), ''), auth.uid());
$$;

-- Reads -------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.transfer_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_transit UUID;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT id INTO v_transit FROM inventory.locations WHERE tenant_id = p_tenant AND kind = 'transit';
  RETURN json_build_object(
    'places', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main, 'active', l.active)
        ORDER BY l.is_main DESC, l.active DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.kind <> 'transit'), '[]'::json),
    'transit', (SELECT json_build_object('units', coalesce(sum(s.quantity), 0),
        'value', coalesce(round(sum(CASE WHEN i.quantity > 0 THEN i.stock_value * s.quantity / i.quantity ELSE 0 END), 2), 0))
      FROM inventory.stock_levels s JOIN inventory.items i ON i.id = s.item_id
      WHERE s.location_id = v_transit AND s.quantity > 0),
    'transfers', coalesce((SELECT json_agg(r ORDER BY r.sort_key DESC, r.number DESC) FROM (
      SELECT t.id, t.number, t.status, t.note, t.created_at, t.expected_on, t.carrier, t.tracking_ref, t.shipped_at, t.received_at,
        t.from_location, t.to_location, f.name AS from_name, d.name AS to_name,
        CASE t.status WHEN 'in_transit' THEN 3 WHEN 'draft' THEN 2 ELSE 1 END * 10000000000::bigint
          + extract(epoch FROM t.created_at)::bigint AS sort_key,
        (t.status = 'in_transit' AND t.expected_on < current_date) AS overdue,
        coalesce(tl.lines, mv.lines, 0) AS lines,
        coalesce(tl.units, mv.units, 0) AS units,
        coalesce(tl.outstanding, 0) AS outstanding,
        coalesce(tl.received, mv.units, 0) AS received,
        coalesce(tl.summary, mv.summary) AS summary,
        tl.lines IS NOT NULL AS staged
      FROM inventory.transfers t
      JOIN inventory.locations f ON f.id = t.from_location
      JOIN inventory.locations d ON d.id = t.to_location
      LEFT JOIN LATERAL (
        SELECT count(*)::int AS lines, sum(x.quantity)::int AS units, sum(x.received)::int AS received,
          sum(x.quantity - x.received - x.returned - x.lost)::int AS outstanding,
          string_agg(x.quantity || ' × ' || i.name, ', ' ORDER BY i.name) AS summary
        FROM inventory.transfer_lines x JOIN inventory.items i ON i.id = x.item_id WHERE x.transfer_id = t.id
        HAVING count(*) > 0
      ) tl ON true
      LEFT JOIN LATERAL (
        SELECT count(*)::int AS lines, sum(m.change)::int AS units,
          string_agg(m.change || ' × ' || i.name, ', ' ORDER BY i.name) AS summary
        FROM inventory.movements m JOIN inventory.items i ON i.id = m.item_id
        WHERE m.transfer_id = t.id AND m.change > 0
        HAVING count(*) > 0
      ) mv ON tl.lines IS NULL
      WHERE t.tenant_id = p_tenant
      ORDER BY sort_key DESC LIMIT 300
    ) r), '[]'::json),
    'counts', (SELECT json_build_object(
        'draft', count(*) FILTER (WHERE status = 'draft'),
        'in_transit', count(*) FILTER (WHERE status = 'in_transit'),
        'overdue', count(*) FILTER (WHERE status = 'in_transit' AND expected_on < current_date),
        'done', count(*) FILTER (WHERE status = 'done'),
        'cancelled', count(*) FILTER (WHERE status = 'cancelled'))
      FROM inventory.transfers WHERE tenant_id = p_tenant)
  );
END;
$$;

CREATE OR REPLACE FUNCTION inventory.transfer_get(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t inventory.transfers;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'id', t.id, 'number', t.number, 'status', t.status, 'note', t.note, 'created_at', t.created_at,
    'expected_on', t.expected_on, 'carrier', t.carrier, 'tracking_ref', t.tracking_ref,
    'shipped_at', t.shipped_at, 'received_at', t.received_at,
    'shipped_by', CASE WHEN t.shipped_by IS NOT NULL THEN inventory.rt_user_name(t.shipped_by) END,
    'received_by', CASE WHEN t.received_by IS NOT NULL THEN inventory.rt_user_name(t.received_by) END,
    'created_by', CASE WHEN t.created_by IS NOT NULL THEN inventory.rt_user_name(t.created_by) END,
    'from_location', t.from_location, 'to_location', t.to_location,
    'from_name', (SELECT name FROM inventory.locations WHERE id = t.from_location),
    'to_name', (SELECT name FROM inventory.locations WHERE id = t.to_location),
    'overdue', t.status = 'in_transit' AND t.expected_on < current_date,
    'staged', EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id),
    'lines', coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'barcode', i.barcode,
        'quantity', x.quantity, 'received', x.received, 'returned', x.returned, 'lost', x.lost,
        'outstanding', x.quantity - x.received - x.returned - x.lost,
        'at_source', coalesce((SELECT quantity FROM inventory.stock_levels WHERE item_id = i.id AND location_id = t.from_location), 0),
        'unit_cost', i.avg_cost) ORDER BY i.name)
      FROM inventory.transfer_lines x JOIN inventory.items i ON i.id = x.item_id WHERE x.transfer_id = t.id),
      -- An instant transfer made by transfer_stock has no lines table rows: read what arrived
      (SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'barcode', i.barcode,
        'quantity', m.change, 'received', m.change, 'returned', 0, 'lost', 0, 'outstanding', 0, 'at_source', null, 'unit_cost', i.avg_cost) ORDER BY i.name)
      FROM inventory.movements m JOIN inventory.items i ON i.id = m.item_id WHERE m.transfer_id = t.id AND m.change > 0), '[]'::json),
    'events', coalesce((SELECT json_agg(json_build_object('kind', e.kind, 'note', e.note, 'lines', e.lines, 'at', e.created_at,
        'by', CASE WHEN e.created_by IS NOT NULL THEN inventory.rt_user_name(e.created_by) END) ORDER BY e.created_at, e.id)
      FROM inventory.transfer_events e WHERE e.transfer_id = t.id), '[]'::json)
  );
END;
$$;

-- What a place holds, for picking lines
CREATE OR REPLACE FUNCTION inventory.transfer_stock_at(p_tenant UUID, p_location UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant AND kind <> 'transit') THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'barcode', i.barcode,
      'quantity', s.quantity) ORDER BY i.name)
    FROM inventory.stock_levels s JOIN inventory.items i ON i.id = s.item_id
    WHERE s.location_id = p_location AND s.quantity > 0), '[]'::json);
END;
$$;

-- Writes ------------------------------------------------------------------------------------------------

-- Create or edit a draft: {from_location, to_location, lines:[{item_id, quantity}], note, expected_on, carrier, tracking_ref}
CREATE OR REPLACE FUNCTION inventory.transfer_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t inventory.transfers; source inventory.locations; target inventory.locations;
  v_id UUID; v_number INT; v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_carrier TEXT := nullif(btrim(coalesce(p_data->>'carrier', '')), '');
  v_track TEXT := nullif(btrim(coalesce(p_data->>'tracking_ref', '')), '');
  v_expected DATE; v_wanted INT; v_found INT; v_lines JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF t.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be changed. This one is %', replace(t.status, '_', ' '); END IF;
  END IF;
  IF coalesce(p_data->>'from_location', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose where the stock is moving from'; END IF;
  IF coalesce(p_data->>'to_location', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose where the stock is going'; END IF;
  SELECT * INTO source FROM inventory.locations WHERE id = (p_data->>'from_location')::uuid AND tenant_id = p_tenant AND kind <> 'transit';
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the stock is moving from'; END IF;
  SELECT * INTO target FROM inventory.locations WHERE id = (p_data->>'to_location')::uuid AND tenant_id = p_tenant AND kind <> 'transit';
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the stock is going'; END IF;
  IF source.id = target.id THEN RAISE EXCEPTION 'Choose two different places'; END IF;
  IF NOT target.active THEN RAISE EXCEPTION '% is archived', target.name; END IF;
  IF length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF length(v_carrier) > 80 THEN RAISE EXCEPTION 'Keep the carrier under 80 characters'; END IF;
  IF length(v_track) > 120 THEN RAISE EXCEPTION 'Keep the tracking reference under 120 characters'; END IF;
  IF coalesce(p_data->>'expected_on', '') <> '' THEN
    IF p_data->>'expected_on' !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'Enter the expected date as a date'; END IF;
    v_expected := (p_data->>'expected_on')::date;
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', w.item_id, 'quantity', w.quantity)), '[]'::jsonb), count(*)
    INTO v_lines, v_wanted FROM inventory.tr_lines(p_data->'lines') w;
  IF v_wanted = 0 THEN RAISE EXCEPTION 'Add at least one item with a quantity'; END IF;
  SELECT count(*) INTO v_found FROM inventory.items i
    JOIN jsonb_to_recordset(v_lines) w(item_id UUID, quantity INT) ON w.item_id = i.id WHERE i.tenant_id = p_tenant;
  IF v_found <> v_wanted THEN RAISE EXCEPTION 'Item not found'; END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4301));
    SELECT coalesce(max(number), 0) + 1 INTO v_number FROM inventory.transfers WHERE tenant_id = p_tenant;
    INSERT INTO inventory.transfers (tenant_id, number, from_location, to_location, note, created_by, status, expected_on, carrier, tracking_ref)
      VALUES (p_tenant, v_number, source.id, target.id, v_note, auth.uid(), 'draft', v_expected, v_carrier, v_track)
      RETURNING id INTO v_id;
    PERFORM inventory.tr_event(p_tenant, v_id, 'created', NULL, NULL);
  ELSE
    v_id := t.id; v_number := t.number;
    UPDATE inventory.transfers SET from_location = source.id, to_location = target.id, note = v_note, expected_on = v_expected,
      carrier = v_carrier, tracking_ref = v_track, updated_at = now()
    WHERE id = v_id;
    DELETE FROM inventory.transfer_lines x WHERE x.transfer_id = v_id AND x.item_id NOT IN (SELECT w.item_id FROM jsonb_to_recordset(v_lines) w(item_id UUID, quantity INT));
    PERFORM inventory.tr_event(p_tenant, v_id, 'updated', NULL, NULL);
  END IF;
  INSERT INTO inventory.transfer_lines AS x (tenant_id, transfer_id, item_id, quantity)
    SELECT p_tenant, v_id, w.item_id, w.quantity FROM jsonb_to_recordset(v_lines) w(item_id UUID, quantity INT)
    ON CONFLICT (transfer_id, item_id) DO UPDATE SET quantity = EXCLUDED.quantity;
  RETURN json_build_object('id', v_id, 'number', v_number, 'items', v_wanted);
END;
$$;

-- Send it: stock leaves the source and is on the road until received
CREATE OR REPLACE FUNCTION inventory.transfer_dispatch(p_tenant UUID, p_id UUID, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t inventory.transfers; line RECORD; v_transit UUID; v_to TEXT; v_from TEXT; v_units INT := 0;
  v_carrier TEXT := nullif(btrim(coalesce(p_data->>'carrier', '')), '');
  v_track TEXT := nullif(btrim(coalesce(p_data->>'tracking_ref', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be sent. This one is %', replace(t.status, '_', ' '); END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id) THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  IF length(v_carrier) > 80 THEN RAISE EXCEPTION 'Keep the carrier under 80 characters'; END IF;
  IF length(v_track) > 120 THEN RAISE EXCEPTION 'Keep the tracking reference under 120 characters'; END IF;
  IF NOT (SELECT active FROM inventory.locations WHERE id = t.to_location) THEN
    RAISE EXCEPTION '% is archived', (SELECT name FROM inventory.locations WHERE id = t.to_location);
  END IF;
  SELECT name INTO v_from FROM inventory.locations WHERE id = t.from_location;
  SELECT name INTO v_to FROM inventory.locations WHERE id = t.to_location;
  v_transit := inventory.transit_location(p_tenant);
  PERFORM inventory.tr_lock_items(t.id);
  FOR line IN SELECT item_id, quantity FROM inventory.transfer_lines WHERE transfer_id = t.id ORDER BY item_id LOOP
    -- Source leg keeps the transfer link (it is the stock leaving); the transit leg does not
    PERFORM inventory.tr_move(p_tenant, line.item_id, t.from_location, v_transit, line.quantity,
      'Transfer ' || t.number || ': sent to ' || v_to, 'Transfer ' || t.number || ': in transit from ' || v_from || ' to ' || v_to,
      t.id, NULL);
    v_units := v_units + line.quantity;
  END LOOP;
  UPDATE inventory.transfers SET status = 'in_transit', shipped_at = now(), shipped_by = auth.uid(), updated_at = now(),
    carrier = coalesce(v_carrier, carrier), tracking_ref = coalesce(v_track, tracking_ref)
  WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, 'dispatched', NULL, p_data->>'note');
  RETURN json_build_object('id', t.id, 'number', t.number, 'units', v_units);
END;
$$;

-- Receive some or all of what is on the road. p_lines null receives everything outstanding.
CREATE OR REPLACE FUNCTION inventory.transfer_receive(p_tenant UUID, p_id UUID, p_lines JSONB, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t inventory.transfers; line RECORD; v_transit UUID; v_from TEXT; v_units INT := 0; v_left INT; v_done JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status <> 'in_transit' THEN RAISE EXCEPTION 'Only stock in transit can be received'; END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  v_transit := inventory.transit_location(p_tenant);
  SELECT name INTO v_from FROM inventory.locations WHERE id = t.from_location;
  PERFORM inventory.tr_lock_items(t.id);

  IF p_lines IS NOT NULL AND jsonb_typeof(p_lines) = 'array' THEN
    IF EXISTS (SELECT 1 FROM inventory.tr_lines(p_lines) w
      WHERE NOT EXISTS (SELECT 1 FROM inventory.transfer_lines x WHERE x.transfer_id = t.id AND x.item_id = w.item_id)) THEN
      RAISE EXCEPTION 'That item is not on this transfer';
    END IF;
  END IF;

  FOR line IN
    SELECT x.id, x.item_id, i.name, x.quantity - x.received - x.returned - x.lost AS outstanding,
      CASE WHEN p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN x.quantity - x.received - x.returned - x.lost
        ELSE coalesce((SELECT w.quantity FROM inventory.tr_lines(p_lines) w WHERE w.item_id = x.item_id), 0) END AS take
    FROM inventory.transfer_lines x JOIN inventory.items i ON i.id = x.item_id
    WHERE x.transfer_id = t.id ORDER BY x.item_id
  LOOP
    CONTINUE WHEN line.take <= 0;
    IF line.take > line.outstanding THEN
      RAISE EXCEPTION 'Only % of % is still on the way', line.outstanding, line.name;
    END IF;
    PERFORM inventory.tr_move(p_tenant, line.item_id, v_transit, t.to_location, line.take,
      'Transfer ' || t.number || ': arrived', 'Transfer ' || t.number || ': moved from ' || v_from, NULL, t.id);
    UPDATE inventory.transfer_lines SET received = received + line.take WHERE id = line.id;
    v_units := v_units + line.take;
    v_done := v_done || jsonb_build_object('item_id', line.item_id, 'name', line.name, 'quantity', line.take);
  END LOOP;
  IF v_units = 0 THEN RAISE EXCEPTION 'Enter how many arrived'; END IF;

  SELECT coalesce(sum(quantity - received - returned - lost), 0) INTO v_left FROM inventory.transfer_lines WHERE transfer_id = t.id;
  UPDATE inventory.transfers SET received_at = now(), received_by = auth.uid(), updated_at = now(),
    status = CASE WHEN v_left = 0 THEN 'done' ELSE status END
  WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, 'received', v_done, p_note);
  RETURN json_build_object('id', t.id, 'number', t.number, 'units', v_units, 'outstanding', v_left, 'status', CASE WHEN v_left = 0 THEN 'done' ELSE 'in_transit' END);
END;
$$;

-- Close a part-received transfer: what never arrived goes back to the source ('return') or is written off ('lost')
CREATE OR REPLACE FUNCTION inventory.transfer_close_short(p_tenant UUID, p_id UUID, p_action TEXT, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t inventory.transfers; line RECORD; v_transit UUID; v_to TEXT; v_units INT := 0; v_value NUMERIC := 0;
  moved inventory.movements; v_done JSONB := '[]'::jsonb;
BEGIN
  IF p_action = 'lost' THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  IF p_action NOT IN ('return', 'lost') THEN RAISE EXCEPTION 'Choose to send it back or write it off'; END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF p_action = 'lost' AND coalesce(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'Say what happened to the missing stock'; END IF;
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status <> 'in_transit' THEN RAISE EXCEPTION 'Only a transfer in transit can be closed'; END IF;
  v_transit := inventory.transit_location(p_tenant);
  SELECT name INTO v_to FROM inventory.locations WHERE id = t.to_location;
  PERFORM inventory.tr_lock_items(t.id);

  FOR line IN
    SELECT x.id, x.item_id, i.name, x.quantity - x.received - x.returned - x.lost AS outstanding
    FROM inventory.transfer_lines x JOIN inventory.items i ON i.id = x.item_id
    WHERE x.transfer_id = t.id AND x.quantity - x.received - x.returned - x.lost > 0 ORDER BY x.item_id
  LOOP
    IF p_action = 'return' THEN
      PERFORM inventory.tr_move(p_tenant, line.item_id, v_transit, t.from_location, line.outstanding,
        'Transfer ' || t.number || ': sent back', 'Transfer ' || t.number || ': returned from transit', NULL, NULL);
      UPDATE inventory.transfer_lines SET returned = returned + line.outstanding WHERE id = line.id;
    ELSE
      moved := inventory.move_stock_at(p_tenant, line.item_id, v_transit, -line.outstanding, NULL,
        'Transfer ' || t.number || ': lost in transit', NULL, NULL, NULL);
      IF moved.cost <> 0 THEN
        PERFORM accounting.insert_entry(p_tenant, current_date,
          'Stock lost in transit: transfer ' || t.number || ' (' || line.name || ')',
          'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '5100', moved.cost));
      END IF;
      v_value := v_value - moved.cost;
      UPDATE inventory.transfer_lines SET lost = lost + line.outstanding WHERE id = line.id;
    END IF;
    v_units := v_units + line.outstanding;
    v_done := v_done || jsonb_build_object('item_id', line.item_id, 'name', line.name, 'quantity', line.outstanding);
  END LOOP;

  UPDATE inventory.transfers SET status = CASE WHEN EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id AND (received > 0 OR lost > 0))
      THEN 'done' ELSE 'cancelled' END, updated_at = now()
  WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, CASE WHEN p_action = 'return' THEN 'returned' ELSE 'lost' END, v_done, p_note);
  RETURN json_build_object('id', t.id, 'number', t.number, 'units', v_units, 'written_off', round(v_value, 2),
    'status', (SELECT status FROM inventory.transfers WHERE id = t.id));
END;
$$;

-- Cancel a draft, or a transfer on the road that nothing has arrived from (everything goes back to the source)
CREATE OR REPLACE FUNCTION inventory.transfer_cancel(p_tenant UUID, p_id UUID, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t inventory.transfers; v_result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status = 'draft' THEN
    UPDATE inventory.transfers SET status = 'cancelled', updated_at = now() WHERE id = t.id;
    PERFORM inventory.tr_event(p_tenant, t.id, 'cancelled', NULL, p_note);
    RETURN json_build_object('id', t.id, 'number', t.number, 'status', 'cancelled');
  END IF;
  IF t.status <> 'in_transit' THEN RAISE EXCEPTION 'This transfer is already %', replace(t.status, '_', ' '); END IF;
  IF EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id AND (received > 0 OR lost > 0)) THEN
    RAISE EXCEPTION 'Some stock has arrived. Close the rest instead';
  END IF;
  v_result := inventory.transfer_close_short(p_tenant, p_id, 'return', 'Sent back because the transfer was cancelled');
  PERFORM inventory.tr_event(p_tenant, t.id, 'cancelled', NULL, p_note);
  RETURN v_result;
END;
$$;

-- Delete a draft, or a cancelled transfer that never moved stock. Anything that moved stock stays for the record.
CREATE OR REPLACE FUNCTION inventory.transfer_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t inventory.transfers;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT (t.status = 'draft' OR (t.status = 'cancelled' AND t.shipped_at IS NULL))
    OR EXISTS (SELECT 1 FROM inventory.movements WHERE transfer_id = t.id) THEN
    RAISE EXCEPTION 'Stock has moved on this transfer, so it stays on record. Cancel it instead';
  END IF;
  DELETE FROM inventory.transfers WHERE id = t.id AND tenant_id = p_tenant;
END;
$$;

-- Stock aging and slow movers --------------------------------------------------------------------------------
-- Age of what is on hand, first in first out: the units on hand are matched to the latest stock that came in
-- (receipts, returns, count gains; moves between places do not reset the age unless a place is chosen).
-- Units with no matching receipt are aged from when the item was created. Value is at average cost.
-- Slow: nothing went out in the slow window (default 90 days). Dead: nothing went out in a year.
CREATE OR REPLACE FUNCTION inventory.stock_aging(p_tenant UUID, p_location UUID DEFAULT NULL, p_slow_days INT DEFAULT 90)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_days INT := coalesce(p_slow_days, 90); v_transit UUID;
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF v_days < 7 OR v_days > 730 THEN RAISE EXCEPTION 'Choose a window between 7 and 730 days'; END IF;
  IF p_location IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant AND kind <> 'transit') THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  SELECT id INTO v_transit FROM inventory.locations WHERE tenant_id = p_tenant AND kind = 'transit';
  RETURN (
    WITH onhand AS (
      SELECT i.id, i.name, i.sku, i.unit, i.avg_cost, i.created_at, i.category_id,
        CASE WHEN p_location IS NULL THEN i.quantity
          ELSE coalesce((SELECT s.quantity FROM inventory.stock_levels s WHERE s.item_id = i.id AND s.location_id = p_location), 0) END AS qty
      FROM inventory.items i WHERE i.tenant_id = p_tenant
    ),
    inflow AS (
      SELECT m.item_id, m.change, m.created_at,
        sum(m.change) OVER (PARTITION BY m.item_id ORDER BY m.created_at DESC, m.id DESC) AS run
      FROM inventory.movements m JOIN onhand o ON o.id = m.item_id AND o.qty > 0
      WHERE m.tenant_id = p_tenant AND m.change > 0
        AND (CASE WHEN p_location IS NULL THEN m.transfer_id IS NULL AND m.location_id IS DISTINCT FROM v_transit
             ELSE m.location_id = p_location END)
    ),
    alloc AS (
      SELECT f.item_id, f.created_at,
        greatest(least(f.change, o.qty - (f.run - f.change)), 0) AS q
      FROM inflow f JOIN onhand o ON o.id = f.item_id
      WHERE f.run - f.change < o.qty
    ),
    aged AS (
      SELECT o.id,
        coalesce(sum(a.q) FILTER (WHERE current_date - a.created_at::date <= 30), 0) AS b30,
        coalesce(sum(a.q) FILTER (WHERE current_date - a.created_at::date BETWEEN 31 AND 90), 0) AS b90,
        coalesce(sum(a.q) FILTER (WHERE current_date - a.created_at::date BETWEEN 91 AND 180), 0) AS b180,
        coalesce(sum(a.q) FILTER (WHERE current_date - a.created_at::date BETWEEN 181 AND 365), 0) AS b365,
        coalesce(sum(a.q) FILTER (WHERE current_date - a.created_at::date > 365), 0) AS bover,
        o.qty - coalesce(sum(a.q), 0) AS untracked,
        CASE WHEN sum(a.q) > 0 THEN round(sum(a.q * (current_date - a.created_at::date)) / sum(a.q)) END AS avg_age
      FROM onhand o LEFT JOIN alloc a ON a.item_id = o.id
      WHERE o.qty > 0 GROUP BY o.id, o.qty
    ),
    outs AS (
      SELECT m.item_id, max(m.created_at) AS last_out,
        coalesce(-sum(m.change) FILTER (WHERE m.created_at >= now() - make_interval(days => v_days)), 0) AS out_window,
        coalesce(-sum(m.change) FILTER (WHERE m.created_at >= now() - interval '365 days'), 0) AS out_year
      FROM inventory.movements m
      WHERE m.tenant_id = p_tenant AND m.change < 0 AND m.transfer_id IS NULL AND m.count_id IS NULL
        AND m.location_id IS DISTINCT FROM v_transit AND (p_location IS NULL OR m.location_id = p_location)
      GROUP BY m.item_id
    ),
    ins AS (
      SELECT f.item_id, max(f.created_at) AS last_in FROM inflow f GROUP BY f.item_id
    ),
    res AS (
      SELECT o.id AS item_id, o.name, o.sku, o.unit, o.qty AS quantity, o.avg_cost,
        round(o.qty * o.avg_cost, 2) AS value,
        (SELECT name FROM inventory.categories c WHERE c.id = o.category_id) AS category,
        g.b30, g.b90, g.b180, g.b365,
        -- Units with no receipt on record are as old as the item
        g.bover + CASE WHEN g.untracked > 0 AND current_date - o.created_at::date > 365 THEN g.untracked ELSE 0 END AS bover,
        CASE WHEN g.untracked > 0 AND current_date - o.created_at::date <= 365 THEN g.untracked ELSE 0 END AS bunknown,
        coalesce(g.avg_age, current_date - o.created_at::date) AS avg_age,
        u.last_out, n.last_in,
        coalesce(u.out_window, 0) AS out_window, coalesce(u.out_year, 0) AS out_year,
        CASE WHEN coalesce(u.out_window, 0) > 0 THEN round(o.qty / (u.out_window::numeric / v_days)) END AS cover_days,
        CASE WHEN coalesce(u.out_year, 0) = 0 AND current_date - coalesce(n.last_in, o.created_at)::date > 365 THEN 'dead'
             WHEN coalesce(u.out_window, 0) = 0 AND current_date - coalesce(n.last_in, o.created_at)::date > v_days THEN 'slow'
             WHEN coalesce(u.out_window, 0) > 0 AND o.qty / (u.out_window::numeric / v_days) > 365 THEN 'excess'
             ELSE 'moving' END AS status
      FROM onhand o JOIN aged g ON g.id = o.id
      LEFT JOIN outs u ON u.item_id = o.id
      LEFT JOIN ins n ON n.item_id = o.id
    )
    SELECT json_build_object(
      'slow_days', v_days, 'location', p_location,
      'places', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name) ORDER BY l.is_main DESC, l.name)
        FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.kind <> 'transit' AND l.active), '[]'::json),
      'totals', (SELECT json_build_object(
          'items', count(*), 'units', coalesce(sum(quantity), 0), 'value', coalesce(sum(value), 0),
          'b30', coalesce(round(sum(b30 * avg_cost), 2), 0), 'b90', coalesce(round(sum(b90 * avg_cost), 2), 0),
          'b180', coalesce(round(sum(b180 * avg_cost), 2), 0), 'b365', coalesce(round(sum(b365 * avg_cost), 2), 0),
          'bover', coalesce(round(sum(bover * avg_cost), 2), 0), 'bunknown', coalesce(round(sum(bunknown * avg_cost), 2), 0),
          'slow_value', coalesce(sum(value) FILTER (WHERE status = 'slow'), 0),
          'dead_value', coalesce(sum(value) FILTER (WHERE status = 'dead'), 0),
          'excess_value', coalesce(sum(value) FILTER (WHERE status = 'excess'), 0),
          'slow', count(*) FILTER (WHERE status = 'slow'), 'dead', count(*) FILTER (WHERE status = 'dead'),
          'excess', count(*) FILTER (WHERE status = 'excess')) FROM res),
      'items', coalesce((SELECT json_agg(r ORDER BY r.value DESC, r.name) FROM (SELECT * FROM res ORDER BY value DESC LIMIT 3000) r), '[]'::json)
    )
  );
END;
$$;

-- Label printing --------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION inventory.label_sources(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'barcode', i.barcode,
        'price', i.price, 'unit', i.unit, 'quantity', i.quantity,
        'category', (SELECT c.name FROM inventory.categories c WHERE c.id = i.category_id)) ORDER BY i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json),
    'bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code, 'zone', b.zone, 'location', l.name,
        'location_id', l.id) ORDER BY l.name, b.sort_order, b.code)
      FROM procure.bins b JOIN inventory.locations l ON l.id = b.location_id
      WHERE b.tenant_id = p_tenant AND b.active), '[]'::json),
    'places', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.kind <> 'transit' AND l.active), '[]'::json)
  );
END;
$$;

-- Grants ----------------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION inventory.transit_location(UUID), inventory.tr_move(UUID, UUID, UUID, UUID, INT, TEXT, TEXT, UUID, UUID),
  inventory.tr_lines(JSONB), inventory.tr_lock_items(UUID), inventory.tr_event(UUID, UUID, TEXT, JSONB, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.transfer_overview(UUID), inventory.transfer_get(UUID, UUID), inventory.transfer_stock_at(UUID, UUID),
  inventory.transfer_save(UUID, UUID, JSONB), inventory.transfer_dispatch(UUID, UUID, JSONB), inventory.transfer_receive(UUID, UUID, JSONB, TEXT),
  inventory.transfer_close_short(UUID, UUID, TEXT, TEXT), inventory.transfer_cancel(UUID, UUID, TEXT), inventory.transfer_delete(UUID, UUID),
  inventory.stock_aging(UUID, UUID, INT), inventory.label_sources(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.transfer_overview(UUID), inventory.transfer_get(UUID, UUID), inventory.transfer_stock_at(UUID, UUID),
  inventory.transfer_save(UUID, UUID, JSONB), inventory.transfer_dispatch(UUID, UUID, JSONB), inventory.transfer_receive(UUID, UUID, JSONB, TEXT),
  inventory.transfer_close_short(UUID, UUID, TEXT, TEXT), inventory.transfer_cancel(UUID, UUID, TEXT), inventory.transfer_delete(UUID, UUID),
  inventory.stock_aging(UUID, UUID, INT), inventory.label_sources(UUID) TO authenticated;
