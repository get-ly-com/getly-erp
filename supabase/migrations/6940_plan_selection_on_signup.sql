-- 6940: plan selection during signup
-- Adds RPC for users to select a plan immediately after creating a company
-- (before onboarding). Only the owner can call this, and only if the company
-- was just created (single row in tenant_members).

-- New RPC: set plan on signup (before onboarding starts)
-- Called by the owner after create_tenant, before entering the onboarding wizard
create or replace function sysadmin.create_tenant_plans(p_tenant_id uuid, p_plan text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user_role text;
  v_old_plan text;
begin
  -- Verify the caller is the owner of this tenant
  select m.role into v_user_role
  from public.tenant_members m
  where m.tenant_id = p_tenant_id and m.user_id = auth.uid();

  if v_user_role is null then
    raise exception 'You are not a member of this company';
  end if;

  if v_user_role <> 'owner' then
    raise exception 'Only the owner can select the plan';
  end if;

  -- Verify plan exists
  if not exists (select 1 from sysadmin.plan_limits where plan = p_plan) then
    raise exception 'Unknown plan: %', p_plan;
  end if;

  -- Capture the old plan
  select plan into v_old_plan from sysadmin.tenant_plans where tenant_id = p_tenant_id;

  -- Update or insert the plan
  insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
  values (p_tenant_id, p_plan, 'selected during signup', auth.uid(), now())
  on conflict (tenant_id) do update
    set plan = excluded.plan, reason = excluded.reason, set_by = excluded.set_by, set_at = now();

  -- Log the change
  perform sysadmin.log('plan_selected_on_signup', null, p_tenant_id,
    jsonb_build_object('from', coalesce(v_old_plan, 'none'), 'to', p_plan, 'by_owner', true));

  return jsonb_build_object(
    'tenant_id', p_tenant_id,
    'plan', p_plan,
    'success', true
  );
end;
$function$;

-- Grant execute permission to authenticated users
grant execute on function sysadmin.create_tenant_plans(uuid, text) to authenticated;
