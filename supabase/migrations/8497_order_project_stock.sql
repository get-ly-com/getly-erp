-- 8497: stock set aside for a sales order or project (SAP sales order stock / project stock)
--
-- Stock reserves (8151) were notes: free text, no place, nothing stopped a sale taking the stock.
-- Now a reserve can be linked to a real sales order or project at a place, and then it holds:
--   held for others at a place = active linked reserves there, except those for the order or project now using stock
--   sales and deliveries cannot take stock held for another order or project
--   delivering the order uses up its reserve; "Use on project" takes it out for the project and books it as cost
--   reserves on cancelled orders, or done / cancelled projects, stop holding stock
-- Reserves with no place or link stay as before (a note). Rules, no AI.

ALTER TABLE inventory.stock_reserves
  ADD COLUMN IF NOT EXISTS order_id uuid REFERENCES revenue.orders(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS project_id uuid REFERENCES projects.projects(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS location_id uuid REFERENCES inventory.locations(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS used_qty numeric NOT NULL DEFAULT 0;
ALTER TABLE inventory.stock_reserves DROP CONSTRAINT IF EXISTS stock_reserves_status_check;
ALTER TABLE inventory.stock_reserves ADD CONSTRAINT stock_reserves_status_check CHECK (status IN ('active', 'released', 'used'));
ALTER TABLE inventory.stock_reserves DROP CONSTRAINT IF EXISTS stock_reserves_one_link;
ALTER TABLE inventory.stock_reserves ADD CONSTRAINT stock_reserves_one_link CHECK (order_id IS NULL OR project_id IS NULL);
CREATE INDEX IF NOT EXISTS ix_stock_reserves_place ON inventory.stock_reserves (item_id, location_id) WHERE status = 'active' AND location_id IS NOT NULL;

-- Units at a place held for orders or projects other than the one using stock right now
-- (set by confirm_delivery and reserve_use_project through the inventory.for_order / inventory.for_project settings).
CREATE OR REPLACE FUNCTION inventory.reserved_at(p_item uuid, p_location uuid)
RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce(sum(r.qty), 0)::int
  FROM inventory.stock_reserves r
  LEFT JOIN revenue.orders o ON o.id = r.order_id
  LEFT JOIN projects.projects p ON p.id = r.project_id
  WHERE r.status = 'active' AND r.item_id = p_item AND r.location_id = p_location
    AND (r.order_id IS NOT NULL OR r.project_id IS NOT NULL)
    AND coalesce(o.status, '') <> 'cancelled' AND coalesce(p.status, '') NOT IN ('done', 'cancelled')
    AND NOT coalesce(r.order_id = nullif(current_setting('inventory.for_order', true), '')::uuid, false)
    AND NOT coalesce(r.project_id = nullif(current_setting('inventory.for_project', true), '')::uuid, false);
$$;

-- Use up reserves for the order or project now taking stock, oldest first.
CREATE OR REPLACE FUNCTION inventory.use_reserves(p_item uuid, p_location uuid, p_quantity integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  for_order uuid := nullif(current_setting('inventory.for_order', true), '')::uuid;
  for_project uuid := nullif(current_setting('inventory.for_project', true), '')::uuid;
  left_over numeric := p_quantity;
  r record;
  piece numeric;
BEGIN
  IF for_order IS NULL AND for_project IS NULL THEN RETURN; END IF;
  FOR r IN SELECT id, qty FROM inventory.stock_reserves
    WHERE status = 'active' AND item_id = p_item AND location_id = p_location
      AND ((for_order IS NOT NULL AND order_id = for_order) OR (for_project IS NOT NULL AND project_id = for_project))
    ORDER BY created_at FOR UPDATE
  LOOP
    EXIT WHEN left_over <= 0;
    piece := least(left_over, r.qty);
    IF piece = r.qty THEN
      UPDATE inventory.stock_reserves SET status = 'used', used_qty = used_qty + piece, released_at = now() WHERE id = r.id;
    ELSE
      UPDATE inventory.stock_reserves SET qty = qty - piece, used_qty = used_qty + piece WHERE id = r.id;
    END IF;
    left_over := left_over - piece;
  END LOOP;
END;
$$;

-- Stock out of a place: sales can't take held, transfer-committed or reserved-for-others stock.
CREATE OR REPLACE FUNCTION inventory.on_movement_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  level integer;
  held integer;
  committed integer;
  reserved integer;
  is_sale boolean := NEW.invoice_id IS NOT NULL OR NEW.reason LIKE 'Delivery %' OR NEW.reason LIKE 'Used on project %';
  over integer;
  bucket record;
  piece integer;
  place text;
  what text;
BEGIN
  IF is_sale THEN
    PERFORM inventory.use_reserves(NEW.item_id, NEW.location_id, -NEW.change);
  END IF;
  held := inventory.held_at(NEW.item_id, NEW.location_id);
  committed := CASE WHEN is_sale THEN inventory.committed_at(NEW.item_id, NEW.location_id) ELSE 0 END;
  reserved := CASE WHEN is_sale THEN inventory.reserved_at(NEW.item_id, NEW.location_id) ELSE 0 END;
  IF held = 0 AND committed = 0 AND reserved = 0 THEN
    RETURN NULL;
  END IF;
  SELECT quantity INTO level FROM inventory.stock_levels
    WHERE item_id = NEW.item_id AND location_id = NEW.location_id;
  level := coalesce(level, 0);
  IF level >= held + committed + reserved THEN
    RETURN NULL;
  END IF;

  IF is_sale THEN
    SELECT name INTO place FROM inventory.locations WHERE id = NEW.location_id;
    SELECT string_agg(x, ', ') INTO what FROM (
      SELECT s.quantity || ' ' || inventory.status_word(s.status) AS x
        FROM inventory.stock_status_levels s WHERE s.item_id = NEW.item_id AND s.location_id = NEW.location_id
      UNION ALL
      SELECT committed || ' held for approved transfers' WHERE committed > 0
      UNION ALL
      SELECT reserved || ' set aside for other orders or projects' WHERE reserved > 0) parts;
    RAISE EXCEPTION 'Only % free of % at %: %. Sell from another place or change those first.',
      greatest(level - NEW.change - held - committed - reserved, 0), (SELECT name FROM inventory.items WHERE id = NEW.item_id),
      coalesce(place, 'this place'), what;
  END IF;

  over := held - level;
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

-- take_stock: for a sale, skip stock set aside for other orders or projects too.
DO $$
DECLARE src text;
BEGIN
  src := pg_get_functiondef('inventory.take_stock'::regproc);
  IF position('inventory.reserved_at(' IN src) > 0 THEN RETURN; END IF;
  IF position('inventory.committed_at(s.item_id, s.location_id)' IN src) = 0 THEN
    RAISE EXCEPTION 'take_stock is not the 8495 version';
  END IF;
  src := replace(src, 'inventory.committed_at(s.item_id, s.location_id)',
    'inventory.committed_at(s.item_id, s.location_id) - inventory.reserved_at(s.item_id, s.location_id)');
  src := replace(src, 'on hold or held for a transfer', 'on hold, held for a transfer or set aside for an order');
  EXECUTE src;
END $$;

-- Deliveries: say which order is taking the stock, so its own reserve is used and others' are respected.
DO $$
DECLARE src text; anchor text := 'FOR ln IN SELECT * FROM revenue.delivery_lines WHERE delivery_id = d.id AND item_id IS NOT NULL ORDER BY line_no LOOP';
BEGIN
  src := pg_get_functiondef('revenue.confirm_delivery'::regproc);
  IF position('inventory.for_order' IN src) > 0 THEN RETURN; END IF;
  IF position(anchor IN src) = 0 THEN RAISE EXCEPTION 'confirm_delivery changed: line loop not found'; END IF;
  src := replace(src, anchor, 'PERFORM set_config(''inventory.for_order'', ord.id::text, true);
  ' || anchor);
  src := replace(src, '  UPDATE revenue.deliveries SET status = ''delivered''',
    '  PERFORM set_config(''inventory.for_order'', '''', true);
  UPDATE revenue.deliveries SET status = ''delivered''');
  IF position('set_config(''inventory.for_order'', '''', true)' IN src) = 0 THEN RAISE EXCEPTION 'confirm_delivery changed: status update not found'; END IF;
  EXECUTE src;
END $$;

-- Set stock aside for an order or project at a place. Checks it is free there first.
CREATE OR REPLACE FUNCTION inventory.reserve_link(p_tenant uuid, p_item uuid, p_location uuid, p_qty integer,
  p_order uuid DEFAULT NULL, p_project uuid DEFAULT NULL, p_until date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  free integer;
  label text;
  new_id uuid;
BEGIN
  PERFORM inventory.sr8151_role(p_tenant, true);
  IF coalesce(p_qty, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many to set aside'; END IF;
  IF (p_order IS NULL) = (p_project IS NULL) THEN RAISE EXCEPTION 'Choose an order or a project'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Place not found'; END IF;
  IF p_until IS NOT NULL AND p_until < current_date THEN RAISE EXCEPTION 'The end date is in the past'; END IF;
  IF p_order IS NOT NULL THEN
    SELECT 'SO-' || lpad(number::text, 4, '0') INTO label FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant AND status = 'open';
    IF label IS NULL THEN RAISE EXCEPTION 'Choose an open sales order'; END IF;
  ELSE
    SELECT coalesce(name, 'Project') INTO label FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant AND status NOT IN ('done', 'cancelled');
    IF label IS NULL THEN RAISE EXCEPTION 'Choose a project that is still running'; END IF;
  END IF;

  PERFORM 1 FROM inventory.items WHERE id = p_item FOR UPDATE;
  free := coalesce((SELECT quantity FROM inventory.stock_levels WHERE item_id = p_item AND location_id = p_location), 0)
    - inventory.held_at(p_item, p_location) - inventory.committed_at(p_item, p_location) - inventory.reserved_at(p_item, p_location);
  IF p_qty > free THEN
    RAISE EXCEPTION 'Only % free at % to set aside', greatest(free, 0), (SELECT name FROM inventory.locations WHERE id = p_location);
  END IF;

  INSERT INTO inventory.stock_reserves (tenant_id, item_id, qty, reason, reserved_for, until_date, created_by, order_id, project_id, location_id)
    VALUES (p_tenant, p_item, p_qty, CASE WHEN p_order IS NOT NULL THEN 'customer' ELSE 'project' END, label, p_until, auth.uid(),
      p_order, p_project, p_location)
    RETURNING id INTO new_id;
  RETURN json_build_object('id', new_id, 'for', label);
END;
$function$;

-- Take reserved stock out for its project: books it as cost (5000 against 1400) and uses the reserve.
CREATE OR REPLACE FUNCTION inventory.reserve_use_project(p_tenant uuid, p_id uuid, p_qty integer)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  r inventory.stock_reserves;
  pname text;
  moved inventory.movements;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM inventory.stock_reserves WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.project_id IS NULL OR r.location_id IS NULL THEN RAISE EXCEPTION 'This reserve is not for a project'; END IF;
  IF r.status <> 'active' THEN RAISE EXCEPTION 'This reserve is %', r.status; END IF;
  IF coalesce(p_qty, 0) <= 0 OR p_qty > r.qty THEN RAISE EXCEPTION 'Enter between 1 and %', r.qty::int; END IF;
  SELECT coalesce(name, 'project') INTO pname FROM projects.projects WHERE id = r.project_id;

  PERFORM set_config('inventory.for_project', r.project_id::text, true);
  moved := inventory.move_stock_at(p_tenant, r.item_id, r.location_id, -p_qty, NULL, 'Used on project ' || pname, NULL, NULL, NULL);
  PERFORM set_config('inventory.for_project', '', true);
  IF -moved.cost > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Stock used on project ' || pname, 'stock_adjustment', moved.id, NULL,
      accounting.transfer_lines(p_tenant, '5000', '1400', -moved.cost));
  END IF;
  RETURN json_build_object('cost', -moved.cost, 'left', (SELECT qty FROM inventory.stock_reserves WHERE id = p_id AND status = 'active'));
END;
$function$;

-- Linked reserves with their order or project, plus what the add form needs.
CREATE OR REPLACE FUNCTION inventory.order_stock_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  PERFORM inventory.sr8151_role(p_tenant, false);
  RETURN json_build_object(
    'reserves', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT r.id, r.qty, r.used_qty, r.until_date, r.created_at, r.reserved_for, r.order_id, r.project_id,
        i.name AS item, i.sku, l.name AS place,
        round(r.qty * coalesce(i.avg_cost, 0), 2) AS value,
        CASE WHEN o.status = 'cancelled' THEN 'Order cancelled, no longer held'
             WHEN p.status IN ('done', 'cancelled') THEN 'Project ' || p.status || ', no longer held'
             WHEN r.until_date < current_date THEN 'Past its end date' END AS warning
      FROM inventory.stock_reserves r
      JOIN inventory.items i ON i.id = r.item_id
      JOIN inventory.locations l ON l.id = r.location_id
      LEFT JOIN revenue.orders o ON o.id = r.order_id
      LEFT JOIN projects.projects p ON p.id = r.project_id
      WHERE r.tenant_id = p_tenant AND r.status = 'active' AND (r.order_id IS NOT NULL OR r.project_id IS NOT NULL)) x), '[]'::json),
    'orders', coalesce((SELECT json_agg(json_build_object('id', o.id, 'name', 'SO-' || lpad(o.number::text, 4, '0')) ORDER BY o.number DESC)
      FROM (SELECT id, number FROM revenue.orders WHERE tenant_id = p_tenant AND status = 'open' ORDER BY number DESC LIMIT 300) o), '[]'::json),
    'projects', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM projects.projects WHERE tenant_id = p_tenant AND status NOT IN ('done', 'cancelled')), '[]'::json),
    'items', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
      SELECT id, name, sku FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 3000) x), '[]'::json),
    'places', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM inventory.locations WHERE tenant_id = p_tenant AND active), '[]'::json));
END;
$function$;

REVOKE ALL ON FUNCTION inventory.reserved_at(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.use_reserves(uuid, uuid, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.reserve_link(uuid, uuid, uuid, integer, uuid, uuid, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.reserve_use_project(uuid, uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.order_stock_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.reserve_link(uuid, uuid, uuid, integer, uuid, uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.reserve_use_project(uuid, uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.order_stock_overview(uuid) TO authenticated;
