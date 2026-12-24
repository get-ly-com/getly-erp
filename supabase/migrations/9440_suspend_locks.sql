-- 9440: "Suspend company" really locks the company.
-- Before: the Companies tab and the Company API only marked the company (tenants.is_active). The permission check reads
-- platform.company_lifecycle, so its people could carry on. Now both go through the same lifecycle change, which makes
-- the company read-only and keeps a history. Companies already marked as suspended are locked too.
begin;
set local lock_timeout = '5s';

-- What a suspended company goes back to, and every company this change locks as it was before (for the undo)
alter table platform.company_lifecycle add column if not exists resume_state text check (resume_state in ('trial', 'past_due')),
  add column if not exists resume_next_step_at timestamptz;
create table if not exists platform.suspend_9440_before (tenant_id uuid primary key references public.tenants(id) on delete cascade, was jsonb);
alter table platform.suspend_9440_before enable row level security;
revoke all on platform.suspend_9440_before from public, anon, authenticated, service_role;

-- Runs on every lifecycle change, from any screen or job
create or replace function platform.lifecycle_changed()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if new.state = 'suspended' and old.state in ('trial', 'past_due') then
    new.resume_state := old.state;
    new.resume_next_step_at := old.next_step_at;
  elsif new.state not in ('suspended', 'export_window') then
    new.resume_state := null;
    new.resume_next_step_at := null;
  end if;
  -- A partner's key may only reopen what it suspended itself. The Company API sets this again after its own change.
  update platform.api_companies set suspended_by_key = false where tenant_id = new.tenant_id and suspended_by_key;
  return new;
end $function$;
revoke all on function platform.lifecycle_changed() from public, anon, authenticated, service_role;
drop trigger if exists lifecycle_changed on platform.company_lifecycle;
create trigger lifecycle_changed before update of state on platform.company_lifecycle
  for each row when (new.state is distinct from old.state) execute function platform.lifecycle_changed();

-- As before, but takes the company first, so it cannot deadlock with company_stop
CREATE OR REPLACE FUNCTION platform.lifecycle_move(p_tenant uuid, p_state text, p_reason text, p_due boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  pol platform.lifecycle_policy;
  v_from text; v_name text; v_next timestamptz; v_actor uuid := auth.uid();
  v_actor_type text := case when auth.uid() is null then 'system' else 'human' end;
  v_reason text := left(btrim(coalesce(p_reason, '')), 500);
begin
  select t.name into v_name from public.tenants t where t.id = p_tenant for no key update;
  if v_name is null then raise exception 'That company does not exist.' using errcode = '22023'; end if;
  if p_state is null or p_state not in ('trial', 'active', 'past_due', 'suspended', 'export_window', 'deleted') then
    raise exception 'Pick one of the lifecycle states: trial, active, past_due, suspended, export_window, deleted.' using errcode = '22023';
  end if;
  select * into pol from platform.lifecycle_policy where id;
  v_from := platform.lifecycle_state(p_tenant);
  if v_from = 'deleted' and exists (select 1 from platform.company_lifecycle where tenant_id = p_tenant and erased_at is not null) then
    raise exception 'This company''s data has been erased, so it cannot be reopened.' using errcode = '22023';
  end if;
  if not platform.lifecycle_allowed(v_from, p_state, p_due) then
    raise exception 'A company cannot move from % to %.', platform.lifecycle_label(v_from), platform.lifecycle_label(p_state)
      using errcode = '22023', hint = 'Closing is only possible from the export window.';
  end if;
  v_next := now() + make_interval(days => case p_state
    when 'trial' then pol.trial_days when 'past_due' then pol.past_due_days when 'suspended' then pol.suspended_days
    when 'export_window' then pol.export_window_days when 'deleted' then pol.erase_after_days else null end);

  insert into platform.company_lifecycle as l (tenant_id, state, state_since, next_step_at, reason, set_by, actor_type, updated_at)
  values (p_tenant, p_state, now(), v_next, v_reason, v_actor, v_actor_type, now())
  on conflict (tenant_id) do update set state = excluded.state, state_since = now(), next_step_at = excluded.next_step_at,
    reason = excluded.reason, set_by = excluded.set_by, actor_type = excluded.actor_type, updated_at = now(),
    -- reaching "closed" settles a deletion request; going back to full use keeps it (the owner can still cancel)
    deletion_requested_at = case when excluded.state = 'deleted' then null else l.deletion_requested_at end,
    deletion_requested_by = case when excluded.state = 'deleted' then null else l.deletion_requested_by end,
    deletion_due_at = case when excluded.state = 'deleted' then null else l.deletion_due_at end;

  update public.tenants set is_active = (p_state in ('trial', 'active', 'past_due'))
   where id = p_tenant and is_active is distinct from (p_state in ('trial', 'active', 'past_due'));

  insert into platform.company_lifecycle_events (tenant_id, company_name, from_state, to_state, reason, actor_type, actor_id)
  values (p_tenant, v_name, v_from, p_state, v_reason, v_actor_type, v_actor);
  perform platform.emit('company.lifecycle_changed', p_tenant, 'company', p_tenant::text,
    jsonb_build_object('from', v_from, 'to', p_state, 'reason', v_reason), v_actor_type, v_actor::text);

  return jsonb_build_object('tenant_id', p_tenant, 'from', v_from, 'state', p_state, 'next_step_at', v_next);
end $function$;

create or replace function platform.company_stop(p_tenant uuid, p_stop boolean, p_reason text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_active boolean; l platform.company_lifecycle; v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if p_stop is null then raise exception 'Choose suspend or reactivate' using errcode = '22023'; end if;
  select t.is_active is not false into v_active from public.tenants t where t.id = p_tenant for no key update;
  if not found then raise exception 'Not found'; end if;
  select * into l from platform.company_lifecycle x where x.tenant_id = p_tenant;

  if p_stop then
    if l.state in ('suspended', 'export_window', 'deleted') then   -- already locked: keep the newer reason, and the lock is now the caller's
      update public.tenants set is_active = false where id = p_tenant and is_active is distinct from false;
      update platform.api_companies set suspended_by_key = false where tenant_id = p_tenant and suspended_by_key;
      update platform.company_lifecycle set reason = left(v_reason, 500), set_by = auth.uid(), updated_at = now()
       where tenant_id = p_tenant and state = 'suspended' and v_reason is not null;
      return;
    end if;
    -- A company with no lifecycle row counts as suspended once it is marked, so give it a starting state first
    insert into platform.company_lifecycle (tenant_id, state) values (p_tenant, 'active') on conflict (tenant_id) do nothing;
    perform platform.lifecycle_move(p_tenant, 'suspended', coalesce(v_reason, 'Suspended by ErpJoy'), false);
    -- Suspended by hand: it stays until someone ends it, and never moves on to closing by itself
    update platform.company_lifecycle set next_step_at = null where tenant_id = p_tenant;
    return;
  end if;

  if l.state in ('export_window', 'deleted') then
    raise exception 'This company is being closed or is closed. Use Company lifecycle to reopen it.' using errcode = '22023';
  end if;
  if l.state in ('trial', 'active', 'past_due') or (l.state is null and v_active) then   -- not suspended: only the mark can be behind
    update public.tenants set is_active = true where id = p_tenant and is_active is distinct from true;
    return;
  end if;
  perform platform.lifecycle_move(p_tenant, coalesce(l.resume_state, 'active'), coalesce(v_reason, 'Reactivated by ErpJoy'), false);
  if l.resume_state is not null then
    update platform.company_lifecycle set next_step_at = l.resume_next_step_at where tenant_id = p_tenant;
  end if;
end $function$;
revoke all on function platform.company_stop(uuid, boolean, text) from public, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.platform_set_company_active(p_tenant uuid, p_active boolean, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM sysadmin.require_admin();
  PERFORM platform.company_stop(p_tenant, NOT p_active, p_reason);
  PERFORM sysadmin.log(CASE WHEN p_active THEN 'company_reactivated' ELSE 'company_suspended' END, NULL, p_tenant, jsonb_build_object('reason', p_reason));
END;
$function$;

CREATE OR REPLACE FUNCTION platform.api_company_update(c platform.api_clients, t uuid, b jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare k text; v_need text; v_gb numeric; v_email text := lower(btrim(b->>'owner_email'));
begin
  if b ? 'status' then perform 1 from public.tenants x where x.id = t for no key update; end if;   -- decide on a state nobody else is changing
  if b = '{}'::jsonb then return jsonb_build_object('status', 400, 'error', 'Send at least one of plan, status, space_gb, owner_email'); end if;
  for k in select jsonb_object_keys(b) loop
    v_need := case k when 'plan' then 'plan' when 'status' then 'status' when 'space_gb' then 'space' when 'owner_email' then 'create' end;
    if v_need is null then return jsonb_build_object('status', 400, 'error', format('%s cannot be changed', left(k, 40))); end if;
    if not v_need = any (c.scopes) then return jsonb_build_object('status', 403, 'error', format('This key may not change %s', k)); end if;
  end loop;
  if b ? 'plan' and not exists (select 1 from sysadmin.plan_limits where plan = b->>'plan') then return jsonb_build_object('status', 400, 'error', 'There is no plan with that name'); end if;
  if b ? 'status' and coalesce(b->>'status', '') not in ('active', 'suspended') then return jsonb_build_object('status', 400, 'error', 'status must be active or suspended'); end if;
  if b ? 'space_gb' and jsonb_typeof(b->'space_gb') <> 'null' then
    if jsonb_typeof(b->'space_gb') <> 'number' then return jsonb_build_object('status', 400, 'error', 'space_gb must be a number or null'); end if;
    v_gb := (b->>'space_gb')::numeric;
    if v_gb < 0.1 or v_gb > 10000 then return jsonb_build_object('status', 400, 'error', 'space_gb must be from 0.1 to 10000'); end if;
  end if;
  -- What ErpJoy decided, or the customer pays for, is not the partner's to change
  if b ? 'plan' and exists (select 1 from sysadmin.tenant_plans where tenant_id = t and reason is distinct from 'Created by API' and reason is distinct from 'Set by API') then
    return jsonb_build_object('status', 409, 'error', 'The plan was set by ErpJoy or by a payment, so this key cannot change it'); end if;
  if b->>'status' = 'active' and exists (select 1 from public.tenants x join platform.api_companies a on a.tenant_id = x.id where x.id = t and x.is_active is false
      and (not a.suspended_by_key or platform.lifecycle_state(t) <> 'suspended')) then
    return jsonb_build_object('status', 409, 'error', 'ErpJoy suspended this company, so this key cannot reopen it'); end if;
  if b->>'status' = 'suspended' and platform.lifecycle_state(t) in ('trial', 'past_due') then
    return jsonb_build_object('status', 409, 'error', 'ErpJoy is handling this company''s trial or payment, so this key cannot suspend it'); end if;
  if b ? 'space_gb' and exists (select 1 from sysadmin.storage_limits where tenant_id = t and reason is distinct from 'Set by API') then
    return jsonb_build_object('status', 409, 'error', 'The file space was set by ErpJoy, so this key cannot change it'); end if;
  if b ? 'owner_email' then
    if v_email is null or length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('status', 400, 'error', 'owner_email must be a valid email address'); end if;
    -- Once an owner has joined, a key can never name another one, even if that owner is later gone
    if exists (select 1 from public.tenant_members where tenant_id = t and role = 'owner')
        or exists (select 1 from public.tenant_invites where tenant_id = t and role = 'owner' and accepted_at is not null) then return jsonb_build_object('status', 409, 'error', 'The owner has already joined'); end if;
    update platform.api_companies set owner_email = v_email where tenant_id = t;
    perform platform.api_owner_invite(t, v_email, c.created_by);
  end if;
  if b ? 'plan' then
    insert into sysadmin.tenant_plans (tenant_id, plan, reason) values (t, b->>'plan', 'Set by API')
      on conflict (tenant_id) do update set plan = excluded.plan, reason = excluded.reason, set_by = null, set_at = now();
  end if;
  if b ? 'status' then
    if exists (select 1 from public.tenants x where x.id = t and x.is_active is distinct from (b->>'status' = 'active')) then
      perform platform.company_stop(t, b->>'status' = 'suspended', 'Set through the Company API');
      update platform.api_companies set suspended_by_key = (b->>'status' = 'suspended') where tenant_id = t; end if;
  end if;
  if b ? 'space_gb' then
    if v_gb is null then delete from sysadmin.storage_limits where tenant_id = t;
    else insert into sysadmin.storage_limits (tenant_id, gb, reason) values (t, v_gb, 'Set by API') on conflict (tenant_id) do update set gb = excluded.gb, reason = excluded.reason, set_by = null, set_at = now(); end if;
  end if;
  return jsonb_build_object('status', 200, 'tenant', t, 'body', platform.api_company_json(t));
end $function$;

-- Companies marked as suspended before this change
do $$
declare r record;
begin
  for r in select t.id, case when l.tenant_id is not null then to_jsonb(l) end as was,
                  exists (select 1 from platform.api_companies a where a.tenant_id = t.id and a.suspended_by_key) as by_key
           from public.tenants t left join platform.company_lifecycle l on l.tenant_id = t.id
           where t.is_active is false and (l.state is null or l.state in ('trial', 'active', 'past_due')) loop
    insert into platform.suspend_9440_before (tenant_id, was) values (r.id, r.was) on conflict (tenant_id) do nothing;
    perform platform.company_stop(r.id, true, 'Was marked suspended before 9440');
    if r.by_key then update platform.api_companies set suspended_by_key = true where tenant_id = r.id; end if;   -- its partner may still reopen it
  end loop;
end $$;
commit;
