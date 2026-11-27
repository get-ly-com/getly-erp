-- 1615: Finance Module Early Access Launch
-- Infrastructure for 100-company beta program

-- Early access tier & tracking
create table if not exists finance.early_access_users (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  company_name text not null,
  industry_id uuid references industries(id),
  country_code text,
  contact_email text not null,
  contact_name text,
  company_size text, -- 'micro', 'small', 'medium', 'large'

  -- Access control
  beta_tier text default 'phase1' check (beta_tier in ('phase1', 'phase2', 'phase3', 'full')),
  access_granted_at timestamptz,
  access_expires_at timestamptz,

  -- Usage tracking
  first_login_at timestamptz,
  last_login_at timestamptz,
  anomalies_detected integer default 0,
  benchmarks_viewed integer default 0,
  wc_opportunities_explored integer default 0,

  -- Feedback
  nps_score integer check (nps_score >= 0 and nps_score <= 10),
  feedback_text text,
  feedback_at timestamptz,

  -- Status
  status text default 'invited' check (status in ('invited', 'active', 'churned', 'converted')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table finance.early_access_users enable row level security;
create index idx_early_access_tenant on finance.early_access_users(tenant_id);
create index idx_early_access_status on finance.early_access_users(status);
create index idx_early_access_beta_tier on finance.early_access_users(beta_tier);

-- Feature usage tracking (for analytics)
create table if not exists finance.early_access_feature_usage (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  feature_name text, -- 'anomaly_detection', 'benchmarking', 'agent_decision', 'marketplace'
  usage_count integer default 0,
  last_used_at timestamptz,
  created_at timestamptz default now()
);
alter table finance.early_access_feature_usage enable row level security;
create index idx_feature_usage_tenant_feature on finance.early_access_feature_usage(tenant_id, feature_name);

-- Early access referral tracking
create table if not exists finance.early_access_referrals (
  id uuid primary key default gen_random_uuid(),
  referrer_tenant_id uuid not null references tenants(id) on delete cascade,
  referred_company_name text not null,
  referred_email text not null,
  referred_tenant_id uuid references tenants(id),
  status text default 'pending' check (status in ('pending', 'accepted', 'converted')),
  referral_reward_earned boolean default false,
  created_at timestamptz default now()
);
alter table finance.early_access_referrals enable row level security;
create index idx_referrals_referrer on finance.early_access_referrals(referrer_tenant_id);

-- Early access campaign tracking
create table if not exists finance.early_access_campaigns (
  id uuid primary key default gen_random_uuid(),
  campaign_name text not null,
  campaign_type text, -- 'organic', 'email', 'partner', 'paid'
  launch_date date,
  target_signups integer,
  actual_signups integer default 0,
  conversion_rate numeric,
  created_at timestamptz default now()
);
alter table finance.early_access_campaigns enable row level security;

-- ============================================================================
-- BETA PROGRAM RULES & AUTOMATION
-- ============================================================================

-- Check if tenant has early access
create or replace function finance.has_early_access(p_tenant_id uuid)
returns boolean as $$
declare
  v_has_access boolean;
begin
  select exists(
    select 1 from finance.early_access_users
    where tenant_id = p_tenant_id
      and status = 'active'
      and (access_expires_at is null or access_expires_at > now())
  ) into v_has_access;

  return v_has_access;
end;
$$ language plpgsql stable;

-- Record feature usage
create or replace function finance.track_feature_usage(
  p_tenant_id uuid,
  p_feature_name text
)
returns void as $$
begin
  insert into finance.early_access_feature_usage (tenant_id, feature_name, usage_count, last_used_at)
  values (p_tenant_id, p_feature_name, 1, now())
  on conflict (tenant_id, feature_name)
  do update set
    usage_count = usage_count + 1,
    last_used_at = now();

  -- Update user's last login
  update finance.early_access_users
  set last_login_at = now()
  where tenant_id = p_tenant_id and first_login_at is null;

  update finance.early_access_users
  set first_login_at = now()
  where tenant_id = p_tenant_id and first_login_at is null;
end;
$$ language plpgsql security definer;

-- Submit NPS feedback
create or replace function finance.submit_nps_feedback(
  p_tenant_id uuid,
  p_nps_score integer,
  p_feedback_text text
)
returns uuid as $$
declare
  v_user_id uuid;
begin
  update finance.early_access_users
  set
    nps_score = p_nps_score,
    feedback_text = p_feedback_text,
    feedback_at = now()
  where tenant_id = p_tenant_id
  returning id into v_user_id;

  return v_user_id;
end;
$$ language plpgsql security definer;

-- Auto-upgrade user to paid based on usage
create or replace function finance.early_access_auto_upgrade_check()
returns void as $$
begin
  -- Upgrade users with high engagement (>10 features used, >100 total uses, >50 days)
  update finance.early_access_users
  set status = 'converted'
  where status = 'active'
    and (now() - created_at) > interval '50 days'
    and (
      select count(*) from finance.early_access_feature_usage
      where tenant_id = finance.early_access_users.tenant_id
    ) >= 3
    and (
      select sum(usage_count) from finance.early_access_feature_usage
      where tenant_id = finance.early_access_users.tenant_id
    ) >= 100;
end;
$$ language plpgsql;

-- ============================================================================
-- EARLY ACCESS ONBOARDING SEQUENCE
-- ============================================================================

-- Onboarding checklist
create table if not exists finance.early_access_onboarding (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade unique,

  -- Onboarding steps
  step_welcome_email boolean default false,
  step_account_connected boolean default false,
  step_first_anomaly_detected boolean default false,
  step_first_benchmark_viewed boolean default false,
  step_first_decision_proposed boolean default false,
  step_feedback_collected boolean default false,

  onboarding_complete boolean default false,
  onboarding_completed_at timestamptz,
  created_at timestamptz default now()
);
alter table finance.early_access_onboarding enable row level security;
create index idx_onboarding_tenant on finance.early_access_onboarding(tenant_id);

-- ============================================================================
-- EARLY ACCESS ANALYTICS
-- ============================================================================

-- Daily cohort metrics
create table if not exists finance.early_access_cohort_metrics (
  id uuid primary key default gen_random_uuid(),
  cohort_date date, -- when users joined
  metric_date date, -- when measured
  total_users integer,
  active_users integer,
  anomalies_detected_sum integer,
  benchmarks_viewed_sum integer,
  avg_nps numeric,
  converted_users integer,
  created_at timestamptz default now(),
  primary key (cohort_date, metric_date)
);
alter table finance.early_access_cohort_metrics enable row level security;

-- Get early access dashboard stats
create or replace function finance.get_early_access_stats()
returns table (
  total_invited integer,
  total_active integer,
  total_converted integer,
  avg_nps numeric,
  features_used_avg numeric,
  total_anomalies integer,
  total_benchmarks_viewed integer
) as $$
begin
  return query
  select
    (select count(*) from finance.early_access_users)::integer,
    (select count(*) from finance.early_access_users where status = 'active')::integer,
    (select count(*) from finance.early_access_users where status = 'converted')::integer,
    (select avg(nps_score) from finance.early_access_users where nps_score is not null),
    (select avg(feature_count) from (
      select count(*) as feature_count from finance.early_access_feature_usage
      group by tenant_id
    ) t),
    (select sum(coalesce(anomalies_detected, 0)) from finance.early_access_users),
    (select sum(coalesce(benchmarks_viewed, 0)) from finance.early_access_users);
end;
$$ language plpgsql stable;

-- ============================================================================
-- LAUNCH TRIGGERS & AUTOMATION
-- ============================================================================

-- Send welcome email on early access grant
create or replace function finance.on_early_access_granted()
returns trigger as $$
begin
  if new.access_granted_at is not null and old.access_granted_at is null then
    -- Log onboarding start
    insert into finance.early_access_onboarding (tenant_id)
    values (new.tenant_id)
    on conflict do nothing;

    -- Notify app to send welcome email
    perform pg_notify('early_access:' || new.tenant_id::text, json_build_object(
      'event', 'access_granted',
      'company', new.company_name,
      'email', new.contact_email
    )::text);
  end if;
  return new;
end;
$$ language plpgsql;

create trigger on_early_access_granted after update on finance.early_access_users
  for each row execute function finance.on_early_access_granted();

grant execute on function finance.has_early_access to anon, authenticated;
grant execute on function finance.track_feature_usage to anon, authenticated;
grant execute on function finance.submit_nps_feedback to anon, authenticated;
grant execute on function finance.early_access_auto_upgrade_check to anon, authenticated;
grant execute on function finance.get_early_access_stats to anon, authenticated;
grant all on all tables in schema finance to anon, authenticated;
