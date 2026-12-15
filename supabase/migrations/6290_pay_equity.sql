-- 6290: Pay equity audits and raise-budget scenarios (hr-service /pay-equity).
-- Reuses what already exists, adds only storage for saved runs and one owner/admin read:
--   pay            hr.compensation (023): salary per year or hourly rate x hours_per_week x 52
--   grades, bands  comp.grades, comp.bands (min/mid/max per currency), comp.positions (employee -> grade);
--                  written by comp.save_grade / comp.delete_grade / comp.set_position (081), so no band table here
--   gender         hr.personal_details.gender (882), which has no grants; read only through the function below,
--                  'prefer_not_to_say' comes back as null
--   rating         latest completed hr.appraisals.manager_rating (721), 1-5
-- hr.pay_equity_source returns these to owners and admins only (42501 for anyone else), so viewers and accountants
-- never get individual pay through it. The two new tables hold saved audit and scenario results, which carry
-- individual pay, so reading and writing them is owners and admins only.
-- Tenant-scoped, RLS through public.tenant_members. Additive only.
-- Undo: drop function hr.pay_equity_source(uuid); drop table hr.comp_scenarios, hr.pay_equity_audits;

create table if not exists hr.pay_equity_audits (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 120),
  group_by text not null check (group_by in ('job_title', 'grade', 'department', 'job_title_grade')),
  attribute text not null check (char_length(btrim(attribute)) between 1 and 40),
  reference text check (char_length(reference) <= 60),
  min_group_size integer not null default 5 check (min_group_size between 5 and 50),
  outlier_pct numeric not null default 10 check (outlier_pct > 0 and outlier_pct <= 90),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  headcount integer not null check (headcount >= 0),
  outlier_count integer not null default 0 check (outlier_count >= 0),
  result jsonb not null,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists pay_equity_audits_tenant_idx on hr.pay_equity_audits (tenant_id, created_at desc);

create table if not exists hr.comp_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 120),
  method text not null check (method in ('fixed_pct', 'merit_matrix', 'close_gap_first')),
  group_by text not null check (group_by in ('job_title', 'grade', 'department', 'job_title_grade')),
  attribute text not null check (char_length(btrim(attribute)) between 1 and 40),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  budget numeric(14,2) check (budget is null or (budget >= 0 and budget < 1e10)),
  total_cost numeric(14,2) not null check (total_cost >= 0),
  headcount integer not null check (headcount >= 0),
  settings jsonb not null default '{}'::jsonb,
  result jsonb not null,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists comp_scenarios_tenant_idx on hr.comp_scenarios (tenant_id, created_at desc);

alter table hr.pay_equity_audits enable row level security;
alter table hr.comp_scenarios enable row level security;

-- Individual pay inside: owners and admins read and write, nobody else
drop policy if exists pay_equity_audits_owner_admin on hr.pay_equity_audits;
create policy pay_equity_audits_owner_admin on hr.pay_equity_audits
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists comp_scenarios_owner_admin on hr.comp_scenarios;
create policy comp_scenarios_owner_admin on hr.comp_scenarios
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

revoke all on hr.pay_equity_audits, hr.comp_scenarios from public, anon;
-- Saved runs are records: no update, delete only
grant select, insert, delete on hr.pay_equity_audits, hr.comp_scenarios to authenticated;

-- Everything the audit needs, for owners and admins only. Current staff with pay above zero.
create or replace function hr.pay_equity_source(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_currency text;
begin
  if not exists (select 1 from public.tenant_members
                 where tenant_id = p_tenant and user_id = auth.uid() and role in ('owner', 'admin')) then
    raise exception 'Only owners and admins can see pay equity' using errcode = '42501';
  end if;

  v_currency := accounting.base_currency(p_tenant);

  return jsonb_build_object(
    'currency', v_currency,
    'people', coalesce((
      select jsonb_agg(jsonb_build_object(
        'employee_id', e.id,
        'job_title', nullif(btrim(e.job_title), ''),
        'department_id', e.department_id,
        'department', d.name,
        'grade_id', p.grade_id,
        'grade_code', g.code,
        'pay_type', c.pay_type,
        'annual', round(case when c.pay_type = 'hourly' then c.amount * c.hours_per_week * 52 else c.amount end, 2),
        'gender', nullif(pd.gender, 'prefer_not_to_say'),
        'rating', r.manager_rating
      ) order by e.id)
      from hr.employees e
      join hr.compensation c on c.employee_id = e.id and c.tenant_id = e.tenant_id
      left join hr.departments d on d.id = e.department_id
      left join comp.positions p on p.employee_id = e.id and p.tenant_id = e.tenant_id
      left join comp.grades g on g.id = p.grade_id and g.tenant_id = e.tenant_id
      left join hr.personal_details pd on pd.employee_id = e.id and pd.tenant_id = e.tenant_id
      left join lateral (
        select a.manager_rating from hr.appraisals a
        where a.tenant_id = e.tenant_id and a.employee_id = e.id and a.status = 'completed' and a.manager_rating is not null
        order by a.manager_submitted_at desc nulls last, a.updated_at desc
        limit 1
      ) r on true
      where e.tenant_id = p_tenant
        and (e.end_date is null or e.end_date >= current_date)
        and c.amount > 0
    ), '[]'::jsonb),
    'bands', coalesce((
      select jsonb_agg(jsonb_build_object(
        'grade_id', g.id, 'code', g.code, 'name', g.name, 'rank', g.rank,
        'currency', b.currency, 'min', b.min_amount, 'mid', b.mid_amount, 'max', b.max_amount
      ) order by g.rank, g.code, (b.currency = v_currency) desc, b.currency)
      from comp.grades g
      join comp.bands b on b.grade_id = g.id and b.tenant_id = g.tenant_id
      where g.tenant_id = p_tenant
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function hr.pay_equity_source(uuid) from public, anon;
grant execute on function hr.pay_equity_source(uuid) to authenticated;

notify pgrst, 'reload schema';
