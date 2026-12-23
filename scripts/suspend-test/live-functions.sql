CREATE OR REPLACE FUNCTION sysadmin.require_admin()
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL OR NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = (SELECT auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF coalesce((SELECT auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' THEN
    RAISE EXCEPTION 'Two-factor sign-in needed' USING ERRCODE = '42501';
  END IF;
  RETURN (SELECT auth.uid());
END;
$function$;

CREATE OR REPLACE FUNCTION sysadmin.log(p_action text, p_user uuid, p_tenant uuid, p_detail jsonb DEFAULT '{}'::jsonb)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  INSERT INTO sysadmin.audit (admin_id, action, target_user, target_tenant, detail)
  VALUES ((SELECT auth.uid()), p_action, p_user, p_tenant, coalesce(p_detail, '{}'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION platform.lifecycle_label(p_state text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_state
    when 'trial' then 'Trial' when 'active' then 'Active' when 'past_due' then 'Payment overdue (read-only)'
    when 'suspended' then 'Suspended (read-only)' when 'export_window' then 'Export window' when 'deleted' then 'Closed'
    else p_state end;
$function$;

CREATE OR REPLACE FUNCTION platform.lifecycle_allowed(p_from text, p_to text, p_due boolean DEFAULT false)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case
    when p_from = p_to then false
    when p_to = 'deleted' then p_from = 'export_window' or p_due
    when p_from = 'deleted' then p_to = 'export_window'          -- reopen for export, only while the data still exists
    when p_to = 'trial' then p_from in ('active', 'past_due', 'suspended')
    when p_to in ('active', 'past_due', 'suspended', 'export_window') then true
    else false end;
$function$;

CREATE OR REPLACE FUNCTION platform.lifecycle_state(p_tenant uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(
    (select l.state from platform.company_lifecycle l where l.tenant_id = p_tenant),
    (select case when t.is_active is false then 'suspended' else 'active' end from public.tenants t where t.id = p_tenant));
$function$;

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
  select t.name into v_name from public.tenants t where t.id = p_tenant;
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

CREATE OR REPLACE FUNCTION platform.lifecycle_set_state(p_tenant uuid, p_state text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  return platform.lifecycle_move(p_tenant, p_state, p_reason, false);
end $function$;

CREATE OR REPLACE FUNCTION access.lifecycle_block(p_tenant uuid, p_key text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_state text; v_action text;
begin
  if p_tenant is null then return null; end if;
  select l.state into v_state from platform.company_lifecycle l where l.tenant_id = p_tenant;
  if v_state is null or v_state in ('trial', 'active') then return null; end if;
  if v_state = 'deleted' then return 'deleted'; end if;
  v_action := regexp_replace(coalesce(p_key, ''), '^.*\.', '');
  if v_action in ('view', 'export') then return null; end if;
  return v_state;
end $function$;

CREATE OR REPLACE FUNCTION platform.api_status_changed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  update platform.api_companies set suspended_by_key = false where tenant_id = new.id and suspended_by_key;
  return null;
end $function$;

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
  if b->>'status' = 'active' and exists (select 1 from public.tenants x join platform.api_companies a on a.tenant_id = x.id where x.id = t and x.is_active is false and not a.suspended_by_key) then
    return jsonb_build_object('status', 409, 'error', 'ErpJoy suspended this company, so this key cannot reopen it'); end if;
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
    update public.tenants set is_active = (b->>'status' = 'active') where id = t and is_active is distinct from (b->>'status' = 'active');
    if found then update platform.api_companies set suspended_by_key = (b->>'status' = 'suspended') where tenant_id = t; end if;
  end if;
  if b ? 'space_gb' then
    if v_gb is null then delete from sysadmin.storage_limits where tenant_id = t;
    else insert into sysadmin.storage_limits (tenant_id, gb, reason) values (t, v_gb, 'Set by API') on conflict (tenant_id) do update set gb = excluded.gb, reason = excluded.reason, set_by = null, set_at = now(); end if;
  end if;
  return jsonb_build_object('status', 200, 'tenant', t, 'body', platform.api_company_json(t));
end $function$;

CREATE OR REPLACE FUNCTION public.platform_set_company_active(p_tenant uuid, p_active boolean, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM sysadmin.require_admin();
  UPDATE public.tenants SET is_active = p_active WHERE id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM sysadmin.log(CASE WHEN p_active THEN 'company_reactivated' ELSE 'company_suspended' END, NULL, p_tenant, jsonb_build_object('reason', p_reason));
END;
$function$;

CREATE OR REPLACE FUNCTION public.platform_lifecycle_set(p_tenant uuid, p_state text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_admin uuid := sysadmin.require_admin(); r jsonb;
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason of at least 3 characters.' using errcode = '22023'; end if;
  r := platform.lifecycle_set_state(p_tenant, p_state, p_reason);
  insert into sysadmin.audit (admin_id, action, target_tenant, detail)
    values (v_admin, 'lifecycle_set', p_tenant, jsonb_build_object('from', r ->> 'from', 'to', p_state, 'reason', left(btrim(p_reason), 500)));
  return r;
end $function$;

