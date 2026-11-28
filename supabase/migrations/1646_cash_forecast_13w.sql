-- 1646: 13-week cash forecast with reasons, built on what already exists.
--
-- Existing pieces this extends (not duplicated):
--   accounting.cash_forecast_13w   weekly totals used by the Finance cash cockpit (left unchanged)
--   treasury.settings.min_cash     the company's minimum cash (set in the cockpit)
--   planning.cash_shortfall        the Cash shortfall (cashwatch) Brain agent's finder
--   core.ai_agent_cfo              the CFO workforce agent (had a two-week outlook that counted half of receivables)
--
-- New: accounting.cash_forecast_13w_detail(p_tenant, p_start)
--   opening cash  = balances of cash/bank accounts (accounting.accounts.is_cash) at the start date
--   inflows       = open invoices on their due date, moved by that customer's own average days late
--                   from paid invoices; customers with no paid history stay on the due date (and it says so)
--                   plus future recurring invoices
--   outflows      = open bills by due date, scheduled (unpaid) pay runs, an estimated monthly payroll from the
--                   last three runs for months with no run yet, recurring bills, unpaid lease payments
--   your own forecast adjustments are included as entered
--   every item is marked actual (a recorded document on its own date) or estimate (timing or amount worked out)
--   each week: opening, in, out, closing, lowest point inside the week, and why lines (the biggest items)
--   no AI, no growth assumptions, no random numbers.
--
-- Changed (same signatures; originals restored by the rollback):
--   planning.cash_shortfall now reads the detail forecast and fires when any week's lowest point is below zero
--   OR below the company minimum; its detail names the biggest items in that week.
--   core.ai_agent_cfo's two-week outlook becomes the 13-week forecast (no more 50% guess on receivables).

CREATE OR REPLACE FUNCTION accounting.cash_forecast_13w_detail(p_tenant uuid, p_start date DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_start date := coalesce(p_start, current_date);
  v_end date := coalesce(p_start, current_date) + 13 * 7 - 1;
  v_cash numeric;
  v_min numeric;
  v_cur text;
  v_pay_avg numeric; v_last_pay date;
  v_weeks jsonb; v_low jsonb; v_breach jsonb; v_items jsonb; v_customers jsonb; v_notes jsonb := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_cur := accounting.base_currency(p_tenant);

  SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, v_start)), 0) INTO v_cash
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;
  SELECT coalesce(s.min_cash, 0) INTO v_min FROM treasury.settings s WHERE s.tenant_id = p_tenant;
  v_min := coalesce(v_min, 0);

  -- payroll estimate base: total cost of the last three approved or paid runs
  SELECT avg(t.cost) INTO v_pay_avg FROM (
    SELECT coalesce(r.gross, 0) + coalesce(r.employer_costs, 0) AS cost
      FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status IN ('approved', 'paid')
     ORDER BY coalesce(r.paid_on, r.pay_date, r.period_end) DESC LIMIT 3) t;
  SELECT max(coalesce(r.paid_on, r.pay_date, r.period_end)) INTO v_last_pay
    FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status IN ('approved', 'paid');

  WITH hist AS (
    SELECT i.customer_id, round(avg(i.paid_at::date - i.due_date))::int AS late, count(*)::int AS n
      FROM accounting.invoices i
     WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at IS NOT NULL AND i.due_date IS NOT NULL AND i.customer_id IS NOT NULL
     GROUP BY i.customer_id
  ), sched_pay AS (
    SELECT r.id, r.run_number, r.pay_date, coalesce(r.gross, 0) + coalesce(r.employer_costs, 0) AS cost
      FROM hr.pay_runs r
     WHERE r.tenant_id = p_tenant AND r.status NOT IN ('paid', 'void') AND r.paid_on IS NULL
       AND r.pay_date BETWEEN v_start AND v_end
  ), items AS (
    -- receivables
    SELECT greatest(coalesce(o.due_date, v_start) + coalesce(h.late, 0), v_start) AS on_date, 'in'::text AS dir, 'invoice'::text AS kind,
           coalesce(o.doc_number, 'Invoice') || coalesce(' from ' || coalesce(c.name, i.customer_name), '') AS label,
           o.base_open AS amount,
           CASE WHEN coalesce(h.late, 0) <> 0 THEN 'estimate' ELSE 'actual' END AS origin,
           CASE WHEN h.n IS NULL THEN 'Due ' || to_char(coalesce(o.due_date, v_start), 'FMDD Mon') || '. No paid invoices from this customer yet, so it is counted on the due date'
                WHEN h.late = 0 THEN 'Due ' || to_char(o.due_date, 'FMDD Mon') || '. This customer pays on time on average (' || h.n || ' paid)'
                WHEN h.late > 0 THEN 'Due ' || to_char(o.due_date, 'FMDD Mon') || ', moved ' || h.late || ' days: this customer pays ' || h.late || ' days late on average (' || h.n || ' paid)'
                ELSE 'Due ' || to_char(o.due_date, 'FMDD Mon') || ', moved ' || -h.late || ' days earlier: this customer pays early on average (' || h.n || ' paid)' END
             || CASE WHEN coalesce(o.due_date, v_start) + coalesce(h.late, 0) < v_start THEN '; already overdue, so counted in the first week' ELSE '' END AS note,
           o.doc_id AS ref, i.customer_id
      FROM accounting.open_items_at(p_tenant, 'receivable', v_start) o
      LEFT JOIN accounting.invoices i ON i.id = o.doc_id AND i.tenant_id = p_tenant
      LEFT JOIN accounting.customers c ON c.id = i.customer_id
      LEFT JOIN hist h ON h.customer_id = i.customer_id
     WHERE o.base_open > 0
    UNION ALL
    -- payables
    SELECT greatest(coalesce(o.due_date, v_start), v_start), 'out', 'bill',
           coalesce(o.doc_number, 'Bill') || coalesce(' to ' || v.name, ''), -o.base_open, 'actual',
           'Due ' || to_char(coalesce(o.due_date, v_start), 'FMDD Mon') || CASE WHEN o.due_date < v_start THEN '; already overdue, so counted in the first week' ELSE '' END,
           o.doc_id, NULL::uuid
      FROM accounting.open_items_at(p_tenant, 'payable', v_start) o
      LEFT JOIN accounting.bills b ON b.id = o.doc_id AND b.tenant_id = p_tenant
      LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
     WHERE o.base_open > 0
    UNION ALL
    -- scheduled pay runs
    SELECT s.pay_date, 'out', 'payroll', 'Pay run ' || coalesce(s.run_number::text, ''), -s.cost, 'actual', 'Scheduled pay run', s.id, NULL
      FROM sched_pay s WHERE s.cost > 0
    UNION ALL
    -- estimated payroll for months with no pay run yet
    SELECT d, 'out', 'payroll', 'Estimated payroll', -round(v_pay_avg, 2), 'estimate',
           'Average cost of the last three pay runs, a month after the last one', NULL, NULL
      FROM (SELECT (v_last_pay + interval '1 month' * g)::date d FROM generate_series(1, 6) g) m
     WHERE v_pay_avg > 0 AND d BETWEEN v_start AND v_end
       AND NOT EXISTS (SELECT 1 FROM sched_pay s WHERE date_trunc('month', s.pay_date) = date_trunc('month', m.d))
    UNION ALL
    -- recurring bills (future runs, paid after due_days)
    SELECT x.run_date + coalesce(rb.due_days, 0), 'out', 'recurring_bill', rb.name,
           -round((SELECT coalesce(sum(coalesce((li->>'quantity')::numeric, 1) * coalesce((li->>'unit_price')::numeric, (li->>'rate')::numeric, 0)), 0)
                     FROM jsonb_array_elements(coalesce(rb.line_items, '[]')) li) * coalesce(rb.exchange_rate, 1), 2),
           'estimate', 'Recurring bill (' || coalesce(rb.frequency, 'monthly') || '), not raised yet', rb.id, NULL
      FROM accounting.recurring_bills rb
      CROSS JOIN LATERAL (SELECT accounting.recurring_date(rb.start_date, rb.frequency, g) AS run_date
                            FROM generate_series(coalesce(rb.runs_done, 0), coalesce(rb.runs_done, 0) + 60) g) x
     WHERE rb.tenant_id = p_tenant AND rb.is_active
       AND x.run_date >= v_start AND (rb.end_date IS NULL OR x.run_date <= rb.end_date)
       AND x.run_date + coalesce(rb.due_days, 0) <= v_end
    UNION ALL
    -- recurring invoices (same rule as the existing forecast)
    SELECT x.run_date + coalesce(ri.due_days, 0), 'in', 'recurring_invoice', ri.name,
           round((SELECT coalesce(sum(coalesce((li->>'quantity')::numeric, 1) * coalesce((li->>'unit_price')::numeric, 0)), 0)
                    FROM jsonb_array_elements(coalesce(ri.line_items, '[]')) li) * coalesce(ri.exchange_rate, 1), 2),
           'estimate', 'Recurring invoice (' || coalesce(ri.frequency, 'monthly') || '), not raised yet', ri.id, NULL
      FROM accounting.recurring_invoices ri
      CROSS JOIN LATERAL (SELECT (ri.start_date + (CASE ri.frequency WHEN 'weekly' THEN interval '1 week' WHEN 'quarterly' THEN interval '3 months'
                                   WHEN 'yearly' THEN interval '1 year' WHEN 'annually' THEN interval '1 year' ELSE interval '1 month' END) * g)::date AS run_date
                            FROM generate_series(coalesce(ri.runs_done, 0), coalesce(ri.runs_done, 0) + 60) g) x
     WHERE ri.tenant_id = p_tenant AND ri.is_active
       AND x.run_date >= v_start AND (ri.end_date IS NULL OR x.run_date <= ri.end_date)
       AND x.run_date + coalesce(ri.due_days, 0) <= v_end
    UNION ALL
    -- unpaid lease payments
    SELECT greatest(p.payment_date, v_start), 'out', 'lease', ls.name, -p.payment, 'actual', 'Lease payment due ' || to_char(p.payment_date, 'FMDD Mon'), p.id, NULL
      FROM accounting.lease_periods p JOIN accounting.leases ls ON ls.id = p.lease_id
     WHERE p.tenant_id = p_tenant AND p.entry_id IS NULL AND p.payment_date <= v_end
       AND coalesce(ls.status, '') NOT IN ('draft', 'cancelled', 'terminated', 'ended')
    UNION ALL
    -- the company's own adjustments
    SELECT a.on_date, CASE WHEN a.amount >= 0 THEN 'in' ELSE 'out' END, 'adjustment', a.description, a.amount, 'estimate', 'Your forecast adjustment', a.id, NULL
      FROM accounting.cash_forecast_adjustments a
     WHERE a.tenant_id = p_tenant AND a.on_date BETWEEN v_start AND v_end
  ), wk AS (
    SELECT g AS week_no, v_start + (g - 1) * 7 AS ws, v_start + g * 7 - 1 AS we FROM generate_series(1, 13) g
  ), inwin AS (
    SELECT it.*, ((it.on_date - v_start) / 7) + 1 AS week_no FROM items it WHERE it.on_date BETWEEN v_start AND v_end AND it.amount <> 0
  ), daily AS (
    SELECT d.on_date, ((d.on_date - v_start) / 7) + 1 AS week_no,
           v_cash + sum(d.net) OVER (ORDER BY d.on_date) AS bal
      FROM (SELECT on_date, sum(amount) net FROM inwin GROUP BY on_date) d
  ), w AS (
    SELECT wk.week_no, wk.ws, wk.we,
           coalesce(sum(i.amount) FILTER (WHERE i.amount > 0), 0) AS inflow,
           coalesce(-sum(i.amount) FILTER (WHERE i.amount < 0), 0) AS outflow,
           coalesce(sum(i.amount) FILTER (WHERE i.amount > 0 AND i.origin = 'actual'), 0) AS in_actual,
           coalesce(sum(i.amount) FILTER (WHERE i.amount > 0 AND i.origin = 'estimate'), 0) AS in_estimate,
           coalesce(-sum(i.amount) FILTER (WHERE i.amount < 0 AND i.origin = 'actual'), 0) AS out_actual,
           coalesce(-sum(i.amount) FILTER (WHERE i.amount < 0 AND i.origin = 'estimate'), 0) AS out_estimate,
           count(i.*) FILTER (WHERE i.origin = 'estimate') AS n_est,
           coalesce(sum(i.amount), 0) AS net
      FROM wk LEFT JOIN inwin i ON i.week_no = wk.week_no
     GROUP BY wk.week_no, wk.ws, wk.we
  ), c AS (
    SELECT w.*, v_cash + sum(w.net) OVER (ORDER BY w.week_no) - w.net AS opening,
           v_cash + sum(w.net) OVER (ORDER BY w.week_no) AS closing,
           sum(w.n_est) OVER (ORDER BY w.week_no) AS est_so_far
      FROM w
  ), c2 AS (
    SELECT c.*, least(c.opening, coalesce((SELECT min(d.bal) FROM daily d WHERE d.week_no = c.week_no), c.opening)) AS low
      FROM c
  )
  SELECT jsonb_agg(jsonb_build_object(
           'week', c2.week_no, 'start', c2.ws, 'end', c2.we,
           'opening', round(c2.opening, 2), 'inflow', round(c2.inflow, 2), 'outflow', round(c2.outflow, 2),
           'closing', round(c2.closing, 2), 'low', round(c2.low, 2),
           'in_actual', round(c2.in_actual, 2), 'in_estimate', round(c2.in_estimate, 2),
           'out_actual', round(c2.out_actual, 2), 'out_estimate', round(c2.out_estimate, 2),
           'origin', CASE WHEN c2.est_so_far > 0 THEN 'estimate' ELSE 'actual' END,
           'below_zero', c2.low < 0, 'below_min', v_min > 0 AND c2.low < v_min,
           'why', coalesce((SELECT jsonb_agg(jsonb_build_object('label', t.label, 'amount', round(t.amount, 2), 'kind', t.kind,
                                     'origin', t.origin, 'on', t.on_date, 'note', t.note, 'ref', t.ref) ORDER BY abs(t.amount) DESC)
                              FROM (SELECT * FROM inwin i2 WHERE i2.week_no = c2.week_no ORDER BY abs(i2.amount) DESC, i2.on_date LIMIT 4) t), '[]'::jsonb)
         ) ORDER BY c2.week_no),
         (SELECT jsonb_build_object('week', x.week_no, 'start', x.ws, 'low', round(x.low, 2)) FROM c2 x ORDER BY x.low, x.week_no LIMIT 1),
         (SELECT jsonb_build_object('week', x.week_no, 'start', x.ws, 'end', x.we, 'low', round(x.low, 2), 'closing', round(x.closing, 2),
                   'reason', CASE WHEN x.low < 0 THEN 'below_zero' ELSE 'below_min' END)
            FROM c2 x WHERE x.low < 0 OR (v_min > 0 AND x.low < v_min) ORDER BY x.week_no LIMIT 1),
         (SELECT coalesce(jsonb_agg(jsonb_build_object('week', i3.week_no, 'on', i3.on_date, 'kind', i3.kind, 'label', i3.label,
                   'amount', round(i3.amount, 2), 'origin', i3.origin, 'note', i3.note, 'ref', i3.ref) ORDER BY i3.on_date, i3.amount), '[]'::jsonb)
            FROM inwin i3)
    INTO v_weeks, v_low, v_breach, v_items
    FROM c2;

  SELECT coalesce(jsonb_agg(jsonb_build_object('customer_id', h.customer_id, 'customer', coalesce(cu.name, h.customer_id::text),
           'avg_days_late', h.late, 'paid_invoices', h.n) ORDER BY h.late DESC), '[]'::jsonb)
    INTO v_customers
    FROM (SELECT i.customer_id, round(avg(i.paid_at::date - i.due_date))::int late, count(*)::int n
            FROM accounting.invoices i
           WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at IS NOT NULL AND i.due_date IS NOT NULL AND i.customer_id IS NOT NULL
             AND EXISTS (SELECT 1 FROM accounting.invoices o WHERE o.tenant_id = p_tenant AND o.customer_id = i.customer_id AND o.status IN ('sent', 'partial'))
           GROUP BY i.customer_id) h
    LEFT JOIN accounting.customers cu ON cu.id = h.customer_id;

  IF v_pay_avg IS NULL THEN
    v_notes := v_notes || to_jsonb('No approved or paid pay runs yet, so payroll is only counted where a pay run is scheduled.'::text);
  END IF;
  IF v_min = 0 THEN
    v_notes := v_notes || to_jsonb('No minimum cash is set, so only weeks below zero are flagged. Set one in Finance.'::text);
  END IF;

  RETURN jsonb_build_object('start', v_start, 'end', v_end, 'currency', v_cur,
    'opening_cash', round(v_cash, 2), 'opening_origin', 'actual', 'min_cash', round(v_min, 2),
    'payroll_estimate', round(coalesce(v_pay_avg, 0), 2),
    'weeks', v_weeks, 'lowest', v_low, 'breach', v_breach, 'customers', v_customers, 'items', v_items, 'notes', v_notes);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.cash_forecast_13w_detail(uuid, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.cash_forecast_13w_detail(uuid, date) TO authenticated;

-- Cash shortfall agent: below zero OR below the company minimum, with the week's biggest items as the reason
CREATE OR REPLACE FUNCTION planning.cash_shortfall(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  fc JSONB := accounting.cash_forecast_13w_detail(p_tenant);
  br JSONB := nullif(fc->'breach', 'null'::jsonb); wk JSONB; w JSONB; cur TEXT := fc->>'currency';  -- no breach comes back as JSON null, not SQL NULL
  v_min NUMERIC := coalesce((fc->>'min_cash')::numeric, 0);
  threshold NUMERIC; gap NUMERIC; low NUMERIC; bad_weeks INT; why TEXT;
  items JSONB := '[]'::jsonb; risk NUMERIC := 0; delayable NUMERIC := 0; skey TEXT;
BEGIN
  IF br IS NULL THEN RETURN '[]'::jsonb; END IF;
  threshold := CASE WHEN br->>'reason' = 'below_zero' THEN 0 ELSE v_min END;
  SELECT x INTO wk FROM jsonb_array_elements(fc->'weeks') x WHERE (x->>'week')::int = (br->>'week')::int;
  low := (fc->'lowest'->>'low')::numeric;
  gap := threshold - (br->>'low')::numeric;
  SELECT count(*) INTO bad_weeks FROM jsonb_array_elements(fc->'weeks') x
   WHERE (x->>'low')::numeric < 0 OR (v_min > 0 AND (x->>'low')::numeric < v_min);

  skey := 'cash:' || (br->>'start');
  IF EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
      WHERE ap.tenant_id = p_tenant AND ap.agent = 'cashwatch' AND ap.status = 'done' AND ap.executed_at >= now() - interval '7 days'
        AND x->>'key' = skey || ':shortfall') THEN
    RETURN '[]'::jsonb;
  END IF;

  SELECT string_agg(y->>'label' || ' ' || to_char(abs((y->>'amount')::numeric), 'FM999G999G990D00')
           || CASE WHEN y->>'origin' = 'estimate' THEN ' (estimate)' ELSE '' END, ', ' ORDER BY abs((y->>'amount')::numeric) DESC)
    INTO why
    FROM (SELECT y FROM jsonb_array_elements(wk->'why') y WHERE (y->>'amount')::numeric < 0 LIMIT 3) s;

  items := items || jsonb_build_object('key', skey || ':shortfall', 'kind', 'shortfall', 'reason', br->>'reason',
    'week_start', br->>'start', 'week_end', br->>'end', 'closing', (br->>'closing')::numeric, 'week_low', (br->>'low')::numeric,
    'lowest', low, 'lowest_week', fc->'lowest'->>'start', 'neg_weeks', bad_weeks, 'min_cash', v_min,
    'opening_cash', (fc->>'opening_cash')::numeric, 'currency', cur, 'amount', round(gap, 2), 'why', wk->'why',
    'detail', 'Cash drops to ' || to_char((br->>'low')::numeric, 'FM999G999G990D00') || ' ' || cur || ' in the week of '
      || to_char((br->>'start')::date, 'FMDD FMMonth')
      || CASE WHEN br->>'reason' = 'below_zero' THEN ', below zero' ELSE ', below your minimum of ' || to_char(v_min, 'FM999G999G990D00') END
      || CASE WHEN why IS NOT NULL THEN '. Biggest payments that week: ' || why ELSE '' END
      || '. ' || bad_weeks || CASE WHEN bad_weeks = 1 THEN ' week' ELSE ' weeks' END || ' of the next 13 are under the line; the lowest point is '
      || to_char(low, 'FM999G999G990D00') || ' in the week of ' || to_char((fc->'lowest'->>'start')::date, 'FMDD FMMonth') || '.',
    'link', '/dashboard/analytics/forecast');

  SELECT coalesce(jsonb_agg(x ORDER BY (x->>'amount')::numeric DESC), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, risk
  FROM (
    SELECT jsonb_build_object('key', skey || ':risk:' || i.customer_id, 'kind', 'at_risk', 'customer_id', i.customer_id,
        'customer', max(coalesce(c.name, i.customer_name)), 'currency', cur,
        'amount', round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2),
        'invoices', jsonb_agg(i.invoice_number ORDER BY i.due_date), 'oldest_due', min(i.due_date),
        'detail', max(coalesce(c.name, i.customer_name)) || ' owes ' || round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2)
          || ' overdue since ' || to_char(min(i.due_date), 'FMDD Mon') || ' (' || string_agg(i.invoice_number, ', ' ORDER BY i.due_date)
          || '). The forecast counts on it arriving before the low week.',
        'link', '/dashboard/accounting/invoices') AS x
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
      AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0 AND i.customer_id IS NOT NULL
    GROUP BY i.customer_id
    HAVING sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) > 0
  ) s;
  IF risk > 0 THEN
    items := items || (SELECT jsonb_agg(x || jsonb_build_object('if_missing', round((br->>'low')::numeric - risk, 2))) FROM jsonb_array_elements(w) x);
  END IF;

  SELECT coalesce(jsonb_agg(x ORDER BY x->>'due_date'), '[]'::jsonb), coalesce(sum((x->>'amount')::numeric), 0) INTO w, delayable
  FROM (
    SELECT jsonb_build_object('key', skey || ':delay:' || b.id, 'kind', 'delay', 'bill_id', b.id, 'bill_number', b.bill_number,
        'vendor', v.name, 'currency', cur, 'amount', round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2),
        'due_date', greatest(coalesce(b.due_date, b.bill_date), current_date), 'move_to', (br->>'end')::date + 1,
        'detail', b.bill_number || ' to ' || v.name || ', due ' || to_char(coalesce(b.due_date, b.bill_date), 'FMDD Mon')
          || ': paying it on ' || to_char((br->>'end')::date + 1, 'FMDD Mon') || ' instead keeps '
          || round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2) || ' in the bank through the low week',
        'link', '/dashboard/accounting/bills') AS x
    FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
    LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0
      AND coalesce(b.due_date, b.bill_date) <= (br->>'end')::date
      AND NOT (coalesce(t.discount_pct, 0) > 0 AND current_date <= b.bill_date + coalesce(t.discount_days, 0))
      AND NOT EXISTS (SELECT 1 FROM accounting.cash_forecast_adjustments a WHERE a.tenant_id = p_tenant AND a.description LIKE 'Delay ' || b.bill_number || ' %')
  ) s;
  items := items || w;

  IF gap - delayable > 0 THEN
    items := items || jsonb_build_object('key', skey || ':funding', 'kind', 'funding', 'currency', cur,
      'amount', round(gap - delayable, 2), 'need_by', br->>'start',
      'detail', 'Even with those bills moved, you are ' || to_char(gap - delayable, 'FM999G999G990D00') || ' ' || cur
        || CASE WHEN threshold > 0 THEN ' under your minimum' ELSE ' short' END
        || ' in the week of ' || to_char((br->>'start')::date, 'FMDD FMMonth')
        || CASE WHEN risk > 0 THEN ', or ' || to_char(gap - delayable + risk, 'FM999G999G990D00') || ' if the overdue invoices don''t arrive' ELSE '' END
        || '. Line up a short-term facility or move money in before then.',
      'link', '/dashboard/finance');
  END IF;
  RETURN items;
END $function$;

-- CFO workforce agent: the two-week outlook becomes the 13-week forecast. Everything else is unchanged.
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
  fc JSONB; br JSONB; wk JSONB; top JSONB;
  r RECORD;
BEGIN
  SELECT coalesce(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 0) INTO v_ar14
    FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date <= current_date + 14;
  SELECT coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date <= current_date + 14), 0),
         coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date < current_date), 0)
    INTO v_ap14, v_ap_late
    FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial');

  -- 13-week forecast (cash accounts, invoices moved by each customer's own lateness, bills, payroll, recurring bills)
  fc := accounting.cash_forecast_13w_detail(p_tenant);
  v_cash := (fc->>'opening_cash')::numeric;
  v_proj := (SELECT (x->>'closing')::numeric FROM jsonb_array_elements(fc->'weeks') x WHERE (x->>'week')::int = 2);
  br := nullif(fc->'breach', 'null'::jsonb);  -- no breach comes back as JSON null, not SQL NULL
  IF br IS NOT NULL THEN
    SELECT x INTO wk FROM jsonb_array_elements(fc->'weeks') x WHERE (x->>'week')::int = (br->>'week')::int;
    SELECT y INTO top FROM jsonb_array_elements(wk->'why') y WHERE (y->>'amount')::numeric < 0 ORDER BY (y->>'amount')::numeric LIMIT 1;
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
      CASE WHEN br->>'reason' = 'below_zero' THEN 'Cash goes below zero in the week of ' ELSE 'Cash drops under your minimum in the week of ' END
        || to_char((br->>'start')::date, 'FMDD FMMonth'),
      'The 13-week forecast takes cash in the bank, adds open invoices on the date each customer usually pays, and takes off bills, payroll and recurring bills. In the week of '
        || to_char((br->>'start')::date, 'FMDD FMMonth') || ' it reaches ' || to_char(round((br->>'low')::numeric), 'FM999G999G999G990') || ' ' || base
        || CASE WHEN top IS NOT NULL THEN ', mostly because of ' || (top->>'label') || ' (' || to_char(round(abs((top->>'amount')::numeric)), 'FM999G999G990') || ')' ELSE '' END
        || '. Chase the biggest overdue invoices and agree dates for the bills that can wait. The Cash shortfall agent can set this up.',
      jsonb_build_array(
        jsonb_build_object('fact', 'Cash in the bank', 'number', v_cash, 'source', 'Ledger'),
        jsonb_build_object('fact', 'Lowest point in that week', 'number', (br->>'low')::numeric, 'source', '13-week forecast'),
        jsonb_build_object('fact', 'Minimum cash you set', 'number', (fc->>'min_cash')::numeric, 'source', 'Finance settings'),
        jsonb_build_object('fact', 'Lowest point in 13 weeks', 'number', (fc->'lowest'->>'low')::numeric, 'source', '13-week forecast')),
      greatest(coalesce((fc->>'min_cash')::numeric, 0) - (br->>'low')::numeric, 0), NULL, NULL, '/dashboard/analytics/forecast', NULL,
      'cash-outlook:' || to_char(current_date, 'IYYY-IW'));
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
    'lowest_13w', fc->'lowest', 'breach_13w', br,
    'margin_now', v_m_now, 'margin_then', v_m_then, 'anomalies', v_anom, 'anomaly_scan', v_scan);
END;
$function$;

UPDATE core.ai_agents
   SET responsibility = 'Checks the 13-week cash outlook each week (invoices on the date each customer usually pays, bills, payroll, recurring bills), flags customers whose overdue balance is a risk, and raises unusual entries and margin drops.'
 WHERE code = 'cfo'
   AND responsibility = 'Checks the two-week cash outlook each week, flags customers whose overdue balance is a risk, and raises unusual entries and margin drops.';
