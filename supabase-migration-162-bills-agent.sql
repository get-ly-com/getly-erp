-- 162: Supplier bill agent.
-- Turns documents the bill inbox has already read (status 'extracted') into DRAFT bills, but only
-- when it is safe to do without a person:
--   supplier matched with a score of 0.9 or more, no duplicate bill or document, a total above zero,
--   no tax on the document (choosing a tax rate is left to a person), and an expense account:
--   the one chosen on the document, or the account last used for this supplier (learned).
-- Approving inserts a draft bill (the bill triggers number it, total it and run approvals) and
-- links the document with accounting.bill_capture_link_bill, which also attaches the PO for the
-- 3-way match. Bills stay drafts: paying still needs the normal bill approval.

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''triage'''
      AND pg_get_constraintdef(con.oid) !~ '''bills'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''triage''::text', '''triage''::text, ''bills''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''triage''[)\]]' OR p.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure)
      AND pg_get_functiondef(p.oid) !~ '''bills'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''triage'')', '''triage'', ''bills'')');
    src := replace(src, '''triage'']', '''triage'', ''bills'']');
    src := replace(src, 'Only the collections, purchasing, bank matching and ticket triage agents', 'Only the collections, purchasing, bank matching, ticket triage and supplier bill agents');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'bills' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'date'), '[]'::jsonb), coalesce(sum((x->>'base_amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'capture:' || c.id, 'capture_id', c.id, 'file', c.file_name, 'vendor_id', c.vendor_id, 'vendor', v.name,
          'bill_number', nullif(c.fields->>'bill_number', ''), 'date', accounting.bill_capture_date(c.fields->>'bill_date'),
          'due_date', accounting.bill_capture_date(c.fields->>'due_date'),
          'currency', coalesce(nullif(c.fields->>'currency', ''), base), 'amount', accounting.bill_capture_num(c.fields->'total'),
          'base_amount', CASE WHEN coalesce(nullif(c.fields->>'currency', ''), base) = base THEN accounting.bill_capture_num(c.fields->'total') ELSE 0 END,
          'account_id', q.acc, 'account', a.code || ' ' || a.name, 'account_source', q.src, 'po_id', c.po_id,
          'description', coalesce(nullif(c.fields->'lines'->0->>'description', ''), v.name),
          'confidence', round(100 * least(c.vendor_score, 1)),
          'link', '/saas/accounting/bill-inbox') AS x
      FROM accounting.bill_captures c
      JOIN accounting.vendors v ON v.id = c.vendor_id AND v.tenant_id = p_tenant
      CROSS JOIN LATERAL (
        SELECT coalesce(c.account_id, (
            SELECT (l->>'account_id')::uuid FROM accounting.bills b CROSS JOIN LATERAL jsonb_array_elements(b.line_items) l
            WHERE b.tenant_id = p_tenant AND b.vendor_id = c.vendor_id AND coalesce(l->>'account_id', '') <> ''
            ORDER BY b.created_at DESC LIMIT 1)) AS acc,
          CASE WHEN c.account_id IS NOT NULL THEN 'Chosen on the document' ELSE 'The account you used last time for this supplier' END AS src
      ) q
      JOIN accounting.accounts a ON a.id = q.acc AND a.tenant_id = p_tenant
      WHERE c.tenant_id = p_tenant AND c.status = 'extracted' AND c.bill_id IS NULL
        AND coalesce(c.vendor_score, 0) >= 0.9
        AND c.duplicate_bill_id IS NULL AND c.duplicate_capture_id IS NULL
        AND coalesce(accounting.bill_capture_num(c.fields->'total'), 0) > 0
        AND coalesce(accounting.bill_capture_num(c.fields->'tax_total'), 0) = 0
      ORDER BY c.created_at LIMIT 100
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 supplier bill to create' ELSE jsonb_array_length(items) || ' supplier bills to create' END;
    summary := 'Documents the bill inbox has read, with a matched supplier, no duplicate and no tax to choose. Approving creates draft bills and links each document; paying still needs the normal bill approval. Anything else stays in the bill inbox for you.';

  ELSIF p_agent = 'purchasing' THEN$b$);
      src := replace(src, 'OR (p_agent IN (''collections'', ''banking'', ''triage'', ''bills'') AND jsonb_array_length(items) <= coalesce(st.spend_limit, 0)))',
        'OR (p_agent IN (''collections'', ''banking'', ''triage'') AND jsonb_array_length(items) <= coalesce(st.spend_limit, 0))
       OR (p_agent = ''bills'' AND st.spend_limit IS NOT NULL AND total <= st.spend_limit))');
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'bills' THEN
      FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
        DECLARE nb UUID;
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM accounting.bill_captures c WHERE c.id = (it->>'capture_id')::uuid AND c.tenant_id = p_tenant
              AND c.status = 'extracted' AND c.bill_id IS NULL AND c.vendor_id = (it->>'vendor_id')::uuid
              AND c.duplicate_bill_id IS NULL AND c.duplicate_capture_id IS NULL) THEN
            queued := queued + 1; CONTINUE;
          END IF;
          INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, currency, line_items, amount, notes)
            VALUES (p_tenant, (it->>'vendor_id')::uuid, it->>'bill_number', coalesce((it->>'date')::date, current_date),
              (it->>'due_date')::date, it->>'currency',
              jsonb_build_array(jsonb_build_object('description', it->>'description', 'account_id', it->>'account_id',
                'amount', (it->>'amount')::numeric, 'tax_rate_id', NULL)),
              (it->>'amount')::numeric, 'From the bill inbox (bill agent): ' || coalesce(it->>'file', 'document'))
            RETURNING id INTO nb;
          PERFORM accounting.bill_capture_link_bill(p_tenant, (it->>'capture_id')::uuid, nb);
          logged := logged + 1;
        EXCEPTION WHEN OTHERS THEN queued := queued + 1;
        END;
      END LOOP;
      res := jsonb_build_object('bills', logged, 'changed', queued,
        'message', logged || ' draft bills created' || CASE WHEN queued > 0 THEN ', ' || queued || ' changed since or couldn''t be created and stay in the bill inbox' ELSE '' END || '. Approve them on the Bills page when they are ready to pay.');

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'bills' THEN
      -- Worked if the draft bill went on to be approved or posted, rather than deleted or changed in amount
      ok := EXISTS (SELECT 1 FROM accounting.bill_captures c JOIN accounting.bills b ON b.id = c.bill_id
               WHERE c.id = (r.it->>'capture_id')::uuid AND b.status <> 'draft' AND b.amount = (r.it->>'amount')::numeric);
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.apply_lessons()'::regprocedure THEN
      -- The generic replace above also widened this line to include bills; put it back
      src := replace(src, 'IF NEW.agent IN (''close'', ''triage'', ''bills'') THEN tot := jsonb_array_length(kept); END IF;',
        'IF NEW.agent IN (''close'', ''triage'') THEN tot := jsonb_array_length(kept); END IF;
  IF NEW.agent = ''bills'' THEN SELECT coalesce(sum((x->>''base_amount'')::numeric), 0) INTO tot FROM jsonb_array_elements(kept) x; END IF;');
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
    ELSE NULL END
$$;
