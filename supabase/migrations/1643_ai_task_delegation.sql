-- 1643: AI Task Delegation System
-- Structured task delegation: objective, inputs, outputs, deadline, dependencies, acceptance criteria, permissions, evidence
-- Tracks handoffs from CEO → COO → Department Managers → Specialists
-- Deliverables must be verified before marking complete
-- All AI decisions logged with reasoning
-- Additive: 3 new tables. Rollback: drop tables.

create table ai_workforce.ai_delegated_tasks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  delegated_by_role_id uuid not null references ai_workforce.ai_executives(id),
  assigned_to_role_id uuid not null references ai_workforce.ai_executives(id),
  task_objective text not null,
  task_description text,
  task_inputs jsonb default '{}',
  expected_outputs jsonb default '{}',
  created_at timestamptz default now(),
  deadline timestamptz not null,
  status text default 'assigned' check (status in ('assigned', 'in_progress', 'submitted_for_review', 'approved', 'rejected', 'escalated', 'completed')),
  submitted_at timestamptz,
  approved_at timestamptz,
  rejected_at timestamptz,
  completed_at timestamptz,
  reviewed_by_role_id uuid references ai_workforce.ai_executives(id),
  approval_reasoning text,
  rejection_reasoning text,
  updated_at timestamptz default now()
);

create table ai_workforce.ai_task_dependencies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  task_id uuid not null references ai_workforce.ai_delegated_tasks(id) on delete cascade,
  depends_on_task_id uuid not null references ai_workforce.ai_delegated_tasks(id) on delete cascade,
  created_at timestamptz default now(),
  unique(task_id, depends_on_task_id)
);

create table ai_workforce.ai_task_acceptance_criteria (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  task_id uuid not null references ai_workforce.ai_delegated_tasks(id) on delete cascade,
  criterion text not null,
  is_met boolean default false,
  verified_at timestamptz,
  verified_by_role_id uuid references ai_workforce.ai_executives(id),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table ai_workforce.ai_task_evidence (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  task_id uuid not null references ai_workforce.ai_delegated_tasks(id) on delete cascade,
  evidence_type text check (evidence_type in ('document', 'metric', 'approval', 'execution_log', 'decision_log')),
  evidence_content jsonb not null,
  evidence_link text,
  submitted_at timestamptz default now(),
  verified boolean default false,
  verified_by_role_id uuid references ai_workforce.ai_executives(id)
);

-- Function: Delegate task (CEO → COO → Managers)
create or replace function ai_workforce.delegate_task(
  p_tenant uuid,
  p_delegated_by_role_id uuid,
  p_assigned_to_role_id uuid,
  p_objective text,
  p_description text,
  p_inputs jsonb,
  p_expected_outputs jsonb,
  p_deadline timestamptz,
  p_dependencies uuid[] default '{}',
  p_acceptance_criteria text[] default '{}'
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_delegator ai_workforce.ai_executives;
  v_assignee ai_workforce.ai_executives;
  v_task_id uuid;
  v_dep_id uuid;
  v_criterion text;
  v_result jsonb;
begin
  perform core.require_member(p_tenant);

  -- Verify delegator has permission
  select * into v_delegator from ai_workforce.ai_executives
  where id = p_delegated_by_role_id and tenant_id = p_tenant;
  if not found then
    raise exception 'Delegator role not found';
  end if;

  if not (select can_approve_others from ai_workforce.ai_roles where id = (select role_id from ai_workforce.ai_executives where id = p_delegated_by_role_id)) then
    raise exception 'Delegator role cannot delegate tasks';
  end if;

  -- Verify assignee exists
  select * into v_assignee from ai_workforce.ai_executives
  where id = p_assigned_to_role_id and tenant_id = p_tenant;
  if not found then
    raise exception 'Assigned role not found';
  end if;

  -- Create task
  insert into ai_workforce.ai_delegated_tasks(
    tenant_id, delegated_by_role_id, assigned_to_role_id, task_objective, task_description,
    task_inputs, expected_outputs, deadline
  ) values (
    p_tenant, p_delegated_by_role_id, p_assigned_to_role_id, p_objective, p_description,
    p_inputs, p_expected_outputs, p_deadline
  )
  returning id into v_task_id;

  -- Add dependencies
  foreach v_dep_id in array p_dependencies loop
    insert into ai_workforce.ai_task_dependencies(tenant_id, task_id, depends_on_task_id)
    values (p_tenant, v_task_id, v_dep_id)
    on conflict do nothing;
  end loop;

  -- Add acceptance criteria
  foreach v_criterion in array p_acceptance_criteria loop
    insert into ai_workforce.ai_task_acceptance_criteria(tenant_id, task_id, criterion)
    values (p_tenant, v_task_id, v_criterion);
  end loop;

  -- Log decision
  update ai_workforce.ai_executives set
    decisions_logged = decisions_logged + 1,
    updated_at = now()
  where id = p_delegated_by_role_id;

  select jsonb_build_object(
    'task_id', v_task_id,
    'delegated_to', v_assignee.ai_name,
    'objective', p_objective,
    'deadline', p_deadline,
    'dependencies_count', array_length(p_dependencies, 1),
    'criteria_count', array_length(p_acceptance_criteria, 1)
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function ai_workforce.delegate_task(uuid, uuid, uuid, text, text, jsonb, jsonb, timestamptz, uuid[], text[]) from public, anon;
grant execute on function ai_workforce.delegate_task(uuid, uuid, uuid, text, text, jsonb, jsonb, timestamptz, uuid[], text[]) to authenticated;

-- Function: Submit task for review (deliverables + evidence)
create or replace function ai_workforce.submit_task_for_review(
  p_tenant uuid,
  p_task_id uuid,
  p_evidence jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_task ai_workforce.ai_delegated_tasks;
  v_assignee ai_workforce.ai_executives;
begin
  perform core.require_member(p_tenant);

  select * into v_task from ai_workforce.ai_delegated_tasks
  where id = p_task_id and tenant_id = p_tenant;
  if not found then
    raise exception 'Task not found';
  end if;

  select * into v_assignee from ai_workforce.ai_executives
  where id = v_task.assigned_to_role_id;

  -- Record evidence
  insert into ai_workforce.ai_task_evidence(tenant_id, task_id, evidence_type, evidence_content)
  values (p_tenant, p_task_id, 'execution_log', p_evidence);

  -- Update task status
  update ai_workforce.ai_delegated_tasks set
    status = 'submitted_for_review',
    submitted_at = now()
  where id = p_task_id;

  -- Update proposer metrics
  update ai_workforce.ai_executives set
    proposals_made = proposals_made + 1,
    updated_at = now()
  where id = v_task.assigned_to_role_id;

  return jsonb_build_object(
    'status', 'submitted',
    'task_id', p_task_id,
    'submitted_by', v_assignee.ai_name
  );
end;
$function$;

revoke all on function ai_workforce.submit_task_for_review(uuid, uuid, jsonb) from public, anon;
grant execute on function ai_workforce.submit_task_for_review(uuid, uuid, jsonb) to authenticated;

-- Permissions
revoke all on ai_workforce.ai_delegated_tasks from public, anon;
revoke all on ai_workforce.ai_task_dependencies from public, anon;
revoke all on ai_workforce.ai_task_acceptance_criteria from public, anon;
revoke all on ai_workforce.ai_task_evidence from public, anon;

grant select on ai_workforce.ai_delegated_tasks to authenticated;
grant select on ai_workforce.ai_task_dependencies to authenticated;
grant select on ai_workforce.ai_task_acceptance_criteria to authenticated;
grant select on ai_workforce.ai_task_evidence to authenticated;

notify pgrst, 'reload schema';
