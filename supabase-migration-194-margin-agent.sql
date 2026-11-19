-- 194: Margin leaks agent.
-- Looks at the last 90 days of sold item lines (invoices not draft or void) and finds three kinds of leak:
--   below_cost  a customer was sold an item for less than it costs you now (average cost)
--   discount    a customer got an item more than 5% under the lowest price you have agreed in that
--               currency (the item's price, or any active price book)
--   stale_price the item's own price earns well under your usual margin, or sits under the floor in
--               your default price book (main selling currency)
-- Each leak shows what it cost you over the 90 days. Approving a stale price raises the item's price to
-- bring it back to your usual margin; approving a below-cost or discount leak adds a task to fix that
-- customer's pricing. The usual margin is the median across your items (35% until 3 items have a cost).

DROP FUNCTION IF EXISTS planning.margin_leaks(UUID);
CREATE OR REPLACE FUNCTION planning.margin_leaks(p_tenant UUID)
RETURNS TABLE (kind TEXT, item_id UUID, sku TEXT, name TEXT, customer_id UUID, customer TEXT, lines INT, units NUMERIC,
  avg_net NUMERIC, agreed NUMERIC, cost NUMERIC, list_price NUMERIC, margin_pct NUMERIC, usual_margin NUMERIC,
  new_price NUMERIC, lost NUMERIC, last_invoice TEXT, floor NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH cur AS (
    -- Your main selling currency: the most used on invoices in the last 90 days
    SELECT coalesce((SELECT i.currency FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.invoice_date >= current_date - 90
      GROUP BY 1 ORDER BY count(*) DESC LIMIT 1), 'USD') AS c
  ), it AS (
    SELECT i.id, i.sku, i.name, i.price, i.avg_cost,
      (SELECT max(e.floor_price) FROM revenue.price_book_entries e JOIN revenue.price_books b ON b.id = e.price_book_id
        WHERE e.item_id = i.id AND b.tenant_id = p_tenant AND b.is_active AND b.is_default AND b.currency = (SELECT c FROM cur)
          AND (b.valid_to IS NULL OR b.valid_to >= current_date)) AS floor
    FROM inventory.items i WHERE i.tenant_id = p_tenant
  ), um AS (
    SELECT CASE WHEN count(*) >= 3 THEN percentile_cont(0.5) WITHIN GROUP (ORDER BY (price - avg_cost) / price) ELSE 0.35 END AS m
    FROM it WHERE price > 0 AND avg_cost > 0
  ), l AS (
    SELECT inv.customer_id, coalesce(cu.name, inv.customer_name) AS customer, inv.invoice_number, inv.invoice_date, it.*,
      (li->>'quantity')::numeric AS q,
      (li->>'unit_price')::numeric * (1 - coalesce(nullif(li->>'discount', '')::numeric, 0) / 100) AS net,
      -- Lowest price you have agreed in this invoice's currency: the item's own price (main currency only) or any active price book
      (SELECT min(v) FROM (
         SELECT it.price AS v WHERE coalesce(inv.currency, (SELECT c FROM cur)) = (SELECT c FROM cur)
         UNION ALL
         SELECT e.unit_price FROM revenue.price_book_entries e JOIN revenue.price_books b ON b.id = e.price_book_id
         WHERE e.item_id = it.id AND b.tenant_id = p_tenant AND b.is_active AND b.currency = coalesce(inv.currency, (SELECT c FROM cur))
           AND (b.valid_to IS NULL OR b.valid_to >= inv.invoice_date)) z) AS ok_price,
      coalesce(inv.currency, (SELECT c FROM cur)) = (SELECT c FROM cur) AS main_cur
    FROM accounting.invoices inv
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) li
    JOIN it ON it.id::text = li->>'item_id'
    LEFT JOIN accounting.customers cu ON cu.id = inv.customer_id
    WHERE inv.tenant_id = p_tenant AND inv.status NOT IN ('draft', 'void') AND inv.invoice_date >= current_date - 90
      AND (li->>'quantity')::numeric > 0
      -- Ignore sales from before a fix you already approved for this item
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'margin' AND ap.status = 'done' AND x->>'item_id' = it.id::text
              AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))) AND ap.executed_at::date >= inv.invoice_date)
  ), leak AS (
    SELECT CASE WHEN bool_or(l.main_cur AND l.avg_cost > 0 AND l.net < l.avg_cost) THEN 'below_cost' ELSE 'discount' END AS kind,
      l.id, l.sku, l.name, l.customer_id, max(l.customer) AS customer, count(*)::int AS n, sum(l.q) AS units,
      sum(l.net * l.q) / sum(l.q) AS avg_net, max(l.ok_price) AS agreed, max(l.avg_cost) AS cost, max(l.price) AS price,
      sum(greatest(l.ok_price - l.net, CASE WHEN l.main_cur THEN l.avg_cost - l.net ELSE 0 END) * l.q) AS lost,
      (array_agg(l.invoice_number ORDER BY l.invoice_date DESC))[1] AS last_inv
    FROM l WHERE l.net < l.ok_price * 0.95 OR (l.main_cur AND l.avg_cost > 0 AND l.net < l.avg_cost)
    GROUP BY l.id, l.sku, l.name, l.price, l.avg_cost, l.customer_id
  ), stale AS (
    -- The item's own price earns well under your usual margin, or sits under your own price-book floor
    SELECT it.*, um.m, sum(l.q) FILTER (WHERE l.main_cur) AS units, count(l.q)::int AS n,
      greatest(CASE WHEN it.avg_cost > 0 THEN ceil(it.avg_cost / (1 - um.m::numeric) * 4) / 4 ELSE 0 END, coalesce(it.floor, 0)) AS target
    FROM it CROSS JOIN um LEFT JOIN l ON l.id = it.id
    WHERE it.price > 0 AND ((it.avg_cost > 0 AND (it.price - it.avg_cost) / it.price < um.m * 0.6) OR it.price < it.floor)
    GROUP BY it.id, it.sku, it.name, it.price, it.avg_cost, it.floor, um.m
  )
  SELECT leak.kind, leak.id, leak.sku, leak.name, leak.customer_id, leak.customer, leak.n, round(leak.units, 2),
    round(leak.avg_net, 2), round(leak.agreed, 2), round(leak.cost, 2), round(leak.price, 2),
    round(CASE WHEN leak.avg_net > 0 THEN (leak.avg_net - leak.cost) / leak.avg_net * 100 END, 1), round((SELECT m FROM um)::numeric * 100, 1),
    NULL::numeric, round(leak.lost, 2), leak.last_inv, NULL::numeric
  FROM leak
  UNION ALL
  SELECT 'stale_price', s.id, s.sku, s.name, NULL, NULL, s.n, round(coalesce(s.units, 0), 2), NULL, NULL, round(s.avg_cost, 2), round(s.price, 2),
    round(CASE WHEN s.avg_cost > 0 THEN (s.price - s.avg_cost) / s.price * 100 END, 1), round(s.m::numeric * 100, 1),
    round(s.target, 2), round(coalesce(s.units, 0) * (s.target - s.price), 2), NULL, s.floor
  FROM stale s WHERE s.target > s.price
  ORDER BY 16 DESC NULLS LAST
$$;
REVOKE EXECUTE ON FUNCTION planning.margin_leaks(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''winback''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''margin'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''winback''::text, ''close''::text', '''winback''::text, ''margin''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''ship'', ''winback''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''margin'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''ship'', ''winback'')', '''ship'', ''winback'', ''margin'')');
    src := replace(src, '''ship'', ''winback'']', '''ship'', ''winback'', ''margin'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'margin' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'lost')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'margin:' || d.kind || ':' || d.item_id || coalesce(':' || d.customer_id, ''), 'kind', d.kind, 'item_id', d.item_id,
          'sku', d.sku, 'name', d.name, 'customer_id', d.customer_id, 'customer', d.customer, 'lines', d.lines, 'units', d.units,
          'avg_net', d.avg_net, 'agreed', d.agreed, 'cost', d.cost, 'list_price', d.list_price, 'margin_pct', d.margin_pct,
          'usual_margin', d.usual_margin, 'new_price', d.new_price, 'lost', d.lost, 'last_invoice', d.last_invoice, 'floor', d.floor,
          'reason', CASE d.kind
            WHEN 'below_cost' THEN coalesce(d.customer, 'A customer') || ' paid ' || d.avg_net || ' each for ' || d.units || ' units; it costs you ' || d.cost || ' (last on ' || d.last_invoice || ')'
            WHEN 'discount' THEN coalesce(d.customer, 'A customer') || ' paid ' || d.avg_net || ' each on ' || d.lines || CASE WHEN d.lines = 1 THEN ' invoice' ELSE ' invoices' END
                 || ', under the ' || d.agreed || ' you have agreed (last on ' || d.last_invoice || ')'
            ELSE 'Priced at ' || d.list_price
                 || CASE WHEN d.list_price < d.floor THEN ', under the ' || d.floor || ' floor in your price book' ELSE '' END
                 || CASE WHEN d.cost > 0 THEN '; costs you ' || d.cost || ' (' || d.margin_pct || '% margin, your usual is ' || d.usual_margin || '%)' ELSE '' END
                 || '. ' || d.new_price || ' fixes it' END,
          'link', CASE WHEN d.kind = 'stale_price' THEN '/saas/inventory' ELSE '/saas/accounting/customers' END) AS x
      FROM planning.margin_leaks(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 margin leak' ELSE jsonb_array_length(items) || ' margin leaks' END;
    summary := 'From the last 90 days of sales: items sold below what they cost you, customers getting more than 5% under the price you agreed, and prices your rising costs have overtaken. The total is what they cost you. Approving raises the stale prices and adds a task to fix each customer''s pricing.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'margin' THEN
      DECLARE tasks INT := 0; co UUID;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF it->>'kind' = 'stale_price' THEN
            -- Only raise it if nobody changed the price since
            UPDATE inventory.items SET price = (it->>'new_price')::numeric, updated_at = now()
            WHERE id = (it->>'item_id')::uuid AND tenant_id = p_tenant AND price = (it->>'list_price')::numeric
              AND (it->>'new_price')::numeric > price;
            IF FOUND THEN logged := logged + 1; ELSE queued := queued + 1; END IF;
          ELSE
            SELECT x.id INTO co FROM crm.companies x WHERE x.tenant_id = p_tenant AND x.customer_id = nullif(it->>'customer_id', '')::uuid ORDER BY x.created_at LIMIT 1;
            INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, company_id, owner_id, created_by)
            VALUES (p_tenant, 'task', 'Fix pricing: ' || (it->>'name') || ' for ' || coalesce(it->>'customer', 'customer'), it->>'reason',
              current_date + 3, co, auth.uid(), auth.uid());
            tasks := tasks + 1;
          END IF;
        END LOOP;
        res := jsonb_build_object('repriced', logged, 'tasks', tasks, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' price' ELSE ' prices' END || ' raised, ' || tasks || CASE WHEN tasks = 1 THEN ' pricing task' ELSE ' pricing tasks' END || ' added'
            || CASE WHEN queued > 0 THEN '; ' || queued || ' prices had been changed since and were left alone' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'margin' THEN
      -- Judge after 30 days: a raised price that still sold, or a customer whose lines stopped leaking
      CONTINUE WHEN r.executed_at > now() - interval '30 days';
      ok := CASE WHEN r.it->>'kind' = 'stale_price'
        THEN EXISTS (SELECT 1 FROM accounting.invoices i, jsonb_array_elements(i.line_items) li
               WHERE i.tenant_id = r.tenant_id AND i.status NOT IN ('draft', 'void') AND i.created_at > r.executed_at
                 AND li->>'item_id' = r.it->>'item_id' AND (li->>'unit_price')::numeric >= (r.it->>'new_price')::numeric * 0.95)
        ELSE NOT EXISTS (SELECT 1 FROM accounting.invoices i, jsonb_array_elements(i.line_items) li
               WHERE i.tenant_id = r.tenant_id AND i.customer_id = nullif(r.it->>'customer_id', '')::uuid AND i.status NOT IN ('draft', 'void')
                 AND i.created_at > r.executed_at AND i.created_at <= r.executed_at + interval '30 days' AND li->>'item_id' = r.it->>'item_id'
                 AND (li->>'unit_price')::numeric * (1 - coalesce(nullif(li->>'discount', '')::numeric, 0) / 100) < (r.it->>'agreed')::numeric * 0.95) END;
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
    WHEN 'ship' THEN coalesce('cust:' || nullif(it->>'customer_id', ''), it->>'key')
    WHEN 'winback' THEN 'cust:' || (it->>'customer_id')
    WHEN 'margin' THEN it->>'key'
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
    ELSE NULL END
$$;
