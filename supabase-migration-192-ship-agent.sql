-- 192: Late deliveries agent.
-- Learns how long you usually take to ship (median days from pick list to shipped over the last 6 months,
-- with at least 3 shipments; 2 days until then). A pick list that has waited 1.5x that (at least 2 days) is
-- late. For each one it names what is holding it up (the stage it is stuck at, and any item short on
-- stock, with the next open purchase order that brings it), works out when it can ship, and drafts a
-- heads-up email to the customer before they have to ask. Approving notes it on the pick list; it is
-- not proposed again for 3 days.

CREATE OR REPLACE FUNCTION planning.ship_pace(p_tenant UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN count(*) >= 3 THEN percentile_cont(0.5) WITHIN GROUP (ORDER BY (p.shipped_on - p.created_at::date)) END
  FROM procure.pick_lists p
  WHERE p.tenant_id = p_tenant AND p.status = 'shipped' AND p.shipped_on IS NOT NULL AND p.shipped_on >= current_date - 180
$$;
REVOKE EXECUTE ON FUNCTION planning.ship_pace(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.late_shipments(p_tenant UUID)
RETURNS TABLE (pick_list_id UUID, number INT, ref TEXT, stage TEXT, customer TEXT, customer_id UUID, email TEXT,
  invoice_id UUID, waiting INT, usual_days NUMERIC, wait_days INT, short JSONB, ship_by DATE)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH pace AS (SELECT planning.ship_pace(p_tenant) AS med),
  w AS (SELECT greatest(2, ceil(coalesce(med, 2) * 1.5))::int AS wait FROM pace),
  l AS (
    SELECT p.*, (current_date - p.created_at::date) AS age FROM procure.pick_lists p, w
    WHERE p.tenant_id = p_tenant AND p.status IN ('open', 'picked', 'packed')
      AND current_date - p.created_at::date >= w.wait
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'ship' AND ap.status = 'done' AND ap.executed_at >= now() - interval '3 days'
              AND x->>'pick_list_id' = p.id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ), s AS (
    -- Unpicked lines where the item doesn't have the stock, and the next open purchase order bringing it
    SELECT l.id, jsonb_agg(jsonb_build_object('item', coalesce(i.name, pl.description), 'need', pl.quantity, 'have', coalesce(i.quantity, 0),
             'po', po.po_number, 'arrives', po.expected_date)) AS short,
           max(coalesce(po.expected_date, current_date + 14)) AS arrive
    FROM l JOIN procure.pick_lines pl ON pl.pick_list_id = l.id
    LEFT JOIN inventory.items i ON i.id = pl.item_id
    LEFT JOIN LATERAL (SELECT o.po_number, o.expected_date FROM accounting.purchase_orders o, jsonb_array_elements(o.line_items) li
         WHERE o.tenant_id = p_tenant AND o.status IN ('pending', 'approved') AND li->>'item_id' = pl.item_id::text
         ORDER BY o.expected_date NULLS LAST LIMIT 1) po ON true
    WHERE l.status = 'open' AND coalesce(pl.picked, 0) < pl.quantity AND pl.item_id IS NOT NULL AND coalesce(i.quantity, 0) < pl.quantity
    GROUP BY l.id
  )
  SELECT l.id, l.number, coalesce(l.source_ref, 'PL-' || l.number), l.status, coalesce(l.customer, inv.customer_name, c.name), inv.customer_id,
    nullif(btrim(c.email), ''), inv.id, l.age, round((SELECT med FROM pace), 1), (SELECT wait FROM w), s.short,
    CASE WHEN s.short IS NOT NULL THEN greatest(current_date + 1, s.arrive + 1) ELSE current_date + 1 END
  FROM l
  LEFT JOIN accounting.invoices inv ON inv.id = l.source_id
  LEFT JOIN accounting.customers c ON c.id = inv.customer_id
  LEFT JOIN s ON s.id = l.id
  ORDER BY l.age DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.late_shipments(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''season''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''ship'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''season''::text, ''close''::text', '''season''::text, ''ship''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''quotes'', ''season''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''ship'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''quotes'', ''season'')', '''quotes'', ''season'', ''ship'')');
    src := replace(src, '''quotes'', ''season'']', '''quotes'', ''season'', ''ship'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'ship' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), 0 INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'ship:' || d.pick_list_id || ':' || d.stage, 'pick_list_id', d.pick_list_id, 'number', d.number, 'ref', d.ref,
          'stage', d.stage, 'customer', d.customer, 'customer_id', d.customer_id, 'email', d.email, 'invoice_id', d.invoice_id,
          'waiting', d.waiting, 'usual_days', d.usual_days, 'wait_days', d.wait_days, 'short', d.short, 'ship_by', d.ship_by,
          'holdup', CASE WHEN d.short IS NOT NULL THEN 'Waiting on stock: ' || (SELECT string_agg((s->>'item') || ' (need ' || (s->>'need') || ', have ' || (s->>'have')
                              || coalesce(', ' || (s->>'po') || ' due ' || to_char((s->>'arrives')::date, 'FMDD Mon'), ', nothing on order') || ')', '; ') FROM jsonb_array_elements(d.short) s)
                         WHEN d.stage = 'open' THEN 'Not picked yet'
                         WHEN d.stage = 'picked' THEN 'Picked but not packed'
                         ELSE 'Packed but not shipped' END,
          'subject', 'Your order ' || d.ref || ': update on delivery',
          'body', 'Hello' || coalesce(' ' || d.customer, '') || ',' || chr(10) || chr(10)
            || 'Your order ' || d.ref || ' is taking longer than usual to leave us'
            || CASE WHEN d.short IS NOT NULL THEN ', because part of it is waiting on stock from our supplier' ELSE '' END || '. '
            || CASE WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(d.short) s WHERE s->>'po' IS NULL)
                 THEN 'We are restocking it now and will confirm the ship date within two working days.'
                 ELSE 'We expect to ship it by ' || to_char(d.ship_by, 'FMDay FMDD FMMonth') || ' and will send tracking as soon as it goes out.' END
            || chr(10) || chr(10) || 'Sorry for the wait, and thank you for your patience.' || chr(10) || chr(10) || 'Thank you',
          'link', '/saas/inventory/shipping/' || d.pick_list_id) AS x
      FROM planning.late_shipments(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 order late to ship' ELSE jsonb_array_length(items) || ' orders late to ship' END;
    summary := 'Orders waiting to ship longer than you usually take, with what is holding each one up and when it can go. Each has a drafted heads-up for the customer, sent from your own mail, so they hear it from you first. Approving notes it on the pick list.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'ship' THEN
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          UPDATE procure.pick_lists SET notes = left(coalesce(nullif(notes, '') || chr(10), '') || 'Late-delivery agent ' || to_char(current_date, 'FMDD Mon')
              || ': customer told it ships by ' || to_char((it->>'ship_by')::date, 'FMDD Mon') || '. ' || coalesce(it->>'holdup', ''), 500)
          WHERE id = (it->>'pick_list_id')::uuid AND tenant_id = p_tenant AND status IN ('open', 'picked', 'packed');
          IF FOUND THEN logged := logged + 1; ELSE queued := queued + 1; END IF;
        END LOOP;
        res := jsonb_build_object('noted', logged, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' order' ELSE ' orders' END || ' noted' || CASE WHEN logged > 0 THEN ' (send the drafted heads-ups from your mail)' ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' had already shipped or were cancelled' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'ship' THEN
      -- Worked if it shipped by the date the customer was told
      ok := EXISTS (SELECT 1 FROM procure.pick_lists pl WHERE pl.id = (r.it->>'pick_list_id')::uuid
               AND pl.status = 'shipped' AND pl.shipped_on <= (r.it->>'ship_by')::date);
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
    ELSE NULL END
$$;
