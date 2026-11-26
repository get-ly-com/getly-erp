-- 1624: AI Demand Forecasting for Supply Chain Optimization
-- Multi-industry learning: 1,350 trades teach each other demand patterns

create table disruption.ml_demand_forecasts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null, -- trade code
  country_code text not null,
  forecast_date date not null, -- the date being forecasted
  forecast_period text not null check (forecast_period in ('7_days', '14_days', '30_days', '60_days', '90_days')),
  generated_at timestamptz not null default now(),

  -- Forecast values
  forecasted_order_count int not null,
  forecasted_avg_order_value numeric not null, -- in base currency
  forecasted_total_volume_usd numeric not null,

  -- Confidence & accuracy
  confidence_level numeric not null check (confidence_level >= 0 and confidence_level <= 1), -- 0-1
  mape_on_similar_periods_pct numeric, -- historical accuracy on similar periods

  -- Input factors used
  historical_avg_orders int,
  seasonal_adjustment_pct numeric, -- e.g., +45% for Q4 retail
  trend_adjustment_pct numeric, -- growth trend
  event_based_adjustment jsonb, -- holidays, promotional events
  disruption_impact_pct numeric, -- due to known geopolitical/weather events

  -- ML model metadata
  model_version text not null default 'v1.0',
  training_data_size int, -- how many orders used to train
  feature_importance jsonb, -- {'seasonality': 0.35, 'trend': 0.25, 'events': 0.20, ...}

  -- Comparison data
  previous_forecast_id uuid references disruption.ml_demand_forecasts(id),

  created_at timestamptz not null default now()
);
alter table disruption.ml_demand_forecasts enable row level security;
create index disruption_forecast_key on disruption.ml_demand_forecasts(industry_code, country_code, forecast_date);
create index disruption_forecast_period on disruption.ml_demand_forecasts(forecast_period, generated_at);

-- Safety stock recommendations: AI calculates optimal inventory levels
create table disruption.safety_stock_recommendations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null,
  country_code text not null,
  sku text not null, -- product SKU (nullable if aggregate level)

  -- Lead time analysis
  avg_lead_time_days numeric not null,
  lead_time_std_dev_days numeric not null,
  lead_time_percentile_95_days numeric not null,

  -- Demand analysis
  avg_daily_demand numeric not null,
  demand_std_dev numeric not null,
  demand_percentile_95 numeric not null,

  -- Safety stock calculation
  recommended_safety_stock int not null,
  safety_stock_cost_usd_per_day numeric not null,
  stockout_risk_pct numeric not null check (stockout_risk_pct >= 0 and stockout_risk_pct <= 100),

  -- Disruption scenarios
  disruption_scenario_1_safety_stock int, -- if geopolitical issue
  disruption_scenario_2_safety_stock int, -- if weather disruption
  disruption_scenario_3_safety_stock int, -- if supplier failure

  confidence_level numeric not null check (confidence_level >= 0 and confidence_level <= 1),

  calculated_at timestamptz not null default now(),
  valid_until timestamptz
);
alter table disruption.safety_stock_recommendations enable row level security;
create index disruption_safety_stock_key on disruption.safety_stock_recommendations(industry_code, country_code);

-- Reorder point & quantity optimization: when and how much to order
create table disruption.reorder_optimization (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null,
  sku text not null,

  -- Lead time
  supplier_lead_time_days int not null,
  transport_time_days int not null,
  total_lead_time_days int not null,

  -- Demand
  daily_demand_avg numeric not null,
  daily_demand_max numeric not null,

  -- Reorder point calculation
  reorder_point_units int not null, -- when stock hits this, reorder

  -- Economic order quantity (EOQ)
  economic_order_quantity_units int not null,
  holding_cost_per_unit_annual_pct numeric not null,
  ordering_cost_per_order_usd numeric not null,

  -- Optimization results
  recommended_order_quantity int not null,
  annual_ordering_cost_optimized_usd numeric not null,
  annual_holding_cost_optimized_usd numeric not null,
  total_annual_cost_optimized_usd numeric not null,

  -- Scenario analysis
  min_safe_order_quantity int,
  max_recommended_order_quantity int, -- storage/cash flow constraints

  calculated_at timestamptz not null default now()
);
alter table disruption.reorder_optimization enable row level security;
create index disruption_reorder_opt_key on disruption.reorder_optimization(industry_code, sku);

-- Demand spike detection: anomalies that need investigation
create table disruption.demand_anomalies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null,
  country_code text not null,

  anomaly_type text not null check (anomaly_type in ('spike', 'drop', 'pattern_change', 'seasonal_shift')),
  severity_level text check (severity_level in ('minor', 'moderate', 'significant', 'critical')),

  detected_on date not null,
  expected_value numeric not null,
  actual_value numeric not null,
  deviation_pct numeric not null,

  possible_causes text[], -- ['marketing_campaign', 'competitor_action', 'viral_trend', 'supply_disruption']
  recommended_actions text[], -- ['increase_inventory', 'accelerate_sourcing', 'investigate_cause']

  confidence_pct numeric check (confidence_pct >= 0 and confidence_pct <= 100),
  resolved boolean default false,
  resolved_explanation text,

  detected_at timestamptz not null default now()
);
alter table disruption.demand_anomalies enable row level security;
create index disruption_anomalies_key on disruption.demand_anomalies(industry_code, country_code, detected_on);

-- Competitive intelligence: market activity that impacts demand
create table disruption.competitive_signals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  industry_code text not null,

  signal_type text not null check (signal_type in ('competitor_promotion', 'price_change', 'product_launch', 'market_entry', 'supply_shortage')),
  competitor_or_source text,
  signal_description text,
  estimated_market_impact_pct numeric, -- expected demand impact

  detected_at timestamptz not null default now(),
  expected_duration_days int,
  expected_impact_start date,

  source text, -- 'social_media', 'news', 'api', 'manual'
  confidence_pct numeric check (confidence_pct >= 0 and confidence_pct <= 100)
);
alter table disruption.competitive_signals enable row level security;
create index disruption_competitive_signals_industry on disruption.competitive_signals(industry_code);

-- Forecast accuracy measurement: validate predictions against actuals
create table disruption.forecast_validation (
  id uuid primary key default gen_random_uuid(),
  forecast_id uuid not null references disruption.ml_demand_forecasts(id),

  forecasted_value numeric not null,
  actual_value numeric not null,
  absolute_error numeric not null,
  percentage_error_pct numeric not null,

  error_category text check (error_category in ('under_forecast', 'over_forecast', 'accurate')),

  validated_at timestamptz not null default now()
);
alter table disruption.forecast_validation enable row level security;
create index disruption_validation_forecast on disruption.forecast_validation(forecast_id);

grant select on all tables in schema disruption to authenticated;
grant insert, update on disruption.ml_demand_forecasts, disruption.demand_anomalies, disruption.competitive_signals to authenticated;
