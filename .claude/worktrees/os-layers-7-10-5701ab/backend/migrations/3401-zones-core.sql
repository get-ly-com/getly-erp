-- Layer 9: Industry Economic Zones - Zone Infrastructure and Collective Operations

CREATE SCHEMA IF NOT EXISTS zones;

-- Economic Zones
CREATE TABLE zones.economic_zones (
  zone_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  industry_id UUID NOT NULL,
  zone_name TEXT NOT NULL,
  zone_description TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  member_count INTEGER DEFAULT 0,
  collective_buying_power NUMERIC(18,8) DEFAULT 0.0,
  avg_margin_improvement_percentage NUMERIC(5,2) DEFAULT 0.0,
  zone_status TEXT NOT NULL CHECK (zone_status IN ('active', 'dissolved')) DEFAULT 'active',
  metadata JSONB DEFAULT '{}'::jsonb,
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, zone_name)
);

-- Zone Members
CREATE TABLE zones.zone_members (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  zone_id UUID NOT NULL REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  company_id UUID NOT NULL,
  joined_at TIMESTAMP NOT NULL DEFAULT now(),
  contribution_ratio NUMERIC(5,4) CHECK (contribution_ratio >= 0 AND contribution_ratio <= 1),
  benefit_ratio NUMERIC(5,4) CHECK (benefit_ratio >= 0 AND benefit_ratio <= 1),
  member_status TEXT NOT NULL CHECK (member_status IN ('active', 'inactive')) DEFAULT 'active',
  total_contributed NUMERIC(18,8) DEFAULT 0.0,
  total_benefits_received NUMERIC(18,8) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(zone_id, company_id)
);

-- Collective Operations
CREATE TABLE zones.collective_operations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  zone_id UUID NOT NULL REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  operation_type TEXT NOT NULL CHECK (operation_type IN ('bulk_purchasing', 'staff_sharing', 'customer_sharing', 'data_sharing', 'research_pooling')),
  operation_status TEXT NOT NULL CHECK (operation_status IN ('proposed', 'active', 'completed')) DEFAULT 'proposed',
  participants JSONB DEFAULT '[]'::jsonb,
  result_metrics JSONB DEFAULT '{}'::jsonb,
  operation_start_date TIMESTAMP,
  operation_end_date TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Supplier Negotiations (Collective)
CREATE TABLE zones.supplier_negotiations_collective (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  zone_id UUID NOT NULL REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  supplier_company_id UUID NOT NULL,
  negotiation_items JSONB NOT NULL DEFAULT '[]'::jsonb,
  collective_volume NUMERIC(18,8) NOT NULL,
  unit_price_original NUMERIC(18,8),
  negotiated_price NUMERIC(18,8) NOT NULL,
  savings_per_member NUMERIC(18,8),
  total_savings NUMERIC(18,8),
  agreement_valid_until TIMESTAMP NOT NULL,
  negotiation_status TEXT DEFAULT 'active',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Margin Improvement Tracking
CREATE TABLE zones.margin_improvement_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  zone_id UUID NOT NULL REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  baseline_margin_percentage NUMERIC(5,2) NOT NULL,
  improved_margin_percentage NUMERIC(5,2) NOT NULL,
  improvement_percentage NUMERIC(5,2) GENERATED ALWAYS AS (improved_margin_percentage - baseline_margin_percentage) STORED,
  measurement_period TEXT NOT NULL,
  confirmed_by INTEGER DEFAULT 0,
  verification_data JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Zone Governance
CREATE TABLE zones.zone_governance (
  zone_id UUID PRIMARY KEY REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  voting_method TEXT NOT NULL CHECK (voting_method IN ('consensus', 'majority', 'weighted')) DEFAULT 'majority',
  decision_log JSONB DEFAULT '[]'::jsonb,
  member_consensus_history JSONB DEFAULT '[]'::jsonb,
  governance_rules JSONB DEFAULT '{}'::jsonb,
  updated_at TIMESTAMP DEFAULT now()
);

-- Zone Performance Metrics
CREATE TABLE zones.zone_performance_metrics (
  zone_id UUID NOT NULL REFERENCES zones.economic_zones(zone_id) ON DELETE CASCADE,
  period TEXT NOT NULL,
  member_count INTEGER,
  total_collective_volume NUMERIC(18,8),
  avg_member_margin_lift NUMERIC(5,2),
  revenue_per_member NUMERIC(18,8),
  efficiency_improvement NUMERIC(5,2),
  cost_savings_total NUMERIC(18,8),
  created_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (zone_id, period)
);

-- Create indexes for performance
CREATE INDEX idx_zones_industry ON zones.economic_zones(industry_id);
CREATE INDEX idx_zones_tenant ON zones.economic_zones(tenant_id);
CREATE INDEX idx_zones_status ON zones.economic_zones(zone_status);
CREATE INDEX idx_zones_created_at ON zones.economic_zones(created_at DESC);

CREATE INDEX idx_zone_members_zone ON zones.zone_members(zone_id);
CREATE INDEX idx_zone_members_company ON zones.zone_members(company_id);
CREATE INDEX idx_zone_members_status ON zones.zone_members(member_status);
CREATE INDEX idx_zone_members_joined ON zones.zone_members(joined_at DESC);

CREATE INDEX idx_collective_ops_zone ON zones.collective_operations(zone_id);
CREATE INDEX idx_collective_ops_type ON zones.collective_operations(operation_type);
CREATE INDEX idx_collective_ops_status ON zones.collective_operations(operation_status);

CREATE INDEX idx_supplier_negotiations_zone ON zones.supplier_negotiations_collective(zone_id);
CREATE INDEX idx_supplier_negotiations_supplier ON zones.supplier_negotiations_collective(supplier_company_id);
CREATE INDEX idx_supplier_negotiations_valid_until ON zones.supplier_negotiations_collective(agreement_valid_until);

CREATE INDEX idx_margin_tracking_zone ON zones.margin_improvement_tracking(zone_id);
CREATE INDEX idx_margin_tracking_period ON zones.margin_improvement_tracking(measurement_period);

CREATE INDEX idx_zone_perf_period ON zones.zone_performance_metrics(period);
CREATE INDEX idx_zone_perf_metrics ON zones.zone_performance_metrics(zone_id, period);

-- Enable RLS
ALTER TABLE zones.economic_zones ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.zone_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.collective_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.supplier_negotiations_collective ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.margin_improvement_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.zone_governance ENABLE ROW LEVEL SECURITY;
ALTER TABLE zones.zone_performance_metrics ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY zones_read_policy ON zones.economic_zones
  FOR SELECT USING (
    tenant_id = current_setting('app.current_tenant_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );

CREATE POLICY zones_write_policy ON zones.economic_zones
  FOR INSERT, UPDATE USING (current_setting('app.user_role') = 'admin');

CREATE POLICY zone_members_policy ON zones.zone_members
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    ) OR company_id = current_setting('app.current_company_id', true)::uuid
  );

CREATE POLICY collective_ops_policy ON zones.collective_operations
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    )
  );

CREATE POLICY supplier_negotiations_policy ON zones.supplier_negotiations_collective
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    )
  );

CREATE POLICY margin_tracking_policy ON zones.margin_improvement_tracking
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    )
  );

CREATE POLICY zone_governance_policy ON zones.zone_governance
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    )
  );

CREATE POLICY zone_perf_policy ON zones.zone_performance_metrics
  FOR SELECT USING (
    zone_id IN (
      SELECT zone_id FROM zones.economic_zones
      WHERE tenant_id = current_setting('app.current_tenant_id', true)::uuid
    )
  );
