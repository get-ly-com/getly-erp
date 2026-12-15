-- 5620 Staff load balancer.
-- Shows, per person, how heavy the last two weeks were and whether anything points to burnout, then says who has room
-- to take work off them. Everything is read from what HR already holds, nothing new is typed in:
--   hr.attendance (hours or check-in/out per day), hr.rota_shifts (planned and worked shifts), hr.overtime_requests
--   (approved or paid), hr.leave_requests + hr.leave_types (leave taken, refused requests), hr.employees (department, title).
-- Rules, no AI. Score 0-100 from five signals:
--   hours   up to 40  weekly hours above the person's norm (40, or 25 for part time) over the last 14 days or the next 7 planned
--   streak  up to 20  days in a row with work, ending today or yesterday (7 days = 10, 10 or more = 20)
--   overtime up to 15 approved overtime in the last 28 days (20 hours = 15)
--   leave   up to 20  no leave for 120 days = 8, 180 days = 15; plus 5 when leave was refused in the last 90 days
-- 60 and over = overloaded, 35-59 = stretched, below = fine. Only people with work in the last 28 days are scored.
-- Owners and admins only (same as HR managers).

-- Internal: the whole picture as of a day. No access check, so no grants.
create or replace function hr.staff_load_calc(p_tenant uuid, p_asof date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  with emp as (
    select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) name, e.job_title, e.department_id,
           e.start_date, e.employment_type,
           case when e.employment_type = 'part_time' then 25 else 40 end norm
      from hr.employees e
     where e.tenant_id = p_tenant and (e.end_date is null or e.end_date > p_asof)
  ),
  att as (   -- one row per person per day, hours from the clock or the stored hours
    select a.employee_id, a.work_date d,
           sum(coalesce(a.hours, case when a.check_in is not null and a.check_out is not null
                then greatest(extract(epoch from a.check_out - a.check_in) / 3600 - coalesce(a.break_minutes, 0) / 60.0, 0) end, 0)) h
      from hr.attendance a
     where a.tenant_id = p_tenant and a.work_date between p_asof - 27 and p_asof
     group by a.employee_id, a.work_date
  ),
  rota as (
    select r.employee_id, r.shift_date d, sum(coalesce(r.hours, 0)) h
      from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between p_asof - 27 and p_asof + 7
     group by r.employee_id, r.shift_date
  ),
  worked_days as (
    select employee_id, d from att where d between p_asof - 20 and p_asof
    union select employee_id, d from rota where d between p_asof - 20 and p_asof
  ),
  islands as (
    select employee_id, max(d) last_day, count(*) len
      from (select employee_id, d, d - (row_number() over (partition by employee_id order by d))::int g from worked_days) x
     group by employee_id, g
  ),
  streak as (select employee_id, max(len) streak from islands where last_day >= p_asof - 1 group by employee_id),
  ot as (
    select o.employee_id, sum(o.hours) h from hr.overtime_requests o
     where o.tenant_id = p_tenant and o.status in ('approved', 'paid') and o.work_date between p_asof - 27 and p_asof
     group by o.employee_id
  ),
  lv as (
    select l.employee_id,
           max(l.end_date) filter (where l.status in ('approved', 'paid') and l.end_date <= p_asof and coalesce(t.name, '') !~* 'sick') last_leave,
           count(*) filter (where l.status = 'rejected' and l.created_at >= p_asof - 90) refused_90d,
           bool_or(l.status in ('approved', 'paid') and l.start_date <= p_asof + 7 and l.end_date >= p_asof) leave_soon
      from hr.leave_requests l left join hr.leave_types t on t.id = l.leave_type_id
     where l.tenant_id = p_tenant group by l.employee_id
  ),
  m as (
    select e.*,
           coalesce((select sum(h) from att a where a.employee_id = e.id and a.d > p_asof - 14), 0) att_14,
           coalesce((select sum(h) from rota r where r.employee_id = e.id and r.d between p_asof - 13 and p_asof), 0) rota_14,
           coalesce((select sum(h) from rota r where r.employee_id = e.id and r.d between p_asof + 1 and p_asof + 7), 0) next_7,
           coalesce(s.streak, 0) streak, coalesce(o.h, 0) ot_28,
           p_asof - coalesce(l.last_leave, greatest(e.start_date, p_asof - 365)) leave_gap,
           coalesce(l.refused_90d, 0) refused, coalesce(l.leave_soon, false) leave_soon
      from emp e
      left join streak s on s.employee_id = e.id
      left join ot o on o.employee_id = e.id
      left join lv l on l.employee_id = e.id
     where exists (select 1 from att a where a.employee_id = e.id) or exists (select 1 from rota r where r.employee_id = e.id and r.d <= p_asof)
  ),
  w as (
    select m.*, round(greatest(att_14, rota_14) / 2.0, 1) week_hours,
           round(greatest(greatest(att_14, rota_14) / 2.0, next_7), 1) peak_hours
      from m
  ),
  sc as (
    select w.*,
      least(40, round(greatest(peak_hours - norm, 0) / 20.0 * 40))::int p_hours,
      case when streak >= 10 then 20 when streak >= 7 then 10 else 0 end p_streak,
      least(15, round(ot_28 / 20.0 * 15))::int p_ot,
      (case when leave_gap >= 180 then 15 when leave_gap >= 120 then 8 else 0 end + case when refused > 0 then 5 else 0 end) p_leave
      from w
  ),
  lvl as (
    select sc.*, p_hours + p_streak + p_ot + p_leave score,
           case when p_hours + p_streak + p_ot + p_leave >= 60 then 'overloaded'
                when p_hours + p_streak + p_ot + p_leave >= 35 then 'stretched' else 'fine' end level
      from sc
  ),
  sug as (    -- who can take work from an overloaded person: same department, not themselves loaded, no leave this week, 4+ spare hours
    select a.id from_id,
           coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'job_title', b.job_title,
                  'spare_hours', round(b.norm - b.peak_hours, 1), 'same_title', b.job_title is not distinct from a.job_title)
                  order by (b.job_title is not distinct from a.job_title) desc, b.norm - b.peak_hours desc) filter (where b.id is not null), '[]'::jsonb) cands
      from lvl a
      left join lateral (
        select x.* from lvl x
         where x.id <> a.id and x.level = 'fine' and not x.leave_soon
           and x.department_id is not distinct from a.department_id
           and x.norm - x.peak_hours >= 4
         order by (x.job_title is not distinct from a.job_title) desc, x.norm - x.peak_hours desc limit 3) b on true
     where a.level = 'overloaded' group by a.id
  )
  select jsonb_build_object(
      'as_of', p_asof,
      'people', coalesce(jsonb_agg(jsonb_build_object(
          'id', l.id, 'name', l.name, 'job_title', l.job_title, 'score', l.score, 'level', l.level,
          'week_hours', l.week_hours, 'next_week_planned', round(l.next_7, 1), 'norm_hours', l.norm,
          'streak_days', l.streak, 'overtime_28d', round(l.ot_28, 1),
          'days_since_leave', l.leave_gap, 'leave_refused_90d', l.refused, 'on_leave_soon', l.leave_soon,
          'reasons', (select coalesce(jsonb_agg(r), '[]'::jsonb) from unnest(array[
              case when l.p_hours > 0 then round(l.peak_hours) || ' hours a week against a norm of ' || l.norm end,
              case when l.p_streak > 0 then l.streak || ' days in a row without a day off' end,
              case when l.p_ot > 0 then round(l.ot_28) || ' hours of overtime in 4 weeks' end,
              case when l.leave_gap >= 120 then l.leave_gap || ' days since last leave' end,
              case when l.refused > 0 then l.refused || ' leave request(s) refused in 90 days' end]) r where r is not null),
          'suggest', case when l.level = 'overloaded' then jsonb_build_object(
              'move_hours', round(greatest(l.peak_hours - l.norm, 0), 1), 'candidates', coalesce(s.cands, '[]'::jsonb)) end)
        order by l.score desc, l.name), '[]'::jsonb),
      'summary', jsonb_build_object('scored', count(*), 'overloaded', count(*) filter (where l.level = 'overloaded'),
          'stretched', count(*) filter (where l.level = 'stretched'),
          'no_cover', count(*) filter (where l.level = 'overloaded' and jsonb_array_length(coalesce(s.cands, '[]'::jsonb)) = 0)))
    into v_out
    from lvl l left join sug s on s.from_id = l.id;
  return v_out;
end $$;

-- Owners and admins of the company see the picture. p_asof is for looking back at another day; null = today.
create or replace function hr.staff_load(p_tenant uuid, p_asof date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see staff load' using errcode = '42501';
  end if;
  return hr.staff_load_calc(p_tenant, coalesce(p_asof, current_date));
end $$;

-- Daily: tell the owners once a week about each person who is overloaded, and who could help.
create or replace function hr.staff_load_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; p jsonb; n int := 0; v jsonb; v_cand text;
begin
  for t in select distinct e.tenant_id from hr.employees e
            where e.end_date is null and exists (select 1 from public.tenant_members m where m.tenant_id = e.tenant_id and m.role = 'owner')
  loop
    begin
      v := hr.staff_load_calc(t.tenant_id, current_date);
      for p in select x from jsonb_array_elements(v->'people') x where x->>'level' = 'overloaded' loop
        select string_agg(c->>'name', ', ') into v_cand from jsonb_array_elements(p->'suggest'->'candidates') c;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Heavy load: ' || (p->>'name'),
               left((select string_agg(r, '; ') from jsonb_array_elements_text(p->'reasons') r) || '.'
                 || case when v_cand is not null then ' Could take work: ' || v_cand || '.' else ' Nobody in the team has spare hours.' end, 2000),
               '/dashboard/hr#staff-load', 'staffload:' || (p->>'id') || ':' || to_char(current_date, 'IYYY-IW'), 'insights'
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

revoke all on function hr.staff_load_calc(uuid, date), hr.staff_load_warn_all() from public, anon, authenticated;
revoke all on function hr.staff_load(uuid, date) from public, anon;
grant execute on function hr.staff_load(uuid, date) to authenticated;

select cron.schedule('staff-load-daily', '30 6 * * *', 'select hr.staff_load_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'staff-load-daily');
