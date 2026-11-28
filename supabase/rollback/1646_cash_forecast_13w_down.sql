-- Undo 1646: drop the detail forecast and put back the original cash shortfall finder and CFO agent
-- (bodies below are the live definitions as they were before 1646).

CREATE OR REPLACE FUNCTION planning.cash_shortfall(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  fc JSONB := accounting.cash_forecast_13w(p_tenant);
  w JSONB; first_short JSONB; cur TEXT := fc->>'currency';
  low NUMERIC; neg_weeks INT := 0;
  items JSONB := '[]'::jsonb; risk NUMERIC := 0; delayable NUMERIC := 0; skey TEXT; driver TEXT;
BEGIN
  FOR w IN SELECT x FROM jsonb_array_elements(fc->'weeks') x ORDER BY (x->>'week')::int LOOP
    IF (w->>'closing')::numeric < 0 THEN
      neg_weeks := neg_weeks + 1;
      IF first_short IS NULL THEN first_short := w; END IF;
    END IF;
  END LOOP;
  IF first_short IS NULL THEN RETURN '[]'::jsonb; END IF;

  low := (fc->'lowest'->>'closing')::numeric;
  skey := 'cash:' || (first_short->>'start');
  IF EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
      WHERE ap.tenant_id = p_tenant AND ap.agent = 'cashwatch' AND ap.status = 'done' AND ap.executed_at >= now() - interval '7 days'
        AND x->>'key' = skey || ':shortfall') THEN
    RETURN '[]'::jsonb;
  END IF;

  SELECT k INTO driver FROM (VALUES ('payroll'), ('payables'), ('leases')) v(k)
  ORDER BY (first_short->>k)::numeric LIMIT 1;

  items := items || jsonb_build_object('key', skey || ':shortfall', 'kind', 'shortfall', 'week_start', first_short->>'start',
    'week_end', first_short->>'end', 'closing', (first_short->>'closing')::numeric, 'lowest', low,
    'lowest_week', fc->'lowest'->>'start', 'neg_weeks', neg_weeks, 'opening_cash', (fc->>'opening_cash')::numeric, 'currency', cur,
    'amount', -low,
    'detail', 'Cash goes to ' || round((first_short->>'closing')::numeric, 2) || ' ' || cur || ' in the week of '
      || to_char((first_short->>'start')::date, 'FMDD FMMonth') || CASE WHEN driver IS NOT NULL AND (first_short->>driver)::numeric < 0
        THEN ', when ' || CASE driver WHEN 'payroll' THEN 'payroll' WHEN 'payables' THEN 'supplier bills' ELSE 'lease payments' END
          || ' of ' || round(-(first_short->>driver)::numeric, 2) || ' are due' ELSE '' END
      || '. It stays below zero for ' || neg_weeks || CASE WHEN neg_weeks = 1 THEN ' week' ELSE ' weeks' END
      || ' of the next 13 and bottoms out at ' || round(low, 2) || ' in the week of ' || to_char((fc->'lowest'->>'start')::date, 'FMDD FMMonth') || '.',
    'link', '/saas/finance');

  SELECT coalesce(jsonb_agg(x ORDER BY (x->>'amount')::numeric DESC), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, risk
  FROM (
    SELECT jsonb_build_object('key', skey || ':risk:' || i.customer_id, 'kind', 'at_risk', 'customer_id', i.customer_id,
        'customer', max(coalesce(c.name, i.customer_name)), 'currency', cur,
        'amount', round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2),
        'invoices', jsonb_agg(i.invoice_number ORDER BY i.due_date), 'oldest_due', min(i.due_date),
        'detail', max(coalesce(c.name, i.customer_name)) || ' owes ' || round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2)
          || ' overdue since ' || to_char(min(i.due_date), 'FMDD Mon') || ' (' || string_agg(i.invoice_number, ', ' ORDER BY i.due_date)
          || '). The forecast counts on it arriving this week.',
        'link', '/saas/accounting/invoices') AS x
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
      AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0 AND i.customer_id IS NOT NULL
    GROUP BY i.customer_id
    HAVING sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) > 0
  ) s;
  IF risk > 0 THEN
    items := items || (SELECT jsonb_agg(x || jsonb_build_object('if_missing', round(low - risk, 2))) FROM jsonb_array_elements(w) x);
  END IF;

  SELECT coalesce(jsonb_agg(x ORDER BY x->>'due_date'), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, delayable
  FROM (
    SELECT jsonb_build_object('key', skey || ':delay:' || b.id, 'kind', 'delay', 'bill_id', b.id, 'bill_number', b.bill_number,
        'vendor', v.name, 'currency', cur, 'amount', round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2),
        'due_date', greatest(coalesce(b.due_date, b.bill_date), current_date), 'move_to', (first_short->>'end')::date + 1,
        'detail', b.bill_number || ' to ' || v.name || ', due ' || to_char(coalesce(b.due_date, b.bill_date), 'FMDD Mon')
          || ': paying it on ' || to_char((first_short->>'end')::date + 1, 'FMDD Mon') || ' instead keeps '
          || round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2) || ' in the bank through the shortfall',
        'link', '/saas/accounting/bills') AS x
    FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
    LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0
      AND coalesce(b.due_date, b.bill_date) <= (first_short->>'end')::date
      AND NOT (coalesce(t.discount_pct, 0) > 0 AND current_date <= b.bill_date + coalesce(t.discount_days, 0))
      AND NOT EXISTS (SELECT 1 FROM accounting.cash_forecast_adjustments a WHERE a.tenant_id = p_tenant AND a.description LIKE 'Delay ' || b.bill_number || ' %')
  ) s;
  items := items || w;

  IF -(first_short->>'closing')::numeric - delayable > 0 THEN
    items := items || jsonb_build_object('key', skey || ':funding', 'kind', 'funding', 'currency', cur,
      'amount', round(-(first_short->>'closing')::numeric - delayable, 2), 'need_by', first_short->>'start',
      'detail', 'Even with those bills moved, you are ' || round(-(first_short->>'closing')::numeric - delayable, 2) || ' ' || cur
        || ' short in the week of ' || to_char((first_short->>'start')::date, 'FMDD FMMonth')
        || CASE WHEN risk > 0 THEN ', or ' || round(-(first_short->>'closing')::numeric - delayable + risk, 2) || ' if the overdue invoices don''t arrive' ELSE '' END
        || '. Line up a short-term facility or move money in before then.',
      'link', '/saas/finance');
  END IF;
  RETURN items;
END $function$;

CREATE OR REPLACE FUNCTION core.ai_agent_cfo(p_tenant uuid, p_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  v_cash NUMERIC; v_ar14 NUMERIC; v_ap14 NUMERIC; v_ap_late NUMERIC; v_proj NUMERIC;
  v_rev_now NUMERIC; v_exp_now NUMERIC; v_rev_then NUMERIC; v_exp_then NUMERIC;
  v_m_now NUMERIC; v_m_then NUMERIC;
  v_day INT := extract(day FROM current_date)::int;
  v_month DATE := date_trunc('month', current_date)::date;
  v_last DATE := (date_trunc('month', current_date) - interval '1 month')::date;
  v_risk INT := 0; v_anom INT := 0; v_scan TEXT;
  r RECORD;
BEGIN
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_cash
    FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id WHERE l.tenant_id = p_tenant AND a.is_cash;
  SELECT coalesce(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 0) INTO v_ar14
    FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date <= current_date + 14;
  SELECT coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date <= current_date + 14), 0),
         coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date < current_date), 0)
    INTO v_ap14, v_ap_late
    FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial');
  v_proj := v_cash + v_ar14 * 0.5 - v_ap14;

  IF v_proj < 0 OR (v_ap14 > 0 AND v_proj < v_ap14 * 0.25) THEN
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
      'Cash could run tight in the next two weeks',
      'Cash today plus half of what customers owe in the next 14 days, minus bills due in that time, leaves about '
        || to_char(round(v_proj), 'FM999G999G999G990') || ' ' || base || '. Chase the biggest overdue invoices and agree dates for the bills that can wait.',
      jsonb_build_array(
        jsonb_build_object('fact', 'Cash in the bank', 'number', round(v_cash, 2), 'source', 'Ledger'),
        jsonb_build_object('fact', 'Customers owe, due in 14 days or overdue', 'number', round(v_ar14, 2), 'source', 'Invoices'),
        jsonb_build_object('fact', 'Bills due in 14 days or overdue', 'number', round(v_ap14, 2), 'source', 'Bills'),
        jsonb_build_object('fact', 'Two-week outlook', 'number', round(v_proj, 2), 'source', 'Workforce')),
      v_ap14, NULL, NULL, '/saas/finance', NULL, 'cash-outlook:' || to_char(current_date, 'IYYY-IW'));
  END IF;

  FOR r IN
    SELECT i.customer_id, coalesce(c.name, max(i.customer_name)) AS name, count(*) AS n,
      sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) AS owed, max(current_date - i.due_date) AS days
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 30
      AND i.amount - i.amount_paid - i.amount_credited > 0
    GROUP BY i.customer_id, c.name ORDER BY 4 DESC LIMIT 5
  LOOP
    v_risk := v_risk + 1;
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
      left(coalesce(r.name, 'A customer') || ' is ' || r.days || ' days late on ' || to_char(round(r.owed), 'FM999G999G990') || ' ' || base, 200),
      'This balance is past 30 days. Call them, agree a payment date, and think about holding new orders until it is paid. The collections agent handles the reminder emails.',
      jsonb_build_array(jsonb_build_object('fact', 'Overdue invoices', 'number', r.n, 'source', 'Invoices'),
        jsonb_build_object('fact', 'Owed', 'number', round(r.owed, 2), 'source', 'Invoices'),
        jsonb_build_object('fact', 'Oldest, days late', 'number', r.days, 'source', 'Invoices')),
      r.owed, 'customer', r.customer_id, '/saas/accounting/receivables', NULL, 'ar-risk:' || coalesce(r.customer_id::text, r.name));
  END LOOP;

  SELECT
    coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_month THEN l.credit - l.debit END), 0),
    coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_month THEN l.debit - l.credit END), 0),
    coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_last AND e.entry_date < v_last + v_day THEN l.credit - l.debit END), 0),
    coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_last AND e.entry_date < v_last + v_day THEN l.debit - l.credit END), 0)
    INTO v_rev_now, v_exp_now, v_rev_then, v_exp_then
  FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id JOIN accounting.journal_entries e ON e.id = l.entry_id
  WHERE l.tenant_id = p_tenant AND e.entry_date >= v_last;
  IF v_rev_now > 0 AND v_rev_then > 0 THEN
    v_m_now := round(100 * (v_rev_now - v_exp_now) / v_rev_now, 1);
    v_m_then := round(100 * (v_rev_then - v_exp_then) / v_rev_then, 1);
    IF v_m_then - v_m_now >= 10 THEN
      PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
        CASE WHEN v_m_now < 0 THEN 'Costs are running ahead of sales this month'
             ELSE 'Margin is down ' || round(v_m_then - v_m_now) || ' points on last month' END,
        CASE WHEN v_m_now < 0 THEN 'So far this month costs are ' || to_char(round(v_exp_now), 'FM999G999G990') || ' against sales of ' || to_char(round(v_rev_now), 'FM999G999G990')
               || ', while by the same day last month you kept ' || v_m_then || '% of sales. Look at the biggest new costs in the profit and loss report.'
             ELSE 'So far this month you keep ' || v_m_now || '% of sales after costs, against ' || v_m_then || '% by the same day last month. Look at the biggest new costs in the profit and loss report.' END,
        jsonb_build_array(jsonb_build_object('fact', 'Margin this month', 'number', v_m_now, 'source', 'Ledger'),
          jsonb_build_object('fact', 'Margin same days last month', 'number', v_m_then, 'source', 'Ledger'),
          jsonb_build_object('fact', 'Costs this month', 'number', round(v_exp_now, 2), 'source', 'Ledger')),
        v_exp_now - v_exp_then, NULL, NULL, '/saas/accounting/reports', NULL, 'margin:' || to_char(current_date, 'YYYY-MM'));
    END IF;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM accounting.anomaly_runs ar WHERE ar.tenant_id = p_tenant AND ar.started_at > now() - interval '7 days') THEN
    BEGIN
      PERFORM accounting.run_anomaly_scan(p_tenant, current_date - 90, current_date);
      v_scan := 'ran';
    EXCEPTION WHEN OTHERS THEN
      v_scan := SQLERRM;
      UPDATE core.ai_agent_runs SET errors = errors || jsonb_build_array(jsonb_build_object('step', 'anomaly scan', 'error', SQLERRM)) WHERE id = p_run;
    END;
  ELSE
    v_scan := 'recent';
  END IF;
  FOR r IN
    SELECT f.* FROM accounting.anomaly_findings f
    WHERE f.tenant_id = p_tenant AND f.status = 'new' AND f.severity IN ('high', 'medium')
    ORDER BY (f.severity = 'high') DESC, f.score DESC LIMIT 5
  LOOP
    v_anom := v_anom + 1;
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'reminder', left('Check: ' || r.title || coalesce(', ' || to_char(r.amount, 'FM999G999G990D00'), '') || coalesce(' on ' || to_char(r.record_date, 'FMDD Mon'), ''), 200), r.reason,
      jsonb_build_array(jsonb_build_object('fact', 'Score out of 100', 'number', r.score, 'source', 'Anomaly scan'),
        jsonb_build_object('fact', 'Amount', 'number', r.amount, 'source', r.record_type)),
      r.amount, r.record_type, r.record_id, '/saas/accounting/anomalies', NULL, 'anomaly:' || r.id);
  END LOOP;

  RETURN jsonb_build_object('cash', round(v_cash, 2), 'receivable_14d', round(v_ar14, 2), 'payable_14d', round(v_ap14, 2),
    'payable_late', round(v_ap_late, 2), 'outlook_14d', round(v_proj, 2), 'customers_at_risk', v_risk,
    'margin_now', v_m_now, 'margin_then', v_m_then, 'anomalies', v_anom, 'anomaly_scan', v_scan);
END;
$function$;

UPDATE core.ai_agents
   SET responsibility = 'Checks the two-week cash outlook each week, flags customers whose overdue balance is a risk, and raises unusual entries and margin drops.'
 WHERE code = 'cfo'
   AND responsibility = 'Checks the 13-week cash outlook each week (invoices on the date each customer usually pays, bills, payroll, recurring bills), flags customers whose overdue balance is a risk, and raises unusual entries and margin drops.';

DROP FUNCTION IF EXISTS accounting.cash_forecast_13w_detail(uuid, date);

DELETE FROM supabase_migrations.schema_migrations WHERE name = 'cash_forecast_13w';
