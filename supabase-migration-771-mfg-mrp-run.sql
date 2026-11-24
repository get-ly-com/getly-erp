-- 771: MRP run - multi-level BOM explosion with planned make/buy suggestions,
-- and release of chosen suggestions into draft manufacturing orders and purchase orders.
-- Reads the same demand/supply as mfg.mrp_inputs; releases through mfg.save_order and
-- inventory.create_reorder_orders so nothing is duplicated.

CREATE OR REPLACE FUNCTION mfg.mrp_run(p_tenant uuid, p_include_sent boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  inp jsonb;
  lvl int;
  max_lvl int;
  r record;
  ln record;
  result jsonb;
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  inp := mfg.mrp_inputs(p_tenant, coalesce(p_include_sent, false));

  DROP TABLE IF EXISTS pg_temp.mrp_net;
  CREATE TEMP TABLE mrp_net (
    item_id uuid PRIMARY KEY, name text, sku text, unit text, level int DEFAULT 0,
    on_hand numeric DEFAULT 0, incoming numeric DEFAULT 0, gross numeric DEFAULT 0, dependent numeric DEFAULT 0,
    floor_qty numeric DEFAULT 0, target numeric DEFAULT 0, min_batch int DEFAULT 1, lead_days int DEFAULT 0,
    avg_cost numeric, vendor_id uuid, vendor_name text, bom_id uuid, need_by date, planned int DEFAULT 0,
    parents jsonb DEFAULT '[]'::jsonb
  ) ON COMMIT DROP;

  INSERT INTO pg_temp.mrp_net (item_id, name, sku, unit, on_hand, floor_qty, target, min_batch, lead_days, avg_cost, vendor_id, vendor_name)
  SELECT (e->>'id')::uuid, e->>'name', e->>'sku', e->>'unit', coalesce((e->>'on_hand')::numeric, 0),
    greatest(coalesce((e->>'reorder_level')::numeric, 0), 0), greatest(coalesce((e->>'reorder_to')::numeric, 0), 0),
    greatest(coalesce((e->>'min_batch')::int, 1), 1), coalesce((e->>'lead_days')::int, 0),
    (e->>'avg_cost')::numeric, nullif(e->>'vendor_id', '')::uuid, e->>'vendor_name'
  FROM jsonb_array_elements(inp->'items') e;

  UPDATE pg_temp.mrp_net n SET bom_id = b.id
    FROM mfg.boms b WHERE b.tenant_id = p_tenant AND b.active AND b.kind = 'normal' AND b.item_id = n.item_id;

  -- low-level codes: an item sits one level below the deepest parent that uses it
  WITH RECURSIVE tree(item_id, depth) AS (
    SELECT n.item_id, 0 FROM pg_temp.mrp_net n
    UNION ALL
    SELECT l.item_id, t.depth + 1
    FROM tree t JOIN mfg.boms b ON b.item_id = t.item_id AND b.tenant_id = p_tenant AND b.active AND b.kind = 'normal'
    JOIN mfg.bom_lines l ON l.bom_id = b.id
    WHERE t.depth < 12
  )
  UPDATE pg_temp.mrp_net n SET level = x.lv FROM (SELECT item_id, max(depth) lv FROM tree GROUP BY 1) x WHERE x.item_id = n.item_id;

  UPDATE pg_temp.mrp_net n SET gross = d.qty, need_by = d.first_date
    FROM (SELECT (e->>'item_id')::uuid item_id, sum((e->>'quantity')::numeric) qty, min(coalesce((e->>'date')::date, current_date)) first_date
          FROM jsonb_array_elements(inp->'demand') e GROUP BY 1) d
    WHERE d.item_id = n.item_id;
  UPDATE pg_temp.mrp_net n SET incoming = s.qty
    FROM (SELECT (e->>'item_id')::uuid item_id, sum((e->>'quantity')::numeric) qty FROM jsonb_array_elements(inp->'incoming') e GROUP BY 1) s
    WHERE s.item_id = n.item_id;

  SELECT coalesce(max(level), 0) INTO max_lvl FROM pg_temp.mrp_net;
  FOR lvl IN 0..max_lvl LOOP
    -- net this level
    UPDATE pg_temp.mrp_net SET planned = CASE
        WHEN on_hand + incoming - gross - dependent < floor_qty OR on_hand + incoming - gross - dependent < 0 THEN
          greatest(min_batch, (ceil((greatest(target, floor_qty, 0) - (on_hand + incoming - gross - dependent)) / min_batch) * min_batch)::int)
        ELSE 0 END
      WHERE level = lvl;
    -- explode planned makes into their components' dependent demand
    FOR r IN SELECT * FROM pg_temp.mrp_net WHERE level = lvl AND planned > 0 AND bom_id IS NOT NULL LOOP
      FOR ln IN
        SELECT l.item_id, round(l.quantity * (1 + l.scrap_pct / 100) / b.output_qty * r.planned, 4) AS need
        FROM mfg.bom_lines l JOIN mfg.boms b ON b.id = l.bom_id WHERE l.bom_id = r.bom_id
      LOOP
        UPDATE pg_temp.mrp_net SET
          dependent = dependent + ceil(ln.need),
          need_by = least(coalesce(need_by, r.need_by, current_date) , coalesce(r.need_by, current_date) - r.lead_days),
          parents = parents || jsonb_build_object('item_id', r.item_id, 'name', r.name, 'qty', ceil(ln.need))
        WHERE item_id = ln.item_id;
      END LOOP;
    END LOOP;
  END LOOP;

  SELECT jsonb_build_object(
    'today', current_date,
    'levels', max_lvl,
    'suggestions', coalesce(jsonb_agg(jsonb_build_object(
      'item_id', item_id, 'name', name, 'sku', sku, 'unit', unit, 'level', level,
      'on_hand', on_hand, 'incoming', incoming, 'gross', gross, 'dependent', dependent,
      'projected', on_hand + incoming - gross - dependent, 'planned', planned,
      'how', CASE WHEN bom_id IS NOT NULL THEN 'make' ELSE 'buy' END,
      'vendor_id', vendor_id, 'vendor_name', vendor_name, 'unit_cost', coalesce(avg_cost, 0),
      'need_by', greatest(coalesce(need_by, current_date), current_date),
      'start_by', greatest(coalesce(need_by, current_date), current_date) - lead_days,
      'lead_days', lead_days, 'parents', parents
    ) ORDER BY level, name) FILTER (WHERE planned > 0 OR gross > 0 OR dependent > 0), '[]'::jsonb)
  ) INTO result FROM pg_temp.mrp_net;
  DROP TABLE IF EXISTS pg_temp.mrp_net;
  RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION mfg.mrp_release(p_tenant uuid, p_lines jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  e jsonb;
  made jsonb := '[]'::jsonb;
  buy jsonb := '[]'::jsonb;
  pos json;
  mo uuid;
  earliest date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM access.check(p_tenant, false, projects.require_editor(p_tenant) IS NOT NULL, 'Your role can only view this company');
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Choose at least one suggestion to release';
  END IF;
  IF jsonb_array_length(p_lines) > 200 THEN
    RAISE EXCEPTION 'Release up to 200 suggestions at a time';
  END IF;
  FOR e IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF e->>'how' = 'make' THEN
      mo := mfg.save_order(p_tenant, NULL, jsonb_build_object(
        'item_id', e->>'item_id', 'quantity', e->>'quantity', 'due_date', e->>'need_by',
        'origin', 'MRP run', 'note', 'Planned by MRP run on ' || to_char(current_date, 'DD Mon YYYY')));
      made := made || jsonb_build_object('order_id', mo, 'ref', (SELECT mfg.ref('MO', number) FROM mfg.orders WHERE id = mo));
    ELSIF e->>'how' = 'buy' THEN
      IF nullif(e->>'vendor_id', '') IS NULL THEN
        RAISE EXCEPTION 'Choose a supplier for %', coalesce((SELECT name FROM inventory.items WHERE id = (e->>'item_id')::uuid AND tenant_id = p_tenant), 'every item');
      END IF;
      buy := buy || jsonb_build_object('item_id', e->>'item_id', 'quantity', e->>'quantity',
        'vendor_id', e->>'vendor_id', 'unit_price', round(coalesce(nullif(e->>'unit_price', '')::numeric, 0), 4)::text);
      earliest := least(coalesce(earliest, (e->>'need_by')::date), (e->>'need_by')::date);
    ELSE
      RAISE EXCEPTION 'Each suggestion must be make or buy';
    END IF;
  END LOOP;
  IF jsonb_array_length(buy) > 0 THEN
    pos := inventory.create_reorder_orders(p_tenant, buy, greatest(coalesce(earliest, current_date + 7), current_date));
  END IF;
  RETURN jsonb_build_object('orders', made, 'purchase_orders', coalesce(pos::jsonb, '[]'::jsonb));
END;
$$;

REVOKE ALL ON FUNCTION mfg.mrp_run(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION mfg.mrp_release(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mfg.mrp_run(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION mfg.mrp_release(uuid, jsonb) TO authenticated;
