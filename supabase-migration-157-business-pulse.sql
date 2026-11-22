-- Mission 1: the 10-second experience.
-- Before: understanding the business meant opening ~5 pages (Today, Finance, Accounting, CRM, Inventory),
-- ~8 seconds of loading and ~75 API calls, measured on 2026-11-10 in the live app.
-- After: core.business_pulse answers the questions an owner asks first, in ONE database call:
--   How much cash do we have?  Are we selling more or less than last month?  Are we making money?
--   Who owes us, and is it late?  What do we owe this fortnight?  What's in the pipeline?
--   What's about to run out?  Which customers are waiting on us?  When is payroll?
-- Money figures are shown to owners and admins only; everyone else gets the operational ones.
-- Read-only: it changes nothing.

CREATE OR REPLACE FUNCTION core.business_pulse(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT;
  v_money BOOLEAN;
  v_today DATE := CURRENT_DATE;
  v_month DATE := date_trunc('month', CURRENT_DATE)::date;
  v_last_month DATE := (date_trunc('month', CURRENT_DATE) - interval '1 month')::date;
  v_day INT := extract(day FROM CURRENT_DATE)::int;
  v_out JSONB := '{}'::jsonb;
  r RECORD;
BEGIN
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  v_money := v_role IN ('owner', 'admin');

  v_out := jsonb_build_object('as_of', now(), 'money_visible', v_money,
    'currency', (SELECT coalesce(nullif(s.currency, ''), 'USD') FROM commerce.settings_or_default(p_tenant) s));

  IF v_money THEN
    -- Cash: balance of every cash account from the ledger
    SELECT coalesce(sum(l.debit - l.credit), 0) AS cash INTO r
      FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
     WHERE l.tenant_id = p_tenant AND a.is_cash;
    v_out := v_out || jsonb_build_object('cash', round(r.cash, 2));

    -- Sales and profit: this month to date against the same days last month
    SELECT
      coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_month THEN l.credit - l.debit END), 0) AS rev_now,
      coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_last_month AND e.entry_date < v_last_month + v_day THEN l.credit - l.debit END), 0) AS rev_then,
      coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_month THEN l.debit - l.credit END), 0) AS exp_now,
      coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_last_month AND e.entry_date < v_last_month + v_day THEN l.debit - l.credit END), 0) AS exp_then
      INTO r
      FROM accounting.journal_lines l
      JOIN accounting.journal_entries e ON e.id = l.entry_id
      JOIN accounting.accounts a ON a.id = l.account_id
     WHERE l.tenant_id = p_tenant AND e.tenant_id = p_tenant AND e.entry_date >= v_last_month AND a.type IN ('revenue', 'expense');
    v_out := v_out || jsonb_build_object(
      'sales_mtd', round(r.rev_now, 2), 'sales_last_mtd', round(r.rev_then, 2),
      'profit_mtd', round(r.rev_now - r.exp_now, 2), 'profit_last_mtd', round(r.rev_then - r.exp_then, 2));

    -- Sales by week, last 8 weeks, for the trend line
    v_out := v_out || jsonb_build_object('sales_weeks', coalesce((
      SELECT jsonb_agg(jsonb_build_object('week', w.week, 'sales', round(coalesce(s.sales, 0), 2)) ORDER BY w.week)
      FROM (SELECT generate_series(date_trunc('week', v_today)::date - 49, date_trunc('week', v_today)::date, interval '7 days')::date AS week) w
      LEFT JOIN (
        SELECT date_trunc('week', e.entry_date)::date AS week, sum(l.credit - l.debit) AS sales
          FROM accounting.journal_lines l
          JOIN accounting.journal_entries e ON e.id = l.entry_id
          JOIN accounting.accounts a ON a.id = l.account_id
         WHERE l.tenant_id = p_tenant AND e.tenant_id = p_tenant AND a.type = 'revenue'
           AND e.entry_date >= date_trunc('week', v_today)::date - 49
         GROUP BY 1) s ON s.week = w.week), '[]'::jsonb));

    -- Who owes us
    SELECT count(*) AS n, coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0) AS owed,
           count(*) FILTER (WHERE i.due_date < v_today) AS late_n,
           coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) FILTER (WHERE i.due_date < v_today), 0) AS late_owed,
           min(i.due_date) FILTER (WHERE i.due_date < v_today) AS oldest
      INTO r FROM accounting.invoices i
     WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial');
    v_out := v_out || jsonb_build_object('receivable', round(r.owed, 2), 'receivable_count', r.n,
      'overdue', round(r.late_owed, 2), 'overdue_count', r.late_n, 'overdue_oldest_days', CASE WHEN r.oldest IS NULL THEN NULL ELSE v_today - r.oldest END);

    -- What we owe in the next 14 days (and anything already late)
    SELECT count(*) AS n, coalesce(sum(b.amount - coalesce(b.amount_paid, 0)), 0) AS due,
           count(*) FILTER (WHERE b.due_date < v_today) AS late_n
      INTO r FROM accounting.bills b
     WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.due_date <= v_today + 14;
    v_out := v_out || jsonb_build_object('payables_14d', round(r.due, 2), 'payables_14d_count', r.n, 'payables_late_count', r.late_n);

    -- Next payroll
    SELECT p.pay_date, p.net INTO r FROM hr.pay_runs p
     WHERE p.tenant_id = p_tenant AND p.pay_date >= v_today AND p.paid_on IS NULL ORDER BY p.pay_date LIMIT 1;
    IF FOUND THEN v_out := v_out || jsonb_build_object('payroll_next_date', r.pay_date, 'payroll_next_net', round(r.net, 2)); END IF;
  END IF;

  -- Pipeline: open deals, and what is expected to close this month (visible to everyone who can see CRM)
  SELECT count(*) AS n, coalesce(sum(d.value), 0) AS total,
         coalesce(sum(d.value * coalesce(s.probability, 0) / 100.0), 0) AS weighted,
         coalesce(sum(d.value) FILTER (WHERE d.expected_close >= v_month AND d.expected_close < (v_month + interval '1 month')::date), 0) AS closing
    INTO r FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
   WHERE d.tenant_id = p_tenant AND s.kind = 'open';
  v_out := v_out || jsonb_build_object('pipeline', round(r.total, 2), 'pipeline_count', r.n,
    'pipeline_weighted', round(r.weighted, 2), 'pipeline_closing_month', round(r.closing, 2));

  -- Deals won this month
  SELECT count(*) AS n, coalesce(sum(d.value), 0) AS total INTO r
    FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
   WHERE d.tenant_id = p_tenant AND s.kind = 'won' AND d.closed_at >= v_month;
  v_out := v_out || jsonb_build_object('won_mtd', round(r.total, 2), 'won_mtd_count', r.n);

  -- What's about to run out
  SELECT count(*) AS n,
         coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'quantity', x.quantity, 'reorder_level', x.reorder_level)
                  ORDER BY x.rk) FILTER (WHERE x.rk <= 5), '[]'::jsonb) AS items
    INTO r FROM (
      SELECT i.id, i.name, i.quantity, i.reorder_level, row_number() OVER (ORDER BY i.quantity / nullif(i.reorder_level, 0)) rk
        FROM inventory.items i
       WHERE i.tenant_id = p_tenant AND coalesce(i.reorder_level, 0) > 0 AND i.quantity <= i.reorder_level) x;
  v_out := v_out || jsonb_build_object('low_stock_count', r.n, 'low_stock', r.items);

  -- Customers waiting on us
  SELECT count(*) AS n, count(*) FILTER (WHERE t.first_responded_at IS NULL) AS unanswered,
         count(*) FILTER (WHERE t.first_response_due_at < now() AND t.first_responded_at IS NULL) AS breached
    INTO r FROM chat.tickets t
   WHERE t.tenant_id = p_tenant AND t.solved_at IS NULL AND t.closed_at IS NULL AND t.merged_into IS NULL;
  v_out := v_out || jsonb_build_object('tickets_open', r.n, 'tickets_unanswered', r.unanswered, 'tickets_breached', r.breached);

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION core.business_pulse(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.business_pulse(UUID) TO authenticated;

-- The ledger lookups above join lines to accounts within a tenant; this keeps them fast as books grow
CREATE INDEX IF NOT EXISTS idx_lines_tenant_account ON accounting.journal_lines (tenant_id, account_id);

NOTIFY pgrst, 'reload schema';
