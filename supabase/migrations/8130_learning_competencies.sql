-- 8130 Skills framework and training suggestions.
--
-- A list of skills the business cares about, the level each job title needs (1 basic to 5 expert), the level each
-- person has now, and which courses build which skill. From that, a rule-based suggestion list: for every person whose
-- level is below what their job needs, the published courses that build that skill, with a plain Why? line.
-- Rules only, no AI. Reuses learning.courses (066), learning.assignments (066), hr.employees and hr.is_manager (023).
-- Owners and admins only (learning.require_manager). Tables are read through the functions; RLS limits direct reads
-- to members of the company.

create table if not exists learning.competencies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  description text check (length(description) <= 1000),
  created_at timestamptz not null default now()
);
create unique index if not exists uq_learning_competencies_name on learning.competencies (tenant_id, lower(name));

create table if not exists learning.role_competencies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  job_title text not null check (length(btrim(job_title)) between 1 and 100),
  competency_id uuid not null references learning.competencies(id) on delete cascade,
  level_needed int not null check (level_needed between 1 and 5)
);
create unique index if not exists uq_learning_role_comp on learning.role_competencies (tenant_id, lower(job_title), competency_id);

create table if not exists learning.employee_competencies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  competency_id uuid not null references learning.competencies(id) on delete cascade,
  level int not null check (level between 0 and 5),
  assessed_on date not null default current_date,
  assessed_by uuid,
  unique (employee_id, competency_id)
);
create index if not exists idx_learning_emp_comp_tenant on learning.employee_competencies (tenant_id);

create table if not exists learning.competency_courses (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  competency_id uuid not null references learning.competencies(id) on delete cascade,
  course_id uuid not null references learning.courses(id) on delete cascade,
  unique (competency_id, course_id)
);
create index if not exists idx_learning_comp_courses_tenant on learning.competency_courses (tenant_id);

alter table learning.competencies enable row level security;
alter table learning.role_competencies enable row level security;
alter table learning.employee_competencies enable row level security;
alter table learning.competency_courses enable row level security;

drop policy if exists comp_member_read on learning.competencies;
create policy comp_member_read on learning.competencies for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = competencies.tenant_id and m.user_id = auth.uid()));
drop policy if exists role_comp_member_read on learning.role_competencies;
create policy role_comp_member_read on learning.role_competencies for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = role_competencies.tenant_id and m.user_id = auth.uid()));
drop policy if exists emp_comp_manager_read on learning.employee_competencies;
create policy emp_comp_manager_read on learning.employee_competencies for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = employee_competencies.tenant_id
                   and m.user_id = auth.uid() and m.role in ('owner', 'admin')));
drop policy if exists comp_course_member_read on learning.competency_courses;
create policy comp_course_member_read on learning.competency_courses for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = competency_courses.tenant_id and m.user_id = auth.uid()));

revoke all on learning.competencies, learning.role_competencies, learning.employee_competencies, learning.competency_courses from public, anon;
grant select on learning.competencies, learning.role_competencies, learning.employee_competencies, learning.competency_courses to authenticated;

-- Everything the skills screen needs
create or replace function learning.skills_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  return jsonb_build_object(
    'skills', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'description', c.description,
        'courses', coalesce((select jsonb_agg(jsonb_build_object('id', co.id, 'title', co.title) order by co.title)
                               from learning.competency_courses cc join learning.courses co on co.id = cc.course_id
                              where cc.competency_id = c.id), '[]'::jsonb)) order by c.name)
      from learning.competencies c where c.tenant_id = p_tenant), '[]'::jsonb),
    'needs', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'job_title', r.job_title, 'competency_id', r.competency_id,
        'skill', c.name, 'level_needed', r.level_needed) order by lower(r.job_title), c.name)
      from learning.role_competencies r join learning.competencies c on c.id = r.competency_id
     where r.tenant_id = p_tenant), '[]'::jsonb),
    'ratings', coalesce((select jsonb_agg(jsonb_build_object('employee_id', e.employee_id, 'competency_id', e.competency_id,
        'level', e.level, 'assessed_on', e.assessed_on))
      from learning.employee_competencies e where e.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'name', btrim(h.first_name || ' ' || h.last_name),
        'job_title', h.job_title) order by h.first_name, h.last_name)
      from hr.employees h where h.tenant_id = p_tenant and (h.end_date is null or h.end_date >= current_date)), '[]'::jsonb),
    'courses', coalesce((select jsonb_agg(jsonb_build_object('id', co.id, 'title', co.title, 'status', co.status) order by co.title)
      from learning.courses co where co.tenant_id = p_tenant and co.status <> 'archived'), '[]'::jsonb),
    'job_titles', coalesce((select jsonb_agg(distinct btrim(h.job_title))
      from hr.employees h where h.tenant_id = p_tenant and nullif(btrim(h.job_title), '') is not null), '[]'::jsonb));
end $$;

create or replace function learning.skill_save(p_tenant uuid, p_id uuid, p_name text, p_description text, p_course_ids uuid[])
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform learning.require_manager(p_tenant);
  if nullif(btrim(coalesce(p_name, '')), '') is null then raise exception 'Give the skill a name'; end if;
  if p_id is null then
    insert into learning.competencies (tenant_id, name, description)
    values (p_tenant, btrim(p_name), nullif(btrim(coalesce(p_description, '')), '')) returning id into v_id;
  else
    update learning.competencies set name = btrim(p_name), description = nullif(btrim(coalesce(p_description, '')), '')
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Skill not found'; end if;
  end if;
  delete from learning.competency_courses where competency_id = v_id and tenant_id = p_tenant;
  insert into learning.competency_courses (tenant_id, competency_id, course_id)
  select p_tenant, v_id, co.id from learning.courses co
   where co.tenant_id = p_tenant and co.id = any(coalesce(p_course_ids, '{}'::uuid[]));
  return v_id;
end $$;

create or replace function learning.skill_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  delete from learning.competencies where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Skill not found'; end if;
end $$;

-- Set (level 1-5) or clear (level null) what a job title needs
create or replace function learning.skill_need_set(p_tenant uuid, p_job_title text, p_competency uuid, p_level int)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  if nullif(btrim(coalesce(p_job_title, '')), '') is null then raise exception 'Pick a job title'; end if;
  if not exists (select 1 from learning.competencies where id = p_competency and tenant_id = p_tenant) then
    raise exception 'Skill not found';
  end if;
  if p_level is null then
    delete from learning.role_competencies
     where tenant_id = p_tenant and lower(job_title) = lower(btrim(p_job_title)) and competency_id = p_competency;
    return;
  end if;
  if p_level not between 1 and 5 then raise exception 'Level must be 1 to 5'; end if;
  insert into learning.role_competencies (tenant_id, job_title, competency_id, level_needed)
  values (p_tenant, btrim(p_job_title), p_competency, p_level)
  on conflict (tenant_id, lower(job_title), competency_id) do update set level_needed = excluded.level_needed;
end $$;

-- Record a person's current level (0-5), or clear it with null
create or replace function learning.skill_rate(p_tenant uuid, p_employee uuid, p_competency uuid, p_level int)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  if not exists (select 1 from hr.employees where id = p_employee and tenant_id = p_tenant) then raise exception 'Person not found'; end if;
  if not exists (select 1 from learning.competencies where id = p_competency and tenant_id = p_tenant) then raise exception 'Skill not found'; end if;
  if p_level is null then
    delete from learning.employee_competencies where employee_id = p_employee and competency_id = p_competency and tenant_id = p_tenant;
    return;
  end if;
  if p_level not between 0 and 5 then raise exception 'Level must be 0 to 5'; end if;
  insert into learning.employee_competencies (tenant_id, employee_id, competency_id, level, assessed_on, assessed_by)
  values (p_tenant, p_employee, p_competency, p_level, current_date, auth.uid())
  on conflict (employee_id, competency_id) do update
    set level = excluded.level, assessed_on = excluded.assessed_on, assessed_by = excluded.assessed_by;
end $$;

-- Gaps and the courses that close them. Score: gap x 20, +20 if the course is required, -100 if already given.
create or replace function learning.skill_suggestions(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  return coalesce((
    with gaps as (
      select h.id emp, btrim(h.first_name || ' ' || h.last_name) person, h.job_title, c.id comp, c.name skill,
             r.level_needed need, coalesce(ec.level, 0) have, ec.assessed_on
        from hr.employees h
        join learning.role_competencies r on r.tenant_id = h.tenant_id and lower(r.job_title) = lower(btrim(h.job_title))
        join learning.competencies c on c.id = r.competency_id
        left join learning.employee_competencies ec on ec.employee_id = h.id and ec.competency_id = c.id
       where h.tenant_id = p_tenant and (h.end_date is null or h.end_date >= current_date)
         and coalesce(ec.level, 0) < r.level_needed)
    select jsonb_agg(jsonb_build_object(
        'employee_id', g.emp, 'person', g.person, 'job_title', g.job_title, 'skill', g.skill,
        'need', g.need, 'have', g.have, 'gap', g.need - g.have,
        'courses', coalesce((select jsonb_agg(jsonb_build_object('id', co.id, 'title', co.title,
              'already_given', exists (select 1 from learning.assignments a where a.course_id = co.id and a.employee_id = g.emp
                                         and a.status in ('assigned', 'completed')))
              order by co.is_required desc, co.title)
            from learning.competency_courses cc join learning.courses co on co.id = cc.course_id
           where cc.competency_id = g.comp and co.status = 'published'), '[]'::jsonb),
        'why', format('%s needs level %s in %s for the job "%s". Current level: %s%s.',
                      g.person, g.need, g.skill, g.job_title, g.have,
                      case when g.assessed_on is null then ' (never assessed, counted as 0)'
                           else ' (assessed ' || to_char(g.assessed_on, 'DD Mon YYYY') || ')' end))
      order by g.need - g.have desc, g.person, g.skill)
    from gaps g), '[]'::jsonb);
end $$;

revoke all on function learning.skills_overview(uuid), learning.skill_save(uuid, uuid, text, text, uuid[]),
  learning.skill_delete(uuid, uuid), learning.skill_need_set(uuid, text, uuid, int), learning.skill_rate(uuid, uuid, uuid, int),
  learning.skill_suggestions(uuid) from public, anon;
grant execute on function learning.skills_overview(uuid), learning.skill_save(uuid, uuid, text, text, uuid[]),
  learning.skill_delete(uuid, uuid), learning.skill_need_set(uuid, text, uuid, int), learning.skill_rate(uuid, uuid, uuid, int),
  learning.skill_suggestions(uuid) to authenticated;
