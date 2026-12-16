-- 8121 Ongoing feedback.
--
-- Feedback any time, not only at review time. Anyone can send a short note to a colleague: praise, a suggestion, or
-- a request for feedback ("How did my presentation go?"). Each note says who can see it:
--   private    the person and the sender only
--   manager    also the person's line manager (so it can feed the next appraisal)
-- Public praise already lives in Kudos (882); this is the private, two-way channel. Owners and admins see counts
-- only, never the text of private notes. A "quiet" list shows people who have had no feedback in 60 days, so
-- managers can fix that. Reused: hr.employees, hr.is_member / hr.is_manager, hr.person_name. Rules only, no AI.

create table if not exists hr.feedback_notes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  from_employee_id uuid not null references hr.employees(id) on delete cascade,
  to_employee_id uuid not null references hr.employees(id) on delete cascade,
  kind text not null check (kind in ('praise', 'suggestion', 'request')),
  visibility text not null default 'private' check (visibility in ('private', 'manager')),
  body text not null check (length(btrim(body)) between 1 and 2000),
  reply_to uuid references hr.feedback_notes(id) on delete cascade,
  created_at timestamptz not null default now(),
  check (from_employee_id <> to_employee_id)
);
create index if not exists feedback_notes_to_idx on hr.feedback_notes (tenant_id, to_employee_id, created_at desc);
create index if not exists feedback_notes_from_idx on hr.feedback_notes (tenant_id, from_employee_id, created_at desc);

-- No direct table access: reads go through hr.feedback_notes_overview, which applies the visibility rules.
alter table hr.feedback_notes enable row level security;
revoke all on hr.feedback_notes from anon, authenticated;

create or replace function hr.fn8121_me(p_tenant uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v uuid;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select id into v from hr.employees where tenant_id = p_tenant and user_id = auth.uid() limit 1;
  return v;
end $$;

create or replace function hr.feedback_notes_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := hr.fn8121_me(p_tenant); v_admin boolean := hr.is_manager(p_tenant);
begin
  return jsonb_build_object(
    'me', v_me, 'is_admin', v_admin,
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id), 'job_title', e.job_title) order by e.first_name)
       from hr.employees e where e.tenant_id = p_tenant and e.end_date is null and e.id is distinct from v_me), '[]'::jsonb),
    'notes', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'visibility', n.visibility, 'body', n.body,
        'from_id', n.from_employee_id, 'from', hr.person_name(n.from_employee_id), 'to_id', n.to_employee_id, 'to', hr.person_name(n.to_employee_id),
        'reply_to', n.reply_to, 'created_at', n.created_at,
        'box', case when n.to_employee_id = v_me then 'received' when n.from_employee_id = v_me then 'sent' else 'team' end)
        order by n.created_at desc)
      from (select * from hr.feedback_notes f
             where f.tenant_id = p_tenant and v_me is not null
               and (f.to_employee_id = v_me or f.from_employee_id = v_me
                    or (f.visibility = 'manager' and exists (select 1 from hr.employees e where e.id = f.to_employee_id and e.manager_id = v_me)))
             order by f.created_at desc limit 300) n), '[]'::jsonb),
    -- People who have had no feedback for 60 days: own reports for a manager, everyone for admins (counts only)
    'quiet', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id), 'last', q.last_at,
        'why', case when q.last_at is null then 'No feedback recorded yet.'
                    else 'Last feedback ' || (current_date - q.last_at::date) || ' days ago.' end) order by q.last_at nulls first)
      from hr.employees e
      cross join lateral (select max(f.created_at) last_at from hr.feedback_notes f where f.to_employee_id = e.id) q
      where e.tenant_id = p_tenant and e.end_date is null and (v_admin or e.manager_id = v_me)
        and (q.last_at is null or q.last_at < now() - interval '60 days')), '[]'::jsonb),
    'counts', jsonb_build_object(
      'last_30_days', (select count(*) from hr.feedback_notes f where f.tenant_id = p_tenant and f.created_at > now() - interval '30 days'),
      'praise', (select count(*) from hr.feedback_notes f where f.tenant_id = p_tenant and f.kind = 'praise' and f.created_at > now() - interval '30 days'),
      'suggestion', (select count(*) from hr.feedback_notes f where f.tenant_id = p_tenant and f.kind = 'suggestion' and f.created_at > now() - interval '30 days'),
      'request', (select count(*) from hr.feedback_notes f where f.tenant_id = p_tenant and f.kind = 'request' and f.created_at > now() - interval '30 days'))
  );
end $$;

create or replace function hr.feedback_note_send(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_me uuid := hr.fn8121_me(p_tenant); v_to uuid := nullif(p_data->>'to_employee_id', '')::uuid;
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'praise'); v_vis text := coalesce(nullif(p_data->>'visibility', ''), 'private');
  v_body text := btrim(left(coalesce(p_data->>'body', ''), 2000)); v_reply uuid := nullif(p_data->>'reply_to', '')::uuid; v_id uuid;
begin
  if v_me is null then raise exception 'Your login is not linked to a staff record yet, so you cannot send feedback'; end if;
  if v_reply is not null then
    select case when f.from_employee_id = v_me then f.to_employee_id else f.from_employee_id end into v_to
      from hr.feedback_notes f where f.id = v_reply and f.tenant_id = p_tenant and v_me in (f.from_employee_id, f.to_employee_id);
    if v_to is null then raise exception 'That note was not found'; end if;
  end if;
  if v_to is null or not exists (select 1 from hr.employees where id = v_to and tenant_id = p_tenant and end_date is null) then raise exception 'Choose who the feedback is for'; end if;
  if v_to = v_me then raise exception 'Choose someone other than yourself'; end if;
  if v_kind not in ('praise', 'suggestion', 'request') then raise exception 'Choose praise, a suggestion or a request'; end if;
  if v_vis not in ('private', 'manager') then raise exception 'Choose who can see it'; end if;
  if v_body = '' then raise exception 'Write the feedback'; end if;
  if (select count(*) from hr.feedback_notes where from_employee_id = v_me and created_at > now() - interval '1 hour') >= 30 then
    raise exception 'You have sent a lot of feedback in the last hour. Try again later';
  end if;
  insert into hr.feedback_notes (tenant_id, from_employee_id, to_employee_id, kind, visibility, body, reply_to)
    values (p_tenant, v_me, v_to, v_kind, v_vis, v_body, v_reply) returning id into v_id;
  return v_id;
end $$;

create or replace function hr.feedback_note_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := hr.fn8121_me(p_tenant);
begin
  delete from hr.feedback_notes where id = p_id and tenant_id = p_tenant and from_employee_id = v_me;
  if not found then raise exception 'You can only delete feedback you sent'; end if;
end $$;

revoke all on function hr.fn8121_me(uuid) from public, anon, authenticated;
revoke all on function hr.feedback_notes_overview(uuid), hr.feedback_note_send(uuid, jsonb), hr.feedback_note_delete(uuid, uuid) from public, anon;
grant execute on function hr.feedback_notes_overview(uuid), hr.feedback_note_send(uuid, jsonb), hr.feedback_note_delete(uuid, uuid) to authenticated;
