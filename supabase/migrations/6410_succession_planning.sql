-- 6410: Succession planning (394-item gap register, Employee Management, "Succession planning AI" - MEDIUM).
-- Wave 11 closing audit, slice lines 171-340.
--
-- WHAT WAS CHECKED LIVE (read-only, via Supabase MCP execute_sql against tgnlwebvbuppafytztym):
--   hr.key_roles and hr.successors already exist live, with seed rows (8 each), and already have RLS
--   enabled with one SELECT policy each ("access_view", gated by access.readable_tenants('hr.view')).
--   Neither table has any INSERT/UPDATE/DELETE policy, so nobody -- not even an owner -- can currently
--   write a key role or a successor through PostgREST. No backend route anywhere in this repo
--   (hr-service or otherwise) references either table. This migration only adds the missing write
--   policies; it does not touch the existing read policy or any column, and is safe to run against the
--   live database as a no-op if it is ever applied there before this branch merges.
--
-- WHY owner/admin only for writes: a flight-risk rating and a successor's performance/potential score
-- are the same shape of sensitive individual HR data as pay equity (6290) and retention risk (6362),
-- both owner/admin end to end. The existing broad SELECT stays as-is (not this migration's call to
-- narrow), but writes follow the established convention for this class of data.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop policy key_roles_write_owner_admin on hr.key_roles;
--       drop policy successors_write_owner_admin on hr.successors;

alter table hr.key_roles enable row level security;
alter table hr.successors enable row level security;

drop policy if exists key_roles_write_owner_admin on hr.key_roles;
create policy key_roles_write_owner_admin on hr.key_roles
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists key_roles_update_owner_admin on hr.key_roles;
create policy key_roles_update_owner_admin on hr.key_roles
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists key_roles_delete_owner_admin on hr.key_roles;
create policy key_roles_delete_owner_admin on hr.key_roles
  for delete to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists successors_write_owner_admin on hr.successors;
create policy successors_write_owner_admin on hr.successors
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists successors_update_owner_admin on hr.successors;
create policy successors_update_owner_admin on hr.successors
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists successors_delete_owner_admin on hr.successors;
create policy successors_delete_owner_admin on hr.successors
  for delete to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

grant insert, update, delete on hr.key_roles to authenticated;
grant insert, update, delete on hr.successors to authenticated;

notify pgrst, 'reload schema';
