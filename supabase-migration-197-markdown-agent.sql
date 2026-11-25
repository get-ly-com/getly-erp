-- 197: Slow stock markdown agent.
-- For each item it takes the faster of two sale rates: the replenishment forecast, and what actually sold on
-- invoices in the last 90 days. Stock covering more than 180 days of sales is slow. Excess is anything above
-- what you need for the supplier lead time plus 90 days. If the excess is worth at least 100 at cost, it
-- proposes a markdown: 10% (6-9 months of cover), 20% (9-12 months) or 30% (over a year, or nothing sold in
-- 90 days), never below cost plus 10% or a price-book floor. Approving lowers the item's price if nobody changed it since; the
-- old price is kept on the proposal. Worked if at least a third of the excess sold within 45 days.
-- The margin leaks agent leaves marked-down items alone for 90 days.

CREATE OR REPLACE FUNCTION planning.slow_stock(p_tenant UUID)
RETURNS TABLE (item_id UUID, sku TEXT, name TEXT, on_hand INT, price NUMERIC, cost NUMERIC, daily NUMERIC, cover_days INT,
  last_sale DATE, excess INT, tied_up NUMERIC, markdown_pct INT, new_price NUMERIC, freed NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH s AS (
    SELECT i.id, i.sku, i.name, i.quantity, i.price, i.avg_cost,
      coalesce((procure.item_plan(p_tenant, i.id)->>'daily_demand')::numeric, 0) AS plan_daily,
      coalesce((procure.item_plan(p_tenant, i.id)->>'lead_days')::int, 14) AS lead,
      (SELECT coalesce(sum((li->>'quantity')::numeric), 0) FROM accounting.invoices inv, jsonb_array_elements(inv.line_items) li
        WHERE inv.tenant_id = p_tenant AND inv.status NOT IN ('draft', 'void') AND li->>'item_id' = i.id::text
          AND inv.invoice_date >= current_date - 90) / 90.0 AS sold_daily,
      (SELECT max(inv.invoice_date) FROM accounting.invoices inv, jsonb_array_elements(inv.line_items) li
        WHERE inv.tenant_id = p_tenant AND inv.status NOT IN ('draft', 'void') AND li->>'item_id' = i.id::text) AS last_sale,
      (SELECT max(e.floor_price) FROM revenue.price_book_entries e JOIN revenue.price_books b ON b.id = e.price_book_id
        WHERE e.item_id = i.id AND b.tenant_id = p_tenant AND b.is_active AND b.is_default AND b.currency = accounting.base_currency(p_tenant)) AS floor
    FROM inventory.items i
    WHERE i.tenant_id = p_tenant AND i.quantity > 0 AND i.price > 0 AND i.avg_cost > 0
      -- Not one already marked down in the last 60 days
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'markdown' AND ap.status = 'done' AND ap.executed_at >= now() - interval '60 days'
              AND x->>'item_id' = i.id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ), c AS (
    SELECT s.*, greatest(s.plan_daily, s.sold_daily) AS d,
      CASE WHEN greatest(s.plan_daily, s.sold_daily) > 0 THEN s.quantity / greatest(s.plan_daily, s.sold_daily) END AS cover,
      greatest(0, s.quantity - ceil(greatest(s.plan_daily, s.sold_daily) * (s.lead + 90)))::int AS ex
    FROM s
  ), m AS (
    SELECT c.*, CASE WHEN c.cover IS NULL OR c.cover > 365 OR c.last_sale IS NULL OR c.last_sale < current_date - 90 THEN 30
                     WHEN c.cover > 270 THEN 20 ELSE 10 END AS pct
    FROM c WHERE (c.cover IS NULL OR c.cover > 180) AND c.ex * c.avg_cost >= 100
  ), p AS (
    SELECT m.*, greatest(floor(m.price * (100 - m.pct)) / 100.0, ceil(m.avg_cost * 1.10 * 4) / 4, coalesce(m.floor, 0)) AS np FROM m
  )
  SELECT p.id, p.sku, p.name, p.quantity, round(p.price, 2), round(p.avg_cost, 2), round(p.d, 3), round(p.cover)::int, p.last_sale,
    p.ex, round(p.ex * p.avg_cost, 2), round((1 - p.np / p.price) * 100)::int, round(p.np, 2), round(p.ex * p.np, 2)
  FROM p WHERE p.np < p.price
  ORDER BY p.ex * p.avg_cost DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.slow_stock(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''prepay''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''markdown'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''prepay''::text, ''close''::text', '''prepay''::text, ''markdown''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''billcheck'', ''prepay''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''markdown'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''billcheck'', ''prepay'')', '''billcheck'', ''prepay'', ''markdown'')');
    src := replace(src, '''billcheck'', ''prepay'']', '''billcheck'', ''prepay'', ''markdown'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'markdown' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'tied_up')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'markdown:' || d.item_id, 'item_id', d.item_id, 'sku', d.sku, 'name', d.name, 'on_hand', d.on_hand,
          'price', d.price, 'cost', d.cost, 'daily', d.daily, 'cover_days', d.cover_days, 'last_sale', d.last_sale,
          'excess', d.excess, 'tied_up', d.tied_up, 'markdown_pct', d.markdown_pct, 'new_price', d.new_price, 'freed', d.freed,
          'reason', d.on_hand || ' in stock' || CASE WHEN d.cover_days IS NOT NULL THEN ', about ' || round(d.cover_days / 30.0) || ' months of sales' ELSE ', with no sales to go on' END
            || '. ' || d.excess || ' are more than you need, tying up ' || d.tied_up || ' at cost.'
            || CASE WHEN d.markdown_pct < CASE WHEN d.cover_days IS NULL OR d.cover_days > 365 THEN 30 WHEN d.cover_days > 270 THEN 20 ELSE 10 END - 1
                    THEN ' A deeper cut would go below your price-book floor or cost plus 10%.' ELSE '' END,
          'link', '/saas/inventory') AS x
      FROM planning.slow_stock(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 slow item to mark down' ELSE jsonb_array_length(items) || ' slow items to mark down' END;
    summary := 'Items with over six months of stock for how fast they sell. The total is the cash tied up in the excess, at cost. Each has a markdown sized to how slow it is, never below cost plus 10% or your price-book floor. Approving lowers the prices.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'markdown' THEN
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          UPDATE inventory.items SET price = (it->>'new_price')::numeric, updated_at = now()
          WHERE id = (it->>'item_id')::uuid AND tenant_id = p_tenant AND price = (it->>'price')::numeric;
          IF FOUND THEN logged := logged + 1; ELSE queued := queued + 1; END IF;
        END LOOP;
        res := jsonb_build_object('marked_down', logged, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' price' ELSE ' prices' END || ' lowered'
            || CASE WHEN queued > 0 THEN '; ' || queued || ' prices had been changed since and were left alone' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'markdown' THEN
      CONTINUE WHEN r.executed_at > now() - interval '45 days';
      ok := (SELECT coalesce(sum((li->>'quantity')::numeric), 0) FROM accounting.invoices i, jsonb_array_elements(i.line_items) li
             WHERE i.tenant_id = r.tenant_id AND i.status NOT IN ('draft', 'void') AND li->>'item_id' = r.it->>'item_id'
               AND i.created_at > r.executed_at AND i.created_at <= r.executed_at + interval '45 days')
            >= greatest((r.it->>'excess')::numeric / 3, 1);
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    EXECUTE src;
  END LOOP;

  -- Margin leaks: don't call a fresh markdown a price that's too low
  src := pg_get_functiondef('planning.margin_leaks(uuid)'::regprocedure);
  IF position('agent = ''markdown''' in src) = 0 THEN
    src := replace(src, $s$    WHERE it.price > 0 AND ((it.avg_cost > 0 AND (it.price - it.avg_cost) / it.price < um.m * 0.6) OR it.price < it.floor)$s$,
      $s$    WHERE it.price > 0 AND ((it.avg_cost > 0 AND (it.price - it.avg_cost) / it.price < um.m * 0.6) OR it.price < it.floor)
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'markdown' AND ap.status = 'done' AND ap.executed_at >= now() - interval '90 days'
              AND x->>'item_id' = it.id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))$s$);
    IF position('agent = ''markdown''' in src) = 0 THEN RAISE EXCEPTION 'margin_leaks patch did not apply'; END IF;
    EXECUTE src;
  END IF;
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
    WHEN 'ship' THEN coalesce('cust:' || nullif(it->>'customer_id', ''), it->>'key')
    WHEN 'winback' THEN 'cust:' || (it->>'customer_id')
    WHEN 'margin' THEN it->>'key'
    WHEN 'billcheck' THEN 'vendor:' || (it->>'vendor_id') || ':' || coalesce(it->'flags'->>0, '')
    WHEN 'prepay' THEN 'cust:' || (it->>'customer_id')
    WHEN 'markdown' THEN 'item:' || (it->>'item_id')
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
    WHEN 'ship' THEN coalesce(it->>'customer', 'Order ' || (it->>'ref'))
    WHEN 'winback' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'margin' THEN coalesce(it->>'name', 'Item') || coalesce(' for ' || (it->>'customer'), ' price')
    WHEN 'billcheck' THEN coalesce(it->>'vendor', 'Supplier') || ' (' || replace(coalesce(it->'flags'->>0, 'flag'), '_', ' ') || ')'
    WHEN 'prepay' THEN coalesce(it->>'customer', 'Customer')
    WHEN 'markdown' THEN coalesce(it->>'name', it->>'sku', 'Item')
    ELSE NULL END
$$;
