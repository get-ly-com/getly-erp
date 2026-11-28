-- 1645: AI-Human Workforce Collaboration
-- Hybrid teams (AI + human employees), task assignments, escalation paths, approval workflows
-- Human approvers for high-impact AI decisions
-- Team performance: separate + joint metrics
-- Additive: 3 new tables. Rollback: drop tables.

create table ai_workforce.ai_human_teams (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  team_name text not null,
  department_id uuid not null references ai_workforce.ai_departments(id),
  team_lead_role_id uuid references ai_workforce.ai_roles(id),
  team_lead_human_id uuid,
  description text,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, team_name)
);

create table ai_workforce.ai_human_team_members (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  team_id uuid not null references ai_workforce.ai_human_teams(id) on delete cascade,
  executive_id uuid references ai_workforce.ai_executives(id) on delete cascade,
  human_id uuid,
  role_name text,
  is_ai boolean,
  created_at timestamptz default now(),
  unique(tenant_id, team_id, coalesce(executive_id, human_id))
);

create table ai_workforce.ai_escalation_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  from_role_id uuid not null references ai_workforce.ai_roles(id),
  to_role_or_human_id text,
  escalation_trigger text check (escalation_trigger in ('rejection', 'uncertainty', 'high_impact', 'timeline_risk', 'manual_request')),
  escalation_condition jsonb,
  escalation_message_template text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Function: Create hybrid team
create or replace function ai_workforce.create_hybrid_team(
  p_tenant uuid,
  p_team_name text,
  p_department_id uuid,
  p_team_lead_role_id uuid,
  p_ai_executive_ids uuid[] default '{}',
  p_human_ids uuid[] default '{}'
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_team_id uuid;
  v_exec_id uuid;
  v_human_id uuid;
  v_count int;
begin
  perform core.require_member(p_tenant);

  insert into ai_workforce.ai_human_teams(
    tenant_id, team_name, department_id, team_lead_role_id
  ) values (
    p_tenant, p_team_name, p_department_id, p_team_lead_role_id
  )
  returning id into v_team_id;

  -- Add AI members
  v_count := 0;
  foreach v_exec_id in array p_ai_executive_ids loop
    insert into ai_workforce.ai_human_team_members(
      tenant_id, team_id, executive_id, is_ai
    ) values (
      p_tenant, v_team_id, v_exec_id, true
    );
    v_count := v_count + 1;
  end loop;

  -- Add human members
  foreach v_human_id in array p_human_ids loop
    insert into ai_workforce.ai_human_team_members(
      tenant_id, team_id, human_id, is_ai
    ) values (
      p_tenant, v_team_id, v_human_id, false
    );
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object(
    'team_id', v_team_id,
    'team_name', p_team_name,
    'members_added', v_count
  );
end;
$function$;

revoke all on function ai_workforce.create_hybrid_team(uuid, text, uuid, uuid, uuid[], uuid[]) from public, anon;
grant execute on function ai_workforce.create_hybrid_team(uuid, text, uuid, uuid, uuid[], uuid[]) to authenticated;

-- Function: Get team composition
create or replace function ai_workforce.get_team_composition(p_tenant uuid, p_team_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_result jsonb;
begin
  perform core.require_member(p_tenant);

  select jsonb_build_object(
    'team_id', t.id,
    'team_name', t.team_name,
    'ai_members', coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', e.id,
          'name', e.ai_name,
          'role', r.role_name,
          'capability_level', e.capability_level
        )
      ) filter (where m.is_ai = true), '[]'::jsonb
    ),
    'human_members', coalesce(
      count(*) filter (where m.is_ai = false), 0
    )
  ) into v_result
  from ai_workforce.ai_human_teams t
  left join ai_workforce.ai_human_team_members m on m.team_id = t.id
  left join ai_workforce.ai_executives e on e.id = m.executive_id
  left join ai_workforce.ai_roles r on r.id = e.role_id
  where t.tenant_id = p_tenant and t.id = p_team_id
  group by t.id, t.team_name;

  return v_result;
end;
$function$;

revoke all on function ai_workforce.get_team_composition(uuid, uuid) from public, anon;
grant execute on function ai_workforce.get_team_composition(uuid, uuid) to authenticated;

-- Function: Escalate AI decision
create or replace function ai_workforce.escalate_ai_decision(
  p_tenant uuid,
  p_task_id uuid,
  p_reason text,
  p_escalation_trigger text
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_task ai_workforce.ai_delegated_tasks;
  v_escalation_rule ai_workforce.ai_escalation_rules;
begin
  perform core.require_member(p_tenant);

  -- Get task
  select * into v_task from ai_workforce.ai_delegated_tasks
  where id = p_task_id and tenant_id = p_tenant;
  if not found then
    raise exception 'Task not found';
  end if;

  -- Get escalation rule
  select * into v_escalation_rule from ai_workforce.ai_escalation_rules
  where tenant_id = p_tenant
    and from_role_id = (select role_id from ai_workforce.ai_executives where id = v_task.assigned_to_role_id)
    and escalation_trigger = p_escalation_trigger
  limit 1;

  -- Mark task as escalated
  update ai_workforce.ai_delegated_tasks set
    status = 'escalated'
  where id = p_task_id;

  -- Log escalation decision
  perform ai_workforce.log_ai_decision(
    p_tenant,
    v_task.assigned_to_role_id,
    'escalation',
    'task',
    p_task_id::text,
    p_reason,
    jsonb_build_object('trigger', p_escalation_trigger, 'reason', p_reason)
  );

  return jsonb_build_object(
    'task_id', p_task_id,
    'status', 'escalated',
    'reason', p_reason,
    'escalation_target', coalesce(v_escalation_rule.to_role_or_human_id, 'human_manager')
  );
end;
$function$;

revoke all on function ai_workforce.escalate_ai_decision(uuid, uuid, text, text) from public, anon;
grant execute on function ai_workforce.escalate_ai_decision(uuid, uuid, text, text) to authenticated;

-- Permissions
revoke all on ai_workforce.ai_human_teams from public, anon;
revoke all on ai_workforce.ai_human_team_members from public, anon;
revoke all on ai_workforce.ai_escalation_rules from public, anon;

grant select on ai_workforce.ai_human_teams to authenticated;
grant select on ai_workforce.ai_human_team_members to authenticated;
grant select on ai_workforce.ai_escalation_rules to authenticated;

notify pgrst, 'reload schema';
