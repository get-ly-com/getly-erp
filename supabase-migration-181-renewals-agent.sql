-- 181: Contract renewals agent.
-- Looks at active contracts whose decision date is coming up: the last day to give notice before an
-- auto-renewing contract rolls over, or the end date of one that doesn't renew. For each it weighs how
-- the relationship is actually going and recommends renew or end:
--   suppliers: how late they usually deliver (planning.vendor_lateness) and what you spent with them in the
--              last 12 months against the contract value,
--   customers: how much they owe more than 30 days overdue and what they were invoiced in the last 12 months.
-- Approving does what it recommends: renew through revenue.set_contract_status, or end by turning off
-- auto-renew and logging the decision, with a drafted notice email you send from your own mail.
-- Never runs on its own.

CREATE OR REPLACE FUNCTION planning.contract_renewals(p_tenant UUID)
RETURNS TABLE (contract_id UUID, number INT, title TEXT, kind TEXT, counterparty TEXT, party_id UUID, email TEXT,
  value NUMERIC, currency TEXT, end_date DATE, decide_by DATE, days_left INT, auto_renew BOOLEAN, renewal_months INT,
  usual_late NUMERIC, deliveries INT, spent_12m NUMERIC, overdue NUMERIC, billed_12m NUMERIC,
  recommend TEXT, reasons TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH c AS (
    SELECT c.*, coalesce(c.vendor_id, c.customer_id) AS party,
      CASE WHEN c.auto_renew AND c.notice_days > 0 THEN c.end_date - c.notice_days ELSE c.end_date END AS by_date
    FROM revenue.contracts c
    WHERE c.tenant_id = p_tenant AND c.status = 'active' AND c.end_date IS NOT NULL
  ), s AS (
    SELECT c.*,
      coalesce(nullif(btrim(v.email), ''), nullif(btrim(cu.email), '')) AS mail,
      vl.avg_late, vl.deliveries AS dl,
      (SELECT sum(b.amount) FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.vendor_id = c.vendor_id
         AND b.status <> 'void' AND b.bill_date >= current_date - 365) AS spent,
      (SELECT sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) FROM accounting.invoices i
         WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 30) AS od,
      (SELECT sum(i.amount) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id
         AND i.status NOT IN ('draft', 'void') AND i.invoice_date >= current_date - 365) AS billed
    FROM c
    LEFT JOIN accounting.vendors v ON v.id = c.vendor_id
    LEFT JOIN accounting.customers cu ON cu.id = c.customer_id
    LEFT JOIN planning.vendor_lateness(p_tenant) vl ON vl.vendor_id = c.vendor_id
    -- Decision due within its alert window (at least 30 days), or already missed and still open
    WHERE c.by_date <= current_date + greatest(coalesce(c.alert_days, 30), 30)
      AND NOT EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = c.id
            AND e.kind IN ('renewal_decided', 'renewed', 'terminated') AND e.created_at >= now() - interval '14 days')
  ), r AS (
    SELECT s.*, array_remove(ARRAY[
        CASE WHEN s.avg_late >= 3 AND s.dl >= 2 THEN 'Usually ' || round(s.avg_late, 1) || ' days late over ' || s.dl || ' deliveries' END,
        CASE WHEN coalesce(s.od, 0) > 0 THEN round(s.od, 2) || ' more than 30 days overdue' END
      ], NULL) AS bad,
      array_remove(ARRAY[
        CASE WHEN s.vendor_id IS NOT NULL AND s.value > 0 AND coalesce(s.spent, 0) < s.value * 0.25
          THEN 'You spent ' || coalesce(round(s.spent), 0) || ' with them this year, under a quarter of the ' || round(s.value) || ' contract' END,
        CASE WHEN s.customer_id IS NOT NULL AND s.value > 0 AND coalesce(s.billed, 0) < s.value * 0.25
          THEN 'Invoiced ' || coalesce(round(s.billed), 0) || ' this year against a ' || round(s.value) || ' contract' END
      ], NULL) AS soft
    FROM s
  )
  SELECT r.id, r.number, r.title, r.kind, r.counterparty, r.party, r.mail, r.value, r.currency, r.end_date, r.by_date,
    (r.by_date - current_date)::int, r.auto_renew, r.renewal_months,
    round(r.avg_late, 1), r.dl, round(r.spent, 2), round(r.od, 2), round(r.billed, 2),
    CASE WHEN cardinality(r.bad) > 0 THEN 'end' WHEN cardinality(r.soft) > 0 THEN 'renegotiate' ELSE 'renew' END,
    CASE WHEN cardinality(r.bad) > 0 THEN r.bad || r.soft WHEN cardinality(r.soft) > 0 THEN r.soft
      ELSE ARRAY[CASE WHEN r.vendor_id IS NOT NULL THEN 'Delivers on time and you use the contract'
                      WHEN r.customer_id IS NOT NULL THEN 'Pays on time and buys under the contract'
                      ELSE 'Nothing against it' END] END
  FROM r
  ORDER BY r.by_date
$$;
REVOKE EXECUTE ON FUNCTION planning.contract_renewals(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''chase''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''renewals'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''chase''::text, ''close''::text', '''chase''::text, ''renewals''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''stock'', ''chase''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''renewals'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''stock'', ''chase'')', '''stock'', ''chase'', ''renewals'')');
    src := replace(src, '''stock'', ''chase'']', '''stock'', ''chase'', ''renewals'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'renewals' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'decide_by'), '[]'::jsonb), coalesce(sum((x->>'value')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'contract:' || d.contract_id || ':' || d.end_date, 'contract_id', d.contract_id, 'number', d.number,
          'title', d.title, 'kind', d.kind, 'counterparty', d.counterparty, 'party_id', d.party_id, 'email', d.email,
          'value', d.value, 'currency', d.currency, 'end_date', d.end_date, 'decide_by', d.decide_by, 'days_left', d.days_left,
          'auto_renew', d.auto_renew, 'renewal_months', d.renewal_months, 'usual_late', d.usual_late, 'deliveries', d.deliveries,
          'spent_12m', d.spent_12m, 'overdue', d.overdue, 'billed_12m', d.billed_12m,
          'recommend', d.recommend, 'reasons', to_jsonb(d.reasons),
          'subject', CASE WHEN d.recommend = 'end' AND d.auto_renew THEN 'Notice: ' || d.title || ' will not renew'
                          WHEN d.recommend = 'renegotiate' THEN 'Reviewing ' || d.title || ' before it ' || CASE WHEN d.auto_renew THEN 'renews' ELSE 'ends' END END,
          'body', CASE WHEN d.recommend = 'renegotiate' THEN 'Hello,' || chr(10) || chr(10) || 'Our agreement "' || d.title || '" '
            || CASE WHEN d.auto_renew THEN 'renews on ' ELSE 'ends on ' END || to_char(d.end_date, 'FMDD FMMonth YYYY')
            || '. Our volume this year has been lower than the agreement assumed, so before ' || CASE WHEN d.auto_renew THEN 'it renews' ELSE 'we renew' END
            || ' we would like to review the terms and the committed amount with you.' || chr(10) || chr(10)
            || 'Could we set up a short call in the next two weeks?' || chr(10) || chr(10) || 'Thank you'
            WHEN d.recommend = 'end' AND d.auto_renew THEN 'Hello,' || chr(10) || chr(10) || 'This is our written notice that we will not renew "' || d.title
            || '". It will end on ' || to_char(d.end_date, 'FMDD FMMonth YYYY') || ' as agreed.' || chr(10) || chr(10)
            || 'Please confirm you have received this notice.' || chr(10) || chr(10) || 'Thank you' END,
          'link', '/saas/docs/contracts/' || d.contract_id) AS x
      FROM planning.contract_renewals(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 contract to decide on' ELSE jsonb_array_length(items) || ' contracts to decide on' END;
    summary := 'Contracts whose notice date or end date is coming up, with a renew or end recommendation from how the supplier delivers, what you spend, and how the customer pays. Approving renews or turns off renewal; notice emails are sent from your own mail.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'renewals' THEN
      DECLARE ended INT := 0; talk INT := 0;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF NOT EXISTS (SELECT 1 FROM revenue.contracts k WHERE k.id = (it->>'contract_id')::uuid AND k.tenant_id = p_tenant
                AND k.status = 'active' AND k.end_date = (it->>'end_date')::date) THEN
            queued := queued + 1;
          ELSIF it->>'recommend' = 'renew' THEN
            PERFORM revenue.set_contract_status(p_tenant, (it->>'contract_id')::uuid, 'renew', '{}'::jsonb);
            logged := logged + 1;
          ELSIF it->>'recommend' = 'renegotiate' THEN
            PERFORM revenue.contract_event((it->>'contract_id')::uuid, 'renewal_decided',
              'Renewals agent: renegotiate before ' || to_char((it->>'end_date')::date, 'FMDD Mon YYYY') || '. '
              || coalesce((SELECT string_agg(r, '; ') FROM jsonb_array_elements_text(it->'reasons') r), ''));
            talk := talk + 1;
          ELSE
            UPDATE revenue.contracts SET auto_renew = false, updated_at = now() WHERE id = (it->>'contract_id')::uuid;
            PERFORM revenue.contract_event((it->>'contract_id')::uuid, 'renewal_decided',
              'Renewals agent: decided not to renew. Ends ' || to_char((it->>'end_date')::date, 'FMDD Mon YYYY') || '. '
              || coalesce((SELECT string_agg(r, '; ') FROM jsonb_array_elements_text(it->'reasons') r), ''));
            ended := ended + 1;
          END IF;
        END LOOP;
        res := jsonb_build_object('renewed', logged, 'ending', ended, 'renegotiate', talk, 'changed', queued,
          'message', logged || ' renewed, ' || ended || ' set to end, ' || talk || ' to renegotiate' || CASE WHEN ended + talk > 0 THEN ' (send the drafted emails from your mail)' ELSE '' END
            || CASE WHEN queued > 0 THEN '; ' || queued || ' contracts had changed and were skipped' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'renewals' THEN
      -- Renewals worked if the contract wasn't ended within 90 days; endings worked if it wasn't renewed again
      ok := CASE WHEN r.it->>'recommend' = 'renegotiate'
        THEN EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = (r.it->>'contract_id')::uuid
               AND e.kind IN ('modified', 'renewed', 'terminated', 'expired') AND e.created_at > r.executed_at)
        WHEN r.it->>'recommend' = 'renew'
        THEN NOT EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = (r.it->>'contract_id')::uuid
               AND e.kind = 'terminated' AND e.created_at BETWEEN r.executed_at AND r.executed_at + interval '90 days')
        ELSE NOT EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = (r.it->>'contract_id')::uuid
               AND e.kind = 'renewed' AND e.created_at > r.executed_at) END;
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
    ELSE NULL END
$$;
