-- 9440: "Suspend company" really locks the company.
-- Before: the Companies tab and the Company API only marked the company (tenants.is_active). The permission check reads
-- platform.company_lifecycle, so its people could carry on. Now both go through the same lifecycle change, which makes
-- the company read-only and keeps a history. Companies already marked as suspended are locked too.
begin;
set local lock_timeout = '5s';

create or replace function platform.company_stop(p_tenant uuid, p_stop boolean, p_reason text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_active boolean; v_state text; v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if p_stop is null then raise exception 'Choose suspend or reactivate' using errcode = '22023'; end if;
  select t.is_active is not false into v_active from public.tenants t where t.id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  select l.state into v_state from platform.company_lifecycle l where l.tenant_id = p_tenant;

  if p_stop then
    if v_state in ('suspended', 'export_window', 'deleted') then   -- already locked: only the mark can be behind
      update public.tenants set is_active = false where id = p_tenant and is_active is distinct from false;
      return;
    end if;
    -- A company with no lifecycle row counts as suspended once it is marked, so give it a starting state first
    insert into platform.company_lifecycle (tenant_id, state) values (p_tenant, 'active') on conflict (tenant_id) do nothing;
    perform platform.lifecycle_move(p_tenant, 'suspended', coalesce(v_reason, 'Suspended by ErpJoy'), false);
    return;
  end if;

  if v_state in ('trial', 'active', 'past_due') or (v_state is null and v_active) then   -- not suspended: only the mark can be behind
    update public.tenants set is_active = true where id = p_tenant and is_active is distinct from true;
    return;
  end if;
  perform platform.lifecycle_move(p_tenant, 'active', coalesce(v_reason, 'Reactivated by ErpJoy'), false);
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
  for r in select t.id from public.tenants t left join platform.company_lifecycle l on l.tenant_id = t.id
           where t.is_active is false and (l.state is null or l.state in ('trial', 'active', 'past_due')) loop
    perform platform.company_stop(r.id, true, 'Was marked suspended before 9440');
  end loop;
end $$;
commit;
