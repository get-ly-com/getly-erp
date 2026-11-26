-- 1612: Finance Intelligence Module - Phase 3 (Industry Operating Systems)
-- Vertical-specific financial modules for all 1,350 trades

-- ============================================================================
-- PHASE 3: INDUSTRY OPERATING SYSTEMS
-- ============================================================================

-- Industry financial configuration (customizations per trade)
create table if not exists finance.industry_configs (
  id uuid primary key default gen_random_uuid(),
  industry_id uuid not null references industries(id) on delete cascade,
  country_code text,
  config_type text, -- 'restaurant', 'manufacturing', 'healthcare', 'retail'
  kpis_tracked jsonb, -- [{kpi_name: "daily_covers", unit: "count"}, ...]
  financial_metrics jsonb, -- [{metric: "food_cost_percent", target: 0.30}]
  automation_rules jsonb,
  created_at timestamptz default now()
);
alter table finance.industry_configs enable row level security;
create index idx_industry_configs_industry on finance.industry_configs(industry_id);

-- Restaurant-specific: location P&L, labor scheduling
create table if not exists finance.restaurant_locations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  location_id uuid,
  location_name text,
  revenue_today numeric,
  revenue_mtd numeric,
  labor_cost_percent numeric,
  food_cost_percent numeric,
  cogs numeric,
  covers_today integer,
  average_check numeric,
  created_at timestamptz default now()
);
alter table finance.restaurant_locations enable row level security;
create index idx_restaurant_locations_tenant on finance.restaurant_locations(tenant_id);

-- Manufacturing-specific: supply chain financing, margin by product
create table if not exists finance.manufacturing_products (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  product_id uuid,
  product_name text,
  raw_material_cost numeric,
  labor_cost_per_unit numeric,
  margin_percent numeric,
  inventory_value numeric,
  inventory_days numeric,
  supplier_lead_time_days integer,
  supply_chain_financing_available numeric,
  created_at timestamptz default now()
);
alter table finance.manufacturing_products enable row level security;
create index idx_manufacturing_tenant on finance.manufacturing_products(tenant_id);

-- Healthcare-specific: revenue cycle, insurance claims
create table if not exists finance.healthcare_revenue_cycle (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  claim_id uuid,
  patient_id uuid,
  claim_amount numeric,
  insurance_carrier text,
  claim_status text, -- 'submitted', 'pending', 'approved', 'denied'
  days_outstanding integer,
  denial_reason text,
  resubmission_flag boolean,
  estimated_net_revenue numeric,
  created_at timestamptz default now()
);
alter table finance.healthcare_revenue_cycle enable row level security;
create index idx_healthcare_tenant on finance.healthcare_revenue_cycle(tenant_id);

-- Retail-specific: inventory-linked financing, dynamic pricing, promo ROI
create table if not exists finance.retail_inventory_financing (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  sku_id uuid,
  sku_name text,
  inventory_value numeric,
  inventory_days numeric,
  sell_through_rate numeric,
  financing_available numeric, -- amount that can be financed
  financing_cost_percent numeric,
  recommended_action text, -- 'finance_to_clear', 'discount', 'hold'
  created_at timestamptz default now()
);
alter table finance.retail_inventory_financing enable row level security;
create index idx_retail_inventory_tenant on finance.retail_inventory_financing(tenant_id);

-- Promo ROI tracking (all industries)
create table if not exists finance.promo_roi_analysis (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  promo_id uuid,
  promo_name text,
  discount_percent numeric,
  incremental_revenue numeric,
  incremental_margin numeric,
  roi_percent numeric,
  created_at timestamptz default now()
);
alter table finance.promo_roi_analysis enable row level security;
create index idx_promo_roi_tenant on finance.promo_roi_analysis(tenant_id);

-- ============================================================================
-- REVENUE LAYER: Subscription & Usage Tracking
-- ============================================================================

-- Finance module subscription tiers
create table if not exists finance.subscription_tiers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  tier_name text check (tier_name in ('core', 'pro', 'enterprise')),
  status text default 'active' check (status in ('active', 'trial', 'inactive')),

  -- Core features (included)
  realtime_cash_enabled boolean,
  benchmarking_enabled boolean,
  auto_month_close_enabled boolean,

  -- Pro features ($299/month)
  wc_optimization_enabled boolean,
  dynamic_pricing_enabled boolean,
  supply_chain_financing_enabled boolean,
  regulatory_automation_enabled boolean,

  -- Enterprise features (custom)
  multi_entity_consolidation_enabled boolean,
  autonomous_agent_enabled boolean,
  marketplace_access_enabled boolean,
  liquidity_access_enabled boolean,
  liquidity_limit numeric, -- max liquidity available

  created_at timestamptz default now()
);
alter table finance.subscription_tiers enable row level security;
create index idx_subscription_tiers_tenant on finance.subscription_tiers(tenant_id);

-- Usage metering for revenue calculation
create table if not exists finance.usage_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  metric_date date,
  supply_chain_financing_volume numeric, -- $ volume discounted
  payment_processing_volume numeric, -- $ volume processed
  wc_financing_volume numeric, -- $ working capital financed
  api_calls integer,
  created_at timestamptz default now()
);
alter table finance.usage_metrics enable row level security;
create index idx_usage_metrics_tenant_date on finance.usage_metrics(tenant_id, metric_date);

-- Revenue recognition (Getly's revenue from finance module)
create table if not exists finance.revenue_recognition (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  revenue_date date,
  revenue_source text, -- 'subscription_core', 'subscription_pro', 'subscription_enterprise', 'scf_fees', 'payment_routing_fees', 'wc_financing_margin'
  revenue_amount numeric,
  created_at timestamptz default now()
);
alter table finance.revenue_recognition enable row level security;
create index idx_revenue_recognition_date on finance.revenue_recognition(revenue_date desc);

-- ============================================================================
-- INTEGRATION: Industry-specific automations
-- ============================================================================

-- Restaurant automation triggers
create table if not exists finance.restaurant_automation_jobs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  location_id uuid,
  job_type text, -- 'daily_location_pnl', 'labor_cost_alert', 'supplier_price_match'
  schedule text, -- cron format: '0 23 * * *' for daily at 11pm
  next_run_at timestamptz,
  last_run_at timestamptz,
  job_status text default 'active' check (job_status in ('active', 'paused', 'failed')),
  created_at timestamptz default now()
);
alter table finance.restaurant_automation_jobs enable row level security;
create index idx_restaurant_jobs_tenant on finance.restaurant_automation_jobs(tenant_id);

-- Manufacturing automation triggers
create table if not exists finance.manufacturing_automation_jobs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  job_type text, -- 'demand_forecast', 'margin_optimization', 'supply_chain_financing_match'
  schedule text, -- cron format
  next_run_at timestamptz,
  last_run_at timestamptz,
  job_status text default 'active' check (job_status in ('active', 'paused', 'failed')),
  created_at timestamptz default now()
);
alter table finance.manufacturing_automation_jobs enable row level security;
create index idx_manufacturing_jobs_tenant on finance.manufacturing_automation_jobs(tenant_id);

-- Healthcare automation triggers
create table if not exists finance.healthcare_automation_jobs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  job_type text, -- 'insurance_claim_follow_up', 'denial_analysis', 'revenue_cycle_acceleration'
  schedule text, -- cron format
  next_run_at timestamptz,
  last_run_at timestamptz,
  job_status text default 'active' check (job_status in ('active', 'paused', 'failed')),
  created_at timestamptz default now()
);
alter table finance.healthcare_automation_jobs enable row level security;
create index idx_healthcare_jobs_tenant on finance.healthcare_automation_jobs(tenant_id);

-- Retail automation triggers
create table if not exists finance.retail_automation_jobs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  job_type text, -- 'inventory_financing_match', 'dynamic_pricing_adjustment', 'promo_roi_analysis'
  schedule text, -- cron format
  next_run_at timestamptz,
  last_run_at timestamptz,
  job_status text default 'active' check (job_status in ('active', 'paused', 'failed')),
  created_at timestamptz default now()
);
alter table finance.retail_automation_jobs enable row level security;
create index idx_retail_jobs_tenant on finance.retail_automation_jobs(tenant_id);

-- ============================================================================
-- MASTER CONFIGURATION
-- ============================================================================

-- Overall finance module configuration per tenant
create table if not exists finance.module_config (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade unique,
  subscription_tier text default 'core' check (subscription_tier in ('core', 'pro', 'enterprise')),

  -- Phase 1 toggles
  realtime_consciousness_enabled boolean default true,
  anomaly_detection_enabled boolean default true,
  peer_benchmarking_enabled boolean default true,
  financial_ai_24_7_enabled boolean default false,

  -- Phase 2 toggles
  autonomous_agent_enabled boolean default false,
  wc_optimization_enabled boolean default false,
  supply_chain_marketplace_enabled boolean default false,
  embedded_banking_enabled boolean default false,
  regulatory_automation_enabled boolean default false,

  -- Phase 3 toggles
  industry_operating_system_enabled boolean default false,

  -- AI preferences
  use_haiku_for_decisions boolean default true,
  use_claude_for_deep_analysis boolean default false,
  ai_decision_confidence_threshold numeric default 0.75,
  require_human_approval_above_impact numeric default 50000, -- $50k by default

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table finance.module_config enable row level security;
create index idx_module_config_tenant on finance.module_config(tenant_id);

grant usage on schema finance to anon, authenticated;
grant all on all tables in schema finance to anon, authenticated;
grant all on all functions in schema finance to anon, authenticated;
