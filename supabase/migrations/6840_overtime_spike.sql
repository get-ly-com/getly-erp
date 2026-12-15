-- 6840 Overtime Spike.
-- Staff and departments whose overtime in the last 4 full weeks jumped well above their OWN normal (the 12 weeks before),
-- and what the jump cost. Overtime Cost Watch (6230) asks "is a team's overtime dearer than one more hire, and who is over the
-- legal hours limit"; Staff Load (5620) scores burnout; Payroll Change Bridge (6540) explains one pay run against the last.
-- None of them compares a person's overtime with that person's own history, which is what this does.
--
-- Weekly overtime per person is read the same way as 6230 (so both cards agree), from what is already there, no new tables:
--   payroll   a week inside an approved or paid pay run (the run holding the week's Thursday) uses that run's
--             hr.pay_lines.overtime_amount / overtime_hours, spread evenly over the run period (7 / days in the period).
--   estimate  a week no approved run covers: hours over the person's norm (40, 25 part time, or hr.compensation.hours_per_week)
--             from hr.attendance (hours, or check-in/out minus break), or published hr.rota_shifts on days with no attendance,
--             costed at hr.overtime_hourly_rate x the weekday multiplier (hr.overtime_cfg); approved or paid
--             hr.overtime_requests are used where they are bigger (hours x their own multiplier x rate).
-- Contractors are left out (no overtime pay). Rules, no AI:
--   normal    average weekly overtime hours over the 12 weeks before the last 4 (only the weeks the person was employed;
--             people with fewer than c_min_base_weeks weeks of history are left out and counted as too new).
--   spike     last-4-week average >= c_min_recent hours a week, AND >= c_ratio x normal, AND at least c_min_extra hours a
--             week above normal. Normal of 0 counts (overtime that started from nothing).
--   cost      (last-4-week average weekly overtime cost - normal weekly cost) x 4 = the extra paid over the last 4 weeks.
-- Departments use the same rule on the team's summed overtime. Read only. Pay is shown, so payroll people only
-- (hr.require_payroll + payroll.view gate), like 6230.

-- Internal: the whole picture as of a day. No access check, so no grants.
create or replace function hr.ot6840_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_recent_weeks constant int := 4;
  c_base_weeks constant int := 12;
  c_min_base_weeks constant int := 6;      -- history needed before a person's normal means anything
  c_ratio constant numeric := 2;           -- recent must be at least double the normal
  c_min_recent constant numeric := 4;      -- hours a week; below this a "jump" is noise
  c_min_extra constant numeric := 3;       -- hours a week above normal
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_this date := date_trunc('week', p_asof)::date;                    -- week in progress, not counted
  v_split date := v_this - 7 * c_recent_weeks;                        -- first recent week
  v_first date := v_split - 7 * c_base_weeks;                         -- first baseline week
  v_mult numeric := coalesce((hr.overtime_cfg(p_tenant)).weekday_multiplier, 1.5);
  v_out jsonb;
begin
  with wk as (select (v_first + 7 * g)::date ws from generate_series(0, c_recent_weeks + c_base_weeks - 1) g),
  emp as (
    select e.id, coalesce(e.department_id::text, '-') dk, e.department_id,
           btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) name, e.job_title,
           case when e.employment_type = 'part_time' then 25 else coalesce(c.hours_per_week, 40) end norm,
           hr.overtime_hourly_rate(e.id) rate,
           greatest(v_first, date_trunc('week', e.start_date)::date) emp_from
      from hr.employees e left join hr.compensation c on c.employee_id = e.id
     where e.tenant_id = p_tenant and coalesce(e.employment_type, '') <> 'contractor'
       and e.start_date < v_this and (e.end_date is null or e.end_date >= v_split)
  ),
  att as (
    select x.employee_id, x.work_date d, sum(x.h) h
      from (select a.employee_id, a.work_date,
                   coalesce(a.hours, case when a.check_in is not null and a.check_out is not null
                     then greatest(extract(epoch from a.check_out - a.check_in) / 3600 - coalesce(a.break_minutes, 0) / 60.0, 0) end) h
              from hr.attendance a
             where a.tenant_id = p_tenant and a.work_date >= v_first and a.work_date < v_this) x
     where x.h is not null group by 1, 2
  ),
  rota as (
    select r.employee_id, r.shift_date d, sum(r.hours) h from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.published
       and r.shift_date >= v_first and r.shift_date < v_this
     group by 1, 2
  ),
  pw as (
    select coalesce(a.employee_id, r.employee_id) emp, date_trunc('week', coalesce(a.d, r.d))::date ws,
           sum(greatest(coalesce(a.h, r.h), 0)) h
      from att a full join rota r on r.employee_id = a.employee_id and r.d = a.d group by 1, 2
  ),
  pay as (
    select pl.employee_id emp, w.ws,
           sum(coalesce(pl.overtime_amount, 0) * 7 / greatest(7, r.period_end - r.period_start + 1)) amt,
           sum(coalesce(pl.overtime_hours, 0) * 7 / greatest(7, r.period_end - r.period_start + 1)) hrs
      from hr.pay_lines pl
      join hr.pay_runs r on r.id = pl.run_id
      join wk w on (w.ws + 3) between r.period_start and r.period_end
     where pl.tenant_id = p_tenant and r.tenant_id = p_tenant and r.status in ('approved', 'paid')
     group by 1, 2
  ),
  req as (
    select o.employee_id emp, date_trunc('week', o.work_date)::date ws, sum(o.hours) hrs, sum(o.hours * coalesce(o.multiplier, v_mult)) mh
      from hr.overtime_requests o
     where o.tenant_id = p_tenant and o.status in ('approved', 'paid') and o.work_date >= v_first and o.work_date < v_this
     group by 1, 2
  ),
  keys as (select emp, ws from pw union select emp, ws from pay union select emp, ws from req),
  y as (
    select e.id emp, k.ws,
           case when pay.amt is not null then coalesce(pay.hrs, 0)
                else greatest(greatest(coalesce(pw.h, 0) - e.norm, 0), coalesce(req.hrs, 0)) end ot_h,
           case when pay.amt is not null then pay.amt
                when e.rate is null then 0
                else greatest(greatest(coalesce(pw.h, 0) - e.norm, 0) * e.rate * v_mult, coalesce(req.mh, 0) * e.rate) end ot_c,
           (pay.amt is null) estimated
      from keys k join emp e on e.id = k.emp
      left join pw on pw.emp = k.emp and pw.ws = k.ws
      left join pay on pay.emp = k.emp and pay.ws = k.ws
      left join req on req.emp = k.emp and req.ws = k.ws
     where k.ws >= e.emp_from
  ),
  per as (   -- per person: recent and normal weekly averages
    select e.id emp, e.dk, e.department_id, e.name, e.job_title,
           greatest(0, (v_split - e.emp_from) / 7) base_weeks,
           coalesce(sum(y.ot_h) filter (where y.ws >= v_split), 0) / c_recent_weeks r_h,
           coalesce(sum(y.ot_c) filter (where y.ws >= v_split), 0) / c_recent_weeks r_c,
           coalesce(sum(y.ot_h) filter (where y.ws < v_split), 0) b_h_sum,
           coalesce(sum(y.ot_c) filter (where y.ws < v_split), 0) b_c_sum,
           bool_or(y.estimated and y.ot_h > 0 and y.ws >= v_split) est
      from emp e left join y on y.emp = e.id
     group by e.id, e.dk, e.department_id, e.name, e.job_title, e.emp_from
  ),
  pp as (
    select p.*, case when p.base_weeks > 0 then p.b_h_sum / p.base_weeks end b_h,
           case when p.base_weeks > 0 then p.b_c_sum / p.base_weeks end b_c
      from per p
  ),
  ps as (
    select pp.*, d.name department,
           (pp.base_weeks >= c_min_base_weeks and pp.r_h >= c_min_recent and pp.r_h >= c_ratio * pp.b_h
            and pp.r_h - pp.b_h >= c_min_extra) spike
      from pp left join hr.departments d on d.id = pp.department_id
  ),
  dep as (   -- departments: totals of the people with enough history
    select dk, max(department) department, count(*) people,
           sum(r_h) r_h, sum(b_h) b_h, sum(r_c) r_c, sum(b_c) b_c,
           count(*) filter (where spike) people_spiking
      from ps where base_weeks >= c_min_base_weeks group by dk
  ),
  ds as (
    select dep.*, (r_h >= c_min_recent and r_h >= c_ratio * b_h and r_h - b_h >= c_min_extra) spike from dep
  )
  select jsonb_build_object(
      'as_of', p_asof, 'currency', v_cur, 'recent_from', v_split, 'recent_to', v_this - 1,
      'normal_from', v_first, 'normal_to', v_split - 1,
      'rule', jsonb_build_object('ratio', c_ratio, 'min_recent_hours_week', c_min_recent, 'min_extra_hours_week', c_min_extra,
                                 'min_history_weeks', c_min_base_weeks),
      'people', (select coalesce(jsonb_agg(jsonb_build_object(
            'employee_id', s.emp, 'name', s.name, 'job_title', s.job_title, 'department', coalesce(s.department, 'No department'),
            'recent_hours_week', round(s.r_h, 1), 'normal_hours_week', round(s.b_h, 1),
            'times_normal', case when s.b_h > 0 then round(s.r_h / s.b_h, 1) end,
            'extra_cost_4w', round(greatest(s.r_c - s.b_c, 0) * c_recent_weeks, 2), 'estimated', coalesce(s.est, false),
            'sentence', s.name || ' worked ' || round(s.r_h, 1) || ' overtime hours a week over the last 4 weeks, against a normal of '
                || round(s.b_h, 1) || case when s.b_h > 0 then ' (' || round(s.r_h / s.b_h, 1) || ' times)' else ' (none before)' end
                || '. Extra cost about ' || to_char(round(greatest(s.r_c - s.b_c, 0) * c_recent_weeks), 'FM999,999,999,990') || ' ' || v_cur || '.'
          ) order by greatest(s.r_c - s.b_c, 0) desc, s.r_h - s.b_h desc, s.name), '[]'::jsonb)
          from ps s where s.spike),
      'departments', (select coalesce(jsonb_agg(jsonb_build_object(
            'key', md5(d.dk), 'department', coalesce(d.department, 'No department'), 'people', d.people,
            'people_spiking', d.people_spiking,
            'recent_hours_week', round(d.r_h, 1), 'normal_hours_week', round(d.b_h, 1),
            'times_normal', case when d.b_h > 0 then round(d.r_h / d.b_h, 1) end,
            'extra_cost_4w', round(greatest(d.r_c - d.b_c, 0) * c_recent_weeks, 2),
            'sentence', coalesce(d.department, 'No department') || ': ' || round(d.r_h, 1) || ' overtime hours a week over the last 4 weeks against a normal of '
                || round(d.b_h, 1) || '. Extra cost about ' || to_char(round(greatest(d.r_c - d.b_c, 0) * c_recent_weeks), 'FM999,999,999,990') || ' ' || v_cur || '.'
          ) order by greatest(d.r_c - d.b_c, 0) desc, d.department), '[]'::jsonb)
          from ds d where d.spike),
      'summary', jsonb_build_object(
          'people_checked', (select count(*) from ps where base_weeks >= c_min_base_weeks),
          'too_new', (select count(*) from ps where base_weeks < c_min_base_weeks),
          'people_spiking', (select count(*) from ps where spike),
          'departments_spiking', (select count(*) from ds where spike),
          'extra_cost_4w', (select round(coalesce(sum(greatest(r_c - b_c, 0)), 0) * c_recent_weeks, 2) from ps where spike)))
    into v_out;
  return v_out;
end $$;

-- What the card calls. Pay is shown, so payroll people only.
create or replace function hr.ot6840_overtime_spike(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  if access.gate(p_tenant, 'payroll.view') = 'deny' then
    raise exception 'Only people who can see payroll can see this' using errcode = '42501';
  end if;
  return hr.ot6840_calc(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week (ISO week) when anyone's overtime has spiked.
create or replace function hr.ot6840_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW'); v_p int; v_d int;
begin
  for t in
    select x.tenant_id from (
      select distinct o.tenant_id from hr.overtime_requests o
       where o.status in ('approved', 'paid') and o.work_date >= current_date - 35
      union
      select distinct r.tenant_id from hr.pay_runs r
       where r.status in ('approved', 'paid') and r.period_end >= current_date - 45
      union
      select distinct a.tenant_id from hr.attendance a where a.work_date >= current_date - 35) x
     where exists (select 1 from public.tenant_members m where m.tenant_id = x.tenant_id and m.role = 'owner')
  loop
    begin
      v := hr.ot6840_calc(t.tenant_id, current_date);
      v_p := (v->'summary'->>'people_spiking')::int;
      v_d := (v->'summary'->>'departments_spiking')::int;
      if v_p > 0 or v_d > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               'Overtime spike: ' || v_p || case when v_p = 1 then ' person' else ' people' end
                 || case when v_d > 0 then ', ' || v_d || case when v_d = 1 then ' department' else ' departments' end else '' end,
               left(coalesce(v->'people'->0->>'sentence', v->'departments'->0->>'sentence', ''), 2000),
               '/dashboard/hr#overtime-spike', 'ot6840:' || v_key, 'insights'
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

revoke all on function hr.ot6840_calc(uuid, date), hr.ot6840_notify_all() from public, anon, authenticated;
revoke all on function hr.ot6840_overtime_spike(uuid) from public, anon;
grant execute on function hr.ot6840_overtime_spike(uuid) to authenticated;

select cron.schedule('ot6840-overtime-spike-daily', '42 12 * * *', 'select hr.ot6840_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'ot6840-overtime-spike-daily');
