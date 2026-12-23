-- Undo 9440. Companies suspended after 9440 stay read-only: reopen them under Platform admin > Company lifecycle.
begin;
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
drop function platform.company_stop(uuid, boolean, text);
drop trigger lifecycle_changed on platform.company_lifecycle;
drop function platform.lifecycle_changed();
-- Companies 9440 locked by itself, and nobody touched since, go back to exactly what they were
delete from platform.company_lifecycle l using platform.suspend_9440_before b
 where b.tenant_id = l.tenant_id and b.was is null and l.state = 'suspended' and l.reason = 'Was marked suspended before 9440';
update platform.company_lifecycle l set state = w.state, state_since = w.state_since, next_step_at = w.next_step_at, reason = w.reason,
    set_by = w.set_by, actor_type = w.actor_type, updated_at = w.updated_at
  from platform.suspend_9440_before b, jsonb_populate_record(null::platform.company_lifecycle, b.was) w
 where b.tenant_id = l.tenant_id and b.was is not null and l.state = 'suspended' and l.reason = 'Was marked suspended before 9440';
drop table platform.suspend_9440_before;
alter table platform.company_lifecycle drop column resume_state, drop column resume_next_step_at;
commit;
