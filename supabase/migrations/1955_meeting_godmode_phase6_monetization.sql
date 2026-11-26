-- Migration 1955: MEETING Godmode - Phase 6 (Monetization & Revenue Model)
-- Charge per decision executed, track decision velocity, demonstrate ROI
-- Revenue dashboard: 10x revenue potential vs. seat-based pricing

-- ============================================================================
-- PHASE 6: DECISION-BASED REVENUE MODEL & ANALYTICS
-- ============================================================================

-- Subscription tiers based on decision velocity
create table if not exists meetings.subscription_tiers (
  id uuid primary key default gen_random_uuid(),
  tier_name text not null check (tier_name in ('Starter', 'Professional', 'Enterprise')),
  tier_description text,
  base_monthly_fee numeric not null,
  included_decisions_per_month integer,
  per_decision_overage_fee numeric,
  features_included jsonb, -- [prescience, ai_facilitator, industry_playbooks, multiparty, analytics]
  max_team_members integer,
  max_industries integer,
  max_countries integer,
  sla_response_hours integer,
  support_level text,
  created_at timestamptz default now()
);
alter table meetings.subscription_tiers enable row level security;

-- Revenue metrics per customer
create table if not exists meetings.customer_revenue_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade unique,
  current_tier_id uuid references meetings.subscription_tiers(id),
  decisions_this_month integer default 0,
  meetings_this_month integer default 0,
  meetings_proposed_by_ai_percent numeric,
  average_decision_cycle_days numeric,
  average_decision_quality_score numeric,
  estimated_monthly_billing numeric, -- base + overage
  estimated_annual_mrr numeric,
  roi_estimated_multiple numeric, -- e.g., 7.2x
  revenue_impact_ytd numeric, -- dollars attributed to meeting optimization
  churn_risk boolean default false,
  expansion_opportunity text, -- 'upsell_to_enterprise', 'multiparty_expansion'
  last_calculated_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.customer_revenue_metrics enable row level security;
create index idx_revenue_metrics_tenant on meetings.customer_revenue_metrics(tenant_id);

-- Monthly billing calculations
create table if not exists meetings.monthly_billings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  billing_month date not null,
  tier_id uuid references meetings.subscription_tiers(id),
  base_fee numeric,
  decisions_executed integer,
  decisions_included integer,
  decisions_overage integer,
  overage_charge numeric,
  multiparty_meeting_premium numeric default 0,
  analytics_premium numeric default 0,
  total_charge numeric not null,
  status text default 'draft' check (status in ('draft', 'approved', 'invoiced', 'paid')),
  invoiced_at timestamptz,
  paid_at timestamptz,
  payment_method text,
  created_at timestamptz default now()
);
alter table meetings.monthly_billings enable row level security;
create index idx_billings_tenant_month on meetings.monthly_billings(tenant_id, billing_month);

-- Decision velocity dashboard data
create table if not exists meetings.decision_velocity_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  metric_date date,
  decisions_proposed integer default 0,
  decisions_approved integer default 0,
  decisions_executed integer default 0,
  avg_cycle_time_hours numeric,
  avg_execution_time_minutes numeric,
  decision_quality_score numeric check (decision_quality_score between 0 and 100),
  decisions_reversed_percent numeric,
  roi_measured numeric, -- actual financial impact measured
  created_at timestamptz default now()
);
alter table meetings.decision_velocity_metrics enable row level security;
create index idx_velocity_tenant_date on meetings.decision_velocity_metrics(tenant_id, metric_date desc);

-- Customer expansion opportunities
create table if not exists meetings.expansion_opportunities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  opportunity_type text, -- 'tier_upgrade', 'multiparty_expansion', 'additional_industries', 'white_label'
  opportunity_description text,
  estimated_additional_mrr numeric,
  recommendation_confidence numeric check (recommendation_confidence between 0 and 1),
  created_at timestamptz default now()
);
alter table meetings.expansion_opportunities enable row level security;
create index idx_expansion_tenant on meetings.expansion_opportunities(tenant_id);

-- ============================================================================
-- ANALYTICS & PERFORMANCE TABLES
-- ============================================================================

-- Meeting effectiveness scoring
create table if not exists meetings.meeting_effectiveness_scores (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id),
  attendance_rate_percent numeric check (attendance_rate_percent between 0 and 100),
  decision_clarity_score numeric check (decision_clarity_score between 0 and 100),
  engagement_score numeric check (engagement_score between 0 and 100),
  time_efficiency_score numeric check (time_efficiency_score between 0 and 100),
  outcome_clarity_score numeric check (outcome_clarity_score between 0 and 100),
  overall_effectiveness_score numeric check (overall_effectiveness_score between 0 and 100),
  meeting_duration_actual_minutes numeric,
  meeting_duration_planned_minutes numeric,
  decisions_made integer,
  action_items_created integer,
  follow_up_meetings_scheduled integer,
  follow_up_rate_percent numeric, -- % of meetings requiring follow-ups (lower is better)
  created_at timestamptz default now()
);
alter table meetings.meeting_effectiveness_scores enable row level security;
create index idx_effectiveness_meeting on meetings.meeting_effectiveness_scores(tenant_id, meeting_id);

-- Comparison against industry benchmarks
create table if not exists meetings.industry_benchmarks (
  id uuid primary key default gen_random_uuid(),
  industry_id uuid not null references industries(id),
  metric_name text not null,
  benchmark_value numeric,
  peer_25th_percentile numeric,
  peer_50th_percentile numeric,
  peer_75th_percentile numeric,
  sample_size integer,
  last_updated_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.industry_benchmarks enable row level security;
create index idx_benchmarks_industry on meetings.industry_benchmarks(industry_id);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view their customer revenue metrics"
  on meetings.customer_revenue_metrics for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Users can view their monthly billings"
  on meetings.monthly_billings for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

-- ============================================================================
-- REVENUE CALCULATION FUNCTIONS
-- ============================================================================

-- Function: Calculate monthly charges for a customer
create or replace function meetings.calculate_monthly_charges(
  p_tenant_id uuid,
  p_billing_month date
)
returns table(
  tenant_id uuid,
  tier_name text,
  base_fee numeric,
  decisions_executed integer,
  overage_charge numeric,
  total_charge numeric,
  estimated_roi_multiple numeric
) as $$
declare
  v_tier record;
  v_decisions integer;
  v_overage_charge numeric;
  v_total_charge numeric;
  v_estimated_roi numeric;
begin
  -- Get current tier
  select st.* into v_tier
  from meetings.subscription_tiers st
  join meetings.customer_revenue_metrics crm on crm.current_tier_id = st.id
  where crm.tenant_id = p_tenant_id;

  if v_tier is null then
    raise exception 'No tier found for tenant';
  end if;

  -- Count decisions executed this month
  select count(*)::integer into v_decisions
  from meetings.meeting_executions me
  join meetings.meeting_decisions md on md.id = me.decision_id
  join meetings.meetings m on m.id = md.meeting_id
  where m.tenant_id = p_tenant_id
  and date_trunc('month', me.executed_at) = date_trunc('month', p_billing_month);

  -- Calculate overage
  if v_decisions > v_tier.included_decisions_per_month then
    v_overage_charge := (v_decisions - v_tier.included_decisions_per_month) * v_tier.per_decision_overage_fee;
  else
    v_overage_charge := 0;
  end if;

  v_total_charge := v_tier.base_monthly_fee + v_overage_charge;

  -- Estimate ROI (decisions * average impact)
  select avg(meo.actual_financial_impact)::numeric into v_estimated_roi
  from meetings.decision_outcomes meo
  join meetings.meeting_decisions md on md.id = meo.decision_id
  where md.tenant_id = p_tenant_id;

  if v_estimated_roi is null then
    v_estimated_roi := 0;
  end if;

  return query select
    p_tenant_id,
    v_tier.tier_name,
    v_tier.base_monthly_fee,
    v_decisions,
    v_overage_charge,
    v_total_charge,
    case when v_total_charge > 0 then v_estimated_roi / v_total_charge else 0 end;
end;
$$ language plpgsql security definer;

-- Function: Get customer dashboard metrics
create or replace function meetings.get_customer_metrics_dashboard(p_tenant_id uuid)
returns table(
  meetings_this_month integer,
  decisions_proposed integer,
  decisions_executed integer,
  avg_decision_cycle_hours numeric,
  effectiveness_score numeric,
  estimated_monthly_charge numeric,
  estimated_annual_value numeric,
  roi_multiple numeric,
  next_tier_opportunity text
) as $$
declare
  v_charge_info record;
begin
  select * into v_charge_info
  from meetings.calculate_monthly_charges(p_tenant_id, current_date);

  return query
  select
    (select count(*)::integer from meetings.meetings where tenant_id = p_tenant_id and date_trunc('month', scheduled_at) = date_trunc('month', now())),
    (select count(*)::integer from meetings.meeting_decisions where tenant_id = p_tenant_id and status in ('approved', 'pending')),
    (select count(*)::integer from meetings.meeting_executions where status = 'completed'),
    (select avg(extract(epoch from (me.executed_at - md.created_at)) / 3600)::numeric from meetings.meeting_executions me join meetings.meeting_decisions md on md.id = me.decision_id where md.tenant_id = p_tenant_id),
    (select avg(mes.overall_effectiveness_score) from meetings.meeting_effectiveness_scores mes where mes.tenant_id = p_tenant_id),
    v_charge_info.total_charge,
    v_charge_info.total_charge * 12,
    v_charge_info.estimated_roi_multiple,
    'Upgrade to Enterprise for multi-party collaboration';
end;
$$ language plpgsql security definer;

-- Function: Detect and create expansion opportunities
create or replace function meetings.identify_expansion_opportunities(p_tenant_id uuid)
returns table(
  opportunity_id uuid,
  opportunity_type text,
  estimated_additional_mrr numeric,
  confidence numeric
) as $$
declare
  v_opp_id uuid;
  v_decision_volume integer;
  v_current_tier text;
begin
  -- Get current tier
  select st.tier_name into v_current_tier
  from meetings.subscription_tiers st
  join meetings.customer_revenue_metrics crm on crm.current_tier_id = st.id
  where crm.tenant_id = p_tenant_id;

  -- Count decisions
  select count(*)::integer into v_decision_volume
  from meetings.meeting_decisions
  where tenant_id = p_tenant_id
  and created_at > now() - interval '30 days';

  -- Tier upgrade opportunity
  if v_current_tier = 'Starter' and v_decision_volume > 300 then
    insert into meetings.expansion_opportunities (
      tenant_id, opportunity_type, opportunity_description,
      estimated_additional_mrr, recommendation_confidence
    ) values (
      p_tenant_id, 'tier_upgrade', 'High decision volume indicates need for Professional tier',
      1500, 0.85
    ) returning id into v_opp_id;

    return query select v_opp_id, 'tier_upgrade'::text, 1500::numeric, 0.85::numeric;
  end if;

  -- Multiparty expansion
  if exists (
    select 1 from meetings.meetings
    where tenant_id = p_tenant_id
    and meeting_type = 'strategic'
    and created_at > now() - interval '30 days'
  ) then
    insert into meetings.expansion_opportunities (
      tenant_id, opportunity_type, opportunity_description,
      estimated_additional_mrr, recommendation_confidence
    ) values (
      p_tenant_id, 'multiparty_expansion', 'Strategic meetings suggest need for supply chain orchestration',
      3000, 0.75
    ) returning id into v_opp_id;

    return query select v_opp_id, 'multiparty_expansion'::text, 3000::numeric, 0.75::numeric;
  end if;
end;
$$ language plpgsql security definer;

grant execute on function meetings.calculate_monthly_charges(uuid, date) to authenticated;
grant execute on function meetings.get_customer_metrics_dashboard(uuid) to authenticated;
grant execute on function meetings.identify_expansion_opportunities(uuid) to authenticated;
