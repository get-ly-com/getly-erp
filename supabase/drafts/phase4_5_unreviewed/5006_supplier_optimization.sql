-- 5006: Multi-Supplier Optimization & Load Balancing
-- Optimize across multiple suppliers for cost, risk, and delivery

CREATE TABLE core_automation.supplier_optimization_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  rule_name text NOT NULL,
  rule_type text NOT NULL, -- 'load_balancing', 'cost_optimization', 'risk_mitigation', 'capacity_planning'

  -- When to apply
  applies_to_product_categories text[] DEFAULT ARRAY[]::text[],
  applies_to_order_values jsonb, -- {"min": 100, "max": 50000}

  -- Optimization parameters
  optimization_params jsonb NOT NULL,

  -- Priority and weighting
  priority integer DEFAULT 1,
  is_active boolean DEFAULT true,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_optimization_rules_tenant ON core_automation.supplier_optimization_rules(tenant_id, is_active);

-- Supplier load balancing configuration
CREATE TABLE core_automation.supplier_load_balancing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  product_category text NOT NULL,

  -- Preferred supplier allocation
  primary_supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id),
  primary_allocation_pct numeric(5, 2) NOT NULL, -- e.g., 60.00

  secondary_supplier_id uuid REFERENCES core_automation.suppliers(id),
  secondary_allocation_pct numeric(5, 2), -- e.g., 30.00

  tertiary_supplier_id uuid REFERENCES core_automation.suppliers(id),
  tertiary_allocation_pct numeric(5, 2), -- e.g., 10.00

  -- Trigger for rebalancing
  rebalance_trigger_capacity_pct numeric(5, 2) DEFAULT 85, -- Trigger at 85% capacity

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT valid_allocations CHECK (
    primary_allocation_pct + COALESCE(secondary_allocation_pct, 0) +
    COALESCE(tertiary_allocation_pct, 0) = 100
  )
);

CREATE INDEX idx_load_balancing_category ON core_automation.supplier_load_balancing(tenant_id, product_category);

-- Multi-supplier order split tracking
CREATE TABLE core_automation.order_splits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  parent_order_id uuid NOT NULL, -- Could be from different system

  -- Split details
  split_number integer,
  split_reason text, -- 'load_balancing', 'cost_optimization', 'risk_mitigation', 'stock_shortage'

  total_items integer,
  items_allocated integer,

  status text DEFAULT 'created', -- created, allocated, submitted, fulfilled

  created_at timestamptz DEFAULT now(),
  completed_at timestamptz,

  UNIQUE (tenant_id, parent_order_id, split_number)
);

CREATE INDEX idx_order_splits_parent ON core_automation.order_splits(parent_order_id);

-- Split allocation to suppliers
CREATE TABLE core_automation.split_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  split_id uuid NOT NULL REFERENCES core_automation.order_splits(id) ON DELETE CASCADE,

  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id),

  items_allocated integer,
  estimated_cost numeric(18, 2),

  po_id uuid REFERENCES core_automation.purchase_orders(id),

  status text DEFAULT 'allocated', -- allocated, submitted, fulfilled

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_split_allocations_split ON core_automation.split_allocations(split_id);

-- Supplier capacity tracking
CREATE TABLE core_automation.supplier_capacity_tracking (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  product_category text NOT NULL,

  -- Capacity metrics
  monthly_capacity_units integer, -- Total units supplier can produce per month
  current_committed_units integer DEFAULT 0, -- Already ordered
  available_capacity_units integer GENERATED ALWAYS AS
    (monthly_capacity_units - current_committed_units) STORED,

  capacity_utilization_pct numeric(5, 2) GENERATED ALWAYS AS
    (CASE WHEN monthly_capacity_units = 0 THEN 0
     ELSE (current_committed_units::numeric / monthly_capacity_units * 100) END) STORED,

  -- Alerts
  alert_threshold_pct numeric(5, 2) DEFAULT 80,
  capacity_alert_active boolean DEFAULT false,

  measurement_period date DEFAULT CURRENT_DATE,
  updated_at timestamptz DEFAULT now(),

  UNIQUE (supplier_id, product_category, measurement_period)
);

CREATE INDEX idx_capacity_tracking_supplier ON core_automation.supplier_capacity_tracking(supplier_id, measurement_period DESC);

-- Cost optimization history
CREATE TABLE core_automation.cost_optimization_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  analysis_date date DEFAULT CURRENT_DATE,

  -- Scenario comparison
  scenario_type text, -- 'single_supplier', 'dual_supplier', 'multi_supplier'

  -- Costs and benefits
  total_cost numeric(18, 2),
  total_lead_time_days integer,
  risk_score numeric(5, 2), -- 0-100

  recommendation text,
  recommendation_savings numeric(18, 2),
  recommendation_risk_reduction numeric(5, 2), -- percentage points

  analysis_parameters jsonb,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_cost_analysis_tenant ON core_automation.cost_optimization_analysis(tenant_id, analysis_date DESC);

-- Supplier performance scoring engine
CREATE TABLE core_automation.supplier_scorecards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  scorecard_date date DEFAULT CURRENT_DATE,

  -- Component scores (0-100)
  quality_score numeric(5, 2),
  reliability_score numeric(5, 2),
  cost_competitiveness_score numeric(5, 2),
  responsiveness_score numeric(5, 2),
  sustainability_score numeric(5, 2),
  innovation_score numeric(5, 2),

  -- Overall score
  overall_score numeric(5, 2) GENERATED ALWAYS AS
    ((quality_score + reliability_score + cost_competitiveness_score +
      responsiveness_score + sustainability_score + innovation_score) / 6) STORED,

  -- Rating
  rating text GENERATED ALWAYS AS
    (CASE
      WHEN overall_score >= 90 THEN 'A+ (Exceptional)'
      WHEN overall_score >= 80 THEN 'A (Excellent)'
      WHEN overall_score >= 70 THEN 'B (Good)'
      WHEN overall_score >= 60 THEN 'C (Acceptable)'
      ELSE 'D (Poor)'
    END) STORED,

  scorecard_notes text,

  created_at timestamptz DEFAULT now(),

  CONSTRAINT valid_scores CHECK (quality_score >= 0 AND quality_score <= 100)
);

CREATE INDEX idx_scorecards_supplier ON core_automation.supplier_scorecards(supplier_id, scorecard_date DESC);

-- Supplier scoreboard metrics (supporting detail)
CREATE TABLE core_automation.scorecard_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  scorecard_id uuid NOT NULL REFERENCES core_automation.supplier_scorecards(id) ON DELETE CASCADE,

  metric_name text NOT NULL,
  metric_category text, -- 'quality', 'reliability', 'cost', etc.

  actual_value numeric,
  target_value numeric,
  performance_vs_target numeric, -- percentage

  weight numeric(5, 2) DEFAULT 1.0, -- For weighted scoring

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_metrics_scorecard ON core_automation.scorecard_metrics(scorecard_id);

-- Risk assessment for suppliers
CREATE TABLE core_automation.supplier_risk_assessment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  assessment_date date DEFAULT CURRENT_DATE,

  -- Risk factors
  financial_risk_score numeric(5, 2), -- 0-100
  geopolitical_risk_score numeric(5, 2),
  operational_risk_score numeric(5, 2),
  reputational_risk_score numeric(5, 2),

  -- Overall risk
  overall_risk_score numeric(5, 2) GENERATED ALWAYS AS
    ((financial_risk_score + geopolitical_risk_score + operational_risk_score +
      reputational_risk_score) / 4) STORED,

  risk_level text GENERATED ALWAYS AS
    (CASE
      WHEN overall_risk_score >= 70 THEN 'Critical'
      WHEN overall_risk_score >= 50 THEN 'High'
      WHEN overall_risk_score >= 30 THEN 'Medium'
      ELSE 'Low'
    END) STORED,

  -- Risk mitigation
  mitigation_strategy text,

  created_at timestamptz DEFAULT now(),

  CONSTRAINT valid_risk_scores CHECK (overall_risk_score >= 0 AND overall_risk_score <= 100)
);

CREATE INDEX idx_risk_assessment_supplier ON core_automation.supplier_risk_assessment(supplier_id, assessment_date DESC);

-- Contract/Agreement management
CREATE TABLE core_automation.supplier_contracts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  contract_type text NOT NULL, -- 'msa', 'pricing_agreement', 'sla', 'nda'

  contract_name text NOT NULL,

  -- Dates
  effective_from date NOT NULL,
  effective_to date,

  -- Terms
  contract_terms jsonb NOT NULL,

  -- Renewal
  auto_renew boolean DEFAULT true,
  renewal_notice_days integer DEFAULT 30,

  -- Signing
  signed_by_us text,
  signed_by_supplier text,
  signed_date date,

  attachment_url text,

  status text DEFAULT 'active', -- draft, active, expired, terminated

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_supplier_contracts_supplier ON core_automation.supplier_contracts(supplier_id, status);
CREATE INDEX idx_supplier_contracts_expiring ON core_automation.supplier_contracts(supplier_id)
  WHERE effective_to IS NOT NULL AND effective_to > CURRENT_DATE AND status = 'active';
