-- 8093 Talent marketplace (internal opportunities).
-- Managers post work inside the company: a short project, an open role, cover for someone on leave, or a mentoring
-- slot, with the skills it needs (hr.skills, 8090). Staff browse what is open and say they are interested.
-- Match score per person, rules only: each skill the opportunity lists is worth 1; a person at level 3 or above gets 1,
-- at level 1-2 gets 0.5, without it 0. Score = points / skills x 100. No skills listed = no score ("open to anyone").
-- The Why line names the skills matched and missing. Managers see who is interested with their score, plus the five
-- best-matching people who have not yet said they are interested.
-- Accepting someone marks the opportunity filled (for an open role) and writes an internal move (8092) with source
-- "marketplace": a promotion/transfer is not assumed, open roles are logged as "transfer" or "sideways" by department,
-- everything else as "project". The person's own record is only changed for an open role.
-- Who: everyone in the company sees open opportunities and their own interest; HR managers post and decide.

create table if not exists hr.opportunities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (btrim(title) <> '' and length(title) <= 120),
  description text check (length(description) <= 2000),
  kind text not null default 'project' check (kind in ('project', 'role', 'cover', 'mentoring')),
  department_id uuid references hr.departments(id) on delete set null,
  skill_ids uuid[] not null default '{}',
  hours_per_week numeric(5,2) check (hours_per_week is null or hours_per_week between 0 and 60),
  starts_on date,
  closes_on date,
  status text not null default 'open' check (status in ('open', 'filled', 'closed')),
  posted_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists opportunities_tenant_idx on hr.opportunities (tenant_id, status);

create table if not exists hr.opportunity_interest (
  opportunity_id uuid not null references hr.opportunities(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  note text check (length(note) <= 500),
  status text not null default 'interested' check (status in ('interested', 'accepted', 'declined')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  primary key (opportunity_id, employee_id)
);
create index if not exists opportunity_interest_tenant_idx on hr.opportunity_interest (tenant_id);

alter table hr.opportunities enable row level security;
alter table hr.opportunity_interest enable row level security;
revoke all on hr.opportunities, hr.opportunity_interest from anon, authenticated;

-- Match of one person to a list of skills: {score, why}. Null score when no skills are listed.
create or replace function hr.tm_match(p_employee uuid, p_skills uuid[])
returns jsonb language sql stable security definer set search_path = '' as $$
  with s as (
    select k.name, coalesce(x.level, 0) lvl
      from unnest(p_skills) u(id) join hr.skills k on k.id = u.id
      left join hr.employee_skills x on x.skill_id = u.id and x.employee_id = p_employee)
  select case when count(*) = 0 then jsonb_build_object('score', null, 'why', 'No skills listed, open to anyone.')
    else jsonb_build_object(
      'score', round(100 * sum(case when lvl >= 3 then 1 when lvl >= 1 then 0.5 else 0 end) / count(*)),
      'why', concat_ws(' ',
        'Has: ' || nullif(string_agg(name, ', ') filter (where lvl >= 3), '') || '.',
        'Some: ' || nullif(string_agg(name, ', ') filter (where lvl between 1 and 2), '') || '.',
        'Missing: ' || nullif(string_agg(name, ', ') filter (where lvl = 0), '') || '.')) end
  from s
$$;

create or replace function hr.marketplace_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_mgr boolean := hr.roles_role(p_tenant) = 'manager'; v_me uuid := hr.sk_my_employee(p_tenant);
begin
  return jsonb_build_object('is_manager', v_mgr, 'my_employee_id', v_me,
    'opportunities', coalesce((select jsonb_agg(jsonb_build_object(
        'id', o.id, 'title', o.title, 'description', o.description, 'kind', o.kind, 'department_id', o.department_id,
        'department', d.name, 'skill_ids', to_jsonb(o.skill_ids),
        'skills', (select coalesce(jsonb_agg(k.name order by k.name), '[]'::jsonb) from hr.skills k where k.id = any(o.skill_ids)),
        'hours_per_week', o.hours_per_week, 'starts_on', o.starts_on, 'closes_on', o.closes_on, 'status', o.status,
        'my_match', case when v_me is null then null else hr.tm_match(v_me, o.skill_ids) end,
        'my_interest', (select jsonb_build_object('status', i.status, 'note', i.note) from hr.opportunity_interest i
                          where i.opportunity_id = o.id and i.employee_id = v_me),
        'interested', case when v_mgr then coalesce((select jsonb_agg(jsonb_build_object('employee_id', e.id,
                          'name', btrim(e.first_name || ' ' || e.last_name), 'job_title', e.job_title, 'note', i.note, 'status', i.status,
                          'match', hr.tm_match(e.id, o.skill_ids)) order by i.created_at)
                          from hr.opportunity_interest i join hr.employees e on e.id = i.employee_id where i.opportunity_id = o.id), '[]'::jsonb) end,
        'suggested', case when v_mgr and o.status = 'open' and cardinality(o.skill_ids) > 0 then coalesce((select jsonb_agg(z.j order by (z.j->'match'->>'score')::numeric desc)
                          from (select jsonb_build_object('employee_id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name),
                                  'job_title', e.job_title, 'match', hr.tm_match(e.id, o.skill_ids)) j
                                  from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
                                   and not exists (select 1 from hr.opportunity_interest i where i.opportunity_id = o.id and i.employee_id = e.id)
                                   and exists (select 1 from hr.employee_skills x where x.employee_id = e.id and x.skill_id = any(o.skill_ids))
                                  order by (hr.tm_match(e.id, o.skill_ids)->>'score')::numeric desc limit 5) z), '[]'::jsonb) end)
      order by (o.status = 'open') desc, o.created_at desc)
      from hr.opportunities o left join hr.departments d on d.id = o.department_id
     where o.tenant_id = p_tenant and (v_mgr or o.status = 'open'
            or exists (select 1 from hr.opportunity_interest i where i.opportunity_id = o.id and i.employee_id = v_me))), '[]'::jsonb),
    'skills', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name) order by k.name)
                 from hr.skills k where k.tenant_id = p_tenant and k.is_active), '[]'::jsonb),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) order by d.name)
                 from hr.departments d where d.tenant_id = p_tenant), '[]'::jsonb));
end $$;

create or replace function hr.opportunity_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_skills uuid[]; v_dept uuid := nullif(p_data->>'department_id', '')::uuid;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can post opportunities' using errcode = '42501'; end if;
  select coalesce(array_agg(k.id), '{}') into v_skills from hr.skills k
   where k.tenant_id = p_tenant and k.id in (select (jsonb_array_elements_text(coalesce(p_data->'skill_ids', '[]'::jsonb)))::uuid);
  if v_dept is not null and not exists (select 1 from hr.departments where id = v_dept and tenant_id = p_tenant) then raise exception 'Department not found'; end if;
  if v_id is null then
    insert into hr.opportunities (tenant_id, title, description, kind, department_id, skill_ids, hours_per_week, starts_on, closes_on)
    values (p_tenant, btrim(p_data->>'title'), nullif(btrim(p_data->>'description'), ''), coalesce(nullif(p_data->>'kind', ''), 'project'), v_dept,
            v_skills, nullif(p_data->>'hours_per_week', '')::numeric, nullif(p_data->>'starts_on', '')::date, nullif(p_data->>'closes_on', '')::date)
    returning id into v_id;
  else
    update hr.opportunities set title = btrim(p_data->>'title'), description = nullif(btrim(p_data->>'description'), ''),
           kind = coalesce(nullif(p_data->>'kind', ''), 'project'), department_id = v_dept, skill_ids = v_skills,
           hours_per_week = nullif(p_data->>'hours_per_week', '')::numeric, starts_on = nullif(p_data->>'starts_on', '')::date,
           closes_on = nullif(p_data->>'closes_on', '')::date, status = coalesce(nullif(p_data->>'status', ''), status)
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Opportunity not found'; end if;
  end if;
  return v_id;
end $$;

-- Say I am interested (or withdraw)
create or replace function hr.opportunity_interest_set(p_tenant uuid, p_opportunity uuid, p_note text default null, p_withdraw boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := hr.sk_my_employee(p_tenant);
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  if v_me is null then raise exception 'Your login is not linked to a staff record yet'; end if;
  if p_withdraw then
    delete from hr.opportunity_interest where opportunity_id = p_opportunity and employee_id = v_me and status = 'interested'; return;
  end if;
  if not exists (select 1 from hr.opportunities where id = p_opportunity and tenant_id = p_tenant and status = 'open'
                  and (closes_on is null or closes_on >= current_date)) then raise exception 'This opportunity is no longer open'; end if;
  insert into hr.opportunity_interest (opportunity_id, employee_id, tenant_id, note) values (p_opportunity, v_me, p_tenant, nullif(btrim(p_note), ''))
  on conflict (opportunity_id, employee_id) do update set note = excluded.note where hr.opportunity_interest.status = 'interested';
end $$;

create or replace function hr.opportunity_decide(p_tenant uuid, p_opportunity uuid, p_employee uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare o record; v_kind text; v_same boolean;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can decide' using errcode = '42501'; end if;
  select * into o from hr.opportunities where id = p_opportunity and tenant_id = p_tenant for update;
  if not found then raise exception 'Opportunity not found'; end if;
  update hr.opportunity_interest set status = case when p_accept then 'accepted' else 'declined' end, decided_at = now()
   where opportunity_id = p_opportunity and employee_id = p_employee and status = 'interested';
  if not found then raise exception 'That person has no open interest here'; end if;
  if p_accept then
    if o.kind = 'role' then
      select e.department_id is not distinct from o.department_id or o.department_id is null into v_same from hr.employees e where e.id = p_employee;
      v_kind := case when v_same then 'sideways' else 'transfer' end;
      update hr.opportunities set status = 'filled' where id = o.id;
    else
      v_kind := 'project';
    end if;
    perform hr.mob_insert(p_tenant, p_employee, v_kind, case when o.kind = 'role' then o.title else null end,
      case when o.kind = 'role' then o.department_id else null end, coalesce(o.starts_on, current_date), null,
      'From opportunity: ' || o.title, 'marketplace', o.kind = 'role');
  end if;
end $$;

revoke all on function hr.tm_match(uuid, uuid[]) from public, anon, authenticated;
revoke all on function hr.marketplace_overview(uuid), hr.opportunity_save(uuid, jsonb), hr.opportunity_interest_set(uuid, uuid, text, boolean),
  hr.opportunity_decide(uuid, uuid, uuid, boolean) from public, anon;
grant execute on function hr.marketplace_overview(uuid), hr.opportunity_save(uuid, jsonb), hr.opportunity_interest_set(uuid, uuid, text, boolean),
  hr.opportunity_decide(uuid, uuid, uuid, boolean) to authenticated;
