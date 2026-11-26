-- 1621: Supply Chain Disruption Engine - Core tables (2026-11-26)
-- Real-time disruption intelligence: geopolitical, weather, supplier events

create schema if not exists disruption;

-- Core disruption events: audit trail of all disruptions detected & actions taken
create table disruption.events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  event_type text not null, -- 'geopolitical', 'weather', 'supplier_health', 'forecast_spike'
  severity text not null check (severity in ('low', 'medium', 'high', 'critical')),
  description text not null,
  affected_regions text[] not null, -- ['US', 'CH', 'SG'] etc
  affected_suppliers uuid[] default '{}',
  detected_at timestamptz not null default now(),
  impact_start_date date,
  impact_end_date date,
  impact_estimate_pct numeric, -- estimated % of supply disruption (0-100)
  source_data jsonb, -- raw data from API/satellite/news
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table disruption.events enable row level security;
create index disruption_events_tenant on disruption.events(tenant_id);
create index disruption_events_type on disruption.events(event_type);
create index disruption_events_severity on disruption.events(severity);

-- Supplier health signals: early warning indicators
create table disruption.supplier_health_signals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  supplier_id uuid not null, -- reference to supplier in supply_mesh schema
  signal_type text not null check (signal_type in ('bankruptcy_risk', 'delivery_delay_trend', 'quality_decline', 'financial_stress', 'labor_issues')),
  score numeric not null check (score >= 0 and score <= 100), -- 0-100 risk score
  confidence numeric not null check (confidence >= 0 and confidence <= 1), -- ML confidence
  source text not null, -- 'dun_bradstreet', 'shipping_data', 'supplier_reports', 'social_media'
  source_detail jsonb, -- raw signal details
  detected_at timestamptz not null default now(),
  ttl_days int default 90, -- signal validity
  created_at timestamptz not null default now()
);
alter table disruption.supplier_health_signals enable row level security;
create index disruption_supplier_health_tenant on disruption.supplier_health_signals(tenant_id);
create index disruption_supplier_health_supplier on disruption.supplier_health_signals(supplier_id, signal_type);

-- Disruption routing history: audit trail for all auto-reroutes + overrides
create table disruption.routing_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  po_id uuid not null, -- purchase order
  original_supplier_id uuid not null,
  suggested_supplier_id uuid,
  final_supplier_id uuid not null,
  reason text not null, -- 'disruption_risk', 'manual_override', 'cost_optimization'
  disruption_event_id uuid references disruption.events(id),
  routing_data jsonb, -- cost/time/risk comparison
  routed_by text, -- 'ai_auto', 'user_manual'
  user_id uuid, -- if manual override
  created_at timestamptz not null default now()
);
alter table disruption.routing_history enable row level security;
create index disruption_routing_po on disruption.routing_history(po_id);
create index disruption_routing_event on disruption.routing_history(disruption_event_id);

-- Multi-trade demand patterns: AI learns from all orders across 1,350 industries
create table disruption.demand_patterns (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null, -- trade code (e.g., 'acct_retail', 'pharma_wholesale')
  country_code text not null, -- 'US', 'GB', 'SG', etc
  season text not null check (season in ('q1', 'q2', 'q3', 'q4')),
  day_of_week int check (day_of_week >= 0 and day_of_week <= 6), -- null = overall
  avg_daily_orders int not null,
  avg_order_value numeric not null,
  peak_hour int, -- 0-23, when most orders occur
  volatility_pct numeric not null, -- coefficient of variation
  confidence numeric not null check (confidence >= 0 and confidence <= 1),
  learned_from_orders_count int not null default 0,
  last_updated timestamptz not null default now()
);
alter table disruption.demand_patterns enable row level security;
create index disruption_demand_patterns_key on disruption.demand_patterns(industry_code, country_code, season);

-- Disruption routing decisions: auto vs manual, with god-mode audit trail
create table disruption.routing_decisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  po_id uuid not null,
  disruption_event_id uuid references disruption.events(id),
  original_supplier_id uuid not null,
  ai_recommended_supplier_id uuid,
  ai_recommendation_score numeric, -- 0-100
  user_override_supplier_id uuid,
  user_override_reason text,
  override_user_id uuid,
  final_decision text check (final_decision in ('ai_selected', 'user_override', 'ai_declined')),
  cost_delta_pct numeric, -- cost diff if override vs AI
  time_delta_days numeric, -- delivery time diff if override vs AI
  audit_trail jsonb, -- full decision log
  created_at timestamptz not null default now()
);
alter table disruption.routing_decisions enable row level security;
create index disruption_routing_decisions_po on disruption.routing_decisions(po_id);
create index disruption_routing_decisions_event on disruption.routing_decisions(disruption_event_id);

-- Forecast accuracy tracking: measure ML forecast vs actual outcomes
create table disruption.forecast_accuracy (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null,
  country_code text not null,
  forecast_date date not null,
  forecast_period text not null check (forecast_period in ('7_days', '14_days', '30_days', '60_days')),
  forecasted_orders int not null,
  forecasted_avg_value numeric not null,
  actual_orders int,
  actual_avg_value numeric,
  mape_pct numeric, -- mean absolute percentage error
  rmse numeric, -- root mean squared error
  evaluated_at timestamptz,
  created_at timestamptz not null default now()
);
alter table disruption.forecast_accuracy enable row level security;
create index disruption_forecast_accuracy_key on disruption.forecast_accuracy(industry_code, country_code, forecast_date);

-- Table for storing disruption event subscriptions: who gets alerted for what
create table disruption.alert_subscriptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  user_id uuid not null,
  event_type text not null, -- 'geopolitical', 'weather', 'supplier_health', 'forecast_spike'
  severity_threshold text not null check (severity_threshold in ('low', 'medium', 'high', 'critical')),
  regions text[] default '{}', -- empty = all regions
  alert_channel text not null check (alert_channel in ('email', 'sms', 'in_app', 'slack')),
  enabled boolean default true,
  created_at timestamptz not null default now()
);
alter table disruption.alert_subscriptions enable row level security;
create index disruption_alert_subscriptions_tenant_user on disruption.alert_subscriptions(tenant_id, user_id);

grant select on all tables in schema disruption to authenticated;
grant insert, update on disruption.events, disruption.supplier_health_signals, disruption.routing_history to authenticated;
grant insert, update on disruption.routing_decisions, disruption.alert_subscriptions to authenticated;
