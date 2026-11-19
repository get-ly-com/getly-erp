-- 193: Quiet customers agent.
-- Learns each customer's own buying rhythm: the median days between their orders (invoices that aren't
-- draft or void, last 2 years, at least 3 orders). A customer is going quiet once the time since their last
-- order passes 1.5x their usual gap (and at least a week past it), up to a year. It skips customers with an
-- open sales order, or anyone in your CRM who was called, emailed or met in the last 14 days. It shows their
-- spend over the last 12 months, whether their orders were already shrinking, and their usual items, and drafts a
-- check-in email. Approving logs the check-in on the linked CRM company; not proposed again for 14 days.

CREATE OR REPLACE FUNCTION planning.quiet_customers(p_tenant UUID)
RETURNS TABLE (customer_id UUID, customer TEXT, email TEXT, company_id UUID, orders INT, last_order DATE, days_since INT,
  usual_gap NUMERIC, avg_order NUMERIC, last_amount NUMERIC, yearly NUMERIC, shrinking BOOLEAN, usual_items TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH o AS (
    SELECT i.customer_id, i.invoice_date AS d, sum(i.amount) AS amt
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.customer_id IS NOT NULL AND i.status NOT IN ('draft', 'void')
      AND i.invoice_date >= current_date - 730
    GROUP BY 1, 2
  ), g AS (
    SELECT o.*, o.d - lag(o.d) OVER (PARTITION BY o.customer_id ORDER BY o.d) AS gap,
      row_number() OVER (PARTITION BY o.customer_id ORDER BY o.d DESC) AS rn
    FROM o
  ), c AS (
    SELECT g.customer_id, count(*)::int AS n, max(g.d) AS last_d,
      percentile_cont(0.5) WITHIN GROUP (ORDER BY g.gap) FILTER (WHERE g.gap IS NOT NULL) AS med,
      avg(g.amt) AS avg_amt, sum(g.amt) FILTER (WHERE g.d >= current_date - 365) AS yr, max(g.amt) FILTER (WHERE g.rn = 1) AS last_amt,
      avg(g.amt) FILTER (WHERE g.rn <= 2) AS recent_avg, avg(g.amt) FILTER (WHERE g.rn > 2) AS older_avg
    FROM g GROUP BY g.customer_id HAVING count(*) >= 3
  )
  SELECT c.customer_id, cu.name, nullif(btrim(cu.email), ''), co.id, c.n, c.last_d, (current_date - c.last_d)::int,
    round(c.med::numeric, 1), round(c.avg_amt, 2), round(c.last_amt, 2),
    round(coalesce(c.yr, 0), 2),
    coalesce(c.recent_avg < c.older_avg * 0.75, false),
    (SELECT array_agg(t.descr ORDER BY t.k DESC) FROM (
       SELECT li->>'description' AS descr, count(*) AS k FROM accounting.invoices i2, jsonb_array_elements(i2.line_items) li
       WHERE i2.tenant_id = p_tenant AND i2.customer_id = c.customer_id AND i2.status NOT IN ('draft', 'void') AND nullif(li->>'description', '') IS NOT NULL
       GROUP BY 1 ORDER BY 2 DESC LIMIT 3) t)
  FROM c
  JOIN accounting.customers cu ON cu.id = c.customer_id AND coalesce(cu.is_active, true)
  LEFT JOIN LATERAL (SELECT x.id FROM crm.companies x WHERE x.tenant_id = p_tenant AND x.customer_id = c.customer_id ORDER BY x.created_at LIMIT 1) co ON true
  WHERE current_date - c.last_d > greatest(c.med * 1.5, c.med + 7)
    AND current_date - c.last_d <= 365
    AND NOT EXISTS (SELECT 1 FROM revenue.orders ro WHERE ro.tenant_id = p_tenant AND ro.customer_id = c.customer_id AND ro.status = 'open')
    AND NOT EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.company_id = co.id
          AND a.kind IN ('call', 'email', 'meeting') AND a.done_at >= now() - interval '14 days')
    AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
          WHERE ap.tenant_id = p_tenant AND ap.agent = 'winback' AND ap.status = 'done' AND ap.executed_at >= now() - interval '14 days'
            AND x->>'customer_id' = c.customer_id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ORDER BY coalesce(c.yr, 0) DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.quiet_customers(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''ship''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''winback'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''ship''::text, ''close''::text', '''ship''::text, ''winback''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''season'', ''ship''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''winback'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''season'', ''ship'')', '''season'', ''ship'', ''winback'')');
    src := replace(src, '''season'', ''ship'']', '''season'', ''ship'', ''winback'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'winback' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'yearly')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'winback:' || d.customer_id || ':' || d.last_order, 'customer_id', d.customer_id, 'customer', d.customer, 'email', d.email,
          'company_id', d.company_id, 'orders', d.orders, 'last_order', d.last_order, 'days_since', d.days_since, 'usual_gap', d.usual_gap,
          'avg_order', d.avg_order, 'last_amount', d.last_amount, 'yearly', d.yearly, 'shrinking', d.shrinking, 'usual_items', to_jsonb(d.usual_items),
          'subject', 'Checking in from us',
          'body', 'Hello' || coalesce(' ' || d.customer, '') || ',' || chr(10) || chr(10)
            || 'It has been a little while since your last order on ' || to_char(d.last_order, 'FMDD FMMonth') || ', so I wanted to check in.'
            || coalesce(' Are you running low on ' || array_to_string(d.usual_items[1:2], ' or ') || '?', '')
            || ' If anything has changed on your side, or there is something we could do better, I would really like to hear it.'
            || chr(10) || chr(10) || 'Just reply here and I can put your usual order together for you.' || chr(10) || chr(10) || 'Thank you',
          'link', '/saas/accounting/customers') AS x
      FROM planning.quiet_customers(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 customer going quiet' ELSE jsonb_array_length(items) || ' customers going quiet' END;
    summary := 'Customers who have gone well past their own usual time between orders, with no open order and nobody in touch for 14 days. The total is what they spent with you over the last 12 months. Each has a drafted check-in, sent from your own mail. Approving logs it in your CRM.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'winback' THEN
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = (it->>'customer_id')::uuid
                AND i.status NOT IN ('draft', 'void') AND i.invoice_date > (it->>'last_order')::date) THEN
            queued := queued + 1;   -- They ordered again since
          ELSE
            IF nullif(it->>'company_id', '') IS NOT NULL THEN
              INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, company_id, owner_id, created_by)
              VALUES (p_tenant, 'email', 'Checked in: no order for ' || (it->>'days_since') || ' days', it->>'body', now(),
                (it->>'company_id')::uuid, auth.uid(), auth.uid());
            END IF;
            logged := logged + 1;
          END IF;
        END LOOP;
        res := jsonb_build_object('checked_in', logged, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' check-in' ELSE ' check-ins' END || ' logged' || CASE WHEN logged > 0 THEN ' (send the drafted emails from your mail)' ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' had ordered again' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'winback' THEN
      -- Judge after 30 days: worked if they ordered again
      CONTINUE WHEN r.executed_at > now() - interval '30 days';
      ok := EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.customer_id = (r.it->>'customer_id')::uuid
               AND i.status NOT IN ('draft', 'void') AND i.created_at > r.executed_at AND i.created_at <= r.executed_at + interval '30 days');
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
    ELSE NULL END
$$;
