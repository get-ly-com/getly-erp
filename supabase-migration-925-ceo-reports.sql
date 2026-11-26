-- 925: CEO view, Reports library (/saas/analytics/ceo → Reports)
--
-- Replaces the "970 industry reports" idea. That list (CEO-REPORTS-970-TITLES.md, reports.report_templates)
-- held titles only: 740 rows, 30 distinct names, no calculations, "industries" that were module names.
-- These 18 reports each run a real query on the company's books when opened. A report is offered only
-- when the company has the data it needs; "Your industry" uses the measured KPIs of the company's
-- industry pack (core.industry_kpis, 302 measures).
--
-- analytics.ceo_reports(p_tenant)          catalogue: key, group, title, what it answers, available
-- analytics.ceo_report(p_tenant, p_key)    {key, title, summary, columns:[{key,label,type}], rows:[{}]}
-- Applied as 925_ceo_reports + 925b (wording); this file is the end state.
-- Column types: text, money, pct, num, date, month. Same access as the CEO view (owner, admin, accountant).

create or replace function analytics.ceo_reports(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  has_gl boolean := exists (select 1 from accounting.journal_lines where tenant_id = p_tenant);
  has_inv boolean := exists (select 1 from accounting.invoices where tenant_id = p_tenant and status not in ('void','draft'));
  has_bill boolean := exists (select 1 from accounting.bills where tenant_id = p_tenant);
  has_emp boolean := exists (select 1 from hr.employees where tenant_id = p_tenant);
  has_leave boolean := exists (select 1 from hr.leave_requests where tenant_id = p_tenant);
  has_items boolean := exists (select 1 from inventory.items where tenant_id = p_tenant);
  has_deals boolean := exists (select 1 from crm.deals where tenant_id = p_tenant);
  v_ind jsonb := (select jsonb_build_object('code', i.code, 'name', coalesce(i.pack->>'name', initcap(replace(i.code,'_',' '))))
                    from core.tenant_industry t join accounting.industry_packs i on i.code = t.code where t.tenant_id = p_tenant);
begin
  return jsonb_build_object('industry', v_ind, 'reports', jsonb_build_array(
    jsonb_build_object('key','industry_kpis','group','Your industry','title', coalesce(v_ind->>'name','Industry')||' numbers','question','The measures that matter most in your industry, from your own records.','available', v_ind is not null),
    jsonb_build_object('key','pnl_monthly','group','Money','title','Profit and loss by month','question','Are we making money, month by month?','available', has_gl),
    jsonb_build_object('key','gross_margin','group','Money','title','Gross margin by month','question','What is left from each sale after the cost of the goods?','available', has_gl),
    jsonb_build_object('key','cash_monthly','group','Money','title','Cash by month','question','How much cash came in and went out, and where it ended?','available', has_gl),
    jsonb_build_object('key','expense_trend','group','Money','title','Costs by account, last 6 months','question','Which costs are growing?','available', has_gl),
    jsonb_build_object('key','ar_aging','group','Customers','title','Who owes us, by age','question','How late is the money customers owe?','available', has_inv),
    jsonb_build_object('key','top_customers','group','Customers','title','Top 20 customers','question','Who brings in the sales, and how much do we depend on them?','available', has_inv),
    jsonb_build_object('key','new_customers','group','Customers','title','New and returning customers','question','Are we winning new customers or living off old ones?','available', has_inv),
    jsonb_build_object('key','quiet_customers','group','Customers','title','Quiet customers','question','Who bought from us this year but not in the last 90 days?','available', has_inv),
    jsonb_build_object('key','pipeline','group','Customers','title','Sales pipeline by stage','question','What sales are coming, and how likely are they?','available', has_deals),
    jsonb_build_object('key','ap_aging','group','Suppliers','title','Who we owe, by age','question','Which suppliers are we late paying?','available', has_bill),
    jsonb_build_object('key','top_suppliers','group','Suppliers','title','Top 20 suppliers','question','Where does our money go, and how much do we depend on one supplier?','available', has_bill),
    jsonb_build_object('key','headcount','group','People','title','Headcount and turnover','question','How many people, who joined, who left?','available', has_emp),
    jsonb_build_object('key','payroll_share','group','People','title','Payroll as a share of sales','question','How much of every sale goes on staff?','available', has_gl),
    jsonb_build_object('key','leave','group','People','title','Leave taken','question','How much time off, of which kind, in the last 12 months?','available', has_leave),
    jsonb_build_object('key','stock_value','group','Stock','title','Stock value, top 20 items','question','Where is our money sitting on the shelves?','available', has_items),
    jsonb_build_object('key','reorder','group','Stock','title','Items to reorder','question','What is at or below its reorder level?','available', has_items),
    jsonb_build_object('key','slow_stock','group','Stock','title','Slow-moving stock','question','What has not moved out in 90 days?','available', has_items)
  ));
end $$;

create or replace function analytics.ceo_report(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m0 date := (date_trunc('month', current_date) - interval '11 months')::date;
  cols jsonb; rows jsonb; summary text; title text; v numeric; w numeric; k jsonb;
begin
  case p_key

  when 'industry_kpis' then
    title := 'Your industry numbers';
    k := core.industry_kpis(p_tenant);
    select jsonb_agg(jsonb_build_object('measure', x->>'label', 'value', x->'value', 'unit', coalesce(x->>'unit',''),
             'period', coalesce(x->>'period',''), 'about', coalesce(x->>'description', x->>'note', ''),
             'tracked', case when (x->>'tracked')::boolean then 'Yes' else 'Not tracked yet' end))
      into rows from jsonb_array_elements(coalesce(k, '[]'::jsonb)) x;
    cols := '[{"key":"measure","label":"Measure","type":"text"},{"key":"value","label":"Value","type":"num"},{"key":"unit","label":"Unit","type":"text"},{"key":"period","label":"Period","type":"text"},{"key":"tracked","label":"Tracked","type":"text"},{"key":"about","label":"What it means","type":"text"}]';
    summary := coalesce(jsonb_array_length(rows),0)||' measures for your industry; '
      ||(select count(*) from jsonb_array_elements(coalesce(k,'[]'::jsonb)) x where (x->>'tracked')::boolean)||' are measured from your records.';

  when 'pnl_monthly' then
    title := 'Profit and loss by month';
    with mon as (select generate_series(m0, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', je.entry_date)::date mon,
                 sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) rev,
                 sum(case when a.type = 'expense' then l.debit - l.credit else 0 end) cost
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and je.entry_date >= m0 and je.entry_date <= current_date group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'revenue', round(coalesce(rev,0),2), 'costs', round(coalesce(cost,0),2),
             'profit', round(coalesce(rev,0)-coalesce(cost,0),2),
             'margin', case when coalesce(rev,0) > 0 then round((rev-coalesce(cost,0))/rev*100,1) end) order by mon.mon),
           sum(coalesce(rev,0)), sum(coalesce(rev,0)-coalesce(cost,0))
      into rows, v, w from mon left join g on g.mon = mon.mon;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"revenue","label":"Sales","type":"money"},{"key":"costs","label":"Costs","type":"money"},{"key":"profit","label":"Profit","type":"money"},{"key":"margin","label":"Margin","type":"pct"}]';
    summary := 'Last 12 months: sales '||intelligence.fmt(v)||', profit '||intelligence.fmt(w)
      ||case when v > 0 then ' ('||intelligence.fmt(w/v*100,1)||'% margin).' else '.' end;

  when 'gross_margin' then
    title := 'Gross margin by month';
    with mon as (select generate_series(m0, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', je.entry_date)::date mon,
                 sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) rev,
                 sum(case when a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%' or a.name ilike '%cogs%')
                          then l.debit - l.credit else 0 end) cogs
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and je.entry_date >= m0 and je.entry_date <= current_date group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'revenue', round(coalesce(rev,0),2), 'cogs', round(coalesce(cogs,0),2),
             'gross', round(coalesce(rev,0)-coalesce(cogs,0),2),
             'margin', case when coalesce(rev,0) > 0 then round((rev-coalesce(cogs,0))/rev*100,1) end) order by mon.mon),
           sum(coalesce(rev,0)), sum(coalesce(cogs,0))
      into rows, v, w from mon left join g on g.mon = mon.mon;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"revenue","label":"Sales","type":"money"},{"key":"cogs","label":"Cost of goods","type":"money"},{"key":"gross","label":"Gross profit","type":"money"},{"key":"margin","label":"Gross margin","type":"pct"}]';
    summary := case when v > 0 then 'Gross margin over 12 months: '||intelligence.fmt((v-w)/v*100,1)||'%. Cost of goods comes from accounts named Cost of goods / Cost of sales.'
                    else 'No sales in the last 12 months.' end;

  when 'cash_monthly' then
    title := 'Cash by month';
    with mon as (select generate_series(m0, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', je.entry_date)::date mon,
                 sum(greatest(l.debit - l.credit, 0)) cash_in, sum(greatest(l.credit - l.debit, 0)) cash_out
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and a.is_cash and je.entry_date >= m0 and je.entry_date <= current_date group by 1),
    opening as (select coalesce(sum(l.debit - l.credit),0) o
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and a.is_cash and je.entry_date < m0),
    t as (select mon.mon, coalesce(cash_in,0) cin, coalesce(cash_out,0) cout,
                 (select o from opening) + sum(coalesce(cash_in,0) - coalesce(cash_out,0)) over (order by mon.mon) closing
          from mon left join g on g.mon = mon.mon)
    select jsonb_agg(jsonb_build_object('month', mon, 'in', round(cin,2), 'out', round(cout,2), 'net', round(cin-cout,2), 'closing', round(closing,2)) order by mon),
           (array_agg(closing order by mon desc))[1]
      into rows, v from t;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"in","label":"Cash in","type":"money"},{"key":"out","label":"Cash out","type":"money"},{"key":"net","label":"Net","type":"money"},{"key":"closing","label":"Cash at month end","type":"money"}]';
    summary := 'Cash now: '||intelligence.fmt(v)||'. Counts every account marked as cash or bank.';

  when 'expense_trend' then
    title := 'Costs by account, last 6 months';
    with mon as (select generate_series((date_trunc('month', current_date) - interval '5 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select a.id, a.name, date_trunc('month', je.entry_date)::date mon, sum(l.debit - l.credit) amt
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date >= (select min(mon) from mon) and je.entry_date <= current_date
          group by 1, 2, 3),
    acct as (select id, name, sum(amt) total from g group by 1, 2 having sum(amt) <> 0 order by 3 desc limit 15)
    select jsonb_agg(r order by (r->>'total')::numeric desc) into rows from (
      select jsonb_build_object('account', acct.name, 'total', round(acct.total,2)) ||
             (select jsonb_object_agg('m'||to_char(mon.mon,'YYYYMM'), round(coalesce((select amt from g where g.id = acct.id and g.mon = mon.mon),0),2)) from mon) r
      from acct) x;
    select '[{"key":"account","label":"Account","type":"text"}]'::jsonb
           || jsonb_agg(jsonb_build_object('key','m'||to_char(mon,'YYYYMM'),'label', to_char(mon,'Mon YY'),'type','money') order by mon)
           || '[{"key":"total","label":"6 months","type":"money"}]'::jsonb
      into cols from generate_series((date_trunc('month', current_date) - interval '5 months')::date, date_trunc('month', current_date)::date, '1 month') mon;
    summary := 'The 15 largest cost accounts over the last 6 months, month by month.';

  when 'ar_aging' then
    title := 'Who owes us, by age';
    with o as (select coalesce(c.name, i.customer_name, 'Unnamed') nm,
                      greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0) amt,
                      current_date - i.due_date late
               from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
               where i.tenant_id = p_tenant and i.status in ('sent','partial')),
    a as (select nm, sum(amt) filter (where late is null or late <= 0) cur, sum(amt) filter (where late between 1 and 30) d30,
                 sum(amt) filter (where late between 31 and 60) d60, sum(amt) filter (where late between 61 and 90) d90,
                 sum(amt) filter (where late > 90) d90p, sum(amt) total
          from o where amt > 0 group by nm)
    select jsonb_agg(jsonb_build_object('customer', nm, 'current', round(coalesce(cur,0),2), 'd30', round(coalesce(d30,0),2), 'd60', round(coalesce(d60,0),2),
             'd90', round(coalesce(d90,0),2), 'd90p', round(coalesce(d90p,0),2), 'total', round(total,2)) order by total desc),
           sum(total), sum(coalesce(d90p,0) + coalesce(d90,0))
      into rows, v, w from a;
    cols := '[{"key":"customer","label":"Customer","type":"text"},{"key":"current","label":"Not due","type":"money"},{"key":"d30","label":"1-30 days","type":"money"},{"key":"d60","label":"31-60","type":"money"},{"key":"d90","label":"61-90","type":"money"},{"key":"d90p","label":"Over 90","type":"money"},{"key":"total","label":"Total","type":"money"}]';
    summary := 'Customers owe '||intelligence.fmt(coalesce(v,0))||'; '||intelligence.fmt(coalesce(w,0))||' of it is more than 60 days late.';

  when 'top_customers' then
    title := 'Top 20 customers';
    with s as (select coalesce(c.name, i.customer_name, 'Unnamed') nm, sum(coalesce(i.base_amount, i.amount)) sales, count(*) n,
                      max(coalesce(i.invoice_date, i.created_at::date)) last_date
               from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
               where i.tenant_id = p_tenant and i.status not in ('void','draft') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
               group by coalesce(i.customer_id::text, i.customer_name), 1),
    t as (select *, sum(sales) over () all_sales, sum(sales) over (order by sales desc rows unbounded preceding) cum from s)
    select jsonb_agg(jsonb_build_object('customer', nm, 'sales', round(sales,2), 'invoices', n, 'last', last_date,
             'share', round(sales/nullif(all_sales,0)*100,1), 'cumulative', round(cum/nullif(all_sales,0)*100,1)) order by sales desc),
           max(all_sales)
      into rows, v from (select * from t order by sales desc limit 20) x;
    cols := '[{"key":"customer","label":"Customer","type":"text"},{"key":"sales","label":"Invoiced, 12 months","type":"money"},{"key":"share","label":"Share","type":"pct"},{"key":"cumulative","label":"Running share","type":"pct"},{"key":"invoices","label":"Invoices","type":"num"},{"key":"last","label":"Last invoice","type":"date"}]';
    summary := 'Invoiced in the last 12 months (including tax): '||intelligence.fmt(coalesce(v,0))||'. Running share shows how few customers make most of it.';

  when 'new_customers' then
    title := 'New and returning customers';
    with inv as (select coalesce(i.customer_id::text, i.customer_name) cust, date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date mon,
                        coalesce(i.base_amount, i.amount) amt
                 from accounting.invoices i where i.tenant_id = p_tenant and i.status not in ('void','draft')),
    firsts as (select cust, min(mon) first_mon from inv group by cust),
    mon as (select generate_series(m0, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select inv.mon, count(distinct inv.cust) filter (where f.first_mon = inv.mon) new_n,
                 count(distinct inv.cust) filter (where f.first_mon < inv.mon) ret_n,
                 sum(amt) filter (where f.first_mon = inv.mon) new_amt, sum(amt) filter (where f.first_mon < inv.mon) ret_amt
          from inv join firsts f using (cust) where inv.mon >= m0 group by inv.mon)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'new_n', coalesce(new_n,0), 'new_amt', round(coalesce(new_amt,0),2),
             'ret_n', coalesce(ret_n,0), 'ret_amt', round(coalesce(ret_amt,0),2)) order by mon.mon),
           sum(coalesce(new_n,0)), sum(coalesce(new_amt,0))
      into rows, v, w from mon left join g on g.mon = mon.mon;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"new_n","label":"New customers","type":"num"},{"key":"new_amt","label":"Sales from new","type":"money"},{"key":"ret_n","label":"Returning","type":"num"},{"key":"ret_amt","label":"Sales from returning","type":"money"}]';
    summary := intelligence.fmt(coalesce(v,0))||' new customers in 12 months, bringing '||intelligence.fmt(coalesce(w,0))||' in their first month.';

  when 'quiet_customers' then
    title := 'Quiet customers';
    select jsonb_agg(jsonb_build_object('customer', nm, 'sales', round(s,2), 'invoices', n, 'last', last_date, 'days', current_date - last_date) order by s desc),
           count(*), sum(s)
      into rows, v, w
    from (select coalesce(c.name, i.customer_name, 'Unnamed') nm, sum(coalesce(i.base_amount, i.amount)) s, count(*) n,
                 max(coalesce(i.invoice_date, i.created_at::date)) last_date
          from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
          where i.tenant_id = p_tenant and i.status not in ('void','draft') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
          group by coalesce(i.customer_id::text, i.customer_name), 1
          having max(coalesce(i.invoice_date, i.created_at::date)) <= current_date - 90) x;
    cols := '[{"key":"customer","label":"Customer","type":"text"},{"key":"sales","label":"Sales, 12 months","type":"money"},{"key":"invoices","label":"Invoices","type":"num"},{"key":"last","label":"Last invoice","type":"date"},{"key":"days","label":"Days quiet","type":"num"}]';
    summary := case when coalesce(v,0) = 0 then 'Every customer from the last year has bought in the last 90 days.'
                    else intelligence.fmt(v)||' customer'||case when v = 1 then '' else 's' end||', worth '||intelligence.fmt(w)||' in the last year, have gone quiet.' end;

  when 'pipeline' then
    title := 'Sales pipeline by stage';
    select jsonb_agg(jsonb_build_object('stage', st, 'deals', n, 'value', round(val,2), 'probability', prob, 'weighted', round(val*coalesce(prob,0)/100,2)) order by pos),
           sum(val), sum(val*coalesce(prob,0)/100)
      into rows, v, w
    from (select coalesce(s.name, 'No stage') st, min(s.position) pos, max(s.probability) prob, count(*) n, sum(coalesce(d.value,0)) val
          from crm.deals d left join crm.stages s on s.id = d.stage_id
          where d.tenant_id = p_tenant and d.closed_at is null and coalesce(s.kind, 'open') not in ('won','lost')
          group by 1) x;
    cols := '[{"key":"stage","label":"Stage","type":"text"},{"key":"deals","label":"Deals","type":"num"},{"key":"value","label":"Value","type":"money"},{"key":"probability","label":"Chance","type":"pct"},{"key":"weighted","label":"Weighted","type":"money"}]';
    summary := 'Open pipeline '||intelligence.fmt(coalesce(v,0))||', about '||intelligence.fmt(coalesce(w,0))||' once each stage''s chance is applied.';

  when 'ap_aging' then
    title := 'Who we owe, by age';
    with o as (select coalesce(vd.name, 'Unnamed supplier') nm, greatest(b.amount-coalesce(b.amount_paid,0),0) amt, current_date - b.due_date late
               from accounting.bills b left join accounting.vendors vd on vd.id = b.vendor_id
               where b.tenant_id = p_tenant and b.status in ('open','partial')),
    a as (select nm, sum(amt) filter (where late is null or late <= 0) cur, sum(amt) filter (where late between 1 and 30) d30,
                 sum(amt) filter (where late between 31 and 60) d60, sum(amt) filter (where late > 60) d60p, sum(amt) total
          from o where amt > 0 group by nm)
    select jsonb_agg(jsonb_build_object('supplier', nm, 'current', round(coalesce(cur,0),2), 'd30', round(coalesce(d30,0),2),
             'd60', round(coalesce(d60,0),2), 'd60p', round(coalesce(d60p,0),2), 'total', round(total,2)) order by total desc),
           sum(total), sum(total) - sum(coalesce(cur,0))
      into rows, v, w from a;
    cols := '[{"key":"supplier","label":"Supplier","type":"text"},{"key":"current","label":"Not due","type":"money"},{"key":"d30","label":"1-30 days","type":"money"},{"key":"d60","label":"31-60","type":"money"},{"key":"d60p","label":"Over 60","type":"money"},{"key":"total","label":"Total","type":"money"}]';
    summary := 'We owe suppliers '||intelligence.fmt(coalesce(v,0))||'; '||intelligence.fmt(coalesce(w,0))||' of it is past due.';

  when 'top_suppliers' then
    title := 'Top 20 suppliers';
    with s as (select coalesce(vd.name, 'Unnamed supplier') nm, sum(coalesce(b.base_amount, b.amount)) spend, count(*) n, max(b.bill_date) last_date
               from accounting.bills b left join accounting.vendors vd on vd.id = b.vendor_id
               where b.tenant_id = p_tenant and coalesce(b.status,'') not in ('void','draft') and coalesce(b.bill_date, b.created_at::date) > current_date - 365
               group by b.vendor_id, 1),
    t as (select *, sum(spend) over () all_spend, sum(spend) over (order by spend desc rows unbounded preceding) cum from s)
    select jsonb_agg(jsonb_build_object('supplier', nm, 'spend', round(spend,2), 'bills', n, 'last', last_date,
             'share', round(spend/nullif(all_spend,0)*100,1), 'cumulative', round(cum/nullif(all_spend,0)*100,1)) order by spend desc),
           max(all_spend), max(spend/nullif(all_spend,0)*100)
      into rows, v, w from (select * from t order by spend desc limit 20) x;
    cols := '[{"key":"supplier","label":"Supplier","type":"text"},{"key":"spend","label":"Spend, 12 months","type":"money"},{"key":"share","label":"Share","type":"pct"},{"key":"cumulative","label":"Running share","type":"pct"},{"key":"bills","label":"Bills","type":"num"},{"key":"last","label":"Last bill","type":"date"}]';
    summary := 'Supplier bills in 12 months: '||intelligence.fmt(coalesce(v,0))||'. Largest supplier: '||intelligence.fmt(coalesce(w,0),1)||'% of the total.';

  when 'headcount' then
    title := 'Headcount and turnover';
    with e as (select coalesce(d.name, 'No department') dept, e.start_date, e.end_date
               from hr.employees e left join hr.departments d on d.id = e.department_id where e.tenant_id = p_tenant),
    a as (select dept, count(*) filter (where end_date is null or end_date > current_date) active,
                 count(*) filter (where start_date > current_date - 365) joined,
                 count(*) filter (where end_date > current_date - 365 and end_date <= current_date) left_n
          from e group by dept)
    select jsonb_agg(jsonb_build_object('department', dept, 'active', active, 'joined', joined, 'left', left_n,
             'turnover', case when active + left_n > 0 then round(left_n::numeric/(active + left_n)*100,1) end) order by active desc),
           sum(active), sum(left_n)
      into rows, v, w from a;
    cols := '[{"key":"department","label":"Department","type":"text"},{"key":"active","label":"Staff now","type":"num"},{"key":"joined","label":"Joined, 12 months","type":"num"},{"key":"left","label":"Left, 12 months","type":"num"},{"key":"turnover","label":"Turnover","type":"pct"}]';
    summary := intelligence.fmt(coalesce(v,0))||' staff now; '||intelligence.fmt(coalesce(w,0))||' left in the last 12 months.';

  when 'payroll_share' then
    title := 'Payroll as a share of sales';
    with mon as (select generate_series(m0, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', je.entry_date)::date mon,
                 sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end) rev,
                 sum(case when a.type = 'expense' and (a.name ilike '%salar%' or a.name ilike '%wage%' or a.name ilike '%payroll%'
                          or a.name ilike '%end of service%' or a.name ilike '%gratuity%' or a.name ilike '%pension%' or a.name ilike '%staff benefit%')
                          then l.debit - l.credit else 0 end) pay
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and je.entry_date >= m0 and je.entry_date <= current_date group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'payroll', round(coalesce(pay,0),2), 'revenue', round(coalesce(rev,0),2),
             'share', case when coalesce(rev,0) > 0 then round(coalesce(pay,0)/rev*100,1) end) order by mon.mon),
           sum(coalesce(pay,0)), sum(coalesce(rev,0))
      into rows, v, w from mon left join g on g.mon = mon.mon;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"payroll","label":"Payroll costs","type":"money"},{"key":"revenue","label":"Sales","type":"money"},{"key":"share","label":"Share of sales","type":"pct"}]';
    summary := case when w > 0 then 'Payroll took '||intelligence.fmt(v/w*100,1)||'% of sales over 12 months ('||intelligence.fmt(v)||').'
                    else 'Payroll costs '||intelligence.fmt(v)||' over 12 months, with no sales recorded.' end
      ||' Counts salary, wage, payroll, pension and end-of-service accounts.';

  when 'leave' then
    title := 'Leave taken';
    select jsonb_agg(jsonb_build_object('type', nm, 'requests', n, 'days', round(days,1), 'people', people) order by days desc), sum(days)
      into rows, v
    from (select coalesce(t.name, 'Other') nm, count(*) n, sum(coalesce(r.days,0)) days, count(distinct r.employee_id) people
          from hr.leave_requests r left join hr.leave_types t on t.id = r.leave_type_id
          where r.tenant_id = p_tenant and r.status = 'approved' and r.start_date > current_date - 365
          group by 1) x;
    cols := '[{"key":"type","label":"Leave type","type":"text"},{"key":"requests","label":"Requests","type":"num"},{"key":"days","label":"Days","type":"num"},{"key":"people","label":"People","type":"num"}]';
    summary := intelligence.fmt(coalesce(v,0),1)||' days of approved leave in the last 12 months.';

  when 'stock_value' then
    title := 'Stock value, top 20 items';
    with s as (select sku, name, quantity, avg_cost, coalesce(stock_value, quantity*coalesce(avg_cost,0)) val
               from inventory.items where tenant_id = p_tenant and coalesce(quantity,0) > 0),
    t as (select *, sum(val) over () all_val from s)
    select jsonb_agg(jsonb_build_object('sku', sku, 'item', name, 'qty', quantity, 'cost', round(avg_cost,2), 'value', round(val,2),
             'share', round(val/nullif(all_val,0)*100,1)) order by val desc), max(all_val)
      into rows, v from (select * from t order by val desc nulls last limit 20) x;
    cols := '[{"key":"sku","label":"SKU","type":"text"},{"key":"item","label":"Item","type":"text"},{"key":"qty","label":"On hand","type":"num"},{"key":"cost","label":"Average cost","type":"money"},{"key":"value","label":"Value","type":"money"},{"key":"share","label":"Share","type":"pct"}]';
    summary := 'Stock on hand is worth '||intelligence.fmt(coalesce(v,0))||' at average cost.';

  when 'reorder' then
    title := 'Items to reorder';
    select jsonb_agg(jsonb_build_object('sku', i.sku, 'item', i.name, 'qty', i.quantity, 'level', i.reorder_level,
             'order', greatest(coalesce(i.reorder_to, i.reorder_level*2) - coalesce(i.quantity,0), 0), 'supplier', coalesce(vd.name, '')) order by i.quantity - i.reorder_level),
           count(*)
      into rows, v
    from inventory.items i left join accounting.vendors vd on vd.id = i.vendor_id
    where i.tenant_id = p_tenant and i.reorder_level is not null and i.reorder_level > 0 and coalesce(i.quantity,0) <= i.reorder_level;
    cols := '[{"key":"sku","label":"SKU","type":"text"},{"key":"item","label":"Item","type":"text"},{"key":"qty","label":"On hand","type":"num"},{"key":"level","label":"Reorder at","type":"num"},{"key":"order","label":"Suggested order","type":"num"},{"key":"supplier","label":"Supplier","type":"text"}]';
    summary := case when coalesce(v,0) = 0 then 'Nothing is at or below its reorder level.' else intelligence.fmt(v)||' items are at or below their reorder level.' end;

  when 'slow_stock' then
    title := 'Slow-moving stock';
    select jsonb_agg(jsonb_build_object('sku', sku, 'item', name, 'qty', quantity, 'value', round(val,2), 'last_out', last_out,
             'days', case when last_out is not null then current_date - last_out::date end) order by val desc nulls last),
           count(*), sum(val)
      into rows, v, w
    from (select i.sku, i.name, i.quantity, coalesce(i.stock_value, i.quantity*coalesce(i.avg_cost,0)) val,
                 (select max(m.created_at) from inventory.movements m where m.item_id = i.id and m.change < 0) last_out
          from inventory.items i where i.tenant_id = p_tenant and coalesce(i.quantity,0) > 0) x
    where last_out is null or last_out < now() - interval '90 days';
    cols := '[{"key":"sku","label":"SKU","type":"text"},{"key":"item","label":"Item","type":"text"},{"key":"qty","label":"On hand","type":"num"},{"key":"value","label":"Value","type":"money"},{"key":"last_out","label":"Last moved out","type":"date"},{"key":"days","label":"Days still","type":"num"}]';
    summary := case when coalesce(v,0) = 0 then 'Every item in stock has moved out in the last 90 days.'
                    else intelligence.fmt(v)||' item'||case when v = 1 then '' else 's' end||' worth '||intelligence.fmt(coalesce(w,0))||' have not moved out in 90 days.' end;

  else
    raise exception 'Unknown report';
  end case;

  return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', coalesce(rows, '[]'::jsonb),
                            'base', accounting.base_currency(p_tenant), 'generated_at', now());
end $$;

revoke all on function analytics.ceo_reports(uuid), analytics.ceo_report(uuid, text) from public, anon;
grant execute on function analytics.ceo_reports(uuid), analytics.ceo_report(uuid, text) to authenticated;
