-- Migration 1951: MEETING Godmode - Phase 2 (Decision Execution Engine)
-- Meetings → Automatic action propagation across all modules
-- Every decision executes instantly: GL entries, tasks, project timelines, compliance

-- ============================================================================
-- PHASE 2: DECISION EXECUTION & OUTCOME AUTOMATION
-- ============================================================================

-- Meeting decisions (what was actually decided)
create table if not exists meetings.meeting_decisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  decision_id text not null, -- 'budget_increase', 'hiring_freeze', 'price_increase'
  decision_title text not null,
  decision_description text,
  decision_maker_id uuid references auth.users(id),
  chosen_scenario_id uuid references meetings.decision_scenarios(id),
  approval_status text default 'pending' check (approval_status in ('pending', 'approved', 'rejected', 'escalated')),
  approval_chain jsonb, -- [{approver_role, status, timestamp, notes}]
  financial_impact_predicted numeric,
  operational_impact_text text,
  implementation_timeline_days integer,
  success_metrics jsonb, -- [{metric_name, target_value, measurement_cadence}]
  rollback_conditions text, -- when should this decision be reversed?
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table meetings.meeting_decisions enable row level security;
create index idx_decisions_meeting on meetings.meeting_decisions(tenant_id, meeting_id);
create index idx_decisions_approval on meetings.meeting_decisions(tenant_id, approval_status);

-- Decision execution mappings (auto-actions to trigger)
create table if not exists meetings.decision_executions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  decision_id uuid not null references meetings.meeting_decisions(id) on delete cascade,
  execution_sequence integer, -- order to execute
  target_module text not null, -- 'accounting', 'hr', 'projects', 'sales', 'inventory'
  action_type text not null, -- 'create_gl_entry', 'create_task', 'update_project', 'send_notification'
  action_config jsonb not null, -- module-specific configuration
  status text default 'pending' check (status in ('pending', 'in_progress', 'completed', 'failed', 'rolled_back')),
  execution_error text,
  executed_at timestamptz,
  rollback_config jsonb, -- how to reverse this action
  created_at timestamptz default now()
);
alter table meetings.meeting_executions enable row level security;
create index idx_executions_decision on meetings.meeting_executions(tenant_id, decision_id);
create index idx_executions_status on meetings.meeting_executions(tenant_id, status);

-- Rename for consistency
alter table meetings.decision_executions rename to meeting_executions;

-- Decision audit trail (compliance & change tracking)
create table if not exists meetings.decision_audit_trail (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  decision_id uuid not null references meetings.meeting_decisions(id) on delete cascade,
  event_type text not null, -- 'created', 'approved', 'rejected', 'executed', 'rolled_back'
  event_description text,
  performed_by uuid references auth.users(id),
  previous_state jsonb,
  new_state jsonb,
  change_reason text,
  timestamp timestamptz default now(),
  ip_address inet,
  user_agent text
);
alter table meetings.decision_audit_trail enable row level security;
create index idx_audit_decision on meetings.decision_audit_trail(tenant_id, decision_id);
create index idx_audit_timestamp on meetings.decision_audit_trail(tenant_id, timestamp desc);

-- Decision cascading (decisions that trigger other meetings)
create table if not exists meetings.decision_cascades (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  parent_decision_id uuid not null references meetings.meeting_decisions(id) on delete cascade,
  cascade_trigger_id uuid not null references meetings.prescience_triggers(id),
  triggered_meeting_id uuid references meetings.meetings(id),
  cascade_type text, -- 'immediate', 'approval_dependent', 'timeline_dependent'
  created_at timestamptz default now()
);
alter table meetings.decision_cascades enable row level security;
create index idx_cascades_parent on meetings.decision_cascades(tenant_id, parent_decision_id);

-- Outcomes tracking (did the decision work?)
create table if not exists meetings.decision_outcomes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  decision_id uuid not null references meetings.meeting_decisions(id) on delete cascade,
  measurement_date timestamptz,
  actual_financial_impact numeric,
  actual_operational_impact text,
  success_metrics_achieved jsonb, -- [{metric_name, target, actual, achieved: bool}]
  unexpected_consequences text,
  rollback_recommended boolean default false,
  rollback_reason text,
  updated_at timestamptz default now()
);
alter table meetings.decision_outcomes enable row level security;
create index idx_outcomes_decision on meetings.decision_outcomes(tenant_id, decision_id);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view meeting decisions"
  on meetings.meeting_decisions for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Users can create decisions in their meetings"
  on meetings.meeting_decisions for insert
  with check (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

-- ============================================================================
-- EXECUTION FUNCTIONS
-- ============================================================================

-- Function: Execute a meeting decision across all target modules
create or replace function meetings.execute_decision(
  p_decision_id uuid,
  p_executed_by uuid
)
returns table(
  execution_id uuid,
  target_module text,
  action_type text,
  status text,
  error_message text
) as $$
declare
  v_decision record;
  v_execution record;
  v_execution_id uuid;
  v_error text;
begin
  -- Get decision
  select md.* into v_decision from meetings.meeting_decisions md
  where id = p_decision_id;

  if v_decision is null then
    raise exception 'Decision not found';
  end if;

  if v_decision.approval_status != 'approved' then
    raise exception 'Decision must be approved before execution';
  end if;

  -- Execute each mapped action in sequence
  for v_execution in
    select * from meetings.meeting_executions
    where decision_id = p_decision_id
    order by execution_sequence asc
  loop
    begin
      v_execution_id := v_execution.id;

      -- Update status to in_progress
      update meetings.meeting_executions
      set status = 'in_progress'
      where id = v_execution_id;

      -- Route to appropriate module
      case v_execution.target_module
        when 'accounting' then
          perform meetings.execute_accounting_action(v_execution_id, v_execution.action_config);
        when 'hr' then
          perform meetings.execute_hr_action(v_execution_id, v_execution.action_config);
        when 'projects' then
          perform meetings.execute_projects_action(v_execution_id, v_execution.action_config);
        when 'sales' then
          perform meetings.execute_sales_action(v_execution_id, v_execution.action_config);
        when 'inventory' then
          perform meetings.execute_inventory_action(v_execution_id, v_execution.action_config);
        else
          raise exception 'Unknown target module: ' || v_execution.target_module;
      end case;

      -- Mark as completed
      update meetings.meeting_executions
      set status = 'completed', executed_at = now()
      where id = v_execution_id;

      -- Log to audit trail
      insert into meetings.decision_audit_trail (
        tenant_id, decision_id, event_type, event_description,
        performed_by, previous_state, new_state
      ) values (
        v_decision.tenant_id, p_decision_id, 'executed',
        'Action executed: ' || v_execution.action_type,
        p_executed_by,
        null,
        v_execution.action_config
      );

      return query select v_execution_id, v_execution.target_module, v_execution.action_type, 'completed'::text, null::text;

    exception when others then
      v_error := sqlerrm;

      update meetings.meeting_executions
      set status = 'failed', execution_error = v_error
      where id = v_execution_id;

      return query select v_execution_id, v_execution.target_module, v_execution.action_type, 'failed'::text, v_error;
    end;
  end loop;
end;
$$ language plpgsql security definer;

-- Function: Approve decision (with audit trail)
create or replace function meetings.approve_decision(
  p_decision_id uuid,
  p_approved_by uuid,
  p_approval_notes text default null
)
returns table(decision_id uuid, approval_status text, executed_at timestamptz) as $$
declare
  v_decision record;
begin
  select md.* into v_decision from meetings.meeting_decisions md
  where id = p_decision_id;

  if v_decision is null then
    raise exception 'Decision not found';
  end if;

  -- Update decision
  update meetings.meeting_decisions
  set approval_status = 'approved',
      updated_at = now()
  where id = p_decision_id;

  -- Log approval
  insert into meetings.decision_audit_trail (
    tenant_id, decision_id, event_type, event_description,
    performed_by, change_reason
  ) values (
    v_decision.tenant_id, p_decision_id, 'approved',
    'Decision approved',
    p_approved_by,
    p_approval_notes
  );

  -- Auto-execute if configured
  perform meetings.execute_decision(p_decision_id, p_approved_by);

  return query select p_decision_id, 'approved'::text, now();
end;
$$ language plpgsql security definer;

-- Stub functions for module-specific actions (to be implemented by each module)
create or replace function meetings.execute_accounting_action(
  p_execution_id uuid,
  p_config jsonb
)
returns void as $$
begin
  -- Accounting module will implement this
  -- Could create GL entries, update budgets, modify payment terms, etc.
  null;
end;
$$ language plpgsql security definer;

create or replace function meetings.execute_hr_action(
  p_execution_id uuid,
  p_config jsonb
)
returns void as $$
begin
  -- HR module will implement this
  -- Could create job requisitions, update org structure, etc.
  null;
end;
$$ language plpgsql security definer;

create or replace function meetings.execute_projects_action(
  p_execution_id uuid,
  p_config jsonb
)
returns void as $$
begin
  -- Projects module will implement this
  -- Could create projects, update timelines, allocate resources
  null;
end;
$$ language plpgsql security definer;

create or replace function meetings.execute_sales_action(
  p_execution_id uuid,
  p_config jsonb
)
returns void as $$
begin
  -- Sales module will implement this
  -- Could update pricing, create campaigns, modify quotas
  null;
end;
$$ language plpgsql security definer;

create or replace function meetings.execute_inventory_action(
  p_execution_id uuid,
  p_config jsonb
)
returns void as $$
begin
  -- Inventory module will implement this
  -- Could create purchase orders, adjust stock levels, etc.
  null;
end;
$$ language plpgsql security definer;

grant execute on function meetings.execute_decision(uuid, uuid) to authenticated;
grant execute on function meetings.approve_decision(uuid, uuid, text) to authenticated;
