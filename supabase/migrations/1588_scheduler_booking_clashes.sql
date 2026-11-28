-- 1588: Bookings that need moving.
-- Lists upcoming bookings whose team member can no longer take them: a day off or company closure
-- added after the booking was made, a public holiday, approved leave, a busy block from their own
-- calendar, or the person has left the company. For each one it suggests the next free times
-- (same person first, then anyone else who does that service), using the same free-slot rules as
-- the booking page. Moving still goes through the existing reschedule. Rules only, no AI.
-- Rebuilt from the Nov 26 "autonomous rescheduling" idea on the existing scheduler tables
-- (the draft made a parallel schema with made-up confidence scores and no tenant checks).
-- Additive only: one new read-only function. Undo: supabase/rollback/1588_scheduler_booking_clashes_down.sql

create or replace function scheduler.booking_clashes(p_tenant uuid, p_days integer)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  r text := scheduler.role_of(p_tenant);
  zone text := scheduler.tz(p_tenant);
  horizon int := least(greatest(coalesce(p_days, 30), 1), 60);
  item record;
  found_rows jsonb := '[]';
  total int := 0;
  sugg jsonb;
  first_day date;
begin
  if r is null then
    raise exception 'Not found';
  end if;

  select count(*) into total from (
    select b.id from scheduler.bookings b
    where b.tenant_id = p_tenant and b.status = 'booked'
      and b.starts_at >= now() and b.starts_at < now() + horizon * interval '1 day'
      and (not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = b.staff_id)
        or exists (select 1 from scheduler.days_off o where o.tenant_id = p_tenant
          and (o.user_id is null or o.user_id = b.staff_id)
          and o.off_date between (b.starts_at at time zone zone)::date and ((b.ends_at - interval '1 second') at time zone zone)::date)
        or scheduler.away_during(p_tenant, b.staff_id, b.starts_at, b.ends_at) is not null)
  ) x;

  for item in
    select c.*, row_number() over (order by c.starts_at, c.id) as n from (
      select b.id, b.service_id, b.staff_id, b.starts_at, b.ends_at,
        coalesce(
          case when not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = b.staff_id)
            then 'That person is no longer in the company' end,
          (select case when o.user_id is null then 'The company is closed that day' else 'That person has a day off' end
              || coalesce(' (' || o.note || ')', '')
            from scheduler.days_off o
            where o.tenant_id = p_tenant and (o.user_id is null or o.user_id = b.staff_id)
              and o.off_date between (b.starts_at at time zone zone)::date and ((b.ends_at - interval '1 second') at time zone zone)::date
            order by o.user_id nulls first, o.off_date limit 1),
          scheduler.away_during(p_tenant, b.staff_id, b.starts_at, b.ends_at)) as reason
      from scheduler.bookings b
      where b.tenant_id = p_tenant and b.status = 'booked'
        and b.starts_at >= now() and b.starts_at < now() + horizon * interval '1 day'
    ) c
    where c.reason is not null
    order by c.starts_at, c.id
    limit 50
  loop
    sugg := '[]';
    -- Suggestions for the first 20 only, to keep the page quick
    if item.n <= 20 then
      first_day := greatest((item.starts_at at time zone zone)::date, (now() at time zone zone)::date);
      with free as (
        select f.slot_start, f.slot_staff, f.slot_staff = item.staff_id as same_person
        from scheduler.free_slots(p_tenant, item.service_id, null, first_day, first_day + 14, false, item.id) f
        where scheduler.away_during(p_tenant, f.slot_staff, f.slot_start, f.slot_start + (item.ends_at - item.starts_at)) is null
      ), picked as (
        (select * from free where same_person order by slot_start limit 2)
        union all
        (select * from free where not same_person order by slot_start limit 1)
      )
      select coalesce(jsonb_agg(jsonb_build_object(
          'start', p.slot_start,
          'date', to_char(p.slot_start at time zone zone, 'YYYY-MM-DD'),
          'time', to_char(p.slot_start at time zone zone, 'HH24:MI'),
          'staff_id', p.slot_staff,
          'staff_name', coalesce(st.display_name, 'Team member'),
          'same_person', p.same_person) order by p.same_person desc, p.slot_start), '[]')
        into sugg
      from picked p
      left join scheduler.staff st on st.tenant_id = p_tenant and st.user_id = p.slot_staff;
    end if;
    found_rows := found_rows || jsonb_build_array(jsonb_build_object(
      'booking', scheduler.booking_json(item.id)::jsonb,
      'reason', item.reason,
      'suggestions', sugg,
      'suggested', item.n <= 20));
  end loop;

  return json_build_object(
    'time_zone', zone,
    'days', horizon,
    'can_edit', r <> 'viewer',
    'total', total,
    'clashes', found_rows);
end;
$$;

revoke all on function scheduler.booking_clashes(uuid, integer) from public, anon;
grant execute on function scheduler.booking_clashes(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
