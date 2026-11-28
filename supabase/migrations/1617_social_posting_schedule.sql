-- 1617: Posting schedule for the social planner.
-- A company sets the weekly times it likes to post (for example Mon/Wed/Fri 09:00 and 17:30, in the
-- company time zone from social.settings). When writing a post, "Next free time" picks the first of
-- those times that is still in the future and has no other post at that minute. Rules only, no AI.
-- Rebuilt from the Nov 26 "god mode social" idea (Buffer-style queue) on the existing social schema
-- (the draft made a second set of social tables, stored tokens in plain text and faked published ids).
-- Additive only: one new table and three new functions. Undo: supabase/rollback/1617_social_posting_schedule_down.sql

create table if not exists social.queue_slots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  weekday smallint not null check (weekday between 0 and 6), -- 0 = Sunday, as extract(dow)
  at_time time(0) not null,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (tenant_id, weekday, at_time)
);
create index if not exists queue_slots_tenant_idx on social.queue_slots (tenant_id);

-- Read and written only through the functions below.
alter table social.queue_slots enable row level security;
revoke all on social.queue_slots from public, anon, authenticated;

-- The weekly times, the company time zone, and whether this person may change them.
create or replace function social.queue_slots_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := social.role_in(p_tenant);
begin
  if v_role is null then raise exception 'Not found'; end if;
  return jsonb_build_object(
    'timezone', coalesce((select s.timezone from social.settings s where s.tenant_id = p_tenant), 'UTC'),
    'can_edit', v_role in ('owner', 'admin'),
    'slots', coalesce((select jsonb_agg(jsonb_build_object('weekday', q.weekday, 'at_time', to_char(q.at_time, 'HH24:MI'))
        order by q.weekday, q.at_time)
      from social.queue_slots q where q.tenant_id = p_tenant), '[]'::jsonb));
end $$;

-- Replace the whole weekly schedule. p_slots: [{"weekday":1,"at_time":"09:00"}, ...]. Owners and admins only.
create or replace function social.queue_slots_save(p_tenant uuid, p_slots jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := social.role_in(p_tenant);
  v_item jsonb;
  v_day int;
  v_time time(0);
begin
  if v_role is null then raise exception 'Not found'; end if;
  if v_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can change the posting schedule' using errcode = '42501';
  end if;
  if p_slots is null or jsonb_typeof(p_slots) <> 'array' then raise exception 'Send a list of times'; end if;
  if jsonb_array_length(p_slots) > 140 then raise exception 'Keep it to 140 times a week or fewer'; end if;

  -- Check everything before changing anything
  for v_item in select * from jsonb_array_elements(p_slots) loop
    if jsonb_typeof(v_item) <> 'object' or coalesce(v_item->>'weekday', '') !~ '^[0-6]$'
       or coalesce(v_item->>'at_time', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
      raise exception 'Each time needs a day (0-6) and a time like 09:30';
    end if;
  end loop;

  delete from social.queue_slots where tenant_id = p_tenant;
  for v_item in select * from jsonb_array_elements(p_slots) loop
    v_day := (v_item->>'weekday')::int;
    v_time := (v_item->>'at_time')::time;
    insert into social.queue_slots (tenant_id, weekday, at_time, created_by)
    values (p_tenant, v_day, v_time, auth.uid())
    on conflict (tenant_id, weekday, at_time) do nothing;
  end loop;
  return social.queue_slots_list(p_tenant);
end $$;

-- The first schedule time from now on that no other post is set for (looks up to 8 weeks ahead).
-- p_post: the post being edited, so its own time doesn't count as taken. Returns {"at": null} when
-- there is no schedule or every time in the window is taken.
create or replace function social.queue_next_slot(p_tenant uuid, p_post uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_tz text;
  v_today date;
  v_at timestamptz;
begin
  if not social.is_member(p_tenant) then raise exception 'Not found'; end if;
  v_tz := coalesce((select s.timezone from social.settings s where s.tenant_id = p_tenant), 'UTC');
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;
  v_today := (now() at time zone v_tz)::date;

  select (d.day + q.at_time) at time zone v_tz into v_at
  from generate_series(v_today, v_today + 55, interval '1 day') as d(day)
  join social.queue_slots q on q.tenant_id = p_tenant and q.weekday = extract(dow from d.day)::int
  where (d.day + q.at_time) at time zone v_tz > now()
    and not exists (
      select 1 from social.posts p
      where p.tenant_id = p_tenant
        and p.id is distinct from p_post
        and p.scheduled_at >= (d.day + q.at_time) at time zone v_tz
        and p.scheduled_at < ((d.day + q.at_time) at time zone v_tz) + interval '1 minute')
  order by 1
  limit 1;

  return jsonb_build_object('at', v_at, 'timezone', v_tz);
end $$;

revoke all on function social.queue_slots_list(uuid) from public, anon;
revoke all on function social.queue_slots_save(uuid, jsonb) from public, anon;
revoke all on function social.queue_next_slot(uuid, uuid) from public, anon;
grant execute on function social.queue_slots_list(uuid) to authenticated;
grant execute on function social.queue_slots_save(uuid, jsonb) to authenticated;
grant execute on function social.queue_next_slot(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
