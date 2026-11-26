-- 165: Customer credit agent.
-- Adds a credit limit to customers and checks every open sales order before it is invoiced:
--   what the customer would owe (unpaid invoices + other open orders + this order) against their limit,
--   any invoice more than 30 days overdue, and new customers with no limit and no payment history.
-- With no limit set, it uses a learned one: twice the largest invoice the customer paid in the last year
-- (needs at least 3 paid invoices). Every open order is shown with what was found; approving invoices
-- only the orders that passed, through revenue.invoice_order. Orders that didn't stay open for you.
-- Amounts are added as they are, without currency conversion. Never auto-runs.

ALTER TABLE accounting.customers ADD COLUMN IF NOT EXISTS credit_limit NUMERIC
  CHECK (credit_limit IS NULL OR (credit_limit >= 0 AND credit_limit < 1e12));

CREATE OR REPLACE FUNCTION accounting.set_credit_limit(p_tenant UUID, p_customer UUID, p_limit NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only an owner, admin or accountant can set credit limits';
  END IF;
  IF p_limit IS NOT NULL AND (p_limit < 0 OR p_limit >= 1e12) THEN RAISE EXCEPTION 'Enter a limit of zero or more'; END IF;
  UPDATE accounting.customers SET credit_limit = round(p_limit, 2) WHERE id = p_customer AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
END $$;
REVOKE EXECUTE ON FUNCTION accounting.set_credit_limit(UUID, UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.set_credit_limit(UUID, UUID, NUMERIC) TO authenticated;

CREATE OR REPLACE FUNCTION planning.credit_review(p_tenant UUID)
RETURNS TABLE (id UUID, number INT, customer_id UUID, customer TEXT, order_date DATE, currency TEXT, total NUMERIC,
  owed NUMERIC, open_orders NUMERIC, exposure NUMERIC, credit_limit NUMERIC, limit_source TEXT, overdue NUMERIC, flags TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH o AS (
    SELECT o.*, c.name AS customer, c.credit_limit AS set_limit,
      (SELECT coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0) FROM accounting.invoices i
         WHERE i.tenant_id = p_tenant AND i.customer_id = o.customer_id AND i.status IN ('sent', 'partial')) AS owed,
      (SELECT coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0) FROM accounting.invoices i
         WHERE i.tenant_id = p_tenant AND i.customer_id = o.customer_id AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 30) AS overdue,
      (SELECT coalesce(sum(x.total), 0) FROM revenue.orders x WHERE x.tenant_id = p_tenant AND x.customer_id = o.customer_id
         AND x.status = 'open' AND x.invoice_id IS NULL AND x.id <> o.id AND x.created_at < o.created_at) AS open_orders,
      (SELECT CASE WHEN count(*) >= 3 THEN 2 * max(i.amount) END FROM accounting.invoices i
         WHERE i.tenant_id = p_tenant AND i.customer_id = o.customer_id AND i.status = 'paid' AND i.invoice_date >= current_date - 365) AS learned
    FROM revenue.orders o JOIN accounting.customers c ON c.id = o.customer_id
    WHERE o.tenant_id = p_tenant AND o.status = 'open' AND o.invoice_id IS NULL
  )
  SELECT o.id, o.number, o.customer_id, o.customer, o.order_date, o.currency, o.total, o.owed, o.open_orders,
    o.owed + o.open_orders + o.total, coalesce(o.set_limit, o.learned),
    CASE WHEN o.set_limit IS NOT NULL THEN 'Credit limit you set' WHEN o.learned IS NOT NULL THEN 'Learned: 2x the largest invoice they paid this year' END,
    o.overdue,
    array_remove(ARRAY[
      CASE WHEN coalesce(o.set_limit, o.learned) IS NOT NULL AND o.owed + o.open_orders + o.total > coalesce(o.set_limit, o.learned)
        THEN 'Would owe ' || round(o.owed + o.open_orders + o.total, 2) || ', over the ' || round(coalesce(o.set_limit, o.learned), 2) || ' limit' END,
      CASE WHEN o.overdue > 0 THEN round(o.overdue, 2) || ' more than 30 days overdue' END,
      CASE WHEN o.set_limit IS NULL AND o.learned IS NULL THEN 'No credit limit and not enough payment history to learn one' END
    ], NULL)
  FROM o
$$;
REVOKE EXECUTE ON FUNCTION planning.credit_review(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''payroll''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''credit'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''payroll''::text, ''close''::text', '''payroll''::text, ''credit''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''close''[^\n]*''payroll''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''credit'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := regexp_replace(src, '(''close''[^\n]*''payroll'')([)\]])', '\1, ''credit''\2', 'g');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'credit' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'date'), '[]'::jsonb), coalesce(sum((x->>'base_amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'order:' || r.id, 'order_id', r.id, 'number', r.number, 'customer_id', r.customer_id, 'customer', r.customer,
          'date', r.order_date, 'currency', r.currency, 'amount', r.total, 'owed', r.owed, 'open_orders', r.open_orders,
          'exposure', r.exposure, 'limit', r.credit_limit, 'limit_source', r.limit_source, 'overdue', r.overdue,
          'base_amount', CASE WHEN cardinality(r.flags) = 0 THEN r.total ELSE 0 END,
          'clean', cardinality(r.flags) = 0, 'flags', r.flags, 'link', '/saas/revenue/orders') AS x
      FROM planning.credit_review(p_tenant) r LIMIT 100
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 sales order credit-checked' ELSE jsonb_array_length(items) || ' sales orders credit-checked' END;
    summary := 'What each customer would owe against their credit limit, and any invoices more than 30 days overdue. Approving invoices only the orders that passed; the rest stay open for you to decide.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'credit' THEN
      DECLARE why TEXT;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          BEGIN
            IF NOT EXISTS (SELECT 1 FROM planning.credit_review(p_tenant) r
                WHERE r.id = (it->>'order_id')::uuid AND cardinality(r.flags) = 0 AND r.total = (it->>'amount')::numeric) THEN
              queued := queued + 1; CONTINUE;
            END IF;
            PERFORM revenue.invoice_order(p_tenant, (it->>'order_id')::uuid);
            logged := logged + 1;
          EXCEPTION WHEN OTHERS THEN queued := queued + 1; why := coalesce(why, SQLERRM);
          END;
        END LOOP;
        res := jsonb_build_object('invoiced', logged, 'held', queued,
          'message', logged || ' orders invoiced' || CASE WHEN queued > 0 THEN ', ' || queued || ' left open because of their credit or a change' || coalesce(' (' || why || ')', '') ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'credit' THEN
      -- Worked if the invoice from the order was paid
      ok := EXISTS (SELECT 1 FROM revenue.orders o JOIN accounting.invoices i ON i.id = o.invoice_id
               WHERE o.id = (r.it->>'order_id')::uuid AND i.status = 'paid');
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
    ELSE NULL END
$$;
