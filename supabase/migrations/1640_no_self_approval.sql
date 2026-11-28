-- 1640: No self-approval on money paths.
-- The person who created or submitted an item can't also approve it. Checked in the database, on the
-- row itself, so every way in (single approve, bulk approve, approvals inbox, agents) gets the same rule.
--
-- Covered here (these had no creator check, or let owners/admins through):
--   bills (draft -> approved/open), AP payment runs (draft -> approved), pay runs (draft -> approved),
--   expense claims (submitted -> approved), staff loans (requested -> approved).
-- Already blocked before this migration and left as they were: AP bill approvals (ap_decide_bill),
--   bank transfers above the company's approval limit (decide_payment_order), spend requests,
--   budget transfers, insurance claims above the claim limit. Purchase orders and purchase requests
--   already block the requester unless nobody else can approve; this migration only logs that case.
--
-- Company setting: on by default. Only an owner can turn it off, with a reason; the change is written
-- to the audit log. If nobody else in the company can approve (owners and admins, plus accountants for
-- payroll when the company lets accountants run payroll), the approval goes through and is written to
-- the audit log as self-approved.
-- Agents: an automatic agent run (planning.run_agent, auto mode) can never approve on these paths,
-- whatever the setting. The item stays for a person.
-- Scheduled jobs (no signed-in user) and data imports are not approvals by a person and are not checked.
--
-- Additive: one table, new functions, new triggers. No existing function is replaced. No DROP TRIGGER here:
-- it would take an exclusive lock on busy tables (bills, pay runs); CREATE TRIGGER does not block reads.
-- Undo: supabase/rollback/1640_no_self_approval_down.sql

-- Give up rather than queue behind a long transaction and hold up everyone else's reads
set local lock_timeout = '10s';

create table if not exists access.self_approval_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  enabled boolean not null default true,
  reason text check (reason is null or length(reason) <= 500),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table access.self_approval_settings enable row level security;
revoke all on access.self_approval_settings from public, anon, authenticated;

-- Every change to the setting lands in the company audit log
create trigger audit_row after insert or update on access.self_approval_settings
  for each row execute function accounting.audit_row();

create or replace function access.self_approval_on(p_tenant uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select s.enabled from access.self_approval_settings s where s.tenant_id = p_tenant), true);
$$;

-- The one check every money path calls. Internal: only the triggers below call it.
create or replace function access.no_self_approval(p_tenant uuid, p_path text, p_record uuid, p_creators uuid[],
  p_label text, p_roles text[] default array['owner', 'admin'])
returns void language plpgsql security definer set search_path to '' as $$
declare
  v_user uuid := auth.uid();
  v_ctx text;
  v_creators uuid[] := array_remove(coalesce(p_creators, '{}'::uuid[]), null);
  v_others int;
begin
  -- No signed-in person (scheduled jobs, server work): not an approval by someone
  if v_user is null then return; end if;

  -- An agent's automatic run never approves money on its own
  get diagnostics v_ctx = pg_context;
  if v_ctx ~ 'function planning\.run_agent\(' then
    raise exception 'An agent prepared this, so a person needs to approve it';
  end if;

  if not (v_user = any(v_creators)) then return; end if;
  if not access.self_approval_on(p_tenant) then return; end if;

  select count(*) into v_others from public.tenant_members m
    where m.tenant_id = p_tenant and m.role = any(p_roles) and m.user_id <> all(array_append(v_creators, v_user));
  if v_others > 0 then
    raise exception 'You created this, so someone else needs to approve it';
  end if;

  -- Nobody else can approve: allowed, and recorded
  insert into accounting.audit_log (tenant_id, schema_name, table_name, row_id, label, action, user_id, user_email, changes)
  values (p_tenant, 'access', 'self_approval', p_record::text, left('Self-approved ' || coalesce(p_label, p_path), 200), 'update',
    v_user, auth.jwt()->>'email',
    jsonb_build_object('self_approved', true, 'path', p_path, 'reason', 'Nobody else in the company can approve this'));
end $$;

-- Purchase orders and requests keep their own check; this only records when the requester approved
-- because nobody else could.
create or replace function access.log_self_approved(p_tenant uuid, p_path text, p_record uuid, p_label text)
returns void language sql security definer set search_path to '' as $$
  insert into accounting.audit_log (tenant_id, schema_name, table_name, row_id, label, action, user_id, user_email, changes)
  values (p_tenant, 'access', 'self_approval', p_record::text, left('Self-approved ' || coalesce(p_label, p_path), 200), 'update',
    auth.uid(), auth.jwt()->>'email',
    jsonb_build_object('self_approved', true, 'path', p_path, 'reason', 'Nobody else in the company can approve this'));
$$;

revoke all on function access.self_approval_on(uuid) from public, anon, authenticated;
revoke all on function access.no_self_approval(uuid, text, uuid, uuid[], text, text[]) from public, anon, authenticated;
revoke all on function access.log_self_approved(uuid, text, uuid, text) from public, anon, authenticated;

-- Setting: read by any member, changed only by an owner
create or replace function access.self_approval_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := access.base_role(p_tenant, auth.uid()); s access.self_approval_settings;
begin
  if auth.uid() is null or v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  select * into s from access.self_approval_settings where tenant_id = p_tenant;
  return jsonb_build_object(
    'enabled', coalesce(s.enabled, true),
    'reason', s.reason,
    'updated_at', s.updated_at,
    'can_change', v_role = 'owner',
    'approvers', (select count(*) from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')));
end $$;

create or replace function access.self_approval_set(p_tenant uuid, p_enabled boolean, p_reason text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if auth.uid() is null or access.base_role(p_tenant, auth.uid()) is null then raise exception 'Not found' using errcode = '42501'; end if;
  if access.base_role(p_tenant, auth.uid()) <> 'owner' then raise exception 'Only an owner can change this'; end if;
  if p_enabled is null then raise exception 'Choose on or off'; end if;
  if not p_enabled and (v_reason is null or length(v_reason) < 5) then
    raise exception 'Say why people should be able to approve their own items';
  end if;
  if length(v_reason) > 500 then raise exception 'Keep the reason under 500 characters'; end if;
  insert into access.self_approval_settings (tenant_id, enabled, reason, updated_by, updated_at)
    values (p_tenant, p_enabled, v_reason, auth.uid(), now())
    on conflict (tenant_id) do update set enabled = excluded.enabled, reason = excluded.reason,
      updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  return access.self_approval_get(p_tenant);
end $$;

revoke all on function access.self_approval_get(uuid) from public, anon;
revoke all on function access.self_approval_set(uuid, boolean, text) from public, anon;
grant execute on function access.self_approval_get(uuid) to authenticated;
grant execute on function access.self_approval_set(uuid, boolean, text) to authenticated;

-- Bills: draft -> approved (the same move check_bill_approval treats as approval)
create or replace function accounting.no_self_approval_bill()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_ctx text;
begin
  if old.status = 'draft' and new.status not in ('draft', 'void') then
    get diagnostics v_ctx = pg_context;
    -- Imports bring in bills that were already approved elsewhere; intercompany bills mirror the other company's invoice
    if v_ctx ~ 'function (accounting\.migration_import|planning\.import_rows|public\.switch_import_run|accounting\.create_intercompany_invoice)\(' then
      return new;
    end if;
    perform access.no_self_approval(new.tenant_id, 'bill', new.id,
      array(select l.user_id from accounting.audit_log l
              where l.tenant_id = new.tenant_id and l.table_name = 'bills' and l.row_id = new.id::text and l.action = 'insert'
            union select a.created_by from accounting.ap_bill_approvals a where a.bill_id = new.id),
      'bill ' || coalesce(new.bill_number, ''));
  end if;
  return new;
end $$;

-- AP payment runs: draft -> approved
create or replace function accounting.no_self_approval_payment_run()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    perform access.no_self_approval(new.tenant_id, 'payment_run', new.id, array[old.created_by],
      'payment run ' || coalesce(new.run_number::text, ''));
  end if;
  return new;
end $$;

-- Pay runs: draft -> approved
create or replace function hr.no_self_approval_pay_run()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    perform access.no_self_approval(new.tenant_id, 'pay_run', new.id, array[old.created_by],
      'pay run ' || coalesce(new.run_number::text, ''),
      case when exists (select 1 from hr.settings s where s.tenant_id = new.tenant_id and s.accountants_run_payroll)
           then array['owner', 'admin', 'accountant'] else array['owner', 'admin'] end);
  end if;
  return new;
end $$;

-- Expense claims: submitted -> approved. The claimant and whoever entered it count as creators.
create or replace function hr.no_self_approval_expense()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    perform access.no_self_approval(new.tenant_id, 'expense_claim', new.id,
      array[old.created_by, (select e.user_id from hr.employees e where e.id = new.employee_id)],
      'expense claim #' || coalesce(new.claim_number::text, ''));
  end if;
  return new;
end $$;

-- Staff loans: requested -> approved. The borrower, the requester and whoever entered it count.
create or replace function hr.no_self_approval_loan()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    perform access.no_self_approval(new.tenant_id, 'staff_loan', new.id,
      array[old.requested_by, old.created_by, (select e.user_id from hr.employees e where e.id = new.employee_id)],
      'staff loan ' || coalesce(new.loan_number::text, ''));
  end if;
  return new;
end $$;

-- Purchase orders and purchase requests: log only (their decide functions already block the requester)
create or replace function accounting.log_self_approved_po()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' and auth.uid() is not null
     and new.decided_by = auth.uid() and new.requested_by = auth.uid() then
    perform access.log_self_approved(new.tenant_id, 'purchase_order', new.id, 'purchase order ' || coalesce(new.po_number::text, ''));
  end if;
  return null;
end $$;

create or replace function procure.log_self_approved_request()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' and auth.uid() is not null
     and new.decided_by = auth.uid() and new.requested_by = auth.uid() then
    perform access.log_self_approved(new.tenant_id, 'purchase_request', new.id, 'purchase request ' || coalesce(new.number::text, ''));
  end if;
  return null;
end $$;

revoke all on function accounting.no_self_approval_bill() from public, anon, authenticated;
revoke all on function accounting.no_self_approval_payment_run() from public, anon, authenticated;
revoke all on function hr.no_self_approval_pay_run() from public, anon, authenticated;
revoke all on function hr.no_self_approval_expense() from public, anon, authenticated;
revoke all on function hr.no_self_approval_loan() from public, anon, authenticated;
revoke all on function accounting.log_self_approved_po() from public, anon, authenticated;
revoke all on function procure.log_self_approved_request() from public, anon, authenticated;

create trigger a_no_self_approval before update of status on accounting.bills
  for each row execute function accounting.no_self_approval_bill();
create trigger a_no_self_approval before update of status on accounting.ap_payment_runs
  for each row execute function accounting.no_self_approval_payment_run();
create trigger a_no_self_approval before update of status on hr.pay_runs
  for each row execute function hr.no_self_approval_pay_run();
create trigger a_no_self_approval before update of status on hr.expense_claims
  for each row execute function hr.no_self_approval_expense();
create trigger a_no_self_approval before update of status on hr.staff_loans
  for each row execute function hr.no_self_approval_loan();
create trigger zz_log_self_approved after update of status on accounting.purchase_orders
  for each row execute function accounting.log_self_approved_po();
create trigger zz_log_self_approved after update of status on procure.requests
  for each row execute function procure.log_self_approved_request();

notify pgrst, 'reload schema';
