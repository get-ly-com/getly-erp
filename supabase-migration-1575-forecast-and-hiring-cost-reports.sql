-- 1575: two report-plan titles that were "not possible" are now built as report specs.
--   50  INVENTORY / Demand Forecast vs Actual -> x:stock_forecast_vs_actual
--       No stored forecast is needed: each month's forecast is made by a fixed rule
--       (average units sold in the 3 months before, or fewer if the item is newer),
--       then compared with what actually sold. Current month is pro-rated by days elapsed.
--   38  HR / Hiring Cost per Hire -> x:hr_cost_per_hire
--       Hires from hr.applicants; cost from ledger expense accounts named recruitment,
--       hiring, job ads/boards, headhunting, talent acquisition or staffing agencies.

insert into intelligence.report_specs (key, module, grp, title, question, sql, summary_sql, columns, requires, sort)
values (
'x:stock_forecast_vs_actual', 'inventory', 'Stock', 'Demand forecast vs actual',
'Each month, how many units did we expect to sell (by the 3-month average rule) and how many did we actually sell?',
$q$
with s as (
  select m.item_id, date_trunc('month', coalesce(i.invoice_date, m.created_at::date))::date as ms, sum(-m.change) as units
  from inventory.movements m
  left join accounting.invoices i on i.id = m.invoice_id and i.tenant_id = $1
  where m.tenant_id = $1 and m.change < 0 and m.item_id is not null
    and (m.invoice_id is not null or m.reason ilike 'Delivery %')
  group by 1, 2
), months as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), first_sale as (select item_id, min(ms) as first_ms from s group by 1
), grid as (
  select mo.ms, f.item_id,
         coalesce((select s.units from s where s.item_id = f.item_id and s.ms = mo.ms), 0) as actual,
         (select coalesce(sum(s.units), 0) from s where s.item_id = f.item_id and s.ms >= (mo.ms - interval '3 months')::date and s.ms < mo.ms)
           / least(3, greatest(1, (extract(year from age(mo.ms, f.first_ms)) * 12 + extract(month from age(mo.ms, f.first_ms)))::int)) as fc,
         f.first_ms < mo.ms as has_history
  from months mo cross join first_sale f where f.first_ms <= mo.ms
), agg as (
  select ms,
    case when ms = date_trunc('month', current_date)::date
         then extract(day from current_date) / extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day')) else 1 end as frac,
    count(*) filter (where has_history) as items_forecast,
    count(*) filter (where not has_history) as new_items,
    sum(fc) filter (where has_history) as fc_units,
    sum(actual) filter (where has_history) as actual_units,
    sum(actual) filter (where not has_history) as new_item_units
  from grid group by ms
)
select to_char(ms, 'Mon YYYY') || case when frac < 1 then ' (so far)' else '' end as month,
       items_forecast,
       round(fc_units * frac, 1) as forecast_units,
       coalesce(actual_units, 0) as actual_units,
       round(coalesce(actual_units, 0) - coalesce(fc_units * frac, 0), 1) as difference,
       case when coalesce(actual_units, 0) > 0 then greatest(0, round(100 * (1 - (select sum(abs(g.fc * agg.frac - g.actual)) from grid g where g.ms = agg.ms and g.has_history) / actual_units), 1)) end as accuracy_pct,
       new_items, coalesce(new_item_units, 0) as new_item_units
from agg order by ms desc
$q$,
$q$
with s as (
  select m.item_id, date_trunc('month', coalesce(i.invoice_date, m.created_at::date))::date as ms, sum(-m.change) as units
  from inventory.movements m
  left join accounting.invoices i on i.id = m.invoice_id and i.tenant_id = $1
  where m.tenant_id = $1 and m.change < 0 and m.item_id is not null
    and (m.invoice_id is not null or m.reason ilike 'Delivery %')
  group by 1, 2
), first_sale as (select item_id, min(ms) as first_ms from s group by 1
), grid as (
  select mo.ms,
         coalesce((select s.units from s where s.item_id = f.item_id and s.ms = mo.ms), 0) as actual,
         (select coalesce(sum(s.units), 0) from s where s.item_id = f.item_id and s.ms >= (mo.ms - interval '3 months')::date and s.ms < mo.ms)
           / least(3, greatest(1, (extract(year from age(mo.ms, f.first_ms)) * 12 + extract(month from age(mo.ms, f.first_ms)))::int)) as fc
  from generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date) - interval '1 month', interval '1 month') mo(ms)
  cross join first_sale f where f.first_ms < mo.ms::date
)
select case when coalesce(sum(actual), 0) = 0
  then 'Not enough sales history yet: the forecast needs at least one full month of sales before the month it predicts. The current month is shown pro-rated.'
  else format('Over the last full months the 3-month-average forecast was %s units against %s actually sold (%s%% accuracy by units missed per item). %s',
    to_char(sum(fc), 'FM999,999,990'), to_char(sum(actual), 'FM999,999,990'),
    greatest(0, round(100 * (1 - sum(abs(fc - actual)) / sum(actual)), 1)),
    case when sum(actual) > sum(fc) * 1.1 then 'Sales are running ahead of the forecast, so reorder levels may be too low.'
         when sum(actual) < sum(fc) * 0.9 then 'Sales are running below the forecast, so stock may be building up.'
         else 'Overall demand is close to the forecast.' end) end
from grid
$q$,
'[{"key":"month","type":"text","label":"Month"},{"key":"items_forecast","type":"num","label":"Items forecast"},{"key":"forecast_units","type":"num","label":"Forecast units"},{"key":"actual_units","type":"num","label":"Actual units"},{"key":"difference","type":"num","label":"Difference"},{"key":"accuracy_pct","type":"pct","label":"Accuracy"},{"key":"new_items","type":"num","label":"New items (no forecast)"},{"key":"new_item_units","type":"num","label":"New item units"}]'::jsonb,
'inventory.movements', 210),
(
'x:hr_cost_per_hire', 'hr', 'People', 'Hiring cost per hire',
'Each month, how many people did we hire and what did recruitment cost per hire?',
$q$
with months as (
  select generate_series(date_trunc('month', current_date) - interval '11 months', date_trunc('month', current_date), interval '1 month')::date as ms
), hires as (
  select date_trunc('month', coalesce(
           (select min(e.entered_at) from hr.applicant_stage_events e where e.applicant_id = a.id and e.tenant_id = $1 and e.stage = 'hired'),
           a.stage_changed_at, a.created_at))::date as ms, count(*) as n
  from hr.applicants a
  where a.tenant_id = $1 and (a.stage = 'hired' or a.employee_id is not null)
  group by 1
), cost as (
  select date_trunc('month', je.entry_date)::date as ms, sum(jl.debit - jl.credit) as amt
  from accounting.journal_lines jl
  join accounting.journal_entries je on je.id = jl.entry_id and je.tenant_id = $1
  join accounting.accounts a on a.id = jl.account_id and a.tenant_id = $1
  where jl.tenant_id = $1 and a.type = 'expense'
    and a.name ~* '(recruit|hiring|job ad|job board|headhunt|talent acq|staffing agenc)'
  group by 1
), apps as (
  select date_trunc('month', created_at)::date as ms, count(*) as n from hr.applicants where tenant_id = $1 group by 1
)
select to_char(m.ms, 'Mon YYYY') as month,
       coalesce(ap.n, 0) as applicants,
       coalesce(h.n, 0) as hires,
       round(coalesce(c.amt, 0), 2) as recruitment_cost,
       round(c.amt / nullif(h.n, 0), 2) as cost_per_hire
from months m left join hires h on h.ms = m.ms left join cost c on c.ms = m.ms left join apps ap on ap.ms = m.ms
where coalesce(h.n, 0) > 0 or coalesce(c.amt, 0) <> 0 or coalesce(ap.n, 0) > 0
order by m.ms desc
$q$,
$q$
with hires as (
  select count(*) as n from hr.applicants a
  where a.tenant_id = $1 and (a.stage = 'hired' or a.employee_id is not null)
    and coalesce((select min(e.entered_at) from hr.applicant_stage_events e where e.applicant_id = a.id and e.tenant_id = $1 and e.stage = 'hired'),
                 a.stage_changed_at, a.created_at) > current_date - interval '12 months'
), cost as (
  select coalesce(sum(jl.debit - jl.credit), 0) as amt, count(distinct a.id) as accts
  from accounting.accounts a
  left join accounting.journal_lines jl on jl.account_id = a.id and jl.tenant_id = $1
   and exists (select 1 from accounting.journal_entries je where je.id = jl.entry_id and je.tenant_id = $1
               and je.entry_date > current_date - interval '12 months' and je.entry_date <= current_date)
  where a.tenant_id = $1 and a.type = 'expense'
    and a.name ~* '(recruit|hiring|job ad|job board|headhunt|talent acq|staffing agenc)'
)
select case
  when cost.accts = 0 then format('%s in the last 12 months. No recruitment spend is recorded: add an expense account named "Recruitment" in the chart of accounts and post job adverts, agency fees and hiring costs to it, then this report shows cost per hire.', hires.n || case when hires.n = 1 then ' hire' else ' hires' end)
  when hires.n = 0 then format('%s %s spent on recruitment in the last 12 months, but no applicants were marked as hired yet.', to_char(cost.amt, 'FM999,999,990'), accounting.base_currency($1))
  else format('%s in the last 12 months cost %s %s in recruitment spend: %s per hire.', hires.n || case when hires.n = 1 then ' hire' else ' hires' end, to_char(cost.amt, 'FM999,999,990'), accounting.base_currency($1), to_char(cost.amt / hires.n, 'FM999,999,990')) end
from hires, cost
$q$,
'[{"key":"month","type":"text","label":"Month"},{"key":"applicants","type":"num","label":"New applicants"},{"key":"hires","type":"num","label":"Hires"},{"key":"recruitment_cost","type":"money","label":"Recruitment cost"},{"key":"cost_per_hire","type":"money","label":"Cost per hire"}]'::jsonb,
'hr.applicants', 111)
on conflict (key) do update set sql = excluded.sql, summary_sql = excluded.summary_sql, columns = excluded.columns,
  question = excluded.question, title = excluded.title, requires = excluded.requires;

update intelligence.report_plan set status = 'built', spec_key = 'x:stock_forecast_vs_actual', reason = null where id = 50;
update intelligence.report_plan set status = 'built', spec_key = 'x:hr_cost_per_hire', reason = null where id = 38;

-- Support-function rows: point at the department profit report instead of a dead end.
update intelligence.report_plan
   set reason = 'This area does not make sales of its own, so it has no profit by itself. If its costs and any income are tagged with a cost centre, Profit by department shows them.'
 where status = 'not_possible' and title = 'Profitability Analysis'
   and reason like 'Sales and costs are not split by this area%';
