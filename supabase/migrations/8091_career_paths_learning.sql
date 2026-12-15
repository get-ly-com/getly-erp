-- 8091 Career paths and learning suggestions.
-- HR managers draw the moves between role profiles (844): "Sales assistant -> Sales executive, about 18 months".
-- For any person the page shows where they can go next from the role they hold, and how ready they are, by rules:
--   skill fit   70 points  each skill the next role needs (hr.role_skills, 8090) counts 2 if must-have, 1 if nice to
--                          have; a person scores that weight times (their level / needed level, at most 1).
--                          No skills set on the role: fit counts as unknown and the score uses time only, said in Why.
--   time        30 points  months since they started (hr.employees.start_date) against the typical months for the
--                          move, at most 1. No typical months: full marks.
--   75+ = ready now, 45-74 = getting there, under 45 = longer term. Every score carries its Why lines.
-- Learning suggestions: for each skill gap (the current role first, then the next moves), published courses
-- (learning.courses) linked to that skill by HR (hr.skill_courses), or, when none are linked, whose title or summary
-- mentions the skill name. Courses already completed or assigned are left out.
-- Who: anyone sees their own path; HR managers see anyone's and edit paths and course links.

create table if not exists hr.career_steps (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  from_role uuid not null references hr.role_profiles(id) on delete cascade,
  to_role uuid not null references hr.role_profiles(id) on delete cascade,
  kind text not null default 'promotion' check (kind in ('promotion', 'sideways')),
  typical_months int check (typical_months is null or typical_months between 0 and 240),
  notes text check (length(notes) <= 500),
  created_at timestamptz not null default now(),
  unique (from_role, to_role),
  check (from_role <> to_role)
);
create index if not exists career_steps_tenant_idx on hr.career_steps (tenant_id);

create table if not exists hr.skill_courses (
  skill_id uuid not null references hr.skills(id) on delete cascade,
  course_id uuid not null references learning.courses(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  primary key (skill_id, course_id)
);
create index if not exists skill_courses_tenant_idx on hr.skill_courses (tenant_id);

alter table hr.career_steps enable row level security;
alter table hr.skill_courses enable row level security;
revoke all on hr.career_steps, hr.skill_courses from anon, authenticated;

-- How well a person fits a role: score 0-70 for skills (null when the role has no skills set) plus the gaps
create or replace function hr.cp_fit(p_tenant uuid, p_employee uuid, p_role uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with need as (
    select k.skill_id, s.name, k.level need, k.must_have, case when k.must_have then 2 else 1 end w,
           coalesce(x.level, 0) have
      from hr.role_skills k join hr.skills s on s.id = k.skill_id
      left join hr.employee_skills x on x.skill_id = k.skill_id and x.employee_id = p_employee
     where k.role_id = p_role and k.tenant_id = p_tenant)
  select jsonb_build_object(
    'skill_points', case when count(*) = 0 then null
                         else round(70 * sum(w * least(have::numeric / need, 1)) / sum(w)) end,
    'skills_needed', count(*), 'skills_met', count(*) filter (where have >= need),
    'gaps', coalesce(jsonb_agg(jsonb_build_object('skill_id', skill_id, 'name', name, 'need', need, 'have', have, 'must_have', must_have)
                     order by must_have desc, need - have desc) filter (where have < need), '[]'::jsonb))
  from need
$$;

create or replace function hr.career_overview(p_tenant uuid, p_employee uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_mgr boolean := hr.roles_role(p_tenant) = 'manager';
  v_emp uuid := coalesce(p_employee, hr.sk_my_employee(p_tenant));
  v_start date; v_name text; v_role uuid; v_months int; v_options jsonb := '[]'::jsonb; v_cur jsonb; v_learning jsonb;
  st record; v_fit jsonb; v_time numeric; v_score int; v_why jsonb;
begin
  if v_emp is not null and not v_mgr and v_emp is distinct from hr.sk_my_employee(p_tenant) then
    raise exception 'You can only see your own career path' using errcode = '42501'; end if;
  select e.start_date, btrim(e.first_name || ' ' || e.last_name) into v_start, v_name
    from hr.employees e where e.id = v_emp and e.tenant_id = p_tenant;
  if v_emp is not null and v_name is null then raise exception 'Person not found'; end if;
  v_role := case when v_emp is null then null else hr.sk_role_of(p_tenant, v_emp) end;
  v_months := case when v_start is null then 0 else (extract(year from age(current_date, v_start)) * 12 + extract(month from age(current_date, v_start)))::int end;
  if v_role is not null then
    v_cur := hr.cp_fit(p_tenant, v_emp, v_role);
    for st in select c.*, r.title from hr.career_steps c join hr.role_profiles r on r.id = c.to_role
               where c.tenant_id = p_tenant and c.from_role = v_role and r.status <> 'archived' order by c.kind, r.title loop
      v_fit := hr.cp_fit(p_tenant, v_emp, st.to_role);
      v_time := case when coalesce(st.typical_months, 0) = 0 then 1 else least(v_months::numeric / st.typical_months, 1) end;
      v_why := jsonb_build_array(
        case when v_fit->>'skill_points' is null then 'No skills are set for this role yet, so the score uses time in role only.'
             else format('Skills: meets %s of %s needed skills, %s of 70 points.', v_fit->>'skills_met', v_fit->>'skills_needed', v_fit->>'skill_points') end,
        case when coalesce(st.typical_months, 0) = 0 then 'Time: no typical time set for this move, full 30 points.'
             else format('Time: %s months in the company against a typical %s months, %s of 30 points.', v_months, st.typical_months, round(30 * v_time)) end);
      v_score := case when v_fit->>'skill_points' is null then round(100 * v_time)
                      else (v_fit->>'skill_points')::int + round(30 * v_time)::int end;
      v_options := v_options || jsonb_build_object('step_id', st.id, 'role_id', st.to_role, 'title', st.title, 'kind', st.kind,
        'typical_months', st.typical_months, 'notes', st.notes, 'score', v_score,
        'band', case when v_score >= 75 then 'ready' when v_score >= 45 then 'growing' else 'later' end,
        'why', v_why, 'gaps', v_fit->'gaps');
    end loop;
  end if;

  -- Learning suggestions from the gaps: current role first, then the next moves
  with g as (
    select (x->>'skill_id')::uuid skill_id, x->>'name' name, min(o.ord) ord
      from (select 0 ord, coalesce(v_cur->'gaps', '[]'::jsonb) gaps
            union all select 1, op->'gaps' from jsonb_array_elements(v_options) op) o,
           jsonb_array_elements(o.gaps) x
     group by 1, 2),
  linked as (select g.skill_id, g.name, g.ord, c.id, c.title, c.summary, 'Linked to this skill by HR' reason
               from g join hr.skill_courses k on k.skill_id = g.skill_id join learning.courses c on c.id = k.course_id
              where c.status = 'published'),
  matched as (select g.skill_id, g.name, g.ord, c.id, c.title, c.summary, 'Course mentions this skill' reason
                from g join learning.courses c on c.tenant_id = p_tenant and c.status = 'published'
                 and (c.title ilike '%' || g.name || '%' or coalesce(c.summary, '') ilike '%' || g.name || '%')
               where not exists (select 1 from hr.skill_courses k where k.skill_id = g.skill_id)),
  allc as (select * from linked union all select * from matched)
  select coalesce(jsonb_agg(jsonb_build_object('course_id', a.id, 'title', a.title, 'summary', a.summary, 'skill', a.name,
           'for', case when a.ord = 0 then 'current role' else 'next move' end, 'why', a.reason) order by a.ord, a.name), '[]'::jsonb)
    into v_learning
    from (select distinct on (allc.id) * from allc order by allc.id, allc.ord) a
   where not exists (select 1 from learning.assignments s where s.course_id = a.id and s.employee_id = v_emp
                       and s.status in ('assigned', 'completed'));

  return jsonb_build_object(
    'is_manager', v_mgr, 'employee_id', v_emp, 'name', v_name, 'months', v_months,
    'role', case when v_role is null then null else (select jsonb_build_object('id', r.id, 'title', r.title) from hr.role_profiles r where r.id = v_role) end,
    'current_fit', v_cur, 'options', v_options, 'learning', coalesce(v_learning, '[]'::jsonb),
    'people', case when v_mgr then coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name), 'job_title', e.job_title)
                 order by e.first_name, e.last_name) from hr.employees e
                 where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)), '[]'::jsonb) else '[]'::jsonb end,
    'roles', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title) order by r.title)
                 from hr.role_profiles r where r.tenant_id = p_tenant and r.status <> 'archived'), '[]'::jsonb),
    'steps', case when v_mgr then coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'from_role', c.from_role, 'to_role', c.to_role,
                 'from_title', f.title, 'to_title', t.title, 'kind', c.kind, 'typical_months', c.typical_months, 'notes', c.notes) order by f.title, t.title)
                 from hr.career_steps c join hr.role_profiles f on f.id = c.from_role join hr.role_profiles t on t.id = c.to_role
                 where c.tenant_id = p_tenant), '[]'::jsonb) else '[]'::jsonb end,
    'courses', case when v_mgr then coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) order by c.title)
                 from learning.courses c where c.tenant_id = p_tenant and c.status = 'published'), '[]'::jsonb) else '[]'::jsonb end,
    'skill_courses', case when v_mgr then coalesce((select jsonb_agg(jsonb_build_object('skill_id', k.skill_id, 'course_id', k.course_id, 'skill', s.name, 'course', c.title))
                 from hr.skill_courses k join hr.skills s on s.id = k.skill_id join learning.courses c on c.id = k.course_id
                 where k.tenant_id = p_tenant), '[]'::jsonb) else '[]'::jsonb end);
end $$;

create or replace function hr.career_step_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_from uuid := (p_data->>'from_role')::uuid; v_to uuid := (p_data->>'to_role')::uuid;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change career paths' using errcode = '42501'; end if;
  if (select count(*) from hr.role_profiles where id in (v_from, v_to) and tenant_id = p_tenant) <> 2 then raise exception 'Pick two different roles'; end if;
  if v_id is null then
    insert into hr.career_steps (tenant_id, from_role, to_role, kind, typical_months, notes)
    values (p_tenant, v_from, v_to, coalesce(nullif(p_data->>'kind', ''), 'promotion'), nullif(p_data->>'typical_months', '')::int, nullif(btrim(p_data->>'notes'), ''))
    returning id into v_id;
  else
    update hr.career_steps set from_role = v_from, to_role = v_to, kind = coalesce(nullif(p_data->>'kind', ''), 'promotion'),
           typical_months = nullif(p_data->>'typical_months', '')::int, notes = nullif(btrim(p_data->>'notes'), '')
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Career step not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function hr.career_step_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change career paths' using errcode = '42501'; end if;
  delete from hr.career_steps where id = p_id and tenant_id = p_tenant;
end $$;

create or replace function hr.skill_course_link(p_tenant uuid, p_skill uuid, p_course uuid, p_remove boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can link courses' using errcode = '42501'; end if;
  if p_remove then delete from hr.skill_courses where skill_id = p_skill and course_id = p_course and tenant_id = p_tenant; return; end if;
  if not exists (select 1 from hr.skills where id = p_skill and tenant_id = p_tenant) then raise exception 'Skill not found'; end if;
  if not exists (select 1 from learning.courses where id = p_course and tenant_id = p_tenant) then raise exception 'Course not found'; end if;
  insert into hr.skill_courses (skill_id, course_id, tenant_id) values (p_skill, p_course, p_tenant) on conflict do nothing;
end $$;

revoke all on function hr.cp_fit(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function hr.career_overview(uuid, uuid), hr.career_step_save(uuid, jsonb), hr.career_step_delete(uuid, uuid),
  hr.skill_course_link(uuid, uuid, uuid, boolean) from public, anon;
grant execute on function hr.career_overview(uuid, uuid), hr.career_step_save(uuid, jsonb), hr.career_step_delete(uuid, uuid),
  hr.skill_course_link(uuid, uuid, uuid, boolean) to authenticated;
