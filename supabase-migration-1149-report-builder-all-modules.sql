-- 1149: the Analytics report builder reaches the other modules. It had 6 data sets (invoices, deals, leads,
-- bookings, stock items, chats). This adds bills, purchase orders, general ledger lines, card charges, expense claims,
-- people, leave, stock movements, time entries, support tickets and manufacturing work orders.
-- Each new data set names the permission needed to see it ("perm"); run_report checks it through the Access Brain,
-- so someone without accounting.view can't report on the ledger. Pay amounts are deliberately not offered.

CREATE OR REPLACE FUNCTION analytics.report_def_more(p_dataset text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE p_dataset
  WHEN 'bills' THEN $j${
    "label": "Bills", "module": "Accounting", "perm": "accounting.view",
    "from": "accounting.bills x LEFT JOIN accounting.vendors v ON v.id = x.vendor_id",
    "dates": [{"key": "bill_date", "label": "Bill date", "expr": "x.bill_date"}, {"key": "due_date", "label": "Due date", "expr": "x.due_date"}],
    "groups": [
      {"key": "vendor", "label": "Supplier", "expr": "coalesce(v.name, 'No supplier')"},
      {"key": "status", "label": "Status", "expr": "x.status"},
      {"key": "currency", "label": "Currency", "expr": "x.currency"}],
    "measures": [
      {"key": "count", "label": "Number of bills", "expr": "1", "agg": "sum"},
      {"key": "total", "label": "Total with tax", "expr": "coalesce(x.base_amount, round(x.amount * coalesce(x.exchange_rate, 1), 2))", "agg": "sum", "money": true},
      {"key": "outstanding", "label": "Still to pay", "expr": "greatest(coalesce(x.base_amount, round(x.amount * coalesce(x.exchange_rate, 1), 2)) - coalesce(x.base_settled, 0), 0)", "agg": "sum", "money": true},
      {"key": "average", "label": "Average bill", "expr": "coalesce(x.base_amount, round(x.amount * coalesce(x.exchange_rate, 1), 2))", "agg": "avg", "money": true}],
    "filters": [
      {"key": "unpaid", "label": "Not fully paid", "where": "x.status NOT IN ('paid', 'void', 'draft')"},
      {"key": "paid", "label": "Paid", "where": "x.status = 'paid'"},
      {"key": "overdue", "label": "Overdue", "where": "x.status NOT IN ('paid', 'void', 'draft') AND x.due_date < current_date"}]
  }$j$::jsonb
  WHEN 'purchase_orders' THEN $j${
    "label": "Purchase orders", "module": "Accounting", "perm": "accounting.view",
    "from": "accounting.purchase_orders x LEFT JOIN accounting.vendors v ON v.id = x.vendor_id",
    "dates": [{"key": "order_date", "label": "Order date", "expr": "x.order_date"}, {"key": "expected_date", "label": "Expected", "expr": "x.expected_date"}],
    "groups": [
      {"key": "vendor", "label": "Supplier", "expr": "coalesce(v.name, 'No supplier')"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "count", "label": "Number of orders", "expr": "1", "agg": "sum"},
      {"key": "value", "label": "Order value", "expr": "round(coalesce(x.amount, 0) * coalesce(x.exchange_rate, 1), 2)", "agg": "sum", "money": true}],
    "filters": [{"key": "late", "label": "Late from the supplier", "where": "x.expected_date < current_date AND x.status IN ('pending', 'approved')"}]
  }$j$::jsonb
  WHEN 'ledger' THEN $j${
    "label": "General ledger lines", "module": "Accounting", "perm": "accounting.view",
    "from": "accounting.journal_lines x JOIN accounting.journal_entries e ON e.id = x.entry_id JOIN accounting.accounts a ON a.id = x.account_id",
    "dates": [{"key": "entry_date", "label": "Entry date", "expr": "e.entry_date"}],
    "groups": [
      {"key": "account", "label": "Account", "expr": "a.code || ' ' || a.name"},
      {"key": "type", "label": "Account type", "expr": "initcap(a.type)"},
      {"key": "source", "label": "Came from", "expr": "coalesce(replace(e.source_type, '_', ' '), 'Manual journal')"}],
    "measures": [
      {"key": "net", "label": "Debits minus credits", "expr": "coalesce(x.debit, 0) - coalesce(x.credit, 0)", "agg": "sum", "money": true},
      {"key": "debit", "label": "Debits", "expr": "coalesce(x.debit, 0)", "agg": "sum", "money": true},
      {"key": "credit", "label": "Credits", "expr": "coalesce(x.credit, 0)", "agg": "sum", "money": true},
      {"key": "count", "label": "Number of lines", "expr": "1", "agg": "sum"}],
    "filters": [
      {"key": "expense", "label": "Expense accounts", "where": "a.type = 'expense'"},
      {"key": "revenue", "label": "Revenue accounts", "where": "a.type IN ('revenue', 'income')"},
      {"key": "manual", "label": "Manual journals only", "where": "e.source_type IS NULL"}]
  }$j$::jsonb
  WHEN 'card_charges' THEN $j${
    "label": "Card charges", "module": "Spend", "perm": "spend.view",
    "from": "spend.card_transactions x JOIN spend.cards cd ON cd.id = x.card_id LEFT JOIN hr.expense_categories c ON c.id = x.category_id",
    "dates": [{"key": "txn_date", "label": "Charge date", "expr": "x.txn_date"}],
    "groups": [
      {"key": "category", "label": "Category", "expr": "coalesce(c.name, 'Not categorised')"},
      {"key": "card", "label": "Card", "expr": "cd.name || coalesce(' ••' || cd.last4, '')"},
      {"key": "merchant", "label": "Merchant", "expr": "x.merchant"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "amount", "label": "Amount", "expr": "x.amount", "agg": "sum", "money": true},
      {"key": "count", "label": "Number of charges", "expr": "1", "agg": "sum"},
      {"key": "average", "label": "Average charge", "expr": "x.amount", "agg": "avg", "money": true}],
    "filters": [
      {"key": "open", "label": "Waiting to post", "where": "x.status = 'open'"},
      {"key": "posted", "label": "Posted", "where": "x.status = 'posted'"},
      {"key": "no_receipt", "label": "No receipt", "where": "NOT EXISTS (SELECT 1 FROM spend.receipts r WHERE r.txn_id = x.id)"}]
  }$j$::jsonb
  WHEN 'expense_claims' THEN $j${
    "label": "Expense claims", "module": "HR", "perm": "hr.view",
    "from": "hr.expense_claims x LEFT JOIN hr.employees p ON p.id = x.employee_id LEFT JOIN hr.departments d ON d.id = p.department_id LEFT JOIN hr.expense_categories c ON c.id = x.category_id",
    "dates": [{"key": "expense_date", "label": "Spent on", "expr": "x.expense_date"}, {"key": "paid_on", "label": "Paid back on", "expr": "x.paid_on"}],
    "groups": [
      {"key": "category", "label": "Category", "expr": "coalesce(c.name, 'No category')"},
      {"key": "person", "label": "Person", "expr": "coalesce(p.first_name || ' ' || p.last_name, 'Unknown')"},
      {"key": "department", "label": "Department", "expr": "coalesce(d.name, 'No department')"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "amount", "label": "Amount", "expr": "x.amount", "agg": "sum", "money": true},
      {"key": "count", "label": "Number of claims", "expr": "1", "agg": "sum"}],
    "filters": [
      {"key": "waiting", "label": "Waiting for a decision", "where": "x.status = 'submitted'"},
      {"key": "approved", "label": "Approved or paid", "where": "x.status IN ('approved', 'paid')"}]
  }$j$::jsonb
  WHEN 'people' THEN $j${
    "label": "People", "module": "HR", "perm": "hr.view",
    "from": "hr.employees x LEFT JOIN hr.departments d ON d.id = x.department_id",
    "dates": [{"key": "none", "label": "Any time", "expr": null}, {"key": "start_date", "label": "Started", "expr": "x.start_date"}, {"key": "end_date", "label": "Left", "expr": "x.end_date"}],
    "groups": [
      {"key": "department", "label": "Department", "expr": "coalesce(d.name, 'No department')"},
      {"key": "type", "label": "Employment type", "expr": "x.employment_type"},
      {"key": "title", "label": "Job title", "expr": "x.job_title"},
      {"key": "location", "label": "Work location", "expr": "x.work_location"}],
    "measures": [{"key": "count", "label": "Number of people", "expr": "1", "agg": "sum"}],
    "filters": [
      {"key": "current", "label": "Still working here", "where": "x.end_date IS NULL OR x.end_date >= current_date"},
      {"key": "left", "label": "Left", "where": "x.end_date < current_date"}]
  }$j$::jsonb
  WHEN 'leave' THEN $j${
    "label": "Leave", "module": "HR", "perm": "hr.view",
    "from": "hr.leave_requests x LEFT JOIN hr.employees p ON p.id = x.employee_id LEFT JOIN hr.departments d ON d.id = p.department_id LEFT JOIN hr.leave_types t ON t.id = x.leave_type_id",
    "dates": [{"key": "start_date", "label": "Leave starts", "expr": "x.start_date"}],
    "groups": [
      {"key": "type", "label": "Leave type", "expr": "coalesce(t.name, 'Leave')"},
      {"key": "person", "label": "Person", "expr": "coalesce(p.first_name || ' ' || p.last_name, 'Unknown')"},
      {"key": "department", "label": "Department", "expr": "coalesce(d.name, 'No department')"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "days", "label": "Days", "expr": "coalesce(x.days, 0)", "agg": "sum"},
      {"key": "count", "label": "Number of requests", "expr": "1", "agg": "sum"}],
    "filters": [{"key": "approved", "label": "Approved", "where": "x.status = 'approved'"}, {"key": "pending", "label": "Waiting", "where": "x.status = 'pending'"}]
  }$j$::jsonb
  WHEN 'stock_moves' THEN $j${
    "label": "Stock movements", "module": "Inventory", "perm": "inventory.view",
    "from": "inventory.movements x JOIN inventory.items i ON i.id = x.item_id",
    "dates": [{"key": "created_at", "label": "Moved", "expr": "x.created_at"}],
    "groups": [
      {"key": "item", "label": "Item", "expr": "i.name"},
      {"key": "reason", "label": "Reason", "expr": "x.reason"},
      {"key": "direction", "label": "In or out", "expr": "CASE WHEN x.change > 0 THEN 'In' ELSE 'Out' END"}],
    "measures": [
      {"key": "units_out", "label": "Units out", "expr": "greatest(-x.change, 0)", "agg": "sum"},
      {"key": "units_in", "label": "Units in", "expr": "greatest(x.change, 0)", "agg": "sum"},
      {"key": "net", "label": "Net change in units", "expr": "x.change", "agg": "sum"},
      {"key": "cost", "label": "Cost", "expr": "abs(coalesce(x.cost, 0))", "agg": "sum", "money": true}],
    "filters": [{"key": "sales", "label": "Sold on invoices", "where": "x.invoice_id IS NOT NULL"}, {"key": "bought", "label": "Bought on bills", "where": "x.bill_id IS NOT NULL"}]
  }$j$::jsonb
  WHEN 'time' THEN $j${
    "label": "Time entries", "module": "Projects", "perm": "projects.view",
    "from": "projects.time_entries x JOIN projects.projects pr ON pr.id = x.project_id LEFT JOIN auth.users u ON u.id = x.user_id",
    "dates": [{"key": "entry_date", "label": "Worked on", "expr": "x.entry_date"}],
    "groups": [
      {"key": "project", "label": "Project", "expr": "pr.name"},
      {"key": "person", "label": "Person", "expr": "coalesce(u.email, 'Unknown')"},
      {"key": "billable", "label": "Billable or not", "expr": "CASE WHEN x.billable THEN 'Billable' ELSE 'Not billable' END"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "hours", "label": "Hours", "expr": "coalesce(x.hours, 0)", "agg": "sum"},
      {"key": "value", "label": "Billable value", "expr": "CASE WHEN x.billable THEN coalesce(x.hours, 0) * coalesce(x.rate, pr.hourly_rate, 0) ELSE 0 END", "agg": "sum", "money": true}],
    "filters": [{"key": "billable", "label": "Billable", "where": "x.billable"}, {"key": "unbilled", "label": "Billable, not invoiced yet", "where": "x.billable AND x.invoice_id IS NULL"}]
  }$j$::jsonb
  WHEN 'tickets' THEN $j${
    "label": "Support tickets", "module": "Help desk", "perm": "chat.view",
    "from": "chat.tickets x LEFT JOIN auth.users u ON u.id = x.assigned_to",
    "dates": [{"key": "created_at", "label": "Opened", "expr": "x.created_at"}, {"key": "solved_at", "label": "Solved", "expr": "x.solved_at"}],
    "groups": [
      {"key": "status", "label": "Status", "expr": "x.status"},
      {"key": "priority", "label": "Priority", "expr": "x.priority"},
      {"key": "channel", "label": "Channel", "expr": "x.channel"},
      {"key": "type", "label": "Type", "expr": "x.type"},
      {"key": "assigned", "label": "Assigned to", "expr": "coalesce(u.email, 'Nobody')"}],
    "measures": [
      {"key": "count", "label": "Number of tickets", "expr": "1", "agg": "sum"},
      {"key": "hours_to_solve", "label": "Average hours to solve", "expr": "CASE WHEN x.solved_at IS NOT NULL THEN round(extract(epoch FROM x.solved_at - x.created_at) / 3600.0, 1) END", "agg": "avg"},
      {"key": "csat", "label": "Average satisfaction (1-5)", "expr": "x.csat_rating", "agg": "avg"}],
    "filters": [
      {"key": "open", "label": "Not solved yet", "where": "x.solved_at IS NULL AND x.closed_at IS NULL"},
      {"key": "breached", "label": "First reply was late", "where": "x.first_response_due_at < coalesce(x.first_responded_at, now())"}]
  }$j$::jsonb
  WHEN 'work_orders' THEN $j${
    "label": "Work orders", "module": "Manufacturing", "perm": "manufacturing.view",
    "from": "mfg.work_orders x JOIN mfg.orders o ON o.id = x.order_id LEFT JOIN mfg.work_centres w ON w.id = x.work_centre_id",
    "dates": [{"key": "none", "label": "Any time", "expr": null}, {"key": "finished_at", "label": "Finished", "expr": "x.finished_at"}],
    "groups": [
      {"key": "centre", "label": "Work centre", "expr": "coalesce(w.name, 'No work centre')"},
      {"key": "step", "label": "Step", "expr": "x.name"},
      {"key": "status", "label": "Status", "expr": "x.status"}],
    "measures": [
      {"key": "planned", "label": "Planned minutes", "expr": "coalesce(x.planned_minutes, 0)", "agg": "sum"},
      {"key": "actual", "label": "Minutes worked", "expr": "coalesce(x.charged_minutes, 0)", "agg": "sum"},
      {"key": "over", "label": "Minutes over plan", "expr": "coalesce(x.charged_minutes, 0) - coalesce(x.planned_minutes, 0)", "agg": "sum"},
      {"key": "count", "label": "Number of work orders", "expr": "1", "agg": "sum"}],
    "filters": [{"key": "done", "label": "Finished", "where": "x.finished_at IS NOT NULL"}]
  }$j$::jsonb
  END;
$function$;

-- The original six stay as they were, under a new name; report_def now looks in both
DO $$ BEGIN
  IF to_regprocedure('analytics.report_def_original(text)') IS NULL THEN
    ALTER FUNCTION analytics.report_def(text) RENAME TO report_def_original;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION analytics.report_def(p_dataset text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT coalesce(analytics.report_def_original(p_dataset), analytics.report_def_more(p_dataset));
$function$;

CREATE OR REPLACE FUNCTION analytics.report_datasets()
 RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$ SELECT ARRAY['invoices', 'bills', 'purchase_orders', 'ledger', 'deals', 'leads', 'bookings', 'items', 'stock_moves',
  'card_charges', 'expense_claims', 'people', 'leave', 'time', 'tickets', 'chats', 'work_orders'] $function$;

-- The options now say which module each data set belongs to
CREATE OR REPLACE FUNCTION analytics.report_options()
 RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT json_agg(json_build_object(
    'key', d.name,
    'label', def->>'label',
    'module', coalesce(def->>'module', CASE d.name WHEN 'invoices' THEN 'Accounting' WHEN 'deals' THEN 'CRM' WHEN 'leads' THEN 'CRM'
      WHEN 'bookings' THEN 'Scheduler' WHEN 'items' THEN 'Inventory' WHEN 'chats' THEN 'Chat' END),
    'dates', (SELECT jsonb_agg(e - 'expr' ORDER BY n) FROM jsonb_array_elements(def->'dates') WITH ORDINALITY AS a(e, n)),
    'groups', (SELECT jsonb_agg(e - 'expr' ORDER BY n) FROM jsonb_array_elements(def->'groups') WITH ORDINALITY AS a(e, n)),
    'measures', (SELECT jsonb_agg(e - 'expr' ORDER BY n) FROM jsonb_array_elements(def->'measures') WITH ORDINALITY AS a(e, n)),
    'filters', (SELECT jsonb_agg(e - 'where' ORDER BY n) FROM jsonb_array_elements(def->'filters') WITH ORDINALITY AS a(e, n))
  ) ORDER BY d.n)
  FROM unnest(analytics.report_datasets()) WITH ORDINALITY AS d(name, n),
    LATERAL (SELECT analytics.report_def(d.name) AS def) x;
$function$;

-- run_report: check the data set's permission before running it
DO $$
DECLARE def text := pg_get_functiondef('analytics.run_report(uuid,jsonb)'::regprocedure);
BEGIN
  IF position('perm_needed' in def) = 0 THEN
    def := replace(def, 'parts := analytics.report_parts(p_spec);',
      'parts := analytics.report_parts(p_spec);
  -- perm_needed: data sets outside the original six need their module''s view permission
  IF parts->''def''->>''perm'' IS NOT NULL AND NOT coalesce((access.decide(p_tenant, auth.uid(), parts->''def''->>''perm'')->>''allowed'')::boolean, false) THEN
    RAISE EXCEPTION ''You don’t have access to report on %'', lower(parts->''def''->>''label'') USING ERRCODE = ''42501'';
  END IF;');
    IF position('perm_needed' in def) = 0 THEN RAISE EXCEPTION 'run_report changed; check it by hand'; END IF;
    EXECUTE def;
  END IF;
END $$;
REVOKE ALL ON FUNCTION analytics.report_def_more(text) FROM PUBLIC, anon;
