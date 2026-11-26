-- 450: Common KPI measures for the industry framework (449). Each measure reads only the company's own rows,
-- returns NULL when a ratio has nothing to divide by, and uses base-currency amounts. Sales are invoices that are not
-- draft or void, net of tax. Open balances are base_amount - base_settled on sent and part-paid invoices.
-- Measure functions are internal: core.kpi_run calls them after core.industry_kpis has checked membership.

-- Sales -------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_sales_per_day(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1)), 0) / 30, 2)
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date > current_date - 30 AND i.invoice_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_sales_today(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1)), 0), 2)
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date = current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_gross_margin_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH inv AS (
    SELECT i.id, coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1) AS net
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date > current_date - 30 AND i.invoice_date <= current_date),
  cogs AS (
    SELECT -coalesce(sum(m.cost), 0) AS cost FROM inventory.movements m
    WHERE m.tenant_id = p_tenant AND m.invoice_id IN (SELECT id FROM inv))
  SELECT round(((SELECT sum(net) FROM inv) - (SELECT cost FROM cogs)) * 100 / nullif((SELECT sum(net) FROM inv), 0), 1)
$$;

CREATE OR REPLACE FUNCTION core.kpi_average_sale(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1)), 2)
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.invoice_date > current_date - 30 AND i.invoice_date <= current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_average_job_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1)), 2)
  FROM field.jobs j JOIN accounting.invoices i ON i.id = j.invoice_id AND i.tenant_id = p_tenant
  WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND i.status NOT IN ('draft', 'void') AND i.invoice_date > current_date - 90
$$;

CREATE OR REPLACE FUNCTION core.kpi_average_booking_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(coalesce(
      (SELECT coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(i.exchange_rate, 1) FROM accounting.invoices i
        WHERE i.id = b.invoice_id AND i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void')),
      s.price)), 2)
  FROM scheduler.bookings b LEFT JOIN scheduler.services s ON s.id = b.service_id AND s.tenant_id = p_tenant
  WHERE b.tenant_id = p_tenant AND b.cancelled_at IS NULL AND b.starts_at > now() - interval '90 days' AND b.starts_at <= now()
$$;

CREATE OR REPLACE FUNCTION core.kpi_shop_sales(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(o.total - coalesce(o.refunded, 0)), 0), 2)
  FROM commerce.orders o
  WHERE o.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped', 'refunded') AND o.created_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_orders_per_day(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*)::numeric / 30, 1)
  FROM commerce.orders o
  WHERE o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'
$$;

CREATE OR REPLACE FUNCTION core.kpi_return_rate_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(
    (SELECT coalesce(sum(r.amount), 0) FROM commerce.refunds r WHERE r.tenant_id = p_tenant AND r.created_at > now() - interval '90 days') * 100
    / nullif((SELECT sum(o.total) FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped', 'refunded')
        AND o.created_at > now() - interval '90 days'), 0), 1)
$$;

CREATE OR REPLACE FUNCTION core.kpi_repeat_customers_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH c AS (
    SELECT i.customer_id, count(*) AS n FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND i.customer_id IS NOT NULL AND i.invoice_date > current_date - 365
    GROUP BY i.customer_id)
  SELECT round(count(*) FILTER (WHERE n > 1) * 100.0 / nullif(count(*), 0), 1) FROM c
$$;

-- Money owed --------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_open_receivables(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_amount - i.base_settled), 0), 2)
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial')
$$;

CREATE OR REPLACE FUNCTION core.kpi_overdue_receivables(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_amount - i.base_settled), 0), 2)
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_receivables_over_60(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_amount - i.base_settled), 0), 2)
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 60
$$;

CREATE OR REPLACE FUNCTION core.kpi_collections_due_30(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_amount - i.base_settled), 0), 2)
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial')
    AND i.due_date BETWEEN current_date AND current_date + 30
$$;

CREATE OR REPLACE FUNCTION core.kpi_dso_days(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(
    (SELECT coalesce(sum(i.base_amount - i.base_settled), 0) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial'))
    / nullif((SELECT sum(i.base_amount) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void')
        AND i.invoice_date > current_date - 90 AND i.invoice_date <= current_date) / 90, 0), 0)
$$;

CREATE OR REPLACE FUNCTION core.kpi_collection_rate_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(
    (SELECT coalesce(sum(p.base_amount), 0) FROM accounting.payments p
      WHERE p.tenant_id = p_tenant AND p.invoice_id IS NOT NULL AND p.voided_at IS NULL AND NOT p.is_write_off AND p.payment_date > current_date - 90) * 100
    / nullif((SELECT sum(i.base_amount) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void')
        AND i.invoice_date > current_date - 90 AND i.invoice_date <= current_date), 0), 1)
$$;

CREATE OR REPLACE FUNCTION core.kpi_write_offs(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(p.base_amount), 0), 2) FROM accounting.payments p
  WHERE p.tenant_id = p_tenant AND p.is_write_off AND p.voided_at IS NULL AND p.payment_date > current_date - 365
$$;

CREATE OR REPLACE FUNCTION core.kpi_deposits_held(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_settled), 0), 2)
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status = 'partial'
$$;

CREATE OR REPLACE FUNCTION core.kpi_rent_arrears(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(i.base_amount - i.base_settled), 0), 2)
  FROM accounting.rental_rent_invoices r JOIN accounting.invoices i ON i.id = r.invoice_id AND i.tenant_id = p_tenant
  WHERE r.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
$$;

CREATE OR REPLACE FUNCTION core.kpi_unpaid_jobs(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM field.jobs j
  LEFT JOIN accounting.invoices i ON i.id = j.invoice_id AND i.tenant_id = p_tenant
  WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND (j.invoice_id IS NULL OR i.status IN ('draft', 'sent', 'partial'))
$$;

-- Subscriptions -----------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_mrr(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(s.mrr), 0), 2) FROM billing.subscriptions s
  WHERE s.tenant_id = p_tenant AND s.status IN ('active', 'past_due')
$$;

CREATE OR REPLACE FUNCTION core.kpi_churn_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH base AS (
    SELECT s.ended_at FROM billing.subscriptions s
    WHERE s.tenant_id = p_tenant AND s.status <> 'trial' AND coalesce(s.activated_at, s.start_date::timestamptz) < now() - interval '30 days'
      AND (s.ended_at IS NULL OR s.ended_at >= now() - interval '30 days'))
  SELECT round(count(*) FILTER (WHERE ended_at IS NOT NULL) * 100.0 / nullif(count(*), 0), 1) FROM base
$$;

CREATE OR REPLACE FUNCTION core.kpi_renewals_due_30(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM billing.subscriptions s
  WHERE s.tenant_id = p_tenant AND s.status IN ('active', 'past_due', 'paused') AND s.end_date BETWEEN current_date AND current_date + 30
$$;

-- Stock -------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_stock_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(it.stock_value), 0), 2) FROM inventory.items it WHERE it.tenant_id = p_tenant
$$;

CREATE OR REPLACE FUNCTION core.kpi_stock_units(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT coalesce(sum(it.quantity) FILTER (WHERE it.quantity > 0), 0)::numeric FROM inventory.items it WHERE it.tenant_id = p_tenant
$$;

CREATE OR REPLACE FUNCTION core.kpi_near_expiry_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(l.quantity * it.avg_cost), 0), 2)
  FROM inventory.lots l JOIN inventory.items it ON it.id = l.item_id AND it.tenant_id = p_tenant
  WHERE l.tenant_id = p_tenant AND l.quantity > 0 AND l.expiry_date IS NOT NULL AND l.expiry_date <= current_date + 30
$$;

CREATE OR REPLACE FUNCTION core.kpi_stock_outs(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM inventory.items it
  WHERE it.tenant_id = p_tenant AND it.quantity <= 0
    AND EXISTS (SELECT 1 FROM inventory.movements m WHERE m.tenant_id = p_tenant AND m.item_id = it.id AND m.change <> 0)
$$;

CREATE OR REPLACE FUNCTION core.kpi_below_reorder(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM inventory.items it
  WHERE it.tenant_id = p_tenant AND coalesce(it.reorder_level, 0) > 0 AND it.quantity <= it.reorder_level
$$;

CREATE OR REPLACE FUNCTION core.kpi_slow_movers(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM inventory.items it
  WHERE it.tenant_id = p_tenant AND it.quantity > 0 AND it.created_at < now() - interval '90 days'
    AND NOT EXISTS (SELECT 1 FROM inventory.movements m WHERE m.tenant_id = p_tenant AND m.item_id = it.id AND m.change < 0
      AND m.created_at > now() - interval '90 days')
$$;

CREATE OR REPLACE FUNCTION core.kpi_stock_turnover(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(
    (SELECT -coalesce(sum(m.cost), 0) FROM inventory.movements m
      WHERE m.tenant_id = p_tenant AND m.invoice_id IS NOT NULL AND m.created_at > now() - interval '365 days')
    / nullif((SELECT sum(it.stock_value) FROM inventory.items it WHERE it.tenant_id = p_tenant), 0), 1)
$$;

CREATE OR REPLACE FUNCTION core.kpi_stock_age_days(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(it.stock_value * (current_date - coalesce(r.last_in, it.created_at)::date)) / nullif(sum(it.stock_value), 0), 0)
  FROM inventory.items it
  LEFT JOIN LATERAL (SELECT max(m.created_at) AS last_in FROM inventory.movements m
    WHERE m.tenant_id = p_tenant AND m.item_id = it.id AND m.change > 0) r ON true
  WHERE it.tenant_id = p_tenant AND it.quantity > 0 AND it.stock_value > 0
$$;

-- Time and projects -------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_unbilled_hours(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(t.hours), 0), 1) FROM projects.time_entries t
  WHERE t.tenant_id = p_tenant AND t.billable AND t.invoice_id IS NULL AND t.status IN ('submitted', 'approved')
$$;

CREATE OR REPLACE FUNCTION core.kpi_unbilled_value(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(coalesce(sum(t.hours * coalesce(t.rate, p.hourly_rate, 0)), 0), 2)
  FROM projects.time_entries t LEFT JOIN projects.projects p ON p.id = t.project_id AND p.tenant_id = p_tenant
  WHERE t.tenant_id = p_tenant AND t.billable AND t.invoice_id IS NULL AND t.status IN ('submitted', 'approved')
$$;

CREATE OR REPLACE FUNCTION core.kpi_billable_utilisation_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(sum(t.hours) FILTER (WHERE t.billable) * 100 / nullif(sum(t.hours), 0), 1)
  FROM projects.time_entries t
  WHERE t.tenant_id = p_tenant AND t.status <> 'rejected' AND t.entry_date > current_date - 30
$$;

CREATE OR REPLACE FUNCTION core.kpi_budget_used_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH p AS (
    SELECT pr.id, pr.budget_amount, pr.hourly_rate FROM projects.projects pr
    WHERE pr.tenant_id = p_tenant AND pr.status IN ('active', 'on_hold') AND coalesce(pr.budget_amount, 0) > 0)
  SELECT round(
    (SELECT coalesce(sum(t.hours * coalesce(t.rate, p.hourly_rate, 0)), 0) FROM projects.time_entries t JOIN p ON p.id = t.project_id
      WHERE t.tenant_id = p_tenant AND t.status <> 'rejected') * 100
    / nullif((SELECT sum(budget_amount) FROM p), 0), 1)
$$;

CREATE OR REPLACE FUNCTION core.kpi_budget_remaining(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH p AS (
    SELECT pr.id, pr.budget_amount, pr.hourly_rate FROM projects.projects pr
    WHERE pr.tenant_id = p_tenant AND pr.status IN ('active', 'on_hold') AND coalesce(pr.budget_amount, 0) > 0)
  SELECT CASE WHEN EXISTS (SELECT 1 FROM p) THEN round(
    (SELECT sum(budget_amount) FROM p)
    - (SELECT coalesce(sum(t.hours * coalesce(t.rate, p.hourly_rate, 0)), 0) FROM projects.time_entries t JOIN p ON p.id = t.project_id
        WHERE t.tenant_id = p_tenant AND t.status <> 'rejected'), 2) END
$$;

CREATE OR REPLACE FUNCTION core.kpi_active_projects(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.status = 'active'
$$;

-- Field jobs --------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_jobs_late(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM field.jobs j
  WHERE j.tenant_id = p_tenant AND j.status NOT IN ('completed', 'cancelled') AND coalesce(j.scheduled_end, j.window_end) < now()
$$;

CREATE OR REPLACE FUNCTION core.kpi_jobs_on_time_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*) FILTER (WHERE j.completed_at <= coalesce(j.scheduled_end, j.window_end)) * 100.0 / nullif(count(*), 0), 1)
  FROM field.jobs j
  WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND j.completed_at > now() - interval '90 days'
    AND coalesce(j.scheduled_end, j.window_end) IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION core.kpi_order_lead_days(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(avg(extract(epoch FROM o.shipped_at - o.created_at) / 86400)::numeric, 1)
  FROM commerce.orders o
  WHERE o.tenant_id = p_tenant AND o.shipped_at IS NOT NULL AND o.shipped_at > now() - interval '90 days'
$$;

-- Bookings ----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_no_show_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*) FILTER (WHERE b.attendance = 'no_show') * 100.0 / nullif(count(*) FILTER (WHERE b.attendance IS NOT NULL), 0), 1)
  FROM scheduler.bookings b
  WHERE b.tenant_id = p_tenant AND b.cancelled_at IS NULL AND b.starts_at > now() - interval '90 days' AND b.starts_at <= now()
$$;

-- Booked minutes against the bookable staff's working hours, last 30 days.
CREATE OR REPLACE FUNCTION core.kpi_booked_time_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH avail AS (
    SELECT coalesce(sum(extract(epoch FROM h.end_time - h.start_time) / 60
      * (SELECT count(*) FROM generate_series(current_date - 30, current_date - 1, interval '1 day') d WHERE extract(dow FROM d) = h.weekday)), 0) AS minutes
    FROM scheduler.hours h JOIN scheduler.staff s ON s.user_id = h.user_id AND s.tenant_id = p_tenant AND s.is_bookable
    WHERE h.tenant_id = p_tenant),
  booked AS (
    SELECT coalesce(sum(extract(epoch FROM b.ends_at - b.starts_at) / 60), 0) AS minutes FROM scheduler.bookings b
    WHERE b.tenant_id = p_tenant AND b.cancelled_at IS NULL AND b.starts_at >= current_date - 30 AND b.starts_at < current_date)
  SELECT round((SELECT minutes FROM booked) * 100 / nullif((SELECT minutes FROM avail), 0), 1)
$$;

-- Property ----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.kpi_units_let_pct(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT round(count(*) FILTER (WHERE EXISTS (SELECT 1 FROM accounting.rental_leases l WHERE l.tenant_id = p_tenant AND l.unit_id = u.id
      AND l.status = 'active' AND l.start_date <= current_date AND (l.end_date IS NULL OR l.end_date >= current_date))) * 100.0
    / nullif(count(*), 0), 1)
  FROM accounting.rental_units u
  WHERE u.tenant_id = p_tenant AND u.sale_price IS NULL
$$;

CREATE OR REPLACE FUNCTION core.kpi_leases_ending_60(p_tenant uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT count(*)::numeric FROM accounting.rental_leases l
  WHERE l.tenant_id = p_tenant AND l.status = 'active' AND l.end_date BETWEEN current_date AND current_date + 60
$$;

DO $$
DECLARE f text;
BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'core' AND p.proname LIKE 'kpi\_%' AND p.proname <> 'kpi_run' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

-- Registry ----------------------------------------------------------------------------------------
INSERT INTO core.kpi_measures (key, label, unit, period, fn, higher_is_better, description) VALUES
 ('sales_per_day', 'Sales per day', 'money', 'Daily average, last 30 days', 'kpi_sales_per_day', true, 'Invoiced sales before tax over the last 30 days, divided by 30.'),
 ('sales_today', 'Sales today', 'money', 'Today', 'kpi_sales_today', true, 'Invoiced sales before tax dated today.'),
 ('gross_margin_pct', 'Gross margin', 'percent', 'Last 30 days', 'kpi_gross_margin_pct', true, 'Invoiced sales before tax minus the stock cost those invoices took out, as a share of sales.'),
 ('average_sale', 'Average sale', 'money', 'Last 30 days', 'kpi_average_sale', true, 'Average invoice before tax over the last 30 days.'),
 ('average_job_value', 'Average job value', 'money', 'Last 90 days', 'kpi_average_job_value', true, 'Average invoice before tax for completed field jobs invoiced in the last 90 days.'),
 ('average_booking_value', 'Average booking', 'money', 'Last 90 days', 'kpi_average_booking_value', true, 'Average value of bookings held in the last 90 days: the invoice before tax, or the service price when not invoiced.'),
 ('shop_sales', 'Shop sales', 'money', 'Last 30 days', 'kpi_shop_sales', true, 'Paid shop and register orders in the last 30 days, less refunds.'),
 ('orders_per_day', 'Orders per day', 'number', 'Daily average, last 30 days', 'kpi_orders_per_day', true, 'Shop and register orders that were not cancelled in the last 30 days, divided by 30.'),
 ('return_rate_pct', 'Return rate', 'percent', 'Last 90 days', 'kpi_return_rate_pct', false, 'Refunds in the last 90 days as a share of paid order value in the same period.'),
 ('repeat_customers_pct', 'Repeat customers', 'percent', 'Last 12 months', 'kpi_repeat_customers_pct', true, 'Share of invoiced customers in the last 12 months who were invoiced more than once.'),
 ('open_receivables', 'Owed to you', 'money', 'Right now', 'kpi_open_receivables', false, 'Unpaid balance on all sent and part-paid invoices.'),
 ('overdue_receivables', 'Overdue', 'money', 'Right now', 'kpi_overdue_receivables', false, 'Unpaid balance on sent and part-paid invoices past their due date.'),
 ('receivables_over_60', 'More than 60 days overdue', 'money', 'Right now', 'kpi_receivables_over_60', false, 'Unpaid balance on invoices more than 60 days past their due date.'),
 ('collections_due_30', 'Due in the next 30 days', 'money', 'Next 30 days', 'kpi_collections_due_30', true, 'Unpaid balance on invoices falling due in the next 30 days.'),
 ('dso_days', 'Days to collect', 'days', 'Last 90 days', 'kpi_dso_days', false, 'What customers owe now divided by average daily invoicing over the last 90 days.'),
 ('collection_rate_pct', 'Collection rate', 'percent', 'Last 90 days', 'kpi_collection_rate_pct', true, 'Customer payments received in the last 90 days as a share of what was invoiced in the same period.'),
 ('write_offs', 'Written off', 'money', 'Last 12 months', 'kpi_write_offs', false, 'Invoice balances written off as bad debt in the last 12 months.'),
 ('deposits_held', 'Deposits held', 'money', 'Right now', 'kpi_deposits_held', true, 'Money already received on invoices that are only part paid.'),
 ('rent_arrears', 'Rent in arrears', 'money', 'Right now', 'kpi_rent_arrears', false, 'Unpaid balance on rent invoices past their due date.'),
 ('unpaid_jobs', 'Unpaid jobs', 'count', 'Right now', 'kpi_unpaid_jobs', false, 'Completed field jobs not invoiced yet or with the invoice still unpaid.'),
 ('mrr', 'Monthly recurring revenue', 'money', 'Right now', 'kpi_mrr', true, 'Monthly value of active and past-due subscriptions.'),
 ('churn_pct', 'Churn', 'percent', 'Last 30 days', 'kpi_churn_pct', false, 'Subscriptions that ended in the last 30 days as a share of those running 30 days ago.'),
 ('renewals_due_30', 'Renewals due', 'count', 'Next 30 days', 'kpi_renewals_due_30', null, 'Running subscriptions with an end date in the next 30 days.'),
 ('stock_value', 'Stock value', 'money', 'Right now', 'kpi_stock_value', null, 'Value of stock on hand at average cost.'),
 ('stock_units', 'Units in stock', 'count', 'Right now', 'kpi_stock_units', null, 'Units on hand across all items.'),
 ('near_expiry_value', 'Near-expiry value', 'money', 'Next 30 days', 'kpi_near_expiry_value', false, 'Cost value of lots that are expired or expire in the next 30 days.'),
 ('stock_outs', 'Out of stock', 'count', 'Right now', 'kpi_stock_outs', false, 'Stocked items with nothing left on hand.'),
 ('below_reorder', 'Below reorder level', 'count', 'Right now', 'kpi_below_reorder', false, 'Items at or below their reorder level.'),
 ('slow_movers', 'Slow movers', 'count', 'Last 90 days', 'kpi_slow_movers', false, 'Items in stock that have not gone out in the last 90 days.'),
 ('stock_turnover', 'Stock turnover', 'number', 'Last 12 months', 'kpi_stock_turnover', true, 'Cost of stock sold in the last 12 months divided by the stock value now (times a year).'),
 ('stock_age_days', 'Stock age', 'days', 'Right now', 'kpi_stock_age_days', false, 'Average days since stock last came in, weighted by value.'),
 ('unbilled_hours', 'Unbilled time', 'hours', 'Right now', 'kpi_unbilled_hours', false, 'Billable hours submitted or approved but not invoiced yet.'),
 ('unbilled_value', 'Unbilled work', 'money', 'Right now', 'kpi_unbilled_value', false, 'Billable time submitted or approved but not invoiced yet, at its rate.'),
 ('billable_utilisation_pct', 'Utilisation', 'percent', 'Last 30 days', 'kpi_billable_utilisation_pct', true, 'Billable hours as a share of all hours logged in the last 30 days.'),
 ('budget_used_pct', 'Budget used', 'percent', 'Right now', 'kpi_budget_used_pct', null, 'Time logged at its rate on running projects with a budget, as a share of those budgets.'),
 ('budget_remaining', 'Budget left', 'money', 'Right now', 'kpi_budget_remaining', null, 'Budget on running projects minus time logged against them at its rate.'),
 ('active_projects', 'Active projects', 'count', 'Right now', 'kpi_active_projects', null, 'Projects marked active.'),
 ('jobs_late', 'Jobs late', 'count', 'Right now', 'kpi_jobs_late', false, 'Open field jobs past their scheduled end.'),
 ('jobs_on_time_pct', 'Jobs on time', 'percent', 'Last 90 days', 'kpi_jobs_on_time_pct', true, 'Field jobs completed by their scheduled end, of those completed in the last 90 days.'),
 ('order_lead_days', 'Order to dispatch', 'days', 'Last 90 days', 'kpi_order_lead_days', false, 'Average days from order to shipping for orders shipped in the last 90 days.'),
 ('no_show_pct', 'No-shows', 'percent', 'Last 90 days', 'kpi_no_show_pct', false, 'Bookings marked no-show, of those marked attended or no-show in the last 90 days.'),
 ('booked_time_pct', 'Booked time', 'percent', 'Last 30 days', 'kpi_booked_time_pct', true, 'Booked minutes as a share of bookable staff working hours over the last 30 days.'),
 ('units_let_pct', 'Units let', 'percent', 'Right now', 'kpi_units_let_pct', true, 'Rental units with an active lease today, of all rental units.'),
 ('leases_ending_60', 'Leases ending', 'count', 'Next 60 days', 'kpi_leases_ending_60', null, 'Active leases that end in the next 60 days.')
ON CONFLICT (key) DO UPDATE SET label = EXCLUDED.label, unit = EXCLUDED.unit, period = EXCLUDED.period, fn = EXCLUDED.fn,
  higher_is_better = EXCLUDED.higher_is_better, description = EXCLUDED.description;

INSERT INTO core.kpi_label_map (label_key, pack, measure, note) VALUES
 ('sales per day', '', 'sales_per_day', NULL),
 ('sales today', '', 'sales_today', NULL),
 ('gross margin %', '', 'gross_margin_pct', NULL),
 ('margin %', '', 'gross_margin_pct', NULL),
 ('average basket', '', 'average_sale', NULL),
 ('basket size', '', 'average_sale', NULL),
 ('average bill', '', 'average_sale', NULL),
 ('average sale', '', 'average_sale', NULL),
 ('average ticket', '', 'average_sale', NULL),
 ('average order', '', 'average_sale', NULL),
 ('average job value', '', 'average_job_value', NULL),
 ('average booking', '', 'average_booking_value', NULL),
 ('product sales', '', 'shop_sales', NULL),
 ('shop sales', '', 'shop_sales', NULL),
 ('orders per day', '', 'orders_per_day', NULL),
 ('return rate', '', 'return_rate_pct', NULL),
 ('repeat customers', '', 'repeat_customers_pct', NULL),
 ('unpaid invoices', '', 'open_receivables', NULL),
 ('trade credit outstanding', '', 'open_receivables', NULL),
 ('overdue invoices', '', 'overdue_receivables', NULL),
 ('fees overdue', '', 'overdue_receivables', NULL),
 ('overdue fees', '', 'overdue_receivables', NULL),
 ('credit at risk', '', 'receivables_over_60', NULL),
 ('collections due', '', 'collections_due_30', NULL),
 ('days to collect (dso)', '', 'dso_days', NULL),
 ('debtor days', '', 'dso_days', NULL),
 ('collection rate', '', 'collection_rate_pct', NULL),
 ('collection rate %', '', 'collection_rate_pct', NULL),
 ('write-offs', '', 'write_offs', NULL),
 ('deposits held', '', 'deposits_held', NULL),
 ('rent in arrears', '', 'rent_arrears', NULL),
 ('unpaid jobs', '', 'unpaid_jobs', NULL),
 ('monthly recurring revenue', '', 'mrr', NULL),
 ('churn %', '', 'churn_pct', NULL),
 ('renewals due', '', 'renewals_due_30', NULL),
 ('stock value', '', 'stock_value', NULL),
 ('money in stock', '', 'stock_value', NULL),
 ('stock in warehouse', '', 'stock_value', NULL),
 ('parts in stock', '', 'stock_units', NULL),
 ('near-expiry value', '', 'near_expiry_value', NULL),
 ('near-expiry stock', '', 'near_expiry_value', NULL),
 ('stock near expiry', '', 'near_expiry_value', NULL),
 ('stock-outs', '', 'stock_outs', NULL),
 ('supplies below reorder', '', 'below_reorder', NULL),
 ('slow movers', '', 'slow_movers', NULL),
 ('stock turnover', '', 'stock_turnover', NULL),
 ('stock age', '', 'stock_age_days', NULL),
 ('unbilled time', '', 'unbilled_hours', NULL),
 ('unbilled work', '', 'unbilled_value', NULL),
 ('work in progress', '', 'unbilled_value', NULL),
 ('utilisation %', '', 'billable_utilisation_pct', NULL),
 ('budget versus actual', '', 'budget_used_pct', NULL),
 ('cost to complete', '', 'budget_remaining', NULL),
 ('jobs late', '', 'jobs_late', NULL),
 ('overdue jobs', '', 'jobs_late', NULL),
 ('on-time delivery', '', 'jobs_on_time_pct', NULL),
 ('lead time', '', 'order_lead_days', NULL),
 ('no-show %', '', 'no_show_pct', NULL),
 ('chair use %', '', 'booked_time_pct', NULL),
 ('occupancy %', '', 'units_let_pct', NULL),
 ('project margin', '', NULL, 'Project costs other than time are not linked to projects yet, so a true margin can''t be worked out.')
ON CONFLICT (label_key, pack) DO UPDATE SET measure = EXCLUDED.measure, note = EXCLUDED.note;
