-- Access lifecycle management (competitive-gap register, category 56 "Role-Based Access":
-- "Access lifecycle management"). public.tenant_members has no status, created_at-only, and its
-- onboarding (accept_invite), role-change (set_member_role) and offboarding (remove_member)
-- functions changed it with no record of who did it or what changed -- remove_member hard-deletes
-- the row, so the history disappears with it. This adds an additive, append-only log scoped to
-- tenant_members changes only (not a general audit log -- see accounting.audit_log /
-- compliance.audit_log for that), plus a stale-access report for members who are still active but
-- have not signed in for a while, mirroring compliance.sox_control_overdue's overdue-detection and
-- compliance.sox_overdue_notify's notify pattern (migration 6393), applied to inactive members
-- instead of overdue SOX controls.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- ---- The lifecycle log ----

create table if not exists public.tenant_member_lifecycle_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  -- Not a foreign key to tenant_members: a member_removed event must outlive the deleted row.
  user_id uuid not null,
  event_type text not null check (event_type in ('member_added', 'role_changed', 'member_removed')),
  old_role text,
  new_role text,
  -- Who made the change; auth.uid() at the time, kept even after that user later leaves.
  performed_by uuid,
  created_at timestamptz not null default now()
);

create index if not exists tenant_member_lifecycle_events_tenant_idx
  on public.tenant_member_lifecycle_events (tenant_id, created_at desc);

create index if not exists tenant_member_lifecycle_events_user_idx
  on public.tenant_member_lifecycle_events (tenant_id, user_id, created_at desc);

alter table public.tenant_member_lifecycle_events enable row level security;

-- Membership history is sensitive: only owners and admins may read it, never accountant/viewer.
drop policy if exists tenant_member_lifecycle_events_owner_admin_read on public.tenant_member_lifecycle_events;
create policy tenant_member_lifecycle_events_owner_admin_read
  on public.tenant_member_lifecycle_events
  for select
  using (
    exists (
      select 1 from public.tenant_members m
      where m.tenant_id = tenant_member_lifecycle_events.tenant_id
        and m.user_id = auth.uid()
        and m.role in ('owner', 'admin')
    )
  );
-- Deliberately no insert/update/delete policy: rows are written only by the SECURITY DEFINER
-- functions below (as the table owner), never directly by a client role.

-- ---- Wire the log into the three existing membership-change functions ----
-- Same bodies as live today, with one insert into tenant_member_lifecycle_events added to each.

create or replace function public.accept_invite(p_invite uuid)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  invite public.tenant_invites;
  v_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  select i.* into invite
    from public.tenant_invites i
    join auth.users u on u.id = auth.uid()
    where i.id = p_invite and i.email = lower(u.email) and u.email_confirmed_at is not null
      and i.accepted_at is null and i.expires_at > now()
    for update of i;
  if not found then
    raise exception 'Invite not found';
  end if;
  if exists (select 1 from public.tenant_members where tenant_id = invite.tenant_id and user_id = auth.uid()) then
    raise exception 'You are already in this company';
  end if;

  v_limit := sysadmin.plan_limit(invite.tenant_id, 'users');
  if v_limit is not null and (select count(*) from public.tenant_members where tenant_id = invite.tenant_id) >= v_limit then
    raise exception 'This company has reached its free-plan user limit. Ask an owner to upgrade.';
  end if;

  insert into public.tenant_members (tenant_id, user_id, role)
    values (invite.tenant_id, auth.uid(), invite.role);
  insert into public.tenant_member_lifecycle_events (tenant_id, user_id, event_type, new_role, performed_by)
    values (invite.tenant_id, auth.uid(), 'member_added', invite.role, auth.uid());
  update public.tenant_invites set accepted_at = now() where id = p_invite;
  return invite.tenant_id;
end;
$function$;

create or replace function public.set_member_role(p_tenant uuid, p_user uuid, p_role text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  me_role text := accounting.require_manager(p_tenant);
  target_role text;
begin
  select role into target_role from public.tenant_members where tenant_id = p_tenant and user_id = p_user;
  if target_role is null then
    raise exception 'Member not found';
  end if;
  if p_user = auth.uid() then
    raise exception 'You cannot change your own role';
  end if;
  if p_role not in ('admin', 'accountant', 'viewer') then
    raise exception 'Choose a role';
  end if;
  if target_role = 'owner' then
    raise exception 'The owner''s role cannot be changed';
  end if;
  if me_role <> 'owner' and (target_role = 'admin' or p_role = 'admin') then
    raise exception 'Only the owner can change admins';
  end if;

  update public.tenant_members set role = p_role where tenant_id = p_tenant and user_id = p_user;
  insert into public.tenant_member_lifecycle_events (tenant_id, user_id, event_type, old_role, new_role, performed_by)
    values (p_tenant, p_user, 'role_changed', target_role, p_role, auth.uid());
end;
$function$;

create or replace function public.remove_member(p_tenant uuid, p_user uuid)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  me_role text := accounting.require_manager(p_tenant);
  target_role text;
begin
  select role into target_role from public.tenant_members where tenant_id = p_tenant and user_id = p_user;
  if target_role is null then
    raise exception 'Member not found';
  end if;
  if p_user = auth.uid() then
    raise exception 'You cannot remove yourself';
  end if;
  if target_role = 'owner' then
    raise exception 'The owner cannot be removed';
  end if;
  if target_role = 'admin' and me_role <> 'owner' then
    raise exception 'Only the owner can remove an admin';
  end if;

  -- Logged before the delete: the row the log points at via user_id is about to be gone.
  insert into public.tenant_member_lifecycle_events (tenant_id, user_id, event_type, old_role, performed_by)
    values (p_tenant, p_user, 'member_removed', target_role, auth.uid());
  delete from public.tenant_members where tenant_id = p_tenant and user_id = p_user;
end;
$function$;

-- ---- Read side: the lifecycle log, owner/admin only ----

create or replace function public.tenant_member_lifecycle(p_tenant uuid)
 returns table (
   id uuid, user_id uuid, email text, event_type text, old_role text, new_role text,
   performed_by uuid, performed_by_email text, created_at timestamptz
 )
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
begin
  perform accounting.require_manager(p_tenant);
  return query
    select e.id, e.user_id, u.email, e.event_type, e.old_role, e.new_role, e.performed_by, p.email, e.created_at
      from public.tenant_member_lifecycle_events e
      left join auth.users u on u.id = e.user_id
      left join auth.users p on p.id = e.performed_by
     where e.tenant_id = p_tenant
     order by e.created_at desc
     limit 200;
end;
$function$;

-- ---- Stale-access report: members still on the team but inactive for a while ----

create or replace function public.stale_tenant_members(p_tenant uuid, p_threshold_days integer default 90)
 returns table (
   user_id uuid, email text, role text, member_since timestamptz, last_sign_in_at timestamptz, days_inactive integer
 )
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
begin
  perform accounting.require_manager(p_tenant);
  if p_threshold_days is null or p_threshold_days < 1 then
    raise exception 'Choose a threshold of at least one day';
  end if;
  return query
    select m.user_id, u.email, m.role, m.created_at, u.last_sign_in_at,
           (current_date - coalesce(u.last_sign_in_at, m.created_at)::date)::integer as days_inactive
      from public.tenant_members m
      join auth.users u on u.id = m.user_id
     where m.tenant_id = p_tenant
       and m.role <> 'owner' -- the owner is never flagged for removal by this report
       and coalesce(u.last_sign_in_at, m.created_at) < now() - make_interval(days => p_threshold_days)
     order by coalesce(u.last_sign_in_at, m.created_at) asc;
end;
$function$;

-- Notify owners/admins about one stale member. Runs as postgres from the sweep below (not gated by
-- accounting.require_manager, same as compliance.sox_overdue_notify), so it must never be reachable
-- from a client role directly.
create or replace function public.stale_tenant_member_notify(p_tenant uuid, p_user uuid, p_email text, p_days_inactive integer)
 returns void
 language sql
 security definer
 set search_path to ''
as $function$
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id,
         'A team member looks inactive',
         coalesce(p_email, 'A member') || ' has not signed in for ' || p_days_inactive
           || ' days. Review their access and remove it if they have left.',
         '/dashboard/settings/team',
         -- Re-dedupes about once a month per member rather than on every sweep run.
         'stale-access:' || p_tenant || ':' || p_user || ':' || (p_days_inactive / 30),
         'access'
    from public.tenant_members m
   where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
$function$;

-- One tenant's sweep: notify for every member past the threshold. Mirrors
-- compliance.sox_overdue_sweep_tenant's shape (migration 6393); scheduling it across every tenant
-- (pg_cron) is left to a follow-up, same as that migration notes for its own sweep, so this stays a
-- narrow, additive change.
create or replace function public.stale_access_sweep_tenant(p_tenant uuid, p_threshold_days integer default 90)
 returns integer
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_row record;
  v_count integer := 0;
begin
  for v_row in
    select m.user_id, u.email, (current_date - coalesce(u.last_sign_in_at, m.created_at)::date)::integer as days_inactive
      from public.tenant_members m
      join auth.users u on u.id = m.user_id
     where m.tenant_id = p_tenant
       and m.role <> 'owner'
       and coalesce(u.last_sign_in_at, m.created_at) < now() - make_interval(days => p_threshold_days)
  loop
    perform public.stale_tenant_member_notify(p_tenant, v_row.user_id, v_row.email, v_row.days_inactive);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$function$;
