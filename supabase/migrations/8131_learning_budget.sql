-- 8131 Training budget.
--
-- A yearly training budget for the whole company or per department, and the training spend logged against it
-- (a course fee, an outside trainer, travel). Shows budget, spent and left per department, and warns at 80% used
-- and over 100%. Rules only. Owners and admins only (learning.require_manager, 066).

create table if not exists learning.budgets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  year int not null check (year between 2000 and 2100),
  department_id uuid references hr.departments(id) on delete cascade,
  amount numeric(14, 2) not null check (amount >= 0),
  updated_at timestamptz not null default now()
);
create unique index if not exists uq_learning_budgets on learning.budgets
  (tenant_id, year, coalesce(department_id, '00000000-0000-0000-0000-000000000000'::uuid));

create table if not exists learning.training_spend (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  spent_on date not null,
  department_id uuid references hr.departments(id) on delete set null,
  employee_id uuid references hr.employees(id) on delete set null,
  course_id uuid references learning.courses(id) on delete set null,
  description text not null check (length(btrim(description)) between 1 and 200),
  amount numeric(14, 2) not null check (amount > 0),
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists idx_learning_spend_tenant on learning.training_spend (tenant_id, spent_on);

alter table learning.budgets enable row level security;
alter table learning.training_spend enable row level security;
drop policy if exists budgets_manager_read on learning.budgets;
create policy budgets_manager_read on learning.budgets for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = budgets.tenant_id
                   and m.user_id = auth.uid() and m.role in ('owner', 'admin')));
drop policy if exists spend_manager_read on learning.training_spend;
create policy spend_manager_read on learning.training_spend for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = training_spend.tenant_id
                   and m.user_id = auth.uid() and m.role in ('owner', 'admin')));
revoke all on learning.budgets, learning.training_spend from public, anon;
grant select on learning.budgets, learning.training_spend to authenticated;

create or replace function learning.budget_overview(p_tenant uuid, p_year int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_year int := coalesce(p_year, extract(year from current_date)::int);
begin
  perform learning.require_manager(p_tenant);
  return jsonb_build_object(
    'year', v_year,
    'lines', coalesce((
      with keys as (
        select b.department_id from learning.budgets b where b.tenant_id = p_tenant and b.year = v_year
        union
        select s.department_id from learning.training_spend s
         where s.tenant_id = p_tenant and extract(year from s.spent_on) = v_year),
      t as (
        select k.department_id, coalesce(d.name, 'Whole company / no department') dept,
               (select b.amount from learning.budgets b where b.tenant_id = p_tenant and b.year = v_year
                  and b.department_id is not distinct from k.department_id) budget,
               coalesce((select sum(s.amount) from learning.training_spend s where s.tenant_id = p_tenant
                  and extract(year from s.spent_on) = v_year and s.department_id is not distinct from k.department_id), 0) spent
          from keys k left join hr.departments d on d.id = k.department_id)
      select jsonb_agg(jsonb_build_object('department_id', t.department_id, 'department', t.dept, 'budget', t.budget,
               'spent', t.spent, 'left', t.budget - t.spent,
               'used_pct', case when coalesce(t.budget, 0) > 0 then round(t.spent * 100 / t.budget) end,
               'state', case when t.budget is null then 'no_budget' when t.spent > t.budget then 'over'
                             when t.budget > 0 and t.spent >= t.budget * 0.8 then 'warning' else 'ok' end)
             order by t.dept)
        from t), '[]'::jsonb),
    'spend', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'spent_on', s.spent_on, 'description', s.description,
        'amount', s.amount, 'department', d.name, 'person', btrim(e.first_name || ' ' || e.last_name), 'course', co.title)
        order by s.spent_on desc, s.created_at desc)
      from learning.training_spend s
      left join hr.departments d on d.id = s.department_id
      left join hr.employees e on e.id = s.employee_id
      left join learning.courses co on co.id = s.course_id
     where s.tenant_id = p_tenant and extract(year from s.spent_on) = v_year), '[]'::jsonb),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) order by d.name)
      from hr.departments d where d.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name),
        'department_id', e.department_id) order by e.first_name)
      from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)), '[]'::jsonb),
    'courses', coalesce((select jsonb_agg(jsonb_build_object('id', co.id, 'title', co.title) order by co.title)
      from learning.courses co where co.tenant_id = p_tenant and co.status <> 'archived'), '[]'::jsonb));
end $$;

-- Set a budget (amount null removes it). Department null = whole company.
create or replace function learning.budget_set(p_tenant uuid, p_year int, p_department uuid, p_amount numeric)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  if p_year is null or p_year not between 2000 and 2100 then raise exception 'Pick a year'; end if;
  if p_department is not null and not exists (select 1 from hr.departments where id = p_department and tenant_id = p_tenant) then
    raise exception 'Department not found';
  end if;
  delete from learning.budgets where tenant_id = p_tenant and year = p_year and department_id is not distinct from p_department;
  if p_amount is null then return; end if;
  if p_amount < 0 then raise exception 'The budget cannot be below zero'; end if;
  insert into learning.budgets (tenant_id, year, department_id, amount) values (p_tenant, p_year, p_department, p_amount);
end $$;

create or replace function learning.spend_add(p_tenant uuid, p_spent_on date, p_description text, p_amount numeric,
                                              p_department uuid, p_employee uuid, p_course uuid)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_dept uuid := p_department;
begin
  perform learning.require_manager(p_tenant);
  if nullif(btrim(coalesce(p_description, '')), '') is null then raise exception 'Say what the money was for'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  if p_spent_on is null then raise exception 'Pick a date'; end if;
  if p_department is not null and not exists (select 1 from hr.departments where id = p_department and tenant_id = p_tenant) then
    raise exception 'Department not found';
  end if;
  if p_employee is not null then
    if not exists (select 1 from hr.employees where id = p_employee and tenant_id = p_tenant) then raise exception 'Person not found'; end if;
    if v_dept is null then select department_id into v_dept from hr.employees where id = p_employee; end if;
  end if;
  if p_course is not null and not exists (select 1 from learning.courses where id = p_course and tenant_id = p_tenant) then
    raise exception 'Course not found';
  end if;
  insert into learning.training_spend (tenant_id, spent_on, department_id, employee_id, course_id, description, amount, created_by)
  values (p_tenant, p_spent_on, v_dept, p_employee, p_course, btrim(p_description), round(p_amount, 2), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function learning.spend_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform learning.require_manager(p_tenant);
  delete from learning.training_spend where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Spend line not found'; end if;
end $$;

revoke all on function learning.budget_overview(uuid, int), learning.budget_set(uuid, int, uuid, numeric),
  learning.spend_add(uuid, date, text, numeric, uuid, uuid, uuid), learning.spend_delete(uuid, uuid) from public, anon;
grant execute on function learning.budget_overview(uuid, int), learning.budget_set(uuid, int, uuid, numeric),
  learning.spend_add(uuid, date, text, numeric, uuid, uuid, uuid), learning.spend_delete(uuid, uuid) to authenticated;
