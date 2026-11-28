-- 1615: Saved messages in Team chat ("save for later").
-- Anyone can save a message from a conversation they are in, optionally with a "remind me" time,
-- and find it again under Team chat > Saved. Saved items are private to the person who saved them.
-- Rebuilt from the Nov 26 "chat clone" idea (starred messages / bookmarks). The draft made a second
-- set of chat tables and API routes that trusted x-tenant-id / x-user-id headers with the service key,
-- so anyone could read any company's messages. This version sits on the existing discuss schema.
--
-- Privacy: saving never widens who can read a message. A message is only returned while you are still
-- a member of its conversation (discuss.is_member_of, which also checks company membership). If you
-- leave a private channel, its saved messages stop showing until you are added back.
-- Reminders are shown as "Due" in the Saved list; nothing is sent.
--
-- Additive only: one new table and new functions. Undo: supabase/rollback/1615_discuss_saved_messages_down.sql

create table if not exists discuss.saved (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null,
  message_id bigint not null references discuss.messages(id) on delete cascade,
  channel_id uuid not null references discuss.channels(id) on delete cascade,
  remind_at timestamptz,
  done_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (user_id, message_id)
);
create index if not exists saved_tenant_user_idx on discuss.saved (tenant_id, user_id, created_at desc);
create index if not exists saved_message_idx on discuss.saved (message_id);
create index if not exists saved_channel_idx on discuss.saved (channel_id);

-- Read and written only through the functions below.
alter table discuss.saved enable row level security;
revoke all on discuss.saved from public, anon, authenticated;

-- Save a message (or change its reminder). Saving an item you'd marked done brings it back.
create or replace function discuss.save_message(p_tenant uuid, p_message bigint, p_remind_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_user uuid := discuss.require_user();
  v_message discuss.messages;
begin
  if not discuss.in_tenant(p_tenant) then raise exception 'Not found'; end if;
  select * into v_message from discuss.messages where id = p_message and tenant_id = p_tenant;
  if not found or not discuss.is_member_of(v_message.channel_id) then
    raise exception 'That message wasn''t found, or you''re not in that conversation';
  end if;
  if v_message.deleted_at is not null or v_message.kind <> 'text' then
    raise exception 'That message was removed';
  end if;
  if p_remind_at is not null and p_remind_at > now() + interval '1 year' then
    raise exception 'Pick a reminder within the next year';
  end if;
  if not exists (select 1 from discuss.saved where user_id = v_user and message_id = p_message)
     and (select count(*) from discuss.saved where user_id = v_user and tenant_id = p_tenant) >= 1000 then
    raise exception 'You can save up to 1,000 messages. Remove some you no longer need first.';
  end if;
  insert into discuss.saved (tenant_id, user_id, message_id, channel_id, remind_at)
    values (p_tenant, v_user, p_message, v_message.channel_id, p_remind_at)
    on conflict (user_id, message_id) do update set remind_at = excluded.remind_at, done_at = null;
  return jsonb_build_object('saved', true, 'message_id', p_message, 'remind_at', p_remind_at);
end;
$$;

-- Remove a saved message. Works even if you've since left the conversation (it's your own list).
create or replace function discuss.unsave_message(p_tenant uuid, p_message bigint)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_user uuid := discuss.require_user();
begin
  if not discuss.in_tenant(p_tenant) then raise exception 'Not found'; end if;
  delete from discuss.saved where user_id = v_user and tenant_id = p_tenant and message_id = p_message;
  return jsonb_build_object('saved', false, 'message_id', p_message);
end;
$$;

-- Mark a saved message done (moves it to the Done list) or back to in progress.
create or replace function discuss.set_saved_done(p_tenant uuid, p_message bigint, p_done boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_user uuid := discuss.require_user();
begin
  if not discuss.in_tenant(p_tenant) then raise exception 'Not found'; end if;
  update discuss.saved set done_at = case when p_done then coalesce(done_at, now()) end
    where user_id = v_user and tenant_id = p_tenant and message_id = p_message;
  if not found then raise exception 'That saved message wasn''t found'; end if;
  return jsonb_build_object('message_id', p_message, 'done', p_done);
end;
$$;

-- Your saved messages, in progress (default) or done. Due reminders first, then newest saved.
-- Only messages from conversations you are still in are returned.
create or replace function discuss.my_saved(p_tenant uuid, p_done boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_user uuid := discuss.require_user();
begin
  if not discuss.in_tenant(p_tenant) then raise exception 'Not found'; end if;
  return coalesce((
    select jsonb_agg(discuss.message_json(m) || jsonb_build_object(
             'channel_name', c.name, 'channel_kind', c.kind,
             'author', discuss.display_name(p_tenant, m.user_id),
             'saved_at', s.created_at, 'remind_at', s.remind_at, 'done_at', s.done_at,
             'due', s.done_at is null and s.remind_at is not null and s.remind_at <= now())
           order by (s.done_at is null and s.remind_at is not null and s.remind_at <= now()) desc,
                    coalesce(s.done_at, s.created_at) desc)
    from discuss.saved s
    join discuss.messages m on m.id = s.message_id and m.tenant_id = p_tenant
    join discuss.channels c on c.id = s.channel_id and c.tenant_id = p_tenant
    where s.user_id = v_user and s.tenant_id = p_tenant
      and (s.done_at is not null) = coalesce(p_done, false)
      and discuss.is_member_of(s.channel_id)
  ), '[]'::jsonb);
end;
$$;

-- Which messages in one conversation you've saved (in progress), so the message toolbar can show it.
create or replace function discuss.saved_in(p_tenant uuid, p_channel uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_user uuid := discuss.require_user();
begin
  if not discuss.in_tenant(p_tenant) then raise exception 'Not found'; end if;
  if not discuss.is_member_of(p_channel) then
    raise exception 'That conversation wasn''t found, or you''re not in it';
  end if;
  return coalesce((select jsonb_agg(s.message_id order by s.message_id)
    from discuss.saved s
    where s.user_id = v_user and s.tenant_id = p_tenant and s.channel_id = p_channel and s.done_at is null), '[]'::jsonb);
end;
$$;

revoke all on function discuss.save_message(uuid, bigint, timestamptz) from public, anon;
revoke all on function discuss.unsave_message(uuid, bigint) from public, anon;
revoke all on function discuss.set_saved_done(uuid, bigint, boolean) from public, anon;
revoke all on function discuss.my_saved(uuid, boolean) from public, anon;
revoke all on function discuss.saved_in(uuid, uuid) from public, anon;
grant execute on function discuss.save_message(uuid, bigint, timestamptz) to authenticated;
grant execute on function discuss.unsave_message(uuid, bigint) to authenticated;
grant execute on function discuss.set_saved_done(uuid, bigint, boolean) to authenticated;
grant execute on function discuss.my_saved(uuid, boolean) to authenticated;
grant execute on function discuss.saved_in(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
