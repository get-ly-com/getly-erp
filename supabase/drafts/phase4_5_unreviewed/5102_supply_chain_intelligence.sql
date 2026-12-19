-- 5102: Market Intelligence Engine - Supply Chain Intelligence
-- Lead times, disruptions, costs, and logistics optimization

-- Supplier lead times
CREATE TABLE market_intelligence.supplier_lead_times (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  supplier_id uuid,
  supplier_name text,
  origin_country text,
  destination_country text,
  product_category text,
  avg_lead_days integer,
  min_lead_days integer,
  max_lead_days integer,
  reliability_score numeric CHECK (reliability_score >= 0 AND reliability_score <= 100),
  on_time_percent numeric,
  measurement_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, supplier_id, product_category, measurement_date)
);

-- Supply chain disruptions
CREATE TABLE market_intelligence.supply_disruptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  disruption_type text CHECK (disruption_type IN ('port_closure', 'labor_strike', 'natural_disaster', 'regulatory', 'supplier_failure', 'shipping_delay', 'tariff', 'other')),
  location text,
  affected_routes jsonb, -- ["route_1", "route_2", ...]
  affected_suppliers jsonb, -- [{"supplier_id": "...", "impact": "high"}]
  impact_level text CHECK (impact_level IN ('critical', 'high', 'medium', 'low')),
  estimated_duration_days integer,
  start_date date,
  end_date date,
  mitigation_actions text,
  disruption_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Material costs tracking
CREATE TABLE market_intelligence.material_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  material_code text,
  material_name text,
  unit_cost numeric,
  currency text DEFAULT 'USD',
  cost_per_unit_weight numeric,
  supplier_count integer,
  price_volatility numeric CHECK (price_volatility >= 0 AND price_volatility <= 100),
  year_over_year_change numeric,
  cost_index numeric,
  measurement_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, material_code, measurement_date)
);

-- Logistics and shipping costs
CREATE TABLE market_intelligence.logistics_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  route_code text,
  origin_port text,
  destination_port text,
  shipping_method text CHECK (shipping_method IN ('fcl', 'lcl', 'air', 'truck', 'rail', 'multimodal')),
  base_cost numeric,
  fuel_surcharge numeric,
  currency_adjustment numeric,
  total_cost numeric,
  weight_per_teu numeric,
  currency text DEFAULT 'USD',
  transit_days integer,
  reliability_score numeric,
  rate_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, route_code, shipping_method, rate_date)
);

-- Supplier performance metrics
CREATE TABLE market_intelligence.supplier_performance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  supplier_id uuid,
  supplier_name text,
  on_time_delivery_percent numeric,
  quality_score numeric CHECK (quality_score >= 0 AND quality_score <= 100),
  defect_rate numeric,
  response_time_hours numeric,
  communication_rating numeric CHECK (communication_rating >= 0 AND communication_rating <= 5),
  financial_stability_score numeric,
  innovation_score numeric,
  sustainability_score numeric,
  measurement_period text, -- 'monthly', 'quarterly', 'annual'
  measurement_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, supplier_id, measurement_date)
);

-- Inventory in transit
CREATE TABLE market_intelligence.inventory_in_transit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  shipment_id text,
  origin_location text,
  destination_location text,
  product_code text,
  quantity integer,
  estimated_arrival date,
  current_status text CHECK (current_status IN ('departed', 'in_transit', 'delayed', 'at_port', 'customs', 'in_distribution', 'delivered')),
  shipping_cost numeric,
  insurance_value numeric,
  status_date date,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

-- Supply chain risk assessment
CREATE TABLE market_intelligence.supply_chain_risks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  risk_type text CHECK (risk_type IN ('supplier', 'geographic', 'product', 'demand', 'regulatory', 'natural')),
  affected_suppliers jsonb,
  affected_products jsonb,
  risk_score numeric CHECK (risk_score >= 0 AND risk_score <= 100),
  risk_level text CHECK (risk_level IN ('critical', 'high', 'medium', 'low')),
  probability_percent numeric,
  impact_description text,
  mitigation_strategy text,
  contingency_plan text,
  assessment_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Commodity price index
CREATE TABLE market_intelligence.commodity_prices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  commodity_code text,
  commodity_name text,
  price numeric,
  currency text DEFAULT 'USD',
  unit_measure text, -- 'per_ton', 'per_barrel', 'per_oz'
  price_index numeric,
  ytd_change_percent numeric,
  one_year_change_percent numeric,
  price_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, commodity_code, price_date)
);

-- Indexes
CREATE INDEX idx_lead_times_supplier ON market_intelligence.supplier_lead_times(supplier_name);
CREATE INDEX idx_disruptions_impact ON market_intelligence.supply_disruptions(impact_level);
CREATE INDEX idx_material_costs_date ON market_intelligence.material_costs(measurement_date DESC);
CREATE INDEX idx_logistics_route ON market_intelligence.logistics_costs(route_code);
CREATE INDEX idx_supplier_perf_score ON market_intelligence.supplier_performance(quality_score DESC);
CREATE INDEX idx_inventory_transit_status ON market_intelligence.inventory_in_transit(current_status);
CREATE INDEX idx_supply_risks_level ON market_intelligence.supply_chain_risks(risk_level);
CREATE INDEX idx_commodity_prices_date ON market_intelligence.commodity_prices(price_date DESC);

-- RLS policies
ALTER TABLE market_intelligence.supplier_lead_times ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.supply_disruptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.material_costs ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.logistics_costs ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.supplier_performance ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.inventory_in_transit ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.supply_chain_risks ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.commodity_prices ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_lead_times" ON market_intelligence.supplier_lead_times FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_disruptions" ON market_intelligence.supply_disruptions FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_material_costs" ON market_intelligence.material_costs FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_logistics" ON market_intelligence.logistics_costs FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_supplier_perf" ON market_intelligence.supplier_performance FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_in_transit" ON market_intelligence.inventory_in_transit FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_risks" ON market_intelligence.supply_chain_risks FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_commodities" ON market_intelligence.commodity_prices FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.supplier_lead_times TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.supply_disruptions TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.material_costs TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.logistics_costs TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.supplier_performance TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.inventory_in_transit TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.supply_chain_risks TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.commodity_prices TO authenticated;
