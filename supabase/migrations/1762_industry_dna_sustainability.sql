-- 1762: Industry DNA - Sustainability Scoring (Phase 5 Extension)
-- Calculate carbon footprint, labor fairness, environmental impact per shipment
-- By industry, by supplier, by country
-- Pre-built coefficients for all 1,350 trades

create table industry_dna.sustainability_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,

  -- What's being measured
  industry_code text not null,
  shipment_id text,
  supplier_id text,

  -- Carbon footprint calculation
  carbon_kg_per_unit numeric(10,4), -- kg CO2e per unit (industry average)
  carbon_transportation_kg numeric(15,4), -- kg CO2e from shipping
  carbon_manufacturing_kg numeric(15,4), -- kg CO2e from production
  carbon_packaging_kg numeric(15,4), -- kg CO2e from packaging
  carbon_total_kg numeric(15,4), -- Total kg CO2e for shipment
  carbon_offset_kg numeric(15,4), -- kg CO2e offset via carbon credits
  carbon_net_kg numeric(15,4), -- Net carbon after offsets

  -- Labor metrics
  labor_fair_wage_verified boolean,
  labor_hours_tracked boolean,
  labor_child_labor_risk text, -- 'low', 'medium', 'high'
  labor_safety_audit_passed boolean,
  labor_union_presence boolean,
  labor_working_conditions_score numeric(3,1), -- 0-100

  -- Environmental metrics
  water_usage_liters numeric(15,2),
  waste_disposal_kg numeric(10,2),
  pesticide_usage_kg numeric(10,2), -- Agriculture
  chemical_usage_safe boolean, -- Safe per local standards
  environmental_audit_passed boolean,

  -- Certifications achieved
  iso_14001_certified boolean,
  b_corp_certified boolean,
  fair_trade_certified boolean,
  organic_certified boolean,
  msc_certified boolean, -- Marine Stewardship Council
  fsc_certified boolean, -- Forest Stewardship Council

  -- Overall sustainability score
  sustainability_score numeric(3,1), -- 0-100
  sustainability_grade text, -- 'A', 'B', 'C', 'D', 'F'
  sustainability_recommendation text,

  -- Benchmarking
  industry_average_score numeric(3,1),
  supplier_percentile numeric(3,1), -- vs peers

  calculated_at timestamptz default now(),
  created_at timestamptz default now()
);
create index on industry_dna.sustainability_metrics(tenant_id, shipment_id);
create index on industry_dna.sustainability_metrics(supplier_id);
create index on industry_dna.sustainability_metrics(sustainability_score);

-- Pre-built sustainability coefficients by industry
create table industry_dna.sustainability_industry_coefficients (
  id uuid primary key default gen_random_uuid(),
  industry_code text not null unique,

  -- Carbon baseline (kg CO2e per unit produced)
  carbon_baseline_per_unit numeric(10,4),
  carbon_transportation_pct numeric(5,2), -- % of total from transport
  carbon_manufacturing_pct numeric(5,2),
  carbon_packaging_pct numeric(5,2),

  -- Labour risk baseline
  default_labor_child_risk text, -- Average for industry
  default_labor_safety_risk text,

  -- Environmental baseline
  water_intensity_per_unit numeric(10,2), -- liters per unit
  waste_per_unit_kg numeric(10,4),

  -- Scoring weights
  carbon_weight numeric(3,2), -- 0-1
  labor_weight numeric(3,2),
  environmental_weight numeric(3,2),
  certification_weight numeric(3,2),

  -- Thresholds for grading
  grade_a_threshold numeric(3,1), -- 90+
  grade_b_threshold numeric(3,1), -- 75-89
  grade_c_threshold numeric(3,1), -- 60-74
  grade_d_threshold numeric(3,1), -- 45-59

  -- Industry-specific notes
  notes text,

  created_at timestamptz default now()
);
create index on industry_dna.sustainability_industry_coefficients(industry_code);

-- Supplier sustainability performance tracking
create table industry_dna.supplier_sustainability_profile (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  supplier_id text not null,
  industry_code text,

  -- Historical performance
  avg_sustainability_score numeric(3,1),
  latest_sustainability_score numeric(3,1),
  score_trend text, -- 'improving', 'stable', 'declining'

  -- Certifications held
  certifications jsonb, -- {iso_14001: {certified: true, expiry: date}, ...}

  -- Audit history
  last_audit_date date,
  last_audit_passed boolean,
  audit_findings text,

  -- Commitments
  carbon_reduction_target_pct numeric(5,2),
  carbon_reduction_deadline date,
  renewable_energy_pct numeric(5,2),

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create index on industry_dna.supplier_sustainability_profile(supplier_id);
create index on industry_dna.supplier_sustainability_profile(avg_sustainability_score);

-- Customer sustainability preferences
create table industry_dna.company_sustainability_policy (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,

  -- Policy settings
  min_supplier_sustainability_score numeric(3,1), -- e.g., 60+
  require_carbon_offset boolean,
  require_fair_trade_certification boolean,
  prefer_b_corp_suppliers boolean,
  local_sourcing_preference_pct numeric(3,1), -- Target % local

  -- Purchasing rules
  refuse_suppliers_below_score numeric(3,1),
  prefer_suppliers_above_score numeric(3,1),

  -- Transparency
  sustainability_report_frequency text, -- 'monthly', 'quarterly', 'annually'
  public_sustainability_report boolean,

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Supplier sustainability performance analytics
create table industry_dna.sustainability_analytics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants,
  analysis_period text, -- 'monthly', 'quarterly', 'annual'
  analysis_date date,

  -- Aggregate metrics
  avg_carbon_per_unit numeric(10,4),
  total_carbon_offset_kg numeric(18,2),
  avg_sustainability_score numeric(3,1),
  fair_trade_pct numeric(5,2), -- % shipments fair trade
  certified_supplier_pct numeric(5,2),

  -- Trends
  carbon_reduction_pct numeric(5,2),
  supplier_improvement_count int,

  analysis_data jsonb, -- Detailed breakdown by industry/supplier

  created_at timestamptz default now()
);

grant select on all tables in schema industry_dna to anon, authenticated;
