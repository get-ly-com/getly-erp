-- 191: Seasonal buying agent.
-- Uses the seasonal forecast the procurement planner already makes (procure.item_plan: monthly indices from
-- imported sales history). For each item it adds up forecast demand from today until one month after a
-- fresh order would arrive (lead time + 30 days), plus safety stock. When a busy month (at least 15% above
-- normal) falls inside that window and stock on hand + on order + requested won't cover it, it proposes
-- buying the gap now, rounded to the pack size and minimum order. Approving creates purchase requests from
-- the plan, one per supplier, needed before the busy month starts.

CREATE OR REPLACE FUNCTION planning.seasonal_buys(p_tenant UUID)
RETURNS TABLE (item_id UUID, sku TEXT, name TEXT, vendor_id UUID, vendor TEXT, stock_pos NUMERIC, safety INT,
  demand NUMERIC, quantity INT, unit_cost NUMERIC, lead_days INT, peak_month DATE, peak_pct INT, order_by DATE)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH p AS (
    SELECT i.id, procure.item_plan(p_tenant, i.id) AS j FROM inventory.items i WHERE i.tenant_id = p_tenant
  ), q AS (
    SELECT p.id, p.j, least(coalesce((p.j->>'lead_days')::int, 14) + 30, 180) AS h FROM p
    WHERE p.j->>'status' <> 'no_history' AND (p.j->>'seasonal')::boolean
  ), m AS (
    SELECT q.id, (f->>'month')::date AS mo, (f->>'quantity')::numeric AS qty, (f->>'index')::numeric AS idx,
      greatest(0, least((f->>'month')::date + interval '1 month', current_date + q.h)::date - greatest((f->>'month')::date, current_date)) AS days,
      ((f->>'month')::date + interval '1 month')::date - (f->>'month')::date AS mdays
    FROM q CROSS JOIN LATERAL jsonb_array_elements(q.j->'forecast') f
  ), w AS (
    SELECT m.id, sum(m.qty * m.days / m.mdays) AS dem,
      (array_agg(m.mo ORDER BY m.idx DESC) FILTER (WHERE m.days > 0 AND m.idx >= 1.15))[1] AS pk,
      max(m.idx) FILTER (WHERE m.days > 0 AND m.idx >= 1.15) AS pidx
    FROM m GROUP BY m.id
  ), n AS (
    SELECT q.id, q.j, w.dem, w.pk, w.pidx,
      ceil(w.dem + coalesce((q.j->>'safety_stock')::numeric, 0) - coalesce((q.j->>'position')::numeric, 0))::int AS gap
    FROM q JOIN w ON w.id = q.id WHERE w.pk IS NOT NULL
  )
  SELECT n.id, n.j->>'sku', n.j->>'name', nullif(n.j->>'vendor_id', '')::uuid, n.j->>'vendor',
    (n.j->>'position')::numeric, (n.j->>'safety_stock')::int, round(n.dem, 1),
    (ceil(greatest(n.gap, coalesce((n.j->>'min_order_qty')::int, 0))::numeric / greatest(coalesce((n.j->>'pack_size')::int, 1), 1))
      * greatest(coalesce((n.j->>'pack_size')::int, 1), 1))::int,
    round(coalesce((n.j->>'unit_cost')::numeric, 0), 4), coalesce((n.j->>'lead_days')::int, 14),
    n.pk, round((n.pidx - 1) * 100)::int, greatest(current_date, n.pk - coalesce((n.j->>'lead_days')::int, 14))
  FROM n WHERE n.gap > 0
  ORDER BY greatest(current_date, n.pk - coalesce((n.j->>'lead_days')::int, 14)), n.j->>'name'
$$;
REVOKE EXECUTE ON FUNCTION planning.seasonal_buys(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''quotes''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''season'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''quotes''::text, ''close''::text', '''quotes''::text, ''season''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''renewals'', ''quotes''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''season'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''renewals'', ''quotes'')', '''renewals'', ''quotes'', ''season'')');
    src := replace(src, '''renewals'', ''quotes'']', '''renewals'', ''quotes'', ''season'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'season' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'season:' || d.item_id || ':' || to_char(d.peak_month, 'YYYY-MM'), 'item_id', d.item_id, 'sku', d.sku, 'name', d.name,
          'vendor_id', d.vendor_id, 'vendor', d.vendor, 'position', d.stock_pos, 'safety_stock', d.safety, 'demand', d.demand,
          'quantity', d.quantity, 'unit_price', d.unit_cost, 'amount', round(d.quantity * d.unit_cost, 2), 'lead_days', d.lead_days,
          'peak_month', d.peak_month, 'peak_pct', d.peak_pct, 'order_by', d.order_by,
          'reason', to_char(d.peak_month, 'FMMonth') || ' usually runs ' || d.peak_pct || '% above normal. You have ' || round(d.stock_pos)
            || ' on hand and on order; about ' || round(d.demand) || ' will sell between now and a month after a new order would arrive, plus ' || coalesce(d.safety, 0) || ' safety stock.',
          'warning', CASE WHEN d.vendor_id IS NULL THEN 'No supplier set on this item, so the request will need one' END,
          'link', '/saas/inventory/replenishment') AS x
      FROM planning.seasonal_buys(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN 'Buy 1 item ahead of a busy month' ELSE 'Buy ' || jsonb_array_length(items) || ' items ahead of busy months' END;
    summary := 'Items with a busy month coming, from your sales history, where stock and open orders won''t last until a new order would arrive plus a month. Quantities are rounded to pack size and minimum order. Approving creates purchase requests, one per supplier.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'season' THEN
      DECLARE lines JSONB; made JSON; need DATE;
      BEGIN
        -- Only items that still have a gap (stock or orders may have changed since)
        SELECT jsonb_agg(jsonb_build_object('item_id', x->>'item_id', 'quantity', least((x->>'quantity')::int, b.quantity),
                 'est_price', x->>'unit_price', 'vendor_id', x->>'vendor_id')),
               min((x->>'peak_month')::date), count(*)
          INTO lines, need, logged
        FROM jsonb_array_elements(p.items) x
        JOIN planning.seasonal_buys(p_tenant) b ON b.item_id = (x->>'item_id')::uuid
        WHERE NOT (x->>'key' = ANY(skip));
        queued := (SELECT count(*) FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip))) - logged;
        IF logged > 0 THEN made := procure.requests_from_plan(p_tenant, lines, greatest(current_date + 1, need - 1)); END IF;
        res := jsonb_build_object('requested', logged, 'changed', queued, 'requests', made,
          'message', CASE WHEN logged > 0 THEN logged || CASE WHEN logged = 1 THEN ' item' ELSE ' items' END || ' requested on ' || json_array_length(made) || ' purchase request' || CASE WHEN json_array_length(made) = 1 THEN '' ELSE 's' END
                          ELSE 'Nothing requested' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' no longer needed because stock or orders changed' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'season' THEN
      -- Judge once the busy month is over: worked if stock arrived and the item never ran out during it
      CONTINUE WHEN (r.it->>'peak_month')::date + interval '1 month' > now();
      ok := EXISTS (SELECT 1 FROM inventory.movements m WHERE m.item_id = (r.it->>'item_id')::uuid AND m.change > 0
               AND m.transfer_id IS NULL AND m.created_at > r.executed_at)
        -- Stock after each movement = today's stock minus everything that moved later
        AND NOT EXISTS (SELECT 1 FROM inventory.movements m WHERE m.item_id = (r.it->>'item_id')::uuid
               AND m.created_at > r.executed_at AND m.created_at < (r.it->>'peak_month')::date + interval '1 month'
               AND (SELECT i.quantity FROM inventory.items i WHERE i.id = m.item_id)
                   - coalesce((SELECT sum(m2.change) FROM inventory.movements m2 WHERE m2.item_id = m.item_id AND m2.created_at > m.created_at), 0) <= 0);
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
    WHEN 'chase' THEN coalesce('vendor:' || nullif(it->>'vendor_id', ''), it->>'key')
    WHEN 'renewals' THEN 'contract:' || (it->>'contract_id')
    WHEN 'quotes' THEN coalesce('company:' || nullif(it->>'company_id', ''), 'contact:' || nullif(it->>'contact_id', ''), it->>'key')
    WHEN 'season' THEN 'item:' || (it->>'item_id')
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
    WHEN 'chase' THEN coalesce(it->>'vendor', 'Supplier')
    WHEN 'renewals' THEN coalesce(it->>'title', 'Contract')
    WHEN 'quotes' THEN coalesce(it->>'company', it->>'contact', 'Quote ' || (it->>'number'))
    WHEN 'season' THEN coalesce(it->>'name', it->>'sku', 'Item')
    ELSE NULL END
$$;
