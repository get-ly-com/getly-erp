-- 6780 Revenue per Employee.
-- Revenue and gross profit per active employee for each of the last 12 closed months, the trend, a by-department view where revenue
-- can be attributed, and a flag for months where headcount rose but revenue per head fell, three months running.
-- Reads what is already there, nothing new is typed in or stored (no new tables):
--   headcount  hr.employees: start_date and end_date (end date counted as a working day). A month's headcount is the day-weighted
--              average of people employed in it (someone who joins on the 16th of a 30-day month counts 0.5), so hiring and leaving
--              dates move the figure smoothly instead of jumping at month end. Contractors are people on the payroll list too.
--   money      the posted ledger (accounting.journal_lines): revenue accounts, and cost of sales = expense accounts with code 5xxx,
--              the same split as the Productivity Pulse (5820) and the True Margin Map (5342). Closing entries are left out.
--   department a department's money comes from the cost centres its people are assigned to (hr.employees.cost_center_id): a cost
--              centre's revenue and gross profit are shared between the departments working on it in proportion to headcount.
--              People with no cost centre have no money to match, so they are counted in headcount but left out of the per-head
--              figure. A department whose cost centres never book revenue shows headcount only and is not ranked.
--   company    all revenue (tagged to a cost centre or not) over all headcount, always shown.
-- Per head = per head per month. Months with under 1 head show no figure. A 3-month window figure is revenue / headcount-months.
-- Flag: headcount higher than the month before AND revenue per head lower than the month before, in each of 3 months in a row; the
-- flag sits on the third month. Needs real figures in all 4 months (so the first flag can appear at month 4 of the 12).
-- Not a duplicate of the Productivity Pulse (5820: revenue per paid staff HOUR by team, from attendance) or Labour Cost % (6440: staff
-- COST against sales by location): this is revenue and profit per HEAD, and the headcount-up-but-output-per-head-down warning.
-- Rules, no AI. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.rpe_calc(p_tenant uuid, p_asof date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_end date := date_trunc('month', p_asof)::date;                       -- first day of the current month (not included)
  v_first date := (date_trunc('month', p_asof) - interval '12 months')::date;
  v_win date := (date_trunc('month', p_asof) - interval '3 months')::date;
  v_prior date := (date_trunc('month', p_asof) - interval '6 months')::date;
  v_min_heads constant numeric := 1;
  v_out jsonb;
begin
  with mon as (
    select g::date m, (g::date + interval '1 month' - interval '1 day')::date mend,
           extract(day from (g::date + interval '1 month' - interval '1 day'))::int dim
      from generate_series(v_first, v_end - interval '1 month', interval '1 month') g
  ),
  eh as (   -- headcount per department / cost centre / month, day-weighted
    select e.department_id dept, e.cost_center_id cc, mon.m,
           sum((least(coalesce(e.end_date, mon.mend), mon.mend) - greatest(e.start_date, mon.m) + 1)::numeric / mon.dim) hc
      from hr.employees e
      join mon on e.start_date <= mon.mend and (e.end_date is null or e.end_date >= mon.m)
     where e.tenant_id = p_tenant
     group by 1, 2, 3
  ),
  ledger as (
    select date_trunc('month', je.entry_date)::date m, jl.cost_center_id cc,
           sum(case when a.type = 'revenue' then jl.credit - jl.debit else 0 end) rev,
           sum(case when a.type = 'expense' and a.code like '5%' then jl.debit - jl.credit else 0 end) cos
      from accounting.journal_lines jl
      join accounting.journal_entries je on je.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and je.tenant_id = p_tenant
       and je.entry_date >= v_first and je.entry_date < v_end and je.source_type <> 'closing'
       and a.type in ('revenue', 'expense')
     group by 1, 2
  ),
  cch as (select cc, m, sum(hc) hc from eh where cc is not null group by 1, 2),
  alloc as (   -- each cost centre's money shared between its departments by headcount
    select eh.dept, eh.m, sum(eh.hc) linked_hc,
           sum(coalesce(l.rev, 0) * eh.hc / c.hc) rev,
           sum((coalesce(l.rev, 0) - coalesce(l.cos, 0)) * eh.hc / c.hc) gp
      from eh join cch c on c.cc = eh.cc and c.m = eh.m and c.hc > 0
      left join ledger l on l.cc = eh.cc and l.m = eh.m
     where eh.cc is not null group by 1, 2
  ),
  dh as (select dept, m, sum(hc) hc from eh group by 1, 2),
  depts as (select dept from dh group by 1),
  dm as (
    select coalesce(d.dept::text, 'none') scope, d.dept, mon.m, coalesce(dh.hc, 0) hc, coalesce(a.linked_hc, 0) linked_hc,
           coalesce(a.rev, 0) rev, coalesce(a.gp, 0) gp
      from depts d cross join mon
      left join dh on dh.dept is not distinct from d.dept and dh.m = mon.m
      left join alloc a on a.dept is not distinct from d.dept and a.m = mon.m
  ),
  co as (
    select 'company'::text scope, null::uuid dept, mon.m,
           coalesce((select sum(hc) from dh where dh.m = mon.m), 0) hc,
           coalesce((select sum(hc) from dh where dh.m = mon.m), 0) linked_hc,
           coalesce((select sum(rev) from ledger l where l.m = mon.m), 0) rev,
           coalesce((select sum(rev - cos) from ledger l where l.m = mon.m), 0) gp
      from mon
  ),
  pts as (   -- one row per scope and month, with the per-head figure
    select u.*, case when u.linked_hc >= v_min_heads and u.rev > 0 then u.rev / u.linked_hc end rph,
                case when u.linked_hc >= v_min_heads and u.rev > 0 then u.gp / u.linked_hc end gph
      from (select * from dm union all select * from co) u
  ),
  stepped as (   -- did headcount rise and revenue per head fall against the month before
    select p.*, (p.linked_hc > lag(p.linked_hc) over w and p.rph < lag(p.rph) over w) bad
      from pts p window w as (partition by p.scope order by p.m)
  ),
  flagged as (
    select s.*, coalesce(s.bad and lag(s.bad, 1) over w and lag(s.bad, 2) over w, false) flag
      from stepped s window w as (partition by s.scope order by s.m)
  ),
  dstat as (
    select f.scope, f.dept, sum(rev) rev_12, sum(hc) hc_12, (sum(rev) > 0) has_rev,
           sum(rev) filter (where m >= v_win) l3_rev, sum(gp) filter (where m >= v_win) l3_gp,
           sum(linked_hc) filter (where m >= v_win) l3_hc, sum(hc) filter (where m >= v_win) l3_all_hc,
           sum(rev) filter (where m >= v_prior and m < v_win) p3_rev, sum(linked_hc) filter (where m >= v_prior and m < v_win) p3_hc,
           bool_or(flag) any_flag, bool_or(flag) filter (where m = v_end - interval '1 month') flag_now,
           max(hc) filter (where m = v_end - interval '1 month') hc_now
      from flagged f group by f.scope, f.dept
  ),
  dcalc as (
    select s.*,
           case when has_rev and l3_hc >= 3 * v_min_heads then l3_rev / l3_hc end l3_rph,
           case when has_rev and l3_hc >= 3 * v_min_heads then l3_gp / l3_hc end l3_gph,
           case when has_rev and p3_hc >= 3 * v_min_heads then p3_rev / p3_hc end p3_rph
      from dstat s
  ),
  named as (
    select c.*, case when c.scope = 'company' then 'Whole company' else coalesce(nullif(btrim(dep.name), ''), 'No department') end name
      from dcalc c left join hr.departments dep on dep.id = c.dept and dep.tenant_id = p_tenant
  ),
  teams as (select * from named where scope <> 'company'),
  ranked as (
    select t.*, count(*) filter (where l3_rph is not null) over () ranked_n,
           row_number() over (order by l3_rph desc nulls last, name) r_top,
           row_number() over (order by l3_rph asc nulls last, name) r_low
      from teams t
  )
  select jsonb_build_object(
    'as_of', p_asof, 'from', v_first, 'to', v_end - 1, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'months', (select jsonb_agg(m order by m) from mon),
    'company', (select jsonb_build_object(
        'series', (select jsonb_agg(jsonb_build_object('month', f.m, 'headcount', round(f.hc, 1), 'revenue', round(f.rev, 2),
                     'gross_profit', round(f.gp, 2),
                     'rev_per_head', round(f.rph, 2), 'gp_per_head', round(f.gph, 2),
                     'headcount_up_output_down', coalesce(f.bad, false), 'flag', f.flag) order by f.m)
                     from flagged f where f.scope = 'company'),
        'last3_rev_per_head', round(n.l3_rph, 2), 'last3_gp_per_head', round(n.l3_gph, 2), 'prior3_rev_per_head', round(n.p3_rph, 2),
        'change_pct', case when n.l3_rph is not null and n.p3_rph > 0 then round(100 * (n.l3_rph - n.p3_rph) / n.p3_rph, 1) end,
        'headcount_now', round(n.hc_now, 1),
        'flagged', coalesce(n.flag_now, false))
        from named n where n.scope = 'company'),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', n.dept, 'name', n.name, 'has_revenue', n.has_rev, 'headcount_now', round(n.hc_now, 1),
        'series', (select jsonb_agg(jsonb_build_object('month', f.m, 'headcount', round(f.hc, 1), 'revenue', round(f.rev, 2),
                     'gross_profit', round(f.gp, 2),
                     'rev_per_head', round(f.rph, 2), 'gp_per_head', round(f.gph, 2),
                     'headcount_up_output_down', coalesce(f.bad, false), 'flag', f.flag) order by f.m)
                     from flagged f where f.scope = n.scope),
        'last3_rev_per_head', round(n.l3_rph, 2), 'last3_gp_per_head', round(n.l3_gph, 2), 'prior3_rev_per_head', round(n.p3_rph, 2),
        'change_pct', case when n.l3_rph is not null and n.p3_rph > 0 then round(100 * (n.l3_rph - n.p3_rph) / n.p3_rph, 1) end,
        'coverage_pct', case when n.l3_all_hc > 0 then round(100 * n.l3_hc / n.l3_all_hc) end,
        'flagged', coalesce(n.flag_now, false)) order by n.l3_rph desc nulls last, n.name) from ranked n), '[]'::jsonb),
    'best', (select jsonb_build_object('id', dept, 'name', name, 'rev_per_head', round(l3_rph, 2)) from ranked where r_top = 1 and l3_rph is not null and ranked_n >= 2),
    'worst', (select jsonb_build_object('id', dept, 'name', name, 'rev_per_head', round(l3_rph, 2)) from ranked where r_low = 1 and l3_rph is not null and ranked_n >= 2),
    'flagged_months', coalesce((select jsonb_agg(jsonb_build_object('scope', case when f.scope = 'company' then 'company' else 'department' end,
        'id', f.dept, 'name', n.name, 'month', f.m, 'headcount', round(f.hc, 1), 'rev_per_head', round(f.rph, 2)) order by f.m desc, n.name)
        from flagged f join named n on n.scope = f.scope where f.flag), '[]'::jsonb)
  ) into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.revenue_per_employee(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rpe_calc(p_tenant, current_date);
end $$;

-- Monthly (day 2, once the last month is closed): tell the owners when the last closed month completes a flagged run.
create or replace function analytics.rpe_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; d jsonb; g jsonb; n int := 0; v_rows int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct e.tenant_id from hr.employees e
     where exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role = 'owner')
       and exists (select 1 from accounting.journal_entries j where j.tenant_id = e.tenant_id and j.entry_date >= current_date - 150)
  loop
    begin
      g := analytics.rpe_calc(t.tenant_id, current_date);
      for d in select x from jsonb_array_elements(g->'flagged_months') x
                where (x->>'month')::date = date_trunc('month', current_date - interval '1 month')::date loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case when d->>'scope' = 'company' then 'More people, less revenue per person'
                    else 'More people, less revenue per person: ' || (d->>'name') end,
               format('%s: headcount rose and revenue per head fell for the third month running. Now %s heads, %s per head last month.',
                      case when d->>'scope' = 'company' then 'The company' else d->>'name' end, d->>'headcount', d->>'rev_per_head'),
               '/dashboard/analytics/ceo#revenue-per-employee',
               'rpe:' || coalesce(d->>'id', d->>'scope') || ':' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.rpe_calc(uuid, date), analytics.rpe_notify_all() from public, anon, authenticated;
revoke all on function analytics.revenue_per_employee(uuid) from public, anon;
grant execute on function analytics.revenue_per_employee(uuid) to authenticated;

select cron.schedule('revenue-per-employee-monthly', '24 12 2 * *', 'select analytics.rpe_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'revenue-per-employee-monthly');
