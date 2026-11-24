-- 933: Report libraries by role (CEO, CFO, COO, Sales, People) + 11 new decision reports
--
-- intelligence.report_roles maps report keys (LIKE patterns) to the roles they serve; analytics.ceo_reports adds
-- 'roles' to every entry and 'role_counts' to the result, so the library can show one role's set.
-- New CFO reports: cash_13w (13-week cash forecast), working_capital, tax_by_month, cost_centers, collections.
-- New COO reports: fulfilment, production, field_service, support_sla, supplier_delivery, bookings_use.
-- All from existing tables, each with its own rule-based insights. No AI.

create table if not exists intelligence.report_roles (
  pattern text primary key,
  roles text[] not null
);
alter table intelligence.report_roles enable row level security;
delete from intelligence.report_roles where true;
insert into intelligence.report_roles(pattern, roles) values
  ('book_quality', '{CEO,CFO}'), ('trade', '{CEO,COO}'), ('country', '{CFO}'), ('industry_kpis', '{CEO,COO}'),
  ('pnl_monthly', '{CEO,CFO}'), ('gross_margin', '{CEO,CFO}'), ('cash_monthly', '{CEO,CFO}'), ('expense_trend', '{CFO}'),
  ('ar_aging', '{CFO}'), ('ap_aging', '{CFO}'), ('top_suppliers', '{CFO,COO}'),
  ('top_customers', '{CEO,Sales}'), ('new_customers', '{CEO,Sales}'), ('quiet_customers', '{Sales}'), ('pipeline', '{CEO,Sales}'),
  ('headcount', '{CEO,People}'), ('payroll_share', '{CFO,People}'), ('leave', '{People}'),
  ('stock_value', '{CFO,COO}'), ('reorder', '{COO}'), ('slow_stock', '{COO,CFO}'),
  ('cash_13w', '{CEO,CFO}'), ('working_capital', '{CEO,CFO}'), ('tax_by_month', '{CFO}'), ('cost_centers', '{CFO}'), ('collections', '{CFO}'),
  ('fulfilment', '{COO}'), ('production', '{COO}'), ('field_service', '{COO}'), ('support_sla', '{COO}'), ('supplier_delivery', '{COO}'), ('bookings_use', '{COO}'),
  ('module:finance', '{CFO}'), ('module:sales', '{Sales}'), ('module:people', '{People}'), ('module:subscriptions', '{CFO,Sales}'),
  ('module:manufacturing', '{COO}'), ('module:inventory', '{COO}'), ('module:field', '{COO}'), ('module:bookings', '{COO}'),
  ('module:commerce', '{COO,Sales}'), ('module:projects', '{COO}'), ('module:support', '{COO}'), ('module:property', '{CFO,COO}'),
  ('module:hospitality', '{COO}'), ('module:health', '{COO}'), ('module:learning', '{COO}'), ('module:agriculture', '{COO}'),
  ('module:jewellery', '{COO}'), ('module:industry', '{COO}'),
  ('dept:accounting', '{CFO}'), ('dept:finance', '{CFO}'), ('dept:revenue', '{CFO,Sales}'), ('dept:subscriptions', '{CFO,Sales}'), ('dept:spend', '{CFO}'),
  ('dept:planning', '{CEO,CFO}'), ('dept:crm', '{Sales}'), ('dept:marketing', '{Sales}'), ('dept:social', '{Sales}'), ('dept:discovery', '{Sales}'),
  ('dept:partners', '{Sales}'), ('dept:hr', '{People}'), ('dept:compensation', '{People,CFO}'), ('dept:workforce', '{People,COO}'), ('dept:school', '{People,COO}'),
  ('dept:shop', '{COO,Sales}'), ('dept:inventory', '{COO}'), ('dept:manufacturing', '{COO}'), ('dept:projects', '{COO}'), ('dept:field', '{COO}'),
  ('dept:scheduler', '{COO}'), ('dept:chat', '{COO}'), ('dept:docs', '{COO}'), ('dept:discuss', '{People}'), ('dept:governance', '{CEO}'),
  ('dept:access', '{CEO}'), ('dept:analytics', '{CEO}'), ('dept:integrations', '{COO}'), ('dept:iot', '{COO}'), ('dept:brain', '{CEO}');

create or replace function intelligence.role_report(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := accounting.base_currency(p_tenant);
  cols jsonb; rows jsonb; title text; summary text; ins text[] := '{}'; v numeric; w numeric; x numeric; n int; cash numeric; burn numeric; r jsonb;
begin
  if p_key = 'cash_13w' then
    title := '13-week cash forecast';
    select coalesce(sum(l.debit - l.credit),0) into cash from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id where l.tenant_id = p_tenant and a.is_cash;
    select coalesce(sum(l.debit - l.credit),0) / 13.0 into burn
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
      where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 91
        and (a.name ilike '%salar%' or a.name ilike '%wage%' or a.name ilike '%payroll%');
    with wk as (select g::int i, (date_trunc('week', current_date) + (g || ' weeks')::interval)::date ws from generate_series(0, 12) g),
    ar as (select case when i.due_date is null or i.due_date < date_trunc('week', current_date)::date then date_trunc('week', current_date)::date else date_trunc('week', i.due_date)::date end ws,
                  sum(greatest(i.amount - coalesce(i.amount_paid,0) - coalesce(i.amount_credited,0), 0)) amt
           from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent','partial') group by 1),
    ap as (select case when b.due_date is null or b.due_date < date_trunc('week', current_date)::date then date_trunc('week', current_date)::date else date_trunc('week', b.due_date)::date end ws,
                  sum(greatest(b.amount - coalesce(b.amount_paid,0), 0)) amt
           from accounting.bills b where b.tenant_id = p_tenant and b.status in ('open','partial') group by 1),
    t as (select wk.i, wk.ws, coalesce(ar.amt,0) cin, coalesce(ap.amt,0) cout, round(burn,2) pay from wk left join ar on ar.ws = wk.ws left join ap on ap.ws = wk.ws)
    select jsonb_agg(jsonb_build_object('week', ws, 'in', round(cin,2), 'out', round(cout,2), 'payroll', pay,
             'closing', round(cash + sum(cin - cout - pay) over (order by i), 2)) order by i) into rows from t;
    select min((e->>'closing')::numeric) into v from jsonb_array_elements(rows) e;
    select e->>'week' into summary from jsonb_array_elements(rows) e order by (e->>'closing')::numeric limit 1;
    ins := array_append(ins, 'Lowest point: '||intelligence.fmt(v)||' '||base||' in the week of '||to_char(summary::date, 'DD Mon')||case when v < 0 then '. Cash runs out unless you collect sooner, delay bills or arrange credit.' else '.' end);
    ins := array_append(ins, 'Overdue invoices are counted in this week as if they were paid now; anything that slips makes the low point lower.');
    summary := 'Cash now '||intelligence.fmt(cash)||'. Money in: open invoices by due date. Money out: open bills by due date and payroll at the last 13 weeks'' pace ('||intelligence.fmt(burn)||' a week).';
    cols := '[{"key":"week","label":"Week of","type":"date"},{"key":"in","label":"Money in","type":"money"},{"key":"out","label":"Bills due","type":"money"},{"key":"payroll","label":"Payroll","type":"money"},{"key":"closing","label":"Cash at week end","type":"money"}]';

  elsif p_key = 'working_capital' then
    title := 'Working capital';
    select coalesce(sum(case when a.type='revenue' then l.credit-l.debit end),0)/90.0,
           coalesce(sum(case when a.type='expense' then l.debit-l.credit end),0)/90.0,
           coalesce(sum(case when a.type='expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%') then l.debit-l.credit end),0)/90.0
      into v, w, x
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and je.entry_date > current_date - 90;
    declare ar numeric; ap numeric; stock numeric; dso numeric; dpo numeric; dio numeric;
    begin
      select coalesce(sum(greatest(amount - coalesce(amount_paid,0) - coalesce(amount_credited,0),0)),0) into ar from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial');
      select coalesce(sum(greatest(amount - coalesce(amount_paid,0),0)),0) into ap from accounting.bills where tenant_id = p_tenant and status in ('open','partial');
      select coalesce(sum(coalesce(stock_value, quantity*coalesce(avg_cost,0))),0) into stock from inventory.items where tenant_id = p_tenant and coalesce(quantity,0) > 0;
      dso := case when v > 0 then round(ar / v) end;
      dpo := case when w > 0 then round(ap / w) end;
      dio := case when x > 0 then round(stock / x) end;
      rows := jsonb_build_array(
        jsonb_build_object('measure','Customers owe you','value', intelligence.fmt(ar)||' '||base, 'meaning','Open and part-paid invoices'),
        jsonb_build_object('measure','You owe suppliers','value', intelligence.fmt(ap)||' '||base, 'meaning','Open and part-paid bills'),
        jsonb_build_object('measure','Stock on hand','value', intelligence.fmt(stock)||' '||base, 'meaning','At average cost'),
        jsonb_build_object('measure','Days to get paid (DSO)','value', coalesce(dso||' days','—'), 'meaning','What customers owe, in days of sales'),
        jsonb_build_object('measure','Days to pay suppliers (DPO)','value', coalesce(dpo||' days','—'), 'meaning','What you owe, in days of costs'),
        jsonb_build_object('measure','Days of stock (DIO)','value', coalesce(dio||' days','—'), 'meaning','Stock, in days of cost of goods'),
        jsonb_build_object('measure','Cash cycle','value', case when dso is not null then (coalesce(dso,0) + coalesce(dio,0) - coalesce(dpo,0))||' days' else '—' end,
          'meaning','Days between paying for goods and getting paid for them'),
        jsonb_build_object('measure','Working capital tied up','value', intelligence.fmt(ar + stock - ap)||' '||base, 'meaning','Customers owe + stock - you owe'));
      if dso is not null and dpo is not null and dso > dpo + 15 then
        ins := array_append(ins, 'You pay suppliers in about '||dpo||' days but wait '||dso||' days to be paid: you finance your customers. Shorter terms or faster chasing free cash.');
      end if;
      if dio is not null and dio > 90 then ins := array_append(ins, 'About '||dio||' days of stock on the shelves. Ordering less often or in smaller lots frees cash.'); end if;
      summary := intelligence.fmt(ar + stock - ap)||' '||base||' is tied up in working capital. Days based on the last 90 days.';
    end;
    cols := '[{"key":"measure","label":"Measure","type":"text"},{"key":"value","label":"Value","type":"text"},{"key":"meaning","label":"What it means","type":"text"}]';

  elsif p_key = 'tax_by_month' then
    title := 'Sales tax by month';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '11 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', je.entry_date)::date mon,
                 sum(case when a.type = 'liability' and (a.name ilike '%output%' or a.name ilike '%vat payable%' or a.name ilike '%gst payable%' or a.name ilike '%sales tax%') then l.credit - l.debit else 0 end) o,
                 sum(case when a.type = 'asset' and (a.name ilike '%input%' or a.name ilike '%vat recoverable%' or a.name ilike '%gst receivable%') then l.debit - l.credit else 0 end) i
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and je.entry_date >= (date_trunc('month', current_date) - interval '11 months') group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'output', round(coalesce(o,0),2), 'input', round(coalesce(i,0),2), 'net', round(coalesce(o,0)-coalesce(i,0),2)) order by mon.mon),
           sum(coalesce(o,0) - coalesce(i,0)) into rows, v from mon left join g on g.mon = mon.mon;
    summary := 'Net sales tax over 12 months: '||intelligence.fmt(v)||' '||base||'. From output and input tax accounts.';
    if v = 0 then ins := array_append(ins, 'No sales tax recorded. If you are registered, invoices may be missing tax or tax accounts are named differently.'); end if;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"output","label":"Collected","type":"money"},{"key":"input","label":"Paid","type":"money"},{"key":"net","label":"Net to pay","type":"money"}]';

  elsif p_key = 'cost_centers' then
    title := 'Costs by cost centre';
    select jsonb_agg(jsonb_build_object('center', nm, 'now', round(now90,2), 'before', round(prev90,2),
             'change', case when prev90 > 0 then round((now90 - prev90)/prev90*100) end) order by now90 desc), sum(now90), count(*) filter (where nm = 'No cost centre')
      into rows, v, n
    from (select coalesce(cc.name, 'No cost centre') nm,
                 sum(case when je.entry_date > current_date - 90 then l.debit - l.credit else 0 end) now90,
                 sum(case when je.entry_date <= current_date - 90 then l.debit - l.credit else 0 end) prev90
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
          left join accounting.cost_centers cc on cc.id = l.cost_center_id
          where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 180 group by 1) q;
    select (e->>'now')::numeric into w from jsonb_array_elements(rows) e where e->>'center' = 'No cost centre';
    if v > 0 and w / v > 0.5 then ins := array_append(ins, round(w / v * 100)||'% of costs have no cost centre, so this split says little. Tag costs to see who spends what.'); end if;
    summary := 'Costs in the last 90 days: '||intelligence.fmt(coalesce(v,0))||' '||base||', by cost centre, against the 90 days before.';
    cols := '[{"key":"center","label":"Cost centre","type":"text"},{"key":"now","label":"Last 90 days","type":"money"},{"key":"before","label":"90 days before","type":"money"},{"key":"change","label":"Change","type":"pct"}]';

  elsif p_key = 'collections' then
    title := 'Collections by month';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '11 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    inv as (select date_trunc('month', coalesce(invoice_date, created_at::date))::date mon, sum(coalesce(base_amount, amount)) amt
            from accounting.invoices where tenant_id = p_tenant and status not in ('void','draft') group by 1),
    pay as (select date_trunc('month', payment_date)::date mon, sum(coalesce(base_amount, amount)) amt
            from accounting.payments where tenant_id = p_tenant and invoice_id is not null and voided_at is null and not coalesce(is_write_off, false) group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'invoiced', round(coalesce(inv.amt,0),2), 'collected', round(coalesce(pay.amt,0),2),
             'rate', case when coalesce(inv.amt,0) > 0 then round(coalesce(pay.amt,0)/inv.amt*100) end) order by mon.mon),
           sum(coalesce(inv.amt,0)) filter (where mon.mon > current_date - 95), sum(coalesce(pay.amt,0)) filter (where mon.mon > current_date - 95)
      into rows, v, w from mon left join inv on inv.mon = mon.mon left join pay on pay.mon = mon.mon;
    if v > 0 then ins := array_append(ins, 'Last 3 months: collected '||round(w / v * 100)||'% of what was invoiced'||case when w / v < 0.8 then '. Below 80% means what customers owe is growing.' else '.' end); end if;
    summary := 'Invoiced against cash collected from customers, month by month.';
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"invoiced","label":"Invoiced","type":"money"},{"key":"collected","label":"Collected","type":"money"},{"key":"rate","label":"Collected vs invoiced","type":"pct"}]';

  elsif p_key = 'fulfilment' then
    title := 'Order fulfilment';
    select jsonb_agg(jsonb_build_object('status', st, 'orders', n2, 'value', round(val,2), 'hours', hrs) order by n2 desc), sum(n2)
      into rows, v
    from (select coalesce(status,'unknown') st, count(*) n2, sum(coalesce(total,0)) val,
                 round(avg(extract(epoch from (shipped_at - coalesce(paid_at, created_at))) / 3600) filter (where shipped_at is not null)::numeric, 1) hrs
          from commerce.orders where tenant_id = p_tenant and created_at > now() - interval '90 days' group by 1) q;
    select round(avg(extract(epoch from (shipped_at - coalesce(paid_at, created_at))) / 3600)::numeric, 1),
           count(*) filter (where cancelled_at is not null)::numeric / nullif(count(*),0) * 100,
           count(*) filter (where shipped_at is null and cancelled_at is null and coalesce(paid_at, created_at) < now() - interval '2 days')
      into w, x, n from commerce.orders where tenant_id = p_tenant and created_at > now() - interval '90 days';
    if w is not null then ins := array_append(ins, 'Orders take '||w||' hours on average from payment to shipping.'); end if;
    if n > 0 then ins := array_append(ins, n||' paid orders are more than 2 days old and not shipped yet.'); end if;
    if x > 5 then ins := array_append(ins, round(x,1)||'% of orders were cancelled. Check stock-outs and payment failures.'); end if;
    summary := coalesce(v,0)||' orders in the last 90 days, by status.';
    cols := '[{"key":"status","label":"Status","type":"text"},{"key":"orders","label":"Orders","type":"num"},{"key":"value","label":"Value","type":"money"},{"key":"hours","label":"Hours to ship","type":"num"}]';

  elsif p_key = 'production' then
    title := 'Production';
    select jsonb_agg(jsonb_build_object('status', st, 'orders', n2, 'made', made, 'scrapped', scr, 'late', late) order by n2 desc), sum(made), sum(scr), sum(late)
      into rows, v, w, x
    from (select coalesce(status,'unknown') st, count(*) n2, sum(coalesce(produced,0)) made, sum(coalesce(scrapped,0)) scr,
                 count(*) filter (where due_date < current_date and done_at is null and coalesce(status,'') not in ('done','cancelled')) late
          from mfg.orders where tenant_id = p_tenant and created_at > now() - interval '180 days' group by 1) q;
    if v + w > 0 then ins := array_append(ins, 'Yield: '||round(v / (v + w) * 100, 1)||'% good units ('||intelligence.fmt(w)||' scrapped).'); end if;
    if x > 0 then ins := array_append(ins, x::int||' production orders are past their due date and not finished.'); end if;
    select round(count(*) filter (where done_at::date <= due_date)::numeric / nullif(count(*) filter (where done_at is not null and due_date is not null),0) * 100) into n
      from mfg.orders where tenant_id = p_tenant and created_at > now() - interval '180 days';
    if n is not null then ins := array_append(ins, n||'% of finished orders were done on or before their due date.'); end if;
    summary := 'Production orders in the last 180 days.';
    cols := '[{"key":"status","label":"Status","type":"text"},{"key":"orders","label":"Orders","type":"num"},{"key":"made","label":"Units made","type":"num"},{"key":"scrapped","label":"Scrapped","type":"num"},{"key":"late","label":"Late","type":"num"}]';

  elsif p_key = 'field_service' then
    title := 'Field service';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '5 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    j as (select date_trunc('month', created_at)::date mon, count(*) jobs, count(*) filter (where completed_at is not null) done,
                 count(*) filter (where completed_at is not null and resolve_due is not null and completed_at <= resolve_due) ontime,
                 count(*) filter (where completed_at is not null and resolve_due is not null) withdue,
                 count(*) filter (where first_time_fix) ftf, avg(rating) rating
          from field.jobs where tenant_id = p_tenant and created_at > date_trunc('month', current_date) - interval '5 months' group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'jobs', coalesce(jobs,0), 'done', coalesce(done,0),
             'ontime', case when withdue > 0 then round(ontime::numeric / withdue * 100) end,
             'ftf', case when done > 0 then round(ftf::numeric / done * 100) end, 'rating', round(rating, 1)) order by mon.mon)
      into rows from mon left join j on j.mon = mon.mon;
    select count(*) filter (where completed_at is null and cancelled_at is null and resolve_due < now()) into n from field.jobs where tenant_id = p_tenant;
    if n > 0 then ins := array_append(ins, n||' open jobs are past their resolve-by time.'); end if;
    summary := 'Jobs, completion, on-time and first-time fix, month by month.';
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"jobs","label":"Jobs","type":"num"},{"key":"done","label":"Completed","type":"num"},{"key":"ontime","label":"On time","type":"pct"},{"key":"ftf","label":"First-time fix","type":"pct"},{"key":"rating","label":"Rating","type":"num"}]';

  elsif p_key = 'support_sla' then
    title := 'Support and SLAs';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '5 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    t as (select date_trunc('month', created_at)::date mon, count(*) opened, count(*) filter (where solved_at is not null or closed_at is not null) solved,
                 percentile_cont(0.5) within group (order by extract(epoch from (first_responded_at - created_at)) / 3600) filter (where first_responded_at is not null) frt,
                 count(*) filter (where first_response_due_at is not null and coalesce(first_responded_at, now()) > first_response_due_at) breach,
                 avg(csat_rating) csat
          from chat.tickets where tenant_id = p_tenant and created_at > date_trunc('month', current_date) - interval '5 months' group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'opened', coalesce(opened,0), 'solved', coalesce(solved,0), 'frt', round(frt::numeric, 1),
             'breach', coalesce(breach,0), 'csat', round(csat, 1)) order by mon.mon) into rows from mon left join t on t.mon = mon.mon;
    select count(*) into n from chat.tickets where tenant_id = p_tenant and solved_at is null and closed_at is null and created_at < now() - interval '7 days';
    if n > 0 then ins := array_append(ins, n||' tickets have been open for more than a week.'); end if;
    select sum((e->>'breach')::int) into v from jsonb_array_elements(rows) e;
    if v > 0 then ins := array_append(ins, v::int||' tickets missed their first-reply target in the last 6 months.'); end if;
    summary := 'Tickets opened and solved, median first reply in hours, SLA misses and satisfaction.';
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"opened","label":"Opened","type":"num"},{"key":"solved","label":"Solved","type":"num"},{"key":"frt","label":"First reply (hours)","type":"num"},{"key":"breach","label":"SLA misses","type":"num"},{"key":"csat","label":"Satisfaction","type":"num"}]';

  elsif p_key = 'supplier_delivery' then
    title := 'Supplier delivery';
    select jsonb_agg(jsonb_build_object('supplier', nm, 'orders', n2, 'ontime', case when withdate > 0 then round(ontime::numeric / withdate * 100) end,
             'late_days', round(late_days::numeric, 1), 'open_late', open_late) order by n2 desc), sum(open_late)
      into rows, v
    from (select coalesce(vd.name, 'Unnamed supplier') nm, count(*) n2,
                 count(*) filter (where r.received_on is not null and coalesce(po.supplier_promised_date, po.expected_date) is not null) withdate,
                 count(*) filter (where r.received_on <= coalesce(po.supplier_promised_date, po.expected_date)) ontime,
                 avg(r.received_on - coalesce(po.supplier_promised_date, po.expected_date)) filter (where r.received_on > coalesce(po.supplier_promised_date, po.expected_date)) late_days,
                 count(*) filter (where r.received_on is null and coalesce(po.supplier_promised_date, po.expected_date) < current_date and coalesce(po.status,'') not in ('received','closed','cancelled','rejected','draft')) open_late
          from accounting.purchase_orders po left join accounting.vendors vd on vd.id = po.vendor_id
          left join lateral (select min(received_on) received_on from procure.receipts rc where rc.po_id = po.id) r on true
          where po.tenant_id = p_tenant and po.created_at > now() - interval '365 days' group by 1) q;
    for r in select e from jsonb_array_elements(rows) e where (e->>'ontime')::numeric < 70 and (e->>'orders')::int >= 3 limit 2 loop
      ins := array_append(ins, (r->>'supplier')||' delivered only '||(r->>'ontime')||'% on time. Plan extra lead time or find a second source.');
    end loop;
    if v > 0 then ins := array_append(ins, v::int||' purchase orders are past their expected date and not received.'); end if;
    summary := 'Purchase orders in the last 12 months: delivered on time against the promised or expected date.';
    cols := '[{"key":"supplier","label":"Supplier","type":"text"},{"key":"orders","label":"Orders","type":"num"},{"key":"ontime","label":"On time","type":"pct"},{"key":"late_days","label":"Days late when late","type":"num"},{"key":"open_late","label":"Overdue now","type":"num"}]';

  elsif p_key = 'bookings_use' then
    title := 'Bookings and attendance';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '5 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    b as (select date_trunc('month', starts_at)::date mon, count(*) n2, count(*) filter (where cancelled_at is not null or status = 'cancelled') cancelled,
                 count(*) filter (where attendance in ('no_show','noshow','absent')) noshow, sum(extract(epoch from (ends_at - starts_at)) / 3600) hours
          from scheduler.bookings where tenant_id = p_tenant and starts_at > date_trunc('month', current_date) - interval '5 months' and starts_at < now() + interval '1 month' group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'bookings', coalesce(n2,0), 'cancelled', coalesce(cancelled,0),
             'cancel_rate', case when n2 > 0 then round(cancelled::numeric / n2 * 100) end, 'noshow', coalesce(noshow,0), 'hours', round(coalesce(hours,0)::numeric, 1)) order by mon.mon)
      into rows from mon left join b on b.mon = mon.mon;
    select sum((e->>'noshow')::int), sum((e->>'bookings')::int) into v, w from jsonb_array_elements(rows) e;
    if w > 0 and v / w > 0.05 then ins := array_append(ins, round(v / w * 100)||'% of bookings were no-shows. Reminders or deposits usually cut this.'); end if;
    summary := 'Bookings, cancellations, no-shows and hours booked, month by month.';
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"bookings","label":"Bookings","type":"num"},{"key":"cancelled","label":"Cancelled","type":"num"},{"key":"cancel_rate","label":"Cancel rate","type":"pct"},{"key":"noshow","label":"No-shows","type":"num"},{"key":"hours","label":"Hours booked","type":"num"}]';

  else
    return null;
  end if;

  return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', coalesce(rows, '[]'::jsonb),
                            'insights', to_jsonb(ins[1:5]), 'base', base, 'generated_at', now());
end $$;

-- ceo_report: try the role reports first
create or replace function analytics.ceo_report(p_tenant uuid, p_key text, p_param text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb; q jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  r := intelligence.role_report(p_tenant, p_key);
  if r is not null then return r; end if;
  if p_key = 'book_quality' then
    q := intelligence.book_checks(p_tenant);
    return jsonb_build_object('key', p_key, 'title', 'Book quality',
      'summary', 'Score '||(q->>'score')||' / 100 ('||(q->>'grade')||'): '||(q->>'fails')||' serious and '||(q->>'warns')||' other issues across '||(q->>'checked')||' checks.',
      'columns', '[{"key":"status","label":"Result","type":"text"},{"key":"area","label":"Area","type":"text"},{"key":"title","label":"Check","type":"text"},{"key":"finding","label":"What we found","type":"text"},{"key":"impact","label":"Money involved","type":"money"}]'::jsonb,
      'rows', (select jsonb_agg(jsonb_build_object('status', case c->>'status' when 'fail' then 'Fix now' when 'warn' then 'Check' when 'info' then 'Note' else 'OK' end,
                 'area', c->>'area', 'title', c->>'title', 'finding', c->>'finding', 'impact', case when c->>'status' = 'ok' then null else c->'impact' end))
               from jsonb_array_elements(q->'checks') c),
      'insights', (select coalesce(jsonb_agg(c->>'finding'), '[]'::jsonb) from (select c from jsonb_array_elements(q->'checks') c where c->>'status' in ('fail','warn') limit 5) z),
      'base', q->>'base', 'generated_at', now());
  end if;
  r := analytics.ceo_report_base(p_tenant, p_key, p_param);
  return r || jsonb_build_object('insights', analytics.ceo_insights(p_key, r));
end $$;

-- Catalogue: the new reports, roles on every entry, counts per role
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_reports(uuid)'::regprocedure);
  src := replace(src, $a$    jsonb_build_object('key','trade','group','Your trade',$a$, $a$    jsonb_build_object('key','cash_13w','group','Money','title','13-week cash forecast','question','Will cash last? Open invoices and bills by due date, plus payroll, week by week.','available', has_gl),
    jsonb_build_object('key','working_capital','group','Money','title','Working capital','question','How much cash is tied up in customers and stock, and how long is the cash cycle?','available', has_gl),
    jsonb_build_object('key','collections','group','Money','title','Collections by month','question','Is cash coming in as fast as you invoice?','available', has_inv),
    jsonb_build_object('key','tax_by_month','group','Money','title','Sales tax by month','question','How much sales tax was collected, paid and owed each month?','available', has_gl),
    jsonb_build_object('key','cost_centers','group','Money','title','Costs by cost centre','question','Which part of the business spends what, and is it rising?','available', has_gl),
    jsonb_build_object('key','fulfilment','group','Operations','title','Order fulfilment','question','How fast do orders ship, and what is stuck?','available', exists (select 1 from commerce.orders where tenant_id = p_tenant)),
    jsonb_build_object('key','production','group','Operations','title','Production','question','Yield, scrap and late production orders.','available', exists (select 1 from mfg.orders where tenant_id = p_tenant)),
    jsonb_build_object('key','field_service','group','Operations','title','Field service','question','Jobs done on time and fixed first time, month by month.','available', exists (select 1 from field.jobs where tenant_id = p_tenant)),
    jsonb_build_object('key','support_sla','group','Operations','title','Support and SLAs','question','First-reply time, SLA misses and satisfaction.','available', exists (select 1 from chat.tickets where tenant_id = p_tenant)),
    jsonb_build_object('key','supplier_delivery','group','Operations','title','Supplier delivery','question','Which suppliers deliver on time, and which orders are overdue?','available', exists (select 1 from accounting.purchase_orders where tenant_id = p_tenant)),
    jsonb_build_object('key','bookings_use','group','Operations','title','Bookings and attendance','question','Bookings, cancellations and no-shows, month by month.','available', exists (select 1 from scheduler.bookings where tenant_id = p_tenant)),
    jsonb_build_object('key','trade','group','Your trade',$a$);
  if position('cash_13w' in src) = 0 then raise exception 'catalogue patch did not apply'; end if;
  execute src;
end $mig$;

alter function analytics.ceo_reports(uuid) rename to ceo_reports_base;
create or replace function analytics.ceo_reports(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := analytics.ceo_reports_base(p_tenant); reps jsonb;
begin
  select jsonb_agg(e || jsonb_build_object('roles', coalesce((select to_jsonb(rr.roles) from intelligence.report_roles rr where e->>'key' like rr.pattern order by length(rr.pattern) desc limit 1), '["CEO"]'::jsonb)))
    into reps from jsonb_array_elements(r->'reports') e;
  return r || jsonb_build_object('reports', reps,
    'role_counts', (select jsonb_object_agg(role, n) from (select role, count(*) n from jsonb_array_elements(reps) e, jsonb_array_elements_text(e->'roles') role
                                                          where (e->>'available')::boolean group by role) z));
end $$;

revoke all on function intelligence.role_report(uuid, text), analytics.ceo_reports_base(uuid) from public, anon, authenticated;
revoke all on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) from public, anon;
grant execute on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) to authenticated;
