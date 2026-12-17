-- 6423: RLS and grants for the continuous feedback and 1:1 coaching tables (hr-service
-- /feedback-notes and /one-on-ones). Chosen as 6423 against this branch's file history (highest
-- here was 6421_marketing_channel_campaigns_ab_tests_rls.sql); the live database has moved on
-- under other wave-13 branches, so a renumber at merge is expected -- check for a collision there.
--
-- hr.feedback_notes and hr.oo_series / hr.oo_meetings / hr.oo_actions / hr.oo_goal_links /
-- hr.oo_agenda_items / hr.oo_private_notes / hr.one_on_ones already exist live with seed rows and
-- row_security enabled, but each one carries only a single RESTRICTIVE "access_view" policy copied
-- from the generic hr access-brain gate and NO permissive policy and NO grant to authenticated at
-- all. A RESTRICTIVE policy narrows a PERMISSIVE one; with none, every one of these tables is
-- completely unreadable and unwritable by anyone, through PostgREST or this service's queries.
-- That is the "zero backend wiring" this migration and the matching hr-service routes fix.
--
-- Gap meaning, from the gap register:
--   Continuous feedback engine (HIGH)   hr.feedback_notes -- lightweight, informal notes anyone can
--                                        leave about a colleague at any time, not a formal review.
--   Coaching tools (MEDIUM)             hr.oo_series/oo_meetings/oo_actions/oo_goal_links -- a
--                                        recurring 1:1 series between a manager and report, logged
--                                        meetings, action items, and links to the report's own goals.
--
-- Visibility rules this migration enforces:
--   a feedback note     -- its subject, its author, and owners/admins. Private coaching feedback,
--                           never public, matching the task's own wording.
--   a 1:1 series/meeting/action/goal link -- the manager and report on that series, plus
--                           owners/admins.
--   an oo_private_notes row -- its own author only, including owners/admins who are not that
--                           author: the table name says private, and nothing asked for an
--                           exception, so none is made.
--   hr.one_on_ones      -- the subject employee and the row's creator, plus owners/admins. This is
--                           an older, separate single-row 1:1 log tied to hr.appraisals, not the
--                           oo_series design the gap register and the hr-service routes build on;
--                           only its RLS is fixed here (read-only grant), no new routes. See the
--                           wave report for why this is left for a later wave.
--   hr.oo_agenda_items  -- the same series participants and owners/admins (read-only grant: no
--                           route was asked for shared agenda items this wave, only the series,
--                           meeting, action and goal-link routes the task named).
--
-- Deterministic only. No AI/ML: nothing here scores, summarises or ranks the free text people write.
-- Tenant-scoped throughout, RLS through public.tenant_members and the existing access.readable_tenants
-- gate. Additive only; every policy and grant below is dropped or revoked first so this file can run
-- again safely.
-- Undo: drop function hr.my_employee_id(uuid); drop function hr.oo_goal_in_tenant(uuid, uuid, uuid);
--       then drop each policy named below and revoke the grants it adds. No table or column is created
--       or dropped by this migration.

-- ---------------------------------------------------------------------------------------- helpers

-- The caller's own hr.employees.id in this tenant, or null (an owner/admin with no employee record,
-- or someone who isn't a member at all). Security definer so it can read hr.employees once here
-- instead of every policy below needing its own join, and so hr-service can call it directly as an
-- RPC to find out who it's inserting a note or series as.
create or replace function hr.my_employee_id(p_tenant uuid)
returns uuid
language sql
stable
security definer
set search_path to ''
as $$
  select e.id from hr.employees e
  where e.tenant_id = p_tenant and e.user_id = auth.uid()
  limit 1;
$$;

revoke all on function hr.my_employee_id(uuid) from public, anon;
grant execute on function hr.my_employee_id(uuid) to authenticated;

-- A goal link is only ever allowed to the report's own goal: same tenant, same employee as the
-- series' report. Security definer because hr.goals carries only the same bare RESTRICTIVE gate as
-- the tables this migration fixes (it is not part of this wave's scope, so its own RLS is left
-- alone); this lets the oo_goal_links policy below check it without needing hr.goals readable.
create or replace function hr.oo_goal_in_tenant(p_tenant uuid, p_goal uuid, p_employee uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (
    select 1 from hr.goals g
    where g.id = p_goal and g.tenant_id = p_tenant and g.employee_id = p_employee
  );
$$;

revoke all on function hr.oo_goal_in_tenant(uuid, uuid, uuid) from public, anon;
grant execute on function hr.oo_goal_in_tenant(uuid, uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------- feedback_notes

drop policy if exists feedback_notes_select on hr.feedback_notes;
create policy feedback_notes_select on hr.feedback_notes
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      to_employee_id in (select id from hr.employees where tenant_id = feedback_notes.tenant_id and user_id = auth.uid())
      or from_employee_id in (select id from hr.employees where tenant_id = feedback_notes.tenant_id and user_id = auth.uid())
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Anyone who belongs to the tenant can leave feedback, but only as themselves
drop policy if exists feedback_notes_insert on hr.feedback_notes;
create policy feedback_notes_insert on hr.feedback_notes
  for insert to authenticated
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and from_employee_id in (select id from hr.employees where tenant_id = feedback_notes.tenant_id and user_id = auth.uid())
    -- the FK on to_employee_id only checks the employee exists, not that it's in this tenant
    and to_employee_id in (select id from hr.employees where tenant_id = feedback_notes.tenant_id)
  );

revoke all on hr.feedback_notes from public, anon;
-- Feedback notes are a record once written: no update or delete policy, so none is possible
grant select, insert on hr.feedback_notes to authenticated;

-- -------------------------------------------------------------------------------------- oo_series

drop policy if exists oo_series_select on hr.oo_series;
create policy oo_series_select on hr.oo_series
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      manager_id in (select id from hr.employees where tenant_id = oo_series.tenant_id and user_id = auth.uid())
      or employee_id in (select id from hr.employees where tenant_id = oo_series.tenant_id and user_id = auth.uid())
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- A series is started by the manager side of it, or by an owner/admin setting one up for someone else
drop policy if exists oo_series_insert on hr.oo_series;
create policy oo_series_insert on hr.oo_series
  for insert to authenticated
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    -- the FKs on manager_id/employee_id only check the employee exists, not that it's in this tenant
    and employee_id in (select id from hr.employees where tenant_id = oo_series.tenant_id)
    and (
      manager_id in (select id from hr.employees where tenant_id = oo_series.tenant_id and user_id = auth.uid())
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Cadence, next date and pausing a series stay with the manager side (or owner/admin); the report
-- can see the series but does not edit it
drop policy if exists oo_series_update on hr.oo_series;
create policy oo_series_update on hr.oo_series
  for update to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      manager_id in (select id from hr.employees where tenant_id = oo_series.tenant_id and user_id = auth.uid())
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  )
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      manager_id in (select id from hr.employees where tenant_id = oo_series.tenant_id and user_id = auth.uid())
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

revoke all on hr.oo_series from public, anon;
grant select, insert, update on hr.oo_series to authenticated;

-- ------------------------------------------------------------------------------------- oo_meetings

drop policy if exists oo_meetings_select on hr.oo_meetings;
create policy oo_meetings_select on hr.oo_meetings
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_meetings.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Either side of the series can log or update a meeting (plan one, add shared notes, record mood)
drop policy if exists oo_meetings_write on hr.oo_meetings;
create policy oo_meetings_write on hr.oo_meetings
  for all to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_meetings.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  )
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_meetings.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

revoke all on hr.oo_meetings from public, anon;
-- No delete policy: a held or cancelled meeting stays as a record
grant select, insert, update on hr.oo_meetings to authenticated;

-- -------------------------------------------------------------------------------------- oo_actions

drop policy if exists oo_actions_select on hr.oo_actions;
create policy oo_actions_select on hr.oo_actions
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_actions.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Either side of the series can add an action item, as long as it is filed under one of their meetings
drop policy if exists oo_actions_insert on hr.oo_actions;
create policy oo_actions_insert on hr.oo_actions
  for insert to authenticated
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and meeting_id in (select id from hr.oo_meetings where tenant_id = oo_actions.tenant_id and series_id = oo_actions.series_id)
    -- the FK on action_owner only checks the employee exists, not that it's in this tenant
    and action_owner in (select id from hr.employees where tenant_id = oo_actions.tenant_id)
    and (
      series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_actions.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Marking an action done (or editing it) is open to whoever owns it or either side of the series
drop policy if exists oo_actions_update on hr.oo_actions;
create policy oo_actions_update on hr.oo_actions
  for update to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      action_owner in (select id from hr.employees where tenant_id = oo_actions.tenant_id and user_id = auth.uid())
      or series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_actions.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  )
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    -- the FK on action_owner only checks the employee exists, not that it's in this tenant
    and action_owner in (select id from hr.employees where tenant_id = oo_actions.tenant_id)
    and (
      action_owner in (select id from hr.employees where tenant_id = oo_actions.tenant_id and user_id = auth.uid())
      or series_id in (
        select s.id from hr.oo_series s
        where s.tenant_id = oo_actions.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

revoke all on hr.oo_actions from public, anon;
grant select, insert, update on hr.oo_actions to authenticated;

-- ------------------------------------------------------------------------------------ oo_goal_links

drop policy if exists oo_goal_links_select on hr.oo_goal_links;
create policy oo_goal_links_select on hr.oo_goal_links
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      meeting_id in (
        select m.id from hr.oo_meetings m
        join hr.oo_series s on s.id = m.series_id and s.tenant_id = m.tenant_id
        where m.tenant_id = oo_goal_links.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

-- Linking (or unlinking) a goal needs it to be the report's own goal, checked by hr.oo_goal_in_tenant
-- so this policy does not itself need hr.goals to be readable (it is out of this wave's scope)
drop policy if exists oo_goal_links_write on hr.oo_goal_links;
create policy oo_goal_links_write on hr.oo_goal_links
  for all to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      meeting_id in (
        select m.id from hr.oo_meetings m
        join hr.oo_series s on s.id = m.series_id and s.tenant_id = m.tenant_id
        where m.tenant_id = oo_goal_links.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  )
  with check (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and exists (
      select 1 from hr.oo_meetings m
      join hr.oo_series s on s.id = m.series_id and s.tenant_id = m.tenant_id
      where m.id = oo_goal_links.meeting_id and m.tenant_id = oo_goal_links.tenant_id
        and hr.oo_goal_in_tenant(oo_goal_links.tenant_id, oo_goal_links.goal_id, s.employee_id)
        and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
             or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
             or oo_goal_links.tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
    )
  );

revoke all on hr.oo_goal_links from public, anon;
grant select, insert, delete on hr.oo_goal_links to authenticated;

-- -------------------------------------------------------------------------------- oo_agenda_items
-- Read-only this wave: shared agenda items were found live alongside the series/meetings/actions/
-- goal-links the task named, but no route for them was asked for, so only their RLS is fixed.

drop policy if exists oo_agenda_items_select on hr.oo_agenda_items;
create policy oo_agenda_items_select on hr.oo_agenda_items
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      meeting_id in (
        select m.id from hr.oo_meetings m
        join hr.oo_series s on s.id = m.series_id and s.tenant_id = m.tenant_id
        where m.tenant_id = oo_agenda_items.tenant_id
          and (s.manager_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid())
               or s.employee_id in (select id from hr.employees where tenant_id = s.tenant_id and user_id = auth.uid()))
      )
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

revoke all on hr.oo_agenda_items from public, anon;
grant select on hr.oo_agenda_items to authenticated;

-- ------------------------------------------------------------------------------- oo_private_notes
-- Private means private: only the note's own author can see it, full stop, including owners and
-- admins who did not write it. Read-only grant this wave; no route asked for these either.
-- author_id has no FK and no default, so whether it stores auth.uid() directly (like created_by/
-- added_by elsewhere in this file) or an hr.employees.id (like oo_actions.action_owner) is not
-- decided by the schema; this checks both so the note is never shown to anyone but its real author
-- under either reading.

drop policy if exists oo_private_notes_select on hr.oo_private_notes;
create policy oo_private_notes_select on hr.oo_private_notes
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      author_id = auth.uid()
      or author_id in (select id from hr.employees where tenant_id = oo_private_notes.tenant_id and user_id = auth.uid())
    )
  );

revoke all on hr.oo_private_notes from public, anon;
grant select on hr.oo_private_notes to authenticated;

-- ----------------------------------------------------------------------------------- one_on_ones
-- The older, single-row 1:1 log tied to hr.appraisals (see the header). Only RLS is fixed here: the
-- subject employee and whoever logged it can see it, plus owners/admins. No new route this wave.

drop policy if exists one_on_ones_select on hr.one_on_ones;
create policy one_on_ones_select on hr.one_on_ones
  for select to authenticated
  using (
    tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
    and (
      employee_id in (select id from hr.employees where tenant_id = one_on_ones.tenant_id and user_id = auth.uid())
      or created_by = auth.uid()
      or tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin'))
    )
  );

revoke all on hr.one_on_ones from public, anon;
grant select on hr.one_on_ones to authenticated;

notify pgrst, 'reload schema';
