-- 8495: transfer requests, approval and stock held for approved transfers (NetSuite transfer orders)
--
-- Transfers already go draft -> in transit -> done, with part receipts and close-short (7040 and before).
-- This adds the step before sending:
--   requested  someone asks for the stock (usually the receiving place); it can't be sent yet
--   approved   an owner, admin or manager approves it; the stock at the sending place is now held for it
-- A draft can still be sent straight away, as before. Rejecting a request puts it back to draft with a note.
-- Rules, no AI:
--   held for transfers at a place = units on approved transfers leaving that place
--   approving checks good stock at the sending place (on hand - damaged/quarantine/on hold - other approved transfers)
--   sales and deliveries cannot take stock held for an approved transfer

ALTER TABLE inventory.transfers
  ADD COLUMN IF NOT EXISTS requested_at timestamptz,
  ADD COLUMN IF NOT EXISTS requested_by uuid,
  ADD COLUMN IF NOT EXISTS approved_at timestamptz,
  ADD COLUMN IF NOT EXISTS approved_by uuid;

ALTER TABLE inventory.transfers DROP CONSTRAINT IF EXISTS transfers_status_check;
ALTER TABLE inventory.transfers ADD CONSTRAINT transfers_status_check
  CHECK (status IN ('draft', 'requested', 'approved', 'in_transit', 'done', 'cancelled'));

ALTER TABLE inventory.transfer_events DROP CONSTRAINT IF EXISTS transfer_events_kind_check;
ALTER TABLE inventory.transfer_events ADD CONSTRAINT transfer_events_kind_check
  CHECK (kind IN ('created', 'updated', 'dispatched', 'received', 'returned', 'lost', 'cancelled', 'requested', 'approved', 'rejected'));

CREATE INDEX IF NOT EXISTS transfers_approved_from_idx ON inventory.transfers (from_location) WHERE status = 'approved';

-- Units held at a place for approved transfers that have not been sent yet.
CREATE OR REPLACE FUNCTION inventory.committed_at(p_item uuid, p_location uuid, p_except uuid DEFAULT NULL)
RETURNS integer LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(l.quantity), 0)::int
  FROM inventory.transfer_lines l JOIN inventory.transfers t ON t.id = l.transfer_id
  WHERE t.status = 'approved' AND t.from_location = p_location AND l.item_id = p_item
    AND t.id IS DISTINCT FROM p_except;
$$;

-- Stock out of a place: sales can't take held or committed stock; anything else shrinks held statuses to fit.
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
  over integer;
  bucket record;
  piece integer;
  place text;
  what text;
BEGIN
  held := inventory.held_at(NEW.item_id, NEW.location_id);
  committed := CASE WHEN NEW.invoice_id IS NOT NULL OR NEW.reason LIKE 'Delivery %'
    THEN inventory.committed_at(NEW.item_id, NEW.location_id) ELSE 0 END;
  IF held = 0 AND committed = 0 THEN
    RETURN NULL;
  END IF;
  SELECT quantity INTO level FROM inventory.stock_levels
    WHERE item_id = NEW.item_id AND location_id = NEW.location_id;
  level := coalesce(level, 0);
  IF level >= held + committed THEN
    RETURN NULL;
  END IF;

  IF NEW.invoice_id IS NOT NULL OR NEW.reason LIKE 'Delivery %' THEN
    SELECT name INTO place FROM inventory.locations WHERE id = NEW.location_id;
    SELECT string_agg(x, ', ') INTO what FROM (
      SELECT s.quantity || ' ' || inventory.status_word(s.status) AS x
        FROM inventory.stock_status_levels s WHERE s.item_id = NEW.item_id AND s.location_id = NEW.location_id
      UNION ALL
      SELECT committed || ' held for approved transfers' WHERE committed > 0) parts;
    RAISE EXCEPTION 'Only % free of % at %: %. Sell from another place or change those first.',
      greatest(level - NEW.change - held - committed, 0), (SELECT name FROM inventory.items WHERE id = NEW.item_id),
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

-- take_stock: for a sale, skip stock held for approved transfers too.
DO $$
DECLARE src text;
BEGIN
  src := pg_get_functiondef('inventory.take_stock'::regproc);
  IF position('inventory.committed_at(' IN src) > 0 THEN RETURN; END IF;
  IF position('s.quantity - inventory.held_at(s.item_id, s.location_id)' IN src) = 0 THEN
    RAISE EXCEPTION 'take_stock is not the 8490 version';
  END IF;
  src := replace(src, 's.quantity - inventory.held_at(s.item_id, s.location_id)',
    's.quantity - inventory.held_at(s.item_id, s.location_id) - inventory.committed_at(s.item_id, s.location_id)');
  src := replace(src, 'the rest is damaged, in quarantine or on hold', 'the rest is damaged, in quarantine, on hold or held for a transfer');
  EXECUTE src;
END $$;

-- Sending: an approved transfer can be sent; a request must be approved first.
DO $$
DECLARE src text; old text := 'IF t.status <> ''draft'' THEN RAISE EXCEPTION ''Only a draft can be sent. This one is %'', replace(t.status, ''_'', '' ''); END IF;';
BEGIN
  src := pg_get_functiondef('inventory.transfer_dispatch'::regproc);
  IF position('Approve this request' IN src) > 0 THEN RETURN; END IF;
  IF position(old IN src) = 0 THEN RAISE EXCEPTION 'transfer_dispatch changed: status check not found'; END IF;
  src := replace(src, old,
    'IF t.status = ''requested'' THEN RAISE EXCEPTION ''Approve this request before sending it''; END IF;
  IF t.status NOT IN (''draft'', ''approved'') THEN RAISE EXCEPTION ''Only a draft or approved transfer can be sent. This one is %'', replace(t.status, ''_'', '' ''); END IF;');
  EXECUTE src;
END $$;

-- Cancelling: a request or approved transfer is cancelled like a draft (nothing has moved).
DO $$
DECLARE src text;
BEGIN
  src := pg_get_functiondef('inventory.transfer_cancel'::regproc);
  IF position('''requested''' IN src) > 0 THEN RETURN; END IF;
  IF position('IF t.status = ''draft'' THEN' IN src) = 0 THEN RAISE EXCEPTION 'transfer_cancel changed: draft check not found'; END IF;
  src := replace(src, 'IF t.status = ''draft'' THEN', 'IF t.status IN (''draft'', ''requested'', ''approved'') THEN');
  EXECUTE src;
END $$;

-- Ask for a draft to be approved.
CREATE OR REPLACE FUNCTION inventory.transfer_request(p_tenant uuid, p_id uuid, p_note text DEFAULT NULL)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE t inventory.transfers;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be requested. This one is %', replace(t.status, '_', ' '); END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id) THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  UPDATE inventory.transfers SET status = 'requested', requested_at = now(), requested_by = auth.uid(), updated_at = now() WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, 'requested', NULL, p_note);
  RETURN json_build_object('id', t.id, 'number', t.number, 'status', 'requested');
END;
$function$;

-- Approve a request (or a draft): checks there is enough free stock, then holds it.
CREATE OR REPLACE FUNCTION inventory.transfer_approve(p_tenant uuid, p_id uuid, p_note text DEFAULT NULL)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  t inventory.transfers;
  short text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status NOT IN ('requested', 'draft') THEN RAISE EXCEPTION 'Only a request or draft can be approved. This one is %', replace(t.status, '_', ' '); END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.transfer_lines WHERE transfer_id = t.id) THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  PERFORM inventory.tr_lock_items(t.id);

  SELECT string_agg(i.name || ' (need ' || w.need || ', ' || greatest(w.free, 0) || ' free)', ', ' ORDER BY i.name) INTO short
  FROM (
    SELECT l.item_id, sum(l.quantity)::int AS need,
      coalesce((SELECT s.quantity FROM inventory.stock_levels s WHERE s.item_id = l.item_id AND s.location_id = t.from_location), 0)
        - inventory.held_at(l.item_id, t.from_location) - inventory.committed_at(l.item_id, t.from_location, t.id) AS free
    FROM inventory.transfer_lines l WHERE l.transfer_id = t.id GROUP BY l.item_id) w
  JOIN inventory.items i ON i.id = w.item_id
  WHERE w.free < w.need;
  IF short IS NOT NULL THEN
    RAISE EXCEPTION 'Not enough free stock at %: %', (SELECT name FROM inventory.locations WHERE id = t.from_location), short;
  END IF;

  UPDATE inventory.transfers SET status = 'approved', approved_at = now(), approved_by = auth.uid(), updated_at = now() WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, 'approved', NULL, p_note);
  RETURN json_build_object('id', t.id, 'number', t.number, 'status', 'approved');
END;
$function$;

-- Turn down a request or take back an approval: back to draft, stock no longer held.
CREATE OR REPLACE FUNCTION inventory.transfer_reject(p_tenant uuid, p_id uuid, p_note text DEFAULT NULL)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE t inventory.transfers;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  SELECT * INTO t FROM inventory.transfers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status NOT IN ('requested', 'approved') THEN RAISE EXCEPTION 'Only a request or approved transfer can be sent back. This one is %', replace(t.status, '_', ' '); END IF;
  UPDATE inventory.transfers SET status = 'draft', approved_at = NULL, approved_by = NULL, updated_at = now() WHERE id = t.id;
  PERFORM inventory.tr_event(p_tenant, t.id, 'rejected', NULL, p_note);
  RETURN json_build_object('id', t.id, 'number', t.number, 'status', 'draft');
END;
$function$;

REVOKE ALL ON FUNCTION inventory.committed_at(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION inventory.transfer_request(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.transfer_approve(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION inventory.transfer_reject(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION inventory.transfer_request(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.transfer_approve(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION inventory.transfer_reject(uuid, uuid, text) TO authenticated;

-- Transfers list: requests and approved transfers sort first, as they need someone to act.
DO $$
DECLARE src text; old text := 'CASE t.status WHEN ''in_transit'' THEN 3 WHEN ''draft'' THEN 2 ELSE 1 END';
BEGIN
  src := pg_get_functiondef('inventory.transfer_overview'::regproc);
  IF position('WHEN ''requested'' THEN 4' IN src) > 0 THEN RETURN; END IF;
  IF position(old IN src) = 0 THEN RAISE EXCEPTION 'transfer_overview changed: sort not found'; END IF;
  src := replace(src, old, 'CASE t.status WHEN ''requested'' THEN 4 WHEN ''approved'' THEN 4 WHEN ''in_transit'' THEN 3 WHEN ''draft'' THEN 2 ELSE 1 END');
  EXECUTE src;
END $$;
