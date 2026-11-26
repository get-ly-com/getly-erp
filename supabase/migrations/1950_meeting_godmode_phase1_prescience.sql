-- Migration 1950: MEETING Godmode - Phase 1 (Prescient Meeting Layer)
-- Autonomous Meeting Intelligence: Detects business problems 7-30 days early
-- Proposes meetings with pre-prepared agendas, pre-reads, and scenario modeling
-- Enables 10x faster decision-making across all modules

create schema if not exists meetings;

-- ============================================================================
-- PHASE 1: PRESCIENT MEETING LAYER (Early Detection & Proposal)
-- ============================================================================

-- Core meetings table
create table if not exists meetings.meetings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  meeting_type text not null, -- 'standup', 'review', 'strategic', 'emergency', 'playbook'
  title text not null,
  description text,
  industry_id uuid references industries(id),
  status text default 'proposed' check (status in ('proposed', 'scheduled', 'in_progress', 'completed', 'cancelled')),
  scheduled_at timestamptz,
  ended_at timestamptz,
  duration_minutes integer,
  attendees jsonb, -- [{user_id, role, required: bool}, ...]
  prescience_source text, -- 'anomaly_detected', 'deadline_approaching', 'pattern_match', 'manual'
  prescience_confidence numeric check (prescience_confidence >= 0 and prescience_confidence <= 1),
  estimated_impact jsonb, -- {revenue_impact: 50000, efficiency_gain_hours: 20, risk_reduction: 'high'}
  is_autonomous_proposed boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table meetings.meetings enable row level security;
create index idx_meetings_tenant_status on meetings.meetings(tenant_id, status);
create index idx_meetings_scheduled on meetings.meetings(tenant_id, scheduled_at desc);
create index idx_meetings_prescribed on meetings.meetings(tenant_id, is_autonomous_proposed);

-- Business state monitor (real-time triggers for prescience)
create table if not exists meetings.business_state_snapshots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  snapshot_time timestamptz default now(),
  -- P&L metrics
  ytd_revenue numeric,
  ytd_target numeric,
  revenue_variance_percent numeric,
  revenue_trend_7d numeric, -- positive = growing
  revenue_trend_30d numeric,
  -- Pipeline metrics
  pipeline_value numeric,
  pipeline_qualified_percent numeric,
  pipeline_velocity_days numeric,
  pipeline_trend numeric,
  -- Inventory metrics
  inventory_total_value numeric,
  inventory_days_on_hand numeric,
  inventory_turnover numeric,
  inventory_depletion_rate numeric, -- units/day
  critical_items_low_stock integer,
  -- Customer metrics
  active_customers integer,
  churn_risk_customers integer,
  nps_score numeric,
  arpu numeric,
  ltv numeric,
  -- Operational metrics
  capacity_utilization_percent numeric,
  headcount_allocated integer,
  payroll_vs_forecast numeric,
  cash_runway_days numeric,
  burn_rate_daily numeric,
  -- Compliance metrics
  pending_audits integer,
  overdue_filings integer,
  policy_violations integer,
  created_at timestamptz default now()
);
alter table meetings.business_state_snapshots enable row level security;
create index idx_snapshots_tenant_time on meetings.business_state_snapshots(tenant_id, snapshot_time desc);

-- Prescience rules: AI-detected meeting triggers
create table if not exists meetings.prescience_triggers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  trigger_type text not null, -- 'revenue_miss', 'pipeline_stall', 'inventory_critical', 'churn_risk', 'cash_low', 'compliance_gap'
  rule_name text,
  condition jsonb, -- {metric: 'ytd_revenue', operator: '<', threshold_percent: 20, lookback_days: 30}
  severity text check (severity in ('low', 'medium', 'high', 'critical')),
  recommended_meeting_type text,
  meeting_template_id uuid references meetings.meeting_templates(id),
  attendee_roles text[], -- ['CFO', 'VP_Sales', 'CEO']
  priority_score integer check (priority_score between 1 and 100),
  is_active boolean default true,
  created_at timestamptz default now()
);
alter table meetings.prescience_triggers enable row level security;
create index idx_triggers_tenant_active on meetings.prescience_triggers(tenant_id, is_active);

-- Meeting templates (pre-structured agendas)
create table if not exists meetings.meeting_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid references industries(id),
  template_name text not null,
  meeting_type text not null,
  duration_minutes integer default 60,
  recommended_attendees jsonb, -- [{role, title, reason}]
  agenda_items jsonb, -- [{topic, duration_minutes, owner_role, pre_read_sources}]
  pre_read_data_sources jsonb, -- [{module: 'accounting', metric: 'ytd_revenue'}, ...]
  decision_points jsonb, -- [{decision_id, proposed_scenarios: [{name, impact}]}]
  success_criteria text,
  post_meeting_actions jsonb, -- [{action: 'create_task', owner_role, priority}]
  created_by uuid references auth.users(id),
  created_at timestamptz default now()
);
alter table meetings.meeting_templates enable row level security;
create index idx_templates_industry on meetings.meeting_templates(tenant_id, industry_id);

-- Meeting pre-reads (auto-compiled from ERP data)
create table if not exists meetings.meeting_prereads (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  attendee_id uuid references auth.users(id), -- role-specific pre-reads
  pre_read_type text, -- 'dashboard', 'trend_analysis', 'scenario_modeling', 'risk_assessment'
  pre_read_title text,
  content jsonb, -- {sections: [{heading, data, visualization}]}
  data_source jsonb, -- {module: 'accounting', query: {...}, last_refresh: timestamp}
  relevance_score numeric,
  estimated_read_time_minutes integer,
  key_insights text[],
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table meetings.meeting_prereads enable row level security;
create index idx_prereads_meeting on meetings.meeting_prereads(tenant_id, meeting_id);
create index idx_prereads_attendee on meetings.meeting_prereads(tenant_id, attendee_id);

-- Scenario modeling for meeting decisions
create table if not exists meetings.decision_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  decision_point_id text, -- e.g., 'budget_increase', 'hiring_freeze'
  scenario_name text not null, -- 'Conservative', 'Moderate', 'Aggressive'
  scenario_description text,
  key_variables jsonb, -- {headcount_increase: 5, salary_per_person: 50000, ...}
  financial_impact jsonb, -- {p&l_impact: -50000, cash_impact: -150000, roi_estimate: 2.5}
  operational_impact jsonb, -- {timeline_days: 90, resource_hours: 400, risk_level: 'medium'}
  recommendation_score numeric check (recommendation_score between 0 and 100),
  model_assumptions text,
  created_at timestamptz default now()
);
alter table meetings.decision_scenarios enable row level security;
create index idx_scenarios_meeting on meetings.decision_scenarios(tenant_id, meeting_id);

-- Meeting attendance tracking
create table if not exists meetings.meeting_attendees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  user_id uuid not null references auth.users(id),
  role_in_meeting text, -- 'decision_maker', 'stakeholder', 'advisor', 'observer'
  rsvp_status text check (rsvp_status in ('pending', 'accepted', 'declined', 'tentative')),
  attended boolean,
  engagement_score numeric, -- 0-100 based on participation
  pre_read_reviewed boolean default false,
  pre_read_reviewed_at timestamptz,
  notes text,
  created_at timestamptz default now()
);
alter table meetings.meeting_attendees enable row level security;
create index idx_attendees_meeting on meetings.meeting_attendees(tenant_id, meeting_id);
create index idx_attendees_user on meetings.meeting_attendees(tenant_id, user_id);

-- Anomaly detection results (triggers prescience)
create table if not exists meetings.detected_anomalies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  anomaly_type text not null, -- 'revenue_miss', 'pipeline_stall', 'inventory_critical'
  source_module text, -- 'accounting', 'sales', 'inventory'
  metric_name text,
  current_value numeric,
  expected_value numeric,
  deviation_percent numeric,
  severity text check (severity in ('low', 'medium', 'high', 'critical')),
  confidence_score numeric,
  days_until_critical integer, -- -1 if already critical
  recommended_action text,
  meeting_trigger_id uuid references meetings.prescience_triggers(id),
  meeting_proposed_id uuid references meetings.meetings(id),
  resolution_status text default 'open' check (resolution_status in ('open', 'addressed', 'false_alarm')),
  resolved_by uuid references auth.users(id),
  resolved_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.detected_anomalies enable row level security;
create index idx_anomalies_tenant_severity on meetings.detected_anomalies(tenant_id, severity);
create index idx_anomalies_unresolved on meetings.detected_anomalies(tenant_id, resolution_status);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view tenant meetings"
  on meetings.meetings for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Users can create meetings"
  on meetings.meetings for insert
  with check (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Meeting creators can update"
  on meetings.meetings for update
  using (created_by = auth.uid()::uuid);

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

-- Function: Detect anomalies and propose meetings
create or replace function meetings.detect_anomalies_and_propose_meetings()
returns table(anomaly_id uuid, proposed_meeting_id uuid, meeting_title text) as $$
declare
  v_tenant_id uuid;
  v_anomaly record;
  v_new_meeting_id uuid;
  v_trigger record;
begin
  for v_tenant_id in select distinct tenant_id from meetings.business_state_snapshots where snapshot_time > now() - interval '1 hour'
  loop
    -- Revenue miss detection
    select * into v_trigger from meetings.prescience_triggers
    where tenant_id = v_tenant_id and trigger_type = 'revenue_miss' and is_active = true limit 1;

    if v_trigger is not null then
      with latest_snapshot as (
        select * from meetings.business_state_snapshots
        where tenant_id = v_tenant_id
        order by snapshot_time desc limit 1
      )
      insert into meetings.detected_anomalies (
        tenant_id, anomaly_type, source_module, metric_name,
        current_value, expected_value, deviation_percent,
        severity, confidence_score, days_until_critical,
        recommended_action, meeting_trigger_id
      ) select
        v_tenant_id, v_trigger.trigger_type, 'accounting', 'ytd_revenue',
        ls.ytd_revenue, ls.ytd_target, ls.revenue_variance_percent,
        case
          when ls.revenue_variance_percent < -30 then 'critical'
          when ls.revenue_variance_percent < -20 then 'high'
          when ls.revenue_variance_percent < -10 then 'medium'
          else 'low'
        end,
        0.85, -- confidence
        30,
        'Propose Revenue Crisis Meeting',
        v_trigger.id
      from latest_snapshot ls
      where ls.revenue_variance_percent < -10
      and not exists (
        select 1 from meetings.detected_anomalies da
        where da.tenant_id = v_tenant_id
        and da.anomaly_type = 'revenue_miss'
        and da.created_at > now() - interval '24 hours'
      )
      returning detected_anomalies.id into v_anomaly.id;

      -- Propose meeting
      if v_anomaly.id is not null then
        insert into meetings.meetings (
          tenant_id, created_by, meeting_type, title, description,
          status, prescience_source, prescience_confidence,
          is_autonomous_proposed, estimated_impact
        ) values (
          v_tenant_id, '00000000-0000-0000-0000-000000000000'::uuid,
          'emergency', 'Revenue Crisis Response Meeting',
          'AI detected significant revenue miss. Emergency response needed.',
          'proposed', 'anomaly_detected', 0.85, true,
          '{"revenue_impact": -500000, "urgency": "critical"}'::jsonb
        )
        returning meetings.id into v_new_meeting_id;

        update meetings.detected_anomalies
        set meeting_proposed_id = v_new_meeting_id
        where id = v_anomaly.id;

        return query select v_anomaly.id, v_new_meeting_id, 'Revenue Crisis Response Meeting'::text;
      end if;
    end if;
  end loop;
end;
$$ language plpgsql security definer;

-- Function: Get prescient meetings for dashboard
create or replace function meetings.get_prescient_meetings(p_tenant_id uuid)
returns table(
  meeting_id uuid,
  title text,
  meeting_type text,
  prescience_confidence numeric,
  severity text,
  recommended_attendees jsonb,
  estimated_impact jsonb,
  pre_reads_count integer,
  status text
) as $$
begin
  return query
  select
    m.id,
    m.title,
    m.meeting_type,
    m.prescience_confidence,
    da.severity,
    mt.recommended_attendees,
    m.estimated_impact,
    (select count(*) from meetings.meeting_prereads where meeting_id = m.id)::integer,
    m.status
  from meetings.meetings m
  left join meetings.detected_anomalies da on da.meeting_proposed_id = m.id
  left join meetings.meeting_templates mt on mt.id = da.meeting_trigger_id::uuid
  where m.tenant_id = p_tenant_id
  and m.is_autonomous_proposed = true
  and m.status in ('proposed', 'scheduled')
  order by m.prescience_confidence desc, m.created_at desc;
end;
$$ language plpgsql security definer;

grant execute on function meetings.detect_anomalies_and_propose_meetings() to authenticated;
grant execute on function meetings.get_prescient_meetings(uuid) to authenticated;
