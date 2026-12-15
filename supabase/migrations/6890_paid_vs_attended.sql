-- 6890 Paid vs Attended.
--
-- For one pay run, per employee: the working days they were paid for against the days the attendance records show, and the
-- money paid for working days with no attendance and no approved leave.
--
-- Reused, not rebuilt:
--   hr.working_days      the same working-day count payroll uses (Monday to Friday, less hr.holidays), so "paid days" match hr.calc_line
--   hr.pay_lines         base pay, rate and hours of the run; daily rate = base pay / working days employed (salary), or
--                        hourly rate x usual hours per day (hr.compensation.hours_per_week / 5)
--   hr.leave_requests    approved leave: paid leave types count as covered, unpaid leave is not paid so not counted as paid days
--   hr.require_payroll   who may see pay (owners and admins, accountants when payroll settings allow)
-- Not repeated:
--   Payroll Anomaly Watch (5930) already flags people paid with NO attendance at all ("ghost staff"). This build looks only at people
--   who do have attendance in the period and finds the days in between; people with none are counted and pointed to that check.
--   Payroll Change Bridge (6540) explains month-on-month change, Overtime Watch (6230) extra hours, One-Tap Payroll (5360) pulls hours.
--
-- A day is: attended (any hr.attendance row that day), on paid leave (approved, half days count 0.5), on unpaid leave, or missing.
-- Missing = paid working day with none of those. Days after today are not judged yet. Contractors are left out.
-- Only checked when the company records attendance in that period. Rules only, no AI. Read only, no new tables.

-- Per employee in one run. Internal: no role check.
create or replace function hr.pa6890_lines(p_tenant uuid, p_run uuid, p_today date)
returns table (employee_id uuid, name text, pay_type text, day_rate numeric, working_days numeric, paid_days numeric,
               attended numeric, paid_leave numeric, unpaid_leave numeric, missing numeric, missing_pay numeric,
               missing_dates date[], has_attendance boolean)
language sql stable security definer set search_path to '' as $$
  with r as (select * from hr.pay_runs where id = p_run and tenant_id = p_tenant),
  ln as (
    select l.employee_id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) nm, l.pay_type, l.rate, l.base_pay,
           greatest(r.period_start, coalesce(e.start_date, r.period_start)) wf,
           least(r.period_end, coalesce(e.end_date, r.period_end)) wt,
           c.hours_per_week
      from hr.pay_lines l
      join r on r.id = l.run_id
      join hr.employees e on e.id = l.employee_id and e.tenant_id = p_tenant
      left join hr.compensation c on c.employee_id = l.employee_id
     where l.tenant_id = p_tenant and coalesce(l.gross, 0) > 0 and coalesce(e.employment_type, '') <> 'contractor'
  ),
  dy as (
    select ln.employee_id, d::date dd,
           exists (select 1 from hr.attendance a where a.tenant_id = p_tenant and a.employee_id = ln.employee_id and a.work_date = d::date) att,
           (select max(case when lt.paid then case when lr.half_day then 0.5 else 1 end end)
              from hr.leave_requests lr join hr.leave_types lt on lt.id = lr.leave_type_id
             where lr.tenant_id = p_tenant and lr.employee_id = ln.employee_id and lr.status = 'approved'
               and d::date between lr.start_date and lr.end_date) pl,
           (select max(case when not lt.paid then case when lr.half_day then 0.5 else 1 end end)
              from hr.leave_requests lr join hr.leave_types lt on lt.id = lr.leave_type_id
             where lr.tenant_id = p_tenant and lr.employee_id = ln.employee_id and lr.status = 'approved'
               and d::date between lr.start_date and lr.end_date) ul
      from ln, generate_series(ln.wf, least(ln.wt, p_today), interval '1 day') d
     where ln.wt >= ln.wf and extract(isodow from d) < 6
       and not exists (select 1 from hr.holidays h where h.tenant_id = p_tenant and h.holiday_date = d::date)
  ),
  agg as (
    select dy.employee_id, count(*)::numeric wd,
           count(*) filter (where att)::numeric att,
           coalesce(sum(case when not att then coalesce(pl, 0) end), 0) pl,
           coalesce(sum(case when not att then least(coalesce(ul, 0), 1 - coalesce(pl, 0)) end), 0) ul,
           coalesce(sum(case when not att then greatest(1 - coalesce(pl, 0) - coalesce(ul, 0), 0) end), 0) miss,
           (array_agg(dy.dd order by dy.dd) filter (where not att and coalesce(pl, 0) + coalesce(ul, 0) < 1))[1:10] dates
      from dy group by dy.employee_id
  )
  select ln.employee_id, ln.nm, ln.pay_type, x.rate,
         coalesce(g.wd, 0), coalesce(g.wd, 0) - coalesce(g.ul, 0), coalesce(g.att, 0), coalesce(g.pl, 0), coalesce(g.ul, 0),
         coalesce(g.miss, 0), round(coalesce(g.miss, 0) * coalesce(x.rate, 0), 2), coalesce(g.dates, '{}'),
         exists (select 1 from hr.attendance a, r where a.tenant_id = p_tenant and a.employee_id = ln.employee_id
                    and a.work_date between r.period_start and r.period_end)
    from ln
    left join agg g on g.employee_id = ln.employee_id,
    lateral (select case
               when ln.pay_type = 'hourly' then round(coalesce(ln.rate, 0) * coalesce(ln.hours_per_week, 40) / 5, 2)
               else (select case when n > 0 then round(coalesce(ln.base_pay, 0) / n, 2) end
                       from (select hr.working_days(p_tenant, ln.wf, ln.wt) n) w)
             end rate) x
$$;

-- The whole answer for one company and run. No role check: callers are pa6890_paid_vs_attended (checks) and the daily job.
create or replace function hr.pa6890_build(p_tenant uuid, p_run uuid default null, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_days constant numeric := 2; -- a single forgotten clock-in is shown but does not count as flagged
  r hr.pay_runs;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_people jsonb; v_flag int; v_money numeric; v_days numeric; v_none int; v_checked int; v_sentence text;
begin
  if p_run is not null then
    select * into r from hr.pay_runs where id = p_run and tenant_id = p_tenant and status <> 'void';
    if not found then raise exception 'Pay run not found'; end if;
  else
    select * into r from hr.pay_runs where tenant_id = p_tenant and status <> 'void' and period_start <= p_today
     order by period_start desc, (status = 'draft') desc limit 1;
  end if;
  if r.id is null then
    return jsonb_build_object('currency', v_cur, 'run', null, 'tracked', false, 'people', '[]'::jsonb, 'flagged', 0,
      'money', 0, 'days', 0, 'no_attendance', 0, 'checked', 0, 'sentence', 'There is no pay run to check yet.');
  end if;

  if not exists (select 1 from hr.attendance a where a.tenant_id = p_tenant and a.work_date between r.period_start and r.period_end) then
    return jsonb_build_object('currency', v_cur, 'run', jsonb_build_object('id', r.id, 'run_number', r.run_number, 'period_start', r.period_start,
      'period_end', r.period_end, 'status', r.status), 'tracked', false, 'people', '[]'::jsonb, 'flagged', 0, 'money', 0, 'days', 0,
      'no_attendance', 0, 'checked', 0, 'sentence', 'No attendance is recorded for this pay period, so paid days cannot be checked.');
  end if;

  with l as materialized (select * from hr.pa6890_lines(p_tenant, r.id, p_today))
  select coalesce((select jsonb_agg(jsonb_build_object('employee_id', x.employee_id, 'name', x.name, 'pay_type', x.pay_type,
                     'day_rate', x.day_rate, 'working_days', x.working_days, 'paid_days', x.paid_days, 'attended', x.attended,
                     'paid_leave', x.paid_leave, 'unpaid_leave', x.unpaid_leave, 'missing', x.missing, 'missing_pay', x.missing_pay,
                     'missing_dates', to_jsonb(x.missing_dates), 'flagged', x.missing >= c_min_days)
                   order by x.missing_pay desc, x.name)
                   from l x where x.has_attendance and x.missing > 0), '[]'::jsonb),
         (select count(*) from l where has_attendance and missing >= c_min_days),
         (select coalesce(sum(missing_pay), 0) from l where has_attendance and missing >= c_min_days),
         (select coalesce(sum(missing), 0) from l where has_attendance and missing >= c_min_days),
         (select count(*) from l where not has_attendance),
         (select count(*) from l where has_attendance)
    into v_people, v_flag, v_money, v_days, v_none, v_checked;

  v_sentence := case when v_flag = 0
      then format('All %s people with attendance were present or on leave for the days they were paid.', v_checked)
      else format('%s %s paid for %s working day%s with no attendance and no approved leave: %s.', v_flag,
                  case when v_flag = 1 then 'person was' else 'people were' end, rtrim(to_char(v_days, 'FM999990.9'), '.'),
                  case when v_days = 1 then '' else 's' end, trim(to_char(v_money, 'FM999,999,999,990.00')) || ' ' || v_cur) end
    || case when v_none > 0 then format(' %s paid %s no attendance at all (see Payroll Watch).', v_none,
                                        case when v_none = 1 then 'person has' else 'people have' end) else '' end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'min_days', c_min_days, 'tracked', true,
    'run', jsonb_build_object('id', r.id, 'run_number', r.run_number, 'period_start', r.period_start, 'period_end', r.period_end,
                              'status', r.status, 'judged_to', least(r.period_end, p_today)),
    'people', v_people, 'flagged', v_flag, 'money', round(v_money, 2), 'days', v_days,
    'no_attendance', v_none, 'checked', v_checked, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function hr.pa6890_paid_vs_attended(p_tenant uuid, p_run uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return hr.pa6890_build(p_tenant, p_run, current_date);
end $$;

-- Daily: tell the owners once per pay run when someone was paid for 2 or more working days with no attendance or leave.
-- Only runs whose period ended in the last 45 days and that are not void.
create or replace function hr.pa6890_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int;
begin
  for t in
    select distinct on (pr.tenant_id) pr.tenant_id, pr.id
      from hr.pay_runs pr
     where pr.status <> 'void' and pr.period_end between current_date - 45 and current_date
       and exists (select 1 from hr.attendance a where a.tenant_id = pr.tenant_id and a.work_date between pr.period_start and pr.period_end)
     order by pr.tenant_id, pr.period_start desc
  loop
    begin
      g := hr.pa6890_build(t.tenant_id, t.id, current_date);
      if coalesce((g->>'flagged')::int, 0) > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Paid for days not attended', g->>'sentence',
               '/dashboard/hr/attendance#paid-vs-attended', 'pa6890:run:' || t.id, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        if k > 0 then n := n + 1; end if; -- companies told today (already-told runs are not counted)
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.pa6890_lines(uuid, uuid, date), hr.pa6890_build(uuid, uuid, date), hr.pa6890_notify_all()
  from public, anon, authenticated;
revoke all on function hr.pa6890_paid_vs_attended(uuid, uuid) from public, anon;
grant execute on function hr.pa6890_paid_vs_attended(uuid, uuid) to authenticated;

select cron.schedule('pa6890-paid-vs-attended-daily', '57 12 * * *', 'select hr.pa6890_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pa6890-paid-vs-attended-daily');
