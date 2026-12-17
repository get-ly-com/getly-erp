-- 6426: Calibration session tracking (Performance Management gap register, "Calibration analytics AI",
-- HIGH priority). Wave 13.
--
-- WHAT WAS CHECKED LIVE FIRST (read-only, via Supabase MCP execute_sql against tgnlwebvbuppafytztym):
--   - hr.review_cycles and hr.appraisals already exist live, with RLS enabled and exactly one SELECT
--     policy each ("access_view"), gated by access.readable_tenants('hr.view') -- a tenant-wide
--     Access Brain permission check (access.gate/access.decide), not a simple role check. Neither
--     table has any INSERT/UPDATE/DELETE policy, so nobody can currently write to them through
--     PostgREST. hr.appraisals.manager_rating is a single 1-5 column.
--   - hr.calibration_ratings already exists live too, with RLS ENABLED and ZERO policies at all --
--     fully locked, not even readable, unlike the other two. Its primary key is (cycle_id,
--     employee_id): one row per employee per cycle (rating 1-5, potential 1-3, a single note,
--     updated_by/updated_at), already holding 12 seeded rows. There is no "id" column and no
--     per-adjustment history -- it stores only the current calibrated value, not a log of changes.
--   - No backend route anywhere in this repo (hr-service or otherwise) references appraisals,
--     review_cycles or calibration_ratings. grep across backend/ for "manager_rating" and
--     "calibration" found nothing. A prior audit's note that retention-risk-calc.js reads
--     manager_rating internally does not hold in this checkout: there is no such reference, so there
--     is no existing access pattern to stay consistent with beyond the broad hr.view SELECT already
--     on review_cycles/appraisals (not this migration's call to narrow or touch).
--   - public.tenant_members.role is confirmed owner/admin/accountant/viewer only
--     (tenant_members_role_check), the same four values used by every other owner/admin-only
--     migration in this repo (e.g. 6410_succession_planning.sql).
--   - This project's real permission system for HR data (schema "access": roles, role_permissions,
--     member_roles, delegations, overrides, break_glass, field_rules...) supports per-tenant custom
--     role templates scoped at "team" or "company" level (e.g. "HR manager" = company scope,
--     "Recruiter" = team scope, both carrying hr.view). Building a calibration policy that correctly
--     restricts a session to "only this session's named participants" would mean reproducing that
--     scope/override/delegation logic correctly for a brand-new, cross-employee, highly sensitive
--     data shape -- a calibration meeting touches several people's ratings at once, which is exactly
--     the kind of thing that must not leak between managers who should not see each other's reports.
--     That is a genuinely higher-effort design task, not something to get right on a first pass here.
--     Per the task's own guidance, the safe default is used instead: owner/admin only, the same
--     class as pay equity (6290), retention risk (6362) and succession planning (6410). Session
--     participants are still recorded (hr.calibration_session_members) as the deterministic record of
--     who was in the meeting, matching what a calibration session actually means, but that table is
--     NOT used to widen or narrow read/write access in this migration -- access stays owner/admin end
--     to end. A later migration could use it to narrow access once the Access Brain integration for
--     this data shape has been designed and checked as carefully as this comment checked the rest.
--
-- WHAT THIS MIGRATION ADDS:
--   1. hr.calibration_sessions: one calibration meeting for a review cycle (name, status open/closed).
--   2. hr.calibration_session_members: who took part (informational/audit only, see above).
--   3. hr.calibration_session_employees: which employees' ratings this session covers.
--   4. hr.calibration_adjustments: an append-only log of every rating/potential change made in a
--      session, each with a required reason -- the audit trail hr.calibration_ratings itself cannot
--      hold, since that table only stores the current value.
--   5. The missing owner/admin SELECT/INSERT/UPDATE policies on hr.calibration_ratings itself (DELETE
--      deliberately left out: nothing in this build removes a calibrated rating, so no policy is
--      added for an operation nothing uses).
-- All four new tables are owner/admin only end to end, for every operation. Deterministic record-
-- keeping only: no automatic ranking, no forced distribution, no model call anywhere in this file.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop table if exists hr.calibration_adjustments;
--       drop table if exists hr.calibration_session_employees;
--       drop table if exists hr.calibration_session_members;
--       drop table if exists hr.calibration_sessions;
--       drop policy if exists calibration_ratings_select_owner_admin on hr.calibration_ratings;
--       drop policy if exists calibration_ratings_insert_owner_admin on hr.calibration_ratings;
--       drop policy if exists calibration_ratings_update_owner_admin on hr.calibration_ratings;

-- ---- 1. Sessions ----

create table if not exists hr.calibration_sessions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  cycle_id uuid not null references hr.review_cycles(id) on delete cascade,
  name text not null check (length(name) between 1 and 200),
  status text not null default 'open' check (status in ('open', 'closed')),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  closed_at timestamptz
);

create index if not exists calibration_sessions_tenant_idx on hr.calibration_sessions (tenant_id, cycle_id, created_at desc);

alter table hr.calibration_sessions enable row level security;

drop policy if exists calibration_sessions_select_owner_admin on hr.calibration_sessions;
create policy calibration_sessions_select_owner_admin on hr.calibration_sessions
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists calibration_sessions_insert_owner_admin on hr.calibration_sessions;
create policy calibration_sessions_insert_owner_admin on hr.calibration_sessions
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists calibration_sessions_update_owner_admin on hr.calibration_sessions;
create policy calibration_sessions_update_owner_admin on hr.calibration_sessions
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

grant select, insert, update on hr.calibration_sessions to authenticated;

-- ---- 2. Participants (record-keeping only; does not affect access, see header) ----

create table if not exists hr.calibration_session_members (
  session_id uuid not null references hr.calibration_sessions(id) on delete cascade,
  user_id uuid not null,
  added_by uuid default auth.uid() references auth.users(id) on delete set null,
  added_at timestamptz not null default now(),
  primary key (session_id, user_id)
);

alter table hr.calibration_session_members enable row level security;

drop policy if exists calibration_session_members_select_owner_admin on hr.calibration_session_members;
create policy calibration_session_members_select_owner_admin on hr.calibration_session_members
  for select to authenticated
  using (exists (
    select 1 from hr.calibration_sessions s
    join public.tenant_members m on m.tenant_id = s.tenant_id and m.user_id = auth.uid() and m.role in ('owner', 'admin')
    where s.id = calibration_session_members.session_id
  ));

drop policy if exists calibration_session_members_insert_owner_admin on hr.calibration_session_members;
create policy calibration_session_members_insert_owner_admin on hr.calibration_session_members
  for insert to authenticated
  with check (exists (
    select 1 from hr.calibration_sessions s
    join public.tenant_members m on m.tenant_id = s.tenant_id and m.user_id = auth.uid() and m.role in ('owner', 'admin')
    where s.id = calibration_session_members.session_id
  ));

grant select, insert on hr.calibration_session_members to authenticated;

-- ---- 3. Which employees this session covers ----

create table if not exists hr.calibration_session_employees (
  session_id uuid not null references hr.calibration_sessions(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  added_at timestamptz not null default now(),
  primary key (session_id, employee_id)
);

alter table hr.calibration_session_employees enable row level security;

drop policy if exists calibration_session_employees_select_owner_admin on hr.calibration_session_employees;
create policy calibration_session_employees_select_owner_admin on hr.calibration_session_employees
  for select to authenticated
  using (exists (
    select 1 from hr.calibration_sessions s
    join public.tenant_members m on m.tenant_id = s.tenant_id and m.user_id = auth.uid() and m.role in ('owner', 'admin')
    where s.id = calibration_session_employees.session_id
  ));

drop policy if exists calibration_session_employees_insert_owner_admin on hr.calibration_session_employees;
create policy calibration_session_employees_insert_owner_admin on hr.calibration_session_employees
  for insert to authenticated
  with check (exists (
    select 1 from hr.calibration_sessions s
    join public.tenant_members m on m.tenant_id = s.tenant_id and m.user_id = auth.uid() and m.role in ('owner', 'admin')
    where s.id = calibration_session_employees.session_id
  ));

grant select, insert on hr.calibration_session_employees to authenticated;

-- ---- 4. Adjustment log (the audit trail calibration_ratings alone cannot hold) ----

create table if not exists hr.calibration_adjustments (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references hr.calibration_sessions(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  cycle_id uuid not null references hr.review_cycles(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  previous_rating integer check (previous_rating between 1 and 5),
  new_rating integer not null check (new_rating between 1 and 5),
  previous_potential integer check (previous_potential between 1 and 3),
  new_potential integer check (new_potential between 1 and 3),
  reason text not null check (length(reason) between 1 and 500),
  adjusted_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists calibration_adjustments_session_idx on hr.calibration_adjustments (session_id, created_at desc);
create index if not exists calibration_adjustments_employee_idx on hr.calibration_adjustments (tenant_id, cycle_id, employee_id, created_at desc);

alter table hr.calibration_adjustments enable row level security;

drop policy if exists calibration_adjustments_select_owner_admin on hr.calibration_adjustments;
create policy calibration_adjustments_select_owner_admin on hr.calibration_adjustments
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists calibration_adjustments_insert_owner_admin on hr.calibration_adjustments;
create policy calibration_adjustments_insert_owner_admin on hr.calibration_adjustments
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

grant select, insert on hr.calibration_adjustments to authenticated;

-- ---- 5. hr.calibration_ratings: the missing owner/admin policies (table itself is unchanged) ----

drop policy if exists calibration_ratings_select_owner_admin on hr.calibration_ratings;
create policy calibration_ratings_select_owner_admin on hr.calibration_ratings
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists calibration_ratings_insert_owner_admin on hr.calibration_ratings;
create policy calibration_ratings_insert_owner_admin on hr.calibration_ratings
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists calibration_ratings_update_owner_admin on hr.calibration_ratings;
create policy calibration_ratings_update_owner_admin on hr.calibration_ratings
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

grant select, insert, update on hr.calibration_ratings to authenticated;

notify pgrst, 'reload schema';
