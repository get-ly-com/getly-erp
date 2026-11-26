-- 1111: Staff structure and pay cost. From the company's own HR and payroll records, by fixed rules (no AI, no claimed
-- savings, no outside benchmarks):
--   cost        monthly cost per person = latest approved or paid pay line (gross + employer contributions and benefits);
--               people with no pay run yet use their payroll profile (basic + allowances), and the page says so
--   departments headcount, monthly cost and average cost by department
--   spans       managers with 1-2 direct reports (narrow) or 13+ (stretched); layers = levels from the top person down
--   overtime    overtime paid in the last 12 months, and people whose overtime is over 20% of their base pay
--   outliers    people paid 25%+ above or below the middle pay for their job title (titles with 3+ people)
--   ratios      payroll as % of sales over the same months (from the first pay run in the year), yearly sales per head, leavers in 12 months as % of average headcount
--   gaps        active people with no department, no manager (besides the top), or no pay details
--
-- API: analytics.staff_structure(p_tenant) -> jsonb (owner, admin, accountant; CEO view gate)

create or replace function intelligence.staff_people(p_tenant uuid, p_today date)
returns table(id uuid, name text, title text, department text, manager_id uuid, monthly numeric, from_payroll boolean, base_pay numeric, overtime numeric)
language sql stable security definer set search_path = '' as $$
  with last_line as (
    select distinct on (pl.employee_id) pl.employee_id,
           (pl.gross + coalesce(pl.employer_contributions, 0) + coalesce(pl.benefit_employer, 0))
             * case when r.period_end - r.period_start + 1 between 27 and 31 then 1 else 30.4375 / greatest(r.period_end - r.period_start + 1, 1) end cost
    from hr.pay_lines pl join hr.pay_runs r on r.id = pl.run_id
    where pl.tenant_id = p_tenant and r.status in ('approved', 'paid')
    order by pl.employee_id, r.period_end desc),
  year as (
    select pl.employee_id, sum(coalesce(pl.base_pay, 0)) base_pay, sum(coalesce(pl.overtime_amount, 0)) overtime
    from hr.pay_lines pl join hr.pay_runs r on r.id = pl.run_id
    where pl.tenant_id = p_tenant and r.status in ('approved', 'paid') and r.period_end > p_today - 365 group by pl.employee_id)
  select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), nullif(btrim(e.job_title), ''),
         coalesce(d.name, 'No department'), e.manager_id,
         coalesce(ll.cost, nullif(coalesce(p.basic_monthly, 0) + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowance, 0), 0)),
         ll.cost is not null, coalesce(y.base_pay, 0), coalesce(y.overtime, 0)
  from hr.employees e
  left join hr.departments d on d.id = e.department_id
  left join hr.payroll_profiles p on p.employee_id = e.id
  left join last_line ll on ll.employee_id = e.id
  left join year y on y.employee_id = e.id
  where e.tenant_id = p_tenant and coalesce(e.start_date, p_today) <= p_today and (e.end_date is null or e.end_date > p_today) $$;
revoke all on function intelligence.staff_people(uuid, date) from public, anon, authenticated;

create or replace function intelligence.staff_structure_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  y0 date := p_today - 365;
  heads int; v_monthly numeric; v_from date; tops_gap int; costed int; from_pay int; sales numeric; payroll_12m numeric; ot numeric; leavers int; start_heads int;
  depts jsonb; spans jsonb; layers int; ot_people jsonb; outliers jsonb; gaps jsonb; tops int;
begin
  select count(*), coalesce(sum(monthly), 0), count(monthly), count(*) filter (where from_payroll), coalesce(sum(overtime), 0)
    into heads, v_monthly, costed, from_pay, ot from intelligence.staff_people(p_tenant, p_today);

  -- Compare payroll with sales over the same months: from the first pay run in the year (or a year ago)
  select greatest(y0, coalesce(min(period_start), p_today)) into v_from from hr.pay_runs
   where tenant_id = p_tenant and status in ('approved', 'paid') and period_end > y0;
  select coalesce(sum(coalesce(nullif(base_amount, 0), amount * coalesce(nullif(exchange_rate, 0), 1)) * coalesce(nullif(subtotal, 0), amount) / nullif(amount, 0)), 0) into sales
    from accounting.invoices where tenant_id = p_tenant and status in ('sent', 'partial', 'paid') and coalesce(invoice_date, created_at::date) >= v_from and coalesce(invoice_date, created_at::date) <= p_today and amount > 0;
  select coalesce(sum(gross + coalesce(employer_costs, 0)), 0) into payroll_12m from hr.pay_runs
   where tenant_id = p_tenant and status in ('approved', 'paid') and period_end > y0;
  select count(*) into leavers from hr.employees where tenant_id = p_tenant and end_date > y0 and end_date <= p_today;
  select count(*) into start_heads from hr.employees where tenant_id = p_tenant and coalesce(start_date, y0) <= y0 and (end_date is null or end_date > y0);

  select coalesce(jsonb_agg(jsonb_build_object('department', department, 'people', n, 'monthly', round(c, 2), 'average', round(c / nullif(nc, 0), 2), 'share', round(c / nullif(v_monthly, 0) * 100, 1)) order by c desc nulls last), '[]'::jsonb)
    into depts from (select department, count(*) n, sum(monthly) c, count(monthly) nc from intelligence.staff_people(p_tenant, p_today) group by department) z;

  -- Spans: direct reports per manager (only active people count)
  with p as (select * from intelligence.staff_people(p_tenant, p_today)),
  s as (select m.id, m.name, m.title, m.monthly, count(r.id) reports from p m join p r on r.manager_id = m.id group by m.id, m.name, m.title, m.monthly)
  select coalesce(jsonb_agg(jsonb_build_object('manager', name, 'title', title, 'reports', reports, 'monthly', round(monthly, 2),
           'flag', case when reports <= 2 then 'narrow' when reports >= 13 then 'stretched' else 'ok' end) order by reports), '[]'::jsonb)
    into spans from s;

  -- Layers: levels from people with no active manager down (cycle-safe, 15 levels at most)
  with recursive p as (select * from intelligence.staff_people(p_tenant, p_today)),
  tree as (select id, 1 lvl, array[id] path from p where manager_id is null or manager_id not in (select id from p)
           union all
           select c.id, t.lvl + 1, t.path || c.id from p c join tree t on c.manager_id = t.id where not c.id = any(t.path) and t.lvl < 15)
  select coalesce(max(lvl), 0), (select count(*) from tree where lvl = 1) into layers, tops from tree;

  select coalesce(jsonb_agg(jsonb_build_object('person', name, 'title', title, 'overtime', round(overtime, 2), 'base', round(base_pay, 2), 'pct', round(overtime / base_pay * 100, 1)) order by overtime desc), '[]'::jsonb)
    into ot_people from (select * from intelligence.staff_people(p_tenant, p_today) where base_pay > 0 and overtime > base_pay * 0.2 order by overtime desc limit 15) z;

  with p as (select * from intelligence.staff_people(p_tenant, p_today) where title is not null and monthly is not null),
  t as (select lower(title) k, percentile_cont(0.5) within group (order by monthly) med, count(*) n from p group by lower(title) having count(*) >= 3)
  select coalesce(jsonb_agg(jsonb_build_object('person', p.name, 'title', p.title, 'monthly', round(p.monthly, 2), 'middle', round(t.med::numeric, 2),
           'diff_pct', round((p.monthly / t.med::numeric - 1) * 100, 1)) order by abs(p.monthly / t.med::numeric - 1) desc), '[]'::jsonb)
    into outliers from p join t on t.k = lower(p.title) where p.monthly > t.med * 1.25 or p.monthly < t.med * 0.75;

  with p as (select * from intelligence.staff_people(p_tenant, p_today))
  select jsonb_build_object(
    'no_department', (select coalesce(jsonb_agg(name), '[]'::jsonb) from p where department = 'No department'),
    'no_manager', case when heads > 1 and (select count(*) from p where manager_id is null or manager_id not in (select id from p)) > 1 then (select coalesce(jsonb_agg(name), '[]'::jsonb) from p where (manager_id is null or manager_id not in (select id from p))) else '[]'::jsonb end,
    'no_pay', (select coalesce(jsonb_agg(name), '[]'::jsonb) from p where monthly is null))
    into gaps;

  return jsonb_build_object('base', base, 'as_of', p_today, 'enough_data', heads > 0,
    'totals', jsonb_build_object('people', heads, 'monthly', round(v_monthly, 2), 'yearly', round(v_monthly * 12, 2), 'costed', costed, 'from_payroll', from_pay,
      'payroll_12m', round(payroll_12m, 2), 'sales_12m', round(sales, 2), 'compare_from', v_from,
      'payroll_pct_sales', round(payroll_12m / nullif(sales, 0) * 100, 1), 'sales_per_head', round(sales / nullif(heads, 0) * 365 / greatest(p_today - v_from + 1, 1), 2),
      'overtime_12m', round(ot, 2), 'leavers_12m', leavers, 'turnover_pct', round(leavers::numeric / nullif((start_heads + heads) / 2.0, 0) * 100, 1),
      'layers', layers, 'top_people', tops,
      'narrow', (select count(*) from jsonb_array_elements(spans) s where s->>'flag' = 'narrow'),
      'stretched', (select count(*) from jsonb_array_elements(spans) s where s->>'flag' = 'stretched')),
    'departments', depts, 'spans', spans, 'overtime', ot_people, 'outliers', outliers, 'gaps', gaps);
end $$;
revoke all on function intelligence.staff_structure_core(uuid, date) from public, anon, authenticated;

create or replace function analytics.staff_structure(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  perform hr.require_payroll(p_tenant);   -- shows each person's pay, so only people who may see payroll
  return intelligence.staff_structure_core(p_tenant, current_date);
end $$;
revoke all on function analytics.staff_structure(uuid) from public, anon;
grant execute on function analytics.staff_structure(uuid) to authenticated;

notify pgrst, 'reload schema';
