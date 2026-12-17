-- 6430: Interview feedback automation (gap register: "Interview feedback automation", HIGH, and
-- "Hiring manager workflows", HIGH). Wave 13.
--
-- WHAT WAS CHECKED LIVE (read-only, via Supabase MCP execute_sql against tgnlwebvbuppafytztym):
--   hr.interviews, hr.scorecards and hr.manager_decisions already exist live. Despite the gap
--   register entries saying "0 rows", they are NOT empty: hr.interviews has 3 seed rows,
--   hr.scorecards has 2 seed rows, hr.manager_decisions has 0 rows. This migration does not touch
--   any existing row.
--   hr.interviews and hr.scorecards already have RLS enabled with two SELECT-only policies each:
--     "access_view" (restrictive, gated by access.readable_tenants('hr.view')) and
--     "tenant_rows" (permissive, hr.is_manager(tenant_id) i.e. owner/admin only).
--   Neither has any INSERT/UPDATE/DELETE policy, so nobody (not even an owner) can currently write
--   a row through PostgREST, and nobody but an owner/admin can even read one.
--   hr.manager_decisions has RLS enabled but ZERO policies of any kind, so it is fully locked --
--   nobody can read or write it at all today.
--   author_id (scorecards), created_by/interviewer_ids (interviews) and decided_by
--   (manager_decisions) are plain uuid/uuid[] columns with NO foreign key -- confirmed live that
--   the seed value in both hr.interviews.interviewer_ids and hr.scorecards.author_id
--   (684da5d4-b128-4226-b8b8-e191b2544688) is an auth.users.id, not an hr.employees.id. So "the
--   interviewer" below is compared against auth.uid() directly, not against hr.employees.
--   Confirmed hr.is_manager(tenant_id) already means exactly owner/admin (it reads
--   public.tenant_members.role in ('owner','admin')) and that public.tenant_members.role only ever
--   holds owner/admin/accountant/viewer -- there is no separate "manager" role in this app, so the
--   hiring-manager step below is owner/admin, same as hr.is_manager() everywhere else in this schema.
--   No backend route anywhere in this repo (hr-service or otherwise) references scorecards,
--   interviews or manager_decisions by name before this change.
--
-- WHAT THIS ADDS:
--   hr.is_scorecard_interviewer(p_tenant, p_interview): true when the calling user is listed in
--   that interview's interviewer_ids for that tenant. Security definer (like hr.is_manager and
--   access.readable_tenants already are), so a plain interviewer can be checked against
--   hr.interviews without first needing read access to that table.
--   hr.scorecards: a SELECT policy for a scorecard's own author (added to the existing owner/admin
--   SELECT, combined with OR, same as any two permissive policies); INSERT/UPDATE for the author
--   of their own scorecard (when tied to an interview, only if they are listed as an interviewer on
--   it; untied scorecards are author-only with no interview to check against -- the live seed data
--   already has one such row) or owner/admin for either; DELETE for owner/admin only.
--   hr.manager_decisions: the same access_view + tenant_rows SELECT pair as its sibling tables
--   (owner/admin only, still gated by access.readable_tenants('hr.view')), plus INSERT/UPDATE
--   limited to owner/admin, with the acting owner/admin always recorded as decided_by.
--   hr.interviews is read-only here; this migration adds no write policy to it, since nothing in
--   this wave creates or edits an interview row.
--
-- Deterministic only: a per-competency rating a human interviewer types in, and a plain average
-- read back. No AI/ML scoring of interview performance.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Undo:
--   drop policy if exists scorecards_select_own on hr.scorecards;
--   drop policy if exists scorecards_insert on hr.scorecards;
--   drop policy if exists scorecards_update on hr.scorecards;
--   drop policy if exists scorecards_delete on hr.scorecards;
--   drop policy if exists manager_decisions_access_view on hr.manager_decisions;
--   drop policy if exists manager_decisions_tenant_rows on hr.manager_decisions;
--   drop policy if exists manager_decisions_insert on hr.manager_decisions;
--   drop policy if exists manager_decisions_update on hr.manager_decisions;
--   drop function if exists hr.is_scorecard_interviewer(uuid, uuid);

create or replace function hr.is_scorecard_interviewer(p_tenant uuid, p_interview uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from hr.interviews i
    where i.id = p_interview
      and i.tenant_id = p_tenant
      and auth.uid() = any (i.interviewer_ids)
  );
$$;

revoke all on function hr.is_scorecard_interviewer(uuid, uuid) from public;
grant execute on function hr.is_scorecard_interviewer(uuid, uuid) to authenticated;

-- hr.scorecards: add write access and a self-read, leave the existing owner/admin read policy alone.
alter table hr.scorecards enable row level security;

drop policy if exists scorecards_select_own on hr.scorecards;
create policy scorecards_select_own on hr.scorecards
  for select to authenticated
  using (author_id = auth.uid());

drop policy if exists scorecards_insert on hr.scorecards;
create policy scorecards_insert on hr.scorecards
  for insert to authenticated
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and author_id = auth.uid()
    and (
      hr.is_manager(tenant_id)
      or interview_id is null
      or hr.is_scorecard_interviewer(tenant_id, interview_id)
    )
  );

drop policy if exists scorecards_update on hr.scorecards;
create policy scorecards_update on hr.scorecards
  for update to authenticated
  using (hr.is_manager(tenant_id) or author_id = auth.uid())
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and author_id = auth.uid()
    and (
      hr.is_manager(tenant_id)
      or interview_id is null
      or hr.is_scorecard_interviewer(tenant_id, interview_id)
    )
  );

drop policy if exists scorecards_delete on hr.scorecards;
create policy scorecards_delete on hr.scorecards
  for delete to authenticated
  using (hr.is_manager(tenant_id));

grant insert, update, delete on hr.scorecards to authenticated;

-- hr.manager_decisions: currently zero policies at all (RLS enabled = fully locked). Give it the
-- same read shape as its sibling tables, plus owner/admin-only writes.
alter table hr.manager_decisions enable row level security;

drop policy if exists manager_decisions_access_view on hr.manager_decisions;
create policy manager_decisions_access_view on hr.manager_decisions as restrictive
  for select to authenticated
  using (tenant_id in (select access.readable_tenants('hr.view')));

drop policy if exists manager_decisions_tenant_rows on hr.manager_decisions;
create policy manager_decisions_tenant_rows on hr.manager_decisions
  for select to authenticated
  using (hr.is_manager(tenant_id));

drop policy if exists manager_decisions_insert on hr.manager_decisions;
create policy manager_decisions_insert on hr.manager_decisions
  for insert to authenticated
  with check (hr.is_manager(tenant_id) and decided_by = auth.uid());

drop policy if exists manager_decisions_update on hr.manager_decisions;
create policy manager_decisions_update on hr.manager_decisions
  for update to authenticated
  using (hr.is_manager(tenant_id))
  with check (hr.is_manager(tenant_id) and decided_by = auth.uid());

grant select, insert, update on hr.manager_decisions to authenticated;

notify pgrst, 'reload schema';
