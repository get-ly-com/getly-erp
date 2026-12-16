-- 8351 Attestations.
--
-- Ask named people to confirm a statement ("I have followed the expenses policy this quarter", "No conflicts to
-- declare", a SOX sub-certification "the controls in my area worked") and keep their signed answer.
-- Policy acknowledgements already exist (grc.acknowledge_policy on the Policies screen) and are not rebuilt.
--   grc.attestations           the statement, due date, period, optional control it backs
--   grc.attestation_responses  one row per person asked: pending, confirmed or exception (with an explanation)
--   grc.at8351_list / at8351_save / at8351_respond / at8351_delete
-- Rules: an exception needs a reason; a person can only answer for themselves; an answer is final once given.
-- Read: members see campaigns they were asked on; owners/admins/accountants see all. Needs 8350 (role helpers).

create table if not exists grc.attestations (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  title       text not null check (length(btrim(title)) between 1 and 200),
  statement   text not null check (length(btrim(statement)) between 1 and 4000),
  period      text not null default '' check (length(period) <= 60),
  due_on      date,
  control_id  uuid references grc.controls(id) on delete set null,
  created_at  timestamptz not null default now(),
  created_by  uuid default auth.uid()
);
create table if not exists grc.attestation_responses (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  attestation_id uuid not null references grc.attestations(id) on delete cascade,
  user_id        uuid not null references auth.users(id) on delete cascade,
  answer         text not null default 'pending' check (answer in ('pending', 'confirmed', 'exception')),
  comment        text not null default '' check (length(comment) <= 2000),
  answered_at    timestamptz,
  unique (attestation_id, user_id)
);
create index if not exists attestation_responses_user_idx on grc.attestation_responses (tenant_id, user_id, answer);

alter table grc.attestations enable row level security;
alter table grc.attestation_responses enable row level security;
revoke all on grc.attestations, grc.attestation_responses from public, anon;
grant select on grc.attestations, grc.attestation_responses to authenticated;

drop policy if exists attestations_member_read on grc.attestations;
create policy attestations_member_read on grc.attestations for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = attestations.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists attestation_responses_read on grc.attestation_responses;
create policy attestation_responses_read on grc.attestation_responses for select to authenticated
  using (user_id = (select auth.uid())
         or exists (select 1 from public.tenant_members m where m.tenant_id = attestation_responses.tenant_id
                    and m.user_id = (select auth.uid()) and m.role in ('owner', 'admin', 'accountant')));

create or replace function grc.at8351_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_me uuid := auth.uid(); v_mgr boolean;
begin
  perform grc.cg8350_role(p_tenant, false);
  v_mgr := exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_me and m.role in ('owner', 'admin', 'accountant'));
  return jsonb_build_object(
    'can_manage', v_mgr,
    'people', grc.cg8350_people(p_tenant),
    'controls', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) order by c.title), '[]') from grc.controls c where c.tenant_id = p_tenant),
    'mine', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'statement', a.statement, 'period', a.period,
               'due_on', a.due_on, 'answer', r.answer, 'comment', r.comment, 'answered_at', r.answered_at) order by r.answer = 'pending' desc, a.due_on nulls last), '[]')
               from grc.attestation_responses r join grc.attestations a on a.id = r.attestation_id
              where r.tenant_id = p_tenant and r.user_id = v_me),
    'campaigns', case when not v_mgr then '[]'::jsonb else (
      select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'statement', a.statement, 'period', a.period, 'due_on', a.due_on,
               'control_id', a.control_id, 'control', c.title,
               'asked', (select count(*) from grc.attestation_responses r where r.attestation_id = a.id),
               'confirmed', (select count(*) from grc.attestation_responses r where r.attestation_id = a.id and r.answer = 'confirmed'),
               'exceptions', (select count(*) from grc.attestation_responses r where r.attestation_id = a.id and r.answer = 'exception'),
               'late', case when a.due_on < current_date then (select count(*) from grc.attestation_responses r where r.attestation_id = a.id and r.answer = 'pending') else 0 end,
               'responses', (select coalesce(jsonb_agg(jsonb_build_object('user_id', r.user_id,
                               'name', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email), 'answer', r.answer,
                               'comment', r.comment, 'answered_at', r.answered_at) order by r.answer, u.email), '[]')
                             from grc.attestation_responses r join auth.users u on u.id = r.user_id where r.attestation_id = a.id))
             order by a.created_at desc), '[]')
        from grc.attestations a left join grc.controls c on c.id = a.control_id where a.tenant_id = p_tenant) end);
end $$;

-- Create a campaign and ask the given people. p_data: title, statement, period, due_on, control_id; p_people: uuid[]
create or replace function grc.at8351_save(p_tenant uuid, p_data jsonb, p_people uuid[])
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_control uuid := nullif(p_data->>'control_id', '')::uuid;
begin
  perform grc.cg8350_role(p_tenant, true);
  if coalesce(array_length(p_people, 1), 0) = 0 then raise exception 'Pick at least one person to ask'; end if;
  if exists (select 1 from unnest(p_people) p where not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = p)) then
    raise exception 'Everyone asked must be a member of this company';
  end if;
  if v_control is not null and not exists (select 1 from grc.controls c where c.id = v_control and c.tenant_id = p_tenant) then
    raise exception 'That control was not found';
  end if;
  insert into grc.attestations (tenant_id, title, statement, period, due_on, control_id)
  values (p_tenant, btrim(p_data->>'title'), btrim(p_data->>'statement'), coalesce(p_data->>'period', ''), nullif(p_data->>'due_on', '')::date, v_control)
  returning id into v_id;
  insert into grc.attestation_responses (tenant_id, attestation_id, user_id)
  select distinct p_tenant, v_id, p from unnest(p_people) p;
  return v_id;
end $$;

create or replace function grc.at8351_respond(p_tenant uuid, p_attestation uuid, p_answer text, p_comment text)
returns void language plpgsql security definer set search_path to '' as $$
declare v_row grc.attestation_responses;
begin
  perform grc.cg8350_role(p_tenant, false);
  if p_answer not in ('confirmed', 'exception') then raise exception 'Answer must be confirm or exception'; end if;
  if p_answer = 'exception' and length(btrim(coalesce(p_comment, ''))) < 5 then
    raise exception 'Please explain the exception in a few words';
  end if;
  select * into v_row from grc.attestation_responses
   where tenant_id = p_tenant and attestation_id = p_attestation and user_id = auth.uid() for update;
  if v_row.id is null then raise exception 'You were not asked on this one'; end if;
  if v_row.answer <> 'pending' then raise exception 'You have already answered this one'; end if;
  update grc.attestation_responses set answer = p_answer, comment = coalesce(btrim(p_comment), ''), answered_at = now() where id = v_row.id;
end $$;

create or replace function grc.at8351_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, true);
  if exists (select 1 from grc.attestation_responses r where r.attestation_id = p_id and r.answer <> 'pending') then
    raise exception 'Someone has already answered, so this is kept as a record';
  end if;
  delete from grc.attestations where id = p_id and tenant_id = p_tenant;
end $$;

revoke all on function grc.at8351_list(uuid), grc.at8351_save(uuid, jsonb, uuid[]), grc.at8351_respond(uuid, uuid, text, text),
  grc.at8351_delete(uuid, uuid) from public, anon;
grant execute on function grc.at8351_list(uuid), grc.at8351_save(uuid, jsonb, uuid[]), grc.at8351_respond(uuid, uuid, text, text),
  grc.at8351_delete(uuid, uuid) to authenticated;
