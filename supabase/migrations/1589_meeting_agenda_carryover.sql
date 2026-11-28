-- 1589: Meeting agenda, decisions and carry-over.
-- Each meeting gets a short agenda (topic, minutes, what was decided). Opening a meeting also shows
-- the open action items and the decisions from the last meeting with the same contacts or the same
-- title, so a follow-up starts where the last one stopped. Rules only, no AI.
-- Rebuilt from the Nov 26 "meeting godmode" idea (pre-reads, decision tracking) on the existing
-- scheduler.meetings / scheduler.meeting_actions tables. The draft made a second "meetings" schema,
-- hard-coded scores and checked no company membership.
-- Additive only: one new table and two new functions. Undo: supabase/rollback/1589_meeting_agenda_carryover_down.sql

create table if not exists scheduler.meeting_agenda_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  meeting_id uuid not null references scheduler.meetings(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 200),
  minutes integer check (minutes between 1 and 480),
  outcome text check (length(outcome) <= 1000),
  sort integer not null default 0,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists meeting_agenda_items_meeting_idx on scheduler.meeting_agenda_items (meeting_id, sort);
create index if not exists meeting_agenda_items_tenant_idx on scheduler.meeting_agenda_items (tenant_id);

-- Read and written only through the functions below.
alter table scheduler.meeting_agenda_items enable row level security;
revoke all on scheduler.meeting_agenda_items from public, anon, authenticated;

-- Agenda for one meeting, plus what carries over from earlier meetings that share a contact or the title.
create or replace function scheduler.meeting_prep(p_tenant uuid, p_meeting uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text;
  m scheduler.meetings;
  v_contacts uuid[];
  v_prev scheduler.meetings;
begin
  select tm.role into v_role from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = auth.uid();
  if v_role is null then raise exception 'Not found'; end if;
  select * into m from scheduler.meetings mt where mt.id = p_meeting and mt.tenant_id = p_tenant;
  if m.id is null then raise exception 'Not found'; end if;

  select coalesce(array_agg(mc.contact_id), '{}') into v_contacts
  from scheduler.meeting_contacts mc where mc.meeting_id = p_meeting and mc.tenant_id = p_tenant;

  -- Last earlier meeting, not cancelled, with a shared contact or the same title
  select o.* into v_prev from scheduler.meetings o
  where o.tenant_id = p_tenant and o.id <> p_meeting and o.starts_at < m.starts_at and o.status <> 'cancelled'
    and (lower(btrim(o.title)) = lower(btrim(m.title))
         or exists (select 1 from scheduler.meeting_contacts oc where oc.meeting_id = o.id and oc.contact_id = any (v_contacts)))
  order by o.starts_at desc limit 1;

  return jsonb_build_object(
    'can_edit', v_role <> 'viewer',
    'duration_minutes', m.duration_minutes,
    'agenda', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'minutes', a.minutes, 'outcome', a.outcome)
        order by a.sort, a.created_at)
      from scheduler.meeting_agenda_items a where a.meeting_id = p_meeting and a.tenant_id = p_tenant), '[]'::jsonb),
    'previous', case when v_prev.id is null then null else jsonb_build_object(
      'id', v_prev.id, 'title', v_prev.title, 'starts_at', v_prev.starts_at, 'notes', v_prev.notes,
      'decisions', coalesce((select jsonb_agg(jsonb_build_object('title', a.title, 'outcome', a.outcome) order by a.sort, a.created_at)
        from scheduler.meeting_agenda_items a
        where a.meeting_id = v_prev.id and a.tenant_id = p_tenant and nullif(btrim(coalesce(a.outcome, '')), '') is not null), '[]'::jsonb)) end,
    -- Open actions from earlier meetings with a shared contact or the same title, or on one of this meeting's contacts
    'carried', coalesce((select jsonb_agg(x.j order by x.due_on nulls last, x.created_at) from (
        select jsonb_build_object('id', a.id, 'title', a.title, 'due_on', a.due_on, 'contact_id', a.contact_id, 'contact', c.name,
          'meeting_id', o.id, 'meeting', o.title, 'meeting_at', o.starts_at) j, a.due_on, a.created_at
        from scheduler.meeting_actions a
        join scheduler.meetings o on o.id = a.meeting_id and o.tenant_id = p_tenant
        left join crm.contacts c on c.id = a.contact_id and c.tenant_id = p_tenant
        where a.tenant_id = p_tenant and a.done_at is null and a.meeting_id <> p_meeting and o.starts_at < m.starts_at
          and (lower(btrim(o.title)) = lower(btrim(m.title))
               or a.contact_id = any (v_contacts)
               or exists (select 1 from scheduler.meeting_contacts oc where oc.meeting_id = o.id and oc.contact_id = any (v_contacts)))
        order by a.due_on nulls last, a.created_at
        limit 30) x), '[]'::jsonb));
end;
$$;

-- Replaces the meeting's agenda. Items sent back with their id are kept; items left out are removed.
create or replace function scheduler.save_meeting_agenda(p_tenant uuid, p_meeting uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  item jsonb;
  n int := 0;
  keep uuid[] := '{}';
  v_id uuid;
  v_title text;
  v_minutes int;
  v_outcome text;
begin
  if not exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = auth.uid() and tm.role <> 'viewer') then
    raise exception 'Your role can only view this company';
  end if;
  if not exists (select 1 from scheduler.meetings mt where mt.id = p_meeting and mt.tenant_id = p_tenant) then raise exception 'Not found'; end if;
  if jsonb_typeof(coalesce(p_items, '[]'::jsonb)) <> 'array' then raise exception 'The agenda must be a list'; end if;
  if jsonb_array_length(coalesce(p_items, '[]'::jsonb)) > 30 then raise exception 'Up to 30 agenda items per meeting'; end if;

  for item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_title := btrim(coalesce(item->>'title', ''));
    if v_title = '' then continue; end if;
    if length(v_title) > 200 then raise exception 'Agenda items can be up to 200 characters'; end if;
    v_minutes := nullif(item->>'minutes', '')::int;
    if v_minutes is not null and (v_minutes < 1 or v_minutes > 480) then raise exception 'Minutes must be between 1 and 480'; end if;
    v_outcome := nullif(btrim(coalesce(item->>'outcome', '')), '');
    if length(v_outcome) > 1000 then raise exception 'What was decided can be up to 1,000 characters'; end if;
    n := n + 1;
    v_id := nullif(item->>'id', '')::uuid;
    if v_id is not null and exists (select 1 from scheduler.meeting_agenda_items a where a.id = v_id and a.tenant_id = p_tenant and a.meeting_id = p_meeting) then
      update scheduler.meeting_agenda_items set title = v_title, minutes = v_minutes, outcome = v_outcome, sort = n where id = v_id;
    else
      insert into scheduler.meeting_agenda_items (tenant_id, meeting_id, title, minutes, outcome, sort, created_by)
      values (p_tenant, p_meeting, v_title, v_minutes, v_outcome, n, auth.uid())
      returning id into v_id;
    end if;
    keep := keep || v_id;
  end loop;

  delete from scheduler.meeting_agenda_items a where a.tenant_id = p_tenant and a.meeting_id = p_meeting and not (a.id = any (keep));
  return jsonb_build_object('items', n);
end;
$$;

revoke all on function scheduler.meeting_prep(uuid, uuid) from public, anon;
revoke all on function scheduler.save_meeting_agenda(uuid, uuid, jsonb) from public, anon;
grant execute on function scheduler.meeting_prep(uuid, uuid) to authenticated;
grant execute on function scheduler.save_meeting_agenda(uuid, uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';
