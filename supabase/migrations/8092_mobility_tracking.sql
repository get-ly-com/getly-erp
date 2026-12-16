-- 8092 Internal mobility tracking.
-- A log of every internal move: promotion, transfer to another team, sideways move, secondment or short project.
-- Each move keeps the job title and department before and after, the day it took effect, and where it came from
-- (typed by HR, or accepted from the talent marketplace, 8093). Optionally the move also updates the person's job title
-- and department in hr.employees, so the record and the log agree.
-- The overview counts moves over a window (default 12 months), the internal move rate (people who moved / active
-- headcount), moves by type and by department, and lists people with 3+ years in the company and no recorded move
-- ("no move in 3 years" is a rule, a prompt to talk, not a judgement). HR managers only.

create table if not exists hr.mobility_moves (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  kind text not null check (kind in ('promotion', 'transfer', 'sideways', 'secondment', 'project')),
  from_title text check (length(from_title) <= 100),
  to_title text check (length(to_title) <= 100),
  from_department text check (length(from_department) <= 100),
  to_department text check (length(to_department) <= 100),
  effective_date date not null default current_date,
  end_date date,
  note text check (length(note) <= 500),
  source text not null default 'manual' check (source in ('manual', 'marketplace')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check (end_date is null or end_date >= effective_date)
);
create index if not exists mobility_moves_tenant_idx on hr.mobility_moves (tenant_id, effective_date desc);
create index if not exists mobility_moves_employee_idx on hr.mobility_moves (employee_id);
alter table hr.mobility_moves enable row level security;
revoke all on hr.mobility_moves from anon, authenticated;

-- Internal: write one move. No access check (callers check), so no grant.
create or replace function hr.mob_insert(p_tenant uuid, p_employee uuid, p_kind text, p_to_title text, p_to_dept uuid,
  p_effective date, p_end date, p_note text, p_source text, p_apply boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e record; v_id uuid; v_to_dept text;
begin
  select x.job_title, d.name dept, x.department_id into e
    from hr.employees x left join hr.departments d on d.id = x.department_id
   where x.id = p_employee and x.tenant_id = p_tenant;
  if not found then raise exception 'Person not found'; end if;
  if p_to_dept is not null then
    select d.name into v_to_dept from hr.departments d where d.id = p_to_dept and d.tenant_id = p_tenant;
    if v_to_dept is null then raise exception 'Department not found'; end if;
  end if;
  insert into hr.mobility_moves (tenant_id, employee_id, kind, from_title, to_title, from_department, to_department,
                                 effective_date, end_date, note, source)
  values (p_tenant, p_employee, p_kind, e.job_title, coalesce(nullif(btrim(p_to_title), ''), e.job_title), e.dept,
          coalesce(v_to_dept, e.dept), coalesce(p_effective, current_date), p_end, nullif(btrim(p_note), ''), p_source)
  returning id into v_id;
  if p_apply then
    update hr.employees set job_title = coalesce(nullif(btrim(p_to_title), ''), job_title),
           department_id = coalesce(p_to_dept, department_id), updated_at = now()
     where id = p_employee and tenant_id = p_tenant;
  end if;
  return v_id;
end $$;

create or replace function hr.mobility_record(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can record moves' using errcode = '42501'; end if;
  if coalesce(p_data->>'kind', '') not in ('promotion', 'transfer', 'sideways', 'secondment', 'project') then raise exception 'Pick a type of move'; end if;
  return hr.mob_insert(p_tenant, (p_data->>'employee_id')::uuid, p_data->>'kind', p_data->>'to_title',
    nullif(p_data->>'to_department_id', '')::uuid, nullif(p_data->>'effective_date', '')::date, nullif(p_data->>'end_date', '')::date,
    p_data->>'note', 'manual', coalesce((p_data->>'apply')::boolean, false)
      and p_data->>'kind' in ('promotion', 'transfer', 'sideways'));
end $$;

create or replace function hr.mobility_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can change moves' using errcode = '42501'; end if;
  delete from hr.mobility_moves where id = p_id and tenant_id = p_tenant;   -- the person's record is not rolled back
end $$;

create or replace function hr.mobility_overview(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_since date; v_head int; v_moved int;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can see internal moves' using errcode = '42501'; end if;
  v_since := (current_date - make_interval(months => greatest(1, least(coalesce(p_months, 12), 60))))::date;
  select count(*) into v_head from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date);
  select count(distinct m.employee_id) into v_moved from hr.mobility_moves m where m.tenant_id = p_tenant and m.effective_date > v_since;
  return jsonb_build_object(
    'since', v_since, 'headcount', v_head, 'people_moved', v_moved,
    'rate', case when v_head = 0 then null else round(100.0 * v_moved / v_head, 1) end,
    'by_kind', coalesce((select jsonb_object_agg(k, n) from (select m.kind k, count(*) n from hr.mobility_moves m
                 where m.tenant_id = p_tenant and m.effective_date > v_since group by m.kind) z), '{}'::jsonb),
    'by_department', coalesce((select jsonb_agg(jsonb_build_object('department', d, 'moves_in', i, 'moves_out', o) order by i + o desc)
                 from (select dd d, sum(i) i, sum(o) o from (
                         select coalesce(m.to_department, 'No department') dd, 1 i, 0 o from hr.mobility_moves m
                          where m.tenant_id = p_tenant and m.effective_date > v_since and m.to_department is distinct from m.from_department
                         union all
                         select coalesce(m.from_department, 'No department'), 0, 1 from hr.mobility_moves m
                          where m.tenant_id = p_tenant and m.effective_date > v_since and m.to_department is distinct from m.from_department) u
                       group by dd) z), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'employee_id', m.employee_id,
                 'name', btrim(e.first_name || ' ' || e.last_name), 'kind', m.kind, 'from_title', m.from_title, 'to_title', m.to_title,
                 'from_department', m.from_department, 'to_department', m.to_department, 'effective_date', m.effective_date,
                 'end_date', m.end_date, 'note', m.note, 'source', m.source) order by m.effective_date desc, m.created_at desc)
                 from hr.mobility_moves m join hr.employees e on e.id = m.employee_id
                 where m.tenant_id = p_tenant and m.effective_date > v_since), '[]'::jsonb),
    'no_move', coalesce((select jsonb_agg(jsonb_build_object('employee_id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name),
                 'job_title', e.job_title, 'start_date', e.start_date,
                 'why', format('In the company since %s with no internal move recorded.', to_char(e.start_date, 'DD Mon YYYY'))) order by e.start_date)
                 from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
                  and e.employment_type <> 'contractor' and e.start_date <= current_date - 1095
                  and not exists (select 1 from hr.mobility_moves m where m.employee_id = e.id and m.effective_date > current_date - 1095)), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name), 'job_title', e.job_title)
                 order by e.first_name, e.last_name) from hr.employees e
                 where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)), '[]'::jsonb),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) order by d.name)
                 from hr.departments d where d.tenant_id = p_tenant), '[]'::jsonb));
end $$;

revoke all on function hr.mob_insert(uuid, uuid, text, text, uuid, date, date, text, text, boolean) from public, anon, authenticated;
revoke all on function hr.mobility_record(uuid, jsonb), hr.mobility_delete(uuid, uuid), hr.mobility_overview(uuid, int) from public, anon;
grant execute on function hr.mobility_record(uuid, jsonb), hr.mobility_delete(uuid, uuid), hr.mobility_overview(uuid, int) to authenticated;
