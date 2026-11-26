-- 1610: Finance Intelligence Module - Phase 1 (Godmode)
-- Real-Time Financial Consciousness, Benchmarking, Autonomous AI 24/7
-- Enables anomaly detection, peer intelligence, dynamic optimization

create schema if not exists finance;

-- ============================================================================
-- PHASE 1: REAL-TIME FINANCIAL CONSCIOUSNESS
-- ============================================================================

-- Transaction anomaly detection & real-time flagging
create table if not exists finance.anomalies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  transaction_id uuid not null,
  transaction_type text check (transaction_type in ('ar', 'ap', 'payroll', 'inventory', 'other')),
  anomaly_score numeric check (anomaly_score >= 0 and anomaly_score <= 1),
  anomaly_type text, -- 'amount_deviation', 'timing_unusual', 'pattern_break', 'frequency_spike'
  baseline_value numeric, -- what we expected
  actual_value numeric, -- what we got
  deviation_percent numeric,
  reasoning jsonb, -- {expected_range: [min, max], industry_avg: X, your_history: {...}}
  confidence_level numeric check (confidence_level >= 0 and confidence_level <= 1),
  is_flagged boolean default false,
  flag_severity text check (flag_severity in ('low', 'medium', 'high', 'critical')),
  acknowledged boolean default false,
  acknowledged_by uuid references auth.users(id),
  acknowledged_at timestamptz,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table finance.anomalies enable row level security;
create index idx_anomalies_tenant on finance.anomalies(tenant_id);
create index idx_anomalies_flagged on finance.anomalies(is_flagged, flag_severity);
create index idx_anomalies_created_at on finance.anomalies(created_at desc);

-- Real-time cash position (5-minute refresh)
create table if not exists finance.cash_position_snapshots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  snapshot_time timestamptz default now(),
  total_cash numeric not null,
  cash_by_currency jsonb, -- {USD: 100000, EUR: 50000, ...}
  ar_outstanding numeric, -- accounts receivable
  ap_outstanding numeric, -- accounts payable
  ar_days_outstanding numeric,
  ap_days_outstanding numeric,
  inventory_value numeric,
  cash_conversion_cycle_days numeric,
  runway_days_at_burn numeric, -- if burn rate continues, days until zero
  burn_rate_daily numeric,
  forecast_30_days numeric, -- projected cash in 30 days
  forecast_90_days numeric, -- projected cash in 90 days
  created_at timestamptz default now()
);
alter table finance.cash_position_snapshots enable row level security;
create index idx_cash_snapshots_tenant_time on finance.cash_position_snapshots(tenant_id, snapshot_time desc);

-- What-if scenario modeling
create table if not exists finance.what_if_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  scenario_name text not null,
  scenario_description text,
  variables jsonb, -- {hire_headcount: 5, salary_per_person: 50000, price_increase_percent: 10, ...}
  base_cash_position numeric,
  projected_cash_impact numeric,
  projected_margin_impact numeric,
  projected_payroll_impact numeric,
  confidence_score numeric,
  is_saved boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table finance.what_if_scenarios enable row level security;
create index idx_whatif_tenant on finance.what_if_scenarios(tenant_id);

-- Transaction patterns baseline (learned from history)
create table if not exists finance.transaction_patterns (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  transaction_type text,
  industry_id uuid references industries(id),
  country_code text, -- 'US', 'AE', 'IN', etc.
  season text, -- 'Q1', 'Q2', 'Q3', 'Q4', 'summer', 'holiday'
  metric_name text, -- 'avg_amount', 'frequency_per_day', 'std_deviation', 'min_max_range'
  metric_value jsonb, -- {min: 100, max: 10000, avg: 5000, std_dev: 2000}
  sample_size integer, -- how many transactions informed this pattern?
  last_updated timestamptz default now()
);
alter table finance.transaction_patterns enable row level security;
create index idx_patterns_tenant_type on finance.transaction_patterns(tenant_id, transaction_type);

-- Real-time financial alerts
create table if not exists finance.alerts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  alert_type text, -- 'cash_low', 'anomaly', 'benchmark_miss', 'deadline_approaching'
  severity text check (severity in ('info', 'warning', 'critical')),
  title text not null,
  description text,
  recommended_action text,
  metadata jsonb,
  acknowledged boolean default false,
  acknowledged_by uuid references auth.users(id),
  acknowledged_at timestamptz,
  created_at timestamptz default now()
);
alter table finance.alerts enable row level security;
create index idx_alerts_tenant_severity on finance.alerts(tenant_id, severity);
create index idx_alerts_created_at on finance.alerts(created_at desc);

-- ============================================================================
-- PHASE 1: BENCHMARKING ENGINE & PEER INTELLIGENCE
-- ============================================================================

-- Peer benchmarks (anonymized aggregates)
create table if not exists finance.peer_benchmarks (
  id uuid primary key default gen_random_uuid(),
  country_code text,
  industry_id uuid references industries(id),
  company_size_band text, -- 'micro', 'small', 'medium', 'large'
  metric_name text, -- 'inventory_days', 'payables_days', 'receivables_days', 'margin_percent', 'roa'
  median_value numeric,
  mean_value numeric,
  p10_value numeric, -- 10th percentile
  p25_value numeric, -- 25th percentile
  p75_value numeric, -- 75th percentile
  p90_value numeric, -- 90th percentile
  std_deviation numeric,
  sample_count integer,
  last_updated timestamptz default now(),
  primary key (country_code, industry_id, company_size_band, metric_name)
);
alter table finance.peer_benchmarks enable row level security;
create index idx_benchmarks_industry_country on finance.peer_benchmarks(industry_id, country_code);

-- Peer playbooks (best practices from top 10%)
create table if not exists finance.peer_playbooks (
  id uuid primary key default gen_random_uuid(),
  country_code text,
  industry_id uuid references industries(id),
  playbook_name text,
  playbook_description text,
  actions jsonb, -- [{action: "...", expected_impact: "...", difficulty: "easy/medium/hard"}]
  applies_to_percentile_range text, -- 'bottom_50', 'bottom_25', 'all'
  estimated_cash_impact numeric,
  estimated_time_to_implement_days integer,
  created_at timestamptz default now()
);
alter table finance.peer_playbooks enable row level security;
create index idx_playbooks_industry on finance.peer_playbooks(industry_id);

-- Market price index (commodities, labor, inputs)
create table if not exists finance.market_prices (
  id uuid primary key default gen_random_uuid(),
  commodity_code text, -- 'cocoa', 'wheat', 'labor_avg_hourly', 'rent_sqft'
  country_code text,
  price_date date,
  price_value numeric,
  price_unit text, -- 'USD_per_ton', 'USD_per_hour', 'USD_per_sqft'
  price_index numeric, -- normalized to 100 on base date
  price_change_percent numeric, -- week-over-week
  source text,
  created_at timestamptz default now()
);
alter table finance.market_prices enable row level security;
create index idx_prices_commodity_country on finance.market_prices(commodity_code, country_code, price_date desc);

-- Churn risk model (predict customer loss)
create table if not exists finance.churn_risk_scores (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  customer_id uuid,
  churn_risk_score numeric check (churn_risk_score >= 0 and churn_risk_score <= 1),
  risk_level text check (risk_level in ('low', 'medium', 'high', 'critical')),
  risk_factors jsonb, -- {late_payments: 3, declining_purchases: true, support_tickets: 10, ...}
  suggested_intervention text,
  intervention_priority integer,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table finance.churn_risk_scores enable row level security;
create index idx_churn_tenant_customer on finance.churn_risk_scores(tenant_id, customer_id);

-- ============================================================================
-- PHASE 1: FINANCIAL AI 24/7 (AUTONOMOUS OPERATIONS)
-- ============================================================================

-- Month-end close automation rules
create table if not exists finance.autoclose_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  rule_name text,
  rule_type text, -- 'accrual', 'depreciation', 'revenue_recognition', 'inventory_adjust'
  source_account text, -- GL account to pull from
  target_account text, -- GL account to post to
  calculation_logic jsonb, -- {formula: "...", parameters: {...}}
  enabled boolean default true,
  created_at timestamptz default now()
);
alter table finance.autoclose_rules enable row level security;
create index idx_autoclose_tenant on finance.autoclose_rules(tenant_id);

-- Tax optimization engine rules
create table if not exists finance.tax_optimization_rules (
  id uuid primary key default gen_random_uuid(),
  country_code text,
  industry_id uuid references industries(id),
  entity_type text, -- 'sole_proprietor', 'llc', 'corp', 'partnership'
  optimization_name text,
  optimization_description text,
  estimated_tax_savings numeric,
  difficulty text check (difficulty in ('easy', 'medium', 'hard')),
  prerequisites jsonb, -- requirements to qualify
  implementation_steps text,
  risk_level text check (risk_level in ('low', 'medium', 'high')),
  last_updated timestamptz default now()
);
alter table finance.tax_optimization_rules enable row level security;
create index idx_tax_rules_country_industry on finance.tax_optimization_rules(country_code, industry_id);

-- Dynamic pricing rules
create table if not exists finance.dynamic_pricing_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  product_id uuid,
  pricing_rule_name text,
  base_price numeric,
  adjustment_triggers jsonb, -- [{trigger: "inventory_days > 60", adjustment: -0.15}, ...]
  min_price numeric,
  max_price numeric,
  enabled boolean default true,
  created_at timestamptz default now()
);
alter table finance.dynamic_pricing_rules enable row level security;
create index idx_pricing_tenant on finance.dynamic_pricing_rules(tenant_id);

-- Payables optimization
create table if not exists finance.payables_optimization (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  invoice_id uuid,
  suggested_action text check (suggested_action in ('pay_early_for_discount', 'pay_on_time', 'delay_payment')),
  discount_available numeric,
  discount_percent numeric,
  discount_deadline date,
  roi_if_pay_early numeric,
  cash_impact numeric,
  recommendation_confidence numeric,
  created_at timestamptz default now()
);
alter table finance.payables_optimization enable row level security;
create index idx_payables_tenant on finance.payables_optimization(tenant_id);

-- Reconciliation rules (auto-match AR/AP/GL)
create table if not exists finance.reconciliation_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  rule_name text,
  source_ledger text, -- 'ar', 'ap', 'gl'
  match_criteria jsonb, -- {amount_tolerance: 0.5, date_tolerance_days: 3}
  auto_match_enabled boolean default true,
  created_at timestamptz default now()
);
alter table finance.reconciliation_rules enable row level security;
create index idx_reconciliation_tenant on finance.reconciliation_rules(tenant_id);

-- ============================================================================
-- PHASE 1 INTEGRATION: Enable real-time subscriptions & performance
-- ============================================================================

create index idx_anomalies_realtime on finance.anomalies(tenant_id, is_flagged, created_at)
  where is_flagged = true;

create index idx_alerts_unacknowledged on finance.alerts(tenant_id, acknowledged)
  where acknowledged = false;

-- Notify app of real-time changes
create or replace function finance.notify_real_time_changes()
returns trigger as $$
begin
  perform pg_notify('finance_changes:' || new.tenant_id::text, json_build_object(
    'table', tg_table_name,
    'action', tg_op,
    'record', row_to_json(new)
  )::text);
  return new;
end;
$$ language plpgsql;

-- Triggers for real-time updates
create trigger on_anomaly_created after insert on finance.anomalies
  for each row execute function finance.notify_real_time_changes();
create trigger on_alert_created after insert on finance.alerts
  for each row execute function finance.notify_real_time_changes();
create trigger on_cash_snapshot_created after insert on finance.cash_position_snapshots
  for each row execute function finance.notify_real_time_changes();

grant usage on schema finance to anon, authenticated;
grant all on all tables in schema finance to anon, authenticated;
grant all on all functions in schema finance to anon, authenticated;
