-- 8110 Shift-based leave.
--
-- Leave is booked in days, but shift workers lose hours, not days: a day off a 12-hour shift is not the same as a day
-- off a 4-hour shift. This reads approved leave in a date range and adds up the hours each person was rostered for on
-- the rota (hr.rota_shifts, 804) during those days, so the leave can be costed and balanced in hours.
--
--   hours   sum of rota shift hours (after breaks) on the leave days; a half day counts half.
--   why     plain sentence saying where the number came from, or that no shifts were on the rota.
--
-- Reused, not rebuilt: hr.leave_requests, hr.leave_types, hr.rota_shifts, hr.person_name, hr.is_manager.
-- Read only. No new tables. Owners and admins only (same gate as the rest of leave management).

create or replace function hr.lv8110_leave_hours(p_tenant uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can see leave in hours' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 370 then
    raise exception 'Pick a date range of up to one year';
  end if;
  with lr as (
    select r.id, r.employee_id, r.leave_type_id, r.start_date, r.end_date, r.days, r.half_day,
           greatest(r.start_date, p_from) s, least(r.end_date, p_to) e
      from hr.leave_requests r
     where r.tenant_id = p_tenant and r.status = 'approved' and r.start_date <= p_to and r.end_date >= p_from),
  x as (
    select lr.*, sh.n shifts,
           round(sh.h * case when lr.half_day then 0.5 else 1 end, 2) hrs
      from lr
      cross join lateral (
        select count(*)::int n, coalesce(sum(z.hours), 0) h
          from hr.rota_shifts z
         where z.tenant_id = p_tenant and z.employee_id = lr.employee_id and z.shift_date between lr.s and lr.e) sh)
  select jsonb_build_object('from', p_from, 'to', p_to,
    'total_hours', coalesce(sum(x.hrs), 0),
    'total_days', coalesce(sum(x.days), 0),
    'without_shifts', count(*) filter (where x.shifts = 0),
    'rows', coalesce(jsonb_agg(jsonb_build_object(
        'id', x.id, 'employee', hr.person_name(x.employee_id), 'leave_type', t.name, 'paid', t.paid,
        'start', x.start_date, 'end', x.end_date, 'days', x.days, 'shifts', x.shifts, 'hours', x.hrs,
        'why', case when x.shifts = 0
                    then 'No shifts were on the rota for these days, so this leave is counted in days only.'
                    else format('%s rota shift(s) between %s and %s add up to %s hours%s.', x.shifts,
                                to_char(x.s, 'DD Mon'), to_char(x.e, 'DD Mon'), x.hrs,
                                case when x.half_day then ' (half day, so half the shift hours)' else '' end) end)
      order by x.start_date, hr.person_name(x.employee_id)), '[]'::jsonb))
  into v_out
  from x join hr.leave_types t on t.id = x.leave_type_id;
  return v_out;
end $$;

revoke all on function hr.lv8110_leave_hours(uuid, date, date) from public, anon;
grant execute on function hr.lv8110_leave_hours(uuid, date, date) to authenticated;
