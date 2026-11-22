-- 166: Stock transfer agent.
-- For each item, looks at how fast each location sells or uses it (outgoing stock over the last 60 days,
-- not counting transfers, counts or bill adjustments). Where a location has under 7 days of cover, it
-- proposes moving enough from the location with the most spare to bring it to 14 days of cover.
-- Spare means stock above what the source itself needs for 14 days, and for the main location never
-- below the item's reorder level. Approving creates the transfers through inventory.transfer_stock,
-- one per pair of locations. Can auto-run each morning under a most-lines-per-run limit.

CREATE OR REPLACE FUNCTION planning.stock_moves(p_tenant UUID)
RETURNS TABLE (item_id UUID, sku TEXT, name TEXT, from_id UUID, from_name TEXT, to_id UUID, to_name TEXT,
  quantity INT, to_qty INT, to_daily NUMERIC, from_qty INT, from_spare INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH lv AS (
    SELECT i.id AS item_id, i.sku, i.name, i.reorder_level, l.id AS loc, l.name AS loc_name, l.is_main,
      coalesce(s.quantity, 0) AS qty,
      coalesce((SELECT -sum(m.change) FROM inventory.movements m WHERE m.tenant_id = p_tenant AND m.item_id = i.id AND m.location_id = l.id
         AND m.change < 0 AND m.transfer_id IS NULL AND m.count_id IS NULL AND m.bill_id IS NULL
         AND m.created_at >= now() - interval '60 days'), 0) / 60.0 AS daily
    FROM inventory.items i
    CROSS JOIN inventory.locations l
    LEFT JOIN inventory.stock_levels s ON s.item_id = i.id AND s.location_id = l.id
    WHERE i.tenant_id = p_tenant AND l.tenant_id = p_tenant AND l.active
  ), need AS (
    SELECT *, ceil(daily * 14 - qty)::int AS want FROM lv WHERE daily > 0 AND qty < daily * 7
  ), spare AS (
    SELECT *, (qty - greatest(ceil(daily * 14)::int, CASE WHEN is_main THEN coalesce(reorder_level, 0) ELSE 0 END))::int AS extra FROM lv
  )
  SELECT n.item_id, n.sku, n.name, s.loc, s.loc_name, n.loc, n.loc_name, least(n.want, s.extra), n.qty, round(n.daily, 2), s.qty, s.extra
  FROM need n
  CROSS JOIN LATERAL (SELECT * FROM spare s WHERE s.item_id = n.item_id AND s.loc <> n.loc AND s.extra > 0
    ORDER BY s.extra DESC LIMIT 1) s
  WHERE least(n.want, s.extra) > 0
$$;
REVOKE EXECUTE ON FUNCTION planning.stock_moves(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''bills''::text'
      AND pg_get_constraintdef(con.oid) !~ '''stock'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname,
      replace(replace(c.d, '''credit''::text, ''close''::text', '''credit''::text, ''stock''::text, ''close''::text'),
              '''bills''::text]))))', '''bills''::text, ''stock''::text]))))'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''triage'', ''bills''[)\]]' OR pg_get_functiondef(p.oid) ~ '''credit''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''stock'''
  LOOP
    src := pg_get_functiondef(f.oid);
    -- Name lists (they end in 'credit') and auto-run lists (they end in 'triage', 'bills' and have no 'close')
    src := regexp_replace(src, '(''close''[^\n]*''credit'')([)\]])', '\1, ''stock''\2', 'g');
    src := replace(src, '''collections'', ''purchasing'', ''banking'', ''triage'', ''bills'')', '''collections'', ''purchasing'', ''banking'', ''triage'', ''bills'', ''stock'')');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, 'p_agent IN (''collections'', ''banking'', ''triage'') AND jsonb_array_length(items)',
                          'p_agent IN (''collections'', ''banking'', ''triage'', ''stock'') AND jsonb_array_length(items)');
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'stock' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'to', x->>'name'), '[]'::jsonb), 0 INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'move:' || m.item_id || ':' || m.to_id, 'item_id', m.item_id, 'sku', m.sku, 'name', m.name,
          'from_id', m.from_id, 'from', m.from_name, 'to_id', m.to_id, 'to', m.to_name, 'quantity', m.quantity,
          'to_qty', m.to_qty, 'to_daily', m.to_daily, 'from_qty', m.from_qty,
          'days_left', CASE WHEN m.to_daily > 0 THEN round(m.to_qty / m.to_daily, 1) END,
          'link', '/saas/inventory/locations') AS x
      FROM planning.stock_moves(p_tenant) m LIMIT 200
    ) s;
    total := jsonb_array_length(items);
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 stock move to balance locations' ELSE jsonb_array_length(items) || ' stock moves to balance locations' END;
    summary := 'Locations with under a week of stock for how fast they sell it, topped up to two weeks from the location with the most spare. The main location never drops below an item''s reorder level. Approving creates the transfers.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'stock' THEN
      DECLARE pair RECORD; why TEXT;
      BEGIN
        FOR pair IN
          SELECT x->>'from_id' AS f, x->>'to_id' AS t, max(x->>'to') AS tn,
            jsonb_agg(jsonb_build_object('item_id', x->>'item_id', 'quantity', (x->>'quantity')::int)) AS lines, count(*) AS n
          FROM jsonb_array_elements(p.items) x
          WHERE NOT (x->>'key' = ANY(skip))
            -- Only if the source still has that much spare
            AND EXISTS (SELECT 1 FROM planning.stock_moves(p_tenant) m WHERE m.item_id = (x->>'item_id')::uuid
                AND m.from_id = (x->>'from_id')::uuid AND m.to_id = (x->>'to_id')::uuid AND m.from_spare >= (x->>'quantity')::int)
          GROUP BY 1, 2
        LOOP
          BEGIN
            PERFORM inventory.transfer_stock(p_tenant, pair.f::uuid, pair.t::uuid, pair.lines, 'Stock agent: top up ' || pair.tn || ' to two weeks of cover');
            logged := logged + pair.n;
          EXCEPTION WHEN OTHERS THEN queued := queued + pair.n; why := coalesce(why, SQLERRM);
          END;
        END LOOP;
        queued := queued + (SELECT count(*) FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip))) - logged - queued;
        res := jsonb_build_object('moved', logged, 'changed', queued,
          'message', logged || ' item moves made' || CASE WHEN queued > 0 THEN ', ' || queued || ' skipped because stock changed since' || coalesce(' (' || why || ')', '') ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'stock' THEN
      -- Worked if the stock moved was used where it went (outgoing stock there since)
      ok := EXISTS (SELECT 1 FROM inventory.movements m WHERE m.item_id = (r.it->>'item_id')::uuid
               AND m.location_id = (r.it->>'to_id')::uuid AND m.change < 0 AND m.transfer_id IS NULL AND m.created_at > r.executed_at);
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    EXECUTE src;
  END LOOP;
END $mig$;

CREATE OR REPLACE FUNCTION planning.lesson_subject(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN coalesce(nullif(it->>'customer_id', ''), 'name:' || lower(it->>'customer'))
    WHEN 'purchasing' THEN it->>'item_id'
    WHEN 'close' THEN it->>'key'
    WHEN 'banking' THEN it->>'key'
    WHEN 'triage' THEN coalesce('cust:' || nullif(it->>'customer_email', ''), it->>'key')
    WHEN 'bills' THEN coalesce('vendor:' || nullif(it->>'vendor_id', ''), it->>'key')
    WHEN 'expenses' THEN coalesce('emp:' || nullif(it->>'employee_id', ''), it->>'key')
    WHEN 'payroll' THEN it->>'key'
    WHEN 'credit' THEN coalesce('cust:' || nullif(it->>'customer_id', ''), it->>'key')
    WHEN 'stock' THEN it->>'key'
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN it->>'customer'
    WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku')
    WHEN 'close' THEN coalesce(it->>'label', 'Item') || coalesce(': ' || nullif(it->>'detail', ''), '')
    WHEN 'banking' THEN coalesce(nullif(it->>'detail', ''), 'Bank line') || coalesce(' (' || (it->>'amount') || ')', '')
    WHEN 'triage' THEN coalesce(it->>'customer', 'Ticket #' || (it->>'number'))
    WHEN 'bills' THEN coalesce(it->>'vendor', 'Supplier')
    WHEN 'expenses' THEN coalesce(it->>'employee', 'Employee')
    WHEN 'payroll' THEN 'Pay run #' || coalesce(it->>'number', '?')
    WHEN 'credit' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'stock' THEN coalesce(it->>'name', 'Item') || ' to ' || coalesce(it->>'to', 'location')
    ELSE NULL END
$$;
