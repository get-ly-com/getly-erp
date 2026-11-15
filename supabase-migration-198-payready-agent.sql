-- 198: Payroll readiness agent.
-- Works out the next pay period from your last pay run (same length, starting the day after it ended;
-- the current month if there has never been one) and checks, before you run it:
--   no_profile       an active employee with no payroll profile, so they won't be paid
--   no_salary        a profile with no basic salary
--   no_bank          a profile with no IBAN, so the bank file can't pay them
--   leave_clash      hours clocked on a day of approved leave (paid twice)
--   missing_checkout a check-in with no check-out on a past day
--   long_day         over 12 hours in a day
--   overtime         over 48 hours in a week, with what it costs at 1.5x their hourly rate
--   pending_leave    leave in the period still waiting for a decision
--   coverage         a day in the next 14 where at least 2 people and a third of the team are off
--   hours            attendance in the period not yet approved
-- Approving approves the clean attendance (complete, under 12 hours, not on a leave day). The other items
-- are listed to fix; approving marks them seen for 3 days. Worked if the issue is gone a week later.

CREATE OR REPLACE FUNCTION planning.payroll_issues(p_tenant UUID)
RETURNS TABLE (key TEXT, kind TEXT, employee_id UUID, employee TEXT, detail TEXT, work_date DATE, amount NUMERIC,
  severity TEXT, period_start DATE, period_end DATE, pay_date DATE, rows INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH last AS (
    SELECT r.period_start, r.period_end, r.pay_date FROM hr.pay_runs r
    WHERE r.tenant_id = p_tenant AND r.status <> 'cancelled' ORDER BY r.period_end DESC LIMIT 1
  ), per AS (
    SELECT coalesce((SELECT period_end + 1 FROM last), date_trunc('month', current_date)::date) AS ps,
      coalesce((SELECT period_end + (period_end - period_start) + 1 FROM last), (date_trunc('month', current_date) + interval '1 month - 1 day')::date) AS pe,
      coalesce((SELECT pay_date + (period_end - period_start) + 1 FROM last), (date_trunc('month', current_date) + interval '1 month - 1 day')::date) AS pd
  ), emp AS (
    SELECT e.*, trim(e.first_name || ' ' || coalesce(e.last_name, '')) AS nm, p.employee_id AS has_prof, p.basic_monthly, p.iban
    FROM hr.employees e LEFT JOIN hr.payroll_profiles p ON p.employee_id = e.id
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= (SELECT ps FROM per))
  ), att AS (
    SELECT a.*, emp.nm, emp.basic_monthly,
      EXISTS (SELECT 1 FROM hr.leave_requests l WHERE l.employee_id = a.employee_id AND l.status = 'approved'
        AND a.work_date BETWEEN l.start_date AND l.end_date AND NOT coalesce(l.half_day, false)) AS on_leave
    FROM hr.attendance a JOIN emp ON emp.id = a.employee_id
    WHERE a.tenant_id = p_tenant AND a.work_date BETWEEN (SELECT ps FROM per) AND (SELECT pe FROM per)
  ), issues AS (
    SELECT 'profile:' || e.id, 'no_profile', e.id, e.nm, 'No payroll profile, so ' || e.first_name || ' won''t be in the pay run', NULL::date, NULL::numeric, 'high', 0
    FROM emp e WHERE e.has_prof IS NULL
    UNION ALL
    SELECT 'salary:' || e.id, 'no_salary', e.id, e.nm, 'Payroll profile has no basic salary', NULL, NULL, 'high', 0
    FROM emp e WHERE e.has_prof IS NOT NULL AND coalesce(e.basic_monthly, 0) = 0
    UNION ALL
    SELECT 'bank:' || e.id, 'no_bank', e.id, e.nm, 'No IBAN on the payroll profile, so the bank file can''t pay them', NULL, NULL, 'high', 0
    FROM emp e WHERE e.has_prof IS NOT NULL AND nullif(btrim(coalesce(e.iban, '')), '') IS NULL
    UNION ALL
    SELECT 'clash:' || a.id, 'leave_clash', a.employee_id, a.nm, a.hours || ' hours clocked on a day of approved leave: one of them is wrong', a.work_date, a.hours, 'high', 1
    FROM att a WHERE a.on_leave AND coalesce(a.hours, 0) > 0
    UNION ALL
    SELECT 'open:' || a.id, 'missing_checkout', a.employee_id, a.nm, 'Checked in at ' || to_char(a.check_in, 'HH24:MI') || ' and never checked out', a.work_date, NULL, 'medium', 1
    FROM att a WHERE a.check_out IS NULL AND a.work_date < current_date
    UNION ALL
    SELECT 'long:' || a.id, 'long_day', a.employee_id, a.nm, a.hours || ' hours in one day', a.work_date, a.hours, 'medium', 1
    FROM att a WHERE a.hours > 12
    UNION ALL
    SELECT 'ot:' || w.employee_id || ':' || w.wk, 'overtime', w.employee_id, w.nm,
      round(w.h, 1) || ' hours in the week of ' || to_char(w.wk, 'FMDD Mon') || ', ' || round(w.h - 48, 1) || ' over 48'
        || CASE WHEN w.basic > 0 THEN ' (about ' || round((w.h - 48) * w.basic * 12 / 52 / 40 * 1.5, 2) || ' at 1.5x)' ELSE '' END,
      w.wk, CASE WHEN w.basic > 0 THEN round((w.h - 48) * w.basic * 12 / 52 / 40 * 1.5, 2) END, 'medium', w.n
    FROM (SELECT a.employee_id, max(a.nm) AS nm, date_trunc('week', a.work_date)::date AS wk, sum(a.hours) AS h, max(a.basic_monthly) AS basic, count(*)::int AS n
          FROM att a GROUP BY 1, 3) w WHERE w.h > 48
    UNION ALL
    SELECT 'leave:' || l.id, 'pending_leave', l.employee_id, e.nm,
      'Leave ' || to_char(l.start_date, 'FMDD Mon') || CASE WHEN l.end_date > l.start_date THEN ' to ' || to_char(l.end_date, 'FMDD Mon') ELSE '' END
        || ' (' || l.days || ' days) is still waiting for a decision', l.start_date, l.days, 'medium', 0
    FROM hr.leave_requests l JOIN emp e ON e.id = l.employee_id
    WHERE l.tenant_id = p_tenant AND l.status = 'pending' AND l.start_date <= (SELECT pe FROM per) AND l.end_date >= (SELECT ps FROM per)
    UNION ALL
    SELECT 'cover:' || d.day, 'coverage', NULL, NULL,
      d.n || ' of ' || (SELECT count(*) FROM emp) || ' people off: ' || d.who, d.day, d.n, 'medium', 0
    FROM (SELECT g.day::date AS day, count(DISTINCT l.employee_id) AS n, string_agg(DISTINCT e.first_name || CASE WHEN l.status = 'pending' THEN ' (not yet approved)' ELSE '' END, ', ') AS who
          FROM generate_series(current_date, current_date + 14, interval '1 day') g(day)
          JOIN hr.leave_requests l ON l.tenant_id = p_tenant AND l.status IN ('approved', 'pending') AND g.day::date BETWEEN l.start_date AND l.end_date
          JOIN emp e ON e.id = l.employee_id
          WHERE extract(isodow FROM g.day) < 6
          GROUP BY 1) d
    WHERE d.n >= 2 AND d.n * 3 >= (SELECT count(*) FROM emp)
    UNION ALL
    SELECT 'hours:' || (SELECT ps FROM per), 'hours', NULL, NULL,
      count(*) || ' attendance days for ' || count(DISTINCT a.employee_id) || ' people not approved yet (' || round(sum(a.hours), 1) || ' hours)',
      NULL, round(sum(a.hours), 1), 'low', count(*)::int
    FROM att a WHERE a.approved_at IS NULL AND a.check_out IS NOT NULL AND NOT a.on_leave AND coalesce(a.hours, 0) <= 12
    HAVING count(*) > 0
  )
  SELECT i.key, i.kind, i.employee_id, i.employee, i.detail, i.work_date, i.amount, i.severity,
    (SELECT ps FROM per), (SELECT pe FROM per), (SELECT pd FROM per), i.rows
  FROM issues i(key, kind, employee_id, employee, detail, work_date, amount, severity, rows)
  WHERE NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
          WHERE ap.tenant_id = p_tenant AND ap.agent = 'payready' AND ap.status = 'done' AND ap.executed_at >= now() - interval '3 days'
            AND x->>'key' = i.key AND x->>'kind' <> 'hours' AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ORDER BY CASE i.severity WHEN 'high' THEN 0 WHEN 'medium' THEN 1 ELSE 2 END, i.work_date NULLS LAST, i.employee
$$;
REVOKE EXECUTE ON FUNCTION planning.payroll_issues(UUID) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''markdown''::text, ''close'''
      AND pg_get_constraintdef(con.oid) !~ '''payready'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''markdown''::text, ''close''::text', '''markdown''::text, ''payready''::text, ''close''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f'
      AND (pg_get_functiondef(p.oid) ~ '''prepay'', ''markdown''[)\]]'
           OR p.oid IN ('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure, 'planning.run_agent(uuid,text)'::regprocedure))
      AND pg_get_functiondef(p.oid) !~ '''payready'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''prepay'', ''markdown'')', '''prepay'', ''markdown'', ''payready'')');
    src := replace(src, '''prepay'', ''markdown'']', '''prepay'', ''markdown'', ''payready'']');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'payready' THEN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'kind' = 'overtime'), 0) INTO items, total
    FROM (
      SELECT jsonb_build_object(
          'key', d.key, 'kind', d.kind, 'employee_id', d.employee_id, 'employee', d.employee, 'detail', d.detail,
          'work_date', d.work_date, 'amount', d.amount, 'severity', d.severity, 'rows', d.rows,
          'period_start', d.period_start, 'period_end', d.period_end, 'pay_date', d.pay_date,
          'link', CASE WHEN d.kind IN ('no_profile', 'no_salary', 'no_bank') THEN '/saas/hr/payroll'
                       WHEN d.kind IN ('pending_leave', 'coverage') THEN '/saas/hr/leave'
                       ELSE '/saas/hr/attendance' END) AS x
      FROM planning.payroll_issues(p_tenant) d LIMIT 200
    ) s;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 thing to fix before payroll' ELSE jsonb_array_length(items) || ' things to fix before payroll' END;
    summary := 'Checked against the next pay period: people who won''t be paid or can''t be paid, hours clocked on leave days, missing check-outs, long days, overtime over 48 hours a week, leave still waiting for a decision, days when too many people are off, and hours not yet approved. The total is the estimated overtime cost. Approving approves the clean hours.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'payready' THEN
      DECLARE seen INT := 0; n INT;
      BEGIN
        FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
          IF it->>'kind' = 'hours' THEN
            -- Approve complete attendance in the period: under 12 hours and not on a day of approved leave
            UPDATE hr.attendance a SET approved_by = auth.uid(), approved_at = now(), updated_at = now()
            WHERE a.tenant_id = p_tenant AND a.approved_at IS NULL AND a.check_out IS NOT NULL AND coalesce(a.hours, 0) <= 12
              AND a.work_date BETWEEN (it->>'period_start')::date AND (it->>'period_end')::date
              AND NOT EXISTS (SELECT 1 FROM hr.leave_requests l WHERE l.employee_id = a.employee_id AND l.status = 'approved'
                    AND a.work_date BETWEEN l.start_date AND l.end_date AND NOT coalesce(l.half_day, false));
            GET DIAGNOSTICS n = ROW_COUNT;
            logged := logged + n;
          ELSE
            seen := seen + 1;
          END IF;
        END LOOP;
        res := jsonb_build_object('approved_days', logged, 'noted', seen,
          'message', logged || CASE WHEN logged = 1 THEN ' attendance day' ELSE ' attendance days' END || ' approved'
            || CASE WHEN seen > 0 THEN '; ' || seen || CASE WHEN seen = 1 THEN ' issue' ELSE ' issues' END || ' to fix before the pay run' ELSE '' END || '.');
      END;

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'payready' THEN
      -- Judge a week later: worked if the issue is gone
      CONTINUE WHEN r.executed_at > now() - interval '7 days';
      ok := r.it->>'kind' = 'hours' OR NOT EXISTS (SELECT 1 FROM planning.payroll_issues(r.tenant_id) q WHERE q.key = r.it->>'key');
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
    WHEN 'markdown' THEN 'item:' || (it->>'item_id')
    -- Learn per person and kind, e.g. someone whose long days are expected
    WHEN 'payready' THEN coalesce('emp:' || nullif(it->>'employee_id', '') || ':', '') || (it->>'kind')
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
    WHEN 'markdown' THEN coalesce(it->>'name', it->>'sku', 'Item')
    WHEN 'payready' THEN coalesce(it->>'employee' || ': ', '') || replace(coalesce(it->>'kind', 'issue'), '_', ' ')
    ELSE NULL END
$$;
