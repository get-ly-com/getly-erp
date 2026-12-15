-- 8090 Skills taxonomy.
-- One list of skills for the company, grouped by category (a skill can sit under a broader parent skill), what level
-- each person has (1 beginner to 5 expert, self-rated or confirmed by a manager) and what level each role profile
-- (hr.role_profiles, 844) needs. Career paths (8091), the talent marketplace (8092) and learning suggestions read these.
-- "Fill from role profiles" copies the free-text skills already typed on role profiles into the list, so nobody retypes.
-- Who: HR managers (hr.roles_role = 'manager') edit the list, role needs and anyone's skills. Everyone else sees the
-- list and edits only their own skills; a self-rating is never marked confirmed.

create table if not exists hr.skills (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (btrim(name) <> '' and length(name) <= 80),
  category text not null default 'General' check (btrim(category) <> '' and length(category) <= 60),
  parent_id uuid references hr.skills(id) on delete set null,
  description text check (length(description) <= 500),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  check (parent_id is distinct from id)
);
create unique index if not exists skills_name_idx on hr.skills (tenant_id, lower(btrim(name)));
create index if not exists skills_parent_idx on hr.skills (parent_id);

create table if not exists hr.employee_skills (
  employee_id uuid not null references hr.employees(id) on delete cascade,
  skill_id uuid not null references hr.skills(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  level int not null check (level between 1 and 5),
  confirmed boolean not null default false,
  confirmed_by uuid,
  updated_at timestamptz not null default now(),
  primary key (employee_id, skill_id)
);
create index if not exists employee_skills_tenant_idx on hr.employee_skills (tenant_id, skill_id);

create table if not exists hr.role_skills (
  role_id uuid not null references hr.role_profiles(id) on delete cascade,
  skill_id uuid not null references hr.skills(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  level int not null default 3 check (level between 1 and 5),
  must_have boolean not null default true,
  primary key (role_id, skill_id)
);
create index if not exists role_skills_tenant_idx on hr.role_skills (tenant_id, skill_id);

alter table hr.skills enable row level security;
alter table hr.employee_skills enable row level security;
alter table hr.role_skills enable row level security;
revoke all on hr.skills, hr.employee_skills, hr.role_skills from anon, authenticated;
drop policy if exists tenant_rows on hr.skills;
create policy tenant_rows on hr.skills for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = skills.tenant_id and m.user_id = auth.uid()));
drop policy if exists tenant_rows on hr.role_skills;
create policy tenant_rows on hr.role_skills for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = role_skills.tenant_id and m.user_id = auth.uid()));
grant select on hr.skills, hr.role_skills to authenticated;
-- hr.employee_skills is read only through the RPCs below (people see their own, managers see all)

-- The caller's own employee record in this company, or null
create or replace function hr.sk_my_employee(p_tenant uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select e.id from hr.employees e where e.tenant_id = p_tenant and e.user_id = auth.uid()
   order by e.end_date nulls first limit 1
$$;

-- The role profile a person holds: manual link first, otherwise the live profile with the same job title
create or replace function hr.sk_role_of(p_tenant uuid, p_employee uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select l.role_id from hr.role_profile_links l where l.employee_id = p_employee and l.tenant_id = p_tenant),
    (select r.id from hr.role_profiles r join hr.employees e on e.id = p_employee
      where r.tenant_id = p_tenant and r.status <> 'archived'
        and lower(btrim(r.title)) = lower(btrim(coalesce(e.job_title, '')))
        and not exists (select 1 from hr.role_profile_links l2 where l2.employee_id = p_employee)
      limit 1))
$$;

-- Skill list, role needs, and people's skills (all people for managers, just me otherwise)
create or replace function hr.skills_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := hr.roles_role(p_tenant); v_me uuid := hr.sk_my_employee(p_tenant); v_mgr boolean;
begin
  v_mgr := v_role = 'manager';
  return jsonb_build_object(
    'is_manager', v_mgr, 'my_employee_id', v_me,
    'skills', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'category', s.category,
        'parent_id', s.parent_id, 'description', s.description, 'is_active', s.is_active,
        'people', (select count(*) from hr.employee_skills x join hr.employees e on e.id = x.employee_id
                    where x.skill_id = s.id and (e.end_date is null or e.end_date >= current_date)))
        order by s.category, s.name) from hr.skills s where s.tenant_id = p_tenant), '[]'::jsonb),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title,
        'skills_text', r.skills_required || r.skills_preferred,
        'needs', coalesce((select jsonb_agg(jsonb_build_object('skill_id', k.skill_id, 'level', k.level, 'must_have', k.must_have))
                    from hr.role_skills k where k.role_id = r.id), '[]'::jsonb)) order by r.title)
        from hr.role_profiles r where r.tenant_id = p_tenant and r.status <> 'archived'), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id,
        'name', btrim(e.first_name || ' ' || e.last_name), 'job_title', e.job_title,
        'skills', coalesce((select jsonb_agg(jsonb_build_object('skill_id', x.skill_id, 'level', x.level, 'confirmed', x.confirmed))
                    from hr.employee_skills x where x.employee_id = e.id), '[]'::jsonb))
        order by e.first_name, e.last_name)
        from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
         and (v_mgr or e.id = v_me)), '[]'::jsonb));
end $$;

create or replace function hr.skill_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_parent uuid := nullif(p_data->>'parent_id', '')::uuid;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change the skill list' using errcode = '42501'; end if;
  if v_parent is not null and not exists (select 1 from hr.skills where id = v_parent and tenant_id = p_tenant) then
    raise exception 'Parent skill not found'; end if;
  if v_id is null then
    insert into hr.skills (tenant_id, name, category, parent_id, description)
    values (p_tenant, btrim(p_data->>'name'), coalesce(nullif(btrim(p_data->>'category'), ''), 'General'), v_parent,
            nullif(btrim(p_data->>'description'), ''))
    returning id into v_id;
  else
    update hr.skills set name = btrim(p_data->>'name'), category = coalesce(nullif(btrim(p_data->>'category'), ''), 'General'),
           parent_id = v_parent, description = nullif(btrim(p_data->>'description'), ''),
           is_active = coalesce((p_data->>'is_active')::boolean, is_active)
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Skill not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function hr.skill_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change the skill list' using errcode = '42501'; end if;
  delete from hr.skills where id = p_id and tenant_id = p_tenant;
end $$;

-- Copy the skills typed on role profiles into the list and into role needs (must-have level 3, nice-to-have level 2)
create or replace function hr.skills_fill_from_roles(p_tenant uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare v_added int;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change the skill list' using errcode = '42501'; end if;
  with t as (
    select distinct on (lower(btrim(x.v))) btrim(x.v) v
      from hr.role_profiles r, jsonb_array_elements_text(r.skills_required || r.skills_preferred) x(v)
     where r.tenant_id = p_tenant and r.status <> 'archived' and btrim(x.v) <> '' and length(btrim(x.v)) <= 80)
  insert into hr.skills (tenant_id, name, category) select p_tenant, t.v, 'From role profiles' from t
  on conflict (tenant_id, lower(btrim(name))) do nothing;
  get diagnostics v_added = row_count;
  insert into hr.role_skills (role_id, skill_id, tenant_id, level, must_have)
  select distinct on (r.id, s.id) r.id, s.id, p_tenant, case when x.req then 3 else 2 end, x.req
    from hr.role_profiles r
    cross join lateral (select v, true req from jsonb_array_elements_text(r.skills_required) v
                        union all select v, false from jsonb_array_elements_text(r.skills_preferred) v) x
    join hr.skills s on s.tenant_id = p_tenant and lower(btrim(s.name)) = lower(btrim(x.v))
   where r.tenant_id = p_tenant and r.status <> 'archived'
   order by r.id, s.id, x.req desc
  on conflict (role_id, skill_id) do nothing;
  return v_added;
end $$;

-- Set a person's level. People may set their own (never confirmed); managers set anyone's and may confirm.
create or replace function hr.employee_skill_save(p_tenant uuid, p_employee uuid, p_skill uuid, p_level int, p_confirmed boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_mgr boolean := hr.roles_role(p_tenant) = 'manager';
begin
  if not v_mgr and p_employee is distinct from hr.sk_my_employee(p_tenant) then
    raise exception 'You can only change your own skills' using errcode = '42501'; end if;
  if not exists (select 1 from hr.employees where id = p_employee and tenant_id = p_tenant) then raise exception 'Person not found'; end if;
  if not exists (select 1 from hr.skills where id = p_skill and tenant_id = p_tenant) then raise exception 'Skill not found'; end if;
  if p_level is null or p_level not between 1 and 5 then raise exception 'Level must be 1 to 5'; end if;
  insert into hr.employee_skills (employee_id, skill_id, tenant_id, level, confirmed, confirmed_by)
  values (p_employee, p_skill, p_tenant, p_level, v_mgr and p_confirmed, case when v_mgr and p_confirmed then auth.uid() end)
  on conflict (employee_id, skill_id) do update set level = excluded.level, confirmed = excluded.confirmed,
    confirmed_by = excluded.confirmed_by, updated_at = now();
end $$;

create or replace function hr.employee_skill_remove(p_tenant uuid, p_employee uuid, p_skill uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' and p_employee is distinct from hr.sk_my_employee(p_tenant) then
    raise exception 'You can only change your own skills' using errcode = '42501'; end if;
  delete from hr.employee_skills where employee_id = p_employee and skill_id = p_skill and tenant_id = p_tenant;
end $$;

create or replace function hr.role_skill_save(p_tenant uuid, p_role uuid, p_skill uuid, p_level int, p_must boolean, p_remove boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can set what a role needs' using errcode = '42501'; end if;
  if not exists (select 1 from hr.role_profiles where id = p_role and tenant_id = p_tenant) then raise exception 'Role not found'; end if;
  if not exists (select 1 from hr.skills where id = p_skill and tenant_id = p_tenant) then raise exception 'Skill not found'; end if;
  if p_remove then delete from hr.role_skills where role_id = p_role and skill_id = p_skill; return; end if;
  if p_level is null or p_level not between 1 and 5 then raise exception 'Level must be 1 to 5'; end if;
  insert into hr.role_skills (role_id, skill_id, tenant_id, level, must_have) values (p_role, p_skill, p_tenant, p_level, coalesce(p_must, true))
  on conflict (role_id, skill_id) do update set level = excluded.level, must_have = excluded.must_have;
end $$;

revoke all on function hr.sk_my_employee(uuid), hr.sk_role_of(uuid, uuid) from public, anon, authenticated;
revoke all on function hr.skills_overview(uuid), hr.skill_save(uuid, jsonb), hr.skill_delete(uuid, uuid), hr.skills_fill_from_roles(uuid),
  hr.employee_skill_save(uuid, uuid, uuid, int, boolean), hr.employee_skill_remove(uuid, uuid, uuid),
  hr.role_skill_save(uuid, uuid, uuid, int, boolean, boolean) from public, anon;
grant execute on function hr.skills_overview(uuid), hr.skill_save(uuid, jsonb), hr.skill_delete(uuid, uuid), hr.skills_fill_from_roles(uuid),
  hr.employee_skill_save(uuid, uuid, uuid, int, boolean), hr.employee_skill_remove(uuid, uuid, uuid),
  hr.role_skill_save(uuid, uuid, uuid, int, boolean, boolean) to authenticated;
