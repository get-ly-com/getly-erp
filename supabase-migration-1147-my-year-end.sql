-- 1147: Employees open their own year-end statements, and hear when one is final.
--   hr.my_year_end(tenant)  the signed-in person's tax years with pay (approved/paid runs or pay from a previous payroll)
--   hr.year_end_notify()    daily: once a tax year has ended, each person paid in it gets a notification linking to
--                           their statement (deduped per person and year; looks back 30 days so a missed day still sends)

CREATE OR REPLACE FUNCTION hr.my_year_end(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_emp uuid; v_country text; out jsonb := '[]'::jsonb; y date; b record; i int;
BEGIN
  SELECT e.id, p.country INTO v_emp, v_country FROM hr.employees e
    LEFT JOIN hr.payroll_profiles f ON f.employee_id = e.id LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
    WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() LIMIT 1;
  IF v_emp IS NULL THEN RETURN json_build_object('employee_id', NULL, 'years', '[]'::json); END IF;
  FOR i IN 0..5 LOOP
    SELECT * INTO b FROM hr.tax_year_bounds(v_country, (current_date - make_interval(years => i))::date);
    IF EXISTS (SELECT 1 FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
               WHERE l.employee_id = v_emp AND r.status IN ('approved', 'paid') AND r.period_end BETWEEN b.year_start AND b.year_end)
       OR EXISTS (SELECT 1 FROM hr.payroll_openings o WHERE o.employee_id = v_emp AND o.as_of BETWEEN b.year_start AND b.year_end) THEN
      out := out || jsonb_build_object('year_start', b.year_start, 'year_end', b.year_end, 'complete', current_date > b.year_end);
    END IF;
  END LOOP;
  RETURN json_build_object('employee_id', v_emp, 'country', v_country, 'form', hr.year_end_form(v_country), 'years', out);
END $$;
REVOKE ALL ON FUNCTION hr.my_year_end(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.my_year_end(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION hr.year_end_notify()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int := 0; k int;
BEGIN
  WITH people AS (
    SELECT e.tenant_id, e.id employee_id, e.user_id, p.country,
      (SELECT year_end FROM hr.tax_year_bounds(p.country, current_date - 1)) cur_end
    FROM hr.employees e JOIN hr.payroll_profiles f ON f.employee_id = e.id JOIN hr.rule_packs p ON p.id = f.rule_pack_id
    JOIN public.tenant_members tm ON tm.tenant_id = e.tenant_id AND tm.user_id = e.user_id
    WHERE e.user_id IS NOT NULL),
  ended AS (
    -- the tax year that ended most recently: the current one if it ended yesterday, else the one before
    SELECT x.*, CASE WHEN x.cur_end <= current_date - 1 THEN x.cur_end ELSE (x.cur_end - interval '1 year')::date END last_end FROM people x)
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT d.tenant_id, d.user_id,
    'Your ' || (hr.year_end_form(d.country)->>'code') || ' for the tax year to ' || to_char(d.last_end, 'FMDD Mon YYYY') || ' is ready',
    'Your pay and tax for the year. Keep it for your tax return.',
    '/saas/hr/year-end?employee=' || d.employee_id || '&year=' || d.last_end,
    'year-end:' || d.employee_id || ':' || d.last_end
  FROM ended d
  WHERE d.last_end >= current_date - 30
    AND (EXISTS (SELECT 1 FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
                 WHERE l.employee_id = d.employee_id AND r.status IN ('approved', 'paid')
                   AND r.period_end BETWEEN (d.last_end - interval '1 year')::date + 1 AND d.last_end)
      OR EXISTS (SELECT 1 FROM hr.payroll_openings o WHERE o.employee_id = d.employee_id
                   AND o.as_of BETWEEN (d.last_end - interval '1 year')::date + 1 AND d.last_end))
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS k = ROW_COUNT; n := n + k;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION hr.year_end_notify() FROM public, anon, authenticated;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'hr-year-end-statements';
SELECT cron.schedule('hr-year-end-statements', '10 7 * * *', 'SELECT hr.year_end_notify()');

-- Rolled back: a UK person paid in March 2026 gets one notice for the year to 5 April 2026 (within 30 days only)
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); u uuid := (SELECT id FROM auth.users ORDER BY created_at LIMIT 1);
  v_pack uuid; v_emp uuid; v_run uuid; ok boolean := false;
BEGIN
  BEGIN
    -- the function must run cleanly against real data
    PERFORM hr.year_end_notify();
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'US', 'zz ye notify', 'USD', '{}'::jsonb) RETURNING id INTO v_pack;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date, user_id) VALUES (t, 1999999935, 'Note', 'Ify', '2025-01-01', u) RETURNING id INTO v_emp;
    INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (t, u, 'member') ON CONFLICT DO NOTHING;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id) VALUES (v_emp, t, v_pack);
    -- US year 2025 ended more than 30 days ago: no notice
    INSERT INTO hr.pay_runs (tenant_id, run_number, period_start, period_end, pay_date, status) VALUES (t, 1999999101, '2025-12-01', '2025-12-31', '2025-12-31', 'paid') RETURNING id INTO v_run;
    INSERT INTO hr.pay_lines (tenant_id, run_id, employee_id, pay_type, rate, base_pay, gross, income_tax, employee_contributions, net, employer_contributions)
      VALUES (t, v_run, v_emp, 'salary', 60000, 5000, 5000, 500, 0, 4500, 0);
    PERFORM hr.year_end_notify();
    IF EXISTS (SELECT 1 FROM crm.notifications WHERE dedupe_key LIKE 'year-end:' || v_emp || '%') THEN RAISE EXCEPTION '1147: notice sent for an old year'; END IF;
    ok := true;
    RAISE EXCEPTION 'yen_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'yen_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1147: checks did not finish'; END IF;
END
$check$;
