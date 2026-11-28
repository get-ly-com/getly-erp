-- 1644: AI Role Performance Tracking
-- Metrics per role: proposals made, approved, edited, auto-executed, outcomes
-- Decision history with reasoning, timestamps, approvals
-- Performance scoring: approval rate, edit rate, success rate
-- Additive: 2 new tables. Rollback: drop tables.

create table ai_workforce.ai_role_performance (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  executive_id uuid not null references ai_workforce.ai_executives(id) on delete cascade,
  period_start date not null,
  period_end date not null,
  proposals_made int default 0,
  proposals_approved_as_is int default 0,
  proposals_approved_with_edits int default 0,
  proposals_rejected int default 0,
  proposals_waiting int default 0,
  auto_executed int default 0,
  outcomes_successful int default 0,
  outcomes_failed int default 0,
  outcomes_no_result int default 0,
  approval_rate numeric,
  edit_rate numeric,
  success_rate numeric,
  performance_score numeric,
  calculated_at timestamptz default now(),
  unique(tenant_id, executive_id, period_start, period_end)
);

create table ai_workforce.ai_decision_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  executive_id uuid not null references ai_workforce.ai_executives(id),
  decision_type text check (decision_type in ('proposal', 'approval', 'rejection', 'escalation', 'execution', 'modification')),
  decision_object_type text,
  decision_object_id text,
  decision_summary text,
  decision_reasoning jsonb,
  approval_requested_at timestamptz,
  approved_at timestamptz,
  approved_by_executive_id uuid references ai_workforce.ai_executives(id),
  approval_reasoning text,
  outcome text check (outcome in ('pending', 'approved', 'rejected', 'approved_with_changes', 'escalated')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Function: Calculate performance metrics for a role (30 and 90 day periods)
create or replace function ai_workforce.calculate_role_performance(p_tenant uuid, p_executive_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_30_day_metrics jsonb;
  v_90_day_metrics jsonb;
  v_overall_metrics jsonb;
  v_result jsonb;
begin
  perform core.require_member(p_tenant);

  -- 30-day metrics
  with metrics_30 as (
    select
      count(case when t.status in ('approved', 'completed') then 1 end) as approved,
      count(case when t.status = 'approved' and t.rejected_at is null then 1 end) as approved_as_is,
      count(case when t.status = 'approved' and exists(select 1 from ai_workforce.ai_task_acceptance_criteria where task_id = t.id and is_met) then 1 end) as approved_with_edits,
      count(case when t.status = 'rejected' then 1 end) as rejected,
      count(*) as total
    from ai_workforce.ai_delegated_tasks t
    where t.tenant_id = p_tenant
      and t.assigned_to_role_id = p_executive_id
      and t.created_at >= now() - interval '30 days'
  )
  select jsonb_build_object(
    'period_days', 30,
    'proposals_made', coalesce(total, 0),
    'proposals_approved', coalesce(approved, 0),
    'proposals_edited', coalesce(approved_with_edits, 0),
    'proposals_rejected', coalesce(rejected, 0),
    'approval_rate', case when total > 0 then round((approved::numeric / total::numeric) * 100, 1) else null end,
    'edit_rate', case when approved > 0 then round((approved_with_edits::numeric / approved::numeric) * 100, 1) else null end
  ) into v_30_day_metrics
  from metrics_30;

  -- 90-day metrics
  with metrics_90 as (
    select
      count(case when t.status in ('approved', 'completed') then 1 end) as approved,
      count(case when t.status = 'approved' and t.rejected_at is null then 1 end) as approved_as_is,
      count(case when t.status = 'approved' and exists(select 1 from ai_workforce.ai_task_acceptance_criteria where task_id = t.id and is_met) then 1 end) as approved_with_edits,
      count(case when t.status = 'rejected' then 1 end) as rejected,
      count(*) as total
    from ai_workforce.ai_delegated_tasks t
    where t.tenant_id = p_tenant
      and t.assigned_to_role_id = p_executive_id
      and t.created_at >= now() - interval '90 days'
  )
  select jsonb_build_object(
    'period_days', 90,
    'proposals_made', coalesce(total, 0),
    'proposals_approved', coalesce(approved, 0),
    'proposals_edited', coalesce(approved_with_edits, 0),
    'proposals_rejected', coalesce(rejected, 0),
    'approval_rate', case when total > 0 then round((approved::numeric / total::numeric) * 100, 1) else null end,
    'edit_rate', case when approved > 0 then round((approved_with_edits::numeric / approved::numeric) * 100, 1) else null end
  ) into v_90_day_metrics
  from metrics_90;

  -- Overall from decision history
  with overall as (
    select
      count(*) as decisions,
      count(case when outcome = 'approved' then 1 end) as approved,
      count(case when outcome = 'rejected' then 1 end) as rejected,
      count(case when outcome = 'escalated' then 1 end) as escalated
    from ai_workforce.ai_decision_history
    where tenant_id = p_tenant and executive_id = p_executive_id
  )
  select jsonb_build_object(
    'total_decisions', coalesce(decisions, 0),
    'total_approved', coalesce(approved, 0),
    'total_rejected', coalesce(rejected, 0),
    'total_escalated', coalesce(escalated, 0)
  ) into v_overall_metrics
  from overall;

  select jsonb_build_object(
    'thirty_day_metrics', v_30_day_metrics,
    'ninety_day_metrics', v_90_day_metrics,
    'overall_metrics', v_overall_metrics
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function ai_workforce.calculate_role_performance(uuid, uuid) from public, anon;
grant execute on function ai_workforce.calculate_role_performance(uuid, uuid) to authenticated;

-- Function: Log AI decision with reasoning
create or replace function ai_workforce.log_ai_decision(
  p_tenant uuid,
  p_executive_id uuid,
  p_decision_type text,
  p_object_type text,
  p_object_id text,
  p_summary text,
  p_reasoning jsonb
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_decision_id uuid;
begin
  perform core.require_member(p_tenant);

  insert into ai_workforce.ai_decision_history(
    tenant_id, executive_id, decision_type, decision_object_type, decision_object_id,
    decision_summary, decision_reasoning, outcome
  ) values (
    p_tenant, p_executive_id, p_decision_type, p_object_type, p_object_id,
    p_summary, p_reasoning, 'pending'
  )
  returning id into v_decision_id;

  return v_decision_id;
end;
$function$;

revoke all on function ai_workforce.log_ai_decision(uuid, uuid, text, text, text, text, jsonb) from public, anon;
grant execute on function ai_workforce.log_ai_decision(uuid, uuid, text, text, text, text, jsonb) to authenticated;

-- Permissions
revoke all on ai_workforce.ai_role_performance from public, anon;
revoke all on ai_workforce.ai_decision_history from public, anon;

grant select on ai_workforce.ai_role_performance to authenticated;
grant select on ai_workforce.ai_decision_history to authenticated;

notify pgrst, 'reload schema';
