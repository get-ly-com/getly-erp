-- 1619: Getly Meetings rooms (LiveKit) and guest links.
-- Meetings can run in Getly's own call room (LiveKit) instead of a Jitsi link. The call itself is
-- not stored here. This migration only answers two questions for the token route
-- (frontend/pages/api/meetings/token.ts), which signs a short-lived LiveKit token with a server-only key:
--   1. A signed-in person: may they join this meeting's room, and under what name? (members of the
--      meeting's company only, viewers included)
--   2. A guest with a link: is the code valid for a meeting that is on now? (the code is the only input,
--      and the answer is the room name and nothing else)
-- Each meeting can have one guest link: a random 144-bit code that members (not viewers) can make,
-- reset (the old link stops working), turn off or on, and give an expiry.
-- Additive only: one new table and four new functions. Undo: supabase/rollback/1619_meeting_live_rooms_down.sql

create table if not exists scheduler.meeting_guest_links (
  meeting_id uuid primary key references scheduler.meetings(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  code text not null unique check (code ~ '^[A-Za-z0-9_-]{24}$'),
  enabled boolean not null default true,
  expires_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists meeting_guest_links_tenant_idx on scheduler.meeting_guest_links (tenant_id);

-- Read and written only through the functions below.
alter table scheduler.meeting_guest_links enable row level security;
revoke all on scheduler.meeting_guest_links from public, anon, authenticated;

-- 18 random bytes as URL-safe base64: 24 characters, 144 bits.
create or replace function scheduler.new_guest_code()
returns text language sql volatile security definer set search_path to '' as $$
  select translate(encode(extensions.gen_random_bytes(18), 'base64'), '+/', '-_');
$$;

-- The guest link of one meeting as members see it (null when there is none).
create or replace function scheduler.guest_link_json(p_meeting uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('code', g.code, 'enabled', g.enabled, 'expires_at', g.expires_at,
    'active', g.enabled and (g.expires_at is null or g.expires_at > now()))
  from scheduler.meeting_guest_links g where g.meeting_id = p_meeting;
$$;

-- Room details for a signed-in member of the meeting's company. Viewers may join; only other roles
-- may manage the guest link. Refuses anyone outside the company with "Not found".
create or replace function scheduler.meeting_room(p_tenant uuid, p_meeting uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := scheduler.role_of(p_tenant);
  m scheduler.meetings;
  v_name text;
begin
  if auth.uid() is null or v_role is null then raise exception 'Not found'; end if;
  select * into m from scheduler.meetings mt where mt.id = p_meeting and mt.tenant_id = p_tenant;
  if m.id is null then raise exception 'Not found'; end if;
  if m.status = 'cancelled' then raise exception 'This meeting was cancelled'; end if;

  select coalesce(nullif(btrim(st.display_name), ''), nullif(split_part(u.email, '@', 1), ''), 'Team member')
    into v_name
  from auth.users u
  left join scheduler.staff st on st.tenant_id = p_tenant and st.user_id = u.id
  where u.id = auth.uid();

  return jsonb_build_object(
    'room', 'getly-' || m.id::text,
    'identity', auth.uid()::text,
    'name', left(coalesce(v_name, 'Team member'), 80),
    'role', v_role,
    'is_host', m.host_id is not distinct from auth.uid(),
    'can_manage', v_role <> 'viewer',
    'title', m.title,
    'starts_at', m.starts_at,
    'duration_minutes', m.duration_minutes,
    'ends_at', m.starts_at + m.duration_minutes * interval '1 minute',
    'fallback_url', m.room_url,
    'contacts', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.name)
      from scheduler.meeting_contacts mc join crm.contacts c on c.id = mc.contact_id and c.tenant_id = p_tenant
      where mc.meeting_id = m.id), '[]'::jsonb),
    'guest_link', scheduler.guest_link_json(m.id));
end;
$$;

-- Make, reset, turn off or on, or set the expiry of a meeting's guest link. Not for viewers.
-- p_action: 'create' (keeps an existing code), 'reset' (new code, the old link stops working),
-- 'off', 'on', 'expiry' (sets p_expires_at; null means no expiry).
create or replace function scheduler.set_meeting_guest_link(p_tenant uuid, p_meeting uuid, p_action text, p_expires_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  m scheduler.meetings;
begin
  perform scheduler.require_staff(p_tenant);
  select * into m from scheduler.meetings mt where mt.id = p_meeting and mt.tenant_id = p_tenant for update;
  if m.id is null then raise exception 'Not found'; end if;
  if p_action not in ('create', 'reset', 'off', 'on', 'expiry') then raise exception 'Unknown guest link action'; end if;
  if m.status = 'cancelled' and p_action in ('create', 'reset', 'on') then raise exception 'This meeting was cancelled'; end if;
  if p_action = 'expiry' and p_expires_at is not null and p_expires_at <= now() then raise exception 'Choose an expiry in the future'; end if;

  if p_action in ('create', 'reset') then
    insert into scheduler.meeting_guest_links (meeting_id, tenant_id, code, created_by)
    values (m.id, p_tenant, scheduler.new_guest_code(), auth.uid())
    on conflict (meeting_id) do update
      set code = case when p_action = 'reset' then excluded.code else scheduler.meeting_guest_links.code end,
          enabled = case when p_action = 'reset' then true else scheduler.meeting_guest_links.enabled end,
          updated_at = now();
  elsif not exists (select 1 from scheduler.meeting_guest_links g where g.meeting_id = m.id) then
    raise exception 'This meeting has no guest link yet';
  elsif p_action in ('off', 'on') then
    update scheduler.meeting_guest_links set enabled = (p_action = 'on'), updated_at = now() where meeting_id = m.id;
  else
    update scheduler.meeting_guest_links set expires_at = p_expires_at, updated_at = now() where meeting_id = m.id;
  end if;
  return scheduler.guest_link_json(m.id);
end;
$$;

-- For the public guest page (called as anon by the token route). Takes only the code and returns only
-- the room name, for a meeting that is on now: scheduled, from a day before its start until six hours
-- after its planned end, link on and not expired. Every refusal reads the same, so codes can't be probed.
create or replace function public.meeting_guest_room(p_code text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_room text;
begin
  if p_code is null or p_code !~ '^[A-Za-z0-9_-]{24}$' then raise exception 'This meeting link isn’t active'; end if;
  select 'getly-' || m.id::text into v_room
  from scheduler.meeting_guest_links g
  join scheduler.meetings m on m.id = g.meeting_id and m.tenant_id = g.tenant_id
  where g.code = p_code and g.enabled and (g.expires_at is null or g.expires_at > now())
    and m.status = 'scheduled'
    and now() >= m.starts_at - interval '1 day'
    and now() < m.starts_at + m.duration_minutes * interval '1 minute' + interval '6 hours';
  if v_room is null then raise exception 'This meeting link isn’t active'; end if;
  return jsonb_build_object('room', v_room);
end;
$$;

revoke all on function scheduler.new_guest_code() from public, anon, authenticated;
revoke all on function scheduler.guest_link_json(uuid) from public, anon, authenticated;
revoke all on function scheduler.meeting_room(uuid, uuid) from public, anon;
revoke all on function scheduler.set_meeting_guest_link(uuid, uuid, text, timestamptz) from public, anon;
revoke all on function public.meeting_guest_room(text) from public;
grant execute on function scheduler.meeting_room(uuid, uuid) to authenticated;
grant execute on function scheduler.set_meeting_guest_link(uuid, uuid, text, timestamptz) to authenticated;
grant execute on function public.meeting_guest_room(text) to anon, authenticated;

notify pgrst, 'reload schema';
