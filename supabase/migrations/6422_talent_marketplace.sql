-- 6422: Talent marketplace (gap register, Employee Management, "Talent marketplace" - MEDIUM).
-- Wave 13 closing audit.
--
-- WHAT WAS CHECKED LIVE (read-only, via Supabase MCP execute_sql against tgnlwebvbuppafytztym):
--   hr.opportunities and hr.opportunity_interest already exist live, with 0 rows in either table.
--   Both have row level security ENABLED but ZERO policies (pg_policies returns no rows for either
--   table), and NO grants at all to authenticated or anon (information_schema.role_table_grants
--   returns no rows for either table). That combination means nobody -- not even an owner -- can
--   currently read or write either table through PostgREST: RLS-enabled-with-no-policy denies every
--   row, and there is no grant to get past the table-privilege check in the first place. No backend
--   route anywhere in this repo (hr-service or otherwise) references "opportunity" or "marketplace".
--   This migration only adds the missing grants and policies; it does not touch any column or
--   existing data, and 0 live rows means there is nothing for a stricter policy to hide retroactively.
--
--   hr.opportunities columns (confirmed live, not guessed): id, tenant_id, title, description, kind
--   (check: project|role|cover|mentoring), department_id, skill_ids (uuid[]), hours_per_week,
--   starts_on, closes_on, status (check: open|filled|closed, default 'open'), posted_by (default
--   auth.uid()), created_at.
--   hr.opportunity_interest columns (confirmed live): opportunity_id, employee_id, tenant_id, note,
--   status (check: interested|accepted|declined, default 'interested'), created_at, decided_at.
--   Primary key is the composite (opportunity_id, employee_id) -- one interest row per employee per
--   opportunity. There is no 'withdrawn' status value, so "withdraw" in this feature means deleting
--   the row while it is still 'interested', not setting a status.
--   public.tenant_members.role is confirmed live as only: owner, admin, accountant, viewer (no
--   separate "manager" role) -- confirmed via "select distinct role from public.tenant_members".
--   hr.my_employee(p_tenant uuid) already exists live and returns the caller's own hr.employees row
--   for a tenant (SECURITY DEFINER, matches on employees.user_id = auth.uid()); reused below instead
--   of duplicating that lookup.
--
-- CLOSEST SIBLING PATTERN: hr.key_roles / hr.successors (migration 6410, wave 11) is the closest
-- precedent for "wire an existing, previously-unwritable HR table" in this exact service, but those
-- two already had a SELECT policy and needed only write policies added. Here nothing exists yet, so
-- both read and write policies are added from scratch. The role check itself follows the broader
-- "owner/admin manage, every tenant member reads the open/non-sensitive rows" convention used by
-- hr.competencies, hr.career_steps and hr.cert_types (inline tenant_members subqueries, not the
-- access.readable_tenants() grant system those two sibling tables use for their more confidential
-- succession data).
--
-- Because only owner/admin may create an opportunity (posted_by defaults to auth.uid(), i.e. the
-- owner/admin who posts it), "visible to owner/admin or the posting manager" collapses to just
-- "owner/admin", who already see every opportunity and every interest row in their tenant.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Undo:
--   revoke select, insert, update, delete on hr.opportunities from authenticated;
--   revoke select, insert, update, delete on hr.opportunity_interest from authenticated;
--   drop policy if exists opportunities_manage_owner_admin on hr.opportunities;
--   drop policy if exists opportunities_read_open_members on hr.opportunities;
--   drop policy if exists opportunity_interest_manage_owner_admin on hr.opportunity_interest;
--   drop policy if exists opportunity_interest_read_own on hr.opportunity_interest;
--   drop policy if exists opportunity_interest_insert_own on hr.opportunity_interest;
--   drop policy if exists opportunity_interest_delete_own on hr.opportunity_interest;

alter table hr.opportunities enable row level security;
alter table hr.opportunity_interest enable row level security;

-- ---------------------------------------------------------------- hr.opportunities

drop policy if exists opportunities_manage_owner_admin on hr.opportunities;
create policy opportunities_manage_owner_admin on hr.opportunities
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- Any tenant member (owner, admin, accountant or viewer) may read an open opportunity; owner/admin
-- already see every status through the policy above.
drop policy if exists opportunities_read_open_members on hr.opportunities;
create policy opportunities_read_open_members on hr.opportunities
  for select to authenticated
  using (
    status = 'open'
    and tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
  );

grant select, insert, update, delete on hr.opportunities to authenticated;

-- ---------------------------------------------------------------- hr.opportunity_interest

-- Owner/admin manage every interest row in their tenant (list who's interested, record a decision).
drop policy if exists opportunity_interest_manage_owner_admin on hr.opportunity_interest;
create policy opportunity_interest_manage_owner_admin on hr.opportunity_interest
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- An employee may see their own interest rows (to know what they have expressed interest in).
drop policy if exists opportunity_interest_read_own on hr.opportunity_interest;
create policy opportunity_interest_read_own on hr.opportunity_interest
  for select to authenticated
  using (employee_id in (select id from hr.employees where tenant_id = opportunity_interest.tenant_id and user_id = auth.uid()));

-- An employee may express interest only as themself.
drop policy if exists opportunity_interest_insert_own on hr.opportunity_interest;
create policy opportunity_interest_insert_own on hr.opportunity_interest
  for insert to authenticated
  with check (employee_id in (select id from hr.employees where tenant_id = opportunity_interest.tenant_id and user_id = auth.uid()));

-- An employee may withdraw (delete) only their own interest row.
drop policy if exists opportunity_interest_delete_own on hr.opportunity_interest;
create policy opportunity_interest_delete_own on hr.opportunity_interest
  for delete to authenticated
  using (employee_id in (select id from hr.employees where tenant_id = opportunity_interest.tenant_id and user_id = auth.uid()));

grant select, insert, update, delete on hr.opportunity_interest to authenticated;

notify pgrst, 'reload schema';
