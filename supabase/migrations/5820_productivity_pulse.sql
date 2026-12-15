-- 5820 Productivity Pulse.
-- Revenue and gross profit per paid staff hour, by team and month, for the last 12 closed months, with the trend, the best and
-- worst team of the last 3 months, and a warning when a team's revenue per hour fell three months running.
-- Reads what is already there, nothing new is typed in or stored (no new tables):
--   hours    hr.attendance (hours worked; open check-ins are left out), and for days with no attendance row the person's
--            published hr.rota_shifts hours. One figure per person per day, so a day is never counted twice.
--   money    the posted ledger (accounting.journal_lines): revenue accounts, and cost of sales = expense accounts with code 5xxx,
--            the same split the True Margin Map (5342) uses. Closing entries are left out.
--   teams    hr.employees.department_id. A team's money comes from the cost centres its people are assigned to
--            (hr.employees.cost_center_id): a cost centre's revenue and gross profit are shared between the departments
--            working on it in proportion to their hours. People with no cost centre have no money to match, so their hours
--            are counted in "hours" but left out of the per-hour figure. A team whose cost centres never book revenue is
--            shown with hours only and is not ranked.
--   company  all revenue (tagged to a cost centre or not) over all hours, always shown.
-- Not a duplicate of the Staff Load Balancer (5620), which scores each person's workload; this one measures what the hours earn.
-- Months with fewer than 20 hours, or a 3-month window with fewer than 60, show no per-hour figure rather than a wild one.
-- Decline warning: revenue per hour lower each month for 3 months in a row (4 months of figures) and 10% or more down overall.
-- Rules, no AI. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function hr.pp_calc(p_tenant uuid, p_asof date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_end date := date_trunc('month', p_asof)::date;                       -- first day of the current month (not included)
  v_first date := (date_trunc('month', p_asof) - interval '12 months')::date;
  v_win date := (date_trunc('month', p_asof) - interval '3 months')::date;
  v_prior date := (date_trunc('month', p_asof) - interval '6 months')::date;
  v_min_month constant numeric := 20;
  v_min_window constant numeric := 60;
  v_out jsonb;
begin
  with mon as (
    select g::date m from generate_series(v_first, v_end - interval '1 month', interval '1 month') g
  ),
  att as (
    select a.employee_id, a.work_date d, sum(a.hours) h from hr.attendance a
     where a.tenant_id = p_tenant and a.work_date >= v_first and a.work_date < v_end and a.hours is not null
     group by 1, 2
  ),
  rota as (
    select r.employee_id, r.shift_date d, sum(r.hours) h from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.published
       and r.shift_date >= v_first and r.shift_date < v_end
     group by 1, 2
  ),
  days as (
    select coalesce(a.employee_id, r.employee_id) emp, coalesce(a.d, r.d) d, coalesce(a.h, r.h) h
      from att a full join rota r on r.employee_id = a.employee_id and r.d = a.d
  ),
  hm as (select emp, date_trunc('month', d)::date m, sum(greatest(h, 0)) h from days group by 1, 2),
  eh as (   -- hours per department / cost centre / month
    select e.department_id dept, e.cost_center_id cc, hm.m, sum(hm.h) h
      from hm join hr.employees e on e.id = hm.emp and e.tenant_id = p_tenant group by 1, 2, 3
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
  cch as (select cc, m, sum(h) h from eh where cc is not null group by 1, 2),
  alloc as (   -- each cost centre's money shared between its departments by hours
    select eh.dept, eh.m, sum(eh.h) linked_h,
           sum(coalesce(l.rev, 0) * eh.h / c.h) rev,
           sum((coalesce(l.rev, 0) - coalesce(l.cos, 0)) * eh.h / c.h) gp
      from eh join cch c on c.cc = eh.cc and c.m = eh.m and c.h > 0
      left join ledger l on l.cc = eh.cc and l.m = eh.m
     where eh.cc is not null group by 1, 2
  ),
  dh as (select dept, m, sum(h) h from eh group by 1, 2),
  depts as (select dept from dh group by 1),
  dm as (
    select d.dept, mon.m, coalesce(dh.h, 0) hours, coalesce(a.linked_h, 0) linked_h,
           coalesce(a.rev, 0) rev, coalesce(a.gp, 0) gp
      from depts d cross join mon
      left join dh on dh.dept is not distinct from d.dept and dh.m = mon.m
      left join alloc a on a.dept is not distinct from d.dept and a.m = mon.m
  ),
  dstat as (
    select dm.dept, sum(rev) rev_12, sum(hours) hours_12, (sum(rev) > 0) has_rev,
           sum(rev) filter (where m >= v_win) l3_rev, sum(gp) filter (where m >= v_win) l3_gp,
           sum(linked_h) filter (where m >= v_win) l3_h, sum(hours) filter (where m >= v_win) l3_hours,
           sum(rev) filter (where m >= v_prior and m < v_win) p3_rev, sum(linked_h) filter (where m >= v_prior and m < v_win) p3_h,
           array_agg(case when linked_h >= v_min_month and rev > 0 then rev / linked_h end order by m) rph
      from dm group by dm.dept
  ),
  dcalc as (
    select s.*,
           case when has_rev and l3_h >= v_min_window then l3_rev / l3_h end l3_rph,
           case when has_rev and l3_h >= v_min_window then l3_gp / l3_h end l3_gph,
           case when has_rev and p3_h >= v_min_window then p3_rev / p3_h end p3_rph,
           (rph[9] is not null and rph[10] is not null and rph[11] is not null and rph[12] is not null
              and rph[10] < rph[9] and rph[11] < rph[10] and rph[12] < rph[11] and rph[12] <= rph[9] * 0.9) declining
      from dstat s
  ),
  named as (
    select c.*, coalesce(nullif(btrim(dep.name), ''), 'No department') name
      from dcalc c left join hr.departments dep on dep.id = c.dept and dep.tenant_id = p_tenant
  ),
  ranked as (
    select n.*, count(*) filter (where l3_rph is not null) over () ranked_n,
           row_number() over (order by l3_rph desc nulls last, name) r_top,
           row_number() over (order by l3_rph asc nulls last, name) r_low
      from named n
  ),
  co as (
    select mon.m, coalesce((select sum(h) from hm where hm.m = mon.m), 0) hours,
           coalesce((select sum(rev) from ledger l where l.m = mon.m), 0) rev,
           coalesce((select sum(rev - cos) from ledger l where l.m = mon.m), 0) gp
      from mon
  ),
  cost as (
    select array_agg(case when hours >= v_min_month and rev > 0 then rev / hours end order by m) rph,
           sum(hours) filter (where m >= v_win) l3_h, sum(rev) filter (where m >= v_win) l3_rev, sum(gp) filter (where m >= v_win) l3_gp,
           sum(hours) filter (where m >= v_prior and m < v_win) p3_h, sum(rev) filter (where m >= v_prior and m < v_win) p3_rev
      from co
  )
  select jsonb_build_object(
    'as_of', p_asof, 'from', v_first, 'to', v_end - 1, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'months', (select jsonb_agg(m order by m) from mon),
    'company', jsonb_build_object(
        'series', (select jsonb_agg(jsonb_build_object('month', m, 'hours', round(hours, 1), 'revenue', round(rev, 2), 'gross_profit', round(gp, 2),
                     'rev_per_hour', case when hours >= v_min_month and rev > 0 then round(rev / hours, 2) end,
                     'gp_per_hour', case when hours >= v_min_month and rev > 0 then round(gp / hours, 2) end) order by m) from co),
        'last3_rev_per_hour', (select case when l3_h >= v_min_window and l3_rev > 0 then round(l3_rev / l3_h, 2) end from cost),
        'last3_gp_per_hour', (select case when l3_h >= v_min_window and l3_rev > 0 then round(l3_gp / l3_h, 2) end from cost),
        'prior3_rev_per_hour', (select case when p3_h >= v_min_window and p3_rev > 0 then round(p3_rev / p3_h, 2) end from cost),
        'declining', (select rph[9] is not null and rph[10] is not null and rph[11] is not null and rph[12] is not null
                        and rph[10] < rph[9] and rph[11] < rph[10] and rph[12] < rph[11] and rph[12] <= rph[9] * 0.9 from cost)),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', n.dept, 'name', n.name, 'has_revenue', n.has_rev, 'hours_12m', round(n.hours_12, 1),
        'series', (select jsonb_agg(jsonb_build_object('month', x.m, 'hours', round(x.hours, 1), 'revenue', round(x.rev, 2),
                     'gross_profit', round(x.gp, 2),
                     'rev_per_hour', case when x.linked_h >= v_min_month and x.rev > 0 then round(x.rev / x.linked_h, 2) end,
                     'gp_per_hour', case when x.linked_h >= v_min_month and x.rev > 0 then round(x.gp / x.linked_h, 2) end) order by x.m)
                     from dm x where x.dept is not distinct from n.dept),
        'last3_rev_per_hour', round(n.l3_rph, 2), 'last3_gp_per_hour', round(n.l3_gph, 2), 'prior3_rev_per_hour', round(n.p3_rph, 2),
        'change_pct', case when n.l3_rph is not null and n.p3_rph > 0 then round(100 * (n.l3_rph - n.p3_rph) / n.p3_rph, 1) end,
        'coverage_pct', case when n.l3_hours > 0 then round(100 * n.l3_h / n.l3_hours) end,
        'declining', n.declining) order by n.l3_rph desc nulls last, n.name) from ranked n), '[]'::jsonb),
    'best', (select jsonb_build_object('id', dept, 'name', name, 'rev_per_hour', round(l3_rph, 2)) from ranked where r_top = 1 and l3_rph is not null and ranked_n >= 2),
    'worst', (select jsonb_build_object('id', dept, 'name', name, 'rev_per_hour', round(l3_rph, 2)) from ranked where r_low = 1 and l3_rph is not null and ranked_n >= 2),
    'declining', coalesce((select jsonb_agg(jsonb_build_object('id', dept, 'name', name,
        'from_rev_per_hour', round(rph[9], 2), 'to_rev_per_hour', round(rph[12], 2),
        'drop_pct', round(100 * (rph[9] - rph[12]) / rph[9], 1)) order by name) from ranked where declining), '[]'::jsonb)
  ) into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function hr.productivity_pulse(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return hr.pp_calc(p_tenant, current_date);
end $$;

-- Monthly (day 2, once the last month is closed): tell the owners about each team whose revenue per hour fell 3 months running.
create or replace function hr.productivity_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; d jsonb; g jsonb; n int := 0; v_rows int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct e.tenant_id from hr.employees e
     where exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role = 'owner')
       and exists (select 1 from hr.attendance a where a.tenant_id = e.tenant_id and a.work_date >= current_date - 150)
  loop
    begin
      g := hr.pp_calc(t.tenant_id, current_date);
      for d in select x from jsonb_array_elements(g->'declining') x loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Output per hour falling: ' || (d->>'name'),
               format('Revenue per staff hour in %s fell three months in a row, from %s to %s (down %s%%).',
                      d->>'name', d->>'from_rev_per_hour', d->>'to_rev_per_hour', d->>'drop_pct'),
               '/dashboard/analytics/ceo#productivity', 'productivity:' || coalesce(d->>'id', 'none') || ':' || v_key, 'insights'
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

revoke all on function hr.pp_calc(uuid, date), hr.productivity_notify_all() from public, anon, authenticated;
revoke all on function hr.productivity_pulse(uuid) from public, anon;
grant execute on function hr.productivity_pulse(uuid) to authenticated;

select cron.schedule('productivity-pulse-monthly', '34 7 2 * *', 'select hr.productivity_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'productivity-pulse-monthly');
