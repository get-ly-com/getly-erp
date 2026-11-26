-- Phone stock counts: scan with the camera, count with no signal, sync later.
-- Extends the existing stock counts (inventory.counts / count_lines / apply_count) instead of a new module.
--   * count_entries: one row per phone tally (device-made id), so a retry never double counts
--   * count_lines.counted = the sum of the phones' tallies for that item (a typed sheet value stays
--     until a phone counts that item)
--   * recount: a manager clears a line; tallies started before the recount stop counting
--   * blind counts: counters don't see the expected quantity (count_pack hides it from non-managers)
--   * item_barcodes: extra barcodes linked to an item on the spot (an item keeps its main barcode)
-- Posting still uses inventory.apply_count, which moves stock and books the value difference
-- (1400 Inventory vs 5100 Stock adjustments).

ALTER TABLE inventory.counts ADD COLUMN IF NOT EXISTS blind BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE inventory.counts ADD COLUMN IF NOT EXISTS sections TEXT[] NOT NULL DEFAULT '{}';
ALTER TABLE inventory.count_lines ADD COLUMN IF NOT EXISTS recount BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE inventory.count_lines ADD COLUMN IF NOT EXISTS recount_at TIMESTAMPTZ;

CREATE TABLE IF NOT EXISTS inventory.count_entries (
  id UUID PRIMARY KEY,                       -- made on the phone
  tenant_id UUID NOT NULL,
  count_id UUID NOT NULL REFERENCES inventory.counts(id) ON DELETE CASCADE,
  item_id UUID REFERENCES inventory.items(id) ON DELETE CASCADE,
  barcode TEXT,
  section TEXT,
  counted INT NOT NULL CHECK (counted BETWEEN 0 AND 999999999),
  device TEXT,
  counted_by UUID,
  started_at TIMESTAMPTZ NOT NULL,
  counted_at TIMESTAMPTZ NOT NULL,
  synced_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (item_id IS NOT NULL OR barcode IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS idx_count_entries_count ON inventory.count_entries (count_id, item_id);
CREATE INDEX IF NOT EXISTS idx_count_entries_tenant ON inventory.count_entries (tenant_id);
ALTER TABLE inventory.count_entries ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS inventory.item_barcodes (
  tenant_id UUID NOT NULL,
  barcode TEXT NOT NULL,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, barcode)
);
CREATE INDEX IF NOT EXISTS idx_item_barcodes_item ON inventory.item_barcodes (item_id);
ALTER TABLE inventory.item_barcodes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS item_barcodes_read ON inventory.item_barcodes;
CREATE POLICY item_barcodes_read ON inventory.item_barcodes FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = item_barcodes.tenant_id AND m.user_id = auth.uid()));
GRANT SELECT ON inventory.item_barcodes TO authenticated;

-- Is the caller an owner or admin of this company (no error)?
CREATE OR REPLACE FUNCTION inventory.count_is_manager(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
$$;

-- Sets count_lines.counted for these items from the phones' tallies
CREATE OR REPLACE FUNCTION inventory.count_recompute(p_tenant UUID, p_count UUID, p_items UUID[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
BEGIN
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant;
  -- An item counted on a phone that wasn't on the sheet is added, expected = stock there now
  INSERT INTO inventory.count_lines (count_id, tenant_id, item_id, expected)
    SELECT sheet.id, p_tenant, i.id, coalesce(s.quantity, 0)
    FROM inventory.items i
    LEFT JOIN inventory.stock_levels s ON s.item_id = i.id AND s.location_id = sheet.location_id
    WHERE i.tenant_id = p_tenant AND i.id = ANY (p_items)
  ON CONFLICT (count_id, item_id) DO NOTHING;

  UPDATE inventory.count_lines l SET counted = t.total, recount = false
  FROM (
    SELECT e.item_id, sum(e.counted)::int AS total
    FROM inventory.count_entries e
    JOIN inventory.count_lines cl ON cl.count_id = e.count_id AND cl.item_id = e.item_id
    WHERE e.count_id = sheet.id AND e.item_id = ANY (p_items)
      AND (cl.recount_at IS NULL OR e.started_at > cl.recount_at)
    GROUP BY e.item_id
  ) t
  WHERE l.count_id = sheet.id AND l.item_id = t.item_id;
END;
$$;

-- Everything a phone needs to count with no signal: the count, the items and their barcodes,
-- and what has been counted so far. Expected quantities are hidden on a blind count unless the
-- caller is an owner or admin.
CREATE OR REPLACE FUNCTION inventory.count_pack(p_tenant UUID, p_count UUID)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
  place inventory.locations;
  manager BOOLEAN;
  hide BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found'; END IF;
  SELECT * INTO place FROM inventory.locations WHERE id = sheet.location_id;
  manager := inventory.count_is_manager(p_tenant);
  hide := sheet.blind AND NOT manager;
  RETURN json_build_object(
    'id', sheet.id, 'number', sheet.number, 'status', sheet.status, 'blind', sheet.blind, 'hidden', hide,
    'manager', manager, 'sections', sheet.sections, 'note', sheet.note,
    'location', json_build_object('id', place.id, 'name', place.name),
    'category', (SELECT name FROM inventory.categories WHERE id = sheet.category_id),
    'at', now(),
    'items', coalesce((
      SELECT json_agg(json_build_object(
        'id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'barcode', i.barcode,
        'barcodes', coalesce((SELECT json_agg(b.barcode) FROM inventory.item_barcodes b WHERE b.item_id = i.id), '[]'::json),
        'on_sheet', l.item_id IS NOT NULL,
        'expected', CASE WHEN hide THEN NULL ELSE coalesce(s.quantity, 0) END,
        'counted', l.counted, 'recount', coalesce(l.recount, false), 'recount_at', l.recount_at
      ) ORDER BY i.name)
      FROM inventory.items i
      LEFT JOIN inventory.count_lines l ON l.count_id = sheet.id AND l.item_id = i.id
      LEFT JOIN inventory.stock_levels s ON s.item_id = i.id AND s.location_id = sheet.location_id
      WHERE i.tenant_id = p_tenant
    ), '[]'::json)
  );
END;
$$;

-- Links a barcode to an item: becomes the item's barcode if it has none, otherwise an extra barcode
CREATE OR REPLACE FUNCTION inventory.link_barcode(p_tenant UUID, p_item UUID, p_barcode TEXT)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  code TEXT := btrim(coalesce(p_barcode, ''));
  owner UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF code = '' OR length(code) > 64 THEN RAISE EXCEPTION 'Enter a barcode'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  SELECT id INTO owner FROM inventory.items WHERE tenant_id = p_tenant AND barcode = code;
  IF owner IS NULL THEN SELECT item_id INTO owner FROM inventory.item_barcodes WHERE tenant_id = p_tenant AND barcode = code; END IF;
  IF owner = p_item THEN RETURN; END IF;
  IF owner IS NOT NULL THEN
    RAISE EXCEPTION 'That barcode already belongs to %', (SELECT name FROM inventory.items WHERE id = owner);
  END IF;
  UPDATE inventory.items SET barcode = code, updated_at = now() WHERE id = p_item AND barcode IS NULL;
  IF NOT FOUND THEN
    INSERT INTO inventory.item_barcodes (tenant_id, barcode, item_id, created_by) VALUES (p_tenant, code, p_item, auth.uid());
  END IF;
END;
$$;

-- Saves tallies made on a phone. Each entry: { id, item_id?, barcode?, link?, section?, counted,
-- started_at, counted_at, sent_at?, device? } (times from the phone's clock; sent_at = when it sent). Safe to send again: the same id is updated only when newer.
-- link = true links the barcode to item_id (an unknown barcode matched on the phone).
CREATE OR REPLACE FUNCTION inventory.count_sync(p_tenant UUID, p_count UUID, p_entries JSONB)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
  e JSONB;
  item UUID;
  code TEXT;
  skew INTERVAL;
  touched UUID[] := '{}'::uuid[];
  saved INT := 0;
  problems JSONB := '[]';
  uuid_re CONSTANT TEXT := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found'; END IF;
  IF sheet.status <> 'open' THEN RAISE EXCEPTION 'This count is already %', sheet.status; END IF;
  IF jsonb_typeof(p_entries) IS DISTINCT FROM 'array' OR jsonb_array_length(p_entries) > 5000 THEN
    RAISE EXCEPTION 'Nothing to save';
  END IF;

  FOR e IN SELECT * FROM jsonb_array_elements(p_entries) LOOP
    BEGIN
      IF coalesce(e->>'id', '') !~* uuid_re THEN RAISE EXCEPTION 'Bad entry id'; END IF;
      IF coalesce(e->>'counted', '') !~ '^\d{1,9}$' THEN RAISE EXCEPTION 'Counts must be whole numbers, zero or more'; END IF;
      code := nullif(btrim(coalesce(e->>'barcode', '')), '');
      item := NULL;
      -- The phone's clock may be off: shift its times by the gap between its clock and ours
      skew := CASE WHEN e ? 'sent_at' THEN clock_timestamp() - (e->>'sent_at')::timestamptz ELSE interval '0' END;
      IF abs(extract(epoch FROM skew)) < 5 THEN skew := interval '0'; END IF;
      IF coalesce(e->>'item_id', '') ~* uuid_re THEN
        SELECT id INTO item FROM inventory.items WHERE id = (e->>'item_id')::uuid AND tenant_id = p_tenant;
        IF item IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
        IF code IS NOT NULL AND coalesce((e->>'link')::boolean, false) THEN
          PERFORM inventory.link_barcode(p_tenant, item, code);
        END IF;
      ELSIF code IS NOT NULL THEN
        -- The barcode may have been linked since the phone last looked
        SELECT id INTO item FROM inventory.items WHERE tenant_id = p_tenant AND barcode = code;
        IF item IS NULL THEN SELECT item_id INTO item FROM inventory.item_barcodes WHERE tenant_id = p_tenant AND barcode = code; END IF;
      ELSE
        RAISE EXCEPTION 'Entry has no item or barcode';
      END IF;
      IF EXISTS (SELECT 1 FROM inventory.count_entries WHERE id = (e->>'id')::uuid AND (tenant_id <> p_tenant OR count_id <> sheet.id)) THEN
        RAISE EXCEPTION 'Bad entry id';
      END IF;

      INSERT INTO inventory.count_entries (id, tenant_id, count_id, item_id, barcode, section, counted, device, counted_by, started_at, counted_at)
      VALUES ((e->>'id')::uuid, p_tenant, sheet.id, item, left(code, 64), left(nullif(btrim(e->>'section'), ''), 80),
        (e->>'counted')::int, left(e->>'device', 80), auth.uid(),
        least(coalesce((e->>'started_at')::timestamptz + skew, now()), now()), least(coalesce((e->>'counted_at')::timestamptz + skew, now()), now()))
      ON CONFLICT (id) DO UPDATE SET
        counted = EXCLUDED.counted, item_id = coalesce(EXCLUDED.item_id, inventory.count_entries.item_id),
        section = EXCLUDED.section, counted_at = EXCLUDED.counted_at, synced_at = now()
      WHERE inventory.count_entries.counted_at <= EXCLUDED.counted_at;

      IF item IS NOT NULL THEN touched := touched || item; END IF;
      saved := saved + 1;
    EXCEPTION WHEN raise_exception OR invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow THEN
      problems := problems || jsonb_build_object('id', e->>'id', 'error', SQLERRM);
    END;
  END LOOP;

  -- Unknown barcodes this phone sent earlier that are now linked
  WITH found AS (
    SELECT x.id, coalesce(i.id, b.item_id) AS item_id
    FROM inventory.count_entries x
    LEFT JOIN inventory.items i ON i.tenant_id = p_tenant AND i.barcode = x.barcode
    LEFT JOIN inventory.item_barcodes b ON b.tenant_id = p_tenant AND b.barcode = x.barcode
    WHERE x.count_id = sheet.id AND x.item_id IS NULL
  ), linked AS (
    UPDATE inventory.count_entries ce SET item_id = f.item_id FROM found f
    WHERE ce.id = f.id AND f.item_id IS NOT NULL RETURNING ce.item_id
  )
  SELECT touched || coalesce(array_agg(item_id), '{}') INTO touched FROM linked;

  IF array_length(touched, 1) > 0 THEN
    PERFORM inventory.count_recompute(p_tenant, sheet.id, ARRAY(SELECT DISTINCT unnest(touched)));
  END IF;
  RETURN json_build_object('saved', saved, 'problems', problems);
END;
$$;

-- Manager: clear these lines so they are counted again. Earlier phone tallies stop counting.
CREATE OR REPLACE FUNCTION inventory.count_recount(p_tenant UUID, p_count UUID, p_items UUID[])
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found'; END IF;
  IF sheet.status <> 'open' THEN RAISE EXCEPTION 'This count is already %', sheet.status; END IF;
  UPDATE inventory.count_lines SET counted = NULL, recount = true, recount_at = clock_timestamp()
    WHERE count_id = sheet.id AND item_id = ANY (coalesce(p_items, '{}'));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- Manager: blind count on or off, and the sections counters can pick from
CREATE OR REPLACE FUNCTION inventory.count_options(p_tenant UUID, p_count UUID, p_blind BOOLEAN, p_sections TEXT[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(array_length(p_sections, 1), 0) > 100 THEN RAISE EXCEPTION 'Keep it to 100 sections'; END IF;
  UPDATE inventory.counts SET
    blind = coalesce(p_blind, blind),
    sections = coalesce(ARRAY(SELECT DISTINCT left(btrim(s), 80) FROM unnest(p_sections) s WHERE btrim(s) <> ''), sections)
  WHERE id = p_count AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found or not open'; END IF;
END;
$$;

-- Manager review: who counted what, where, and barcodes nobody has linked yet
CREATE OR REPLACE FUNCTION inventory.count_review(p_tenant UUID, p_count UUID)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found'; END IF;
  RETURN json_build_object(
    'blind', sheet.blind, 'sections', sheet.sections, 'manager', inventory.count_is_manager(p_tenant),
    'recounts', coalesce((SELECT json_agg(item_id) FROM inventory.count_lines WHERE count_id = sheet.id AND recount), '[]'::json),
    'tallies', coalesce((
      SELECT json_agg(json_build_object('item_id', t.item_id, 'entries', t.n, 'sections', t.sections, 'people', t.people))
      FROM (
        SELECT e.item_id, count(*) n, array_remove(array_agg(DISTINCT e.section), NULL) sections,
          array_remove(array_agg(DISTINCT coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email)), NULL) people
        FROM inventory.count_entries e
        JOIN inventory.count_lines cl ON cl.count_id = e.count_id AND cl.item_id = e.item_id
        LEFT JOIN auth.users u ON u.id = e.counted_by
        WHERE e.count_id = sheet.id AND (cl.recount_at IS NULL OR e.started_at > cl.recount_at)
        GROUP BY e.item_id
      ) t
    ), '[]'::json),
    'unknown', coalesce((
      SELECT json_agg(json_build_object('barcode', u.barcode, 'counted', u.total, 'sections', u.sections) ORDER BY u.barcode)
      FROM (
        SELECT barcode, sum(counted)::int total, array_remove(array_agg(DISTINCT section), NULL) sections
        FROM inventory.count_entries WHERE count_id = sheet.id AND item_id IS NULL GROUP BY barcode
      ) u
    ), '[]'::json)
  );
END;
$$;

-- Manager: link an unknown barcode from a count to an item; its tallies then count for that item
CREATE OR REPLACE FUNCTION inventory.count_link_barcode(p_tenant UUID, p_count UUID, p_barcode TEXT, p_item UUID)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sheet inventory.counts;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sheet FROM inventory.counts WHERE id = p_count AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Count not found'; END IF;
  IF sheet.status <> 'open' THEN RAISE EXCEPTION 'This count is already %', sheet.status; END IF;
  PERFORM inventory.link_barcode(p_tenant, p_item, p_barcode);
  UPDATE inventory.count_entries SET item_id = p_item WHERE count_id = sheet.id AND item_id IS NULL AND barcode = btrim(p_barcode);
  PERFORM inventory.count_recompute(p_tenant, sheet.id, ARRAY[p_item]);
END;
$$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'inventory.count_is_manager(uuid)', 'inventory.count_recompute(uuid,uuid,uuid[])',
    'inventory.count_pack(uuid,uuid)', 'inventory.link_barcode(uuid,uuid,text)',
    'inventory.count_sync(uuid,uuid,jsonb)', 'inventory.count_recount(uuid,uuid,uuid[])',
    'inventory.count_options(uuid,uuid,boolean,text[])', 'inventory.count_review(uuid,uuid)',
    'inventory.count_link_barcode(uuid,uuid,text,uuid)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION inventory.count_pack(uuid,uuid), inventory.link_barcode(uuid,uuid,text),
  inventory.count_sync(uuid,uuid,jsonb), inventory.count_recount(uuid,uuid,uuid[]),
  inventory.count_options(uuid,uuid,boolean,text[]), inventory.count_review(uuid,uuid),
  inventory.count_link_barcode(uuid,uuid,text,uuid) TO authenticated;
-- count_recompute and count_is_manager are internal helpers
REVOKE ALL ON FUNCTION inventory.count_recompute(uuid,uuid,uuid[]), inventory.count_is_manager(uuid) FROM authenticated;
NOTIFY pgrst, 'reload schema';
