-- 6160 Staff turnover radar.
-- Two questions an owner asks about people: "how many have we lost, and where?" and "who is next?". Everything is read from
-- what HR already holds, nothing new is typed in and no new tables:
--   hr.employees (start and end dates, department, job title, type), hr.departments, hr.offboardings (why they left),
--   comp.pay_history (raises), hr.overtime_requests (approved or paid), hr.leave_requests (refused), hr.attendance and
--   hr.rota_shifts (hours). Contractors are left out of both halves.
--
-- 1. Leavers over the last 12 months. Rate = leavers / average headcount, where the average headcount is taken over 13
--    snapshots (today and the same day of each of the 12 months before). The same snapshots give the headcount by department
--    and by tenure band, so every rate has a like-for-like base. A leaver is placed in the tenure band they had on their last
--    day. Why they left comes from the offboarding record: resigned and retired are voluntary; dismissed, redundancy and
--    contract end are not; no record = unknown (counted as a leaver, not as voluntary). Groups with an average headcount under 5
--    are marked "small", because one leaver swings the rate.
-- 2. Flight-risk signals for each active person, rule score 0-100, rules only:
--    raise     30  no pay rise for 18 months (a recorded increase in comp.pay_history of the same pay type, or a promotion; the
--                  clock starts at the start date). Only judged for people employed 18 months or more who have a pay history row,
--                  so a company that does not record pay changes does not light up everyone.
--    load      25  heavy load: the staff load balancer (5620) says overloaded, when it is installed; otherwise weekly hours over
--                  110% of the norm (40, 25 part time) over the last 28 days, the same overload test hire-or-not (5720) uses
--    overtime  25  approved overtime in the last 90 days of 12+ hours and at least double the average of the others in the team
--                  (the department when it has 4+ active people, otherwise the whole company)
--    leave     20  at least one leave request refused in the last 90 days
--    50 and over = high, 20-49 = watch. Nobody is listed with no signal.
-- Owners and admins only (it shows who may leave). Read only.

-- Tenure band from days employed
create or replace function hr.turnover_band(p_days int)
returns text language sql immutable set search_path to '' as $$
  select case when p_days < 365 then 'Under 1 year' when p_days < 730 then '1 to 2 years'
              when p_days < 1825 then '2 to 5 years' else '5 years or more' end
$$;

-- Internal: the whole picture as of a day. No access check, so no grants.
create or replace function hr.turnover_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_small constant numeric := 5;          -- average headcount under this = small group
  c_raise_days constant int := 548;       -- 18 months
  v_since date := (p_asof - interval '12 months')::date;   -- leavers must have left after this day
  v_has_load boolean := to_regprocedure('hr.staff_load_calc(uuid,date)') is not null;
  v_load jsonb := '[]'::jsonb;
  v_out jsonb;
begin
  if v_has_load then
    execute 'select coalesce(hr.staff_load_calc($1, $2)->''people'', ''[]''::jsonb)' into v_load using p_tenant, p_asof;
  end if;

  with emp as (
    select e.id, e.department_id, coalesce(nullif(btrim(d.name), ''), 'No department') dept, e.job_title, e.start_date, e.end_date,
           btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) name,
           case when e.employment_type = 'part_time' then 25 else 40 end norm
      from hr.employees e left join hr.departments d on d.id = e.department_id
     where e.tenant_id = p_tenant and e.employment_type <> 'contractor' and e.start_date <= p_asof
  ),
  snap as (select (p_asof - (i || ' months')::interval)::date d from generate_series(0, 12) i),
  heads as (   -- headcount over the 13 snapshots, by department and by tenure band at the snapshot
    select e.dept, hr.turnover_band(s.d - e.start_date) band, count(*)::numeric n
      from emp e join snap s on e.start_date <= s.d and (e.end_date is null or e.end_date > s.d)
     group by e.dept, hr.turnover_band(s.d - e.start_date)
  ),
  heads_dept as (select dept, sum(n) / 13 avg_hc from heads group by dept),
  heads_band as (select band, sum(n) / 13 avg_hc from heads group by band),
  lv as (      -- who left in the last 12 months, and why
    select e.id, e.name, e.dept, e.job_title, e.end_date, hr.turnover_band(e.end_date - e.start_date) band,
           e.end_date - e.start_date tenure_days, o.reason,
           case when o.reason in ('resigned', 'retired') then 'voluntary'
                when o.reason in ('dismissed', 'redundancy', 'contract_end') then 'involuntary'
                else 'unknown' end kind
      from emp e
      left join lateral (select x.reason from hr.offboardings x
                          where x.tenant_id = p_tenant and x.employee_id = e.id and x.status <> 'cancelled'
                          order by x.created_at desc limit 1) o on true
     where e.end_date > v_since and e.end_date <= p_asof
  ),
  by_dept as (
    select coalesce(h.dept, l.dept) dept, coalesce(h.avg_hc, 0) avg_hc, count(l.id) leavers,
           count(l.id) filter (where l.kind = 'voluntary') voluntary
      from heads_dept h full join lv l on l.dept = h.dept
     group by coalesce(h.dept, l.dept), h.avg_hc
  ),
  by_band as (
    select coalesce(h.band, l.band) band, coalesce(h.avg_hc, 0) avg_hc, count(l.id) leavers,
           count(l.id) filter (where l.kind = 'voluntary') voluntary
      from heads_band h full join lv l on l.band = h.band
     group by coalesce(h.band, l.band), h.avg_hc
  ),
  tot as (select coalesce((select sum(avg_hc) from heads_dept), 0) avg_hc),
  -- ---- flight risk ----
  act as (select * from emp where end_date is null or end_date > p_asof),
  act_n as (select count(*) n from act),
  rise as (
    select h.employee_id, max(h.effective_date) last_rise
      from comp.pay_history h
     where h.tenant_id = p_tenant and h.effective_date <= p_asof and h.reason <> 'starting'
       and coalesce(h.old_amount, 0) > 0 and h.new_amount > h.old_amount
       and (h.reason = 'promotion' or h.new_pay_type is not distinct from h.old_pay_type)
     group by h.employee_id
  ),
  has_pay as (select distinct h.employee_id from comp.pay_history h where h.tenant_id = p_tenant and h.effective_date <= p_asof),
  ot as (
    select o.employee_id, sum(o.hours) h from hr.overtime_requests o
     where o.tenant_id = p_tenant and o.status in ('approved', 'paid') and o.work_date between p_asof - 89 and p_asof
     group by o.employee_id
  ),
  otp as (select a.id, a.dept, coalesce(o.h, 0) h from act a left join ot o on o.employee_id = a.id),
  ot_dept as (select dept, count(*) n, sum(h) s from otp group by dept),
  ot_all as (select count(*) n, sum(h) s from otp),
  refused as (
    select l.employee_id, count(*) n from hr.leave_requests l
     where l.tenant_id = p_tenant and l.status = 'rejected' and l.created_at::date between p_asof - 89 and p_asof
     group by l.employee_id
  ),
  att as (
    select a.employee_id, sum(coalesce(a.hours, case when a.check_in is not null and a.check_out is not null
             then greatest(extract(epoch from a.check_out - a.check_in) / 3600 - coalesce(a.break_minutes, 0) / 60.0, 0) end, 0)) h
      from hr.attendance a where a.tenant_id = p_tenant and a.work_date between p_asof - 27 and p_asof group by a.employee_id
  ),
  rota as (
    select r.employee_id, sum(coalesce(r.hours, 0)) h from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between p_asof - 27 and p_asof group by r.employee_id
  ),
  m as (
    select a.*, r.last_rise, (hp.employee_id is not null) has_pay,
           p_asof - greatest(coalesce(r.last_rise, a.start_date), a.start_date) days_since_rise,
           p_asof - a.start_date tenure_days,
           otp.h ot90,
           case when od.n >= 4 then (od.s - otp.h) / (od.n - 1) else (oa.s - otp.h) / nullif(oa.n - 1, 0) end ot_others,
           coalesce(rf.n, 0) refused,
           greatest(coalesce(at.h, 0), coalesce(ro.h, 0)) / 4.0 wk_hours,
           (at.h is not null or ro.h is not null) has_hours
      from act a
      left join rise r on r.employee_id = a.id
      left join has_pay hp on hp.employee_id = a.id
      join otp on otp.id = a.id
      join ot_dept od on od.dept = a.dept
      cross join ot_all oa
      left join refused rf on rf.employee_id = a.id
      left join att at on at.employee_id = a.id
      left join rota ro on ro.employee_id = a.id
  ),
  sig as (
    select m.*,
      (m.tenure_days >= c_raise_days and m.has_pay and m.days_since_rise > c_raise_days) s_raise,
      case when v_has_load
           then exists (select 1 from jsonb_array_elements(v_load) x where x->>'id' = m.id::text and x->>'level' = 'overloaded')
           else m.has_hours and m.wk_hours > m.norm * 1.1 end s_load,
      (m.ot90 >= 12 and m.ot_others is not null and m.ot90 >= 2 * m.ot_others) s_ot,
      (m.refused > 0) s_leave
      from m
  ),
  scored as (
    select s.*, (case when s_raise then 30 else 0 end) + (case when s_load then 25 else 0 end)
              + (case when s_ot then 25 else 0 end) + (case when s_leave then 20 else 0 end) score
      from sig s
  ),
  risk as (select *, case when score >= 50 then 'high' else 'watch' end level from scored where score > 0)
  select jsonb_build_object(
    'as_of', p_asof, 'window_from', v_since + 1, 'staff_load_used', v_has_load,
    'leavers', jsonb_build_object(
      'total', (select count(*) from lv),
      'voluntary', (select count(*) from lv where kind = 'voluntary'),
      'involuntary', (select count(*) from lv where kind = 'involuntary'),
      'unknown_reason', (select count(*) from lv where kind = 'unknown'),
      'avg_headcount', (select round(avg_hc, 1) from tot),
      'rate_pct', (select case when avg_hc > 0 then round(100 * (select count(*) from lv) / avg_hc, 1) end from tot),
      'voluntary_rate_pct', (select case when avg_hc > 0 then round(100.0 * (select count(*) from lv where kind = 'voluntary') / avg_hc, 1) end from tot),
      'by_department', (select coalesce(jsonb_agg(jsonb_build_object('department', dept, 'leavers', leavers, 'voluntary', voluntary,
          'avg_headcount', round(avg_hc, 1), 'rate_pct', case when avg_hc > 0 then round(100 * leavers / avg_hc, 1) end,
          'small', avg_hc < c_small) order by leavers desc, dept), '[]'::jsonb) from by_dept where leavers > 0 or avg_hc > 0),
      'by_tenure', (select coalesce(jsonb_agg(jsonb_build_object('band', band, 'leavers', leavers, 'voluntary', voluntary,
          'avg_headcount', round(avg_hc, 1), 'rate_pct', case when avg_hc > 0 then round(100 * leavers / avg_hc, 1) end,
          'small', avg_hc < c_small)
          order by array_position(array['Under 1 year', '1 to 2 years', '2 to 5 years', '5 years or more'], band)), '[]'::jsonb) from by_band),
      'recent', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'department', dept, 'job_title', job_title,
          'left_on', end_date, 'tenure_months', round(tenure_days / 30.4375), 'reason', reason) order by end_date desc), '[]'::jsonb)
          from (select * from lv order by end_date desc limit 8) r)),
    'risk', jsonb_build_object(
      'people', (select coalesce(jsonb_agg(jsonb_build_object(
          'id', id, 'name', name, 'department', dept, 'job_title', job_title, 'score', score, 'level', level,
          'tenure_months', round(tenure_days / 30.4375),
          'signals', (select coalesce(jsonb_agg(k), '[]'::jsonb) from unnest(array[
              case when s_raise then 'raise' end, case when s_load then 'load' end,
              case when s_ot then 'overtime' end, case when s_leave then 'leave' end]) k where k is not null),
          'reasons', (select coalesce(jsonb_agg(r), '[]'::jsonb) from unnest(array[
              case when s_raise then 'No pay rise for ' || round(days_since_rise / 30.4375) || ' months' end,
              case when s_load then case when v_has_load then 'Heavy workload (staff load: overloaded)'
                   else 'Works about ' || round(wk_hours) || ' hours a week against a norm of ' || norm end end,
              case when s_ot then round(ot90) || ' overtime hours in 3 months, ' ||
                   case when ot_others > 0 then 'against ' || round(ot_others, 1) || ' for the rest of the team' else 'the rest of the team has none' end end,
              case when s_leave then refused || ' leave request' || case when refused > 1 then 's' else '' end || ' refused in 3 months' end]) r
              where r is not null)) order by score desc, name), '[]'::jsonb) from risk),
      'summary', jsonb_build_object('active', (select n from act_n), 'with_signals', (select count(*) from risk),
          'high', (select count(*) from risk where level = 'high'), 'watch', (select count(*) from risk where level = 'watch'))))
    into v_out
    from (select 1) one;
  return v_out;
end $$;

-- Owners and admins of the company see the picture. p_asof is for looking back at another day; null = today.
create or replace function hr.turnover_radar(p_tenant uuid, p_asof date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see staff turnover' using errcode = '42501';
  end if;
  return hr.turnover_calc(p_tenant, coalesce(p_asof, current_date));
end $$;

-- Monthly (1st, 09:12 UTC): tell the owners once a month who looks most likely to leave, and when the 12-month leaver rate is high.
create or replace function hr.turnover_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; g jsonb; v_names text; v_high int; v_n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in select distinct e.tenant_id from hr.employees e
            where e.end_date is null and exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role = 'owner')
  loop
    begin
      g := hr.turnover_calc(t.tenant_id, current_date);
      v_high := (g->'risk'->'summary'->>'high')::int;
      if v_high > 0 then
        select string_agg(p->>'name' || ' (' || (select string_agg(r, ', ') from jsonb_array_elements_text(p->'reasons') r) || ')', '; ')
          into v_names from (select p from jsonb_array_elements(g->'risk'->'people') p where p->>'level' = 'high' limit 5) x;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_high || case when v_high = 1 then ' person shows' else ' people show' end || ' several signs of leaving',
               left(v_names, 2000), '/dashboard/hr#turnover', 'turnover:risk:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        v_n := v_n + 1;
      end if;
      if (g->'leavers'->>'total')::int >= 3 and coalesce((g->'leavers'->>'rate_pct')::numeric, 0) >= 25 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Staff turnover is high: ' || (g->'leavers'->>'rate_pct') || '% in 12 months',
               (g->'leavers'->>'total') || ' people left in the last 12 months, ' || (g->'leavers'->>'voluntary') || ' by their own choice.',
               '/dashboard/hr#turnover', 'turnover:rate:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        v_n := v_n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return v_n;
end $$;

revoke all on function hr.turnover_band(int), hr.turnover_calc(uuid, date), hr.turnover_notify_all() from public, anon, authenticated;
revoke all on function hr.turnover_radar(uuid, date) from public, anon;
grant execute on function hr.turnover_radar(uuid, date) to authenticated;

select cron.schedule('turnover-radar-monthly', '12 9 1 * *', 'select hr.turnover_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'turnover-radar-monthly');
