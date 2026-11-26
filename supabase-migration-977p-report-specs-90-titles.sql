-- 977p: 73 report specs for the 90 specific plan titles (Accounting, Finance, Revenue, HR, Inventory, CRM, Shop,
-- Manufacturing, Projects), written and tested on several companies; plus the audit status of all 90 titles.
-- Each spec is a read-only query over one company's data ($1 = tenant), run by intelligence.run_report_spec.

-- Report specs for ACCOUNTING, FINANCE, REVENUE headings (30 titles).
-- 20 new specs + 30 report_plan updates. Read-only SQL; $1 = tenant uuid.

-- ===================== ACCOUNTING =====================

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:revenue_vs_target', 'accounting', 'Money', 'Sales against target',
'Are monthly sales meeting the sales target set in Goals?',
$s$with m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
), g as (
  select date_trunc('month', month)::date as ms, sum(target) as target
  from analytics.goals where tenant_id = $1 and metric = 'revenue' group by 1
), s as (
  select date_trunc('month', invoice_date)::date as ms, sum(coalesce(base_amount, amount)) as sales
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date >= date_trunc('month', current_date) - interval '11 months'
  group by 1
)
select to_char(m.ms, 'Mon YYYY') as month, coalesce(s.sales, 0) as sales, g.target,
  case when g.target is not null then coalesce(s.sales, 0) - g.target end as gap,
  round(100 * coalesce(s.sales, 0) / nullif(g.target, 0), 1) as pct_of_target
from m left join g on g.ms = m.ms left join s on s.ms = m.ms
order by m.ms desc$s$,
$s$with g as (
  select sum(target) as t from analytics.goals
  where tenant_id = $1 and metric = 'revenue' and date_trunc('month', month) = date_trunc('month', current_date)
), s as (
  select coalesce(sum(coalesce(base_amount, amount)), 0) as v from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and date_trunc('month', invoice_date) = date_trunc('month', current_date)
)
select case when coalesce(g.t, 0) = 0
  then 'No sales target is set for this month. Sales so far: ' || to_char(s.v, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || '.'
  else 'Sales this month are ' || to_char(s.v, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ' against a target of '
    || to_char(g.t, 'FM999,999,999,990') || ' (' || round(100 * s.v / g.t) || '% of target).' end
from g, s$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"sales","label":"Sales","type":"money"},{"key":"target","label":"Target","type":"money"},{"key":"gap","label":"Above or below target","type":"money"},{"key":"pct_of_target","label":"% of target","type":"pct"}]'::jsonb,
'analytics.goals', 101)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:cash_burn', 'accounting', 'Money', 'Cash burn rate',
'How fast is cash going out, and how many months will the cash last?',
$s$with e as (
  select je.entry_date, sum(jl.debit - jl.credit) as net
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.is_cash
    and je.entry_date >= date_trunc('month', current_date) - interval '11 months' and je.entry_date <= current_date
  group by je.id, je.entry_date
), m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
)
select to_char(m.ms, 'Mon YYYY') as month,
  coalesce(sum(e.net) filter (where e.net > 0), 0) as cash_in,
  coalesce(-sum(e.net) filter (where e.net < 0), 0) as cash_out,
  coalesce(sum(e.net), 0) as net_change,
  greatest(-coalesce(sum(e.net), 0), 0) as burn
from m left join e on date_trunc('month', e.entry_date) = m.ms
group by m.ms order by m.ms desc$s$,
$s$with e as (
  select je.entry_date, jl.debit - jl.credit as net
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.is_cash and je.entry_date <= current_date
), x as (
  select coalesce(sum(net), 0) as cash,
    coalesce(sum(net) filter (where entry_date >= date_trunc('month', current_date) - interval '6 months' and entry_date < date_trunc('month', current_date)), 0) / 6.0 as avg_change
  from e
)
select case when avg_change = 0 then 'Cash did not change over the last 6 full months. Cash now: ' || to_char(cash, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || '.'
  when avg_change < 0
  then 'Over the last 6 full months cash fell by an average of ' || to_char(-avg_change, 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' a month. Cash now: ' || to_char(cash, 'FM999,999,999,990')
    || case when cash > 0 then ', enough for about ' || round(cash / -avg_change, 1) || ' months at that pace.' else '.' end
  else 'No burn: over the last 6 full months cash grew by an average of ' || to_char(avg_change, 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' a month. Cash now: ' || to_char(cash, 'FM999,999,999,990') || '.' end
from x$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"cash_in","label":"Cash in","type":"money"},{"key":"cash_out","label":"Cash out","type":"money"},{"key":"net_change","label":"Net change","type":"money"},{"key":"burn","label":"Burn (cash lost)","type":"money"}]'::jsonb,
'accounting.journal_lines', 103)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:dso_monthly', 'accounting', 'Customers', 'Days to get paid (DSO)',
'How many days of sales are sitting unpaid with customers, month by month?',
$s$with i as (
  select invoice_date, coalesce(paid_at::date, case when status = 'paid' then updated_at::date end) as paid_on, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
), x as (
  select ms, least((ms + interval '1 month - 1 day')::date, current_date) as me
  from (select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k) m
), r as (
  select x.ms,
    (select coalesce(sum(amt), 0) from i where invoice_date > x.me - 90 and invoice_date <= x.me) as sales_90d,
    (select coalesce(sum(amt), 0) from i where invoice_date <= x.me and (paid_on is null or paid_on > x.me)) as owed
  from x
)
select to_char(ms, 'Mon YYYY') as month, sales_90d, owed, round(90 * owed / nullif(sales_90d, 0)) as dso_days
from r order by ms desc$s$,
$s$with i as (
  select invoice_date, coalesce(paid_at::date, case when status = 'paid' then updated_at::date end) as paid_on, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
), d as (
  select current_date as me, 'now' as k
  union all select (date_trunc('month', current_date) - interval '5 months' - interval '1 day')::date, 'then'
), r as (
  select d.k,
    (select coalesce(sum(amt), 0) from i where invoice_date > d.me - 90 and invoice_date <= d.me) as s,
    (select coalesce(sum(amt), 0) from i where invoice_date <= d.me and (paid_on is null or paid_on > d.me)) as o
  from d
)
select case when n.s = 0
  then 'No sales in the last 90 days, so days to get paid cannot be worked out. Customers owe ' || to_char(n.o, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || '.'
  else 'Customers take about ' || round(90 * n.o / n.s) || ' days to pay (' || to_char(n.o, 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' owed against ' || to_char(n.s, 'FM999,999,999,990') || ' of sales in the last 90 days)'
    || coalesce('; six months ago it was ' || round(90 * t.o / nullif(t.s, 0)) || ' days.', '.') end
from r n, r t where n.k = 'now' and t.k = 'then'$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"sales_90d","label":"Sales in the 90 days to month end","type":"money"},{"key":"owed","label":"Owed by customers at month end","type":"money"},{"key":"dso_days","label":"Days to get paid","type":"number"}]'::jsonb,
'accounting.invoices', 107)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:dept_profit', 'accounting', 'Money', 'Profit by department',
'Which departments (cost centres) make or lose money over the last 12 months?',
$s$select code, department, income, costs, income - costs as profit, round(100 * (income - costs) / nullif(income, 0), 1) as margin_pct
from (
  select cc.code, cc.name as department,
    sum(case when a.type = 'revenue' then jl.credit - jl.debit else 0 end) as income,
    sum(case when a.type = 'expense' then jl.debit - jl.credit else 0 end) as costs
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  join accounting.cost_centers cc on cc.id = jl.cost_center_id and cc.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date > current_date - interval '12 months' and je.entry_date <= current_date
  group by cc.id, cc.code, cc.name
) d
order by income - costs desc limit 50$s$,
$s$with d as (
  select cc.name as department,
    sum(case when a.type = 'revenue' then jl.credit - jl.debit else 0 end) - sum(case when a.type = 'expense' then jl.debit - jl.credit else 0 end) as profit
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  join accounting.cost_centers cc on cc.id = jl.cost_center_id and cc.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date > current_date - interval '12 months' and je.entry_date <= current_date
  group by cc.id, cc.name
)
select case when count(*) = 0 then 'No income or costs in the last 12 months are tagged to a department yet.'
  else count(*) || case when count(*) = 1 then ' department' else ' departments' end || ' made a combined profit of '
    || to_char(sum(profit), 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ' in the last 12 months. Best: '
    || (select department || ' (' || to_char(profit, 'FM999,999,999,990') || ')' from d order by profit desc limit 1)
    || '; weakest: ' || (select department || ' (' || to_char(profit, 'FM999,999,999,990') || ')' from d order by profit asc limit 1) || '.' end
from d$s$,
'[{"key":"code","label":"Code","type":"text"},{"key":"department","label":"Department","type":"text"},{"key":"income","label":"Income","type":"money"},{"key":"costs","label":"Costs","type":"money"},{"key":"profit","label":"Profit","type":"money"},{"key":"margin_pct","label":"Profit margin","type":"pct"}]'::jsonb,
'accounting.cost_centers', 108)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:debt_cover', 'accounting', 'Money', 'Debt payment cover',
'Does monthly profit cover the debt payments due (interest on drawn bank facilities plus lease payments)?',
$s$with m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
), p as (
  select date_trunc('month', je.entry_date)::date as ms, sum(jl.credit - jl.debit) as profit
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date >= date_trunc('month', current_date) - interval '11 months' and je.entry_date <= current_date
  group by 1
), f as (
  select m.ms, coalesce(sum(f.drawn * coalesce(f.rate, 0) / 100 / 12), 0) as interest
  from m left join treasury.facilities f on f.tenant_id = $1 and coalesce(f.drawn, 0) > 0
    and f.created_at::date <= (m.ms + interval '1 month - 1 day')::date and (f.maturity is null or f.maturity >= m.ms)
  group by m.ms
), l as (
  select date_trunc('month', lp.payment_date)::date as ms, sum(lp.payment) as payments, sum(lp.interest) as interest
  from accounting.lease_periods lp
  where lp.tenant_id = $1 and lp.payment_date >= date_trunc('month', current_date) - interval '11 months'
    and lp.payment_date < date_trunc('month', current_date) + interval '1 month'
  group by 1
)
select to_char(m.ms, 'Mon YYYY') as month,
  coalesce(p.profit, 0) + coalesce(l.interest, 0) as profit_before_interest,
  f.interest as facility_interest,
  coalesce(l.payments, 0) as lease_payments,
  f.interest + coalesce(l.payments, 0) as debt_payments,
  round((coalesce(p.profit, 0) + coalesce(l.interest, 0)) / nullif(f.interest + coalesce(l.payments, 0), 0), 2) as times_covered
from m join f on f.ms = m.ms left join p on p.ms = m.ms left join l on l.ms = m.ms
order by m.ms desc$s$,
$s$with m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
), p as (
  select coalesce(sum(jl.credit - jl.debit), 0) as profit
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date >= date_trunc('month', current_date) - interval '11 months' and je.entry_date <= current_date
), f as (
  select coalesce(sum(f.drawn * coalesce(f.rate, 0) / 100 / 12), 0) as interest
  from m join treasury.facilities f on f.tenant_id = $1 and coalesce(f.drawn, 0) > 0
    and f.created_at::date <= (m.ms + interval '1 month - 1 day')::date and (f.maturity is null or f.maturity >= m.ms)
), l as (
  select coalesce(sum(lp.payment), 0) as payments, coalesce(sum(lp.interest), 0) as interest
  from accounting.lease_periods lp
  where lp.tenant_id = $1 and lp.payment_date >= date_trunc('month', current_date) - interval '11 months'
    and lp.payment_date < date_trunc('month', current_date) + interval '1 month'
)
select case when f.interest + l.payments = 0
  then 'No interest on drawn bank facilities or lease payments fell due in the last 12 months, so there are no debt payments to cover.'
  else 'Over the last 12 months profit before interest was ' || to_char(p.profit + l.interest, 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' against debt payments of ' || to_char(f.interest + l.payments, 'FM999,999,999,990')
    || case when p.profit + l.interest <= 0 then ', so profit did not cover them at all.'
            when p.profit + l.interest < f.interest + l.payments then ', covering them only ' || round((p.profit + l.interest) / (f.interest + l.payments), 2) || ' times.'
            else ', covering them ' || round((p.profit + l.interest) / (f.interest + l.payments), 2) || ' times.' end end
from p, f, l$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"profit_before_interest","label":"Profit before lease interest","type":"money"},{"key":"facility_interest","label":"Interest on bank facilities (est.)","type":"money"},{"key":"lease_payments","label":"Lease payments","type":"money"},{"key":"debt_payments","label":"Debt payments due","type":"money"},{"key":"times_covered","label":"Times covered","type":"number"}]'::jsonb,
'treasury.facilities', 109)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

-- ===================== FINANCE =====================

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:budget_full_year', 'finance', 'Money', 'Budget vs actual, full year',
'For this year''s budget, how does each account stand to date and how much of the full-year budget is left?',
$s$with b as (
  select b.id from accounting.budgets b
  where b.tenant_id = $1 and b.fiscal_year = extract(year from current_date)::int
    and exists (select 1 from accounting.budget_lines x where x.tenant_id = $1 and x.budget_id = b.id)
  order by b.created_at desc limit 1
), bl as (
  select account_id, sum(amount) as full_year,
    coalesce(sum(amount) filter (where month <= extract(month from current_date)::int), 0) as ytd_budget
  from accounting.budget_lines where tenant_id = $1 and budget_id = (select id from b) group by account_id
), act as (
  select jl.account_id, sum(jl.debit - jl.credit) as dr
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  where jl.tenant_id = $1 and je.entry_date >= date_trunc('year', current_date) and je.entry_date <= current_date
  group by jl.account_id
), r as (
  select a.code, a.name as account,
    case when a.type = 'revenue' then 'Income' when a.type = 'expense' then 'Cost' else initcap(a.type) end as kind,
    bl.full_year, bl.ytd_budget,
    case when a.type in ('revenue', 'liability', 'equity') then -coalesce(act.dr, 0) else coalesce(act.dr, 0) end as ytd_actual
  from bl join accounting.accounts a on a.id = bl.account_id and a.tenant_id = $1
  left join act on act.account_id = bl.account_id
)
select code, account, kind, full_year, ytd_budget, ytd_actual, ytd_actual - ytd_budget as variance,
  round(100 * (ytd_actual - ytd_budget) / nullif(abs(ytd_budget), 0), 1) as variance_pct,
  full_year - ytd_actual as left_for_year
from r order by abs(ytd_actual - ytd_budget) desc limit 50$s$,
$s$with b as (
  select b.id, b.name from accounting.budgets b
  where b.tenant_id = $1 and b.fiscal_year = extract(year from current_date)::int
    and exists (select 1 from accounting.budget_lines x where x.tenant_id = $1 and x.budget_id = b.id)
  order by b.created_at desc limit 1
), bl as (
  select account_id, sum(amount) as full_year,
    coalesce(sum(amount) filter (where month <= extract(month from current_date)::int), 0) as ytd_budget
  from accounting.budget_lines where tenant_id = $1 and budget_id = (select id from b) group by account_id
), act as (
  select jl.account_id, sum(jl.debit - jl.credit) as dr
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  where jl.tenant_id = $1 and je.entry_date >= date_trunc('year', current_date) and je.entry_date <= current_date
  group by jl.account_id
), r as (
  select a.type, bl.full_year, bl.ytd_budget,
    case when a.type in ('revenue', 'liability', 'equity') then -coalesce(act.dr, 0) else coalesce(act.dr, 0) end as ytd_actual
  from bl join accounting.accounts a on a.id = bl.account_id and a.tenant_id = $1
  left join act on act.account_id = bl.account_id
)
select case when not exists (select 1 from b) then 'No budget with figures is set up for ' || extract(year from current_date) || '.'
  else 'Budget "' || (select name from b) || '" so far this year: income ' || to_char(coalesce(sum(ytd_actual) filter (where type = 'revenue'), 0), 'FM999,999,999,990')
    || ' against ' || to_char(coalesce(sum(ytd_budget) filter (where type = 'revenue'), 0), 'FM999,999,999,990') || ' budgeted (full year '
    || to_char(coalesce(sum(full_year) filter (where type = 'revenue'), 0), 'FM999,999,999,990') || '); costs '
    || to_char(coalesce(sum(ytd_actual) filter (where type = 'expense'), 0), 'FM999,999,999,990') || ' against '
    || to_char(coalesce(sum(ytd_budget) filter (where type = 'expense'), 0), 'FM999,999,999,990') || ' budgeted (full year '
    || to_char(coalesce(sum(full_year) filter (where type = 'expense'), 0), 'FM999,999,999,990') || '), in ' || accounting.base_currency($1) || '.' end
from r$s$,
'[{"key":"code","label":"Code","type":"text"},{"key":"account","label":"Account","type":"text"},{"key":"kind","label":"Type","type":"text"},{"key":"full_year","label":"Full-year budget","type":"money"},{"key":"ytd_budget","label":"Budget to date","type":"money"},{"key":"ytd_actual","label":"Actual to date","type":"money"},{"key":"variance","label":"Difference","type":"money"},{"key":"variance_pct","label":"Difference %","type":"pct"},{"key":"left_for_year","label":"Left for rest of year","type":"money"}]'::jsonb,
'accounting.budget_lines', 203)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:key_ratios', 'finance', 'Money', 'Key financial ratios',
'What do the main health ratios look like today, worked out from the books?',
$s$with bal as (
  select a.type, a.is_cash, sum(jl.debit - jl.credit) as dr
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and je.entry_date <= current_date
  group by a.type, a.is_cash
), yr as (
  select coalesce(sum(jl.credit - jl.debit) filter (where a.type = 'revenue'), 0) as revenue,
    coalesce(sum(jl.debit - jl.credit) filter (where a.type = 'expense'), 0) as costs
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date > current_date - interval '12 months' and je.entry_date <= current_date
), x as (
  select
    (select coalesce(sum(dr), 0) from bal where type = 'asset') as assets,
    (select coalesce(-sum(dr), 0) from bal where type = 'liability') as liabilities,
    (select coalesce(sum(dr), 0) from bal where type = 'asset' and is_cash) as cash,
    (select revenue from yr) as revenue, (select costs from yr) as costs,
    (select coalesce(sum(coalesce(base_amount, amount) * greatest(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0), 0) / nullif(amount, 0)), 0)
       from accounting.invoices where tenant_id = $1 and status in ('sent', 'partial')) as owed_to_us,
    (select coalesce(sum(coalesce(base_amount, amount) * greatest(amount - coalesce(amount_paid, 0), 0) / nullif(amount, 0)), 0)
       from accounting.bills where tenant_id = $1 and status not in ('draft', 'void', 'paid')) as we_owe_suppliers
)
select ratio, value, unit, meaning from x cross join lateral (values
  (1, 'Cash against what you owe', round(cash / nullif(liabilities, 0), 2), 'times', 'How many times your cash covers everything you owe'),
  (2, 'Debt to net worth', case when assets - liabilities > 0 then round(liabilities / (assets - liabilities), 2) end, 'times', 'What you owe for every 1 the owners have in the business'),
  (3, 'Net profit margin (12 months)', round(100 * (revenue - costs) / nullif(revenue, 0), 1), '%', 'Profit kept from every 100 of income'),
  (4, 'Return on net worth (12 months)', case when assets - liabilities > 0 then round(100 * (revenue - costs) / (assets - liabilities), 1) end, '%', 'Profit made on the owners'' money in the business'),
  (5, 'Return on assets (12 months)', round(100 * (revenue - costs) / nullif(assets, 0), 1), '%', 'Profit made on everything the business owns'),
  (6, 'Days to get paid', round(365 * owed_to_us / nullif(revenue, 0)), 'days', 'How long customers take to pay, on average'),
  (7, 'Days to pay suppliers', round(365 * we_owe_suppliers / nullif(costs, 0)), 'days', 'How long you take to pay suppliers, on average'),
  (8, 'Months of cash at current spending', round(cash / nullif(costs / 12, 0), 1), 'months', 'How long cash lasts if no more money came in')
) v(ord, ratio, value, unit, meaning)
order by ord$s$,
$s$with yr as (
  select coalesce(sum(jl.credit - jl.debit) filter (where a.type = 'revenue'), 0) as revenue,
    coalesce(sum(jl.debit - jl.credit) filter (where a.type = 'expense'), 0) as costs
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.type in ('revenue', 'expense')
    and je.entry_date > current_date - interval '12 months' and je.entry_date <= current_date
), bal as (
  select coalesce(sum(jl.debit - jl.credit) filter (where a.type = 'asset' and a.is_cash), 0) as cash,
    coalesce(sum(jl.credit - jl.debit) filter (where a.type = 'liability'), 0) as liabilities
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and je.entry_date <= current_date
)
select 'Net profit margin over the last 12 months: ' || coalesce(round(100 * (revenue - costs) / nullif(revenue, 0), 1)::text || '%', 'not available (no income)') || '. '
  || case when cash <= 0 then 'Cash on the books is zero or below (' || to_char(cash, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ').'
     else 'Cash covers what you owe ' || coalesce(round(cash / nullif(liabilities, 0), 2)::text || ' times', 'fully (nothing owed)')
       || '. Cash lasts ' || coalesce(round(cash / nullif(costs / 12, 0), 1)::text || ' months at current spending.', 'indefinitely with no spending recorded.') end
from yr, bal$s$,
'[{"key":"ratio","label":"Ratio","type":"text"},{"key":"value","label":"Value","type":"number"},{"key":"unit","label":"Unit","type":"text"},{"key":"meaning","label":"What it means","type":"text"}]'::jsonb,
'accounting.journal_lines', 204)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:debt_maturity', 'finance', 'Money', 'Debt maturity schedule',
'When does each loan, bank facility and lease fall due, and how much is owed on it?',
$s$select lender, kind, limit_amount, owed, rate, matures,
  case when matures is not null then (extract(year from age(matures, current_date)) * 12 + extract(month from age(matures, current_date)))::int end as months_left
from (
  select f.lender, initcap(replace(f.kind, '_', ' ')) as kind, f.limit_amount, coalesce(f.drawn, 0) as owed, f.rate, f.maturity as matures
  from treasury.facilities f where f.tenant_id = $1
  union all
  select coalesce(l.lessor, l.name), 'Lease', null::numeric, sum(lp.payment), l.annual_rate, max(lp.period_end)
  from accounting.leases l
  join accounting.lease_periods lp on lp.lease_id = l.id and lp.tenant_id = $1
  where l.tenant_id = $1 and lp.payment_date > current_date
  group by l.id, l.lessor, l.name, l.annual_rate
) d
order by matures nulls last, owed desc limit 50$s$,
$s$with d as (
  select coalesce(f.drawn, 0) as owed, f.maturity as matures from treasury.facilities f where f.tenant_id = $1
  union all
  select lp.payment, l2.last_end
  from accounting.lease_periods lp
  join (select lease_id, max(period_end) as last_end from accounting.lease_periods where tenant_id = $1 group by lease_id) l2 on l2.lease_id = lp.lease_id
  where lp.tenant_id = $1 and lp.payment_date > current_date
)
select case when count(*) = 0 then 'No loans, bank facilities or leases are recorded.'
  else 'Total owed: ' || to_char(sum(owed), 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || '. '
    || to_char(coalesce(sum(owed) filter (where matures < current_date), 0), 'FM999,999,999,990') || ' is past its maturity date; '
    || to_char(coalesce(sum(owed) filter (where matures between current_date and current_date + 365), 0), 'FM999,999,999,990') || ' falls due in the next 12 months; '
    || to_char(coalesce(sum(owed) filter (where matures is null), 0), 'FM999,999,999,990') || ' has no maturity date recorded.' end
from d$s$,
'[{"key":"lender","label":"Lender","type":"text"},{"key":"kind","label":"Type","type":"text"},{"key":"limit_amount","label":"Facility limit","type":"money"},{"key":"owed","label":"Owed now / lease payments left","type":"money"},{"key":"rate","label":"Interest rate","type":"pct"},{"key":"matures","label":"Matures on","type":"date"},{"key":"months_left","label":"Months left","type":"number"}]'::jsonb,
'treasury.facilities', 205)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:cash_waterfall', 'finance', 'Money', 'Monthly cash flow waterfall',
'Each month, how did cash move from the opening balance to the closing balance, and where did it come from and go?',
$s$with e as (
  select je.entry_date, coalesce(je.source_type, 'manual') as st, sum(jl.debit - jl.credit) as net
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.is_cash and je.entry_date <= current_date
  group by je.id, je.entry_date, je.source_type
  having sum(jl.debit - jl.credit) <> 0
), c as (
  select entry_date, net,
    case when st in ('payment', 'invoice', 'revenue') and net > 0 then 'customers'
         when st in ('payment', 'bill', 'vendor_credit') and net < 0 then 'suppliers'
         when st like 'payroll%' or st like 'hr\_%' then 'staff'
         when st in ('expense', 'prepayment') then 'spending'
         when net > 0 then 'other_in' else 'other_out' end as cat
  from e
), m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
), o as (
  select coalesce(sum(net), 0) as v from e where entry_date < date_trunc('month', current_date) - interval '11 months'
), agg as (
  select m.ms,
    coalesce(sum(c.net) filter (where c.cat = 'customers'), 0) as from_customers,
    coalesce(sum(c.net) filter (where c.cat = 'suppliers'), 0) as to_suppliers,
    coalesce(sum(c.net) filter (where c.cat = 'staff'), 0) as staff,
    coalesce(sum(c.net) filter (where c.cat = 'spending'), 0) as spending,
    coalesce(sum(c.net) filter (where c.cat = 'other_in'), 0) as other_in,
    coalesce(sum(c.net) filter (where c.cat = 'other_out'), 0) as other_out,
    coalesce(sum(c.net), 0) as net
  from m left join c on date_trunc('month', c.entry_date) = m.ms
  group by m.ms
)
select to_char(ms, 'Mon YYYY') as month,
  (select v from o) + coalesce(sum(net) over (order by ms rows between unbounded preceding and 1 preceding), 0) as opening,
  from_customers, to_suppliers, staff, spending, other_in, other_out,
  (select v from o) + sum(net) over (order by ms) as closing
from agg order by ms desc$s$,
$s$with e as (
  select je.entry_date, coalesce(je.source_type, 'manual') as st, sum(jl.debit - jl.credit) as net
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.is_cash and je.entry_date <= current_date
  group by je.id, je.entry_date, je.source_type
)
select 'Cash went from ' || to_char(coalesce(sum(net) filter (where entry_date < (date_trunc('month', current_date) - interval '11 months')), 0), 'FM999,999,999,990')
  || ' at the start of ' || to_char(date_trunc('month', current_date) - interval '11 months', 'Mon YYYY') || ' to ' || to_char(coalesce(sum(net), 0), 'FM999,999,999,990')
  || ' ' || accounting.base_currency($1) || ' now. Over those 12 months customers paid in '
  || to_char(coalesce(sum(net) filter (where entry_date >= date_trunc('month', current_date) - interval '11 months' and st in ('payment', 'invoice', 'revenue') and net > 0), 0), 'FM999,999,999,990')
  || ' and suppliers were paid ' || to_char(coalesce(-sum(net) filter (where entry_date >= date_trunc('month', current_date) - interval '11 months' and st in ('payment', 'bill', 'vendor_credit') and net < 0), 0), 'FM999,999,999,990') || '.'
from e$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"opening","label":"Opening cash","type":"money"},{"key":"from_customers","label":"From customers","type":"money"},{"key":"to_suppliers","label":"To suppliers","type":"money"},{"key":"staff","label":"Staff pay and claims","type":"money"},{"key":"spending","label":"Other spending","type":"money"},{"key":"other_in","label":"Other money in","type":"money"},{"key":"other_out","label":"Other money out","type":"money"},{"key":"closing","label":"Closing cash","type":"money"}]'::jsonb,
'accounting.journal_lines', 206)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:tax_provision', 'finance', 'Tax', 'Income tax provision and rate',
'How much income tax has been provided for each period, and what is the effective tax rate on profit?',
$s$select to_char(p.period_start, 'DD Mon YYYY') || ' to ' || to_char(p.period_end, 'DD Mon YYYY') as period,
  p.profit_before_tax, p.taxable_profit, coalesce(p.losses_utilised, 0) as losses_used, p.rate as tax_rate, p.current_tax as tax_provided,
  round(100 * p.current_tax / nullif(p.profit_before_tax, 0), 1) as effective_rate
from accounting.tax_periods p
where p.tenant_id = $1
order by p.period_end desc limit 50$s$,
$s$with p as (select count(*) as n, coalesce(sum(current_tax), 0) as total from accounting.tax_periods where tenant_id = $1),
l as (select current_tax, profit_before_tax, rate from accounting.tax_periods where tenant_id = $1 order by period_end desc limit 1)
select case when p.n = 0 then 'No income tax periods have been worked out yet.'
  else 'Latest period: tax of ' || to_char(l.current_tax, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ' on profit before tax of '
    || to_char(l.profit_before_tax, 'FM999,999,999,990') || ' (' || coalesce(round(100 * l.current_tax / nullif(l.profit_before_tax, 0), 1)::text || '% effective rate', 'no effective rate, no profit')
    || ', ' || coalesce(l.rate::text, '?') || '% headline rate). Tax provided across ' || p.n || ' period(s): ' || to_char(p.total, 'FM999,999,999,990') || '.' end
from p left join l on true$s$,
'[{"key":"period","label":"Period","type":"text"},{"key":"profit_before_tax","label":"Profit before tax","type":"money"},{"key":"taxable_profit","label":"Taxable profit","type":"money"},{"key":"losses_used","label":"Past losses used","type":"money"},{"key":"tax_rate","label":"Headline tax rate","type":"pct"},{"key":"tax_provided","label":"Tax provided","type":"money"},{"key":"effective_rate","label":"Effective rate","type":"pct"}]'::jsonb,
'accounting.tax_periods', 209)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

-- ===================== REVENUE =====================

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:sub_revenue_mix', 'subscriptions', 'Subscriptions', 'Subscription revenue by plan',
'Which plans bring in the monthly recurring revenue from live subscriptions?',
$s$with s as (
  select s.id, s.mrr * case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as mrr
  from billing.subscriptions s where s.tenant_id = $1 and s.status in ('active', 'past_due')
), l as (
  select sl.subscription_id, sl.plan_id, coalesce(sl.quantity, 1) * coalesce(sl.unit_price, 0) as amt
  from billing.subscription_lines sl where sl.tenant_id = $1
), lt as (
  select subscription_id, sum(amt) as tot, count(*) as n from l group by subscription_id
), x as (
  select coalesce(p.name, '(no plan)') as plan, coalesce(p.interval_unit, '') as unit, s.id as sid,
    case when lt.tot > 0 then s.mrr * l.amt / lt.tot when lt.n > 0 then s.mrr / lt.n else s.mrr end as mrr
  from s left join l on l.subscription_id = s.id left join lt on lt.subscription_id = s.id
  left join billing.plans p on p.id = l.plan_id and p.tenant_id = $1
)
select plan, case unit when 'week' then 'Weekly' when 'month' then 'Monthly' when 'year' then 'Yearly' when 'day' then 'Daily' else '' end as billed,
  count(distinct sid) as subscriptions, round(sum(mrr), 2) as mrr, round(12 * sum(mrr), 2) as yearly,
  round(100 * sum(mrr) / nullif(sum(sum(mrr)) over (), 0), 1) as share
from x group by plan, unit order by sum(mrr) desc limit 50$s$,
$s$with s as (
  select s.mrr * case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as mrr
  from billing.subscriptions s where s.tenant_id = $1 and s.status in ('active', 'past_due')
)
select case when count(*) = 0 then 'No live subscriptions.'
  else count(*) || ' live subscription(s) bring in ' || to_char(coalesce(sum(mrr), 0), 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' a month (' || to_char(12 * coalesce(sum(mrr), 0), 'FM999,999,999,990') || ' a year).' end
from s$s$,
'[{"key":"plan","label":"Plan","type":"text"},{"key":"billed","label":"Billed","type":"text"},{"key":"subscriptions","label":"Live subscriptions","type":"number"},{"key":"mrr","label":"Monthly recurring revenue","type":"money"},{"key":"yearly","label":"Yearly value","type":"money"},{"key":"share","label":"Share","type":"pct"}]'::jsonb,
'billing.subscriptions', 301)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:mrr_trend', 'subscriptions', 'Subscriptions', 'Monthly recurring revenue trend',
'How did monthly recurring revenue move each month: new, upgrades, downgrades and cancellations?',
$s$with fx as (
  select s.id, s.status,
    case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as rate,
    coalesce(s.activated_at::date, s.start_date) as began,
    case when s.status = 'cancelled' then coalesce(s.ended_at::date, s.end_date, current_date)
         when s.status = 'paused' then coalesce(s.paused_at::date, current_date) end as ended,
    case when coalesce(s.mrr, 0) > 0 then s.mrr else coalesce((select e.mrr_before from billing.events e
      where e.tenant_id = $1 and e.subscription_id = s.id and e.movement in ('churn', 'contraction') order by e.at desc limit 1), 0) end as mrr
  from billing.subscriptions s where s.tenant_id = $1
), m as (
  select (date_trunc('month', current_date) - make_interval(months => k))::date as ms from generate_series(0, 11) k
), ev as (
  select date_trunc('month', e.at)::date as ms, e.movement, (coalesce(e.mrr_after, 0) - coalesce(e.mrr_before, 0)) * fx.rate as delta
  from billing.events e join fx on fx.id = e.subscription_id
  where e.tenant_id = $1 and e.movement is not null and e.at >= date_trunc('month', current_date) - interval '11 months'
)
select to_char(m.ms, 'Mon YYYY') as month,
  coalesce(sum(ev.delta) filter (where ev.movement in ('new', 'reactivation')), 0) as new_mrr,
  coalesce(sum(ev.delta) filter (where ev.movement = 'expansion'), 0) as expansion,
  coalesce(sum(ev.delta) filter (where ev.movement = 'contraction'), 0) as contraction,
  coalesce(sum(ev.delta) filter (where ev.movement = 'churn'), 0) as churned,
  coalesce(sum(ev.delta), 0) as net_change,
  (select coalesce(sum(fx.mrr * fx.rate), 0) from fx
    where fx.status not in ('trialing', 'draft') and fx.began <= (m.ms + interval '1 month - 1 day')::date
      and (fx.ended is null or fx.ended > (m.ms + interval '1 month - 1 day')::date)) as ending_mrr
from m left join ev on ev.ms = m.ms
group by m.ms order by m.ms desc$s$,
$s$with fx as (
  select s.id, s.status, s.mrr,
    case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as rate
  from billing.subscriptions s where s.tenant_id = $1
), ev as (
  select e.movement, (coalesce(e.mrr_after, 0) - coalesce(e.mrr_before, 0)) * fx.rate as delta
  from billing.events e join fx on fx.id = e.subscription_id
  where e.tenant_id = $1 and e.movement is not null and e.at >= date_trunc('month', current_date) - interval '11 months'
)
select 'Monthly recurring revenue is ' || to_char((select coalesce(sum(mrr * rate), 0) from fx where status in ('active', 'past_due')), 'FM999,999,999,990') || ' '
  || accounting.base_currency($1) || '. Over the last 12 months: new ' || to_char(coalesce(sum(delta) filter (where movement in ('new', 'reactivation')), 0), 'FM999,999,990')
  || ', upgrades ' || to_char(coalesce(sum(delta) filter (where movement = 'expansion'), 0), 'FM999,999,990')
  || ', downgrades and pauses ' || to_char(coalesce(sum(delta) filter (where movement = 'contraction'), 0), 'FM999,999,990')
  || ', cancellations ' || to_char(coalesce(sum(delta) filter (where movement = 'churn'), 0), 'FM999,999,990') || '.'
from ev$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"new_mrr","label":"New","type":"money"},{"key":"expansion","label":"Upgrades and resumes","type":"money"},{"key":"contraction","label":"Downgrades and pauses","type":"money"},{"key":"churned","label":"Cancelled","type":"money"},{"key":"net_change","label":"Net change","type":"money"},{"key":"ending_mrr","label":"Recurring revenue at month end","type":"money"}]'::jsonb,
'billing.subscriptions', 302)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:cohort_retention', 'revenue', 'Customers', 'Customer cohort retention',
'Of the customers who first bought in each month, how many came back and how many are still buying?',
$s$with i as (
  select coalesce(customer_id::text, lower(trim(customer_name))) as ck, invoice_date, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
    and coalesce(customer_id::text, nullif(trim(customer_name), '')) is not null
), f as (
  select ck, min(date_trunc('month', invoice_date))::date as cohort from i group by ck
), j as (
  select f.cohort, f.ck, i.invoice_date, i.amt,
    ((extract(year from date_trunc('month', i.invoice_date)) - extract(year from f.cohort)) * 12
      + extract(month from date_trunc('month', i.invoice_date)) - extract(month from f.cohort))::int as k
  from f join i on i.ck = f.ck
)
select to_char(cohort, 'Mon YYYY') as cohort, count(distinct ck) as customers,
  case when cohort + interval '3 months' <= date_trunc('month', current_date)
    then round(100.0 * count(distinct ck) filter (where k between 1 and 3) / count(distinct ck), 1) end as back_1_3m,
  case when cohort + interval '6 months' <= date_trunc('month', current_date)
    then round(100.0 * count(distinct ck) filter (where k between 4 and 6) / count(distinct ck), 1) end as back_4_6m,
  case when cohort + interval '12 months' <= date_trunc('month', current_date)
    then round(100.0 * count(distinct ck) filter (where k between 7 and 12) / count(distinct ck), 1) end as back_7_12m,
  round(100.0 * count(distinct ck) filter (where invoice_date > current_date - 90) / count(distinct ck), 1) as active_90d,
  sum(amt) as revenue
from j
where cohort >= date_trunc('month', current_date) - interval '23 months'
group by cohort order by cohort desc limit 24$s$,
$s$with i as (
  select coalesce(customer_id::text, lower(trim(customer_name))) as ck, invoice_date
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
    and coalesce(customer_id::text, nullif(trim(customer_name), '')) is not null
), f as (
  select ck, min(date_trunc('month', invoice_date))::date as cohort from i group by ck
), c as (
  select f.ck, bool_or(date_trunc('month', i.invoice_date) > f.cohort and date_trunc('month', i.invoice_date) <= f.cohort + interval '3 months') as back
  from f join i on i.ck = f.ck
  where f.cohort >= date_trunc('month', current_date) - interval '23 months' and f.cohort + interval '3 months' <= date_trunc('month', current_date)
  group by f.ck
)
select case when count(*) = 0 then 'Not enough history yet: no first-time customers from at least 3 months ago in the last 2 years.'
  else round(100.0 * count(*) filter (where back) / count(*), 1) || '% of the ' || count(*) || ' new customers from the last 2 years (at least 3 months ago) bought again within 3 months.' end
from c$s$,
'[{"key":"cohort","label":"First bought in","type":"text"},{"key":"customers","label":"New customers","type":"number"},{"key":"back_1_3m","label":"Bought again in months 1-3","type":"pct"},{"key":"back_4_6m","label":"Bought in months 4-6","type":"pct"},{"key":"back_7_12m","label":"Bought in months 7-12","type":"pct"},{"key":"active_90d","label":"Bought in last 90 days","type":"pct"},{"key":"revenue","label":"Revenue to date","type":"money"}]'::jsonb,
'accounting.invoices', 303)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:recognition_pipeline', 'revenue', 'Revenue and contracts', 'Revenue recognition pipeline',
'How much contract revenue has been recognised, and how much is still to be recognised month by month?',
$s$select to_char(date_trunc('month', rl.period), 'Mon YYYY') as month,
  coalesce(sum(coalesce(rl.base_amount, rl.amount)) filter (where rl.posted_at is not null), 0) as recognised,
  coalesce(sum(coalesce(rl.base_amount, rl.amount)) filter (where rl.posted_at is null and rl.recognise_on < current_date), 0) as overdue,
  coalesce(sum(coalesce(rl.base_amount, rl.amount)) filter (where rl.posted_at is null and (rl.recognise_on is null or rl.recognise_on >= current_date)), 0) as to_recognise,
  count(distinct rl.revenue_contract_id) as contracts
from revenue.recognition_lines rl
join revenue.revenue_contracts rc on rc.id = rl.revenue_contract_id and rc.tenant_id = $1
where rl.tenant_id = $1 and rc.status <> 'cancelled'
  and rl.period >= date_trunc('month', current_date) - interval '12 months'
group by date_trunc('month', rl.period)
order by date_trunc('month', rl.period) limit 50$s$,
$s$with x as (
  select coalesce(sum(coalesce(rl.base_amount, rl.amount)) filter (where rl.posted_at is null), 0) as left_total,
    coalesce(sum(coalesce(rl.base_amount, rl.amount)) filter (where rl.posted_at is null and rl.recognise_on < current_date), 0) as overdue,
    count(distinct rl.revenue_contract_id) filter (where rl.posted_at is null) as contracts
  from revenue.recognition_lines rl
  join revenue.revenue_contracts rc on rc.id = rl.revenue_contract_id and rc.tenant_id = $1
  where rl.tenant_id = $1 and rc.status <> 'cancelled'
)
select case when left_total = 0 then 'Nothing is waiting to be recognised.'
  else to_char(left_total, 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ' is still to be recognised across ' || contracts || ' contract(s)'
    || case when overdue > 0 then '; ' || to_char(overdue, 'FM999,999,999,990') || ' of it was due before today but has not been posted.' else '.' end end
from x$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"recognised","label":"Recognised","type":"money"},{"key":"overdue","label":"Due but not posted","type":"money"},{"key":"to_recognise","label":"Still to recognise","type":"money"},{"key":"contracts","label":"Contracts","type":"number"}]'::jsonb,
'revenue.recognition_lines', 304)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:nrr', 'revenue', 'Customers', 'Revenue kept from existing customers (NRR)',
'Customers who bought in a quarter a year ago: how much are they spending now compared with then?',
$s$with i as (
  select coalesce(customer_id::text, lower(trim(customer_name))) as ck, invoice_date, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
    and coalesce(customer_id::text, nullif(trim(customer_name), '')) is not null
), q as (
  select (date_trunc('quarter', current_date) - make_interval(months => 3 * k))::date as qs from generate_series(0, 7) k
), base as (
  select q.qs, i.ck, sum(i.amt) as then_rev
  from q join i on i.invoice_date >= q.qs - interval '12 months' and i.invoice_date < q.qs - interval '9 months'
  group by q.qs, i.ck
), now_rev as (
  select b.qs, b.ck, b.then_rev, coalesce((select sum(i.amt) from i where i.ck = b.ck and i.invoice_date >= b.qs and i.invoice_date < b.qs + interval '3 months'), 0) as now_rev
  from base b
)
select 'Q' || extract(quarter from q.qs) || ' ' || extract(year from q.qs) || case when q.qs = date_trunc('quarter', current_date) then ' (to date)' else '' end as quarter,
  count(n.ck) as customers_year_ago,
  count(n.ck) filter (where n.now_rev > 0) as still_buying,
  coalesce(sum(n.then_rev), 0) as revenue_year_ago,
  coalesce(sum(n.now_rev), 0) as revenue_now,
  round(100 * sum(n.now_rev) / nullif(sum(n.then_rev), 0), 1) as nrr
from q left join now_rev n on n.qs = q.qs
group by q.qs order by q.qs desc$s$,
$s$with i as (
  select coalesce(customer_id::text, lower(trim(customer_name))) as ck, invoice_date, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date is not null
    and coalesce(customer_id::text, nullif(trim(customer_name), '')) is not null
), p as (select (date_trunc('quarter', current_date) - interval '3 months')::date as qs),
b as (
  select i.ck, sum(i.amt) as then_rev from i, p
  where i.invoice_date >= p.qs - interval '12 months' and i.invoice_date < p.qs - interval '9 months' group by i.ck
), n as (
  select b.ck, b.then_rev, coalesce((select sum(i.amt) from i, p where i.ck = b.ck and i.invoice_date >= p.qs and i.invoice_date < p.qs + interval '3 months'), 0) as now_rev from b
)
select case when count(*) = 0 then 'No customers bought in the same quarter a year before the last full quarter, so revenue kept cannot be worked out yet.'
  else 'Last full quarter (Q' || extract(quarter from (select qs from p)) || ' ' || extract(year from (select qs from p)) || '): customers from a year earlier spent '
    || coalesce(round(100 * sum(now_rev) / nullif(sum(then_rev), 0), 1)::text, '0') || '% of what they spent then; '
    || count(*) filter (where now_rev > 0) || ' of ' || count(*) || ' are still buying.' end
from n$s$,
'[{"key":"quarter","label":"Quarter","type":"text"},{"key":"customers_year_ago","label":"Customers a year earlier","type":"number"},{"key":"still_buying","label":"Still buying","type":"number"},{"key":"revenue_year_ago","label":"Their revenue a year earlier","type":"money"},{"key":"revenue_now","label":"Their revenue this quarter","type":"money"},{"key":"nrr","label":"Revenue kept","type":"pct"}]'::jsonb,
'accounting.invoices', 305)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:contract_pipeline', 'revenue', 'Revenue and contracts', 'Customer contract pipeline',
'How many customer contracts and how much value sit at each stage, and how much is up for renewal soon?',
$s$with c as (
  select c.status, c.end_date, c.auto_renew,
    coalesce(c.value, 0) * case when coalesce(c.currency, accounting.base_currency($1)) = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = c.currency order by er.rate_date desc limit 1), 1) end as v
  from revenue.contracts c where c.tenant_id = $1 and c.kind = 'customer'
)
select initcap(replace(status, '_', ' ')) as stage, count(*) as contracts, sum(v) as total_value,
  count(*) filter (where status = 'active' and end_date between current_date and current_date + 90) as ending_90d,
  coalesce(sum(v) filter (where status = 'active' and end_date between current_date and current_date + 90), 0) as value_ending_90d,
  count(*) filter (where status = 'active' and end_date between current_date and current_date + 90 and auto_renew) as auto_renew_90d
from c group by status
order by case status when 'draft' then 1 when 'in_review' then 2 when 'approved' then 3 when 'out_for_signature' then 4
  when 'active' then 5 when 'expired' then 6 when 'terminated' then 7 else 8 end
limit 50$s$,
$s$with c as (
  select c.status, c.end_date, c.auto_renew,
    coalesce(c.value, 0) * case when coalesce(c.currency, accounting.base_currency($1)) = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = c.currency order by er.rate_date desc limit 1), 1) end as v
  from revenue.contracts c where c.tenant_id = $1 and c.kind = 'customer'
)
select case when count(*) = 0 then 'No customer contracts recorded.'
  else count(*) filter (where status in ('draft', 'in_review', 'approved', 'out_for_signature')) || ' contract(s) worth '
    || to_char(coalesce(sum(v) filter (where status in ('draft', 'in_review', 'approved', 'out_for_signature')), 0), 'FM999,999,999,990') || ' ' || accounting.base_currency($1)
    || ' are on the way to signature; ' || count(*) filter (where status = 'active') || ' active worth '
    || to_char(coalesce(sum(v) filter (where status = 'active'), 0), 'FM999,999,999,990') || '. '
    || count(*) filter (where status = 'active' and end_date between current_date and current_date + 90) || ' active contract(s) end in the next 90 days ('
    || count(*) filter (where status = 'active' and end_date between current_date and current_date + 90 and auto_renew) || ' set to renew automatically).' end
from c$s$,
'[{"key":"stage","label":"Stage","type":"text"},{"key":"contracts","label":"Contracts","type":"number"},{"key":"total_value","label":"Total value","type":"money"},{"key":"ending_90d","label":"Ending in 90 days","type":"number"},{"key":"value_ending_90d","label":"Value ending in 90 days","type":"money"},{"key":"auto_renew_90d","label":"Of those, auto-renew","type":"number"}]'::jsonb,
'revenue.contracts', 306)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:concentration', 'revenue', 'Customers', 'Customer concentration risk',
'How much of the last 12 months'' sales depends on the biggest customers?',
$s$with i as (
  select coalesce(customer_id::text, lower(trim(coalesce(customer_name, '(no name)')))) as ck, coalesce(customer_name, '(no name)') as name, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date > current_date - interval '12 months' and invoice_date <= current_date
), c as (
  select ck, max(name) as customer, sum(amt) as revenue from i group by ck
), t as (select sum(revenue) as tot from c)
select row_number() over (order by revenue desc) as rank, customer, revenue,
  round(100 * revenue / nullif(t.tot, 0), 1) as share,
  round(100 * sum(revenue) over (order by revenue desc rows between unbounded preceding and current row) / nullif(t.tot, 0), 1) as cumulative_share
from c, t order by revenue desc limit 20$s$,
$s$with i as (
  select coalesce(customer_id::text, lower(trim(coalesce(customer_name, '(no name)')))) as ck, coalesce(base_amount, amount) as amt
  from accounting.invoices
  where tenant_id = $1 and status not in ('draft', 'void') and invoice_date > current_date - interval '12 months' and invoice_date <= current_date
), c as (
  select ck, sum(amt) as revenue, row_number() over (order by sum(amt) desc) as rn from i group by ck
), r as (
  select rn, revenue, sum(revenue) over (order by rn) as cum, sum(revenue) over () as tot from c
)
select case when count(*) = 0 or max(tot) = 0 then 'No sales in the last 12 months.'
  else 'Biggest customer: ' || round(100 * max(revenue) filter (where rn = 1) / max(tot), 1) || '% of sales in the last 12 months. Top 5: '
    || round(100 * coalesce(max(cum) filter (where rn = least(5, (select count(*) from c))), 0) / max(tot), 1) || '%. '
    || (count(*) filter (where cum - revenue < 0.8 * tot)) || ' of ' || count(*) || ' customers make up 80% of sales.' end
from r$s$,
'[{"key":"rank","label":"Rank","type":"number"},{"key":"customer","label":"Customer","type":"text"},{"key":"revenue","label":"Sales, last 12 months","type":"money"},{"key":"share","label":"Share of sales","type":"pct"},{"key":"cumulative_share","label":"Running share","type":"pct"}]'::jsonb,
'accounting.invoices', 307)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:plan_performance', 'subscriptions', 'Subscriptions', 'Plan and price performance',
'For each subscription plan: how many are live, how many cancelled, what it earns, and how far prices charged sit below list price?',
$s$with fx as (
  select s.id, s.status, s.currency, s.mrr * case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as mrr
  from billing.subscriptions s where s.tenant_id = $1
), l as (
  select sl.subscription_id, sl.plan_id, sl.unit_price, coalesce(sl.quantity, 1) * coalesce(sl.unit_price, 0) as amt
  from billing.subscription_lines sl where sl.tenant_id = $1
), lt as (
  select subscription_id, sum(amt) as tot, count(*) as n from l group by subscription_id
), x as (
  select l.plan_id, fx.id as sid, fx.status,
    case when fx.status in ('active', 'past_due') then case when lt.tot > 0 then fx.mrr * l.amt / lt.tot else fx.mrr / lt.n end else 0 end as mrr,
    case when pp.price > 0 then 100 * (1 - l.unit_price / pp.price) end as discount
  from l join fx on fx.id = l.subscription_id join lt on lt.subscription_id = l.subscription_id
  left join billing.plan_prices pp on pp.plan_id = l.plan_id and pp.tenant_id = $1 and pp.currency = fx.currency
)
select p.name as plan,
  case p.interval_unit when 'week' then 'Weekly' when 'month' then 'Monthly' when 'year' then 'Yearly' when 'day' then 'Daily' else coalesce(p.interval_unit, '') end as billed,
  (select pp.price from billing.plan_prices pp where pp.plan_id = p.id and pp.tenant_id = $1 and pp.currency = accounting.base_currency($1) limit 1) as list_price,
  count(distinct x.sid) filter (where x.status in ('active', 'past_due')) as live,
  count(distinct x.sid) filter (where x.status = 'cancelled') as cancelled,
  round(100.0 * count(distinct x.sid) filter (where x.status = 'cancelled') / nullif(count(distinct x.sid), 0), 1) as churn_pct,
  round(coalesce(sum(x.mrr), 0), 2) as mrr,
  round(avg(x.discount), 1) as avg_discount
from billing.plans p left join x on x.plan_id = p.id
where p.tenant_id = $1
group by p.id, p.name, p.interval_unit
order by coalesce(sum(x.mrr), 0) desc, p.name limit 50$s$,
$s$with x as (
  select p.name, count(distinct sl.subscription_id) filter (where s.status in ('active', 'past_due')) as live,
    count(distinct sl.subscription_id) filter (where s.status = 'cancelled') as cancelled,
    count(distinct sl.subscription_id) as total
  from billing.plans p
  left join billing.subscription_lines sl on sl.plan_id = p.id and sl.tenant_id = $1
  left join billing.subscriptions s on s.id = sl.subscription_id and s.tenant_id = $1
  where p.tenant_id = $1 group by p.id, p.name
)
select case when count(*) = 0 then 'No subscription plans set up.'
  else count(*) || ' plan(s), ' || coalesce(sum(live), 0) || ' live and ' || coalesce(sum(cancelled), 0) || ' cancelled subscription line(s). Most popular: '
    || coalesce((select name || ' (' || live || ' live)' from x where live > 0 order by live desc limit 1), 'none live') || '.' end
from x$s$,
'[{"key":"plan","label":"Plan","type":"text"},{"key":"billed","label":"Billed","type":"text"},{"key":"list_price","label":"List price","type":"money"},{"key":"live","label":"Live","type":"number"},{"key":"cancelled","label":"Cancelled","type":"number"},{"key":"churn_pct","label":"Cancelled share","type":"pct"},{"key":"mrr","label":"Monthly recurring revenue","type":"money"},{"key":"avg_discount","label":"Avg. below list price","type":"pct"}]'::jsonb,
'billing.plans', 308)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:churn_drivers', 'subscriptions', 'Subscriptions', 'Downgrade and cancellation reasons',
'In the last 12 months, why did subscriptions cancel, pause or downgrade, and how much monthly revenue did each reason cost?',
$s$with e as (
  select case when e.movement = 'churn' then 'Cancelled' when e.kind = 'paused' then 'Paused' else 'Downgraded' end as change,
    coalesce(nullif(e.detail->>'reason', ''), nullif(s.churn_reason, ''), case when e.kind = 'paused' then 'paused' end, 'not given') as reason,
    (coalesce(e.mrr_before, 0) - coalesce(e.mrr_after, 0))
      * case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
        where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as lost
  from billing.events e join billing.subscriptions s on s.id = e.subscription_id and s.tenant_id = $1
  where e.tenant_id = $1 and e.movement in ('churn', 'contraction') and e.at >= current_date - interval '12 months'
)
select change, initcap(replace(reason, '_', ' ')) as reason, count(*) as subscriptions, sum(lost) as mrr_lost,
  round(100 * sum(lost) / nullif(sum(sum(lost)) over (), 0), 1) as share
from e group by change, reason order by sum(lost) desc limit 50$s$,
$s$with e as (
  select e.movement, e.kind, coalesce(nullif(e.detail->>'reason', ''), nullif(s.churn_reason, ''), case when e.kind = 'paused' then 'paused' end, 'not given') as reason,
    (coalesce(e.mrr_before, 0) - coalesce(e.mrr_after, 0))
      * case when s.currency = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
        where er.tenant_id = $1 and er.currency = s.currency order by er.rate_date desc limit 1), 1) end as lost
  from billing.events e join billing.subscriptions s on s.id = e.subscription_id and s.tenant_id = $1
  where e.tenant_id = $1 and e.movement in ('churn', 'contraction') and e.at >= current_date - interval '12 months'
)
select case when count(*) = 0 then 'No cancellations, pauses or downgrades in the last 12 months.'
  else count(*) filter (where movement = 'churn') || ' cancellation(s) and ' || count(*) filter (where movement = 'contraction') || ' downgrade(s) or pause(s) cost '
    || to_char(coalesce(sum(lost), 0), 'FM999,999,999,990') || ' ' || accounting.base_currency($1) || ' a month. Top reason: '
    || (select initcap(replace(reason, '_', ' ')) from e group by reason order by sum(lost) desc limit 1) || '.' end
from e$s$,
'[{"key":"change","label":"Change","type":"text"},{"key":"reason","label":"Reason","type":"text"},{"key":"subscriptions","label":"Subscriptions","type":"number"},{"key":"mrr_lost","label":"Monthly revenue lost","type":"money"},{"key":"share","label":"Share of loss","type":"pct"}]'::jsonb,
'billing.subscriptions', 309)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values (
'x:acv_trend', 'revenue', 'Revenue and contracts', 'Average yearly contract value',
'For signed customer contracts, what is the average value per contract year, quarter by quarter?',
$s$with c as (
  select date_trunc('quarter', c.start_date)::date as qs,
    coalesce(c.value, 0) * case when coalesce(c.currency, accounting.base_currency($1)) = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = c.currency order by er.rate_date desc limit 1), 1) end
      / greatest(coalesce((c.end_date - c.start_date) / 365.25, 1), 1) as acv
  from revenue.contracts c
  where c.tenant_id = $1 and c.kind = 'customer' and c.start_date is not null and coalesce(c.value, 0) > 0
    and (c.signed_at is not null or c.status in ('active', 'expired', 'terminated'))
)
select 'Q' || extract(quarter from qs) || ' ' || extract(year from qs) as quarter, count(*) as contracts,
  round(sum(acv), 2) as total_acv, round(avg(acv), 2) as avg_acv, round(max(acv), 2) as largest_acv
from c group by qs order by qs desc limit 12$s$,
$s$with c as (
  select c.start_date,
    coalesce(c.value, 0) * case when coalesce(c.currency, accounting.base_currency($1)) = accounting.base_currency($1) then 1 else coalesce((select er.rate from accounting.exchange_rates er
      where er.tenant_id = $1 and er.currency = c.currency order by er.rate_date desc limit 1), 1) end
      / greatest(coalesce((c.end_date - c.start_date) / 365.25, 1), 1) as acv
  from revenue.contracts c
  where c.tenant_id = $1 and c.kind = 'customer' and c.start_date is not null and coalesce(c.value, 0) > 0
    and (c.signed_at is not null or c.status in ('active', 'expired', 'terminated'))
)
select case when count(*) = 0 then 'No signed customer contracts with a value yet.'
  else 'Contracts starting in the last 12 months average ' || coalesce(to_char(avg(acv) filter (where start_date > current_date - interval '12 months'), 'FM999,999,999,990'), 'n/a')
    || ' ' || accounting.base_currency($1) || ' a year (' || count(*) filter (where start_date > current_date - interval '12 months') || ' contracts); the 12 months before averaged '
    || coalesce(to_char(avg(acv) filter (where start_date <= current_date - interval '12 months' and start_date > current_date - interval '24 months'), 'FM999,999,999,990'), 'n/a') || '.' end
from c$s$,
'[{"key":"quarter","label":"Contract start quarter","type":"text"},{"key":"contracts","label":"Contracts","type":"number"},{"key":"total_acv","label":"Total yearly value","type":"money"},{"key":"avg_acv","label":"Average yearly value","type":"money"},{"key":"largest_acv","label":"Largest yearly value","type":"money"}]'::jsonb,
'revenue.contracts', 310)
on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

-- ===================== report_plan =====================

update intelligence.report_plan set status='built', live_key=null, spec_key='x:revenue_vs_target', reason=null where heading='ACCOUNTING' and n=1;
update intelligence.report_plan set status='live', live_key='gross_margin', spec_key=null, reason=null where heading='ACCOUNTING' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:cash_burn', reason=null where heading='ACCOUNTING' and n=3;
update intelligence.report_plan set status='live', live_key='ar_aging', spec_key=null, reason=null where heading='ACCOUNTING' and n=4;
update intelligence.report_plan set status='live', live_key='top_customers', spec_key=null, reason=null where heading='ACCOUNTING' and n=5;
update intelligence.report_plan set status='live', live_key='expense_trend', spec_key=null, reason=null where heading='ACCOUNTING' and n=6;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:dso_monthly', reason=null where heading='ACCOUNTING' and n=7;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:dept_profit', reason=null where heading='ACCOUNTING' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:debt_cover', reason=null where heading='ACCOUNTING' and n=9;
update intelligence.report_plan set status='live', live_key='page:/dashboard/analytics/variance', spec_key=null, reason=null where heading='ACCOUNTING' and n=10;

update intelligence.report_plan set status='live', live_key='pnl_monthly', spec_key=null, reason=null where heading='FINANCE' and n=1;
update intelligence.report_plan set status='live', live_key='cash_13w', spec_key=null, reason=null where heading='FINANCE' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:budget_full_year', reason=null where heading='FINANCE' and n=3;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:key_ratios', reason=null where heading='FINANCE' and n=4;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:debt_maturity', reason=null where heading='FINANCE' and n=5;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:cash_waterfall', reason=null where heading='FINANCE' and n=6;
update intelligence.report_plan set status='not_possible', live_key=null, spec_key=null, reason='Cost of capital needs what investors and the market expect to earn on your shares, which the ERP does not hold; it only knows the interest rates on your own loans.' where heading='FINANCE' and n=7;
update intelligence.report_plan set status='live', live_key='ar_aging', spec_key=null, reason=null where heading='FINANCE' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:tax_provision', reason=null where heading='FINANCE' and n=9;
update intelligence.report_plan set status='live', live_key='ceo_brief', spec_key=null, reason=null where heading='FINANCE' and n=10;

update intelligence.report_plan set status='built', live_key=null, spec_key='x:sub_revenue_mix', reason=null where heading='REVENUE' and n=1;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:mrr_trend', reason=null where heading='REVENUE' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:cohort_retention', reason=null where heading='REVENUE' and n=3;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:recognition_pipeline', reason=null where heading='REVENUE' and n=4;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:nrr', reason=null where heading='REVENUE' and n=5;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:contract_pipeline', reason=null where heading='REVENUE' and n=6;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:concentration', reason=null where heading='REVENUE' and n=7;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:plan_performance', reason=null where heading='REVENUE' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:churn_drivers', reason=null where heading='REVENUE' and n=9;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:acv_trend', reason=null where heading='REVENUE' and n=10;

-- Report specs for HR, INVENTORY and CRM headings (report_plan audit).
-- Read-only SELECTs; $1 = company tenant uuid. Money in base currency.

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values

-- ===================== HR =====================
('x:hr_hiring_plan', 'hr', 'People', 'Headcount and hiring plan',
 'How many people does each department have now, who is joining or leaving, and how many places are we hiring for?',
$s$
with depts as (
  select d.id, d.name from hr.departments d where d.tenant_id = $1
  union all select null::uuid, 'No department'
), emp as (
  select e.department_id,
         count(*) filter (where e.start_date is null or e.start_date <= current_date) as people_now,
         count(*) filter (where e.start_date > current_date) as starting_soon,
         count(*) filter (where e.end_date between current_date and current_date + 90) as leaving_90d
  from hr.employees e
  where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
  group by e.department_id
), jobs as (
  select j.department_id,
         sum(j.openings) filter (where j.status = 'open') as open_jobs,
         sum(j.openings) filter (where j.status = 'draft') as draft_jobs
  from hr.jobs j where j.tenant_id = $1 group by j.department_id
), reqs as (
  select r.department_id, sum(r.openings) filter (where r.status in ('submitted','approved') and r.job_id is null) as requested
  from hr.job_requisitions r where r.tenant_id = $1 group by r.department_id
)
select dp.name as department,
       coalesce(e.people_now, 0) as people_now,
       coalesce(e.starting_soon, 0) as starting_soon,
       coalesce(e.leaving_90d, 0) as leaving_90d,
       coalesce(j.open_jobs, 0) as open_jobs,
       coalesce(r.requested, 0) + coalesce(j.draft_jobs, 0) as planned_not_open,
       coalesce(e.people_now, 0) + coalesce(e.starting_soon, 0) - coalesce(e.leaving_90d, 0)
         + coalesce(j.open_jobs, 0) + coalesce(r.requested, 0) + coalesce(j.draft_jobs, 0) as headcount_if_filled
from depts dp
left join emp e on e.department_id is not distinct from dp.id
left join jobs j on j.department_id is not distinct from dp.id
left join reqs r on r.department_id is not distinct from dp.id
where coalesce(e.people_now, 0) + coalesce(e.starting_soon, 0) + coalesce(j.open_jobs, 0)
      + coalesce(j.draft_jobs, 0) + coalesce(r.requested, 0) > 0
order by headcount_if_filled desc, department
limit 50
$s$,
$s$
select format('%s people on staff today, %s starting soon and %s leaving in the next 90 days. %s job places are open and %s more are planned (draft jobs or requests waiting for approval).',
  (select count(*) from hr.employees e where e.tenant_id = $1 and (e.start_date is null or e.start_date <= current_date) and (e.end_date is null or e.end_date >= current_date)),
  (select count(*) from hr.employees e where e.tenant_id = $1 and e.start_date > current_date and (e.end_date is null or e.end_date >= current_date)),
  (select count(*) from hr.employees e where e.tenant_id = $1 and e.end_date between current_date and current_date + 90),
  (select coalesce(sum(j.openings), 0) from hr.jobs j where j.tenant_id = $1 and j.status = 'open'),
  (select coalesce(sum(j.openings), 0) from hr.jobs j where j.tenant_id = $1 and j.status = 'draft')
    + (select coalesce(sum(r.openings), 0) from hr.job_requisitions r where r.tenant_id = $1 and r.status in ('submitted','approved') and r.job_id is null))
$s$,
'[{"key":"department","label":"Department","type":"text"},{"key":"people_now","label":"People now","type":"number"},{"key":"starting_soon","label":"Starting soon","type":"number"},{"key":"leaving_90d","label":"Leaving in 90 days","type":"number"},{"key":"open_jobs","label":"Open job places","type":"number"},{"key":"planned_not_open","label":"Planned, not yet open","type":"number"},{"key":"headcount_if_filled","label":"Headcount if all filled","type":"number"}]'::jsonb,
 'hr.employees', 101),

('x:hr_turnover_risk', 'hr', 'People', 'Turnover rate and risk by department',
 'Which departments are losing people fastest, how many leave in their first year, and how many key people are a flight risk?',
$s$
with depts as (
  select d.id, d.name from hr.departments d where d.tenant_id = $1
  union all select null::uuid, 'No department'
), agg as (
  select e.department_id,
         count(*) filter (where (e.start_date is null or e.start_date <= current_date) and (e.end_date is null or e.end_date >= current_date)) as now_n,
         count(*) filter (where (e.start_date is null or e.start_date <= current_date - 365) and (e.end_date is null or e.end_date >= current_date - 365)) as ago_n,
         count(*) filter (where e.end_date >= current_date - 365 and e.end_date < current_date) as leavers,
         count(*) filter (where e.end_date >= current_date - 365 and e.end_date < current_date and e.start_date > e.end_date - 365) as early_leavers,
         count(*) filter (where (e.end_date is null or e.end_date >= current_date) and t.probation_end_date >= current_date) as on_probation
  from hr.employees e
  left join hr.employment_terms t on t.employee_id = e.id and t.tenant_id = $1
  where e.tenant_id = $1
  group by e.department_id
), risk as (
  select x.department_id,
         count(*) filter (where k.incumbent_flight_risk = 'high') as high_risk,
         count(*) filter (where k.incumbent_flight_risk = 'medium') as med_risk
  from hr.key_roles k
  join hr.employees x on x.id = k.incumbent_id and x.tenant_id = $1
  where k.tenant_id = $1 and k.is_active and (x.end_date is null or x.end_date >= current_date)
  group by x.department_id
)
select dp.name as department,
       a.now_n as people_now,
       a.leavers as leavers_12m,
       round(100.0 * a.leavers / nullif((a.now_n + a.ago_n) / 2.0, 0), 1) as turnover_pct,
       a.early_leavers as left_in_first_year,
       a.on_probation,
       coalesce(r.high_risk, 0) as key_people_high_risk,
       coalesce(r.med_risk, 0) as key_people_medium_risk
from depts dp
join agg a on a.department_id is not distinct from dp.id
left join risk r on r.department_id is not distinct from dp.id
where a.now_n + a.leavers > 0
order by turnover_pct desc nulls last, leavers_12m desc, department
limit 50
$s$,
$s$
with x as (
  select count(*) filter (where (e.start_date is null or e.start_date <= current_date) and (e.end_date is null or e.end_date >= current_date)) as now_n,
         count(*) filter (where (e.start_date is null or e.start_date <= current_date - 365) and (e.end_date is null or e.end_date >= current_date - 365)) as ago_n,
         count(*) filter (where e.end_date >= current_date - 365 and e.end_date < current_date) as leavers
  from hr.employees e where e.tenant_id = $1
)
select format('%s people left in the last 12 months, a turnover rate of %s%% against an average headcount of %s. %s key roles have a holder marked high flight risk.',
  x.leavers, coalesce(round(100.0 * x.leavers / nullif((x.now_n + x.ago_n) / 2.0, 0), 1), 0), round((x.now_n + x.ago_n) / 2.0, 1),
  (select count(*) from hr.key_roles k where k.tenant_id = $1 and k.is_active and k.incumbent_flight_risk = 'high'))
from x
$s$,
'[{"key":"department","label":"Department","type":"text"},{"key":"people_now","label":"People now","type":"number"},{"key":"leavers_12m","label":"Left in last 12 months","type":"number"},{"key":"turnover_pct","label":"Turnover rate","type":"pct"},{"key":"left_in_first_year","label":"Left in first year","type":"number"},{"key":"on_probation","label":"On probation now","type":"number"},{"key":"key_people_high_risk","label":"Key people at high flight risk","type":"number"},{"key":"key_people_medium_risk","label":"Key people at medium flight risk","type":"number"}]'::jsonb,
 'hr.employees', 103),

('x:hr_top_performers', 'hr', 'People', 'High performer retention',
 'Are our best-rated people (4 or 5 out of 5) still here, and how long since they last had a pay rise?',
$s$
with r as (
  select distinct on (a.employee_id) a.employee_id, a.manager_rating as rating
  from hr.appraisals a
  where a.tenant_id = $1 and a.manager_rating is not null
  order by a.employee_id, coalesce(a.manager_submitted_at, a.updated_at) desc nulls last
), m as (
  select p.employee_id, p.manual_rating as rating from comp.positions p where p.tenant_id = $1 and p.manual_rating is not null
), top as (
  select coalesce(r.employee_id, m.employee_id) as employee_id, coalesce(r.rating, m.rating) as rating
  from r full join m on m.employee_id = r.employee_id
  where coalesce(r.rating, m.rating) >= 4
), pay as (
  select h.employee_id, max(h.effective_date) filter (where h.reason <> 'starting') as last_rise
  from comp.pay_history h where h.tenant_id = $1 group by h.employee_id
), risk as (
  select s.employee_id, case s.flight_risk when 'high' then 3 when 'medium' then 2 when 'low' then 1 end as lvl
  from hr.successors s where s.tenant_id = $1
  union all
  select k.incumbent_id, case k.incumbent_flight_risk when 'high' then 3 when 'medium' then 2 when 'low' then 1 end
  from hr.key_roles k where k.tenant_id = $1 and k.is_active and k.incumbent_id is not null
)
select btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as employee,
       e.job_title,
       coalesce(d.name, 'No department') as department,
       t.rating,
       case when e.end_date is not null and e.end_date < current_date then 'Left ' || to_char(e.end_date, 'DD Mon YYYY') else 'Still here' end as status,
       round((least(e.end_date, current_date) - e.start_date) / 365.25, 1) as years_service,
       p.last_rise as last_pay_rise,
       case when e.end_date is null or e.end_date >= current_date then (current_date - coalesce(p.last_rise, e.start_date)) / 30 end as months_without_rise,
       case (select max(x.lvl) from risk x where x.employee_id = e.id) when 3 then 'High' when 2 then 'Medium' when 1 then 'Low' else 'Not set' end as flight_risk
from top t
join hr.employees e on e.id = t.employee_id and e.tenant_id = $1
left join hr.departments d on d.id = e.department_id and d.tenant_id = $1
left join pay p on p.employee_id = e.id
order by (e.end_date is not null and e.end_date < current_date) desc, months_without_rise desc nulls last, employee
limit 50
$s$,
$s$
with r as (
  select distinct on (a.employee_id) a.employee_id, a.manager_rating as rating
  from hr.appraisals a where a.tenant_id = $1 and a.manager_rating is not null
  order by a.employee_id, coalesce(a.manager_submitted_at, a.updated_at) desc nulls last
), top as (
  select coalesce(r.employee_id, p.employee_id) as employee_id
  from r full join (select employee_id, manual_rating from comp.positions where tenant_id = $1 and manual_rating is not null) p on p.employee_id = r.employee_id
  where coalesce(r.rating, p.manual_rating) >= 4
), x as (
  select count(*) as n,
         count(*) filter (where e.end_date is not null and e.end_date < current_date and e.end_date >= current_date - 365) as left_12m,
         count(*) filter (where (e.end_date is null or e.end_date >= current_date)
            and coalesce((select max(h.effective_date) from comp.pay_history h where h.tenant_id = $1 and h.employee_id = e.id and h.reason <> 'starting'), e.start_date) < current_date - 365) as no_rise_12m
  from top t join hr.employees e on e.id = t.employee_id and e.tenant_id = $1
)
select case when x.n = 0 then 'No one has a rating of 4 or 5 yet. Complete appraisals (or set ratings in Compensation) to see high performers.'
  else format('%s high performers (rated 4 or 5 out of 5). %s left in the last 12 months; %s of those still here have had no pay rise for over a year.', x.n, x.left_12m, x.no_rise_12m) end
from x
$s$,
'[{"key":"employee","label":"Employee","type":"text"},{"key":"job_title","label":"Job title","type":"text"},{"key":"department","label":"Department","type":"text"},{"key":"rating","label":"Rating (out of 5)","type":"number"},{"key":"status","label":"Status","type":"text"},{"key":"years_service","label":"Years of service","type":"number"},{"key":"last_pay_rise","label":"Last pay rise","type":"date"},{"key":"months_without_rise","label":"Months since last rise","type":"number"},{"key":"flight_risk","label":"Flight risk","type":"text"}]'::jsonb,
 'hr.appraisals', 104),

('x:hr_pay_comparison', 'hr', 'People', 'Pay compared with colleagues and market rates',
 'How does each person''s yearly pay compare with others in the same job, with the market rates you have loaded, and with their pay band?',
$s$
with pay as (
  select e.id,
         btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as employee,
         coalesce(nullif(btrim(e.job_title), ''), 'No job title') as job_title,
         case when c.pay_type = 'hourly' then c.amount * coalesce(c.hours_per_week, 40) * 52 else c.amount end as annual_pay
  from hr.employees e
  join hr.compensation c on c.employee_id = e.id and c.tenant_id = $1
  where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
), grp as (
  select job_title, count(*) as n, (percentile_cont(0.5) within group (order by annual_pay))::numeric as med
  from pay group by job_title
), mkt as (
  select distinct on (lower(b.role)) lower(b.role) as role, b.p50
  from comp.benchmarks b where b.tenant_id = $1 and b.p50 is not null
  order by lower(b.role), b.as_of desc nulls last
), band as (
  select distinct on (ps.employee_id) ps.employee_id, bd.min_amount, bd.max_amount
  from comp.positions ps join comp.bands bd on bd.grade_id = ps.grade_id and bd.tenant_id = $1
  where ps.tenant_id = $1
  order by ps.employee_id
), j as (
  select p.employee, p.job_title, round(p.annual_pay, 2) as annual_pay, g.n as same_job_count, round(g.med, 2) as job_median,
         round(100 * (p.annual_pay - g.med) / nullif(g.med, 0), 1) as vs_colleagues_pct,
         m.p50 as market_median,
         round(100 * (p.annual_pay - m.p50) / nullif(m.p50, 0), 1) as vs_market_pct,
         case when b.employee_id is null then 'No band set'
              when p.annual_pay < b.min_amount then 'Below band'
              when p.annual_pay > b.max_amount then 'Above band'
              else 'In band' end as band_position
  from pay p
  join grp g on g.job_title = p.job_title
  left join mkt m on m.role = lower(p.job_title)
  left join band b on b.employee_id = p.id
)
select * from j
order by abs(coalesce(vs_market_pct, vs_colleagues_pct, 0)) desc, annual_pay desc
limit 50
$s$,
$s$
with pay as (
  select lower(coalesce(nullif(btrim(e.job_title), ''), 'No job title')) as role,
         case when c.pay_type = 'hourly' then c.amount * coalesce(c.hours_per_week, 40) * 52 else c.amount end as annual_pay
  from hr.employees e join hr.compensation c on c.employee_id = e.id and c.tenant_id = $1
  where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
), mkt as (
  select distinct on (lower(b.role)) lower(b.role) as role, b.p50 from comp.benchmarks b
  where b.tenant_id = $1 and b.p50 is not null order by lower(b.role), b.as_of desc nulls last
)
select case when (select count(*) from pay) = 0 then 'No pay is recorded for current staff yet, so there is nothing to compare.'
  when (select count(*) from mkt) = 0 then format('%s people compared with colleagues in the same job. No market pay rates have been loaded in Compensation, so there is no market comparison yet.', (select count(*) from pay))
  else format('%s people compared. %s have a market rate for their job: %s are paid more than 10%% below it and %s more than 10%% above it.',
    (select count(*) from pay),
    (select count(*) from pay p join mkt m on m.role = p.role),
    (select count(*) from pay p join mkt m on m.role = p.role where p.annual_pay < m.p50 * 0.9),
    (select count(*) from pay p join mkt m on m.role = p.role where p.annual_pay > m.p50 * 1.1)) end
$s$,
'[{"key":"employee","label":"Employee","type":"text"},{"key":"job_title","label":"Job title","type":"text"},{"key":"annual_pay","label":"Yearly pay","type":"money"},{"key":"same_job_count","label":"People in same job","type":"number"},{"key":"job_median","label":"Middle pay for this job","type":"money"},{"key":"vs_colleagues_pct","label":"Against colleagues","type":"pct"},{"key":"market_median","label":"Market middle rate (loaded)","type":"money"},{"key":"vs_market_pct","label":"Against market","type":"pct"},{"key":"band_position","label":"Pay band","type":"text"}]'::jsonb,
 'hr.compensation', 105),

('x:hr_sales_per_employee', 'hr', 'People', 'Sales per employee',
 'How much do we sell each month for every person on staff?',
$s$
with m as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), s as (
  select date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date as ms, sum(coalesce(i.base_amount, i.amount)) as sales
  from accounting.invoices i
  where i.tenant_id = $1 and i.status not in ('draft','void')
    and coalesce(i.invoice_date, i.created_at::date) >= (date_trunc('month', current_date) - interval '11 months')::date
  group by 1
), h as (
  select m.ms,
         (select count(*) from hr.employees e
           where e.tenant_id = $1
             and (e.start_date is null or e.start_date <= least((m.ms + interval '1 month - 1 day')::date, current_date))
             and (e.end_date is null or e.end_date >= least((m.ms + interval '1 month - 1 day')::date, current_date))) as headcount
  from m
)
select to_char(h.ms, 'Mon YYYY') as month,
       coalesce(s.sales, 0) as sales,
       h.headcount,
       round(coalesce(s.sales, 0) / nullif(h.headcount, 0), 2) as sales_per_person
from h left join s on s.ms = h.ms
order by h.ms
$s$,
$s$
with s as (
  select coalesce(sum(coalesce(i.base_amount, i.amount)), 0) as sales from accounting.invoices i
  where i.tenant_id = $1 and i.status not in ('draft','void') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
), h as (
  select count(*) as n from hr.employees e where e.tenant_id = $1
    and (e.start_date is null or e.start_date <= current_date) and (e.end_date is null or e.end_date >= current_date)
)
select case when h.n = 0 then format('Sales in the last 12 months were %s %s, but no staff are recorded in HR.', to_char(s.sales, 'FM999,999,999,990'), accounting.base_currency($1))
  else format('Sales in the last 12 months were %s %s with %s people on staff today: about %s %s per person.',
    to_char(s.sales, 'FM999,999,999,990'), accounting.base_currency($1), h.n, to_char(s.sales / h.n, 'FM999,999,999,990'), accounting.base_currency($1)) end
from s, h
$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"sales","label":"Sales","type":"money"},{"key":"headcount","label":"People at month end","type":"number"},{"key":"sales_per_person","label":"Sales per person","type":"money"}]'::jsonb,
 'hr.employees', 106),

('x:hr_succession_pipeline', 'hr', 'People', 'Promotion and succession pipeline',
 'Which key roles have someone ready to step up, and which have no successor at all?',
$s$
with s as (
  select s.role_id,
         count(*) as n,
         count(*) filter (where s.readiness = 'now') as ready_now,
         count(*) filter (where s.readiness = '1_2_years') as ready_1_2
  from hr.successors s
  join hr.employees e on e.id = s.employee_id and e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
  where s.tenant_id = $1
  group by s.role_id
)
select k.title as key_role,
       coalesce(btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'Empty') as current_holder,
       initcap(k.criticality) as importance,
       initcap(coalesce(k.incumbent_flight_risk, 'not set')) as holder_flight_risk,
       coalesce(s.n, 0) as successors,
       coalesce(s.ready_now, 0) as ready_now,
       coalesce(s.ready_1_2, 0) as ready_in_1_2_years,
       case when coalesce(s.ready_now, 0) > 0 then 'Covered'
            when coalesce(s.n, 0) > 0 then 'Successor still developing'
            else 'No successor' end as cover
from hr.key_roles k
left join hr.employees e on e.id = k.incumbent_id and e.tenant_id = $1
left join s on s.role_id = k.id
where k.tenant_id = $1 and k.is_active
order by case k.criticality when 'high' then 1 when 'medium' then 2 else 3 end, coalesce(s.ready_now, 0), k.title
limit 50
$s$,
$s$
select format('%s key roles; %s have nobody ready to step in now. %s promotions recorded in the last 12 months and %s staff goals in progress.',
  (select count(*) from hr.key_roles k where k.tenant_id = $1 and k.is_active),
  (select count(*) from hr.key_roles k where k.tenant_id = $1 and k.is_active
     and not exists (select 1 from hr.successors s join hr.employees e on e.id = s.employee_id and e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
                     where s.tenant_id = $1 and s.role_id = k.id and s.readiness = 'now')),
  (select count(*) from comp.pay_history h where h.tenant_id = $1 and h.reason = 'promotion' and h.effective_date > current_date - 365),
  (select count(*) from hr.goals g where g.tenant_id = $1 and coalesce(g.status, '') not in ('done','completed','cancelled','achieved')))
$s$,
'[{"key":"key_role","label":"Key role","type":"text"},{"key":"current_holder","label":"Current holder","type":"text"},{"key":"importance","label":"Importance","type":"text"},{"key":"holder_flight_risk","label":"Holder flight risk","type":"text"},{"key":"successors","label":"Successors named","type":"number"},{"key":"ready_now","label":"Ready now","type":"number"},{"key":"ready_in_1_2_years","label":"Ready in 1-2 years","type":"number"},{"key":"cover","label":"Cover","type":"text"}]'::jsonb,
 'hr.key_roles', 107),

('x:hr_sick_absence', 'hr', 'People', 'Sick leave and absence',
 'Who has had the most sick leave and unpaid absence in the last 12 months, and how often?',
$s$
with lr as (
  select l.employee_id, t.name, t.paid, l.start_date,
         coalesce(l.days, (l.end_date - l.start_date + 1)::numeric) as days
  from hr.leave_requests l
  join hr.leave_types t on t.id = l.leave_type_id and t.tenant_id = $1
  where l.tenant_id = $1 and l.status = 'approved'
    and l.start_date >= current_date - 365 and l.start_date <= current_date
), agg as (
  select employee_id,
         count(*) filter (where name ilike '%sick%') as spells,
         coalesce(sum(days) filter (where name ilike '%sick%'), 0) as sick_days,
         coalesce(sum(days) filter (where name not ilike '%sick%' and (paid = false or name ilike '%unpaid%')), 0) as unpaid_days,
         max(start_date) filter (where name ilike '%sick%') as last_sick
  from lr group by employee_id
)
select btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as employee,
       coalesce(d.name, 'No department') as department,
       a.spells as sick_spells,
       a.sick_days,
       a.unpaid_days,
       a.last_sick as last_sick_leave,
       a.spells * a.spells * a.sick_days as bradford_score
from agg a
join hr.employees e on e.id = a.employee_id and e.tenant_id = $1
left join hr.departments d on d.id = e.department_id and d.tenant_id = $1
where a.sick_days > 0 or a.unpaid_days > 0
order by bradford_score desc, a.sick_days desc, a.unpaid_days desc
limit 50
$s$,
$s$
with lr as (
  select l.employee_id, t.name, coalesce(l.days, (l.end_date - l.start_date + 1)::numeric) as days
  from hr.leave_requests l join hr.leave_types t on t.id = l.leave_type_id and t.tenant_id = $1
  where l.tenant_id = $1 and l.status = 'approved' and l.start_date >= current_date - 365 and l.start_date <= current_date and t.name ilike '%sick%'
)
select format('%s sick days taken in the last 12 months across %s spells by %s people (about %s days per person on staff). Score = spells x spells x days: frequent short absences score highest.',
  coalesce(sum(days), 0), count(*), count(distinct employee_id),
  coalesce(round(sum(days) / nullif((select count(*) from hr.employees e where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)), 0), 1), 0))
from lr
$s$,
'[{"key":"employee","label":"Employee","type":"text"},{"key":"department","label":"Department","type":"text"},{"key":"sick_spells","label":"Sick spells","type":"number"},{"key":"sick_days","label":"Sick days","type":"number"},{"key":"unpaid_days","label":"Unpaid absence days","type":"number"},{"key":"last_sick_leave","label":"Last sick leave","type":"date"},{"key":"bradford_score","label":"Absence score","type":"number"}]'::jsonb,
 'hr.leave_requests', 109),

('x:hr_salary_forecast', 'hr', 'People', 'Salary budget forecast',
 'What will our yearly pay bill be after the planned pay rise and filling the open jobs?',
$s$
with depts as (
  select d.id, d.name from hr.departments d where d.tenant_id = $1
  union all select null::uuid, 'No department'
), pay as (
  select e.department_id,
         case when c.pay_type = 'hourly' then c.amount * coalesce(c.hours_per_week, 40) * 52 else c.amount end as annual
  from hr.employees e
  join hr.compensation c on c.employee_id = e.id and c.tenant_id = $1
  where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
), rise as (
  select coalesce((select c.budget_pct from comp.cycles c where c.tenant_id = $1 and c.status <> 'cancelled'
                   order by c.effective_date desc nulls last, c.created_at desc limit 1), 0) as pct
), allavg as (select avg(annual) as v from pay),
agg as (select department_id, count(*) as people, sum(annual) as pay_now, avg(annual) as avg_pay from pay group by department_id),
jobs as (select j.department_id, sum(j.openings) as n from hr.jobs j where j.tenant_id = $1 and j.status = 'open' group by j.department_id),
j as (
  select dp.name as department,
         coalesce(a.people, 0) as people_paid,
         round(coalesce(a.pay_now, 0), 2) as pay_bill_now,
         r.pct as planned_rise_pct,
         round(coalesce(a.pay_now, 0) * (1 + r.pct / 100), 2) as after_rise,
         coalesce(jb.n, 0) as open_jobs,
         round(coalesce(jb.n, 0) * coalesce(a.avg_pay, aa.v, 0) * (1 + r.pct / 100), 2) as open_jobs_cost
  from depts dp
  left join agg a on a.department_id is not distinct from dp.id
  left join jobs jb on jb.department_id is not distinct from dp.id
  cross join rise r cross join allavg aa
  where coalesce(a.people, 0) > 0 or coalesce(jb.n, 0) > 0
)
select j.*, j.after_rise + j.open_jobs_cost as forecast_total
from j
order by forecast_total desc, department
limit 50
$s$,
$s$
with pay as (
  select case when c.pay_type = 'hourly' then c.amount * coalesce(c.hours_per_week, 40) * 52 else c.amount end as annual
  from hr.employees e join hr.compensation c on c.employee_id = e.id and c.tenant_id = $1
  where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
), rise as (
  select coalesce((select c.budget_pct from comp.cycles c where c.tenant_id = $1 and c.status <> 'cancelled'
                   order by c.effective_date desc nulls last, c.created_at desc limit 1), 0) as pct
), open_jobs as (select coalesce(sum(j.openings), 0) as n from hr.jobs j where j.tenant_id = $1 and j.status = 'open'),
missing as (
  select count(*) as n from hr.employees e where e.tenant_id = $1 and (e.end_date is null or e.end_date >= current_date)
    and not exists (select 1 from hr.compensation c where c.tenant_id = $1 and c.employee_id = e.id)
)
select format('Yearly pay bill today is %s %s for %s people. With a planned rise of %s%% and %s open jobs filled at average pay, it becomes about %s %s.%s',
  to_char(coalesce(sum(p.annual), 0), 'FM999,999,999,990'), accounting.base_currency($1), count(p.*), r.pct, o.n,
  to_char(coalesce(sum(p.annual), 0) * (1 + r.pct / 100) + o.n * coalesce(avg(p.annual), 0) * (1 + r.pct / 100), 'FM999,999,999,990'), accounting.base_currency($1),
  case when mi.n > 0 then format(' %s people have no pay recorded and are not included.', mi.n) else '' end)
from rise r cross join open_jobs o cross join missing mi left join pay p on true
group by r.pct, o.n, mi.n
$s$,
'[{"key":"department","label":"Department","type":"text"},{"key":"people_paid","label":"People with pay set","type":"number"},{"key":"pay_bill_now","label":"Yearly pay now","type":"money"},{"key":"planned_rise_pct","label":"Planned rise","type":"pct"},{"key":"after_rise","label":"After rise","type":"money"},{"key":"open_jobs","label":"Open job places","type":"number"},{"key":"open_jobs_cost","label":"Cost of open jobs","type":"money"},{"key":"forecast_total","label":"Forecast yearly pay","type":"money"}]'::jsonb,
 'hr.compensation', 110),

-- ===================== INVENTORY =====================
('x:inv_turnover', 'inventory', 'Stock', 'Stock turnover by item',
 'How many times a year does each item''s stock sell through, and how many days of stock are we holding?',
$s$
with use as (
  select m.item_id,
         -sum(m.change) as units_out,
         -sum(coalesce(m.cost, m.change * coalesce(i.avg_cost, 0))) as cost_out
  from inventory.movements m
  join inventory.items i on i.id = m.item_id and i.tenant_id = $1
  where m.tenant_id = $1 and m.created_at >= current_date - 365 and m.change < 0
    and m.transfer_id is null and m.count_id is null and m.bill_id is null
    and coalesce(m.reason, '') not ilike '%return to supplier%'
  group by m.item_id
), j as (
  select i.name as item, i.sku, i.quantity as on_hand,
         round(coalesce(i.stock_value, i.quantity * i.avg_cost, 0), 2) as stock_value,
         coalesce(u.units_out, 0) as units_used_12m,
         round(coalesce(u.cost_out, 0), 2) as cost_used_12m
  from inventory.items i
  left join use u on u.item_id = i.id
  where i.tenant_id = $1 and (i.quantity <> 0 or coalesce(u.units_out, 0) > 0)
)
select j.*,
       round(j.cost_used_12m / nullif(j.stock_value, 0), 2) as turns_per_year,
       case when j.cost_used_12m > 0 then round(365 * j.stock_value / j.cost_used_12m) end as days_of_stock
from j
order by j.stock_value desc, j.cost_used_12m desc
limit 50
$s$,
$s$
with u as (
  select -sum(coalesce(m.cost, m.change * coalesce(i.avg_cost, 0))) as cost_out
  from inventory.movements m join inventory.items i on i.id = m.item_id and i.tenant_id = $1
  where m.tenant_id = $1 and m.created_at >= current_date - 365 and m.change < 0
    and m.transfer_id is null and m.count_id is null and m.bill_id is null and coalesce(m.reason, '') not ilike '%return to supplier%'
), v as (select coalesce(sum(coalesce(i.stock_value, i.quantity * i.avg_cost, 0)), 0) as val from inventory.items i where i.tenant_id = $1)
select case when coalesce(u.cost_out, 0) = 0 then format('Stock on hand is worth %s %s, but no stock has been sold or used in the last 12 months.', to_char(v.val, 'FM999,999,999,990'), accounting.base_currency($1))
  else format('Stock costing %s %s was sold or used in the last 12 months against %s %s on hand today: stock turns about %s times a year (%s days of stock).',
    to_char(u.cost_out, 'FM999,999,999,990'), accounting.base_currency($1), to_char(v.val, 'FM999,999,999,990'), accounting.base_currency($1),
    round(u.cost_out / nullif(v.val, 0), 1), coalesce(round(365 * v.val / u.cost_out)::text, '0')) end
from u, v
$s$,
'[{"key":"item","label":"Item","type":"text"},{"key":"sku","label":"SKU","type":"text"},{"key":"on_hand","label":"On hand","type":"number"},{"key":"stock_value","label":"Stock value","type":"money"},{"key":"units_used_12m","label":"Units sold or used (12 months)","type":"number"},{"key":"cost_used_12m","label":"Cost of units sold or used","type":"money"},{"key":"turns_per_year","label":"Turns per year","type":"number"},{"key":"days_of_stock","label":"Days of stock","type":"number"}]'::jsonb,
 'inventory.movements', 201),

('x:inv_cogs_trend', 'inventory', 'Stock', 'Cost of goods sold trend',
 'What did the stock we sold or used cost each month, and how does that compare with sales?',
$s$
with m as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), c as (
  select date_trunc('month', mv.created_at)::date as ms,
         -sum(mv.change) as units_out,
         -sum(coalesce(mv.cost, mv.change * coalesce(i.avg_cost, 0))) as cost_out
  from inventory.movements mv
  join inventory.items i on i.id = mv.item_id and i.tenant_id = $1
  where mv.tenant_id = $1 and mv.change < 0
    and mv.created_at >= date_trunc('month', current_date) - interval '11 months'
    and mv.transfer_id is null and mv.count_id is null and mv.bill_id is null
    and coalesce(mv.reason, '') not ilike '%return to supplier%'
  group by 1
), s as (
  select date_trunc('month', coalesce(iv.invoice_date, iv.created_at::date))::date as ms, sum(coalesce(iv.base_amount, iv.amount)) as sales
  from accounting.invoices iv
  where iv.tenant_id = $1 and iv.status not in ('draft','void')
    and coalesce(iv.invoice_date, iv.created_at::date) >= (date_trunc('month', current_date) - interval '11 months')::date
  group by 1
)
select to_char(m.ms, 'Mon YYYY') as month,
       coalesce(c.units_out, 0) as units_out,
       round(coalesce(c.cost_out, 0), 2) as cost_of_goods,
       coalesce(s.sales, 0) as sales,
       round(100 * coalesce(c.cost_out, 0) / nullif(s.sales, 0), 1) as cost_pct_of_sales
from m
left join c on c.ms = m.ms
left join s on s.ms = m.ms
order by m.ms
$s$,
$s$
with c as (
  select date_trunc('month', mv.created_at)::date as ms, -sum(coalesce(mv.cost, mv.change * coalesce(i.avg_cost, 0))) as cost_out
  from inventory.movements mv join inventory.items i on i.id = mv.item_id and i.tenant_id = $1
  where mv.tenant_id = $1 and mv.change < 0 and mv.created_at >= date_trunc('month', current_date) - interval '11 months'
    and mv.transfer_id is null and mv.count_id is null and mv.bill_id is null and coalesce(mv.reason, '') not ilike '%return to supplier%'
  group by 1
)
select case when count(*) = 0 then 'No stock was sold or used in the last 12 months.'
  else format('Cost of goods sold over the last 12 months: %s %s. Highest month was %s at %s %s; this month so far %s %s.',
    to_char(sum(cost_out), 'FM999,999,999,990'), accounting.base_currency($1),
    (select to_char(c2.ms, 'Mon YYYY') from c c2 order by c2.cost_out desc limit 1),
    to_char(max(cost_out), 'FM999,999,999,990'), accounting.base_currency($1),
    to_char(coalesce(sum(cost_out) filter (where ms = date_trunc('month', current_date)::date), 0), 'FM999,999,999,990'), accounting.base_currency($1)) end
from c
$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"units_out","label":"Units sold or used","type":"number"},{"key":"cost_of_goods","label":"Cost of goods","type":"money"},{"key":"sales","label":"All sales","type":"money"},{"key":"cost_pct_of_sales","label":"Cost as % of sales","type":"pct"}]'::jsonb,
 'inventory.movements', 203),

('x:inv_supplier_concentration', 'inventory', 'Suppliers', 'Supplier concentration risk',
 'How much of our buying depends on one or a few suppliers, and how much stock do they supply?',
$s$
with b as (
  select b.vendor_id, sum(coalesce(b.base_amount, b.amount)) as spend, count(*) as bills
  from accounting.bills b
  where b.tenant_id = $1 and b.status not in ('draft','void') and b.bill_date >= current_date - 365
  group by b.vendor_id
), it as (
  select i.vendor_id, count(*) as items, sum(coalesce(i.stock_value, i.quantity * i.avg_cost, 0)) as val
  from inventory.items i where i.tenant_id = $1 and i.vendor_id is not null
  group by i.vendor_id
), j as (
  select coalesce(b.vendor_id, it.vendor_id) as vendor_id, coalesce(b.spend, 0) as spend, coalesce(b.bills, 0) as bills,
         coalesce(it.items, 0) as items, coalesce(it.val, 0) as val
  from b full join it on it.vendor_id = b.vendor_id
), tot as (select sum(spend) as t from j)
select coalesce(v.name, 'No supplier set') as supplier,
       round(j.spend, 2) as spend_12m,
       j.bills,
       round(100 * j.spend / nullif(t.t, 0), 1) as share_pct,
       round(100 * sum(j.spend) over (order by j.spend desc, j.items desc, j.vendor_id rows unbounded preceding) / nullif(t.t, 0), 1) as running_share_pct,
       j.items as stock_items_supplied,
       round(j.val, 2) as stock_value_supplied
from j
cross join tot t
left join accounting.vendors v on v.id = j.vendor_id and v.tenant_id = $1
order by j.spend desc, j.items desc, j.vendor_id
limit 50
$s$,
$s$
with b as (
  select b.vendor_id, sum(coalesce(b.base_amount, b.amount)) as spend
  from accounting.bills b where b.tenant_id = $1 and b.status not in ('draft','void') and b.bill_date >= current_date - 365
  group by b.vendor_id
), r as (
  select spend, row_number() over (order by spend desc) as rn,
         sum(spend) over (order by spend desc rows unbounded preceding) as run, sum(spend) over () as t
  from b
)
select case when count(*) = 0 then 'No supplier bills in the last 12 months.'
  else format('%s suppliers billed %s %s in the last 12 months. The biggest supplier takes %s%% of spend, the top 3 take %s%%, and %s suppliers make up 80%% of all buying.',
    count(*), to_char(max(t), 'FM999,999,999,990'), accounting.base_currency($1),
    round(100 * max(spend) / nullif(max(t), 0), 1),
    round(100 * coalesce(max(run) filter (where rn = least(3, (select count(*) from b))), 0) / nullif(max(t), 0), 1),
    coalesce(min(rn) filter (where run >= 0.8 * t), count(*))) end
from r
$s$,
'[{"key":"supplier","label":"Supplier","type":"text"},{"key":"spend_12m","label":"Bought in last 12 months","type":"money"},{"key":"bills","label":"Bills","type":"number"},{"key":"share_pct","label":"Share of buying","type":"pct"},{"key":"running_share_pct","label":"Running share","type":"pct"},{"key":"stock_items_supplied","label":"Stock items from them","type":"number"},{"key":"stock_value_supplied","label":"Value of their stock on hand","type":"money"}]'::jsonb,
 'accounting.bills', 204),

('x:inv_level_vs_target', 'inventory', 'Stock', 'Stock level against target',
 'Which items are below their reorder point, and which are holding more than their target level?',
$s$
select i.name as item,
       i.sku,
       i.quantity as on_hand,
       i.reorder_level as reorder_point,
       i.reorder_to as target_level,
       i.quantity - coalesce(i.reorder_to, i.reorder_level) as gap_units,
       round((i.quantity - coalesce(i.reorder_to, i.reorder_level)) * coalesce(i.avg_cost, 0), 2) as gap_value,
       case when i.quantity <= 0 then 'Out of stock'
            when i.reorder_level is not null and i.quantity <= i.reorder_level then 'Below reorder point'
            when i.reorder_to is not null and i.quantity > i.reorder_to then 'Above target'
            else 'On target' end as status
from inventory.items i
where i.tenant_id = $1 and (i.reorder_level is not null or i.reorder_to is not null)
order by abs((i.quantity - coalesce(i.reorder_to, i.reorder_level)) * coalesce(i.avg_cost, 0)) desc, i.name
limit 50
$s$,
$s$
with x as (
  select i.*, case when i.quantity <= 0 then 'out'
                   when i.reorder_level is not null and i.quantity <= i.reorder_level then 'low'
                   when i.reorder_to is not null and i.quantity > i.reorder_to then 'over' else 'ok' end as st
  from inventory.items i where i.tenant_id = $1
)
select format('%s items have a reorder point or target. %s are out of stock, %s are below their reorder point and %s are above target, holding %s %s more than target. %s items have no target set.',
  count(*) filter (where reorder_level is not null or reorder_to is not null),
  count(*) filter (where st = 'out' and (reorder_level is not null or reorder_to is not null)),
  count(*) filter (where st = 'low'),
  count(*) filter (where st = 'over'),
  to_char(coalesce(sum((quantity - reorder_to) * coalesce(avg_cost, 0)) filter (where st = 'over'), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  count(*) filter (where reorder_level is null and reorder_to is null))
from x
$s$,
'[{"key":"item","label":"Item","type":"text"},{"key":"sku","label":"SKU","type":"text"},{"key":"on_hand","label":"On hand","type":"number"},{"key":"reorder_point","label":"Reorder point","type":"number"},{"key":"target_level","label":"Target level","type":"number"},{"key":"gap_units","label":"Units above (+) or below (-) target","type":"number"},{"key":"gap_value","label":"Value above or below target","type":"money"},{"key":"status","label":"Status","type":"text"}]'::jsonb,
 'inventory.items', 205),

('x:inv_writeoff_trend', 'inventory', 'Stock', 'Stock write-off trend',
 'How much stock value have we lost each month to count differences, damage or write-downs?',
$s$
with m as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), mv as (
  select date_trunc('month', x.created_at)::date as ms,
         coalesce(-sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (where x.count_id is not null and x.change < 0), 0) as count_losses,
         coalesce(sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (where x.count_id is not null and x.change > 0), 0) as count_gains,
         coalesce(-sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (
            where x.count_id is null and x.change < 0 and x.invoice_id is null and x.transfer_id is null and x.bill_id is null
              and x.reason ilike any (array['%damage%','%write%','%expir%','%lost%','%scrap%','%waste%','%broken%','%theft%','%shrink%','%spoil%'])), 0) as other_losses
  from inventory.movements x
  join inventory.items i on i.id = x.item_id and i.tenant_id = $1
  where x.tenant_id = $1 and x.created_at >= date_trunc('month', current_date) - interval '11 months'
  group by 1
), nrv as (
  select date_trunc('month', w.review_date)::date as ms, sum(w.amount) as amt
  from inventory.nrv_writedowns w
  where w.tenant_id = $1 and w.review_date >= (date_trunc('month', current_date) - interval '11 months')::date
  group by 1
)
select to_char(m.ms, 'Mon YYYY') as month,
       round(coalesce(mv.count_losses, 0), 2) as count_losses,
       round(coalesce(mv.count_gains, 0), 2) as count_gains,
       round(coalesce(mv.other_losses, 0), 2) as damaged_or_written_off,
       round(coalesce(nrv.amt, 0), 2) as value_write_downs,
       round(coalesce(mv.count_losses, 0) - coalesce(mv.count_gains, 0) + coalesce(mv.other_losses, 0) + coalesce(nrv.amt, 0), 2) as net_loss
from m
left join mv on mv.ms = m.ms
left join nrv on nrv.ms = m.ms
order by m.ms
$s$,
$s$
with mv as (
  select coalesce(-sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (where x.count_id is not null and x.change < 0), 0) as cl,
         coalesce(sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (where x.count_id is not null and x.change > 0), 0) as cg,
         coalesce(-sum(coalesce(x.cost, x.change * coalesce(i.avg_cost, 0))) filter (
            where x.count_id is null and x.change < 0 and x.invoice_id is null and x.transfer_id is null and x.bill_id is null
              and x.reason ilike any (array['%damage%','%write%','%expir%','%lost%','%scrap%','%waste%','%broken%','%theft%','%shrink%','%spoil%'])), 0) as ol
  from inventory.movements x join inventory.items i on i.id = x.item_id and i.tenant_id = $1
  where x.tenant_id = $1 and x.created_at >= date_trunc('month', current_date) - interval '11 months'
), n as (
  select coalesce(sum(w.amount), 0) as amt from inventory.nrv_writedowns w
  where w.tenant_id = $1 and w.review_date >= (date_trunc('month', current_date) - interval '11 months')::date
)
select format('Net stock lost in the last 12 months: %s %s (count losses %s, count gains %s, damaged or written off %s, value write-downs %s).',
  to_char(mv.cl - mv.cg + mv.ol + n.amt, 'FM999,999,999,990.00'), accounting.base_currency($1),
  to_char(mv.cl, 'FM999,999,999,990.00'), to_char(mv.cg, 'FM999,999,999,990.00'), to_char(mv.ol, 'FM999,999,999,990.00'), to_char(n.amt, 'FM999,999,999,990.00'))
from mv, n
$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"count_losses","label":"Lost in stock counts","type":"money"},{"key":"count_gains","label":"Found in stock counts","type":"money"},{"key":"damaged_or_written_off","label":"Damaged or written off","type":"money"},{"key":"value_write_downs","label":"Value write-downs","type":"money"},{"key":"net_loss","label":"Net loss","type":"money"}]'::jsonb,
 'inventory.movements', 207),

('x:inv_money_tied_up', 'inventory', 'Stock', 'Money tied up in stock',
 'How much money is sitting in stock, how many days will it last, and how much is more than 90 days'' worth?',
$s$
with use as (
  select m.item_id, -sum(m.change) as units90
  from inventory.movements m
  where m.tenant_id = $1 and m.created_at >= current_date - 90 and m.change < 0
    and m.transfer_id is null and m.count_id is null and m.bill_id is null
    and coalesce(m.reason, '') not ilike '%return to supplier%'
  group by m.item_id
), lastm as (
  select m.item_id, max(m.created_at)::date as last_move from inventory.movements m where m.tenant_id = $1 group by m.item_id
), j as (
  select i.name as item, i.sku, i.quantity as on_hand,
         coalesce(i.stock_value, i.quantity * i.avg_cost, 0) as val,
         coalesce(u.units90, 0) as units90,
         l.last_move
  from inventory.items i
  left join use u on u.item_id = i.id
  left join lastm l on l.item_id = i.id
  where i.tenant_id = $1 and i.quantity > 0
)
select item, sku, on_hand,
       round(val, 2) as stock_value,
       round(units90 / 90.0, 2) as daily_use,
       case when units90 > 0 then round(on_hand / (units90 / 90.0)) end as days_of_cover,
       round(case when units90 = 0 then val else greatest(on_hand - units90, 0) * val / nullif(on_hand, 0) end, 2) as value_beyond_90_days,
       last_move as last_movement
from j
order by value_beyond_90_days desc nulls last, stock_value desc
limit 50
$s$,
$s$
with use as (
  select m.item_id, -sum(m.change) as units90 from inventory.movements m
  where m.tenant_id = $1 and m.created_at >= current_date - 90 and m.change < 0
    and m.transfer_id is null and m.count_id is null and m.bill_id is null and coalesce(m.reason, '') not ilike '%return to supplier%'
  group by m.item_id
), j as (
  select coalesce(i.stock_value, i.quantity * i.avg_cost, 0) as val, i.quantity, coalesce(u.units90, 0) as units90
  from inventory.items i left join use u on u.item_id = i.id
  where i.tenant_id = $1 and i.quantity > 0
)
select format('%s %s is tied up in stock. %s %s of it (%s%%) is more than 90 days'' worth at the rate it sold or was used in the last 90 days.',
  to_char(coalesce(sum(val), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  to_char(coalesce(sum(case when units90 = 0 then val else greatest(quantity - units90, 0) * val / nullif(quantity, 0) end), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  coalesce(round(100 * sum(case when units90 = 0 then val else greatest(quantity - units90, 0) * val / nullif(quantity, 0) end) / nullif(sum(val), 0), 1), 0))
from j
$s$,
'[{"key":"item","label":"Item","type":"text"},{"key":"sku","label":"SKU","type":"text"},{"key":"on_hand","label":"On hand","type":"number"},{"key":"stock_value","label":"Stock value","type":"money"},{"key":"daily_use","label":"Used per day (last 90 days)","type":"number"},{"key":"days_of_cover","label":"Days it will last","type":"number"},{"key":"value_beyond_90_days","label":"Value beyond 90 days'' need","type":"money"},{"key":"last_movement","label":"Last movement","type":"date"}]'::jsonb,
 'inventory.items', 209),

-- ===================== CRM =====================
('x:crm_stage_conversion', 'crm', 'Sales', 'Pipeline value and stage conversion',
 'How much is in each pipeline stage, and what share of deals that reach each stage end up won?',
$s$
with st as (
  select s.id, s.name, s.position, s.kind, s.probability, p.name as pipeline, p.is_default
  from crm.stages s join crm.pipelines p on p.id = s.pipeline_id and p.tenant_id = $1
  where s.tenant_id = $1
), d as (
  select d.id, d.stage_id, d.value, coalesce(st.kind, 'open') as kind
  from crm.deals d left join st on st.id = d.stage_id
  where d.tenant_id = $1
), now_agg as (
  select stage_id, count(*) as n, sum(value) as v from d group by stage_id
), reached as (
  select h.deal_id, h.to_stage_id as stage_id from crm.deal_history h where h.tenant_id = $1 and h.to_stage_id is not null
  union
  select h.deal_id, h.from_stage_id from crm.deal_history h where h.tenant_id = $1 and h.from_stage_id is not null
  union
  select d.id, d.stage_id from d where d.stage_id is not null
), reach_agg as (
  select r.stage_id, count(*) as reached, count(*) filter (where d.kind = 'won') as won_after
  from reached r join d on d.id = r.deal_id group by r.stage_id
)
select st.pipeline,
       st.name as stage,
       case st.kind when 'won' then 'Won' when 'lost' then 'Lost' else 'Open' end as stage_type,
       coalesce(n.n, 0) as deals_now,
       coalesce(n.v, 0) as value_now,
       case when st.kind = 'open' then round(coalesce(n.v, 0) * coalesce(st.probability, 0) / 100.0, 2) end as weighted_value,
       coalesce(r.reached, 0) as deals_reached,
       case when st.kind = 'open' then round(100.0 * r.won_after / nullif(r.reached, 0), 1) end as won_from_here_pct
from st
left join now_agg n on n.stage_id = st.id
left join reach_agg r on r.stage_id = st.id
order by st.is_default desc nulls last, st.pipeline, st.position
limit 50
$s$,
$s$
with d as (
  select d.value, coalesce(s.kind, 'open') as kind, s.probability, coalesce(d.closed_at, d.updated_at) as closed
  from crm.deals d left join crm.stages s on s.id = d.stage_id and s.tenant_id = $1 where d.tenant_id = $1
)
select format('%s open deals worth %s %s (%s %s after stage chances). Of deals closed in the last 12 months, %s were won and %s lost: a win rate of %s%%.',
  count(*) filter (where kind = 'open'),
  to_char(coalesce(sum(value) filter (where kind = 'open'), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  to_char(coalesce(sum(value * coalesce(probability, 0) / 100.0) filter (where kind = 'open'), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  count(*) filter (where kind = 'won' and closed >= current_date - 365),
  count(*) filter (where kind = 'lost' and closed >= current_date - 365),
  coalesce(round(100.0 * count(*) filter (where kind = 'won' and closed >= current_date - 365)
    / nullif(count(*) filter (where kind in ('won','lost') and closed >= current_date - 365), 0), 1), 0))
from d
$s$,
'[{"key":"pipeline","label":"Pipeline","type":"text"},{"key":"stage","label":"Stage","type":"text"},{"key":"stage_type","label":"Type","type":"text"},{"key":"deals_now","label":"Deals now","type":"number"},{"key":"value_now","label":"Value now","type":"money"},{"key":"weighted_value","label":"Value after stage chance","type":"money"},{"key":"deals_reached","label":"Deals that reached this stage","type":"number"},{"key":"won_from_here_pct","label":"Won from here","type":"pct"}]'::jsonb,
 'crm.deals', 301),

('x:crm_win_rate', 'crm', 'Sales', 'Win rate by region and product',
 'Where and on which products do we win most of the deals we close?',
$s$
with cd as (
  select d.id, d.value, d.company_id, s.kind
  from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind in ('won','lost') and coalesce(d.closed_at, d.updated_at) >= current_date - 365
), reg as (
  select cd.id, cd.value, cd.kind,
         coalesce(t.name, nullif(btrim(c.region), ''), nullif(btrim(c.country), ''), 'No region set') as grp
  from cd
  left join crm.companies c on c.id = cd.company_id and c.tenant_id = $1
  left join crm.territories t on t.id = c.territory_id and t.tenant_id = $1
), prod as (
  select distinct cd.id, cd.value, cd.kind,
         coalesce(i.name, nullif(btrim(li->>'description'), ''), 'Unnamed line') as grp
  from cd
  join crm.quotes q on q.deal_id = cd.id and q.tenant_id = $1
  cross join lateral jsonb_array_elements(case when jsonb_typeof(q.line_items) = 'array' then q.line_items else '[]'::jsonb end) li
  left join inventory.items i on i.tenant_id = $1
       and i.id = case when (li->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (li->>'item_id')::uuid end
), u as (
  select 'Region' as dimension, grp, id, value, kind from reg
  union all
  select 'Product', grp, id, value, kind from prod
)
select dimension,
       grp as name,
       count(*) filter (where kind = 'won') as won,
       count(*) filter (where kind = 'lost') as lost,
       round(100.0 * count(*) filter (where kind = 'won') / nullif(count(*), 0), 1) as win_rate_pct,
       coalesce(sum(value) filter (where kind = 'won'), 0) as won_value
from u
group by dimension, grp
order by dimension desc, count(*) desc, won_value desc
limit 50
$s$,
$s$
with cd as (
  select s.kind from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind in ('won','lost') and coalesce(d.closed_at, d.updated_at) >= current_date - 365
)
select case when count(*) = 0 then 'No deals were won or lost in the last 12 months.'
  else format('%s deals closed in the last 12 months: %s won, %s lost (win rate %s%%). Region comes from the customer''s territory, region or country; product from quotes linked to the deal.',
    count(*), count(*) filter (where kind = 'won'), count(*) filter (where kind = 'lost'),
    round(100.0 * count(*) filter (where kind = 'won') / count(*), 1)) end
from cd
$s$,
'[{"key":"dimension","label":"By","type":"text"},{"key":"name","label":"Region or product","type":"text"},{"key":"won","label":"Won","type":"number"},{"key":"lost","label":"Lost","type":"number"},{"key":"win_rate_pct","label":"Win rate","type":"pct"},{"key":"won_value","label":"Won value","type":"money"}]'::jsonb,
 'crm.deals', 302),

('x:crm_rep_ranking', 'crm', 'Sales', 'Sales rep performance ranking',
 'Which sales people win the most, at what win rate, and how close are they to target?',
$s$
with d as (
  select d.owner_id, d.value, coalesce(s.kind, 'open') as kind, coalesce(d.closed_at, d.updated_at) as closed
  from crm.deals d left join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1
), a as (
  select owner_id,
         count(*) filter (where kind = 'won' and closed >= current_date - 365) as won,
         coalesce(sum(value) filter (where kind = 'won' and closed >= current_date - 365), 0) as won_value,
         count(*) filter (where kind = 'lost' and closed >= current_date - 365) as lost,
         count(*) filter (where kind = 'open') as open_deals,
         coalesce(sum(value) filter (where kind = 'open'), 0) as open_value
  from d group by owner_id
), t as (
  select tg.user_id, sum(tg.amount) as target
  from crm.targets tg
  where tg.tenant_id = $1 and tg.month >= (date_trunc('month', current_date) - interval '11 months')::date and tg.month <= current_date
  group by tg.user_id
), act as (
  select ac.owner_id, count(*) as n from crm.activities ac
  where ac.tenant_id = $1 and ac.done_at >= current_date - 90 group by ac.owner_id
)
select rank() over (order by a.won_value desc) as rank,
       coalesce(projects.person_name($1, a.owner_id), 'Unassigned') as sales_person,
       a.won as won_12m,
       a.won_value as won_value_12m,
       round(100.0 * a.won / nullif(a.won + a.lost, 0), 1) as win_rate_pct,
       round(a.won_value / nullif(a.won, 0), 2) as avg_deal,
       a.open_deals,
       a.open_value,
       t.target as target_12m,
       round(100 * a.won_value / nullif(t.target, 0), 1) as target_hit_pct,
       coalesce(act.n, 0) as activities_90d
from a
left join t on t.user_id = a.owner_id
left join act on act.owner_id = a.owner_id
order by a.won_value desc, a.open_value desc
limit 50
$s$,
$s$
with d as (
  select d.owner_id, d.value from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind = 'won' and coalesce(d.closed_at, d.updated_at) >= current_date - 365
), r as (select owner_id, sum(value) as v from d group by owner_id)
select case when count(*) = 0 then 'No deals won in the last 12 months.'
  else format('%s sales people won %s %s in the last 12 months. Top was %s with %s %s (%s%% of the total).',
    count(*), to_char(sum(v), 'FM999,999,999,990'), accounting.base_currency($1),
    (select coalesce(projects.person_name($1, r2.owner_id), 'Unassigned') from r r2 order by r2.v desc limit 1),
    to_char(max(v), 'FM999,999,999,990'), accounting.base_currency($1), round(100 * max(v) / nullif(sum(v), 0), 1)) end
from r
$s$,
'[{"key":"rank","label":"Rank","type":"number"},{"key":"sales_person","label":"Sales person","type":"text"},{"key":"won_12m","label":"Deals won (12 months)","type":"number"},{"key":"won_value_12m","label":"Won value (12 months)","type":"money"},{"key":"win_rate_pct","label":"Win rate","type":"pct"},{"key":"avg_deal","label":"Average won deal","type":"money"},{"key":"open_deals","label":"Open deals","type":"number"},{"key":"open_value","label":"Open value","type":"money"},{"key":"target_12m","label":"Target (12 months)","type":"money"},{"key":"target_hit_pct","label":"Target reached","type":"pct"},{"key":"activities_90d","label":"Activities done (90 days)","type":"number"}]'::jsonb,
 'crm.deals', 303),

('x:crm_stage_time', 'crm', 'Sales', 'Deal time in each stage',
 'How many days do deals spend in each stage before moving on, and how many are stuck there now?',
$s$
with st as (
  select s.id, s.name, s.position, s.kind, s.rot_days, p.name as pipeline, p.is_default
  from crm.stages s join crm.pipelines p on p.id = s.pipeline_id and p.tenant_id = $1
  where s.tenant_id = $1
), h as (
  select h.deal_id, h.from_stage_id, h.to_stage_id, h.changed_at,
         lead(h.changed_at) over (partition by h.deal_id order by h.changed_at, h.id) as next_at,
         row_number() over (partition by h.deal_id order by h.changed_at, h.id) as rn
  from crm.deal_history h where h.tenant_id = $1
), d as (
  select id, stage_id, created_at from crm.deals where tenant_id = $1
), spans as (
  select h.deal_id, h.to_stage_id as stage_id, h.changed_at as started, h.next_at as ended
  from h where h.to_stage_id is not null
  union all
  select h.deal_id, h.from_stage_id, d.created_at, h.changed_at
  from h join d on d.id = h.deal_id where h.rn = 1 and h.from_stage_id is not null
  union all
  select d.id, d.stage_id, d.created_at, null
  from d where d.stage_id is not null and not exists (select 1 from h where h.deal_id = d.id)
), x as (
  select sp.stage_id, sp.started, sp.ended, d.stage_id as current_stage,
         extract(epoch from (coalesce(sp.ended, localtimestamp) - sp.started)) / 86400.0 as days
  from spans sp join d on d.id = sp.deal_id
)
select st.pipeline,
       st.name as stage,
       count(x.*) as deals_entered,
       count(x.*) filter (where x.ended is not null) as moved_on,
       round((avg(x.days) filter (where x.ended is not null))::numeric, 1) as avg_days_before_moving,
       round((percentile_cont(0.5) within group (order by x.days) filter (where x.ended is not null))::numeric, 1) as median_days,
       count(x.*) filter (where x.ended is null and x.current_stage = st.id) as in_stage_now,
       round((avg(x.days) filter (where x.ended is null and x.current_stage = st.id))::numeric, 1) as avg_days_waiting_now,
       count(x.*) filter (where x.ended is null and x.current_stage = st.id and st.rot_days is not null and x.days > st.rot_days) as stuck_past_limit
from st
left join x on x.stage_id = st.id
where st.kind = 'open'
group by st.id, st.pipeline, st.name, st.position, st.is_default
order by st.is_default desc nulls last, st.pipeline, st.position
limit 50
$s$,
$s$
with w as (
  select extract(epoch from (coalesce(d.closed_at, d.updated_at) - d.created_at)) / 86400.0 as days
  from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind = 'won' and coalesce(d.closed_at, d.updated_at) >= current_date - 365
)
select case when count(*) = 0 then 'No deals won in the last 12 months, so there is no full sales cycle to measure yet.'
  else format('Deals won in the last 12 months took %s days on average from creation to win (middle value %s days, across %s deals).',
    round(avg(days)::numeric, 0), round((percentile_cont(0.5) within group (order by days))::numeric, 0), count(*)) end
from w
$s$,
'[{"key":"pipeline","label":"Pipeline","type":"text"},{"key":"stage","label":"Stage","type":"text"},{"key":"deals_entered","label":"Deals entered","type":"number"},{"key":"moved_on","label":"Moved on","type":"number"},{"key":"avg_days_before_moving","label":"Average days before moving","type":"number"},{"key":"median_days","label":"Middle days before moving","type":"number"},{"key":"in_stage_now","label":"In stage now","type":"number"},{"key":"avg_days_waiting_now","label":"Average days waiting now","type":"number"},{"key":"stuck_past_limit","label":"Past the stage time limit","type":"number"}]'::jsonb,
 'crm.deal_history', 304),

('x:crm_cac', 'crm', 'Customers', 'Customer acquisition cost',
 'How much marketing spend did it take to win each new customer, month by month?',
$s$
with m as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), sp as (
  select date_trunc('month', s.spent_on)::date as ms, sum(s.amount) as spend
  from marketing.spend s where s.tenant_id = $1 group by 1
), firsts as (
  select coalesce(i.customer_id::text, lower(btrim(i.customer_name))) as k, min(coalesce(i.invoice_date, i.created_at::date)) as first_date
  from accounting.invoices i
  where i.tenant_id = $1 and i.status not in ('draft','void')
    and coalesce(i.customer_id::text, nullif(btrim(i.customer_name), '')) is not null
  group by 1
), nc as (
  select date_trunc('month', first_date)::date as ms, count(*) as n from firsts group by 1
)
select to_char(m.ms, 'Mon YYYY') as month,
       coalesce(sp.spend, 0) as marketing_spend,
       coalesce(nc.n, 0) as new_customers,
       round(coalesce(sp.spend, 0) / nullif(nc.n, 0), 2) as cost_per_new_customer
from m
left join sp on sp.ms = m.ms
left join nc on nc.ms = m.ms
order by m.ms
$s$,
$s$
with sp as (
  select coalesce(sum(s.amount), 0) as spend from marketing.spend s
  where s.tenant_id = $1 and s.spent_on >= (date_trunc('month', current_date) - interval '11 months')::date
), firsts as (
  select coalesce(i.customer_id::text, lower(btrim(i.customer_name))) as k, min(coalesce(i.invoice_date, i.created_at::date)) as first_date
  from accounting.invoices i
  where i.tenant_id = $1 and i.status not in ('draft','void') and coalesce(i.customer_id::text, nullif(btrim(i.customer_name), '')) is not null
  group by 1
), nc as (select count(*) as n from firsts where first_date >= (date_trunc('month', current_date) - interval '11 months')::date)
select case when sp.spend = 0 then format('%s new customers in the last 12 months, but no marketing spend is recorded (Marketing, Spend), so cost per customer can''t be worked out yet.', nc.n)
  else format('%s %s marketing spend and %s new customers in the last 12 months: %s %s per new customer. Sales staff time is not included.',
    to_char(sp.spend, 'FM999,999,999,990'), accounting.base_currency($1), nc.n,
    coalesce(to_char(sp.spend / nullif(nc.n, 0), 'FM999,999,999,990'), 'n/a'), accounting.base_currency($1)) end
from sp, nc
$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"marketing_spend","label":"Marketing spend","type":"money"},{"key":"new_customers","label":"New customers","type":"number"},{"key":"cost_per_new_customer","label":"Cost per new customer","type":"money"}]'::jsonb,
 'marketing.spend', 305),

('x:crm_lost_deals', 'crm', 'Sales', 'Lost deal analysis',
 'Why have we lost deals in the last 12 months, how much were they worth, and at which stage did they fall away?',
$s$
with l as (
  select d.id, d.value,
         coalesce(nullif(btrim(d.lost_reason), ''), 'No reason given') as reason,
         d.created_at,
         coalesce(d.closed_at, d.updated_at) as closed,
         (select s2.name from crm.deal_history h join crm.stages s2 on s2.id = h.from_stage_id and s2.tenant_id = $1
           where h.deal_id = d.id and h.tenant_id = $1 order by h.changed_at desc limit 1) as lost_from
  from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind = 'lost' and coalesce(d.closed_at, d.updated_at) >= current_date - 365
), t as (select sum(value) as tv from l)
select l.reason,
       count(*) as deals,
       coalesce(sum(l.value), 0) as value_lost,
       round(100 * coalesce(sum(l.value), 0) / nullif(max(t.tv), 0), 1) as share_of_lost_value_pct,
       round(avg(extract(epoch from (l.closed - l.created_at)) / 86400.0)::numeric, 0) as avg_days_open,
       coalesce(mode() within group (order by l.lost_from), 'Not recorded') as usual_stage_lost
from l cross join t
group by l.reason
order by value_lost desc, deals desc
limit 50
$s$,
$s$
with d as (
  select d.value, d.lost_reason, s.kind from crm.deals d join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1 and s.kind in ('won','lost') and coalesce(d.closed_at, d.updated_at) >= current_date - 365
)
select case when count(*) filter (where kind = 'lost') = 0 then 'No deals lost in the last 12 months.'
  else format('%s deals worth %s %s were lost in the last 12 months (%s%% of closed deals). %s of them have no reason recorded.',
    count(*) filter (where kind = 'lost'),
    to_char(coalesce(sum(value) filter (where kind = 'lost'), 0), 'FM999,999,999,990'), accounting.base_currency($1),
    round(100.0 * count(*) filter (where kind = 'lost') / count(*), 1),
    count(*) filter (where kind = 'lost' and nullif(btrim(lost_reason), '') is null)) end
from d
$s$,
'[{"key":"reason","label":"Reason lost","type":"text"},{"key":"deals","label":"Deals","type":"number"},{"key":"value_lost","label":"Value lost","type":"money"},{"key":"share_of_lost_value_pct","label":"Share of lost value","type":"pct"},{"key":"avg_days_open","label":"Average days open","type":"number"},{"key":"usual_stage_lost","label":"Usual stage when lost","type":"text"}]'::jsonb,
 'crm.deals', 306),

('x:crm_account_whitespace', 'crm', 'Customers', 'Account penetration opportunity',
 'For our biggest customers, how many of our product categories do they already buy, and how many could we still sell them?',
$s$
with inv as (
  select coalesce(c.name, nullif(btrim(i.customer_name), ''), 'Unknown customer') as customer,
         i.customer_id, coalesce(i.base_amount, i.amount) as amt, i.line_items
  from accounting.invoices i
  left join accounting.customers c on c.id = i.customer_id and c.tenant_id = $1
  where i.tenant_id = $1 and i.status not in ('draft','void')
    and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365
), sales as (
  select customer, max(customer_id::text) as customer_id, sum(amt) as sales, count(*) as invoices from inv group by customer
), bought as (
  select inv.customer, it.id as item_id, it.category_id
  from inv
  cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) li
  join inventory.items it on it.tenant_id = $1
       and it.id = case when (li->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (li->>'item_id')::uuid end
), b as (
  select customer, count(distinct category_id) as cats, count(distinct item_id) as items from bought group by customer
), tot as (
  select count(distinct category_id) as cats, count(*) as items from inventory.items where tenant_id = $1
), deals as (
  select co.customer_id::text as customer_id, sum(d.value) as open_value
  from crm.deals d
  join crm.stages s on s.id = d.stage_id and s.tenant_id = $1 and s.kind = 'open'
  join crm.companies co on co.id = d.company_id and co.tenant_id = $1
  where d.tenant_id = $1 and co.customer_id is not null
  group by co.customer_id
)
select s.customer,
       s.sales as sales_12m,
       s.invoices,
       coalesce(b.items, 0) as products_bought,
       t.items as products_we_sell,
       greatest(t.items - coalesce(b.items, 0), 0) as products_not_bought,
       coalesce(b.cats, 0) as categories_bought,
       t.cats as categories_we_sell,
       greatest(t.cats - coalesce(b.cats, 0), 0) as categories_not_bought,
       coalesce(dl.open_value, 0) as open_deals_value
from sales s
cross join tot t
left join b on b.customer = s.customer
left join deals dl on dl.customer_id = s.customer_id
order by s.sales desc
limit 50
$s$,
$s$
with inv as (
  select coalesce(c.name, nullif(btrim(i.customer_name), ''), 'Unknown customer') as customer, i.line_items, coalesce(i.base_amount, i.amount) as amt
  from accounting.invoices i left join accounting.customers c on c.id = i.customer_id and c.tenant_id = $1
  where i.tenant_id = $1 and i.status not in ('draft','void') and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365
), top as (select customer from inv group by customer order by sum(amt) desc limit 20),
bought as (
  select inv.customer, count(distinct it.category_id) as cats, count(distinct it.id) as items
  from inv
  cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) li
  join inventory.items it on it.tenant_id = $1
       and it.id = case when (li->>'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (li->>'item_id')::uuid end
  group by inv.customer
), tot as (select count(distinct category_id) as cats, count(*) as items from inventory.items where tenant_id = $1)
select case when (select count(*) from top) = 0 then 'No sales in the last 12 months.'
  when tot.items = 0 then 'No stock items are set up, so there is no product range to compare customers against.'
  when tot.cats = 0 then format('We sell %s stock items (no categories set). Our top %s customers buy %s of them on average, so each has about %s products they don''t buy from us yet.',
    tot.items, (select count(*) from top),
    round(coalesce((select avg(coalesce(b.items, 0)) from top left join bought b on b.customer = top.customer), 0), 1),
    round(tot.items - coalesce((select avg(coalesce(b.items, 0)) from top left join bought b on b.customer = top.customer), 0), 1))
  else format('We sell %s product categories. Our top %s customers buy from %s of them on average, so each has about %s categories they don''t buy from us yet.',
    tot.cats, (select count(*) from top),
    round(coalesce((select avg(coalesce(b.cats, 0)) from top left join bought b on b.customer = top.customer), 0), 1),
    round(tot.cats - coalesce((select avg(coalesce(b.cats, 0)) from top left join bought b on b.customer = top.customer), 0), 1)) end
from tot
$s$,
'[{"key":"customer","label":"Customer","type":"text"},{"key":"sales_12m","label":"Sales (12 months)","type":"money"},{"key":"invoices","label":"Invoices","type":"number"},{"key":"products_bought","label":"Products bought","type":"number"},{"key":"products_we_sell","label":"Products we sell","type":"number"},{"key":"products_not_bought","label":"Products not yet bought","type":"number"},{"key":"categories_bought","label":"Categories bought","type":"number"},{"key":"categories_we_sell","label":"Categories we sell","type":"number"},{"key":"categories_not_bought","label":"Categories not yet bought","type":"number"},{"key":"open_deals_value","label":"Open deals","type":"money"}]'::jsonb,
 'accounting.invoices', 307),

('x:crm_forecast_accuracy', 'crm', 'Sales', 'Sales forecast accuracy',
 'Each month, how much did we expect to close (by the deals'' original close dates) and how much did we actually win?',
$s$
with d as (
  select d.id, d.value, coalesce(s.kind, 'open') as kind,
         coalesce(d.closed_at, d.updated_at)::date as closed,
         coalesce((select h.from_close from crm.deal_history h
                    where h.deal_id = d.id and h.tenant_id = $1 and h.from_close is not null
                    order by h.changed_at limit 1), d.expected_close) as orig_close
  from crm.deals d left join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1
), m as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), agg as (
  select m.ms,
         count(d.id) filter (where date_trunc('month', d.orig_close) = m.ms) as expected_deals,
         coalesce(sum(d.value) filter (where date_trunc('month', d.orig_close) = m.ms), 0) as expected_value,
         coalesce(sum(d.value) filter (where date_trunc('month', d.orig_close) = m.ms and d.kind = 'won' and d.closed < (m.ms + interval '1 month')::date), 0) as won_on_time,
         count(d.id) filter (where date_trunc('month', d.orig_close) = m.ms and d.kind <> 'lost'
                               and (d.kind = 'open' or d.closed >= (m.ms + interval '1 month')::date)) as slipped_deals,
         coalesce(sum(d.value) filter (where d.kind = 'won' and date_trunc('month', d.closed) = m.ms), 0) as actual_won
  from m left join d on true
  group by m.ms
)
select to_char(ms, 'Mon YYYY') as month,
       expected_deals,
       expected_value,
       won_on_time,
       slipped_deals,
       actual_won,
       round(100 * actual_won / nullif(expected_value, 0), 1) as actual_vs_expected_pct
from agg
order by ms
$s$,
$s$
with d as (
  select d.value, coalesce(s.kind, 'open') as kind, coalesce(d.closed_at, d.updated_at)::date as closed,
         coalesce((select h.from_close from crm.deal_history h where h.deal_id = d.id and h.tenant_id = $1 and h.from_close is not null
                    order by h.changed_at limit 1), d.expected_close) as orig_close
  from crm.deals d left join crm.stages s on s.id = d.stage_id and s.tenant_id = $1
  where d.tenant_id = $1
), w as (
  select * from d where orig_close >= (date_trunc('month', current_date) - interval '11 months')::date and orig_close < date_trunc('month', current_date)::date
)
select case when count(*) = 0 then 'No deals were due to close in the last 11 full months, so forecast accuracy can''t be measured yet.'
  else format('Over the last 11 full months, %s deals worth %s %s were expected to close. %s%% of that value was won in the month expected; %s deals slipped and %s were lost.',
    count(*), to_char(coalesce(sum(value), 0), 'FM999,999,999,990'), accounting.base_currency($1),
    coalesce(round(100 * sum(value) filter (where kind = 'won' and closed < (date_trunc('month', orig_close) + interval '1 month')::date) / nullif(sum(value), 0), 1), 0),
    count(*) filter (where kind <> 'lost' and (kind = 'open' or closed >= (date_trunc('month', orig_close) + interval '1 month')::date)),
    count(*) filter (where kind = 'lost')) end
from w
$s$,
'[{"key":"month","label":"Month","type":"text"},{"key":"expected_deals","label":"Deals expected to close","type":"number"},{"key":"expected_value","label":"Expected value","type":"money"},{"key":"won_on_time","label":"Won in the month expected","type":"money"},{"key":"slipped_deals","label":"Deals that slipped","type":"number"},{"key":"actual_won","label":"Actually won in month","type":"money"},{"key":"actual_vs_expected_pct","label":"Won against expected","type":"pct"}]'::jsonb,
 'crm.deals', 308),

('x:crm_churn_risk', 'crm', 'Customers', 'Churn and renewal risk',
 'Which customers are buying less, have stopped, or have a subscription that is cancelling or due for renewal?',
$s$
with inv as (
  select coalesce(c.name, nullif(btrim(i.customer_name), ''), 'Unknown customer') as customer,
         i.customer_id, coalesce(i.base_amount, i.amount) as amt, coalesce(i.invoice_date, i.created_at::date) as dt
  from accounting.invoices i
  left join accounting.customers c on c.id = i.customer_id and c.tenant_id = $1
  where i.tenant_id = $1 and i.status not in ('draft','void')
    and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365
), cs as (
  select customer, max(customer_id::text) as customer_id,
         coalesce(sum(amt) filter (where dt >= current_date - 182), 0) as last_6m,
         coalesce(sum(amt) filter (where dt < current_date - 182), 0) as prior_6m,
         max(dt) as last_purchase
  from inv group by customer
), subs as (
  select s.customer_id::text as customer_id,
         sum(s.mrr) filter (where s.status in ('active','past_due','trial','paused')) as mrr,
         bool_or(s.cancel_at_period_end and s.status in ('active','past_due','trial','paused')) as cancelling,
         bool_or(s.status in ('past_due','paused')) as troubled,
         bool_or(s.status = 'cancelled' and coalesce(s.ended_at, s.created_at) >= now() - interval '90 days') as cancelled_recent,
         min(coalesce(s.end_date, s.next_billing_date)) filter (where s.status in ('active','past_due','trial') and coalesce(s.auto_renew, true) = false) as renewal_due
  from billing.subscriptions s where s.tenant_id = $1 and s.customer_id is not null
  group by s.customer_id
), hl as (
  select distinct on (co.customer_id) co.customer_id::text as customer_id, h.band, h.score
  from crm.health_snapshots h join crm.companies co on co.id = h.company_id and co.tenant_id = $1
  where h.tenant_id = $1 and co.customer_id is not null
  order by co.customer_id, h.on_date desc
), j as (
  select cs.*, sb.mrr, sb.cancelling, sb.troubled, sb.cancelled_recent, sb.renewal_due, hl.band, hl.score,
         case when coalesce(sb.cancelling, false) or coalesce(sb.cancelled_recent, false) then 'Subscription cancelling or cancelled'
              when cs.prior_6m > 0 and cs.last_6m = 0 then 'Stopped buying'
              when cs.prior_6m > 0 and cs.last_6m < cs.prior_6m * 0.5 then 'Buying less than half of before'
              when coalesce(sb.troubled, false) then 'Subscription overdue or paused'
              when cs.prior_6m > 0 and cs.last_6m < cs.prior_6m * 0.75 then 'Buying a quarter less'
              when sb.renewal_due <= current_date + 30 then 'Renewal due within 30 days'
              when cs.last_purchase < current_date - 90 then 'No purchase for 90 days' end as reason
  from cs
  left join subs sb on sb.customer_id = cs.customer_id
  left join hl on hl.customer_id = cs.customer_id
)
select customer,
       case when reason in ('Subscription cancelling or cancelled','Stopped buying','Buying less than half of before') then 'High' else 'Medium' end as risk,
       reason,
       last_6m as sales_last_6m,
       prior_6m as sales_prior_6m,
       round(100 * (last_6m - prior_6m) / nullif(prior_6m, 0), 1) as change_pct,
       last_purchase,
       mrr as subscription_per_month,
       renewal_due,
       coalesce(initcap(band) || coalesce(' (' || score || ')', ''), 'Not scored') as health
from j
where reason is not null
order by case when reason in ('Subscription cancelling or cancelled','Stopped buying','Buying less than half of before') then 1 else 2 end, prior_6m desc, customer
limit 50
$s$,
$s$
with inv as (
  select coalesce(c.name, nullif(btrim(i.customer_name), ''), 'Unknown customer') as customer, coalesce(i.base_amount, i.amount) as amt,
         coalesce(i.invoice_date, i.created_at::date) as dt
  from accounting.invoices i left join accounting.customers c on c.id = i.customer_id and c.tenant_id = $1
  where i.tenant_id = $1 and i.status not in ('draft','void') and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365
), cs as (
  select customer, coalesce(sum(amt) filter (where dt >= current_date - 182), 0) as l6, coalesce(sum(amt) filter (where dt < current_date - 182), 0) as p6
  from inv group by customer
)
select format('%s customers bought in the last 12 months. %s stopped buying in the last 6 months and %s are buying less than half of what they did before, together %s %s of sales in the 6 months before. %s subscriptions are set to cancel.',
  count(*), count(*) filter (where p6 > 0 and l6 = 0), count(*) filter (where p6 > 0 and l6 > 0 and l6 < p6 * 0.5),
  to_char(coalesce(sum(p6) filter (where p6 > 0 and l6 < p6 * 0.5), 0), 'FM999,999,999,990'), accounting.base_currency($1),
  (select count(*) from billing.subscriptions s where s.tenant_id = $1 and s.cancel_at_period_end and s.status in ('active','past_due','trial','paused')))
from cs
$s$,
'[{"key":"customer","label":"Customer","type":"text"},{"key":"risk","label":"Risk","type":"text"},{"key":"reason","label":"Why","type":"text"},{"key":"sales_last_6m","label":"Sales last 6 months","type":"money"},{"key":"sales_prior_6m","label":"Sales 6 months before","type":"money"},{"key":"change_pct","label":"Change","type":"pct"},{"key":"last_purchase","label":"Last purchase","type":"date"},{"key":"subscription_per_month","label":"Subscription per month (its own currency)","type":"number"},{"key":"renewal_due","label":"Renewal or end date","type":"date"},{"key":"health","label":"Health score","type":"text"}]'::jsonb,
 'accounting.invoices', 309)

on conflict (key) do update set module=excluded.module, grp=excluded.grp, title=excluded.title, question=excluded.question, sql=excluded.sql, summary_sql=excluded.summary_sql, columns=excluded.columns, requires=excluded.requires, sort=excluded.sort;

-- ===================== report_plan statuses =====================
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_hiring_plan', reason=null where heading='HR' and n=1;
update intelligence.report_plan set status='live', live_key='payroll_share', spec_key=null, reason=null where heading='HR' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_turnover_risk', reason=null where heading='HR' and n=3;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_top_performers', reason=null where heading='HR' and n=4;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_pay_comparison', reason='Market comparison only appears once the company loads market pay rates in Compensation; until then it compares people in the same job and against pay bands.' where heading='HR' and n=5;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_sales_per_employee', reason=null where heading='HR' and n=6;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_succession_pipeline', reason=null where heading='HR' and n=7;
update intelligence.report_plan set status='not_possible', live_key=null, spec_key=null, reason='The ERP records job openings, applicants and hires, but not what is spent on job adverts, agencies or interview time, so there is no cost to divide by hires.' where heading='HR' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_sick_absence', reason=null where heading='HR' and n=9;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:hr_salary_forecast', reason=null where heading='HR' and n=10;

update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_turnover', reason=null where heading='INVENTORY' and n=1;
update intelligence.report_plan set status='live', live_key='slow_stock', spec_key=null, reason=null where heading='INVENTORY' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_cogs_trend', reason=null where heading='INVENTORY' and n=3;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_supplier_concentration', reason=null where heading='INVENTORY' and n=4;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_level_vs_target', reason=null where heading='INVENTORY' and n=5;
update intelligence.report_plan set status='live', live_key='page:/dashboard/analytics/framework-report?f=abc_xyz', spec_key=null, reason=null where heading='INVENTORY' and n=6;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_writeoff_trend', reason=null where heading='INVENTORY' and n=7;
update intelligence.report_plan set status='live', live_key='supplier_delivery', spec_key=null, reason=null where heading='INVENTORY' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:inv_money_tied_up', reason='Shows money tied up and days of cover; no holding-cost percentage is applied because the ERP holds no storage, insurance or finance cost rate.' where heading='INVENTORY' and n=9;
update intelligence.report_plan set status='not_possible', live_key=null, spec_key=null, reason='The ERP does not store a demand forecast for stock items, so there is nothing to compare actual sales against.' where heading='INVENTORY' and n=10;

update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_stage_conversion', reason=null where heading='CRM' and n=1;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_win_rate', reason=null where heading='CRM' and n=2;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_rep_ranking', reason=null where heading='CRM' and n=3;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_stage_time', reason=null where heading='CRM' and n=4;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_cac', reason='Uses marketing spend recorded in Marketing, Spend; sales staff time is not included.' where heading='CRM' and n=5;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_lost_deals', reason=null where heading='CRM' and n=6;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_account_whitespace', reason=null where heading='CRM' and n=7;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_forecast_accuracy', reason=null where heading='CRM' and n=8;
update intelligence.report_plan set status='built', live_key=null, spec_key='x:crm_churn_risk', reason=null where heading='CRM' and n=9;
update intelligence.report_plan set status='live', live_key='page:/dashboard/analytics/framework-report?f=clv', spec_key=null, reason=null where heading='CRM' and n=10;

-- Report specs: SHOP, MANUFACTURING, PROJECTS (30 titles)
-- Built specs are upserted into intelligence.report_specs; every title gets a report_plan status.

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort) values

-- ===================== SHOP =====================
('x:shop_daily_sales', 'shop', 'Shop', 'Daily Sales & Trend',
 'How much did the shop sell each day over the last 30 days, online and at the till, and which way is it heading?',
 $s$with d as (select generate_series(current_date - 29, current_date, interval '1 day')::date as day),
o as (select created_at::date as day, count(*) as orders, sum(total) as sales,
             sum(total) filter (where channel = 'online') as online_sales,
             sum(total) filter (where channel = 'pos') as pos_sales
        from commerce.orders
       where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 29
       group by 1)
select d.day, coalesce(o.orders, 0) as orders, round(coalesce(o.sales, 0), 2) as sales,
       round(coalesce(o.online_sales, 0), 2) as online_sales, round(coalesce(o.pos_sales, 0), 2) as till_sales,
       round(avg(coalesce(o.sales, 0)) over (order by d.day rows between 6 preceding and current row), 2) as seven_day_average
  from d left join o on o.day = d.day
 order by d.day desc
 limit 30$s$,
 $s$select 'Last 7 days: ' || s.n7 || ' orders worth ' || accounting.base_currency($1) || ' ' || to_char(s.c7, 'FM999,999,999,990.00')
       || ', against ' || to_char(s.p7, 'FM999,999,999,990.00') || ' in the 7 days before'
       || case when s.p7 > 0 then ' (' || case when s.c7 >= s.p7 then 'up ' else 'down ' end || abs(round((s.c7 - s.p7) / s.p7 * 100)) || '%).' else '.' end
  from (select count(*) filter (where created_at >= current_date - 6) as n7,
               coalesce(sum(total) filter (where created_at >= current_date - 6), 0) as c7,
               coalesce(sum(total) filter (where created_at < current_date - 6), 0) as p7
          from commerce.orders
         where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 13) s$s$,
 '[{"key":"day","label":"Day","type":"date"},{"key":"orders","label":"Orders","type":"number"},{"key":"sales","label":"Sales","type":"money"},{"key":"online_sales","label":"Online","type":"money"},{"key":"till_sales","label":"Shop till","type":"money"},{"key":"seven_day_average","label":"7-day average","type":"money"}]'::jsonb,
 'commerce.orders', 301),

('x:shop_aov_trend', 'shop', 'Shop', 'Average Order Value (AOV) & Trend',
 'How much does a customer spend per order, week by week for the last 12 weeks, online and at the till?',
 $s$with w as (select generate_series(date_trunc('week', current_date::timestamp) - interval '11 weeks', date_trunc('week', current_date::timestamp), interval '1 week')::date as week_start),
o as (select date_trunc('week', created_at)::date as week_start, count(*) as orders, sum(total) as sales,
             sum(total) filter (where channel = 'online') as os, count(*) filter (where channel = 'online') as oc,
             sum(total) filter (where channel = 'pos') as ps, count(*) filter (where channel = 'pos') as pc
        from commerce.orders
       where tenant_id = $1 and status <> 'cancelled' and created_at >= date_trunc('week', current_date::timestamp) - interval '11 weeks'
       group by 1)
select w.week_start, coalesce(o.orders, 0) as orders, round(coalesce(o.sales, 0), 2) as sales,
       round(o.sales / nullif(o.orders, 0), 2) as average_order,
       round(o.os / nullif(o.oc, 0), 2) as online_average,
       round(o.ps / nullif(o.pc, 0), 2) as till_average,
       round((o.sales / nullif(o.orders, 0)) / nullif(lag(o.sales / nullif(o.orders, 0)) over (order by w.week_start), 0) * 100 - 100, 1) as change_pct
  from w left join o on o.week_start = w.week_start
 order by w.week_start desc
 limit 12$s$,
 $s$select 'Average order in the last 30 days: ' || accounting.base_currency($1) || ' ' || coalesce(to_char(s.c, 'FM999,999,999,990.00'), '0.00')
       || ' over ' || s.n || ' orders'
       || case when s.p > 0 and s.c is not null then ', ' || case when s.c >= s.p then 'up ' else 'down ' end || abs(round((s.c - s.p) / s.p * 100)) || '% on the 30 days before (' || to_char(s.p, 'FM999,999,999,990.00') || ').' else '.' end
  from (select count(*) filter (where created_at >= current_date - 29) as n,
               avg(total) filter (where created_at >= current_date - 29) as c,
               avg(total) filter (where created_at < current_date - 29) as p
          from commerce.orders
         where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 59) s$s$,
 '[{"key":"week_start","label":"Week starting","type":"date"},{"key":"orders","label":"Orders","type":"number"},{"key":"sales","label":"Sales","type":"money"},{"key":"average_order","label":"Average order","type":"money"},{"key":"online_average","label":"Online average","type":"money"},{"key":"till_average","label":"Till average","type":"money"},{"key":"change_pct","label":"Change vs week before","type":"pct"}]'::jsonb,
 'commerce.orders', 302),

('x:shop_product_mix', 'shop', 'Shop', 'Product Mix & Profitability',
 'Which products make up shop sales in the last 90 days, and how much profit does each one leave after stock cost?',
 $s$with s as (select l.item_id, min(l.name) as product, sum(l.quantity) as units, sum(l.net) as net_sales
        from commerce.order_lines l
        join commerce.orders o on o.id = l.order_id and o.tenant_id = $1
       where l.tenant_id = $1 and o.status <> 'cancelled' and o.created_at >= current_date - 90
       group by l.item_id, case when l.item_id is null then l.name end)
select coalesce(i.name, s.product, 'Unnamed product') as product, s.units,
       round(s.net_sales, 2) as sales,
       round(100 * s.net_sales / nullif(sum(s.net_sales) over (), 0), 1) as share_of_sales_pct,
       round(s.units * i.avg_cost, 2) as stock_cost,
       round(s.net_sales - s.units * i.avg_cost, 2) as gross_profit,
       round((s.net_sales - s.units * i.avg_cost) / nullif(s.net_sales, 0) * 100, 1) as margin_pct
  from s left join inventory.items i on i.id = s.item_id and i.tenant_id = $1
 order by s.net_sales desc nulls last
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No shop sales in the last 90 days.' else
       count(*) || ' products sold in the last 90 days for ' || accounting.base_currency($1) || ' ' || to_char(sum(net), 'FM999,999,999,990.00')
       || ' before tax. Top seller ' || (array_agg(product order by net desc))[1] || ' brought ' || round(100 * max(net) / nullif(sum(net), 0)) || '% of sales.'
       || coalesce(' Gross margin on products with a known cost: ' || round(100 * sum(net - units * cost) filter (where cost is not null) / nullif(sum(net) filter (where cost is not null), 0), 1) || '%.', '') end
  from (select coalesce(i.name, min(l.name)) as product, sum(l.quantity) as units, sum(l.net) as net, max(i.avg_cost) as cost
          from commerce.order_lines l
          join commerce.orders o on o.id = l.order_id and o.tenant_id = $1
          left join inventory.items i on i.id = l.item_id and i.tenant_id = $1
         where l.tenant_id = $1 and o.status <> 'cancelled' and o.created_at >= current_date - 90
         group by l.item_id, i.name, case when l.item_id is null then l.name end) x$s$,
 '[{"key":"product","label":"Product","type":"text"},{"key":"units","label":"Units sold","type":"number"},{"key":"sales","label":"Sales before tax","type":"money"},{"key":"share_of_sales_pct","label":"Share of sales","type":"pct"},{"key":"stock_cost","label":"Stock cost","type":"money"},{"key":"gross_profit","label":"Gross profit","type":"money"},{"key":"margin_pct","label":"Margin","type":"pct"}]'::jsonb,
 'commerce.order_lines', 303),

('x:shop_customer_retention', 'shop', 'Shop', 'Customer Acquisition & Retention',
 'How many new buyers does the shop win each month, and how many come back? (Buyers are known by customer record or email; anonymous till sales are left out.)',
 $s$with o as (select coalesce(customer_id::text, nullif(lower(btrim(email)), '')) as buyer, created_at
        from commerce.orders where tenant_id = $1 and status <> 'cancelled'),
f as (select buyer, min(created_at) as first_at from o where buyer is not null group by buyer),
m as (select date_trunc('month', o.created_at)::date as month, o.buyer, min(f.first_at) as first_at
        from o join f on f.buyer = o.buyer group by 1, 2)
select month, count(*) as buyers,
       count(*) filter (where date_trunc('month', first_at)::date = month) as new_buyers,
       count(*) filter (where date_trunc('month', first_at)::date < month) as returning_buyers,
       round(100.0 * count(*) filter (where date_trunc('month', first_at)::date < month) / nullif(count(*), 0), 1) as returning_pct
  from m
 where month >= (date_trunc('month', current_date::timestamp) - interval '11 months')::date
 group by month
 order by month desc
 limit 12$s$,
 $s$select count(*) || ' known buyers have ordered from the shop; ' || count(*) filter (where n > 1) || ' ('
       || coalesce(round(100.0 * count(*) filter (where n > 1) / nullif(count(*), 0)), 0) || '%) came back for another order. '
       || count(*) filter (where first_at >= current_date - 29) || ' were new in the last 30 days.'
  from (select coalesce(customer_id::text, nullif(lower(btrim(email)), '')) as buyer, count(*) as n, min(created_at) as first_at
          from commerce.orders where tenant_id = $1 and status <> 'cancelled'
         group by 1) b
 where buyer is not null$s$,
 '[{"key":"month","label":"Month","type":"date"},{"key":"buyers","label":"Buyers","type":"number"},{"key":"new_buyers","label":"New buyers","type":"number"},{"key":"returning_buyers","label":"Returning buyers","type":"number"},{"key":"returning_pct","label":"Returning share","type":"pct"}]'::jsonb,
 'commerce.orders', 304),

('x:shop_returns', 'shop', 'Shop', 'Return Rate & Impact',
 'Which products come back most in the last 180 days, and how much money has been refunded?',
 $s$select min(l.name) as product, sum(l.quantity) as units_sold, sum(coalesce(l.returned, 0)) as units_returned,
       round(100.0 * sum(coalesce(l.returned, 0)) / nullif(sum(l.quantity), 0), 1) as return_rate_pct,
       round(sum(coalesce(l.refunded, 0)), 2) as refunded,
       round(100 * sum(coalesce(l.refunded, 0)) / nullif(sum(l.total), 0), 1) as refunded_pct_of_sales
  from commerce.order_lines l
  join commerce.orders o on o.id = l.order_id and o.tenant_id = $1
 where l.tenant_id = $1 and o.status <> 'cancelled' and o.created_at >= current_date - 180
 group by coalesce(l.item_id::text, l.name)
having sum(coalesce(l.returned, 0)) > 0 or sum(coalesce(l.refunded, 0)) > 0
 order by refunded desc, units_returned desc
 limit 50$s$,
 $s$select count(*) filter (where coalesce(refunded, 0) > 0) || ' of ' || count(*) || ' orders in the last 180 days had money back ('
       || coalesce(round(100.0 * count(*) filter (where coalesce(refunded, 0) > 0) / nullif(count(*), 0), 1), 0) || '%). Refunds total '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(refunded), 0), 'FM999,999,999,990.00')
       || ', which is ' || coalesce(round(100 * sum(refunded) / nullif(sum(total), 0), 1), 0) || '% of sales.'
  from commerce.orders where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 180$s$,
 '[{"key":"product","label":"Product","type":"text"},{"key":"units_sold","label":"Units sold","type":"number"},{"key":"units_returned","label":"Units returned","type":"number"},{"key":"return_rate_pct","label":"Return rate","type":"pct"},{"key":"refunded","label":"Refunded","type":"money"},{"key":"refunded_pct_of_sales","label":"Refunded share of sales","type":"pct"}]'::jsonb,
 'commerce.order_lines', 305),

('x:shop_payment_methods', 'shop', 'Shop', 'Payment Methods & Conversion',
 'How do customers pay, and for each way of paying how many orders actually get paid versus cancelled or left waiting (last 90 days)?',
 $s$select case payment_method when 'card_online' then 'Card online' when 'bank_transfer' then 'Bank transfer'
            when 'pay_on_delivery' then 'Pay on delivery' when 'register' then 'Shop till' else coalesce(payment_method, 'Not set') end as payment_method,
       count(*) as orders,
       count(*) filter (where paid_at is not null or status in ('paid', 'packed', 'shipped', 'refunded')) as paid_orders,
       count(*) filter (where status = 'cancelled') as cancelled_orders,
       count(*) filter (where status = 'new' and paid_at is null) as waiting_for_payment,
       round(100.0 * count(*) filter (where paid_at is not null or status in ('paid', 'packed', 'shipped', 'refunded')) / nullif(count(*), 0), 1) as paid_pct,
       round(coalesce(sum(total) filter (where status <> 'cancelled'), 0), 2) as sales,
       round(100 * sum(total) filter (where status <> 'cancelled') / nullif(sum(sum(total) filter (where status <> 'cancelled')) over (), 0), 1) as share_of_sales_pct
  from commerce.orders
 where tenant_id = $1 and created_at >= current_date - 90
 group by 1
 order by orders desc
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No orders in the last 90 days.' else
       count(*) || ' orders in the last 90 days; ' || round(100.0 * count(*) filter (where paid_at is not null or status in ('paid', 'packed', 'shipped', 'refunded')) / count(*)) || '% were paid and '
       || round(100.0 * count(*) filter (where status = 'cancelled') / count(*)) || '% cancelled. Most used: '
       || (select case payment_method when 'card_online' then 'card online' when 'bank_transfer' then 'bank transfer' when 'pay_on_delivery' then 'pay on delivery' when 'register' then 'shop till' else coalesce(payment_method, 'not set') end
             from commerce.orders where tenant_id = $1 and created_at >= current_date - 90 group by payment_method order by count(*) desc limit 1) || '.' end
  from commerce.orders where tenant_id = $1 and created_at >= current_date - 90$s$,
 '[{"key":"payment_method","label":"Payment method","type":"text"},{"key":"orders","label":"Orders","type":"number"},{"key":"paid_orders","label":"Paid","type":"number"},{"key":"cancelled_orders","label":"Cancelled","type":"number"},{"key":"waiting_for_payment","label":"Waiting for payment","type":"number"},{"key":"paid_pct","label":"Paid rate","type":"pct"},{"key":"sales","label":"Sales","type":"money"},{"key":"share_of_sales_pct","label":"Share of sales","type":"pct"}]'::jsonb,
 'commerce.orders', 306),

('x:shop_promo_codes', 'shop', 'Shop', 'Promotional Effectiveness',
 'For each discount code in the last 12 months: how often was it used, what did it cost in discounts, and how big were the orders compared with orders without a code?',
 $s$with r as (select d.code_id, max(d.code) as code, count(*) as uses,
             count(distinct coalesce(d.customer_id::text, lower(d.email))) as customers,
             sum(d.amount) as discount_given, sum(coalesce(d.shipping_saved, 0)) as shipping_saved,
             sum(o.total) as order_sales, avg(o.total) as avg_order
        from commerce.discount_redemptions d
        left join commerce.orders o on o.id = d.order_id and o.tenant_id = $1
       where d.tenant_id = $1 and d.created_at >= current_date - 365
       group by d.code_id),
c as (select * from commerce.discount_codes where tenant_id = $1),
b as (select avg(total) as avg_no_code from commerce.orders
       where tenant_id = $1 and status <> 'cancelled' and discount_code_id is null and discount_code is null and created_at >= current_date - 365)
select coalesce(c.code, r.code) as code,
       case when c.active then 'Active' when c.id is null then 'Deleted' else 'Off' end as state,
       coalesce(r.uses, 0) as uses, coalesce(r.customers, 0) as customers,
       round(coalesce(r.discount_given, 0) + coalesce(r.shipping_saved, 0), 2) as discount_given,
       round(coalesce(r.order_sales, 0), 2) as sales_with_code,
       round(r.avg_order, 2) as average_order_with_code,
       round(b.avg_no_code, 2) as average_order_without_code,
       round((coalesce(r.discount_given, 0) + coalesce(r.shipping_saved, 0)) / nullif(r.order_sales, 0) * 100, 1) as discount_pct_of_sales
  from c full join r on r.code_id = c.id
  cross join b
 order by coalesce(r.order_sales, 0) desc, coalesce(c.code, r.code)
 limit 50$s$,
 $s$select count(*) filter (where coalesce(discount_code_id::text, discount_code) is not null) || ' of ' || count(*)
       || ' orders in the last 12 months used a discount code ('
       || coalesce(round(100.0 * count(*) filter (where coalesce(discount_code_id::text, discount_code) is not null) / nullif(count(*), 0)), 0) || '%). Discounts given: '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(discount) filter (where coalesce(discount_code_id::text, discount_code) is not null), 0), 'FM999,999,999,990.00')
       || '. Average order with a code ' || coalesce(to_char(avg(total) filter (where coalesce(discount_code_id::text, discount_code) is not null), 'FM999,999,999,990.00'), '-')
       || ' vs ' || coalesce(to_char(avg(total) filter (where coalesce(discount_code_id::text, discount_code) is null), 'FM999,999,999,990.00'), '-') || ' without.'
  from commerce.orders where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 365$s$,
 '[{"key":"code","label":"Code","type":"text"},{"key":"state","label":"State","type":"text"},{"key":"uses","label":"Times used","type":"number"},{"key":"customers","label":"Customers","type":"number"},{"key":"discount_given","label":"Discount given","type":"money"},{"key":"sales_with_code","label":"Sales with code","type":"money"},{"key":"average_order_with_code","label":"Average order with code","type":"money"},{"key":"average_order_without_code","label":"Average order without code","type":"money"},{"key":"discount_pct_of_sales","label":"Discount as share of sales","type":"pct"}]'::jsonb,
 'commerce.discount_redemptions', 307),

('x:shop_stock_vs_sales', 'shop', 'Shop', 'Inventory vs Sales Mismatch',
 'Which shop products have stock that does not match how fast they sell: stock with no sales, selling but out of stock, running out within 2 weeks, or more than 6 months of stock (based on the last 90 days)?',
 $s$with s as (select l.item_id, sum(l.quantity) as sold
        from commerce.order_lines l
        join commerce.orders o on o.id = l.order_id and o.tenant_id = $1
       where l.tenant_id = $1 and o.status <> 'cancelled' and o.created_at >= current_date - 90 and l.item_id is not null
       group by l.item_id),
x as (select i.name as item, i.sku, coalesce(i.quantity, 0) as in_stock, coalesce(s.sold, 0) as sold_90_days,
             round(coalesce(s.sold, 0) / 3.0, 1) as monthly_sales,
             case when coalesce(s.sold, 0) > 0 then round(coalesce(i.quantity, 0) / (s.sold / 90.0)) end as days_of_stock,
             round(coalesce(i.stock_value, coalesce(i.quantity, 0) * i.avg_cost), 2) as stock_value,
             case when coalesce(s.sold, 0) = 0 and coalesce(i.quantity, 0) > 0 then 'Stock but no sales'
                  when coalesce(i.quantity, 0) <= 0 and coalesce(s.sold, 0) > 0 then 'Selling but out of stock'
                  when coalesce(s.sold, 0) > 0 and i.quantity / (s.sold / 90.0) < 14 then 'Runs out within 2 weeks'
                  when coalesce(s.sold, 0) > 0 and i.quantity / (s.sold / 90.0) > 180 then 'More than 6 months of stock' end as mismatch
        from inventory.items i
        left join s on s.item_id = i.id
       where i.tenant_id = $1
         and (s.item_id is not null or exists (select 1 from commerce.shop_products sp where sp.tenant_id = $1 and sp.stock_item_id = i.id)))
select * from x where mismatch is not null
 order by case mismatch when 'Selling but out of stock' then 1 when 'Runs out within 2 weeks' then 2 when 'Stock but no sales' then 3 else 4 end, stock_value desc nulls last
 limit 50$s$,
 $s$with s as (select l.item_id, sum(l.quantity) as sold from commerce.order_lines l join commerce.orders o on o.id = l.order_id and o.tenant_id = $1
              where l.tenant_id = $1 and o.status <> 'cancelled' and o.created_at >= current_date - 90 and l.item_id is not null group by l.item_id),
x as (select coalesce(i.quantity, 0) as q, coalesce(s.sold, 0) as sold, coalesce(i.stock_value, coalesce(i.quantity, 0) * i.avg_cost, 0) as val
        from inventory.items i left join s on s.item_id = i.id
       where i.tenant_id = $1 and (s.item_id is not null or exists (select 1 from commerce.shop_products sp where sp.tenant_id = $1 and sp.stock_item_id = i.id)))
select count(*) filter (where sold = 0 and q > 0) || ' shop products have stock but no sales in 90 days (' || accounting.base_currency($1) || ' '
       || to_char(coalesce(sum(val) filter (where sold = 0 and q > 0), 0), 'FM999,999,999,990.00') || ' tied up); '
       || count(*) filter (where sold > 0 and q <= 0) || ' are selling but out of stock; '
       || count(*) filter (where sold > 0 and q > 0 and q / (sold / 90.0) < 14) || ' will run out within 2 weeks.'
  from x$s$,
 '[{"key":"item","label":"Product","type":"text"},{"key":"sku","label":"SKU","type":"text"},{"key":"in_stock","label":"In stock","type":"number"},{"key":"sold_90_days","label":"Sold in 90 days","type":"number"},{"key":"monthly_sales","label":"Sold per month","type":"number"},{"key":"days_of_stock","label":"Days of stock left","type":"number"},{"key":"stock_value","label":"Stock value","type":"money"},{"key":"mismatch","label":"Problem","type":"text"}]'::jsonb,
 'inventory.items', 308),

('x:shop_cart_abandonment', 'shop', 'Shop', 'Cart Abandonment Rate',
 'Each month, how many online checkouts were started, how many became orders, how many were left behind, and how much did reminder emails win back?',
 $s$select date_trunc('month', created_at)::date as month, count(*) as carts,
       count(*) filter (where status in ('recovered', 'completed') or order_id is not null) as became_orders,
       count(*) filter (where status = 'recovered') as won_back_by_email,
       count(*) filter (where status in ('open', 'emailed', 'expired') and order_id is null) as abandoned,
       round(100.0 * count(*) filter (where status in ('open', 'emailed', 'expired') and order_id is null) / nullif(count(*), 0), 1) as abandonment_pct,
       round(coalesce(sum(total) filter (where status in ('open', 'emailed', 'expired') and order_id is null), 0), 2) as value_left,
       round(coalesce(sum(coalesce(order_total, total)) filter (where status = 'recovered'), 0), 2) as value_won_back
  from commerce.abandoned_carts
 where tenant_id = $1 and created_at >= date_trunc('month', current_date::timestamp) - interval '11 months'
 group by 1
 order by 1 desc
 limit 12$s$,
 $s$select case when count(*) = 0 then 'No checkouts tracked in the last 90 days.' else
       count(*) || ' checkouts started in the last 90 days; ' || count(*) filter (where status in ('open', 'emailed', 'expired') and order_id is null) || ' were abandoned ('
       || round(100.0 * count(*) filter (where status in ('open', 'emailed', 'expired') and order_id is null) / count(*)) || '%), leaving '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(total) filter (where status in ('open', 'emailed', 'expired') and order_id is null), 0), 'FM999,999,999,990.00')
       || ' unsold. Reminder emails won back ' || count(*) filter (where status = 'recovered') || '.' end
  from commerce.abandoned_carts where tenant_id = $1 and created_at >= current_date - 90$s$,
 '[{"key":"month","label":"Month","type":"date"},{"key":"carts","label":"Checkouts started","type":"number"},{"key":"became_orders","label":"Became orders","type":"number"},{"key":"won_back_by_email","label":"Won back by email","type":"number"},{"key":"abandoned","label":"Abandoned","type":"number"},{"key":"abandonment_pct","label":"Abandonment rate","type":"pct"},{"key":"value_left","label":"Value left in carts","type":"money"},{"key":"value_won_back","label":"Value won back","type":"money"}]'::jsonb,
 'commerce.abandoned_carts', 309),

('x:shop_geo_sales', 'shop', 'Shop', 'Geographic Sales Performance',
 'Where do shop sales come from by country and city over the last 12 months, and how do order sizes and refunds compare?',
 $s$select coalesce(nullif(btrim(country), ''), case when channel = 'pos' then 'In shop (no address)' else 'Not given' end) as country,
       coalesce(nullif(initcap(btrim(city)), ''), '-') as city,
       count(*) as orders,
       count(distinct coalesce(customer_id::text, nullif(lower(email), ''))) as customers,
       round(sum(total), 2) as sales,
       round(avg(total), 2) as average_order,
       round(100 * sum(total) / nullif(sum(sum(total)) over (), 0), 1) as share_of_sales_pct,
       round(coalesce(sum(refunded), 0), 2) as refunded
  from commerce.orders
 where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 365
 group by 1, 2
 order by sales desc nulls last
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No shop sales in the last 12 months.' else
       'Sales in the last 12 months reached ' || count(distinct nullif(btrim(country), '')) || ' countries. Biggest: '
       || coalesce((select coalesce(nullif(btrim(country), ''), case when channel = 'pos' then 'in shop' else 'no address' end) || coalesce(' with ' || round(100 * sum(total) / nullif(sum(sum(total)) over (), 0)) || '% of sales', '')
             from commerce.orders where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 365
            group by coalesce(nullif(btrim(country), ''), case when channel = 'pos' then 'in shop' else 'no address' end) order by sum(total) desc nulls last limit 1), '-') || '.' end
  from commerce.orders where tenant_id = $1 and status <> 'cancelled' and created_at >= current_date - 365$s$,
 '[{"key":"country","label":"Country","type":"text"},{"key":"city","label":"City","type":"text"},{"key":"orders","label":"Orders","type":"number"},{"key":"customers","label":"Customers","type":"number"},{"key":"sales","label":"Sales","type":"money"},{"key":"average_order","label":"Average order","type":"money"},{"key":"share_of_sales_pct","label":"Share of sales","type":"pct"},{"key":"refunded","label":"Refunded","type":"money"}]'::jsonb,
 'commerce.orders', 310),

-- ===================== MANUFACTURING =====================
('x:mfg_output_vs_target', 'manufacturing', 'Manufacturing', 'Production Output vs Target',
 'For each production order (open, or created in the last 180 days), how many units were planned, how many were made, and did it hit the target on time?',
 $s$select o.number as order_no, coalesce(i.name, 'Unknown product') as product, initcap(replace(o.status, '_', ' ')) as status,
       o.quantity as target_units, o.produced as units_made, o.scrapped as units_scrapped,
       greatest(o.quantity - o.produced, 0) as still_to_make,
       round(100.0 * o.produced / nullif(o.quantity, 0), 1) as pct_of_target,
       o.due_date,
       case when o.status <> 'done' and o.due_date < current_date then 'Late'
            when o.status = 'done' and o.produced < o.quantity then 'Finished short'
            when o.status = 'done' and o.due_date is not null and o.done_at::date > o.due_date then 'Target met, late'
            when o.status = 'done' then 'Target met'
            else 'In progress' end as result
  from mfg.orders o
  left join inventory.items i on i.id = o.item_id and i.tenant_id = $1
 where o.tenant_id = $1 and o.status not in ('cancelled', 'draft')
   and (o.status in ('confirmed', 'in_progress') or o.created_at >= current_date - 180)
 order by (o.status in ('confirmed', 'in_progress')) desc, o.due_date nulls last, o.number desc
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No production orders in the last 180 days.' else
       'Last 180 days: ' || coalesce(sum(produced), 0) || ' units made against a target of ' || coalesce(sum(quantity), 0) || ' ('
       || coalesce(round(100.0 * sum(produced) / nullif(sum(quantity), 0)), 0) || '%). '
       || count(*) filter (where status = 'done' and produced >= quantity) || ' of ' || count(*) filter (where status = 'done') || ' finished orders hit their target; '
       || count(*) filter (where status in ('confirmed', 'in_progress') and due_date < current_date) || ' open orders are past due.' end
  from mfg.orders where tenant_id = $1 and status not in ('cancelled', 'draft')
   and (status in ('confirmed', 'in_progress') or created_at >= current_date - 180)$s$,
 '[{"key":"order_no","label":"Order","type":"number"},{"key":"product","label":"Product","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"target_units","label":"Target","type":"number"},{"key":"units_made","label":"Made","type":"number"},{"key":"units_scrapped","label":"Scrapped","type":"number"},{"key":"still_to_make","label":"Still to make","type":"number"},{"key":"pct_of_target","label":"% of target","type":"pct"},{"key":"due_date","label":"Due","type":"date"},{"key":"result","label":"Result","type":"text"}]'::jsonb,
 'mfg.orders', 401),

('x:mfg_cost_per_unit', 'manufacturing', 'Manufacturing', 'Cost per Unit Trending',
 'What does each good unit cost to make, month by month for the last 12 months, split into materials, labour and scrap?',
 $s$with m as (select o.item_id, date_trunc('month', p.created_at)::date as month, sum(p.quantity) as units,
             sum(p.material_cost) as mat, sum(p.labour_cost) as lab, sum(p.scrap_cost) as scr
        from mfg.productions p
        join mfg.orders o on o.id = p.order_id and o.tenant_id = $1
       where p.tenant_id = $1 and p.created_at >= date_trunc('month', current_date::timestamp) - interval '11 months'
       group by 1, 2),
c as (select m.*, (mat + lab) / nullif(units, 0) as cpu,
             lag((mat + lab) / nullif(units, 0)) over (partition by item_id order by month) as prev
        from m)
select coalesce(i.name, 'Unknown product') as product, c.month, c.units as units_made,
       round(c.mat / nullif(c.units, 0), 2) as material_per_unit,
       round(c.lab / nullif(c.units, 0), 2) as labour_per_unit,
       round(c.scr / nullif(c.units, 0), 2) as scrap_per_unit,
       round(c.cpu, 2) as cost_per_unit,
       round((c.cpu / nullif(c.prev, 0) - 1) * 100, 1) as change_pct
  from c left join inventory.items i on i.id = c.item_id and i.tenant_id = $1
 order by c.month desc, c.units desc
 limit 50$s$,
 $s$select case when sum(quantity) is null or sum(quantity) = 0 then 'No production reported in the last 90 days.' else
       'Last 90 days: ' || sum(quantity) || ' good units cost ' || accounting.base_currency($1) || ' ' || to_char(sum(material_cost + labour_cost), 'FM999,999,999,990.00')
       || ' to make, ' || to_char(sum(material_cost + labour_cost) / sum(quantity), 'FM999,999,990.00') || ' per unit ('
       || round(100 * sum(material_cost) / nullif(sum(material_cost + labour_cost), 0)) || '% materials, '
       || round(100 * sum(labour_cost) / nullif(sum(material_cost + labour_cost), 0)) || '% labour).' end
  from mfg.productions where tenant_id = $1 and created_at >= current_date - 90$s$,
 '[{"key":"product","label":"Product","type":"text"},{"key":"month","label":"Month","type":"date"},{"key":"units_made","label":"Good units","type":"number"},{"key":"material_per_unit","label":"Materials per unit","type":"money"},{"key":"labour_per_unit","label":"Labour per unit","type":"money"},{"key":"scrap_per_unit","label":"Scrap per unit","type":"money"},{"key":"cost_per_unit","label":"Cost per unit","type":"money"},{"key":"change_pct","label":"Change vs previous month","type":"pct"}]'::jsonb,
 'mfg.productions', 402),

('x:mfg_quality_rate', 'manufacturing', 'Quality', 'Quality Rate & Rework Cost',
 'Each month, how many quality checks passed or failed, how many good versus scrapped units came off the line, and what did the bad units cost? (Rework is not recorded separately, so the cost shown is the cost of scrapped units.)',
 $s$with mon as (select generate_series(date_trunc('month', current_date::timestamp) - interval '11 months', date_trunc('month', current_date::timestamp), interval '1 month')::date as month),
q as (select date_trunc('month', coalesce(checked_at, created_at))::date as month,
             count(*) filter (where status in ('pass', 'fail')) as checks,
             count(*) filter (where status = 'pass') as passed, count(*) filter (where status = 'fail') as failed
        from mfg.qc_checks where tenant_id = $1 group by 1),
a as (select date_trunc('month', created_at)::date as month, count(*) as alerts from mfg.qc_alerts where tenant_id = $1 group by 1),
p as (select date_trunc('month', created_at)::date as month, sum(quantity) as made, sum(scrapped) as scrapped, sum(scrap_cost) as scrap_cost
        from mfg.productions where tenant_id = $1 group by 1)
select mon.month, coalesce(q.checks, 0) as checks_done, coalesce(q.passed, 0) as passed, coalesce(q.failed, 0) as failed,
       round(100.0 * q.passed / nullif(q.checks, 0), 1) as pass_rate_pct,
       coalesce(a.alerts, 0) as quality_alerts,
       coalesce(p.made, 0) as good_units, coalesce(p.scrapped, 0) as scrapped_units,
       round(100.0 * p.made / nullif(p.made + p.scrapped, 0), 1) as good_unit_pct,
       round(coalesce(p.scrap_cost, 0), 2) as cost_of_bad_units
  from mon
  left join q on q.month = mon.month
  left join a on a.month = mon.month
  left join p on p.month = mon.month
 order by mon.month desc
 limit 12$s$,
 $s$select 'Last 12 months: ' || coalesce((select count(*) filter (where status = 'pass') || ' of ' || count(*) filter (where status in ('pass', 'fail')) || ' quality checks passed'
                 from mfg.qc_checks where tenant_id = $1 and coalesce(checked_at, created_at) >= current_date - 365), '0 checks')
       || '; ' || coalesce(sum(quantity), 0) || ' good units and ' || coalesce(sum(scrapped), 0) || ' scrapped ('
       || coalesce(round(100.0 * sum(quantity) / nullif(sum(quantity) + sum(scrapped), 0), 1), 0) || '% good). Scrapped units cost '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(scrap_cost), 0), 'FM999,999,999,990.00') || '.'
  from mfg.productions where tenant_id = $1 and created_at >= current_date - 365$s$,
 '[{"key":"month","label":"Month","type":"date"},{"key":"checks_done","label":"Checks done","type":"number"},{"key":"passed","label":"Passed","type":"number"},{"key":"failed","label":"Failed","type":"number"},{"key":"pass_rate_pct","label":"Pass rate","type":"pct"},{"key":"quality_alerts","label":"Quality alerts","type":"number"},{"key":"good_units","label":"Good units","type":"number"},{"key":"scrapped_units","label":"Scrapped units","type":"number"},{"key":"good_unit_pct","label":"Good units share","type":"pct"},{"key":"cost_of_bad_units","label":"Cost of scrapped units","type":"money"}]'::jsonb,
 'mfg.qc_checks', 403),

('x:mfg_equipment_downtime', 'manufacturing', 'Manufacturing', 'Equipment Utilization & Downtime',
 'For each active machine: how many hours has it run, how often did it break down in the last 12 months, how long was it down, and what did maintenance cost?',
 $s$select e.name as equipment, coalesce(wc.name, '-') as work_centre, round(coalesce(e.usage_hours, 0), 1) as hours_run,
       count(r.id) as maintenance_jobs,
       count(r.id) filter (where r.kind = 'corrective') as breakdowns,
       count(r.id) filter (where r.kind = 'preventive') as planned_jobs,
       count(r.id) filter (where r.status in ('new', 'in_progress')) as open_jobs,
       round((sum(greatest(0, extract(epoch from (coalesce(r.done_at, case when r.status in ('new', 'in_progress') then now() end) - coalesce(r.reported_at, r.created_at))) / 3600))
              filter (where r.kind = 'corrective'))::numeric, 1) as downtime_hours,
       round(coalesce(sum(r.cost), 0), 2) as maintenance_cost,
       max(coalesce(r.reported_at, r.created_at)) filter (where r.kind = 'corrective')::date as last_breakdown
  from mfg.equipment e
  left join mfg.work_centres wc on wc.id = e.work_centre_id and wc.tenant_id = $1
  left join mfg.maint_requests r on r.equipment_id = e.id and r.tenant_id = $1 and r.status <> 'cancelled' and r.created_at >= current_date - 365
 where e.tenant_id = $1 and e.status = 'active'
 group by e.id, e.name, wc.name, e.usage_hours
 order by downtime_hours desc nulls last, breakdowns desc, maintenance_jobs desc
 limit 50$s$,
 $s$select count(*) || ' active machines. Last 12 months: ' || coalesce(sum(b), 0) || ' breakdowns, about '
       || coalesce(round(sum(h)), 0) || ' hours of breakdown downtime, maintenance cost ' || accounting.base_currency($1) || ' '
       || to_char(coalesce(sum(c), 0), 'FM999,999,999,990.00') || '.'
       || case when max(h) > 0 then ' Most downtime: ' || (array_agg(name order by h desc nulls last))[1] || '.' else '' end
  from (select e.name,
               count(r.id) filter (where r.kind = 'corrective') as b,
               sum(greatest(0, extract(epoch from (coalesce(r.done_at, case when r.status in ('new', 'in_progress') then now() end) - coalesce(r.reported_at, r.created_at))) / 3600)) filter (where r.kind = 'corrective') as h,
               sum(r.cost) as c
          from mfg.equipment e
          left join mfg.maint_requests r on r.equipment_id = e.id and r.tenant_id = $1 and r.status <> 'cancelled' and r.created_at >= current_date - 365
         where e.tenant_id = $1 and e.status = 'active'
         group by e.id, e.name) x$s$,
 '[{"key":"equipment","label":"Machine","type":"text"},{"key":"work_centre","label":"Work centre","type":"text"},{"key":"hours_run","label":"Hours run","type":"number"},{"key":"maintenance_jobs","label":"Maintenance jobs","type":"number"},{"key":"breakdowns","label":"Breakdowns","type":"number"},{"key":"planned_jobs","label":"Planned jobs","type":"number"},{"key":"open_jobs","label":"Open jobs","type":"number"},{"key":"downtime_hours","label":"Breakdown hours","type":"number"},{"key":"maintenance_cost","label":"Maintenance cost","type":"money"},{"key":"last_breakdown","label":"Last breakdown","type":"date"}]'::jsonb,
 'mfg.equipment', 404),

('x:mfg_on_time', 'manufacturing', 'Manufacturing', 'On-Time Delivery Rate',
 'Each month, how many production orders were finished on or before their due date, and how late were the late ones?',
 $s$select date_trunc('month', done_at)::date as month, count(*) as finished_orders,
       count(*) filter (where due_date is not null) as with_due_date,
       count(*) filter (where done_at::date <= due_date) as on_time,
       count(*) filter (where done_at::date > due_date) as late,
       round(100.0 * count(*) filter (where done_at::date <= due_date) / nullif(count(*) filter (where due_date is not null), 0), 1) as on_time_pct,
       round(avg(done_at::date - due_date) filter (where done_at::date > due_date), 1) as average_days_late
  from mfg.orders
 where tenant_id = $1 and status = 'done' and done_at is not null
   and done_at >= date_trunc('month', current_date::timestamp) - interval '11 months'
 group by 1
 order by 1 desc
 limit 12$s$,
 $s$select 'Last 12 months: ' || count(*) filter (where status = 'done' and done_at::date <= due_date) || ' of ' || count(*) filter (where status = 'done' and due_date is not null)
       || ' finished orders with a due date were on time ('
       || coalesce(round(100.0 * count(*) filter (where status = 'done' and done_at::date <= due_date) / nullif(count(*) filter (where status = 'done' and due_date is not null), 0)), 0)
       || '%). ' || count(*) filter (where status in ('confirmed', 'in_progress') and due_date < current_date) || ' open orders are already late.'
  from mfg.orders where tenant_id = $1 and (done_at >= current_date - 365 or status in ('confirmed', 'in_progress'))$s$,
 '[{"key":"month","label":"Month finished","type":"date"},{"key":"finished_orders","label":"Finished orders","type":"number"},{"key":"with_due_date","label":"With a due date","type":"number"},{"key":"on_time","label":"On time","type":"number"},{"key":"late","label":"Late","type":"number"},{"key":"on_time_pct","label":"On-time rate","type":"pct"},{"key":"average_days_late","label":"Average days late","type":"number"}]'::jsonb,
 'mfg.orders', 405),

('x:mfg_supplier_scorecard', 'manufacturing', 'Manufacturing', 'Supplier Performance Scorecard',
 'For each supplier over the last 12 months: how much did we buy, did they deliver on the promised date, how many orders are overdue, and how did their goods do in incoming quality checks?',
 $s$with po as (select po.vendor_id, count(*) as orders,
             count(*) filter (where r.received_on is not null and coalesce(po.supplier_promised_date, po.expected_date) is not null) as dated,
             count(*) filter (where r.received_on <= coalesce(po.supplier_promised_date, po.expected_date)) as ontime,
             avg(r.received_on - coalesce(po.supplier_promised_date, po.expected_date)) filter (where r.received_on > coalesce(po.supplier_promised_date, po.expected_date)) as late_days,
             count(*) filter (where r.received_on is null and coalesce(po.supplier_promised_date, po.expected_date) < current_date and po.status in ('pending', 'approved')) as open_late
        from accounting.purchase_orders po
        left join lateral (select min(rc.received_on) as received_on from procure.receipts rc where rc.po_id = po.id and rc.tenant_id = $1) r on true
       where po.tenant_id = $1 and po.created_at >= current_date - 365 and po.status not in ('draft', 'rejected', 'cancelled')
       group by po.vendor_id),
bl as (select vendor_id, sum(coalesce(base_amount, amount)) as billed from accounting.bills
        where tenant_id = $1 and bill_date >= current_date - 365 and status not in ('void', 'draft') group by vendor_id),
qc as (select b.vendor_id, count(*) filter (where q.status in ('pass', 'fail')) as checks, count(*) filter (where q.status = 'fail') as failed
         from mfg.qc_checks q join accounting.bills b on b.id = q.bill_id and b.tenant_id = $1
        where q.tenant_id = $1 and q.created_at >= current_date - 365 group by b.vendor_id)
select v.name as supplier, coalesce(po.orders, 0) as purchase_orders, round(coalesce(bl.billed, 0), 2) as billed,
       round(100.0 * po.ontime / nullif(po.dated, 0), 1) as on_time_pct,
       round(po.late_days, 1) as average_days_late,
       coalesce(po.open_late, 0) as overdue_orders,
       coalesce(qc.checks, 0) as quality_checks,
       round(100.0 * (qc.checks - qc.failed) / nullif(qc.checks, 0), 1) as quality_pass_pct
  from accounting.vendors v
  left join po on po.vendor_id = v.id
  left join bl on bl.vendor_id = v.id
  left join qc on qc.vendor_id = v.id
 where v.tenant_id = $1 and (po.vendor_id is not null or bl.vendor_id is not null or qc.vendor_id is not null)
 order by coalesce(bl.billed, 0) desc, coalesce(po.orders, 0) desc
 limit 50$s$,
 $s$select count(distinct po.vendor_id) || ' suppliers had purchase orders in the last 12 months. '
       || coalesce(round(100.0 * count(*) filter (where r.received_on <= coalesce(po.supplier_promised_date, po.expected_date))
                / nullif(count(*) filter (where r.received_on is not null and coalesce(po.supplier_promised_date, po.expected_date) is not null), 0)) || '% of received orders arrived on time; ', 'No received orders with a promised date yet; ')
       || count(*) filter (where r.received_on is null and coalesce(po.supplier_promised_date, po.expected_date) < current_date and po.status in ('pending', 'approved')) || ' orders are overdue.'
  from accounting.purchase_orders po
  left join lateral (select min(rc.received_on) as received_on from procure.receipts rc where rc.po_id = po.id and rc.tenant_id = $1) r on true
 where po.tenant_id = $1 and po.created_at >= current_date - 365 and po.status not in ('draft', 'rejected', 'cancelled')$s$,
 '[{"key":"supplier","label":"Supplier","type":"text"},{"key":"purchase_orders","label":"Purchase orders","type":"number"},{"key":"billed","label":"Billed","type":"money"},{"key":"on_time_pct","label":"On-time delivery","type":"pct"},{"key":"average_days_late","label":"Average days late","type":"number"},{"key":"overdue_orders","label":"Overdue orders","type":"number"},{"key":"quality_checks","label":"Quality checks","type":"number"},{"key":"quality_pass_pct","label":"Quality pass rate","type":"pct"}]'::jsonb,
 'accounting.purchase_orders', 406),

('x:mfg_wip', 'manufacturing', 'Manufacturing', 'Work-in-Progress (WIP) Inventory',
 'Which production orders are open right now, how many units are still to make, how much material has gone in, and how much material is still needed?',
 $s$with c as (select oc.order_id, sum(coalesce(oc.cost, 0)) as issued,
             sum(greatest(coalesce(oc.required, 0) - coalesce(oc.consumed, 0), 0) * coalesce(i.avg_cost, 0)) as to_issue
        from mfg.order_components oc
        left join inventory.items i on i.id = oc.item_id and i.tenant_id = $1
       where oc.tenant_id = $1
       group by oc.order_id)
select o.number as order_no, coalesce(i.name, 'Unknown product') as product, initcap(replace(o.status, '_', ' ')) as status,
       o.quantity as units_ordered, o.produced as units_made, greatest(o.quantity - o.produced, 0) as still_to_make,
       round(coalesce(c.issued, 0), 2) as materials_used,
       round(coalesce(c.to_issue, 0), 2) as materials_still_needed,
       current_date - coalesce(o.started_at, o.created_at)::date as days_open,
       o.due_date
  from mfg.orders o
  left join c on c.order_id = o.id
  left join inventory.items i on i.id = o.item_id and i.tenant_id = $1
 where o.tenant_id = $1 and o.status in ('confirmed', 'in_progress')
 order by days_open desc
 limit 50$s$,
 $s$select count(*) || ' production orders are open (' || count(*) filter (where o.status = 'in_progress') || ' started) with '
       || coalesce(sum(greatest(o.quantity - o.produced, 0)), 0) || ' units still to make. Materials still to issue are worth about '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(c.to_issue), 0), 'FM999,999,999,990.00') || ' at average cost.'
  from mfg.orders o
  left join (select oc.order_id, sum(greatest(coalesce(oc.required, 0) - coalesce(oc.consumed, 0), 0) * coalesce(i.avg_cost, 0)) as to_issue
               from mfg.order_components oc left join inventory.items i on i.id = oc.item_id and i.tenant_id = $1
              where oc.tenant_id = $1 group by oc.order_id) c on c.order_id = o.id
 where o.tenant_id = $1 and o.status in ('confirmed', 'in_progress')$s$,
 '[{"key":"order_no","label":"Order","type":"number"},{"key":"product","label":"Product","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"units_ordered","label":"Units ordered","type":"number"},{"key":"units_made","label":"Units made","type":"number"},{"key":"still_to_make","label":"Still to make","type":"number"},{"key":"materials_used","label":"Materials used","type":"money"},{"key":"materials_still_needed","label":"Materials still needed","type":"money"},{"key":"days_open","label":"Days open","type":"number"},{"key":"due_date","label":"Due","type":"date"}]'::jsonb,
 'mfg.orders', 407),

('x:mfg_capacity', 'manufacturing', 'Manufacturing', 'Capacity Planning & Constraint',
 'How many hours of planned work are waiting at each work centre, how many working days that is at its daily capacity, and which work centre is the bottleneck?',
 $s$with l as (select wo.work_centre_id, count(distinct wo.order_id) as open_orders,
             sum(greatest(coalesce(wo.planned_minutes, 0) - coalesce(wo.charged_minutes, 0), 0)) / 60.0 as load_hours
        from mfg.work_orders wo
        join mfg.orders o on o.id = wo.order_id and o.tenant_id = $1
       where wo.tenant_id = $1 and wo.status <> 'done' and wo.finished_at is null and o.status in ('confirmed', 'in_progress')
       group by wo.work_centre_id),
x as (select wc.name as work_centre, round(coalesce(wc.capacity_hours, 0), 1) as daily_capacity_hours,
             round(coalesce(wc.efficiency, 100), 1) as efficiency_pct,
             coalesce(l.open_orders, 0) as open_orders, round(coalesce(l.load_hours, 0), 1) as waiting_hours,
             round(coalesce(l.load_hours, 0) / nullif(wc.capacity_hours * coalesce(wc.efficiency, 100) / 100, 0), 1) as days_of_work
        from mfg.work_centres wc
        left join l on l.work_centre_id = wc.id
       where wc.tenant_id = $1 and coalesce(wc.active, true))
select x.*, case when days_of_work > 0 and days_of_work = max(days_of_work) over () then 'Bottleneck' when days_of_work > 0 then 'Loaded' else 'Free' end as state
  from x
 order by days_of_work desc nulls last, waiting_hours desc
 limit 50$s$,
 $s$select case when coalesce(sum(load_hours), 0) = 0 then 'No planned work is waiting at any work centre.' else
       round(sum(load_hours), 1) || ' hours of planned work are waiting across ' || count(*) filter (where load_hours > 0) || ' work centres. Bottleneck: '
       || (array_agg(name || ' with ' || round(load_hours / nullif(cap, 0), 1) || ' working days of work' order by load_hours / nullif(cap, 0) desc nulls last))[1] || '.' end
  from (select wc.name, wc.capacity_hours * coalesce(wc.efficiency, 100) / 100 as cap,
               coalesce((select sum(greatest(coalesce(wo.planned_minutes, 0) - coalesce(wo.charged_minutes, 0), 0)) / 60.0
                           from mfg.work_orders wo join mfg.orders o on o.id = wo.order_id and o.tenant_id = $1
                          where wo.tenant_id = $1 and wo.work_centre_id = wc.id and wo.status <> 'done' and wo.finished_at is null and o.status in ('confirmed', 'in_progress')), 0) as load_hours
          from mfg.work_centres wc where wc.tenant_id = $1 and coalesce(wc.active, true)) x$s$,
 '[{"key":"work_centre","label":"Work centre","type":"text"},{"key":"daily_capacity_hours","label":"Hours per day","type":"number"},{"key":"efficiency_pct","label":"Efficiency","type":"pct"},{"key":"open_orders","label":"Open orders","type":"number"},{"key":"waiting_hours","label":"Hours of work waiting","type":"number"},{"key":"days_of_work","label":"Working days of work","type":"number"},{"key":"state","label":"State","type":"text"}]'::jsonb,
 'mfg.work_orders', 408),

('x:mfg_scrap_by_product', 'manufacturing', 'Quality', 'Scrap & Waste Rate',
 'Which products waste the most in the last 180 days: scrapped units, scrap rate and the cost of the scrap?',
 $s$select coalesce(i.name, 'Unknown product') as product, sum(p.quantity) as good_units, sum(p.scrapped) as scrapped_units,
       round(100.0 * sum(p.scrapped) / nullif(sum(p.quantity) + sum(p.scrapped), 0), 1) as scrap_rate_pct,
       round(coalesce(sum(p.scrap_cost), 0), 2) as scrap_cost,
       round(100 * sum(p.scrap_cost) / nullif(sum(p.material_cost + p.labour_cost), 0), 1) as scrap_share_of_cost_pct,
       count(distinct p.order_id) as orders
  from mfg.productions p
  join mfg.orders o on o.id = p.order_id and o.tenant_id = $1
  left join inventory.items i on i.id = o.item_id and i.tenant_id = $1
 where p.tenant_id = $1 and p.created_at >= current_date - 180
 group by o.item_id, i.name
 order by scrap_cost desc, scrapped_units desc
 limit 50$s$,
 $s$select case when coalesce(sum(quantity), 0) + coalesce(sum(scrapped), 0) = 0 then 'No production reported in the last 180 days.' else
       'Last 180 days: ' || sum(scrapped) || ' units scrapped out of ' || (sum(quantity) + sum(scrapped)) || ' made ('
       || round(100.0 * sum(scrapped) / (sum(quantity) + sum(scrapped)), 1) || '% scrap rate), costing '
       || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(scrap_cost), 0), 'FM999,999,999,990.00') || '.' end
  from mfg.productions where tenant_id = $1 and created_at >= current_date - 180$s$,
 '[{"key":"product","label":"Product","type":"text"},{"key":"good_units","label":"Good units","type":"number"},{"key":"scrapped_units","label":"Scrapped units","type":"number"},{"key":"scrap_rate_pct","label":"Scrap rate","type":"pct"},{"key":"scrap_cost","label":"Scrap cost","type":"money"},{"key":"scrap_share_of_cost_pct","label":"Scrap share of cost","type":"pct"},{"key":"orders","label":"Orders","type":"number"}]'::jsonb,
 'mfg.productions', 409),

('x:mfg_labour_productivity', 'manufacturing', 'Manufacturing', 'Labor Productivity Trend',
 'Each month, how many units did the shop floor make per labour hour, what did labour cost per unit, and how did actual time compare with planned time?',
 $s$with mon as (select generate_series(date_trunc('month', current_date::timestamp) - interval '11 months', date_trunc('month', current_date::timestamp), interval '1 month')::date as month),
p as (select date_trunc('month', created_at)::date as month, sum(quantity) as units, sum(labour_cost) as labour
        from mfg.productions where tenant_id = $1 group by 1),
w as (select date_trunc('month', finished_at)::date as month, sum(planned_minutes) / 60.0 as planned_h, sum(charged_minutes) / 60.0 as actual_h
        from mfg.work_orders where tenant_id = $1 and finished_at is not null group by 1),
l as (select date_trunc('month', started_at)::date as month, sum(extract(epoch from (ended_at - started_at))) / 3600.0 as logged_h, count(distinct user_id) as people
        from mfg.work_logs where tenant_id = $1 and ended_at is not null group by 1)
select mon.month, coalesce(p.units, 0) as units_made, round(coalesce(p.labour, 0), 2) as labour_cost,
       round(coalesce(l.logged_h, w.actual_h, 0)::numeric, 1) as labour_hours, coalesce(l.people, 0) as people,
       round(p.units / nullif(coalesce(l.logged_h, w.actual_h), 0)::numeric, 2) as units_per_hour,
       round(p.labour / nullif(p.units, 0), 2) as labour_cost_per_unit,
       round((100 * w.planned_h / nullif(w.actual_h, 0))::numeric, 1) as time_efficiency_pct
  from mon
  left join p on p.month = mon.month
  left join w on w.month = mon.month
  left join l on l.month = mon.month
 order by mon.month desc
 limit 12$s$,
 $s$select 'Last 90 days: ' || coalesce((select sum(quantity) from mfg.productions where tenant_id = $1 and created_at >= current_date - 90), 0) || ' units made, labour cost '
       || accounting.base_currency($1) || ' ' || to_char(coalesce((select sum(labour_cost) from mfg.productions where tenant_id = $1 and created_at >= current_date - 90), 0), 'FM999,999,999,990.00')
       || ', ' || coalesce(round((select sum(extract(epoch from (ended_at - started_at))) / 3600.0 from mfg.work_logs where tenant_id = $1 and ended_at is not null and started_at >= current_date - 90)::numeric, 1), 0)
       || ' hours clocked on work orders.'
       || coalesce(' Finished steps took ' || round((select 100 * sum(charged_minutes) / nullif(sum(planned_minutes), 0) from mfg.work_orders where tenant_id = $1 and finished_at >= current_date - 90)::numeric) || '% of their planned time.', '')$s$,
 '[{"key":"month","label":"Month","type":"date"},{"key":"units_made","label":"Units made","type":"number"},{"key":"labour_cost","label":"Labour cost","type":"money"},{"key":"labour_hours","label":"Labour hours","type":"number"},{"key":"people","label":"People clocked","type":"number"},{"key":"units_per_hour","label":"Units per labour hour","type":"number"},{"key":"labour_cost_per_unit","label":"Labour cost per unit","type":"money"},{"key":"time_efficiency_pct","label":"Planned vs actual time","type":"pct"}]'::jsonb,
 'mfg.productions', 410),

-- ===================== PROJECTS =====================
('x:proj_portfolio_status', 'projects', 'Projects', 'Project Portfolio Status',
 'Where does every project stand: status, health (on track, at risk, over budget), progress against time used, and why?',
 $s$select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status,
       initcap(replace(st.s->>'health', '_', ' ')) as health,
       (st.s->>'progress')::numeric as progress_pct,
       (st.s->>'elapsed')::numeric as time_used_pct,
       (st.s->>'tasks_overdue')::int as overdue_tasks,
       (st.s->>'hours')::numeric as hours_logged,
       p.end_date,
       array_to_string(array(select jsonb_array_elements_text(st.s->'health_reasons')), '; ') as reasons
  from projects.projects p
  cross join lateral projects.stats(p) as st(s)
 where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project'
 order by (p.status = 'done'), case st.s->>'health' when 'over_budget' then 1 when 'at_risk' then 2 else 3 end, p.end_date nulls last
 limit 50$s$,
 $s$select count(*) || ' projects: ' || count(*) filter (where p.status = 'active') || ' active, ' || count(*) filter (where p.status = 'planned') || ' planned, '
       || count(*) filter (where p.status = 'on_hold') || ' on hold, ' || count(*) filter (where p.status = 'done') || ' done. Of the open ones, '
       || count(*) filter (where p.status <> 'done' and st.s->>'health' = 'over_budget') || ' are over budget and '
       || count(*) filter (where p.status <> 'done' and st.s->>'health' = 'at_risk') || ' are at risk.'
  from projects.projects p cross join lateral projects.stats(p) as st(s)
 where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project'$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"health","label":"Health","type":"text"},{"key":"progress_pct","label":"Tasks done","type":"pct"},{"key":"time_used_pct","label":"Time used","type":"pct"},{"key":"overdue_tasks","label":"Overdue tasks","type":"number"},{"key":"hours_logged","label":"Hours logged","type":"number"},{"key":"end_date","label":"End date","type":"date"},{"key":"reasons","label":"Why","type":"text"}]'::jsonb,
 'projects.projects', 501),

('x:proj_budget_variance', 'projects', 'Projects', 'Budget Variance Across Portfolio',
 'For each project with a budget: what has been spent (staff time at cost plus purchases), what is on order, and how far over or under budget is it in money and hours?',
 $s$with lab as (select e.project_id, sum(e.hours) as hours,
               sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as labour_cost,
               sum(e.hours) filter (where projects.hourly_cost($1, e.user_id) is null) as hours_no_rate
          from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) filter (where status = 'billed') as bought,
              sum(amount * coalesce(exchange_rate, 1)) filter (where status in ('approved', 'pending')) as committed
         from accounting.purchase_orders where tenant_id = $1 and project_id is not null group by project_id),
x as (select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status, p.budget_amount as budget,
             coalesce(lab.labour_cost, 0) as labour_cost, coalesce(po.bought, 0) as purchases, coalesce(po.committed, 0) as on_order,
             p.budget_hours, coalesce(lab.hours, 0) as hours_logged, coalesce(lab.hours_no_rate, 0) as hours_without_cost_rate
        from projects.projects p left join lab on lab.project_id = p.id left join po on po.project_id = p.id
       where p.tenant_id = $1 and p.status <> 'cancelled' and (coalesce(p.budget_amount, 0) > 0 or coalesce(p.budget_hours, 0) > 0))
select number, project, status, round(budget, 2) as budget, round(labour_cost, 2) as labour_cost, round(purchases, 2) as purchases, round(on_order, 2) as on_order,
       round(labour_cost + purchases + on_order, 2) as total_spent_and_committed,
       round(budget - (labour_cost + purchases + on_order), 2) as money_left,
       round((labour_cost + purchases + on_order) / nullif(budget, 0) * 100, 1) as budget_used_pct,
       budget_hours, round(hours_logged, 1) as hours_logged,
       round(hours_logged - budget_hours, 1) as hours_over_budget,
       round(hours_without_cost_rate, 1) as hours_without_cost_rate
  from x
 order by (budget - (labour_cost + purchases + on_order)) asc nulls last, (hours_logged - budget_hours) desc nulls last
 limit 50$s$,
 $s$with lab as (select e.project_id, sum(e.hours) as hours, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as cost
                from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) filter (where status in ('billed', 'approved', 'pending')) as spent
         from accounting.purchase_orders where tenant_id = $1 and project_id is not null group by project_id)
select count(*) || ' projects have a budget. Total budget ' || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(p.budget_amount), 0), 'FM999,999,999,990.00')
       || ', spent and committed ' || to_char(coalesce(sum(coalesce(lab.cost, 0) + coalesce(po.spent, 0)), 0), 'FM999,999,999,990.00') || '. '
       || count(*) filter (where p.budget_amount > 0 and coalesce(lab.cost, 0) + coalesce(po.spent, 0) > p.budget_amount) || ' are over their money budget and '
       || count(*) filter (where p.budget_hours > 0 and coalesce(lab.hours, 0) > p.budget_hours) || ' over their hours budget.'
  from projects.projects p left join lab on lab.project_id = p.id left join po on po.project_id = p.id
 where p.tenant_id = $1 and p.status <> 'cancelled' and (coalesce(p.budget_amount, 0) > 0 or coalesce(p.budget_hours, 0) > 0)$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"budget","label":"Budget","type":"money"},{"key":"labour_cost","label":"Staff time at cost","type":"money"},{"key":"purchases","label":"Purchases billed","type":"money"},{"key":"on_order","label":"On order","type":"money"},{"key":"total_spent_and_committed","label":"Spent and committed","type":"money"},{"key":"money_left","label":"Left in budget","type":"money"},{"key":"budget_used_pct","label":"Budget used","type":"pct"},{"key":"budget_hours","label":"Budget hours","type":"number"},{"key":"hours_logged","label":"Hours logged","type":"number"},{"key":"hours_over_budget","label":"Hours over budget","type":"number"},{"key":"hours_without_cost_rate","label":"Hours with no cost rate","type":"number"}]'::jsonb,
 'projects.projects', 502),

('x:proj_roi', 'projects', 'Projects', 'Project ROI Analysis',
 'For each project: what is it worth (contract price plus approved changes, or billable time), what has it cost so far, what return has it made on that cost, and what return is expected against its budget?',
 $s$with lab as (select e.project_id, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as labour_cost,
               sum(e.hours * coalesce(e.rate, 0)) filter (where e.billable) as billable_value
          from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) as bought
         from accounting.purchase_orders where tenant_id = $1 and project_id is not null and status = 'billed' group by project_id),
co as (select project_id, sum(amount) as approved from projects.change_orders where tenant_id = $1 and status = 'approved' group by project_id),
inv as (select pi.project_id, sum(i.subtotal) as invoiced
          from projects.project_invoices pi join accounting.invoices i on i.id = pi.invoice_id and i.tenant_id = $1
         where pi.tenant_id = $1 and i.status <> 'void' group by pi.project_id),
x as (select p.number, p.name as project, case p.billing_type when 'fixed' then 'Fixed price' when 'time_materials' then 'Time and materials' else 'Not billed' end as billing,
             case when p.billing_type = 'fixed' then coalesce(p.fixed_price, 0) + coalesce(co.approved, 0)
                  when p.billing_type = 'time_materials' then coalesce(lab.billable_value, 0) + coalesce(co.approved, 0) else 0 end as value,
             coalesce(inv.invoiced, 0) as invoiced,
             coalesce(lab.labour_cost, 0) + coalesce(po.bought, 0) as cost,
             p.budget_amount
        from projects.projects p
        left join lab on lab.project_id = p.id left join po on po.project_id = p.id
        left join co on co.project_id = p.id left join inv on inv.project_id = p.id
       where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project')
select number, project, billing, round(value, 2) as project_value, round(invoiced, 2) as invoiced, round(cost, 2) as cost_to_date,
       round(invoiced - cost, 2) as return_to_date,
       round((invoiced - cost) / nullif(cost, 0) * 100, 1) as roi_to_date_pct,
       round(budget_amount, 2) as budget,
       round((value - budget_amount) / nullif(budget_amount, 0) * 100, 1) as expected_roi_pct
  from x
 where value > 0 or invoiced > 0 or cost > 0
 order by roi_to_date_pct asc nulls last
 limit 50$s$,
 $s$with lab as (select e.project_id, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as cost
                from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) as cost from accounting.purchase_orders
        where tenant_id = $1 and project_id is not null and status = 'billed' group by project_id),
inv as (select pi.project_id, sum(i.subtotal) as invoiced from projects.project_invoices pi join accounting.invoices i on i.id = pi.invoice_id and i.tenant_id = $1
         where pi.tenant_id = $1 and i.status <> 'void' group by pi.project_id),
t as (select sum(coalesce(inv.invoiced, 0)) as inv, sum(coalesce(lab.cost, 0) + coalesce(po.cost, 0)) as cost,
             count(*) filter (where coalesce(inv.invoiced, 0) < coalesce(lab.cost, 0) + coalesce(po.cost, 0)) as losing
        from projects.projects p left join lab on lab.project_id = p.id left join po on po.project_id = p.id left join inv on inv.project_id = p.id
       where p.tenant_id = $1 and p.status <> 'cancelled')
select 'Across all projects: invoiced ' || accounting.base_currency($1) || ' ' || to_char(coalesce(inv, 0), 'FM999,999,999,990.00') || ' against costs of '
       || to_char(coalesce(cost, 0), 'FM999,999,999,990.00') || coalesce(' (return on cost ' || round((inv - cost) / nullif(cost, 0) * 100, 1) || '%)', '') || '. '
       || coalesce(losing, 0) || ' projects have cost more than they have billed so far.'
  from t$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"billing","label":"Billing","type":"text"},{"key":"project_value","label":"Project value","type":"money"},{"key":"invoiced","label":"Invoiced","type":"money"},{"key":"cost_to_date","label":"Cost to date","type":"money"},{"key":"return_to_date","label":"Return to date","type":"money"},{"key":"roi_to_date_pct","label":"Return on cost so far","type":"pct"},{"key":"budget","label":"Budget","type":"money"},{"key":"expected_roi_pct","label":"Expected return on budget","type":"pct"}]'::jsonb,
 'projects.projects', 503),

('x:proj_resource_utilisation', 'projects', 'Projects', 'Resource Utilization Across Projects',
 'For each person who logged project time in the last 90 days: how many hours, how many were billable, how many projects they work on, and how busy that is against their weekly hours?',
 $s$with e as (select user_id, sum(hours) as hours, sum(hours) filter (where billable) as billable_hours,
             count(distinct project_id) as projects, max(entry_date) as last_entry
        from projects.time_entries
       where tenant_id = $1 and entry_date >= current_date - 90 and status <> 'rejected'
       group by user_id)
select coalesce(nullif(btrim(coalesce(emp.first_name, '') || ' ' || coalesce(emp.last_name, '')), ''), 'Team member ' || left(e.user_id::text, 8)) as person,
       e.projects, round(e.hours, 1) as hours_logged, round(coalesce(e.billable_hours, 0), 1) as billable_hours,
       round(100 * coalesce(e.billable_hours, 0) / nullif(e.hours, 0), 1) as billable_pct,
       coalesce(pp.weekly_hours, emp.hours_per_week) as weekly_hours,
       round(100 * e.hours / nullif(coalesce(pp.weekly_hours, emp.hours_per_week) * 90 / 7.0, 0), 1) as utilisation_pct,
       (select count(*) from projects.tasks t where t.tenant_id = $1 and t.done_at is null and e.user_id = any(t.assignees)) as open_tasks,
       e.last_entry
  from e
  left join projects.people pp on pp.tenant_id = $1 and pp.user_id = e.user_id
  left join lateral (select h.first_name, h.last_name, c.hours_per_week from hr.employees h left join hr.compensation c on c.employee_id = h.id and c.tenant_id = $1
                      where h.tenant_id = $1 and h.user_id = e.user_id limit 1) emp on true
 order by e.hours desc
 limit 50$s$,
 $s$select case when count(*) = 0 then 'Nobody logged project time in the last 90 days.' else
       count(distinct user_id) || ' people logged ' || round(sum(hours), 1) || ' hours on ' || count(distinct project_id) || ' projects in the last 90 days; '
       || coalesce(round(100 * sum(hours) filter (where billable) / nullif(sum(hours), 0)), 0) || '% of the hours were billable.' end
  from projects.time_entries where tenant_id = $1 and entry_date >= current_date - 90 and status <> 'rejected'$s$,
 '[{"key":"person","label":"Person","type":"text"},{"key":"projects","label":"Projects","type":"number"},{"key":"hours_logged","label":"Hours logged","type":"number"},{"key":"billable_hours","label":"Billable hours","type":"number"},{"key":"billable_pct","label":"Billable share","type":"pct"},{"key":"weekly_hours","label":"Weekly hours","type":"number"},{"key":"utilisation_pct","label":"Busy vs available","type":"pct"},{"key":"open_tasks","label":"Open tasks","type":"number"},{"key":"last_entry","label":"Last time entry","type":"date"}]'::jsonb,
 'projects.time_entries', 504),

('x:proj_timeline', 'projects', 'Projects', 'Project Timeline vs Plan',
 'Is each project keeping to its planned dates: how much of the time has gone versus how much work is done, how many tasks are overdue, and how many days past the end date is it?',
 $s$select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status, p.start_date, p.end_date,
       (st.s->>'progress')::numeric as work_done_pct,
       (st.s->>'elapsed')::numeric as time_used_pct,
       (st.s->>'elapsed')::numeric - (st.s->>'progress')::numeric as behind_by_pct,
       (st.s->>'tasks_overdue')::int as overdue_tasks,
       case when p.status = 'done' and p.done_at is not null and p.end_date is not null then p.done_at::date - p.end_date
            when p.status <> 'done' and p.end_date < current_date then current_date - p.end_date end as days_past_end,
       case when p.status = 'done' and p.done_at::date <= p.end_date then 'Finished on time'
            when p.status = 'done' and p.done_at::date > p.end_date then 'Finished late'
            when p.status = 'done' then 'Finished'
            when p.end_date < current_date then 'Past end date'
            when p.end_date is null then 'No end date'
            when (st.s->>'elapsed')::numeric - (st.s->>'progress')::numeric > 25 then 'Behind'
            else 'On plan' end as result
  from projects.projects p
  cross join lateral projects.stats(p) as st(s)
 where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project'
   and (p.status <> 'done' or coalesce(p.done_at, p.updated_at) >= current_date - 365)
 order by (p.status = 'done'), days_past_end desc nulls last, behind_by_pct desc nulls last
 limit 50$s$,
 $s$select count(*) filter (where p.status <> 'done') || ' open projects: ' || count(*) filter (where p.status <> 'done' and p.end_date < current_date) || ' are past their end date and '
       || count(*) filter (where p.status = 'active' and p.end_date >= current_date and (st.s->>'elapsed')::numeric - (st.s->>'progress')::numeric > 25) || ' more are behind the calendar. '
       || count(*) filter (where p.status = 'done' and p.done_at::date <= p.end_date) || ' of ' || count(*) filter (where p.status = 'done' and p.end_date is not null)
       || ' projects finished in the last 12 months were on time.'
  from projects.projects p cross join lateral projects.stats(p) as st(s)
 where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project' and (p.status <> 'done' or coalesce(p.done_at, p.updated_at) >= current_date - 365)$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"start_date","label":"Start","type":"date"},{"key":"end_date","label":"Planned end","type":"date"},{"key":"work_done_pct","label":"Work done","type":"pct"},{"key":"time_used_pct","label":"Time used","type":"pct"},{"key":"behind_by_pct","label":"Behind by","type":"pct"},{"key":"overdue_tasks","label":"Overdue tasks","type":"number"},{"key":"days_past_end","label":"Days past end","type":"number"},{"key":"result","label":"Result","type":"text"}]'::jsonb,
 'projects.projects', 505),

('x:proj_risks_issues', 'projects', 'Projects', 'Risk & Issue Tracking',
 'Which projects carry the most open issues: unanswered questions (RFIs), snag items, overdue tasks, changes waiting for a decision and overdue milestones?',
 $s$with rfi as (select project_id, count(*) filter (where status = 'open') as open_rfis,
               count(*) filter (where status = 'open' and due_date < current_date) as overdue_rfis,
               count(*) filter (where status = 'open' and (cost_impact or schedule_impact)) as rfis_with_impact
          from projects.rfis where tenant_id = $1 group by project_id),
pu as (select project_id, count(*) filter (where status <> 'closed') as open_snags,
              count(*) filter (where status <> 'closed' and priority = 'high') as high_snags,
              count(*) filter (where status <> 'closed' and due_date < current_date) as overdue_snags
         from projects.punch_items where tenant_id = $1 group by project_id),
t as (select k.project_id, count(*) as overdue_tasks from projects.tasks k
        left join projects.stages s on s.id = k.stage_id
       where k.tenant_id = $1 and k.done_at is null and not coalesce(s.is_done, false) and k.due_date < current_date group by k.project_id),
co as (select project_id, count(*) as pending_changes, sum(amount) as pending_amount from projects.change_orders
        where tenant_id = $1 and status in ('draft', 'submitted') group by project_id),
ms as (select project_id, count(*) as overdue_milestones from projects.milestones
        where tenant_id = $1 and reached_at is null and due_date < current_date group by project_id),
x as (select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status,
             coalesce(rfi.open_rfis, 0) as open_rfis, coalesce(rfi.overdue_rfis, 0) as overdue_rfis, coalesce(rfi.rfis_with_impact, 0) as rfis_with_impact,
             coalesce(pu.open_snags, 0) as open_snags, coalesce(pu.high_snags, 0) as high_priority_snags, coalesce(pu.overdue_snags, 0) as overdue_snags,
             coalesce(t.overdue_tasks, 0) as overdue_tasks, coalesce(co.pending_changes, 0) as pending_changes, round(coalesce(co.pending_amount, 0), 2) as pending_change_value,
             coalesce(ms.overdue_milestones, 0) as overdue_milestones
        from projects.projects p
        left join rfi on rfi.project_id = p.id left join pu on pu.project_id = p.id left join t on t.project_id = p.id
        left join co on co.project_id = p.id left join ms on ms.project_id = p.id
       where p.tenant_id = $1 and p.status not in ('cancelled', 'done'))
select x.*, open_rfis + open_snags + overdue_tasks + pending_changes + overdue_milestones as open_issues
  from x
 where open_rfis + open_snags + overdue_tasks + pending_changes + overdue_milestones > 0
 order by overdue_rfis + overdue_snags + overdue_tasks + overdue_milestones + rfis_with_impact + high_priority_snags desc, open_issues desc
 limit 50$s$,
 $s$select 'Open projects carry ' || (select count(*) from projects.rfis where tenant_id = $1 and status = 'open') || ' unanswered RFIs, '
       || (select count(*) from projects.punch_items where tenant_id = $1 and status <> 'closed') || ' open snag items, '
       || (select count(*) from projects.tasks k left join projects.stages s on s.id = k.stage_id join projects.projects p on p.id = k.project_id
            where k.tenant_id = $1 and p.status not in ('cancelled', 'done') and k.done_at is null and not coalesce(s.is_done, false) and k.due_date < current_date) || ' overdue tasks, '
       || (select count(*) from projects.change_orders where tenant_id = $1 and status in ('draft', 'submitted')) || ' changes awaiting a decision and '
       || (select count(*) from projects.milestones m join projects.projects p on p.id = m.project_id where m.tenant_id = $1 and p.status not in ('cancelled', 'done') and m.reached_at is null and m.due_date < current_date) || ' overdue milestones.'$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"open_rfis","label":"Open RFIs","type":"number"},{"key":"overdue_rfis","label":"Overdue RFIs","type":"number"},{"key":"rfis_with_impact","label":"RFIs affecting cost or time","type":"number"},{"key":"open_snags","label":"Open snags","type":"number"},{"key":"high_priority_snags","label":"High-priority snags","type":"number"},{"key":"overdue_snags","label":"Overdue snags","type":"number"},{"key":"overdue_tasks","label":"Overdue tasks","type":"number"},{"key":"pending_changes","label":"Changes awaiting decision","type":"number"},{"key":"pending_change_value","label":"Value of pending changes","type":"money"},{"key":"overdue_milestones","label":"Overdue milestones","type":"number"},{"key":"open_issues","label":"Open issues","type":"number"}]'::jsonb,
 'projects.projects', 506),

('x:proj_scope_changes', 'projects', 'Projects', 'Scope Change Impact',
 'How much have change orders added to each project in price, cost and days, how many are still waiting, and why do changes happen?',
 $s$select p.number, p.name as project, round(coalesce(p.fixed_price, p.budget_amount), 2) as original_value,
       count(c.id) as change_orders,
       count(c.id) filter (where c.status = 'approved') as approved,
       round(coalesce(sum(c.amount) filter (where c.status = 'approved'), 0), 2) as approved_price,
       round(coalesce(sum(c.cost) filter (where c.status = 'approved'), 0), 2) as approved_cost,
       coalesce(sum(c.days) filter (where c.status = 'approved'), 0) as days_added,
       count(c.id) filter (where c.status in ('draft', 'submitted')) as waiting,
       round(coalesce(sum(c.amount) filter (where c.status in ('draft', 'submitted')), 0), 2) as waiting_price,
       count(c.id) filter (where c.status = 'rejected') as rejected,
       round(100 * sum(c.amount) filter (where c.status = 'approved') / nullif(coalesce(p.fixed_price, p.budget_amount), 0), 1) as growth_pct,
       initcap(replace(mode() within group (order by c.reason), '_', ' ')) as main_reason
  from projects.projects p
  join projects.change_orders c on c.project_id = p.id and c.tenant_id = $1
 where p.tenant_id = $1
 group by p.id, p.number, p.name, p.fixed_price, p.budget_amount
 order by approved_price desc, change_orders desc
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No change orders recorded.' else
       count(*) || ' change orders on ' || count(distinct project_id) || ' projects. Approved changes added ' || accounting.base_currency($1) || ' '
       || to_char(coalesce(sum(amount) filter (where status = 'approved'), 0), 'FM999,999,999,990.00') || ' in price, '
       || to_char(coalesce(sum(cost) filter (where status = 'approved'), 0), 'FM999,999,999,990.00') || ' in cost and '
       || coalesce(sum(days) filter (where status = 'approved'), 0) || ' days; ' || count(*) filter (where status in ('draft', 'submitted')) || ' are still waiting for a decision.' end
  from projects.change_orders where tenant_id = $1$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"original_value","label":"Original value","type":"money"},{"key":"change_orders","label":"Change orders","type":"number"},{"key":"approved","label":"Approved","type":"number"},{"key":"approved_price","label":"Price added","type":"money"},{"key":"approved_cost","label":"Cost added","type":"money"},{"key":"days_added","label":"Days added","type":"number"},{"key":"waiting","label":"Waiting","type":"number"},{"key":"waiting_price","label":"Price waiting","type":"money"},{"key":"rejected","label":"Rejected","type":"number"},{"key":"growth_pct","label":"Growth on original","type":"pct"},{"key":"main_reason","label":"Main reason","type":"text"}]'::jsonb,
 'projects.change_orders', 507),

('x:proj_profitability', 'projects', 'Projects', 'Project Profitability',
 'For each project: how much has been invoiced, what did staff time and purchases cost, what profit is left, and how much approved time is still not billed?',
 $s$with lab as (select e.project_id, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as labour_cost,
               sum(e.hours * coalesce(e.rate, 0)) filter (where e.billable and e.status = 'approved' and e.invoice_id is null) as unbilled
          from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) as bought
         from accounting.purchase_orders where tenant_id = $1 and project_id is not null and status = 'billed' group by project_id),
inv as (select pi.project_id, sum(i.subtotal) as invoiced
          from projects.project_invoices pi join accounting.invoices i on i.id = pi.invoice_id and i.tenant_id = $1
         where pi.tenant_id = $1 and i.status <> 'void' group by pi.project_id),
x as (select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status, p.billing_type,
             coalesce(inv.invoiced, 0) as invoiced, coalesce(lab.labour_cost, 0) as labour_cost, coalesce(po.bought, 0) as purchases,
             coalesce(lab.unbilled, 0) as unbilled
        from projects.projects p left join lab on lab.project_id = p.id left join po on po.project_id = p.id left join inv on inv.project_id = p.id
       where p.tenant_id = $1 and p.status <> 'cancelled' and coalesce(p.kind, 'project') = 'project')
select number, project, status, round(invoiced, 2) as invoiced, round(labour_cost, 2) as labour_cost, round(purchases, 2) as purchases,
       round(labour_cost + purchases, 2) as total_cost, round(invoiced - labour_cost - purchases, 2) as profit,
       round((invoiced - labour_cost - purchases) / nullif(invoiced, 0) * 100, 1) as margin_pct,
       round(case when billing_type = 'time_materials' then unbilled else 0 end, 2) as unbilled_time
  from x
 where invoiced > 0 or labour_cost > 0 or purchases > 0
 order by profit asc
 limit 50$s$,
 $s$with lab as (select e.project_id, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as cost
                from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) as cost from accounting.purchase_orders
        where tenant_id = $1 and project_id is not null and status = 'billed' group by project_id),
inv as (select pi.project_id, sum(i.subtotal) as invoiced from projects.project_invoices pi join accounting.invoices i on i.id = pi.invoice_id and i.tenant_id = $1
         where pi.tenant_id = $1 and i.status <> 'void' group by pi.project_id),
t as (select coalesce(inv.invoiced, 0) as rev, coalesce(lab.cost, 0) + coalesce(po.cost, 0) as cost
        from projects.projects p left join lab on lab.project_id = p.id left join po on po.project_id = p.id left join inv on inv.project_id = p.id
       where p.tenant_id = $1 and p.status <> 'cancelled')
select 'Projects have invoiced ' || accounting.base_currency($1) || ' ' || to_char(coalesce(sum(rev), 0), 'FM999,999,999,990.00') || ' against costs of '
       || to_char(coalesce(sum(cost), 0), 'FM999,999,999,990.00') || ', a profit of ' || to_char(coalesce(sum(rev - cost), 0), 'FM999,999,999,990.00')
       || coalesce(' (' || round(sum(rev - cost) / nullif(sum(rev), 0) * 100, 1) || '% margin)', '') || '. '
       || count(*) filter (where cost > rev) || ' projects are losing money so far.'
  from t$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"invoiced","label":"Invoiced","type":"money"},{"key":"labour_cost","label":"Staff time at cost","type":"money"},{"key":"purchases","label":"Purchases","type":"money"},{"key":"total_cost","label":"Total cost","type":"money"},{"key":"profit","label":"Profit","type":"money"},{"key":"margin_pct","label":"Margin","type":"pct"},{"key":"unbilled_time","label":"Approved time not billed","type":"money"}]'::jsonb,
 'projects.projects', 508),

('x:proj_milestones', 'projects', 'Projects', 'Milestone Achievement Rate',
 'For each project: how many milestones were reached on time, reached late, or are overdue, and what is coming up next?',
 $s$select p.number, p.name as project, count(m.id) as milestones,
       count(m.id) filter (where m.reached_at is not null) as reached,
       count(m.id) filter (where m.reached_at is not null and (m.due_date is null or m.reached_at::date <= m.due_date)) as reached_on_time,
       count(m.id) filter (where m.reached_at::date > m.due_date) as reached_late,
       count(m.id) filter (where m.reached_at is null and m.due_date < current_date) as overdue,
       round(100.0 * count(m.id) filter (where m.reached_at is not null and (m.due_date is null or m.reached_at::date <= m.due_date))
             / nullif(count(m.id) filter (where m.reached_at is not null or m.due_date < current_date), 0), 1) as on_time_pct,
       (array_agg(m.name order by m.due_date) filter (where m.reached_at is null and m.due_date >= current_date))[1] as next_milestone,
       min(m.due_date) filter (where m.reached_at is null and m.due_date >= current_date) as next_due,
       round(coalesce(sum(m.amount) filter (where m.reached_at is null and m.due_date < current_date), 0), 2) as overdue_billing_value
  from projects.projects p
  join projects.milestones m on m.project_id = p.id and m.tenant_id = $1
 where p.tenant_id = $1 and p.status <> 'cancelled'
 group by p.id, p.number, p.name
 order by overdue desc, on_time_pct asc nulls last
 limit 50$s$,
 $s$select case when count(*) = 0 then 'No milestones recorded.' else
       count(*) || ' milestones: ' || count(*) filter (where m.reached_at is not null) || ' reached ('
       || count(*) filter (where m.reached_at is not null and (m.due_date is null or m.reached_at::date <= m.due_date)) || ' on time), '
       || count(*) filter (where m.reached_at is null and m.due_date < current_date) || ' overdue. On-time rate '
       || coalesce(round(100.0 * count(*) filter (where m.reached_at is not null and (m.due_date is null or m.reached_at::date <= m.due_date))
                / nullif(count(*) filter (where m.reached_at is not null or m.due_date < current_date), 0)) || '%.', 'not yet known.') end
  from projects.milestones m join projects.projects p on p.id = m.project_id
 where m.tenant_id = $1 and p.tenant_id = $1 and p.status <> 'cancelled'$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"milestones","label":"Milestones","type":"number"},{"key":"reached","label":"Reached","type":"number"},{"key":"reached_on_time","label":"On time","type":"number"},{"key":"reached_late","label":"Late","type":"number"},{"key":"overdue","label":"Overdue","type":"number"},{"key":"on_time_pct","label":"On-time rate","type":"pct"},{"key":"next_milestone","label":"Next milestone","type":"text"},{"key":"next_due","label":"Next due","type":"date"},{"key":"overdue_billing_value","label":"Billing held by overdue milestones","type":"money"}]'::jsonb,
 'projects.milestones', 509),

('x:proj_forecast', 'projects', 'Projects', 'Project Portfolio Performance vs Forecast',
 'If each open project carries on at its current pace, where will it land against its budget, its hours and its end date? (Forecast = spent so far divided by share of tasks done.)',
 $s$with lab as (select e.project_id, sum(e.hours) as hours, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as labour_cost
          from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
po as (select project_id, sum(amount * coalesce(exchange_rate, 1)) as bought
         from accounting.purchase_orders where tenant_id = $1 and project_id is not null and status = 'billed' group by project_id),
x as (select p.number, p.name as project, initcap(replace(p.status, '_', ' ')) as status, p.start_date, p.end_date, p.budget_amount, p.budget_hours,
             (st.s->>'progress')::numeric as progress,
             coalesce(lab.hours, 0) as hours, coalesce(lab.labour_cost, 0) + coalesce(po.bought, 0) as cost
        from projects.projects p
        cross join lateral projects.stats(p) as st(s)
        left join lab on lab.project_id = p.id left join po on po.project_id = p.id
       where p.tenant_id = $1 and p.status in ('planned', 'active', 'on_hold') and coalesce(p.kind, 'project') = 'project'),
f as (select x.*,
             case when progress > 0 then cost / (progress / 100) end as cost_forecast,
             case when progress > 0 then hours / (progress / 100) end as hours_forecast,
             case when progress > 0 and start_date is not null and start_date < current_date then start_date + ceil((current_date - start_date) / (progress / 100))::int end as finish_forecast
        from x)
select number, project, status, progress as work_done_pct, round(budget_amount, 2) as budget, round(cost, 2) as cost_to_date,
       round(cost_forecast, 2) as forecast_cost, round(budget_amount - cost_forecast, 2) as forecast_vs_budget,
       budget_hours, round(hours_forecast, 1) as forecast_hours,
       end_date as planned_end, finish_forecast as forecast_end, finish_forecast - end_date as forecast_days_late,
       case when progress = 0 or progress is null then 'Not enough progress to forecast'
            when budget_amount > 0 and cost_forecast > budget_amount then 'Heading over budget'
            when budget_hours > 0 and hours_forecast > budget_hours then 'Heading over hours'
            when finish_forecast > end_date then 'Heading late'
            else 'On forecast' end as outlook
  from f
 order by case when progress > 0 then 0 else 1 end, (budget_amount - cost_forecast) asc nulls last, (finish_forecast - end_date) desc nulls last
 limit 50$s$,
 $s$with lab as (select e.project_id, sum(e.hours) as hours, sum(e.hours * coalesce(projects.hourly_cost($1, e.user_id), 0)) as cost
                from projects.time_entries e where e.tenant_id = $1 and e.status <> 'rejected' group by e.project_id),
x as (select p.budget_amount, p.budget_hours, p.end_date, p.start_date, (st.s->>'progress')::numeric as progress, coalesce(lab.hours, 0) as hours,
             coalesce(lab.cost, 0) + coalesce((select sum(amount * coalesce(exchange_rate, 1)) from accounting.purchase_orders po where po.tenant_id = $1 and po.project_id = p.id and po.status = 'billed'), 0) as cost
        from projects.projects p cross join lateral projects.stats(p) as st(s) left join lab on lab.project_id = p.id
       where p.tenant_id = $1 and p.status in ('planned', 'active', 'on_hold') and coalesce(p.kind, 'project') = 'project')
select count(*) || ' open projects; ' || count(*) filter (where progress > 0) || ' have enough progress to forecast. At current pace '
       || count(*) filter (where progress > 0 and budget_amount > 0 and cost / (progress / 100) > budget_amount) || ' will go over budget, '
       || count(*) filter (where progress > 0 and budget_hours > 0 and hours / (progress / 100) > budget_hours) || ' over their hours and '
       || count(*) filter (where progress > 0 and start_date < current_date and end_date is not null and start_date + ceil((current_date - start_date) / (progress / 100))::int > end_date) || ' will finish late.'
  from x$s$,
 '[{"key":"number","label":"No.","type":"text"},{"key":"project","label":"Project","type":"text"},{"key":"status","label":"Status","type":"text"},{"key":"work_done_pct","label":"Work done","type":"pct"},{"key":"budget","label":"Budget","type":"money"},{"key":"cost_to_date","label":"Cost to date","type":"money"},{"key":"forecast_cost","label":"Forecast cost","type":"money"},{"key":"forecast_vs_budget","label":"Forecast left in budget","type":"money"},{"key":"budget_hours","label":"Budget hours","type":"number"},{"key":"forecast_hours","label":"Forecast hours","type":"number"},{"key":"planned_end","label":"Planned end","type":"date"},{"key":"forecast_end","label":"Forecast end","type":"date"},{"key":"forecast_days_late","label":"Forecast days late","type":"number"},{"key":"outlook","label":"Outlook","type":"text"}]'::jsonb,
 'projects.projects', 510)

on conflict (key) do update set module = excluded.module, grp = excluded.grp, title = excluded.title, question = excluded.question,
  sql = excluded.sql, summary_sql = excluded.summary_sql, columns = excluded.columns, requires = excluded.requires, sort = excluded.sort;

-- ===================== report_plan =====================
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_daily_sales', reason = null where heading = 'SHOP' and n = 1;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_aov_trend', reason = null where heading = 'SHOP' and n = 2;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_product_mix', reason = null where heading = 'SHOP' and n = 3;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_customer_retention', reason = null where heading = 'SHOP' and n = 4;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_returns', reason = null where heading = 'SHOP' and n = 5;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_payment_methods', reason = null where heading = 'SHOP' and n = 6;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_promo_codes', reason = null where heading = 'SHOP' and n = 7;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_stock_vs_sales', reason = null where heading = 'SHOP' and n = 8;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_cart_abandonment', reason = null where heading = 'SHOP' and n = 9;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:shop_geo_sales', reason = null where heading = 'SHOP' and n = 10;

update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_output_vs_target', reason = null where heading = 'MANUFACTURING' and n = 1;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_cost_per_unit', reason = null where heading = 'MANUFACTURING' and n = 2;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_quality_rate', reason = null where heading = 'MANUFACTURING' and n = 3;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_equipment_downtime', reason = null where heading = 'MANUFACTURING' and n = 4;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_on_time', reason = null where heading = 'MANUFACTURING' and n = 5;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_supplier_scorecard', reason = null where heading = 'MANUFACTURING' and n = 6;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_wip', reason = null where heading = 'MANUFACTURING' and n = 7;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_capacity', reason = null where heading = 'MANUFACTURING' and n = 8;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_scrap_by_product', reason = null where heading = 'MANUFACTURING' and n = 9;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:mfg_labour_productivity', reason = null where heading = 'MANUFACTURING' and n = 10;

update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_portfolio_status', reason = null where heading = 'PROJECTS' and n = 1;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_budget_variance', reason = null where heading = 'PROJECTS' and n = 2;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_roi', reason = null where heading = 'PROJECTS' and n = 3;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_resource_utilisation', reason = null where heading = 'PROJECTS' and n = 4;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_timeline', reason = null where heading = 'PROJECTS' and n = 5;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_risks_issues', reason = null where heading = 'PROJECTS' and n = 6;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_scope_changes', reason = null where heading = 'PROJECTS' and n = 7;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_profitability', reason = null where heading = 'PROJECTS' and n = 8;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_milestones', reason = null where heading = 'PROJECTS' and n = 9;
update intelligence.report_plan set status = 'built', live_key = null, spec_key = 'x:proj_forecast', reason = null where heading = 'PROJECTS' and n = 10;

notify pgrst, 'reload schema';
