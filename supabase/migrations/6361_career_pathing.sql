-- 6361: Career pathing. Shows an employee plausible next roles (a promotion one grade up, or a sideways
-- move to another role at the same grade) and the competency gap left to close to get there.
--
-- The graph of who can move where is hr.career_steps: an explicit edge from one role profile to another,
-- with a kind ('promotion' or 'sideways') and a typical time to get there. That table already exists on
-- this database (created outside any tracked migration, with row level security turned on but no policies,
-- so nobody could read or write it) with exactly this shape. This migration is additive only: it recreates
-- the table `if not exists` so a fresh database matches, and it is the only migration that defines the
-- missing RLS policies and grants, bringing the live table under the same rules as the rest of hr.
--
-- The gap-to-close for a candidate role reuses the existing hr.competency_role_levels (required level per
-- job title, from migration 6280) and the same gap maths as the skills-gap report
-- (hr-service/competency-certs-calc.js employeeGaps), so no new competency storage is needed: hr-service
-- calls employeeGaps with the candidate role's title in place of the employee's current one.
--
-- Reuses: hr.role_profiles (844, job title/department/grade per role), comp.grades (rank, for the
-- fallback graph when no explicit hr.career_steps edge exists for a role: same department, one grade rank
-- up counts as a promotion; same department, same grade rank, different role counts as sideways).
--
-- New: nothing. hr.career_steps already exists live; this only adds its policies, grants and guard.
-- Undo: drop trigger cs_same_tenant on hr.career_steps; drop function hr.cs_same_tenant_guard();
--       drop policy career_steps_read, career_steps_write on hr.career_steps (table itself predates this
--       migration and is left in place).

create table if not exists hr.career_steps (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  from_role uuid not null references hr.role_profiles(id) on delete cascade,
  to_role uuid not null references hr.role_profiles(id) on delete cascade,
  kind text not null default 'promotion' check (kind in ('promotion', 'sideways')),
  typical_months integer check (typical_months is null or (typical_months between 0 and 240)),
  notes text check (notes is null or length(notes) <= 500),
  created_at timestamptz not null default now(),
  check (from_role <> to_role),
  unique (from_role, to_role)
);

create index if not exists career_steps_tenant_idx on hr.career_steps (tenant_id);
create index if not exists career_steps_from_role_idx on hr.career_steps (from_role);
create index if not exists career_steps_to_role_idx on hr.career_steps (to_role);

-- from_role and to_role must be role profiles that belong to the edge's own tenant (the column foreign
-- keys above only check the id exists, not which tenant owns it)
create or replace function hr.cs_same_tenant_guard()
returns trigger
language plpgsql
set search_path to ''
as $$
begin
  if not exists (select 1 from hr.role_profiles where id = new.from_role and tenant_id = new.tenant_id) then
    raise exception 'Choose a role from your company' using errcode = 'P0001';
  end if;
  if not exists (select 1 from hr.role_profiles where id = new.to_role and tenant_id = new.tenant_id) then
    raise exception 'Choose a role from your company' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

drop trigger if exists cs_same_tenant on hr.career_steps;
create trigger cs_same_tenant
  before insert or update on hr.career_steps
  for each row execute function hr.cs_same_tenant_guard();

alter table hr.career_steps enable row level security;

drop policy if exists career_steps_read on hr.career_steps;
create policy career_steps_read on hr.career_steps
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists career_steps_write on hr.career_steps;
create policy career_steps_write on hr.career_steps
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

revoke all on hr.career_steps from public, anon;
grant select, insert, update, delete on hr.career_steps to authenticated;

revoke all on function hr.cs_same_tenant_guard() from public, anon;

notify pgrst, 'reload schema';
