-- 190: Cold quotes agent.
-- Learns how long your customers usually take to accept a quote (median days from issue to accepted, from
-- at least 3 accepted quotes in the last year; 5 days until then). A sent quote goes cold once it has waited
-- one and a half times that (at least 3 days) with nobody touching the contact or deal for 3 days, or when it
-- expires within 5 days. Drafts left unsent for more than 2 days are listed too.
-- Each sent quote gets a drafted follow-up email (sent from your own mail). Approving logs the follow-up as a
-- done email activity on the contact and deal (which pauses it for 3 days), or for drafts a task to send it today.
-- Never runs on its own.

CREATE OR REPLACE FUNCTION planning.quote_pace(p_tenant UUID)
RETURNS TABLE (median_days NUMERIC, accepted INT, wait_days INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH a AS (
    SELECT greatest(q.accepted_at::date - q.issue_date, 0) AS d FROM crm.quotes q
    WHERE q.tenant_id = p_tenant AND q.accepted_at IS NOT NULL AND q.issue_date IS NOT NULL AND q.accepted_at >= now() - interval '365 days'
  )
  SELECT m, n, greatest(3, ceil(coalesce(m, 5) * 1.5))::int
  FROM (SELECT CASE WHEN count(*) >= 3 THEN percentile_cont(0.5) WITHIN GROUP (ORDER BY d)::numeric END AS m, count(*)::int AS n FROM a) x
$$;
REVOKE EXECUTE ON FUNCTION planning.quote_pace(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.cold_quotes(p_tenant UUID)
RETURNS TABLE (quote_id UUID, quote_number TEXT, status TEXT, kind TEXT, contact_id UUID, contact TEXT, email TEXT,
  company_id UUID, company TEXT, deal_id UUID, deal TEXT, total NUMERIC, issue_date DATE, valid_until DATE,
  days_waiting INT, expires_in INT, last_touch DATE, usual_days NUMERIC, wait_days INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH p AS (SELECT * FROM planning.quote_pace(p_tenant)),
  q AS (
    SELECT q.*, c.name AS contact_name, nullif(btrim(c.email), '') AS mail, co.name AS company_name, d.title AS deal_title,
      (current_date - q.issue_date)::int AS waiting,
      (q.valid_until - current_date)::int AS left_days,
      (SELECT max(t) FROM (
         SELECT coalesce(a.done_at, a.created_at)::date AS t FROM crm.activities a
           WHERE a.tenant_id = p_tenant AND a.kind IN ('call', 'email', 'meeting') AND a.done_at IS NOT NULL
             AND ((q.contact_id IS NOT NULL AND a.contact_id = q.contact_id) OR (q.deal_id IS NOT NULL AND a.deal_id = q.deal_id))
         UNION ALL
         SELECT coalesce(e.sent_at, e.created_at)::date FROM crm.emails e
           WHERE e.tenant_id = p_tenant AND e.status = 'sent'
             AND ((q.contact_id IS NOT NULL AND e.contact_id = q.contact_id) OR (q.deal_id IS NOT NULL AND e.deal_id = q.deal_id))
       ) t WHERE t >= q.issue_date) AS touched
    FROM crm.quotes q
    LEFT JOIN crm.contacts c ON c.id = q.contact_id
    LEFT JOIN crm.companies co ON co.id = q.company_id
    LEFT JOIN crm.deals d ON d.id = q.deal_id
    WHERE q.tenant_id = p_tenant AND q.status IN ('sent', 'draft') AND q.invoice_id IS NULL AND q.issue_date IS NOT NULL
      AND (q.valid_until IS NULL OR q.valid_until >= current_date)
      AND (d.id IS NULL OR d.closed_at IS NULL)
      -- A task to send it, made in the last 3 days, already covers a draft
      AND NOT EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.kind = 'task'
            AND a.subject = 'Send quote ' || q.quote_number AND a.created_at >= now() - interval '3 days')
  )
  SELECT q.id, q.quote_number, q.status,
    CASE WHEN q.status = 'draft' THEN 'unsent' WHEN q.left_days <= 5 THEN 'expiring' ELSE 'cold' END,
    q.contact_id, q.contact_name, q.mail, q.company_id, q.company_name, q.deal_id, q.deal_title, q.total, q.issue_date, q.valid_until,
    q.waiting, q.left_days, q.touched, round(p.median_days, 1), p.wait_days
  FROM q CROSS JOIN p
  WHERE (q.status = 'draft' AND q.waiting > 2 AND (q.touched IS NULL OR q.touched < current_date - 2))
     OR (q.status = 'sent' AND (q.touched IS NULL OR q.touched < current_date - 3)
         AND (q.waiting >= p.wait_days OR q.left_days <= 5))
  ORDER BY q.left_days NULLS LAST, q.total DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.cold_quotes(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''renewals''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''quotes'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''renewals''::text, ''close''::text', '''renewals''::text, ''quotes''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''chase'', ''renewals''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''quotes'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''chase'', ''renewals'')', '''chase'', ''renewals'', ''quotes'')');
    src := replace(src, '''chase'', ''renewals'']', '''chase'', ''renewals'', ''quotes'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'quotes' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'total')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'quote:' || d.quote_id || ':' || d.status, 'quote_id', d.quote_id, 'number', d.quote_number, 'status', d.status,
          'kind', d.kind, 'contact_id', d.contact_id, 'contact', d.contact, 'email', d.email, 'company_id', d.company_id,
          'company', d.company, 'deal_id', d.deal_id, 'deal', d.deal, 'total', d.total, 'issue_date', d.issue_date,
          'valid_until', d.valid_until, 'days_waiting', d.days_waiting, 'expires_in', d.expires_in, 'last_touch', d.last_touch,
          'usual_days', d.usual_days, 'wait_days', d.wait_days,
          'subject', CASE WHEN d.status = 'sent' THEN 'Quote ' || d.quote_number || coalesce(' for ' || d.company, '')
            || CASE WHEN d.kind = 'expiring' THEN ': valid until ' || to_char(d.valid_until, 'FMDD FMMonth') ELSE ': any questions?' END END,
          'body', CASE WHEN d.status = 'sent' THEN 'Hello' || coalesce(' ' || split_part(d.contact, ' ', 1), '') || ',' || chr(10) || chr(10)
            || 'I wanted to check in on quote ' || d.quote_number || ', which we sent on ' || to_char(d.issue_date, 'FMDD FMMonth') || '.'
            || CASE WHEN d.kind = 'expiring' THEN ' The prices in it are held until ' || to_char(d.valid_until, 'FMDD FMMonth YYYY') || '.' ELSE '' END
            || chr(10) || chr(10) || 'Is there anything you would like changed, or any questions I can answer to help you decide?'
            || chr(10) || chr(10) || 'Thank you' END,
          'link', '/saas/crm/quote/' || d.quote_id) AS x
      FROM planning.cold_quotes(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 quote going cold' ELSE jsonb_array_length(items) || ' quotes going cold' END;
    summary := 'Sent quotes waiting longer than your customers usually take to accept, or about to expire, with no call or email for 3 days, plus drafts never sent. Each sent quote has a drafted follow-up you send from your own mail. Approving logs the follow-up.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'quotes' THEN
      DECLARE tasks INT := 0;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF NOT EXISTS (SELECT 1 FROM crm.quotes q WHERE q.id = (it->>'quote_id')::uuid AND q.tenant_id = p_tenant
                AND q.status = it->>'status' AND q.invoice_id IS NULL) THEN
            queued := queued + 1;
          ELSIF it->>'status' = 'sent' THEN
            INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, contact_id, company_id, deal_id, owner_id, created_by)
            VALUES (p_tenant, 'email', 'Followed up quote ' || (it->>'number'), it->>'body', now(),
              nullif(it->>'contact_id', '')::uuid, nullif(it->>'company_id', '')::uuid, nullif(it->>'deal_id', '')::uuid, auth.uid(), auth.uid());
            logged := logged + 1;
          ELSE
            INSERT INTO crm.activities (tenant_id, kind, subject, due_on, contact_id, company_id, deal_id, owner_id, created_by)
            VALUES (p_tenant, 'task', 'Send quote ' || (it->>'number'), current_date,
              nullif(it->>'contact_id', '')::uuid, nullif(it->>'company_id', '')::uuid, nullif(it->>'deal_id', '')::uuid, auth.uid(), auth.uid());
            tasks := tasks + 1;
          END IF;
        END LOOP;
        res := jsonb_build_object('followed_up', logged, 'tasks', tasks, 'changed', queued,
          'message', logged || ' follow-ups logged' || CASE WHEN logged > 0 THEN ' (send the drafted emails from your mail)' ELSE '' END
            || CASE WHEN tasks > 0 THEN ', ' || tasks || ' tasks to send drafts today' ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' quotes had changed and were skipped' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'quotes' THEN
      -- Worked if a followed-up quote was accepted within 14 days, or a draft was sent within 7
      ok := EXISTS (SELECT 1 FROM crm.quotes q WHERE q.id = (r.it->>'quote_id')::uuid AND
              CASE WHEN r.it->>'status' = 'sent' THEN q.accepted_at BETWEEN r.executed_at AND r.executed_at + interval '14 days'
                   ELSE q.status <> 'draft' AND q.updated_at BETWEEN r.executed_at AND r.executed_at + interval '7 days' END);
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
    ELSE NULL END
$$;
