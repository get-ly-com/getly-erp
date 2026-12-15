-- 8300 Resource Planning: skills and planned demand.
--
-- Gives Resource Planning (Projects > Workload) the facts the 8301 reports need:
--   projects.rp_person_skills  what each person in the company can do, with a level 1 (learning) to 5 (expert)
--   projects.rp_task_skills    which skills an open task needs, and the lowest level that will do
--   projects.rp_demand         work the company expects but has no tasks for yet ("40 hours of welding in week of 5 Jan")
-- People are company members (public.tenant_members); tasks are projects.tasks. Rules only, no AI.
-- Anyone in the company can read; only managers (projects.is_manager) can change skills, task needs or demand.
-- Tables are read and written through the functions below only (RLS on, no direct grants).

create table if not exists projects.rp_person_skills (
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  skill      text not null check (length(skill) between 1 and 60),
  level      int  not null check (level between 1 and 5),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, user_id, skill)
);
create index if not exists ix_rp_person_skills_skill on projects.rp_person_skills (tenant_id, skill);

create table if not exists projects.rp_task_skills (
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  task_id    uuid not null references projects.tasks(id) on delete cascade,
  skill      text not null check (length(skill) between 1 and 60),
  min_level  int  not null default 2 check (min_level between 1 and 5),
  primary key (tenant_id, task_id, skill)
);
create index if not exists ix_rp_task_skills_task on projects.rp_task_skills (task_id);

create table if not exists projects.rp_demand (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  skill      text not null check (length(skill) between 1 and 60),
  week_start date not null,
  hours      numeric not null check (hours > 0 and hours <= 10000),
  note       text check (note is null or length(note) <= 300),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists ix_rp_demand_tenant on projects.rp_demand (tenant_id, week_start);

alter table projects.rp_person_skills enable row level security;
alter table projects.rp_task_skills enable row level security;
alter table projects.rp_demand enable row level security;
revoke all on projects.rp_person_skills, projects.rp_task_skills, projects.rp_demand from public, anon, authenticated;

drop policy if exists rp_person_skills_read on projects.rp_person_skills;
create policy rp_person_skills_read on projects.rp_person_skills for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = rp_person_skills.tenant_id and m.user_id = auth.uid()));
drop policy if exists rp_task_skills_read on projects.rp_task_skills;
create policy rp_task_skills_read on projects.rp_task_skills for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = rp_task_skills.tenant_id and m.user_id = auth.uid()));
drop policy if exists rp_demand_read on projects.rp_demand;
create policy rp_demand_read on projects.rp_demand for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = rp_demand.tenant_id and m.user_id = auth.uid()));

create or replace function projects.rp8300_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then
    raise exception 'Only managers can change resource plans' using errcode = '42501';
  end if;
end $$;

create or replace function projects.rp8300_clean(p_skill text)
returns text language sql immutable set search_path to '' as $$
  select nullif(initcap(lower(regexp_replace(btrim(coalesce(p_skill, '')), '\s+', ' ', 'g'))), '')
$$;

-- Everything the Skills screen shows: people, their skills, task needs, planned demand.
create or replace function projects.rp_skills_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  return jsonb_build_object(
    'is_manager', projects.is_manager(p_tenant),
    'people', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', m.user_id, 'name', coalesce(u.raw_user_meta_data->>'full_name', u.email),
        'skills', coalesce((select jsonb_agg(jsonb_build_object('skill', s.skill, 'level', s.level) order by s.level desc, s.skill)
                              from projects.rp_person_skills s where s.tenant_id = p_tenant and s.user_id = m.user_id), '[]'::jsonb))
        order by coalesce(u.raw_user_meta_data->>'full_name', u.email))
      from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant), '[]'::jsonb),
    'skills', coalesce((select jsonb_agg(distinct s.skill) from projects.rp_person_skills s where s.tenant_id = p_tenant), '[]'::jsonb),
    'tasks', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'project', p.name,
        'needs', coalesce((select jsonb_agg(jsonb_build_object('skill', k.skill, 'min_level', k.min_level) order by k.skill)
                             from projects.rp_task_skills k where k.task_id = t.id and k.tenant_id = p_tenant), '[]'::jsonb))
        order by t.due_date nulls last, t.title)
      from projects.tasks t left join projects.projects p on p.id = t.project_id
     where t.tenant_id = p_tenant and t.done_at is null), '[]'::jsonb),
    'demand', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'skill', d.skill, 'week_start', d.week_start,
        'hours', d.hours, 'note', d.note) order by d.week_start, d.skill)
      from projects.rp_demand d where d.tenant_id = p_tenant and d.week_start >= current_date - 7), '[]'::jsonb));
end $$;

-- Add or change one skill on a person; level null removes it.
create or replace function projects.rp_set_person_skill(p_tenant uuid, p_user uuid, p_skill text, p_level int)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_skill text := projects.rp8300_clean(p_skill);
begin
  perform projects.rp8300_manager(p_tenant);
  if v_skill is null or length(v_skill) > 60 then raise exception 'Type a skill name (up to 60 letters)'; end if;
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = p_user) then
    raise exception 'That person is not in this company';
  end if;
  if p_level is null then
    delete from projects.rp_person_skills where tenant_id = p_tenant and user_id = p_user and skill = v_skill;
    return jsonb_build_object('success', true, 'removed', true);
  end if;
  if p_level not between 1 and 5 then raise exception 'Level must be 1 to 5'; end if;
  insert into projects.rp_person_skills (tenant_id, user_id, skill, level, updated_by)
  values (p_tenant, p_user, v_skill, p_level, auth.uid())
  on conflict (tenant_id, user_id, skill) do update set level = excluded.level, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('success', true);
end $$;

-- Say which skill a task needs; min level null removes it.
create or replace function projects.rp_set_task_skill(p_tenant uuid, p_task uuid, p_skill text, p_min_level int)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_skill text := projects.rp8300_clean(p_skill);
begin
  perform projects.rp8300_manager(p_tenant);
  if v_skill is null or length(v_skill) > 60 then raise exception 'Type a skill name (up to 60 letters)'; end if;
  if not exists (select 1 from projects.tasks t where t.id = p_task and t.tenant_id = p_tenant) then
    raise exception 'Task not found';
  end if;
  if p_min_level is null then
    delete from projects.rp_task_skills where tenant_id = p_tenant and task_id = p_task and skill = v_skill;
    return jsonb_build_object('success', true, 'removed', true);
  end if;
  if p_min_level not between 1 and 5 then raise exception 'Level must be 1 to 5'; end if;
  insert into projects.rp_task_skills (tenant_id, task_id, skill, min_level) values (p_tenant, p_task, v_skill, p_min_level)
  on conflict (tenant_id, task_id, skill) do update set min_level = excluded.min_level;
  return jsonb_build_object('success', true);
end $$;

-- Add planned demand (p_id null) or remove it (p_remove true).
create or replace function projects.rp_set_demand(p_tenant uuid, p_id uuid, p_skill text, p_week date, p_hours numeric,
                                                  p_note text, p_remove boolean default false)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_skill text := projects.rp8300_clean(p_skill);
begin
  perform projects.rp8300_manager(p_tenant);
  if coalesce(p_remove, false) then
    delete from projects.rp_demand where id = p_id and tenant_id = p_tenant;
    return jsonb_build_object('success', true, 'removed', true);
  end if;
  if v_skill is null or length(v_skill) > 60 then raise exception 'Type a skill name (up to 60 letters)'; end if;
  if p_week is null then raise exception 'Choose a week'; end if;
  if p_hours is null or p_hours <= 0 or p_hours > 10000 then raise exception 'Hours must be between 1 and 10,000'; end if;
  insert into projects.rp_demand (tenant_id, skill, week_start, hours, note, created_by)
  values (p_tenant, v_skill, (date_trunc('week', p_week))::date, p_hours, nullif(left(btrim(coalesce(p_note, '')), 300), ''), auth.uid());
  return jsonb_build_object('success', true);
end $$;

revoke all on function projects.rp8300_manager(uuid), projects.rp8300_clean(text) from public, anon, authenticated;
revoke all on function projects.rp_skills_overview(uuid), projects.rp_set_person_skill(uuid, uuid, text, int),
  projects.rp_set_task_skill(uuid, uuid, text, int), projects.rp_set_demand(uuid, uuid, text, date, numeric, text, boolean)
  from public, anon;
grant execute on function projects.rp_skills_overview(uuid), projects.rp_set_person_skill(uuid, uuid, text, int),
  projects.rp_set_task_skill(uuid, uuid, text, int), projects.rp_set_demand(uuid, uuid, text, date, numeric, text, boolean)
  to authenticated;
grant select on projects.rp_person_skills, projects.rp_task_skills, projects.rp_demand to authenticated;
