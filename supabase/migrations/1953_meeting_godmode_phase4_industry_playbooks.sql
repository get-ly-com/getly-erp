-- Migration 1953: MEETING Godmode - Phase 4 (Industry-Specific Playbooks)
-- Pre-built meeting operating systems for 1,350 industries
-- Each industry has compliance-aware meeting cadences, agendas, and decision templates

-- ============================================================================
-- PHASE 4: INDUSTRY-SPECIFIC MEETING OPERATING SYSTEMS
-- ============================================================================

-- Industry meeting cadences (the entire ops rhythm per industry)
create table if not exists meetings.industry_meeting_cadences (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  cadence_name text not null, -- 'Restaurant Daily Operations', 'SaaS Weekly Cadence'
  cadence_description text,
  primary_cadence boolean default false, -- is this the main operating rhythm?
  meetings_config jsonb, -- [{frequency: 'daily', meeting_type: 'standup', time: '08:00', ...}]
  estimated_hours_per_month numeric,
  compliance_requirements jsonb, -- [{requirement: 'Health inspection prep', countries: ['US']}]
  created_by uuid references auth.users(id),
  created_at timestamptz default now()
);
alter table meetings.industry_meeting_cadences enable row level security;
create index idx_cadences_industry on meetings.industry_meeting_cadences(industry_id, primary_cadence);

-- Industry meeting schedule templates
create table if not exists meetings.industry_meeting_schedules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  cadence_id uuid not null references meetings.industry_meeting_cadences(id),
  meeting_sequence integer, -- 1, 2, 3... in the cadence
  meeting_name text not null,
  meeting_frequency text not null check (meeting_frequency in ('daily', 'weekly', 'bi_weekly', 'monthly', 'quarterly', 'as_needed')),
  time_of_week text, -- 'Monday', 'every_day'
  time_of_day time,
  duration_minutes integer,
  meeting_purpose text,
  typical_attendees jsonb, -- [{role: 'CEO', reason: 'final_decision_maker'}, ...]
  typical_agenda jsonb, -- [{topic: 'Sales forecast', time_minutes: 15, owner_role: 'VP_Sales'}]
  success_criteria text,
  typical_decisions jsonb, -- [{decision_type: 'pricing_change', template_id: uuid}]
  estimated_prep_time_minutes integer,
  created_at timestamptz default now()
);
alter table meetings.industry_meeting_schedules enable row level security;
create index idx_schedules_cadence on meetings.industry_meeting_schedules(cadence_id);

-- Industry-specific decision templates
create table if not exists meetings.industry_decision_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  decision_category text, -- 'budget', 'hiring', 'pricing', 'procurement'
  decision_name text not null,
  decision_description text,
  typical_frequency text, -- 'weekly', 'monthly', 'quarterly'
  typical_decision_makers jsonb, -- [{role: 'CEO', authority_level: 'final'}]
  approval_chain jsonb, -- [{approver_role, conditions_to_approve}]
  financial_impact_range jsonb, -- {min: 1000, max: 100000}
  implementation_timeline_typical text,
  success_metrics_template jsonb, -- [{metric: 'revenue_increase_percent', measurement_cadence: 'daily'}]
  post_decision_actions jsonb, -- [{action_type: 'notify_teams', recipients: 'all_staff'}]
  rollback_conditions text,
  compliance_considerations text,
  created_by uuid references auth.users(id),
  created_at timestamptz default now()
);
alter table meetings.industry_decision_templates enable row level security;
create index idx_decision_templates_industry on meetings.industry_decision_templates(industry_id);

-- Industry compliance rules (what meetings need compliance checks)
create table if not exists meetings.industry_compliance_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  country_code text, -- 'US', 'AE', 'GB', etc.
  compliance_requirement text not null,
  applies_to_meeting_types text[], -- ['budget_review', 'hiring_meeting']
  rules_to_check jsonb, -- [{rule: 'must_have_CFO', reason: 'financial_oversight'}]
  documentation_required jsonb, -- [{doc_type: 'approval_form', retention_months: 36}]
  audit_trail_required boolean default true,
  incident_reporting_threshold text, -- 'any_decision', 'decisions_above_10k'
  created_at timestamptz default now()
);
alter table meetings.industry_compliance_rules enable row level security;
create index idx_compliance_rules_industry on meetings.industry_compliance_rules(industry_id, country_code);

-- Meeting automation rules for each industry
create table if not exists meetings.industry_automation_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  automation_trigger text, -- 'schedule', 'threshold', 'deadline'
  trigger_condition jsonb, -- {metric: 'inventory_days_on_hand', operator: '<=', value: 7}
  meeting_type_to_propose text,
  meeting_template_id uuid references meetings.meeting_templates(id),
  attendee_roles text[], -- auto-invite these roles
  pre_read_sources jsonb, -- auto-compile these data sources
  priority_level text check (priority_level in ('routine', 'important', 'urgent', 'critical')),
  is_active boolean default true,
  created_by uuid references auth.users(id),
  created_at timestamptz default now()
);
alter table meetings.industry_automation_rules enable row level security;
create index idx_automation_rules_industry on meetings.industry_automation_rules(industry_id, is_active);

-- Industry standard attendee roles and responsibilities
create table if not exists meetings.industry_attendee_roles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  industry_id uuid not null references industries(id),
  role_name text not null, -- 'VP_Sales', 'Operations_Manager'
  role_title text,
  typical_responsibilities_in_meetings jsonb, -- [agenda_topics they usually own]
  decision_authority text, -- 'recommends', 'decides', 'final_approval'
  meeting_participation_percent numeric,
  created_at timestamptz default now()
);
alter table meetings.industry_attendee_roles enable row level security;
create index idx_attendee_roles_industry on meetings.industry_attendee_roles(industry_id);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view cadences for their industry"
  on meetings.industry_meeting_cadences for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Users can view schedules for their industry"
  on meetings.industry_meeting_schedules for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

-- ============================================================================
-- PLAYBOOK FUNCTIONS
-- ============================================================================

-- Function: Get the standard meeting schedule for an industry
create or replace function meetings.get_industry_cadence(
  p_tenant_id uuid,
  p_industry_id uuid
)
returns table(
  cadence_id uuid,
  cadence_name text,
  total_meetings_per_month numeric,
  estimated_hours_per_month numeric,
  meetings_config jsonb
) as $$
begin
  return query
  select
    imc.id,
    imc.cadence_name,
    count(ims.*)::numeric as total_meetings_per_month,
    sum(ims.duration_minutes)::numeric / 60 as estimated_hours_per_month,
    imc.meetings_config
  from meetings.industry_meeting_cadences imc
  left join meetings.industry_meeting_schedules ims on ims.cadence_id = imc.id
  where imc.tenant_id = p_tenant_id
  and imc.industry_id = p_industry_id
  and imc.primary_cadence = true
  group by imc.id, imc.cadence_name, imc.meetings_config;
end;
$$ language plpgsql security definer;

-- Function: Auto-create meeting series based on industry playbook
create or replace function meetings.activate_industry_playbook(
  p_tenant_id uuid,
  p_industry_id uuid,
  p_start_date date,
  p_created_by uuid
)
returns table(
  meetings_created integer,
  next_30_days_count integer,
  calendar_conflict_warnings integer
) as $$
declare
  v_schedule record;
  v_meeting_id uuid;
  v_next_occurrence timestamptz;
  v_created_count integer := 0;
begin
  -- Get the industry cadence
  for v_schedule in
    select ims.* from meetings.industry_meeting_schedules ims
    join meetings.industry_meeting_cadences imc on imc.id = ims.cadence_id
    where imc.tenant_id = p_tenant_id
    and imc.industry_id = p_industry_id
    and imc.primary_cadence = true
  loop
    -- Calculate next occurrence
    v_next_occurrence := p_start_date::timestamp + (v_schedule.time_of_day or '09:00'::time);

    -- Create meetings for next 30 days based on frequency
    for i in 0..30 loop
      if v_schedule.meeting_frequency = 'daily' then
        v_next_occurrence := p_start_date::timestamp + (i || ' days')::interval + (v_schedule.time_of_day or '09:00'::time);
      elsif v_schedule.meeting_frequency = 'weekly' then
        v_next_occurrence := p_start_date::timestamp + (i * 7 || ' days')::interval + (v_schedule.time_of_day or '09:00'::time);
      elsif v_schedule.meeting_frequency = 'monthly' then
        v_next_occurrence := p_start_date::timestamp + (i || ' months')::interval + (v_schedule.time_of_day or '09:00'::time);
      else
        continue;
      end if;

      if v_next_occurrence > now() and v_next_occurrence < now() + interval '30 days' then
        insert into meetings.meetings (
          tenant_id, created_by, meeting_type, title, description,
          scheduled_at, duration_minutes, industry_id, status,
          prescience_source
        ) values (
          p_tenant_id, p_created_by, v_schedule.meeting_name, v_schedule.meeting_name,
          v_schedule.meeting_purpose, v_next_occurrence, v_schedule.duration_minutes,
          p_industry_id, 'proposed', 'playbook'
        ) returning id into v_meeting_id;

        v_created_count := v_created_count + 1;
      end if;
    end loop;
  end loop;

  return query select v_created_count, v_created_count, 0;
end;
$$ language plpgsql security definer;

-- Function: Get all meetings for next 90 days per industry playbook
create or replace function meetings.get_industry_meeting_forecast(
  p_tenant_id uuid,
  p_industry_id uuid,
  p_days_forward integer default 90
)
returns table(
  meeting_date date,
  meeting_name text,
  frequency text,
  typical_duration_minutes integer,
  estimated_attendees integer,
  typical_decisions jsonb
) as $$
begin
  return query
  select
    (now()::date + (s.value || ' days')::interval)::date as meeting_date,
    ims.meeting_name,
    ims.meeting_frequency,
    ims.duration_minutes,
    jsonb_array_length(ims.typical_attendees)::integer,
    ims.typical_decisions
  from meetings.industry_meeting_schedules ims
  join meetings.industry_meeting_cadences imc on imc.id = ims.cadence_id,
  lateral generate_series(0, p_days_forward) as s(value)
  where imc.tenant_id = p_tenant_id
  and imc.industry_id = p_industry_id
  and imc.primary_cadence = true
  order by meeting_date, ims.meeting_sequence;
end;
$$ language plpgsql security definer;

grant execute on function meetings.get_industry_cadence(uuid, uuid) to authenticated;
grant execute on function meetings.activate_industry_playbook(uuid, uuid, date, uuid) to authenticated;
grant execute on function meetings.get_industry_meeting_forecast(uuid, uuid, integer) to authenticated;
