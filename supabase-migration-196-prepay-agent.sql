-- 196: Payments at risk agent.
-- Collections chases invoices once they are overdue. This one works before that: for invoices falling due in
-- the next 14 days, it looks for signs the customer will pay late:
--   behind       they already have another invoice overdue
--   usually_late they usually pay late (median 3+ days late over at least 2 paid invoices)
--   slowing      their last two payments came in later than their usual
--   large        this invoice is over 2.5x their usual invoice
-- Each gets a friendly pre-due reminder you send from your own mail. Approving logs it on the CRM company;
-- the invoice is not proposed again for 7 days. Worked if it was paid in full by its due date.

CREATE OR REPLACE FUNCTION planning.payments_at_risk(p_tenant UUID)
RETURNS TABLE (invoice_id UUID, invoice_number TEXT, customer_id UUID, customer TEXT, email TEXT, company_id UUID,
  due_date DATE, due_in INT, balance NUMERIC, currency TEXT, flags TEXT[], reasons TEXT[], overdue NUMERIC, usual_late NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH inv AS (
    SELECT i.*, i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) AS bal
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.customer_id IS NOT NULL
  ), paid AS (
    SELECT i.customer_id, i.paid_at::date - i.due_date AS late,
      row_number() OVER (PARTITION BY i.customer_id ORDER BY i.paid_at DESC) AS rn
    FROM inv i WHERE i.status = 'paid' AND i.paid_at IS NOT NULL AND i.due_date IS NOT NULL AND i.due_date > i.invoice_date
      AND i.paid_at >= now() - interval '365 days'
  ), hist AS (
    SELECT p.customer_id, count(*) AS n,
      percentile_cont(0.5) WITHIN GROUP (ORDER BY p.late) AS med,
      avg(p.late) FILTER (WHERE p.rn <= 2) AS recent
    FROM paid p GROUP BY p.customer_id
  ), c AS (
    SELECT i.*, cu.name AS cname, nullif(btrim(coalesce(cu.email, i.customer_email)), '') AS mail, h.n, h.med, h.recent,
      (SELECT sum(o.bal) FROM inv o WHERE o.customer_id = i.customer_id AND o.id <> i.id AND o.bal > 0 AND o.due_date < current_date) AS od,
      (SELECT o.invoice_number FROM inv o WHERE o.customer_id = i.customer_id AND o.id <> i.id AND o.status = 'partial'
         AND o.invoice_date < i.invoice_date ORDER BY o.invoice_date LIMIT 1) AS part_inv,
      (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY o.amount) FROM inv o WHERE o.customer_id = i.customer_id AND o.id <> i.id HAVING count(*) >= 3) AS usual_amt,
      (SELECT x.id FROM crm.companies x WHERE x.tenant_id = p_tenant AND x.customer_id = i.customer_id ORDER BY x.created_at LIMIT 1) AS co
    FROM inv i
    JOIN accounting.customers cu ON cu.id = i.customer_id
    LEFT JOIN hist h ON h.customer_id = i.customer_id
    WHERE i.status IN ('sent', 'partial') AND i.bal > 0 AND i.due_date BETWEEN current_date AND current_date + 14
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'prepay' AND ap.status = 'done' AND ap.executed_at >= now() - interval '7 days'
              AND x->>'invoice_id' = i.id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ), f AS (
    SELECT c.*, array_remove(ARRAY[
        CASE WHEN c.od > 0 THEN 'behind' END,
        CASE WHEN c.n >= 2 AND c.med >= 3 THEN 'usually_late' END,
        CASE WHEN c.n >= 3 AND c.recent >= coalesce(c.med, 0) + 5 THEN 'slowing' END,
        CASE WHEN c.usual_amt > 0 AND c.amount > c.usual_amt * 2.5 THEN 'large' END
      ], NULL) AS fl
    FROM c
  )
  SELECT f.id, f.invoice_number, f.customer_id, f.cname, f.mail, f.co, f.due_date, (f.due_date - current_date)::int,
    round(f.bal, 2), f.currency, f.fl,
    array_remove(ARRAY[
      CASE WHEN 'behind' = ANY(f.fl) THEN round(f.od, 2) || ' already overdue on other invoices' END,
      CASE WHEN 'usually_late' = ANY(f.fl) THEN 'Usually pays ' || round(f.med::numeric) || ' days late' END,
      CASE WHEN 'slowing' = ANY(f.fl) THEN 'Last two payments came ' || round(f.recent::numeric) || ' days after due, slower than usual' END,
      CASE WHEN 'part_pays' = ANY(f.fl) THEN 'Left ' || f.part_inv || ' part paid' END,
      CASE WHEN 'large' = ANY(f.fl) THEN round(f.amount / f.usual_amt::numeric, 1) || 'x their usual invoice' END
    ], NULL),
    round(f.od, 2), round(f.med::numeric, 1)
  FROM f WHERE cardinality(f.fl) > 0
  ORDER BY f.due_date, f.bal DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.payments_at_risk(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''billcheck''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''prepay'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''billcheck''::text, ''close''::text', '''billcheck''::text, ''prepay''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''margin'', ''billcheck''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''prepay'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''margin'', ''billcheck'')', '''margin'', ''billcheck'', ''prepay'')');
    src := replace(src, '''margin'', ''billcheck'']', '''margin'', ''billcheck'', ''prepay'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'prepay' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'balance')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'prepay:' || d.invoice_id || ':' || d.due_date, 'invoice_id', d.invoice_id, 'invoice_number', d.invoice_number,
          'customer_id', d.customer_id, 'customer', d.customer, 'email', d.email, 'company_id', d.company_id, 'due_date', d.due_date,
          'due_in', d.due_in, 'balance', d.balance, 'currency', d.currency, 'flags', to_jsonb(d.flags), 'reasons', to_jsonb(d.reasons),
          'overdue', d.overdue, 'usual_late', d.usual_late,
          'subject', 'Invoice ' || d.invoice_number || ' due ' || to_char(d.due_date, 'FMDD FMMonth'),
          'body', 'Hello' || coalesce(' ' || d.customer, '') || ',' || chr(10) || chr(10)
            || 'A quick note ahead of time: invoice ' || d.invoice_number || ' for ' || d.balance || ' ' || coalesce(d.currency, '')
            || ' falls due on ' || to_char(d.due_date, 'FMDay FMDD FMMonth') || '.'
            || CASE WHEN 'behind' = ANY(d.flags) THEN ' There is also ' || d.overdue || ' still open on earlier invoices, so it would help to settle those at the same time.' ELSE '' END
            || chr(10) || chr(10) || 'If anything is holding it up on your side, or it would help to split it, just reply and we can sort it out before the date.'
            || chr(10) || chr(10) || 'Thank you',
          'link', '/saas/accounting/invoice/' || d.invoice_id) AS x
      FROM planning.payments_at_risk(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 payment at risk of being late' ELSE jsonb_array_length(items) || ' payments at risk of being late' END;
    summary := 'Invoices due in the next 14 days from customers who are already behind, usually pay late, are paying slower lately, or got a much larger invoice than usual. Each has a friendly reminder to send before the due date. Approving logs it in your CRM.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'prepay' THEN
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = (it->>'invoice_id')::uuid AND i.tenant_id = p_tenant
                AND i.status IN ('sent', 'partial') AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0) THEN
            queued := queued + 1;   -- Paid since
            CONTINUE;
          END IF;
          IF nullif(it->>'company_id', '') IS NOT NULL THEN
            INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, company_id, owner_id, created_by)
            VALUES (p_tenant, 'email', 'Reminder before due: ' || (it->>'invoice_number'), it->>'body', now(), (it->>'company_id')::uuid, auth.uid(), auth.uid());
          END IF;
          logged := logged + 1;
        END LOOP;
        res := jsonb_build_object('reminded', logged, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' reminder' ELSE ' reminders' END || ' logged' || CASE WHEN logged > 0 THEN ' (send the drafted emails from your mail)' ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' were paid already' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'prepay' THEN
      -- Judge the day after it fell due: worked if paid in full by then
      CONTINUE WHEN (r.it->>'due_date')::date >= current_date;
      ok := EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = (r.it->>'invoice_id')::uuid
               AND (i.status = 'paid' AND i.paid_at::date <= (r.it->>'due_date')::date));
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
    WHEN 'billcheck' THEN 'vendor:' || (it->>'vendor_id') || ':' || coalesce(it->'flags'->>0, '')
    WHEN 'prepay' THEN 'cust:' || (it->>'customer_id')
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
    ELSE NULL END
$$;
