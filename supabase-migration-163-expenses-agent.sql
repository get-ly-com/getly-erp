-- 163: Expense claim agent.
-- Checks every submitted expense claim and proposes approving only the ones that pass all checks:
--   within every spend policy limit that applies (per item, per day, per trip), a receipt (unless a
--   policy says it isn't needed at that amount), not on a weekend when a policy forbids it (unless a
--   reason was given), no duplicate (same person, amount and day), not unusually large for its
--   category (over 3x the usual amount, learned from past approved claims), and spent in the last 90 days.
-- Anything that fails stays with the manager, with the reasons shown. Approving goes through
-- hr.decide_expense, so the normal rules still apply: only the person's manager, an owner or an admin
-- can approve, nobody approves their own claim, and the expense is booked as usual.
-- Never auto-runs: approving a claim needs a person who is allowed to decide for that employee.

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  -- Agent name lists (not the auto-run lists, which don't contain 'close')
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''bills''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''expenses'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''bills''::text, ''close''::text', '''bills''::text, ''expenses''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''close''[^\n]*''bills''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''expenses'''
  LOOP
    src := pg_get_functiondef(f.oid);
    -- Only lines that list 'close' are agent-name lists; auto-run lists stay as they are
    src := regexp_replace(src, '(''close''[^\n]*''bills'')([)\]])', '\1, ''expenses''\2', 'g');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'expenses' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'date'), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'claim:' || r.id, 'claim_id', r.id, 'number', r.claim_number, 'employee_id', r.employee_id,
          'employee', r.person, 'category', r.cat, 'description', r.description, 'date', r.expense_date,
          'amount', r.amount, 'receipt', r.receipt_path IS NOT NULL, 'checks', r.checks,
          'link', '/saas/hr/expenses') AS x
      FROM planning.expense_review(p_tenant) r
      WHERE cardinality(r.flags) = 0
      ORDER BY r.created_at LIMIT 100
    ) s;
    SELECT count(*) INTO held FROM planning.expense_review(p_tenant) r WHERE cardinality(r.flags) > 0;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 expense claim passed every check' ELSE jsonb_array_length(items) || ' expense claims passed every check' END;
    summary := 'Within policy limits, with a receipt, no duplicate, a normal amount for the category and spent in the last 90 days. Approving approves them as you, through the normal claim approval.'
      || CASE WHEN held > 0 THEN ' ' || held || ' other claim' || CASE WHEN held = 1 THEN ' needs' ELSE 's need' END || ' a closer look and stay on the Expenses page.' ELSE '' END;

  ELSIF p_agent = 'purchasing' THEN$b$);
      src := replace(src, E'DECLARE\n', E'DECLARE\n  held INT := 0;\n');
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'expenses' THEN
      DECLARE why TEXT;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          BEGIN
            IF NOT EXISTS (SELECT 1 FROM planning.expense_review(p_tenant) r
                WHERE r.id = (it->>'claim_id')::uuid AND cardinality(r.flags) = 0 AND r.amount = (it->>'amount')::numeric) THEN
              queued := queued + 1; CONTINUE;
            END IF;
            PERFORM hr.decide_expense(p_tenant, (it->>'claim_id')::uuid, 'approved', 'Approved with the expense agent: passed every policy check');
            logged := logged + 1;
          EXCEPTION WHEN OTHERS THEN queued := queued + 1; why := coalesce(why, SQLERRM);
          END;
        END LOOP;
        res := jsonb_build_object('approved', logged, 'changed', queued,
          'message', logged || ' expense claims approved' || CASE WHEN queued > 0 THEN ', ' || queued || ' changed since or couldn''t be approved' || coalesce(' (' || why || ')', '') ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'expenses' THEN
      -- Worked if the claim stayed approved or was paid, rather than voided
      ok := EXISTS (SELECT 1 FROM hr.expense_claims c WHERE c.id = (r.it->>'claim_id')::uuid AND c.status IN ('approved', 'paid'));
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    EXECUTE src;
  END LOOP;
END $mig$;

-- Every submitted claim with the checks it passed and the reasons it was held back
CREATE OR REPLACE FUNCTION planning.expense_review(p_tenant UUID)
RETURNS TABLE (id UUID, claim_number INT, employee_id UUID, person TEXT, cat TEXT, description TEXT, expense_date DATE,
  amount NUMERIC, receipt_path TEXT, created_at TIMESTAMP, flags TEXT[], checks TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH claims AS (
    SELECT c.*, btrim(e.first_name || ' ' || e.last_name) AS person, e.department_id, ec.name AS cat,
      (SELECT tm.role FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = e.user_id LIMIT 1) AS role,
      ci.trip_id, ci.weekend_reason
    FROM hr.expense_claims c
    JOIN hr.employees e ON e.id = c.employee_id
    LEFT JOIN hr.expense_categories ec ON ec.id = c.category_id
    LEFT JOIN spend.claim_info ci ON ci.claim_id = c.id
    WHERE c.tenant_id = p_tenant AND c.status = 'submitted'
  ), usual AS (
    SELECT category_id, percentile_cont(0.5) WITHIN GROUP (ORDER BY amount) AS med, count(*) AS n
    FROM hr.expense_claims WHERE tenant_id = p_tenant AND status IN ('approved', 'paid') GROUP BY category_id
  )
  SELECT c.id, c.claim_number, c.employee_id, c.person, c.cat, c.description, c.expense_date, c.amount, c.receipt_path, c.created_at,
    array_remove(ARRAY[
      (SELECT 'Over the ' || p.name || ' limit of ' || p.limit_amount || CASE p.period WHEN 'day' THEN ' a day' WHEN 'trip' THEN ' a trip' ELSE '' END
         FROM spend.policies p
         WHERE p.tenant_id = p_tenant AND p.is_active AND p.limit_amount IS NOT NULL
           AND (p.category_id IS NULL OR p.category_id = c.category_id) AND (p.department_id IS NULL OR p.department_id = c.department_id)
           AND (p.role IS NULL OR p.role = c.role)
           AND CASE
             WHEN p.period = 'day' THEN (SELECT sum(o.amount) FROM hr.expense_claims o WHERE o.tenant_id = p_tenant AND o.employee_id = c.employee_id
                 AND o.expense_date = c.expense_date AND o.status IN ('submitted', 'approved', 'paid')
                 AND (p.category_id IS NULL OR o.category_id = p.category_id)) > p.limit_amount
             WHEN p.period = 'trip' AND c.trip_id IS NOT NULL THEN (SELECT sum(o.amount) FROM hr.expense_claims o JOIN spend.claim_info oi ON oi.claim_id = o.id
                 WHERE oi.trip_id = c.trip_id AND o.status IN ('submitted', 'approved', 'paid')
                 AND (p.category_id IS NULL OR o.category_id = p.category_id)) > p.limit_amount
             ELSE c.amount > p.limit_amount END
         ORDER BY p.limit_amount LIMIT 1),
      CASE WHEN c.receipt_path IS NULL AND NOT EXISTS (SELECT 1 FROM spend.policies p
          WHERE p.tenant_id = p_tenant AND p.is_active AND p.receipt_over IS NOT NULL AND c.amount <= p.receipt_over
            AND (p.category_id IS NULL OR p.category_id = c.category_id) AND (p.department_id IS NULL OR p.department_id = c.department_id))
        THEN 'No receipt' END,
      CASE WHEN extract(isodow FROM c.expense_date) IN (6, 7) AND coalesce(btrim(c.weekend_reason), '') = '' AND EXISTS (SELECT 1 FROM spend.policies p
          WHERE p.tenant_id = p_tenant AND p.is_active AND NOT p.allow_weekend
            AND (p.category_id IS NULL OR p.category_id = c.category_id) AND (p.department_id IS NULL OR p.department_id = c.department_id))
        THEN 'Spent on a weekend with no reason given' END,
      CASE WHEN EXISTS (SELECT 1 FROM hr.expense_claims o WHERE o.tenant_id = p_tenant AND o.employee_id = c.employee_id AND o.id <> c.id
          AND o.amount = c.amount AND o.expense_date = c.expense_date AND o.status NOT IN ('rejected', 'cancelled', 'void'))
        THEN 'Looks like a duplicate of another claim' END,
      (SELECT 'About ' || round((c.amount / u.med)::numeric, 1) || 'x the usual ' || coalesce(c.cat, 'claim') || ' amount'
         FROM usual u WHERE u.category_id = c.category_id AND u.n >= 5 AND u.med > 0 AND c.amount > 3 * u.med),
      CASE WHEN c.expense_date < current_date - 90 THEN 'Spent more than 90 days ago' END
    ], NULL) AS flags,
    array_remove(ARRAY[
      CASE WHEN EXISTS (SELECT 1 FROM spend.policies p WHERE p.tenant_id = p_tenant AND p.is_active) THEN 'Within policy' END,
      CASE WHEN c.receipt_path IS NOT NULL THEN 'Receipt attached' END,
      'No duplicate',
      CASE WHEN EXISTS (SELECT 1 FROM usual u WHERE u.category_id = c.category_id AND u.n >= 5) THEN 'Normal amount for ' || coalesce(c.cat, 'the category') END
    ], NULL) AS checks
  FROM claims c
$$;
REVOKE EXECUTE ON FUNCTION planning.expense_review(UUID) FROM PUBLIC, anon, authenticated;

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
    ELSE NULL END
$$;
