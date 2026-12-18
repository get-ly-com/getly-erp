-- 7102: table move/merge/seat/transfer and kitchen courses + recall (POS Square gaps, steps 3-4)
-- Additive. Apply LIVE only with the user's yes. Preview branch build/pos-square-gaps.

-- ---------- columns ----------
ALTER TABLE commerce.tab_items
  ADD COLUMN IF NOT EXISTS course SMALLINT NOT NULL DEFAULT 1 CHECK (course BETWEEN 1 AND 9),
  ADD COLUMN IF NOT EXISTS fired_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS seat SMALLINT CHECK (seat BETWEEN 1 AND 20);

-- Items already sent before courses existed count as fired when they were sent
UPDATE commerce.tab_items SET fired_at = sent_at WHERE sent_at IS NOT NULL AND fired_at IS NULL;

ALTER TABLE commerce.table_tabs ADD COLUMN IF NOT EXISTS server_id UUID;

-- ---------- change log for moves, merges and server transfers ----------
CREATE TABLE IF NOT EXISTS commerce.tab_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tab_id UUID REFERENCES commerce.table_tabs(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('move', 'merge', 'transfer')),
  detail JSONB NOT NULL DEFAULT '{}'::jsonb,
  actor UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_tab_events_tab ON commerce.tab_events (tab_id, created_at);
ALTER TABLE commerce.tab_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON commerce.tab_events;
CREATE POLICY tenant_rows ON commerce.tab_events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
REVOKE ALL ON commerce.tab_events FROM PUBLIC, anon;
GRANT SELECT ON commerce.tab_events TO authenticated;

-- ---------- move a table bill to another free table ----------
CREATE OR REPLACE FUNCTION commerce.tab_move(p_tenant UUID, p_tab UUID, p_table UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab commerce.table_tabs; v_from UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_tab FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF v_tab.status NOT IN ('open', 'bill') THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  IF v_tab.table_id IS NULL THEN RAISE EXCEPTION 'Only a table bill can move'; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.dining_tables WHERE id = p_table AND tenant_id = p_tenant AND active) THEN
    RAISE EXCEPTION 'Table not found';
  END IF;
  IF p_table = v_tab.table_id THEN RAISE EXCEPTION 'The bill is already on this table'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.table_tabs WHERE table_id = p_table AND status IN ('open', 'bill')) THEN
    RAISE EXCEPTION 'That table already has a bill. Merge the bills instead';
  END IF;
  v_from := v_tab.table_id;
  UPDATE commerce.table_tabs SET table_id = p_table WHERE id = p_tab;
  INSERT INTO commerce.tab_events (tenant_id, tab_id, kind, detail, actor)
    VALUES (p_tenant, p_tab, 'move', jsonb_build_object('from_table', v_from, 'to_table', p_table), auth.uid());
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- ---------- merge one open bill into another ----------
CREATE OR REPLACE FUNCTION commerce.tab_merge(p_tenant UUID, p_from UUID, p_into UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_from commerce.table_tabs; v_into commerce.table_tabs; v_moved INT; v_guests INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from = p_into THEN RAISE EXCEPTION 'Choose two different bills'; END IF;
  -- lock both in a fixed order so two merges cannot deadlock
  PERFORM 1 FROM commerce.table_tabs WHERE id IN (p_from, p_into) AND tenant_id = p_tenant ORDER BY id FOR UPDATE;
  SELECT * INTO v_from FROM commerce.table_tabs WHERE id = p_from AND tenant_id = p_tenant;
  SELECT * INTO v_into FROM commerce.table_tabs WHERE id = p_into AND tenant_id = p_tenant;
  IF v_from.id IS NULL OR v_into.id IS NULL THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF v_from.status NOT IN ('open', 'bill') OR v_into.status NOT IN ('open', 'bill') THEN
    RAISE EXCEPTION 'Only open bills can merge';
  END IF;
  v_guests := coalesce(v_into.guests, 0) + coalesce(v_from.guests, 0);
  IF v_guests > 100 THEN RAISE EXCEPTION 'Merged bill would have more than 100 guests'; END IF;

  UPDATE commerce.tab_items SET tab_id = p_into WHERE tab_id = p_from;
  GET DIAGNOSTICS v_moved = ROW_COUNT;
  UPDATE commerce.tips SET tab_id = p_into WHERE tab_id = p_from;
  -- the merged bill needs the kitchen or the till again if the moved items are still unpaid
  UPDATE commerce.table_tabs SET guests = NULLIF(v_guests, 0),
    status = CASE WHEN EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_into AND order_id IS NULL AND kitchen_status <> 'void') THEN 'open' ELSE status END
    WHERE id = p_into;
  UPDATE commerce.table_tabs SET status = 'void', closed_at = now(), table_id = NULL,
    note = concat_ws(' ', note, 'Merged into ' || v_into.label) WHERE id = p_from;

  INSERT INTO commerce.tab_events (tenant_id, tab_id, kind, detail, actor)
    VALUES (p_tenant, p_into, 'merge', jsonb_build_object('from_tab', p_from, 'from_label', v_from.label, 'items_moved', v_moved), auth.uid());
  RETURN commerce.tab_json(p_into);
END;
$$;

-- ---------- seat number on an item ----------
CREATE OR REPLACE FUNCTION commerce.tab_set_seat(p_tenant UUID, p_item UUID, p_seat SMALLINT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_seat IS NOT NULL AND (p_seat < 1 OR p_seat > 20) THEN RAISE EXCEPTION 'Seat must be from 1 to 20'; END IF;
  UPDATE commerce.tab_items SET seat = p_seat WHERE id = p_item AND tenant_id = p_tenant AND order_id IS NULL
    AND kitchen_status <> 'void' RETURNING tab_id INTO v_tab;
  IF v_tab IS NULL THEN RAISE EXCEPTION 'That item is already paid or gone'; END IF;
  RETURN commerce.tab_json(v_tab);
END;
$$;

-- ---------- course on a dish that has not gone to the kitchen yet ----------
CREATE OR REPLACE FUNCTION commerce.tab_set_course(p_tenant UUID, p_item UUID, p_course SMALLINT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_course IS NULL OR p_course < 1 OR p_course > 9 THEN RAISE EXCEPTION 'Course must be from 1 to 9'; END IF;
  UPDATE commerce.tab_items SET course = p_course WHERE id = p_item AND tenant_id = p_tenant
    AND kitchen_status = 'pending' AND order_id IS NULL RETURNING tab_id INTO v_tab;
  IF v_tab IS NULL THEN RAISE EXCEPTION 'Only dishes not yet sent can change course'; END IF;
  RETURN commerce.tab_json(v_tab);
END;
$$;

-- ---------- send every unsent dish up to and including this course ----------
CREATE OR REPLACE FUNCTION commerce.tab_fire_course(p_tenant UUID, p_tab UUID, p_course SMALLINT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_course IS NULL OR p_course < 1 OR p_course > 9 THEN RAISE EXCEPTION 'Course must be from 1 to 9'; END IF;
  PERFORM 1 FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant AND status IN ('open', 'bill') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  UPDATE commerce.tab_items SET kitchen_status = 'new', sent_at = now(), fired_at = now(), status_at = now()
    WHERE tab_id = p_tab AND kitchen_status = 'pending' AND course <= p_course AND order_id IS NULL;
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- ---------- hand a bill to another member of the team ----------
CREATE OR REPLACE FUNCTION commerce.tab_transfer_server(p_tenant UUID, p_tab UUID, p_server UUID, p_reason TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_reason TEXT := btrim(coalesce(p_reason, ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF char_length(v_reason) < 3 OR char_length(v_reason) > 200 THEN RAISE EXCEPTION 'Say why the bill is moving (3 to 200 characters)'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_server) THEN
    RAISE EXCEPTION 'That person is not on this team';
  END IF;
  PERFORM 1 FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant AND status IN ('open', 'bill') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  UPDATE commerce.table_tabs SET server_id = p_server WHERE id = p_tab;
  INSERT INTO commerce.tab_events (tenant_id, tab_id, kind, detail, actor)
    VALUES (p_tenant, p_tab, 'transfer', jsonb_build_object('to_user', p_server, 'reason', v_reason), auth.uid());
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- ---------- undo a kitchen step, within 10 minutes of it ----------
-- Steps back one stage: served -> ready -> cooking -> new. Returns how many items moved.
CREATE OR REPLACE FUNCTION commerce.kitchen_recall(p_tenant UUID, p_items UUID[])
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_count INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_items IS NULL OR cardinality(p_items) = 0 OR cardinality(p_items) > 200 THEN RAISE EXCEPTION 'Choose the items to recall'; END IF;
  UPDATE commerce.tab_items SET status_at = now(),
    kitchen_status = CASE kitchen_status WHEN 'served' THEN 'ready' WHEN 'ready' THEN 'cooking' WHEN 'cooking' THEN 'new' END
    WHERE tenant_id = p_tenant AND id = ANY (p_items)
      AND kitchen_status IN ('served', 'ready', 'cooking')
      AND status_at > now() - interval '10 minutes';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- ---------- 'send' now sends only course 1; later courses wait for tab_fire_course ----------
CREATE OR REPLACE FUNCTION commerce.tab_action(p_tenant UUID, p_tab UUID, p_action TEXT, p_item UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab commerce.table_tabs;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_tab FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF v_tab.status NOT IN ('open', 'bill') THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  IF p_action = 'send' THEN
    UPDATE commerce.tab_items SET kitchen_status = 'new', sent_at = now(), fired_at = now(), status_at = now()
      WHERE tab_id = p_tab AND kitchen_status = 'pending' AND course <= 1;
  ELSIF p_action = 'bill' THEN
    UPDATE commerce.table_tabs SET status = 'bill' WHERE id = p_tab;
  ELSIF p_action = 'reopen' THEN
    UPDATE commerce.table_tabs SET status = 'open' WHERE id = p_tab;
  ELSIF p_action = 'void_item' THEN
    UPDATE commerce.tab_items SET kitchen_status = 'void', status_at = now() WHERE id = p_item AND tab_id = p_tab AND order_id IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'That item is already paid or gone'; END IF;
  ELSIF p_action = 'close_empty' THEN
    IF EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_tab AND order_id IS NULL AND kitchen_status <> 'void') THEN
      RAISE EXCEPTION 'There are still unpaid items on this bill';
    END IF;
    UPDATE commerce.table_tabs SET status = CASE WHEN EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_tab AND order_id IS NOT NULL) THEN 'closed' ELSE 'void' END,
      closed_at = now() WHERE id = p_tab;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- ---------- privileges ----------
REVOKE ALL ON FUNCTION commerce.tab_move(UUID, UUID, UUID), commerce.tab_merge(UUID, UUID, UUID), commerce.tab_set_seat(UUID, UUID, SMALLINT),
  commerce.tab_set_course(UUID, UUID, SMALLINT), commerce.tab_fire_course(UUID, UUID, SMALLINT),
  commerce.tab_transfer_server(UUID, UUID, UUID, TEXT), commerce.kitchen_recall(UUID, UUID[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.tab_move(UUID, UUID, UUID), commerce.tab_merge(UUID, UUID, UUID), commerce.tab_set_seat(UUID, UUID, SMALLINT),
  commerce.tab_set_course(UUID, UUID, SMALLINT), commerce.tab_fire_course(UUID, UUID, SMALLINT),
  commerce.tab_transfer_server(UUID, UUID, UUID, TEXT), commerce.kitchen_recall(UUID, UUID[]) TO authenticated;

-- ---------- live kitchen: push tab item changes to subscribed screens ----------
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE commerce.tab_items;
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

NOTIFY pgrst, 'reload schema';
