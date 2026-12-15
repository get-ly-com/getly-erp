-- 6230 Overtime Cost Watch.
-- Overtime pay by team (department) and week for the last 8 full weeks, set against what one more person would cost at the
-- team's own average pay, plus the people who worked over the legal weekly limit. Reads what is already there, no new tables:
--   overtime pay  a week that falls inside an approved or paid pay run (the run that contains the week's Thursday) uses that run's
--                 hr.pay_lines.overtime_amount and overtime_hours, spread evenly over the days of the run period (a 31-day monthly run
--                 gives each week 7/31 of its overtime). A week no approved run covers yet is estimated from the clock:
--                 hours over the person's norm (40, or 25 part time; contractors left out) from hr.attendance (check-in/out, minus
--                 break; open check-ins are left out), or the published hr.rota_shifts hours on days with no attendance row, times the
--                 person's hourly rate (hr.overtime_hourly_rate, the rate payroll uses) times the weekday multiplier from the
--                 overtime settings (hr.overtime_cfg). Where approved or paid hr.overtime_requests are bigger than that estimate
--                 (hours x their own multiplier x rate) the requests are used. Each week says whether it is payroll or an estimate.
--   one hire      average monthly cost per person in the team over the last 180 days of approved/paid runs: pay without overtime +
--                 employer contributions + employer benefits (30.4-day month). Team has no payroll: its pay rates in hr.compensation,
--                 then the company average. The basis is shown. (Same costing as Hire-or-Not 5720, read here directly so 5720 does
--                 not have to be applied; 5720 judges overtime plus declined jobs over 90 days per department and role and gives a
--                 hire verdict, this one shows the overtime pay week by week and the legal limits.)
--   legal limit   weekly hours limit: accounting.country_packs.pack #> '{payroll,overtime,weekly_hours_cap}' for the company's home
--                 country where a pack carries it, else the named default c_default_weekly_cap (48 hours a week, the EU Working Time
--                 Directive average, also the overtime module's own default). An optional '{payroll,overtime,monthly_overtime_cap}'
--                 (overtime hours in 4 weeks) is checked only when a pack carries it. No pack carries either today, so the default
--                 applies and the card says so. The limit is the legal ceiling: the company's own lower limit in Overtime settings
--                 is not used here (the Overtime screen already warns on that one).
-- Weekly hours per person = clock hours (attendance, or published rota on days without attendance). Rules, no AI.
-- Verdict per team, last 4 weeks:
--   hire_cheaper  overtime pay in 3 or more of the 4 weeks was at least a week's cost of one more person
--   watch         average weekly overtime pay is at least half of a week's cost of one more person
--   ok            less than that      no_data  no pay figures to cost a hire
-- Teams with no overtime at all in the 8 weeks are left out of the list and counted. Owners and admins (and accountants where
-- HR lets them run payroll), because it shows pay. Read only.

-- Internal: the whole picture as of a day. No access check, so no grants.
create or replace function hr.ow_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_default_weekly_cap constant numeric := 48;   -- named default for the legal weekly hours limit
  c_month constant numeric := 30.4375;
  c_weeks constant int := 8;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_this date := date_trunc('week', p_asof)::date;       -- Monday of the week in progress (not counted)
  v_first date := date_trunc('week', p_asof)::date - 7 * c_weeks;
  v_mult numeric := (hr.overtime_cfg(p_tenant)).weekday_multiplier;
  v_country text; v_pack jsonb; v_wcap numeric; v_mcap numeric; v_src text;
  v_out jsonb;
begin
  select tc.country into v_country from core.tenant_countries tc where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1;
  select cp.pack #> '{payroll,overtime}' into v_pack from accounting.country_packs cp where cp.country = v_country;
  v_wcap := case when jsonb_typeof(v_pack->'weekly_hours_cap') = 'number' and (v_pack->>'weekly_hours_cap')::numeric > 0
                 then (v_pack->>'weekly_hours_cap')::numeric end;
  v_mcap := case when jsonb_typeof(v_pack->'monthly_overtime_cap') = 'number' and (v_pack->>'monthly_overtime_cap')::numeric > 0
                 then (v_pack->>'monthly_overtime_cap')::numeric end;
  v_src := case when v_wcap is not null then 'country_pack' else 'default' end;
  v_wcap := coalesce(v_wcap, c_default_weekly_cap);

  with wk as (
    select (v_first + 7 * g)::date as ws from generate_series(0, c_weeks - 1) g
  ),
  emp as (
    select e.id, e.department_id, coalesce(e.department_id::text, '-') as dk,
           btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) as name, e.end_date,
           case when e.employment_type = 'part_time' then 25 else coalesce(c.hours_per_week, 40) end as norm,
           hr.overtime_hourly_rate(e.id) as rate
      from hr.employees e left join hr.compensation c on c.employee_id = e.id
     where e.tenant_id = p_tenant and e.employment_type <> 'contractor'
       and e.start_date < v_this and (e.end_date is null or e.end_date >= v_first)
  ),
  att as (
    select x.employee_id, x.work_date as d, sum(x.h) as h
      from (select a.employee_id, a.work_date,
                   coalesce(a.hours, case when a.check_in is not null and a.check_out is not null
                     then greatest(extract(epoch from a.check_out - a.check_in) / 3600 - coalesce(a.break_minutes, 0) / 60.0, 0) end) as h
              from hr.attendance a
             where a.tenant_id = p_tenant and a.work_date >= v_first and a.work_date < v_this) x
     where x.h is not null group by 1, 2
  ),
  rota as (
    select r.employee_id, r.shift_date as d, sum(r.hours) as h from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.published
       and r.shift_date >= v_first and r.shift_date < v_this
     group by 1, 2
  ),
  days as (
    select coalesce(a.employee_id, r.employee_id) as emp, coalesce(a.d, r.d) as d, coalesce(a.h, r.h) as h
      from att a full join rota r on r.employee_id = a.employee_id and r.d = a.d
  ),
  pw as (select d.emp, date_trunc('week', d.d)::date as ws, sum(greatest(d.h, 0)) as h from days d group by 1, 2),
  pay as (
    select pl.employee_id as emp, w.ws,
           sum(pl.overtime_amount * 7 / greatest(7, r.period_end - r.period_start + 1)) as amt,
           sum(pl.overtime_hours * 7 / greatest(7, r.period_end - r.period_start + 1)) as hrs
      from hr.pay_lines pl
      join hr.pay_runs r on r.id = pl.run_id
      join wk w on (w.ws + 3) between r.period_start and r.period_end
     where pl.tenant_id = p_tenant and r.tenant_id = p_tenant and r.status in ('approved', 'paid')
     group by 1, 2
  ),
  req as (
    select o.employee_id as emp, date_trunc('week', o.work_date)::date as ws, sum(o.hours) as hrs, sum(o.hours * o.multiplier) as mh
      from hr.overtime_requests o
     where o.tenant_id = p_tenant and o.status in ('approved', 'paid') and o.work_date >= v_first and o.work_date < v_this
     group by 1, 2
  ),
  keys as (select emp, ws from pw union select emp, ws from pay union select emp, ws from req),
  y as (
    select e.id as emp, e.name, e.dk, k.ws, coalesce(pw.h, 0) as hours,
           (pay.amt is not null) as paid,
           case when pay.amt is not null then coalesce(pay.hrs, 0)
                else greatest(greatest(coalesce(pw.h, 0) - e.norm, 0), coalesce(req.hrs, 0)) end as ot_hours,
           case when pay.amt is not null then pay.amt
                when e.rate is null then 0
                else greatest(greatest(coalesce(pw.h, 0) - e.norm, 0) * e.rate * v_mult, coalesce(req.mh, 0) * e.rate) end as ot_cost,
           (pay.amt is null and e.rate is null) as unpriced
      from keys k
      join emp e on e.id = k.emp
      left join pw on pw.emp = k.emp and pw.ws = k.ws
      left join pay on pay.emp = k.emp and pay.ws = k.ws
      left join req on req.emp = k.emp and req.ws = k.ws
  ),
  tw as (
    select dk, ws, sum(ot_cost) as cost, sum(ot_hours) as hours, count(*) filter (where ot_hours > 0) as people,
           bool_or(not paid and ot_hours > 0) as has_estimate,
           coalesce(sum(ot_hours) filter (where unpriced), 0) as unpriced_hours
      from y group by dk, ws
  ),
  teams as (
    select e.dk, min(e.department_id::text)::uuid as department_id,
           count(*) filter (where e.end_date is null or e.end_date >= v_this) as headcount
      from emp e group by e.dk
  ),
  -- the cost of one more person, per month
  payc as (
    select coalesce(e.department_id::text, '-') as dk, count(*) as n,
           sum((pl.gross - pl.overtime_amount + pl.employer_contributions + pl.benefit_employer) * c_month
               / greatest(7, r.period_end - r.period_start + 1)) as tot
      from hr.pay_lines pl
      join hr.pay_runs r on r.id = pl.run_id
      join hr.employees e on e.id = pl.employee_id
     where pl.tenant_id = p_tenant and r.status in ('approved', 'paid') and r.period_end between p_asof - 179 and p_asof
       and e.employment_type <> 'contractor'
     group by 1
  ),
  payall as (select sum(tot) / nullif(sum(n), 0) as per_person from payc),
  compc as (
    select coalesce(e.department_id::text, '-') as dk,
           avg(case when c.pay_type = 'hourly' then c.amount * c.hours_per_week * 52 / 12 else c.amount / 12 end) as m
      from hr.employees e join hr.compensation c on c.employee_id = e.id
     where e.tenant_id = p_tenant and c.amount > 0 and e.employment_type <> 'contractor' and (e.end_date is null or e.end_date >= v_this)
     group by 1
  ),
  cost as (
    select t.dk, coalesce(p.tot / nullif(p.n, 0), c.m, pa.per_person) as hire_cost,
           case when p.tot is not null and p.n > 0 then 'team_payroll' when c.m is not null then 'pay_rates'
                when pa.per_person is not null then 'company_payroll' end as basis
      from teams t left join payc p on p.dk = t.dk left join compc c on c.dk = t.dk cross join payall pa
  ),
  tm as (
    select t.dk, t.department_id, t.headcount, co.hire_cost, co.basis,
           sum(coalesce(tw.cost, 0)) as all_cost,
           sum(coalesce(tw.cost, 0)) filter (where w.ws >= v_this - 28) as l4_cost,
           sum(coalesce(tw.hours, 0)) filter (where w.ws >= v_this - 28) as l4_hours,
           max(coalesce(tw.people, 0)) filter (where w.ws >= v_this - 28) as l4_people_max,
           count(*) filter (where w.ws >= v_this - 28 and co.hire_cost > 0 and coalesce(tw.cost, 0) >= co.hire_cost * 7 / c_month) as weeks_over,
           coalesce(sum(tw.unpriced_hours), 0) as unpriced_hours,
           bool_or(coalesce(tw.has_estimate, false) and w.ws >= v_this - 28) as has_estimate,
           jsonb_agg(jsonb_build_object('week_start', w.ws, 'cost', round(coalesce(tw.cost, 0), 2), 'hours', round(coalesce(tw.hours, 0), 1),
                                        'people', coalesce(tw.people, 0), 'estimated', coalesce(tw.has_estimate, false)) order by w.ws) as weeks
      from teams t cross join wk w
      join cost co on co.dk = t.dk
      left join tw on tw.dk = t.dk and tw.ws = w.ws
     group by t.dk, t.department_id, t.headcount, co.hire_cost, co.basis
  ),
  tv as (
    select tm.*, d.name as department,
           coalesce(tm.l4_cost, 0) / 4 as avg_week, coalesce(tm.l4_cost, 0) / 4 * c_month / 7 as month_equiv,
           case when tm.hire_cost > 0 then tm.hire_cost * 7 / c_month end as hire_week,
           case when tm.hire_cost is null or tm.hire_cost <= 0 then 'no_data'
                when tm.weeks_over >= 3 then 'hire_cheaper'
                when coalesce(tm.l4_cost, 0) / 4 >= 0.5 * tm.hire_cost * 7 / c_month then 'watch'
                else 'ok' end as verdict
      from tm left join hr.departments d on d.id = tm.department_id
     where tm.all_cost > 0 or exists (select 1 from tw where tw.dk = tm.dk and tw.hours > 0)
  ),
  tf as (
    select tv.*, to_char(round(tv.avg_week), 'FM999,999,999,990') as s_week, to_char(round(tv.month_equiv), 'FM999,999,999,990') as s_month,
           to_char(round(tv.hire_cost), 'FM999,999,999,990') as s_hire,
           round(case when tv.hire_cost > 0 then 100 * tv.month_equiv / tv.hire_cost end) as pct
      from tv
  ),
  pc as (   -- people over the legal limits in the last 4 weeks
    select y.emp, y.name, y.dk,
           count(*) filter (where y.hours > v_wcap) as weeks_over,
           max(y.hours) as max_hours,
           max(y.ws) filter (where y.hours > v_wcap) as latest_week,
           sum(y.ot_hours) as ot_hours_4w
      from y where y.ws >= v_this - 28 group by y.emp, y.name, y.dk
  ),
  pf as (
    select pc.*, d.name as department,
           (v_mcap is not null and pc.ot_hours_4w > v_mcap) as over_month
      from pc left join hr.departments d on d.id::text = pc.dk
     where pc.weeks_over > 0 or (v_mcap is not null and pc.ot_hours_4w > v_mcap)
  )
  select jsonb_build_object(
      'as_of', p_asof, 'currency', v_cur, 'weeks_shown', c_weeks, 'multiplier', v_mult,
      'week_starts', (select jsonb_agg(ws order by ws) from wk),
      'cap', jsonb_build_object('weekly_hours', v_wcap, 'monthly_overtime_hours', v_mcap, 'source', v_src, 'country', v_country),
      'teams', (select coalesce(jsonb_agg(jsonb_build_object(
            'key', md5(f.dk), 'department_id', f.department_id, 'department', coalesce(f.department, 'No department'),
            'headcount', f.headcount, 'verdict', f.verdict, 'weeks', f.weeks,
            'last4_cost', round(coalesce(f.l4_cost, 0), 2), 'last4_hours', round(coalesce(f.l4_hours, 0), 1),
            'avg_week_cost', round(f.avg_week, 2), 'month_equivalent', round(f.month_equiv, 2),
            'hire_cost_month', round(f.hire_cost, 2), 'hire_cost_week', round(f.hire_week, 2), 'cost_basis', f.basis,
            'weeks_over_hire', f.weeks_over, 'pct_of_hire', f.pct, 'unpriced_hours', round(f.unpriced_hours, 1),
            'estimated', coalesce(f.has_estimate, false),
            'sentence', case f.verdict
                when 'hire_cheaper' then 'Overtime cost about ' || f.s_week || ' ' || v_cur || ' a week over the last 4 weeks (' || f.s_month
                    || ' a month), more than one more person at the team''s average pay (' || f.s_hire || ' a month) in ' || f.weeks_over || ' of the 4 weeks.'
                when 'watch' then 'Overtime cost about ' || f.s_week || ' ' || v_cur || ' a week over the last 4 weeks (' || f.s_month
                    || ' a month), ' || coalesce(f.pct::text, '0') || '% of one more person at the team''s average pay (' || f.s_hire || ' a month).'
                when 'ok' then 'Overtime cost about ' || f.s_week || ' ' || v_cur || ' a week, ' || coalesce(f.pct::text, '0')
                    || '% of one more person (' || f.s_hire || ' a month).'
                else 'Overtime cost about ' || f.s_week || ' ' || v_cur || ' a week. No pay figures yet to cost one more person.' end
          ) order by case f.verdict when 'hire_cheaper' then 0 when 'watch' then 1 when 'ok' then 2 else 3 end, f.l4_cost desc nulls last, f.department), '[]'::jsonb)
          from tf f),
      'over_cap', (select coalesce(jsonb_agg(jsonb_build_object(
            'employee_id', p.emp, 'name', p.name, 'department', coalesce(p.department, 'No department'),
            'weeks_over', p.weeks_over, 'max_week_hours', round(p.max_hours, 1), 'latest_week', p.latest_week,
            'overtime_hours_4w', round(p.ot_hours_4w, 1), 'over_monthly_cap', p.over_month
          ) order by p.weeks_over desc, p.max_hours desc, p.name), '[]'::jsonb) from pf p),
      'summary', jsonb_build_object(
          'teams_with_overtime', (select count(*) from tv),
          'hire_cheaper', (select count(*) from tv where verdict = 'hire_cheaper'),
          'watch', (select count(*) from tv where verdict = 'watch'),
          'last4_cost', (select round(coalesce(sum(l4_cost), 0), 2) from tv),
          'people_over_cap', (select count(*) from pf),
          'people_over_cap_repeat', (select count(*) from pf where weeks_over >= 2)))
    into v_out;
  return v_out;
end $$;

-- What the card calls. Pay is shown, so: owners and admins, and accountants where HR lets them run payroll.
create or replace function hr.overtime_watch(p_tenant uuid, p_asof date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  if access.gate(p_tenant, 'payroll.view') = 'deny' then
    raise exception 'Only people who can see payroll can see this' using errcode = '42501';
  end if;
  return hr.ow_calc(p_tenant, coalesce(p_asof, current_date));
end $$;

-- Weekly (Monday): tell the owners once a week about each team where a hire is cheaper than the overtime, and once about people
-- who worked over the legal weekly limit more than one week in the last four.
create or replace function hr.overtime_watch_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; p jsonb; v jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW'); v_rep int;
begin
  for t in select distinct a.tenant_id from hr.attendance a
            where a.work_date >= current_date - 14
              and exists (select 1 from public.tenant_members m where m.tenant_id = a.tenant_id and m.role = 'owner')
  loop
    begin
      v := hr.ow_calc(t.tenant_id, current_date);
      for p in select x from jsonb_array_elements(v->'teams') x where x->>'verdict' = 'hire_cheaper' loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Overtime costs more than a hire: ' || (p->>'department'),
               left(p->>'sentence', 2000), '/dashboard/hr#overtime-watch', 'overtimewatch:team:' || (p->>'key') || ':' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
      v_rep := (v->'summary'->>'people_over_cap_repeat')::int;
      if v_rep > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_rep || case when v_rep = 1 then ' person' else ' people' end || ' over the weekly hours limit',
               v_rep || case when v_rep = 1 then ' person worked' else ' people worked' end || ' more than ' || (v->'cap'->>'weekly_hours')
                 || ' hours a week in at least 2 of the last 4 weeks.',
               '/dashboard/hr#overtime-watch', 'overtimewatch:cap:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.ow_calc(uuid, date), hr.overtime_watch_notify_all() from public, anon, authenticated;
revoke all on function hr.overtime_watch(uuid, date) from public, anon;
grant execute on function hr.overtime_watch(uuid, date) to authenticated;

select cron.schedule('overtime-watch-weekly', '36 9 * * 1', 'select hr.overtime_watch_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'overtime-watch-weekly');
