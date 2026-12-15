-- 6440 Labour Cost % by Location.
-- Staff cost as a share of sales for each location and month (last 12 closed months), against the company's own best location,
-- and the money gap if every location matched the best one.
-- Reads what is already there, nothing new is typed in or stored (no new tables):
--   staff cost  hr.pay_lines of approved and paid pay runs: gross pay + employer contributions (benefit_employer is already inside
--               employer_contributions, so it is not added twice). The month is the month the pay period ends, so a run paid early
--               next month still counts for the month worked. Draft and void runs are left out.
--   location    the cost centre: the pay line's own cost centre, else the employee's cost centre (hr.employees.cost_center_id).
--               The cost centre is the only link between a person and the ledger, so it is what "branch" means here.
--   sales       the posted ledger (accounting.journal_lines): revenue accounts booked to that cost centre, closing entries left out.
--   company     all staff cost over all revenue, tagged to a location or not, always shown.
-- Benchmark: the location with the lowest staff cost % over the last 3 closed months among locations that count as comparable
-- (sales in at least 2 of those 3 months, at least 5% of the located sales, staff cost of at least 1% of sales, so a branch whose pay is
-- booked somewhere else cannot set a false target). Needs 2 comparable locations; with fewer, only the figures are shown.
-- Gap = (a location's % - best %) x its last-3-month sales; shown over the 3 months, per month and as a 12-month run rate.
-- A cost centre with staff but no sales (head office, support) or with sales but no staff cost is listed and not ranked.
-- Not a duplicate of the Productivity Pulse (5820: revenue per paid staff HOUR by team) or Peak Hour Staffing (6080: how many
-- people on the rota per hour of the day): this is staff COST against sales, by location. Rules, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function hr.lp_calc(p_tenant uuid, p_asof date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_end date := date_trunc('month', p_asof)::date;                        -- first day of the current month (not included)
  v_first date := (date_trunc('month', p_asof) - interval '12 months')::date;
  v_win date := (date_trunc('month', p_asof) - interval '3 months')::date;
  v_prior date := (date_trunc('month', p_asof) - interval '6 months')::date;
  v_min_share constant numeric := 0.05;   -- a benchmark location needs 5% of the located sales
  v_min_pct constant numeric := 1;        -- and staff cost of at least 1% of its sales
  v_rise constant numeric := 3;           -- points up on the 3 months before that count as rising
  v_out jsonb;
begin
  with mon as (
    select g::date m from generate_series(v_first, v_end - interval '1 month', interval '1 month') g
  ),
  pay as (
    select coalesce(l.cost_center_id, e.cost_center_id) cc, date_trunc('month', r.period_end)::date m,
           sum(l.gross + l.employer_contributions) staff
      from hr.pay_lines l
      join hr.pay_runs r on r.id = l.run_id and r.tenant_id = p_tenant
      left join hr.employees e on e.id = l.employee_id and e.tenant_id = p_tenant
     where l.tenant_id = p_tenant and r.status in ('approved', 'paid')
       and r.period_end >= v_first and r.period_end < v_end
     group by 1, 2
  ),
  sales as (
    select jl.cost_center_id cc, date_trunc('month', je.entry_date)::date m, sum(jl.credit - jl.debit) rev
      from accounting.journal_lines jl
      join accounting.journal_entries je on je.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and je.tenant_id = p_tenant
       and je.entry_date >= v_first and je.entry_date < v_end and je.source_type <> 'closing'
       and a.type = 'revenue'
     group by 1, 2
  ),
  locs as (
    select cc from pay where cc is not null group by cc
    union
    select cc from sales where cc is not null group by cc
  ),
  lm as (
    select l.cc, mon.m, coalesce(s.rev, 0) sales, coalesce(p.staff, 0) staff
      from locs l cross join mon
      left join sales s on s.cc = l.cc and s.m = mon.m
      left join pay p on p.cc = l.cc and p.m = mon.m
  ),
  lstat as (
    select cc,
           sum(sales) sales_12, sum(staff) staff_12,
           coalesce(sum(sales) filter (where m >= v_win), 0) l3_sales, coalesce(sum(staff) filter (where m >= v_win), 0) l3_staff,
           coalesce(sum(sales) filter (where m >= v_prior and m < v_win), 0) p3_sales,
           coalesce(sum(staff) filter (where m >= v_prior and m < v_win), 0) p3_staff,
           count(*) filter (where m >= v_win and sales > 0) l3_months
      from lm group by cc
  ),
  lcalc as (
    select s.*,
           case when l3_sales > 0 and l3_staff > 0 then 100 * l3_staff / l3_sales end l3_pct,
           case when p3_sales > 0 and p3_staff > 0 then 100 * p3_staff / p3_sales end p3_pct,
           sum(l3_sales) filter (where l3_sales > 0) over () located_sales
      from lstat s
  ),
  flagged as (
    select c.*,
           (l3_pct is not null and l3_months >= 2 and l3_sales >= v_min_share * located_sales and l3_pct >= v_min_pct) comparable
      from lcalc c
  ),
  best as (
    select f.cc, f.l3_pct from flagged f
     where f.comparable and (select count(*) from flagged x where x.comparable) >= 2
     order by f.l3_pct, f.cc limit 1
  ),
  named as (
    select f.*, coalesce(nullif(btrim(cc.name), ''), 'Location') name,
           (select b.l3_pct from best b) best_pct,
           (select b.cc from best b) best_cc
      from flagged f left join accounting.cost_centers cc on cc.id = f.cc and cc.tenant_id = p_tenant
  ),
  gapped as (
    select n.*,
           case when n.comparable and n.best_pct is not null and n.l3_pct > n.best_pct
                then (n.l3_pct - n.best_pct) / 100 * n.l3_sales else 0 end gap3,
           case when n.p3_pct is not null and n.l3_pct is not null then n.l3_pct - n.p3_pct end change_pts,
           case when n.l3_sales <= 0 then 'no_sales'
                when n.l3_staff <= 0 then 'no_staff'
                when not n.comparable then 'too_small' end skip_reason
      from named n
  ),
  co as (
    select mon.m,
           coalesce((select sum(rev) from sales s where s.m = mon.m), 0) sales,
           coalesce((select sum(staff) from pay p where p.m = mon.m), 0) staff
      from mon
  ),
  cos as (
    select coalesce(sum(sales) filter (where m >= v_win), 0) l3_sales, coalesce(sum(staff) filter (where m >= v_win), 0) l3_staff,
           coalesce(sum(sales) filter (where m >= v_prior and m < v_win), 0) p3_sales,
           coalesce(sum(staff) filter (where m >= v_prior and m < v_win), 0) p3_staff
      from co
  )
  select jsonb_build_object(
    'as_of', p_asof, 'from', v_first, 'to', v_end - 1, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'company', jsonb_build_object(
        'series', (select jsonb_agg(jsonb_build_object('month', m, 'sales', round(sales, 2), 'staff_cost', round(staff, 2),
                     'pct', case when sales > 0 and staff > 0 then round(100 * staff / sales, 1) end) order by m) from co),
        'last3_pct', (select case when l3_sales > 0 and l3_staff > 0 then round(100 * l3_staff / l3_sales, 1) end from cos),
        'prior3_pct', (select case when p3_sales > 0 and p3_staff > 0 then round(100 * p3_staff / p3_sales, 1) end from cos),
        'last3_sales', (select round(l3_sales, 2) from cos), 'last3_staff_cost', (select round(l3_staff, 2) from cos),
        'unassigned_staff_3m', (select coalesce(round(sum(staff) filter (where m >= v_win), 2), 0) from pay where cc is null)),
    'locations', coalesce((select jsonb_agg(jsonb_build_object(
        'id', g.cc, 'name', g.name, 'comparable', g.comparable, 'skip_reason', g.skip_reason,
        'last3_sales', round(g.l3_sales, 2), 'last3_staff_cost', round(g.l3_staff, 2),
        'last3_pct', round(g.l3_pct, 1), 'prior3_pct', round(g.p3_pct, 1),
        'change_pts', round(g.change_pts, 1),
        'rising', (g.change_pts is not null and g.change_pts >= v_rise),
        'vs_best_pts', case when g.comparable and g.best_pct is not null then round(g.l3_pct - g.best_pct, 1) end,
        'gap_3m', round(g.gap3, 2), 'gap_month', round(g.gap3 / 3, 2), 'gap_year', round(g.gap3 * 4, 2),
        'series', (select jsonb_agg(jsonb_build_object('month', x.m, 'sales', round(x.sales, 2), 'staff_cost', round(x.staff, 2),
                     'pct', case when x.sales > 0 and x.staff > 0 then round(100 * x.staff / x.sales, 1) end) order by x.m)
                     from lm x where x.cc = g.cc))
        order by g.comparable desc, g.l3_pct desc nulls last, g.name) from gapped g where g.sales_12 > 0 or g.staff_12 > 0), '[]'::jsonb),
    'best', (select jsonb_build_object('id', g.cc, 'name', g.name, 'pct', round(g.l3_pct, 1)) from gapped g where g.cc = g.best_cc limit 1),
    'gap_3m_total', coalesce((select round(sum(gap3), 2) from gapped), 0),
    'gap_month_total', coalesce((select round(sum(gap3) / 3, 2) from gapped), 0),
    'gap_year_total', coalesce((select round(sum(gap3) * 4, 2) from gapped), 0)
  ) into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function hr.labour_cost_pct(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return hr.lp_calc(p_tenant, current_date);
end $$;

-- Monthly (day 3, once pay for the month before is booked): tell the owners about the location furthest above the best one,
-- when it is 5 or more points higher and the money gap is real. One note per company per month.
create or replace function hr.labour_pct_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; w jsonb; n int := 0; v_rows int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct r.tenant_id from hr.pay_runs r
     where r.status in ('approved', 'paid') and r.period_end >= current_date - 150
       and exists (select 1 from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner')
  loop
    begin
      g := hr.lp_calc(t.tenant_id, current_date);
      if g->'best' is null or g->'best' = 'null'::jsonb then continue; end if;
      select x into w from jsonb_array_elements(g->'locations') x
       where (x->>'comparable')::boolean and (x->>'vs_best_pts')::numeric >= 5 and (x->>'gap_month')::numeric > 0
       order by (x->>'gap_month')::numeric desc limit 1;
      if w is null then continue; end if;
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, m.user_id, 'Staff cost is high at ' || (w->>'name'),
             format('Staff cost at %s was %s%% of sales over the last 3 months, against %s%% at %s, your best location. Matching it would be worth about %s a month.',
                    w->>'name', w->>'last3_pct', g->'best'->>'pct', g->'best'->>'name',
                    to_char((w->>'gap_month')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency')),
             '/dashboard/analytics/ceo#labour-pct', 'labourpct:' || v_key, 'insights'
        from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
      on conflict do nothing;
      get diagnostics v_rows = row_count;
      n := n + v_rows;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.lp_calc(uuid, date), hr.labour_pct_notify_all() from public, anon, authenticated;
revoke all on function hr.labour_cost_pct(uuid) from public, anon;
grant execute on function hr.labour_cost_pct(uuid) to authenticated;

select cron.schedule('labour-cost-pct-monthly', '38 10 3 * *', 'select hr.labour_pct_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'labour-cost-pct-monthly');
