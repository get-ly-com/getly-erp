-- 164: Payroll check agent.
-- Before each pay run is approved, compares every draft run with the last approved or paid run:
--   anyone whose net pay moved more than 20%, anyone with nothing to pay, people paid for the first time,
--   people paid last time who are missing (and still employed), people who left before the period,
--   anyone in the run twice, anyone without a bank account (IBAN), and a run total more than 15% off the last.
-- Every draft run is shown with what it found. Approving approves only runs with nothing found, through
-- hr.approve_pay_run, so payroll permissions and the ledger posting stay as they are. Never auto-runs.

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''expenses''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''payroll'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''expenses''::text, ''close''::text', '''expenses''::text, ''payroll''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''close''[^\n]*''expenses''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''payroll'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := regexp_replace(src, '(''close''[^\n]*''expenses'')([)\]])', '\1, ''payroll''\2', 'g');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'payroll' THEN
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'pay_date'), '[]'::jsonb), coalesce(sum((x->>'base_amount')::numeric), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', 'run:' || r.id, 'run_id', r.id, 'number', r.run_number, 'period_start', r.period_start, 'period_end', r.period_end,
          'pay_date', r.pay_date, 'people', r.people, 'amount', r.net, 'prev_net', r.prev_net,
          'base_amount', CASE WHEN cardinality(r.flags) = 0 THEN r.net ELSE 0 END,
          'clean', cardinality(r.flags) = 0, 'flags', r.flags, 'checks', r.checks, 'link', '/saas/hr/payroll') AS x
      FROM planning.payroll_review(p_tenant) r
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 pay run checked' ELSE jsonb_array_length(items) || ' pay runs checked' END;
    summary := 'Each draft pay run compared with the last approved one. Approving approves only runs where nothing was found; runs with something to look at stay as drafts for you to fix or approve on the Payroll page.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'payroll' THEN
      DECLARE why TEXT;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          BEGIN
            IF NOT EXISTS (SELECT 1 FROM planning.payroll_review(p_tenant) r
                WHERE r.id = (it->>'run_id')::uuid AND cardinality(r.flags) = 0 AND r.net = (it->>'amount')::numeric) THEN
              queued := queued + 1; CONTINUE;
            END IF;
            PERFORM hr.approve_pay_run(p_tenant, (it->>'run_id')::uuid);
            logged := logged + 1;
          EXCEPTION WHEN OTHERS THEN queued := queued + 1; why := coalesce(why, SQLERRM);
          END;
        END LOOP;
        res := jsonb_build_object('approved', logged, 'held', queued,
          'message', logged || ' pay runs approved' || CASE WHEN queued > 0 THEN ', ' || queued || ' left as drafts because something needs a look or changed' || coalesce(' (' || why || ')', '') ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'payroll' THEN
      -- Worked if the run stayed approved or was paid, rather than voided
      ok := EXISTS (SELECT 1 FROM hr.pay_runs x WHERE x.id = (r.it->>'run_id')::uuid AND x.status IN ('approved', 'paid'));
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    EXECUTE src;
  END LOOP;
END $mig$;

-- Every draft pay run, with what was found against the last approved or paid run
CREATE OR REPLACE FUNCTION planning.payroll_review(p_tenant UUID)
RETURNS TABLE (id UUID, run_number INT, period_start DATE, period_end DATE, pay_date DATE, people INT, net NUMERIC,
  prev_net NUMERIC, flags TEXT[], checks TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH runs AS (
    SELECT r.*, (SELECT p.id FROM hr.pay_runs p WHERE p.tenant_id = p_tenant AND p.status IN ('approved', 'paid')
        AND p.period_start < r.period_start ORDER BY p.period_start DESC LIMIT 1) AS prev_id
    FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status = 'draft'
  ), found AS (
    SELECT r.id, x.msg FROM runs r CROSS JOIN LATERAL (
      -- Net pay moved a lot from last time
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': net pay ' || CASE WHEN l.net > o.net THEN 'up ' ELSE 'down ' END
          || round(abs(l.net - o.net) * 100 / o.net) || '% from last run (' || o.net || ' to ' || l.net || ')' AS msg
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
        JOIN LATERAL (SELECT sum(o.net) AS net FROM hr.pay_lines o WHERE o.run_id = r.prev_id AND o.employee_id = l.employee_id) o ON o.net > 0
        WHERE l.run_id = r.id AND abs(l.net - o.net) > 0.2 * o.net
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': nothing to pay (net ' || l.net || ')'
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id WHERE l.run_id = r.id AND l.net <= 0
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': first pay run, check the amount (' || l.net || ')'
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
        WHERE l.run_id = r.id AND r.prev_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.pay_lines o WHERE o.run_id = r.prev_id AND o.employee_id = l.employee_id)
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': paid last run but not in this one'
        FROM hr.employees e
        WHERE EXISTS (SELECT 1 FROM hr.pay_lines o WHERE o.run_id = r.prev_id AND o.employee_id = e.id)
          AND NOT EXISTS (SELECT 1 FROM hr.pay_lines l WHERE l.run_id = r.id AND l.employee_id = e.id)
          AND (e.end_date IS NULL OR e.end_date >= r.period_start)
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': left on ' || e.end_date || ', before this period'
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id WHERE l.run_id = r.id AND e.end_date < r.period_start
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': in this run ' || count(*) || ' times'
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id WHERE l.run_id = r.id
        GROUP BY e.id, e.first_name, e.last_name HAVING count(*) > 1
      UNION ALL
      SELECT btrim(e.first_name || ' ' || e.last_name) || ': no bank account (IBAN) to pay into'
        FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
        LEFT JOIN hr.payroll_profiles pp ON pp.employee_id = l.employee_id
        WHERE l.run_id = r.id AND l.net > 0 AND coalesce(btrim(pp.iban), '') = ''
      UNION ALL
      SELECT 'Run total ' || CASE WHEN r.net > p.net THEN 'up ' ELSE 'down ' END || round(abs(r.net - p.net) * 100 / p.net)
          || '% from the last run (' || p.net || ' to ' || r.net || ')'
        FROM hr.pay_runs p WHERE p.id = r.prev_id AND p.net > 0 AND abs(r.net - p.net) > 0.15 * p.net
    ) x
  )
  SELECT r.id, r.run_number, r.period_start, r.period_end, r.pay_date,
    (SELECT count(DISTINCT l.employee_id)::int FROM hr.pay_lines l WHERE l.run_id = r.id), r.net,
    (SELECT p.net FROM hr.pay_runs p WHERE p.id = r.prev_id),
    coalesce((SELECT array_agg(f.msg ORDER BY f.msg) FROM found f WHERE f.id = r.id), '{}'),
    array_remove(ARRAY[
      CASE WHEN r.prev_id IS NOT NULL THEN 'Compared with the last approved run' ELSE 'No earlier run to compare with' END,
      'Everyone has a bank account', 'Nobody twice', 'Nobody who has left'
    ], NULL)
  FROM runs r
$$;
REVOKE EXECUTE ON FUNCTION planning.payroll_review(UUID) FROM PUBLIC, anon, authenticated;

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
    ELSE NULL END
$$;
