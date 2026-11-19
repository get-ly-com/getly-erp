-- 180: Late supplier delivery agent.
-- Finds approved purchase orders that are past their expected date and not fully received, plus orders due in
-- the next 2 days from suppliers who are usually late (learned: their average days late on past deliveries).
-- Each one comes with a drafted chase email to the supplier. Approving records the chase (planning.supplier_chases)
-- so the order isn't proposed again for 3 days; the email is sent from your own mail app with one click.
-- Never auto-runs: nothing is sent by the system.

CREATE TABLE IF NOT EXISTS planning.supplier_chases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  po_id UUID NOT NULL,
  chased_on DATE NOT NULL DEFAULT current_date,
  chased_by UUID,
  note TEXT CHECK (length(note) <= 2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS supplier_chases_po ON planning.supplier_chases (tenant_id, po_id, chased_on);
ALTER TABLE planning.supplier_chases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.supplier_chases FROM PUBLIC, anon, authenticated;

-- How late each supplier usually is: first receipt date against the expected date, last 12 months
CREATE OR REPLACE FUNCTION planning.vendor_lateness(p_tenant UUID)
RETURNS TABLE (vendor_id UUID, deliveries INT, avg_late NUMERIC, late_share NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT po.vendor_id, count(*)::int, round(avg(greatest(r.first_on - po.expected_date, 0)), 1),
    round(avg(CASE WHEN r.first_on > po.expected_date THEN 1 ELSE 0 END), 2)
  FROM accounting.purchase_orders po
  JOIN LATERAL (SELECT min(x.received_on) AS first_on FROM procure.receipts x WHERE x.po_id = po.id) r ON r.first_on IS NOT NULL
  WHERE po.tenant_id = p_tenant AND po.expected_date IS NOT NULL AND po.order_date >= current_date - 365
  GROUP BY po.vendor_id
$$;
REVOKE EXECUTE ON FUNCTION planning.vendor_lateness(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.late_deliveries(p_tenant UUID)
RETURNS TABLE (po_id UUID, po_number TEXT, vendor_id UUID, vendor TEXT, email TEXT, expected_date DATE, days_late INT,
  ordered NUMERIC, received NUMERIC, amount NUMERIC, kind TEXT, usual_late NUMERIC, deliveries INT, last_chased DATE)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH po AS (
    SELECT p.*, v.name AS vendor, nullif(btrim(v.email), '') AS email,
      (SELECT coalesce(sum((l->>'quantity')::numeric), 0) FROM jsonb_array_elements(p.line_items) l WHERE coalesce(l->>'quantity', '') ~ '^[0-9.]+$') AS ordered,
      (SELECT coalesce(sum(rl.quantity - coalesce(rl.rejected, 0)), 0) FROM procure.receipts r JOIN procure.receipt_lines rl ON rl.receipt_id = r.id WHERE r.po_id = p.id) AS received,
      (SELECT max(c.chased_on) FROM planning.supplier_chases c WHERE c.tenant_id = p_tenant AND c.po_id = p.id) AS last_chased
    FROM accounting.purchase_orders p JOIN accounting.vendors v ON v.id = p.vendor_id
    WHERE p.tenant_id = p_tenant AND p.status = 'approved' AND p.expected_date IS NOT NULL
  )
  SELECT po.id, po.po_number, po.vendor_id, po.vendor, po.email, po.expected_date, (current_date - po.expected_date)::int,
    po.ordered, po.received, po.amount,
    CASE WHEN po.expected_date < current_date THEN 'late' ELSE 'at_risk' END, vl.avg_late, coalesce(vl.deliveries, 0), po.last_chased
  FROM po LEFT JOIN planning.vendor_lateness(p_tenant) vl ON vl.vendor_id = po.vendor_id
  WHERE po.received < po.ordered
    AND (po.last_chased IS NULL OR po.last_chased < current_date - 3)
    AND (po.expected_date < current_date
         OR (po.expected_date <= current_date + 2 AND vl.deliveries >= 2 AND vl.avg_late >= 3))
$$;
REVOKE EXECUTE ON FUNCTION planning.late_deliveries(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''stock''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''chase'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''stock''::text, ''close''::text', '''stock''::text, ''chase''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''credit'', ''stock''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''chase'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''credit'', ''stock'')', '''credit'', ''stock'', ''chase'')');
    src := replace(src, '''credit'', ''stock'']', '''credit'', ''stock'', ''chase'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'chase' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY (x->>'days_late')::int DESC), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'po:' || d.po_id, 'po_id', d.po_id, 'po_number', d.po_number, 'vendor_id', d.vendor_id, 'vendor', d.vendor,
          'email', d.email, 'expected_date', d.expected_date, 'days_late', d.days_late, 'ordered', d.ordered, 'received', d.received,
          'amount', d.amount, 'kind', d.kind, 'usual_late', d.usual_late, 'deliveries', d.deliveries, 'last_chased', d.last_chased,
          'subject', d.po_number || CASE WHEN d.kind = 'late' THEN ': delivery was due ' || to_char(d.expected_date, 'FMDD Mon') ELSE ': confirming delivery on ' || to_char(d.expected_date, 'FMDD Mon') END,
          'body', 'Hello ' || d.vendor || E',\n\n' ||
            CASE WHEN d.kind = 'late'
              THEN 'Our order ' || d.po_number || ' was due on ' || to_char(d.expected_date, 'FMDD FMMonth YYYY') || ' and '
                || CASE WHEN d.received > 0 THEN 'we have received ' || trim(to_char(d.received, 'FM999999990.##')) || ' of ' || trim(to_char(d.ordered, 'FM999999990.##')) || ' so far.' ELSE 'has not arrived yet.' END
                || E'\n\nCould you let us know when the rest will be delivered?'
              ELSE 'Our order ' || d.po_number || ' is due on ' || to_char(d.expected_date, 'FMDD FMMonth YYYY') || E'.\n\nCould you confirm it is on track for that date?' END
            || E'\n\nThank you.',
          'link', '/saas/accounting/purchase-orders') AS x
      FROM planning.late_deliveries(p_tenant) d LIMIT 100
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 supplier delivery to chase' ELSE jsonb_array_length(items) || ' supplier deliveries to chase' END;
    summary := 'Approved orders past their expected date and not fully received, and orders due soon from suppliers who are usually late. Each has a drafted email you send from your own mail. Approving records the chase so the order isn''t proposed again for 3 days.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'chase' THEN
      FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
        IF EXISTS (SELECT 1 FROM accounting.purchase_orders po WHERE po.id = (it->>'po_id')::uuid AND po.tenant_id = p_tenant AND po.status = 'approved') THEN
          INSERT INTO planning.supplier_chases (tenant_id, po_id, chased_by, note)
            VALUES (p_tenant, (it->>'po_id')::uuid, auth.uid(), left(it->>'subject', 2000));
          logged := logged + 1;
        ELSE queued := queued + 1;
        END IF;
      END LOOP;
      res := jsonb_build_object('chased', logged, 'changed', queued,
        'message', logged || ' chases recorded. Send the drafted emails from your mail app' || CASE WHEN queued > 0 THEN '; ' || queued || ' orders had changed and were skipped' ELSE '' END || '.');

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'chase' THEN
      -- Worked if stock arrived on that order within 7 days of the chase
      ok := EXISTS (SELECT 1 FROM procure.receipts x WHERE x.po_id = (r.it->>'po_id')::uuid
               AND x.received_on BETWEEN r.executed_at::date AND r.executed_at::date + 7);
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
    ELSE NULL END
$$;
