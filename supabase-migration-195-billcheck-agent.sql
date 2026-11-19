-- 195: Bill check agent.
-- Before you pay, checks every unpaid supplier bill (draft, open or part paid) for signs it shouldn't be:
--   same_ref     another bill from that supplier carries the same reference number (ignoring letters/dashes)
--   same_amount  another bill from that supplier for the same amount (within 0.5%) within 30 days
--   bank_changed the supplier's bank details were changed in the last 30 days and they have been paid before
--   spike        over 3x what this supplier usually bills (median, at least 3 earlier bills)
--   new_supplier a supplier added in the last 30 days, no purchase order, and over your usual bill size
--   short_terms  due in under half the days this supplier usually gives (at least 2 earlier bills)
-- Approving puts each bill on hold in Bill approvals, so no payment run can pay it until someone with
-- approval rights releases it. Bills it has already held are not proposed again.

CREATE OR REPLACE FUNCTION planning.bill_risks(p_tenant UUID)
RETURNS TABLE (bill_id UUID, bill_number TEXT, vendor_id UUID, vendor TEXT, vendor_ref TEXT, bill_date DATE, due_date DATE,
  status TEXT, amount NUMERIC, balance NUMERIC, currency TEXT, flags TEXT[], reasons TEXT[], severity TEXT, match_bill TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH b AS (
    SELECT b.*, nullif(regexp_replace(coalesce(b.vendor_ref, ''), '\D', '', 'g'), '') AS refnum
    FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.status <> 'void'
  ), med AS (
    SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY b.amount) AS m FROM b WHERE b.bill_date >= current_date - 365
  ), u AS (
    SELECT b.*, v.name AS vname, v.created_at AS vcreated, t.updated_at AS bank_at,
      (SELECT o.bill_number FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id AND length(o.refnum) >= 3 AND o.refnum = b.refnum
         ORDER BY o.bill_date LIMIT 1) AS ref_dup,
      (SELECT o.bill_number FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id AND abs(o.amount - b.amount) <= b.amount * 0.005
         AND abs(o.bill_date - b.bill_date) <= 30 ORDER BY abs(o.bill_date - b.bill_date) LIMIT 1) AS amt_dup,
      (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY o.amount) FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id
         HAVING count(*) >= 3) AS vmed,
      (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY o.due_date - o.bill_date) FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id
         AND o.due_date IS NOT NULL HAVING count(*) >= 2) AS vterms,
      EXISTS (SELECT 1 FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id AND o.amount_paid > 0) AS paid_before,
      EXISTS (SELECT 1 FROM b o WHERE o.vendor_id = b.vendor_id AND o.id <> b.id AND o.bill_date < b.bill_date) AS has_earlier
    FROM b
    JOIN accounting.vendors v ON v.id = b.vendor_id
    LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id AND t.tenant_id = p_tenant
    WHERE b.status IN ('draft', 'open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0
      -- Not one this agent already held
      AND NOT EXISTS (SELECT 1 FROM accounting.ap_approval_log g WHERE g.bill_id = b.id AND g.comment LIKE 'Bill check:%')
  ), f AS (
    SELECT u.*,
      array_remove(ARRAY[
        CASE WHEN u.ref_dup IS NOT NULL THEN 'same_ref' END,
        CASE WHEN u.amt_dup IS NOT NULL AND u.amt_dup IS DISTINCT FROM u.ref_dup THEN 'same_amount' END,
        CASE WHEN u.bank_at >= now() - interval '30 days' AND u.paid_before THEN 'bank_changed' END,
        CASE WHEN u.vmed > 0 AND u.amount > u.vmed * 3 THEN 'spike' END,
        CASE WHEN u.vcreated >= now() - interval '30 days' AND u.po_id IS NULL AND u.amount > (SELECT m FROM med) AND NOT u.has_earlier THEN 'new_supplier' END,
        CASE WHEN u.vterms >= 10 AND u.due_date IS NOT NULL AND u.due_date - u.bill_date < u.vterms / 2 THEN 'short_terms' END
      ], NULL) AS fl
    FROM u
  )
  SELECT f.id, f.bill_number, f.vendor_id, f.vname, f.vendor_ref, f.bill_date, f.due_date, f.status, f.amount,
    f.amount - coalesce(f.amount_paid, 0), f.currency, f.fl,
    array_remove(ARRAY[
      CASE WHEN 'same_ref' = ANY(f.fl) THEN 'Same reference number as ' || f.ref_dup || coalesce(' (' || (SELECT o.vendor_ref || ', ' || o.amount || ', ' || o.status FROM b o WHERE o.bill_number = f.ref_dup AND o.vendor_id = f.vendor_id LIMIT 1) || ')', '') END,
      CASE WHEN 'same_amount' = ANY(f.fl) THEN 'Same amount as ' || f.amt_dup || coalesce(' (' || (SELECT o.bill_date || ', ' || o.status FROM b o WHERE o.bill_number = f.amt_dup AND o.vendor_id = f.vendor_id LIMIT 1) || ')', '') || ', billed within 30 days' END,
      CASE WHEN 'bank_changed' = ANY(f.fl) THEN 'Bank details changed ' || (current_date - f.bank_at::date) || ' days ago: confirm by phone before paying' END,
      CASE WHEN 'spike' = ANY(f.fl) THEN round(f.amount / f.vmed::numeric, 1) || 'x what ' || f.vname || ' usually bills (' || round(f.vmed::numeric) || ')' END,
      CASE WHEN 'new_supplier' = ANY(f.fl) THEN 'New supplier added ' || (current_date - f.vcreated::date) || ' days ago, no purchase order' END,
      CASE WHEN 'short_terms' = ANY(f.fl) THEN 'Due in ' || (f.due_date - f.bill_date) || ' days; they usually give ' || round(f.vterms::numeric) END
    ], NULL),
    CASE WHEN f.fl && ARRAY['same_ref', 'same_amount', 'bank_changed'] THEN 'high' ELSE 'medium' END,
    coalesce(f.ref_dup, f.amt_dup)
  FROM f WHERE cardinality(f.fl) > 0
  ORDER BY (f.fl && ARRAY['same_ref', 'same_amount', 'bank_changed']) DESC, f.amount DESC
$$;
REVOKE EXECUTE ON FUNCTION planning.bill_risks(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''margin''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''billcheck'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''margin''::text, ''close''::text', '''margin''::text, ''billcheck''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''winback'', ''margin''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''billcheck'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''winback'', ''margin'')', '''winback'', ''margin'', ''billcheck'')');
    src := replace(src, '''winback'', ''margin'']', '''winback'', ''margin'', ''billcheck'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'billcheck' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'balance')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'billcheck:' || d.bill_id, 'bill_id', d.bill_id, 'bill_number', d.bill_number, 'vendor_id', d.vendor_id, 'vendor', d.vendor,
          'vendor_ref', d.vendor_ref, 'bill_date', d.bill_date, 'due_date', d.due_date, 'status', d.status, 'amount', d.amount,
          'balance', d.balance, 'currency', d.currency, 'flags', to_jsonb(d.flags), 'reasons', to_jsonb(d.reasons),
          'severity', d.severity, 'match_bill', d.match_bill,
          'link', '/saas/accounting/bills') AS x
      FROM planning.bill_risks(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 bill to check before paying' ELSE jsonb_array_length(items) || ' bills to check before paying' END;
    summary := 'Unpaid supplier bills that look like duplicates, follow a change of bank details, are far above what the supplier usually bills, come from a brand-new supplier with no order, or ask for much faster payment than usual. Approving puts them on hold so no payment run pays them until someone releases them in Bill approvals.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'billcheck' THEN
      DECLARE why TEXT;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF NOT EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = (it->>'bill_id')::uuid AND b.tenant_id = p_tenant
                AND b.status IN ('draft', 'open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0) THEN
            queued := queued + 1;   -- Paid or voided since
            CONTINUE;
          END IF;
          why := left('Bill check: ' || coalesce((SELECT string_agg(r, '; ') FROM jsonb_array_elements_text(it->'reasons') r), 'flagged'), 500);
          INSERT INTO accounting.ap_bill_approvals (bill_id, tenant_id, amount, created_by, status, comment)
          VALUES ((it->>'bill_id')::uuid, p_tenant, (SELECT coalesce(b.base_amount, b.amount) FROM accounting.bills b WHERE b.id = (it->>'bill_id')::uuid),
            auth.uid(), 'pending', why)
          ON CONFLICT (bill_id) DO UPDATE SET status = 'pending', decided_by = NULL, decided_at = NULL, comment = EXCLUDED.comment;
          INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
          VALUES (p_tenant, (it->>'bill_id')::uuid, 'requested', auth.uid(), why);
          logged := logged + 1;
        END LOOP;
        res := jsonb_build_object('held', logged, 'changed', queued,
          'message', logged || CASE WHEN logged = 1 THEN ' bill' ELSE ' bills' END || ' put on hold until released in Bill approvals'
            || CASE WHEN queued > 0 THEN '; ' || queued || ' had already been paid or voided' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'billcheck' THEN
      -- Judge after 14 days: worked if the hold caught something (bill rejected or voided). Released and paid means a false alarm.
      CONTINUE WHEN r.executed_at > now() - interval '14 days';
      ok := EXISTS (SELECT 1 FROM accounting.bills b LEFT JOIN accounting.ap_bill_approvals a ON a.bill_id = b.id
               WHERE b.id = (r.it->>'bill_id')::uuid AND (b.status = 'void' OR a.status = 'rejected'));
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
    -- Learn per supplier and kind of flag, so a supplier who always bills big stops tripping 'spike'
    WHEN 'billcheck' THEN 'vendor:' || (it->>'vendor_id') || ':' || coalesce(it->'flags'->>0, '')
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
    ELSE NULL END
$$;
