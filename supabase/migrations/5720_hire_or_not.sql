-- 5720 Hire-or-Not.
-- For each team (department + role) it sets what overtime and unmet work cost over the last 90 days against the fully
-- loaded cost of one more person, and says: hire, not yet, or overstaffed, with the break-even.
-- Everything is read from what is already there, nothing new is typed in:
--   cost of a hire   hr.pay_lines of approved/paid runs in the last 180 days: pay without overtime + employer contributions +
--                    employer benefits, turned into a month (30.4 days) and averaged per person in the team. No payroll for the
--                    team yet: the team's pay rates (hr.compensation, annual salary / 12 or hourly x hours x 52 / 12), then the
--                    company average. The basis is shown on each team.
--   overtime         hr.overtime_requests approved or paid, hours x multiplier x hr.overtime_hourly_rate (the same rate payroll uses).
--   unmet work       field.jobs in the last 90 days: LATE = finished after, or still open past, the resolve-by / window end /
--                    scheduled end; DECLINED = cancelled with a reason that says we could not staff it (no technician, fully
--                    booked, short staffed, turned away...), customer-side reasons are left out. Lost value = job lines, else
--                    job type labour rate x estimated hours. A job reaches a team through its technician (field.technicians.user_id
--                    = hr.employees.user_id); jobs nobody was assigned to are shared across the teams that have technicians
--                    in proportion to their technicians.
--   overload         people whose weekly hours (attendance or rota, last 28 days) are over 110% of their norm (40, or 25 part time),
--                    the same hours source and norm as the staff load balancer (5620) but read here directly, so 5620 does not
--                    have to be applied.
-- Pressure a month = overtime cost + 50% of the value of declined jobs (lost revenue is not lost margin; the share is the
-- constant c_lost_margin below). Late jobs are not valued, they only count in the verdict rule.
-- Verdict, rules only:
--   hire        pressure is at least the cost of one hire, in at least 2 of the 3 months  (or: pressure is at least half of it,
--               2 of 3 months, 8+ jobs, a quarter or more late, and someone is overloaded)
--   overstaffed 2+ people, hours known for half of them or more and under 70% of norm, no overtime, no late or declined jobs
--   not yet     everything else, with the gap: how much more pressure, or how many more overtime hours a month, would make a hire pay
--   no data     no pay figures to cost a hire
-- Owners and admins (and accountants where HR lets them run payroll), because it shows pay. Read only, no new tables.

-- Internal: all teams as of a day. No access check, so no grants.
create or replace function hr.hire_or_not_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_lost_margin constant numeric := 0.5;      -- share of lost revenue counted as lost margin
  c_month constant numeric := 30.4375;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_out jsonb;
begin
  with emp as (
    select e.id, e.user_id, e.department_id,
           coalesce(nullif(btrim(e.job_title), ''), 'No role set') as role_name,
           coalesce(e.department_id::text, '-') || ':' || lower(coalesce(nullif(btrim(e.job_title), ''), 'No role set')) as tk,
           case when e.employment_type = 'part_time' then 25 else 40 end as norm
      from hr.employees e
     where e.tenant_id = p_tenant and e.start_date <= p_asof and (e.end_date is null or e.end_date > p_asof)
  ),
  -- hours worked per person, last 28 days
  att as (
    select a.employee_id,
           sum(coalesce(a.hours, case when a.check_in is not null and a.check_out is not null
                then greatest(extract(epoch from a.check_out - a.check_in) / 3600 - coalesce(a.break_minutes, 0) / 60.0, 0) end, 0)) h
      from hr.attendance a
     where a.tenant_id = p_tenant and a.work_date between p_asof - 27 and p_asof
     group by a.employee_id
  ),
  rota as (
    select r.employee_id, sum(coalesce(r.hours, 0)) h
      from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between p_asof - 27 and p_asof
     group by r.employee_id
  ),
  wk as (
    select e.tk, e.norm, greatest(coalesce(a.h, 0), coalesce(r.h, 0)) / 4.0 as week_hours,
           (a.h is not null or r.h is not null) as has_hours
      from emp e left join att a on a.employee_id = e.id left join rota r on r.employee_id = e.id
  ),
  wkt as (
    select tk, count(*) filter (where has_hours) as hours_known,
           count(*) filter (where has_hours and week_hours > norm * 1.1) as overloaded,
           avg(week_hours / norm) filter (where has_hours) as util
      from wk group by tk
  ),
  -- overtime, last 90 days, in three 30-day buckets (0 = latest)
  ot_rows as (
    select e.tk, ((p_asof - o.work_date) / 30) as b, o.hours, r.rate,
           o.hours * o.multiplier * coalesce(r.rate, 0) as cost
      from hr.overtime_requests o
      join emp e on e.id = o.employee_id
      cross join lateral (select hr.overtime_hourly_rate(o.employee_id) as rate) r
     where o.tenant_id = p_tenant and o.status in ('approved', 'paid') and o.work_date between p_asof - 89 and p_asof
  ),
  ot_b as (select tk, b, sum(cost) as cost from ot_rows group by tk, b),
  ot_t as (
    select tk, sum(hours) as hours, sum(cost) as cost, coalesce(sum(hours) filter (where rate is null), 0) as unpriced_hours
      from ot_rows group by tk
  ),
  -- jobs, last 90 days
  jr as (
    select j.id, tm.tk, ((p_asof - a.anchor) / 30) as b,
           (d.due is not null and (
              (j.status = 'completed' and j.completed_at > d.due)
              or (j.status in ('new', 'scheduled', 'travelling', 'on_site') and d.due < (p_asof + 1)::timestamptz))) as late,
           (j.status = 'cancelled'
              and j.cancel_reason ~* '(no (one|tech\w*|staff|capacity|availab\w*)|unavailab|fully booked|booked up|short.?staff|too busy|turned (it |the job |them )?(down|away)|declined by (us|the team|staff)|could ?n.?t (staff|cover|fit|attend)|unable to (staff|cover|attend))'
              and j.cancel_reason !~* '(customer|client)') as declined,
           coalesce((select sum(l.quantity * l.unit_price) from field.job_lines l where l.job_id = j.id and l.tenant_id = p_tenant),
                    jt.labour_rate * j.estimated_minutes / 60.0, 0) as val
      from field.jobs j
      left join field.job_types jt on jt.id = j.job_type_id
      left join field.technicians t on t.id = j.technician_id
      left join emp tm on tm.user_id = t.user_id
      cross join lateral (select coalesce(j.resolve_due, j.window_end, j.scheduled_end) as due) d
      cross join lateral (select coalesce(d.due, j.scheduled_start, j.created_at)::date as anchor) a
     where j.tenant_id = p_tenant and a.anchor between p_asof - 89 and p_asof
  ),
  tech_teams as (
    select e.tk, count(*)::numeric as n
      from emp e
     where e.user_id is not null and exists (select 1 from field.technicians t where t.tenant_id = p_tenant and t.user_id = e.user_id)
     group by e.tk
  ),
  tt as (select tk, n / sum(n) over () as share from tech_teams),
  unmet as (
    select jr.tk, jr.b, 1::numeric as jobs_n, jr.late::int::numeric as late_n, jr.declined::int::numeric as declined_n,
           case when jr.declined then jr.val else 0 end::numeric as lost
      from jr where jr.tk is not null
    union all
    select tt.tk, jr.b, tt.share, jr.late::int * tt.share, jr.declined::int * tt.share,
           case when jr.declined then jr.val else 0 end * tt.share
      from jr cross join tt where jr.tk is null
  ),
  unmet_b as (select tk, b, sum(lost) as lost from unmet group by tk, b),
  unmet_t as (select tk, sum(jobs_n) as jobs_n, sum(late_n) as late_n, sum(declined_n) as declined_n, sum(lost) as lost from unmet group by tk),
  unattributed as (
    select count(*) filter (where late) as late_n, count(*) filter (where declined) as declined_n,
           coalesce(sum(val) filter (where declined), 0) as lost
      from jr where tk is null and (select count(*) from tt) = 0
  ),
  -- the cost of one more person, per month
  pay as (
    select e.tk, count(*) as n,
           sum((pl.gross - pl.overtime_amount + pl.employer_contributions + pl.benefit_employer) * c_month
               / greatest(7, r.period_end - r.period_start + 1)) as tot
      from hr.pay_lines pl
      join hr.pay_runs r on r.id = pl.run_id
      join emp e on e.id = pl.employee_id
     where pl.tenant_id = p_tenant and r.status in ('approved', 'paid') and r.period_end between p_asof - 179 and p_asof
     group by e.tk
  ),
  payall as (select sum(tot) / nullif(sum(n), 0) as per_person from pay),
  comp as (
    select e.tk, avg(case when c.pay_type = 'hourly' then c.amount * c.hours_per_week * 52 / 12 else c.amount / 12 end) as m
      from emp e join hr.compensation c on c.employee_id = e.id where c.amount > 0 group by e.tk
  ),
  teams as (
    select e.tk, min(e.department_id::text)::uuid as department_id, min(e.role_name) as role_name, count(*) as headcount
      from emp e group by e.tk
  ),
  cost as (
    select t.tk,
           coalesce(p.tot / nullif(p.n, 0), c.m, pa.per_person) as hire_cost,
           case when p.tot is not null and p.n > 0 then 'team_payroll' when c.m is not null then 'pay_rates' when pa.per_person is not null then 'company_payroll' end as basis
      from teams t left join pay p on p.tk = t.tk left join comp c on c.tk = t.tk cross join payall pa
  ),
  -- how many of the 3 months had pressure of at least half a hire
  months as (
    select co.tk, count(*) filter (where coalesce(ob.cost, 0) + c_lost_margin * coalesce(ub.lost, 0) >= 0.5 * co.hire_cost) as hot
      from cost co
      cross join (values (0), (1), (2)) as m(b)
      left join ot_b ob on ob.tk = co.tk and ob.b = m.b
      left join unmet_b ub on ub.tk = co.tk and ub.b = m.b
     where co.hire_cost > 0
     group by co.tk
  ),
  m as (
    select t.tk, t.department_id, d.name as department, t.role_name, t.headcount,
           co.hire_cost, co.basis,
           coalesce(ot.hours, 0) / 3 as ot_hours_m, coalesce(ot.cost, 0) / 3 as ot_cost_m, coalesce(ot.unpriced_hours, 0) as ot_unpriced,
           coalesce(u.jobs_n, 0) as jobs_n, coalesce(u.late_n, 0) as late_n, coalesce(u.declined_n, 0) as declined_n,
           coalesce(u.lost, 0) / 3 as lost_m,
           coalesce(mo.hot, 0) as hot_months,
           coalesce(w.hours_known, 0) as hours_known, coalesce(w.overloaded, 0) as overloaded, w.util
      from teams t
      join cost co on co.tk = t.tk
      left join hr.departments d on d.id = t.department_id
      left join ot_t ot on ot.tk = t.tk
      left join unmet_t u on u.tk = t.tk
      left join months mo on mo.tk = t.tk
      left join wkt w on w.tk = t.tk
  ),
  v as (
    select m.*, m.ot_cost_m + c_lost_margin * m.lost_m as pressure_m,
           case when m.jobs_n > 0 then m.late_n / m.jobs_n else 0 end as late_share
      from m
  ),
  w as (
    select v.*,
      case
        when v.hire_cost is null or v.hire_cost <= 0 then 'no_data'
        when v.pressure_m >= v.hire_cost and v.hot_months >= 2 then 'hire'
        when v.pressure_m >= 0.5 * v.hire_cost and v.hot_months >= 2 and v.jobs_n >= 8 and v.late_share >= 0.25 and v.overloaded >= 1 then 'hire'
        when v.headcount >= 2 and v.hours_known >= 2 and v.hours_known * 2 >= v.headcount and v.util < 0.7
             and v.ot_hours_m = 0 and v.late_n = 0 and v.declined_n = 0 then 'overstaffed'
        else 'not_yet' end as verdict
      from v
  ),
  x as (
    select w.*,
      -- the cost of one overtime hour here: what it cost, else the loaded hourly cost x 1.5
      case when w.hire_cost is not null and w.hire_cost > 0 then
        case when w.ot_hours_m > 0 and w.ot_cost_m > 0 then w.ot_cost_m / w.ot_hours_m else w.hire_cost / (40 * 52 / 12.0) * 1.5 end end as ot_unit
      from w
  ),
  fmt as (
    select x.*, to_char(round(x.pressure_m), 'FM999,999,999,990') as s_press, to_char(round(x.hire_cost), 'FM999,999,999,990') as s_cost,
           to_char(round(greatest(x.hire_cost - x.pressure_m, 0)), 'FM999,999,999,990') as s_gap,
           to_char(round(x.pressure_m - x.hire_cost), 'FM999,999,999,990') as s_over,
           round(case when x.hire_cost > 0 then 100 * x.pressure_m / x.hire_cost end) as pct
      from x
  )
  select jsonb_build_object(
      'as_of', p_asof, 'currency', v_cur, 'window_days', 90, 'lost_margin_share', c_lost_margin,
      'teams', coalesce(jsonb_agg(jsonb_build_object(
          'key', md5(f.tk), 'department_id', f.department_id, 'department', coalesce(f.department, 'No department'), 'role', f.role_name,
          'headcount', f.headcount, 'verdict', f.verdict,
          'hire_cost_month', round(f.hire_cost, 2), 'cost_basis', f.basis,
          'overtime_hours_month', round(f.ot_hours_m, 1), 'overtime_cost_month', round(f.ot_cost_m, 2), 'overtime_unpriced_hours', round(f.ot_unpriced, 1),
          'jobs', round(f.jobs_n, 1), 'jobs_late', round(f.late_n, 1), 'jobs_declined', round(f.declined_n, 1),
          'lost_work_month', round(f.lost_m, 2), 'pressure_month', round(f.pressure_m, 2), 'pressure_pct', f.pct,
          'months_over_half', f.hot_months, 'overloaded_people', f.overloaded, 'hours_known', f.hours_known,
          'utilisation_pct', round(100 * f.util),
          'breakeven', case when f.verdict in ('hire', 'not_yet') then jsonb_build_object(
              'gap_month', round(greatest(f.hire_cost - f.pressure_m, 0), 2),
              'extra_overtime_hours_month', round(greatest(f.hire_cost - f.pressure_m, 0) / nullif(f.ot_unit, 0), 0),
              'saving_month', round(greatest(f.pressure_m - f.hire_cost, 0), 2)) end,
          'saving_if_fewer_month', case when f.verdict = 'overstaffed' then round(f.hire_cost, 2) end,
          'sentence', case f.verdict
              when 'hire' then 'Overtime and lost work cost about ' || f.s_press || ' ' || v_cur || ' a month, more than one more person (' || f.s_cost
                  || '). A hire would save about ' || f.s_over || ' a month.'
              when 'not_yet' then 'Overtime and lost work cost about ' || f.s_press || ' ' || v_cur || ' a month, ' || coalesce(f.pct::text, '0')
                  || '% of one more person (' || f.s_cost || '). A hire pays once they reach that, about '
                  || to_char(round(greatest(f.hire_cost - f.pressure_m, 0) / nullif(f.ot_unit, 0)), 'FM999,999,990') || ' more overtime hours a month.'
              when 'overstaffed' then 'No overtime and no late or declined jobs, and the team works about ' || round(100 * f.util)
                  || '% of its hours. One fewer person would save about ' || f.s_cost || ' ' || v_cur || ' a month.'
              else 'No pay figures yet to cost one more person.' end
        ) order by case f.verdict when 'hire' then 0 when 'overstaffed' then 1 when 'not_yet' then 2 else 3 end,
                   f.pressure_m desc, f.department, f.role_name), '[]'::jsonb),
      'summary', jsonb_build_object('teams', count(*), 'hire', count(*) filter (where f.verdict = 'hire'),
          'overstaffed', count(*) filter (where f.verdict = 'overstaffed'), 'not_yet', count(*) filter (where f.verdict = 'not_yet'),
          'no_data', count(*) filter (where f.verdict = 'no_data'),
          'unattributed_late_jobs', (select late_n from unattributed), 'unattributed_declined_jobs', (select declined_n from unattributed),
          'unattributed_lost_work', (select round(lost, 2) from unattributed)))
    into v_out
    from fmt f;
  return coalesce(v_out, jsonb_build_object('as_of', p_asof, 'currency', v_cur, 'teams', '[]'::jsonb,
      'summary', jsonb_build_object('teams', 0, 'hire', 0, 'overstaffed', 0, 'not_yet', 0, 'no_data', 0)));
end $$;

-- What the card calls. Pay is shown, so: owners and admins, and accountants where HR lets them run payroll.
create or replace function hr.hire_or_not(p_tenant uuid, p_asof date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  if access.gate(p_tenant, 'payroll.view') = 'deny' then
    raise exception 'Only people who can see payroll can see this' using errcode = '42501';
  end if;
  return hr.hire_or_not_calc(p_tenant, coalesce(p_asof, current_date));
end $$;

-- Daily: tell the owners once a month about each team where a hire now pays.
create or replace function hr.hire_or_not_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; p jsonb; n int := 0; v jsonb; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in select distinct r.tenant_id from hr.pay_runs r
            where r.status in ('approved', 'paid') and r.period_end >= current_date - 180
              and exists (select 1 from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner')
  loop
    begin
      v := hr.hire_or_not_calc(t.tenant_id, current_date);
      for p in select x from jsonb_array_elements(v->'teams') x where x->>'verdict' = 'hire' loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'A hire now pays: ' || (p->>'role') || ' (' || (p->>'department') || ')',
               left(p->>'sentence', 2000), '/dashboard/hr#hire-or-not', 'hireornot:' || (p->>'key') || ':' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.hire_or_not_calc(uuid, date), hr.hire_or_not_notify_all() from public, anon, authenticated;
revoke all on function hr.hire_or_not(uuid, date) from public, anon;
grant execute on function hr.hire_or_not(uuid, date) to authenticated;

select cron.schedule('hire-or-not-daily', '40 6 * * *', 'select hr.hire_or_not_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'hire-or-not-daily');
