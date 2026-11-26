-- Manufacturing Grid Godmode: Core Schema (Phases 1-3)
-- Global production network, autonomous routing, capital-free manufacturing
-- Created: 2026-11-26

-- Enable extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgtrgm";

-- ============================================================================
-- PHASE 1-3: Core Manufacturing Grid Tables
-- ============================================================================

-- Makers/Factories in the network
CREATE TABLE IF NOT EXISTS mfg.makers (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  name VARCHAR(255) NOT NULL,
  slug VARCHAR(255) UNIQUE,
  country VARCHAR(2) NOT NULL,
  city VARCHAR(100),
  capacity_units_per_month INT DEFAULT 10000,
  production_lead_time_days INT DEFAULT 14,
  quality_score FLOAT DEFAULT 0.95,
  price_multiplier FLOAT DEFAULT 1.0,
  is_active BOOLEAN DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_makers_tenant ON mfg.makers(tenant_id);
CREATE INDEX idx_makers_country ON mfg.makers(country);
CREATE INDEX idx_makers_quality ON mfg.makers(quality_score DESC);

-- Hyperlocal production hubs (10 → 50 → 150)
CREATE TABLE IF NOT EXISTS mfg.hubs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  name VARCHAR(255) NOT NULL,
  hub_code VARCHAR(10) UNIQUE,
  country VARCHAR(2) NOT NULL,
  region VARCHAR(100),
  hub_tier INT DEFAULT 1, -- Phase: 1=10 hubs, 2=50 hubs, 3=150 hubs
  operator_user_id UUID,
  local_production_capacity INT DEFAULT 5000,
  coordination_fee_pct FLOAT DEFAULT 2.0,
  is_operational BOOLEAN DEFAULT FALSE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_hubs_tenant ON mfg.hubs(tenant_id);
CREATE INDEX idx_hubs_country ON mfg.hubs(country);
CREATE INDEX idx_hubs_tier ON mfg.hubs(hub_tier);

-- Manufacturing orders
CREATE TABLE IF NOT EXISTS mfg.orders (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  order_number VARCHAR(50) UNIQUE,
  buyer_id UUID NOT NULL,
  maker_id UUID REFERENCES mfg.makers(id),
  hub_id UUID REFERENCES mfg.hubs(id),
  product_name VARCHAR(255),
  product_sku VARCHAR(100),
  quantity INT NOT NULL,
  unit_price DECIMAL(15,2),
  total_value DECIMAL(15,2),
  destination_country VARCHAR(2),

  -- Autonomous routing decision
  routed_to VARCHAR(50), -- 'maker_id' or 'hub_id'
  routing_score FLOAT, -- 0-100: cost + speed + quality optimization
  routing_rationale JSONB, -- cost breakdown, lead time, quality factors

  -- Pricing
  base_price DECIMAL(15,2),
  tariff_estimate DECIMAL(15,2),
  logistics_cost DECIMAL(15,2),
  dynamic_price DECIMAL(15,2), -- final price after real-time optimization
  margin_pct FLOAT DEFAULT 3.0,

  -- Status
  status VARCHAR(50) DEFAULT 'quote', -- quote, ordered, production, qa, shipping, delivered
  production_start_date TIMESTAMP,
  est_delivery_date TIMESTAMP,
  actual_delivery_date TIMESTAMP,

  -- Financing
  is_financed BOOLEAN DEFAULT FALSE,
  financing_fee_pct FLOAT DEFAULT 1.5,

  -- Quality & Compliance
  quality_score FLOAT,
  compliance_verified BOOLEAN DEFAULT FALSE,
  digital_passport_id UUID,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_orders_tenant ON mfg.orders(tenant_id);
CREATE INDEX idx_orders_buyer ON mfg.orders(buyer_id);
CREATE INDEX idx_orders_maker ON mfg.orders(maker_id);
CREATE INDEX idx_orders_hub ON mfg.orders(hub_id);
CREATE INDEX idx_orders_status ON mfg.orders(status);
CREATE INDEX idx_orders_created ON mfg.orders(created_at DESC);

-- Suppliers (global supply chain)
CREATE TABLE IF NOT EXISTS mfg.suppliers (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  name VARCHAR(255) NOT NULL,
  country VARCHAR(2) NOT NULL,
  material_category VARCHAR(100),
  lead_time_days INT DEFAULT 7,
  price_per_unit DECIMAL(15,2),
  quality_score FLOAT DEFAULT 0.95,
  reliability_score FLOAT DEFAULT 0.95,
  min_order_qty INT DEFAULT 100,
  is_active BOOLEAN DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_suppliers_tenant ON mfg.suppliers(tenant_id);
CREATE INDEX idx_suppliers_country ON mfg.suppliers(country);
CREATE INDEX idx_suppliers_category ON mfg.suppliers(material_category);

-- Supplier quotes for orders (auto-generated)
CREATE TABLE IF NOT EXISTS mfg.supplier_quotes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  order_id UUID REFERENCES mfg.orders(id),
  supplier_id UUID REFERENCES mfg.suppliers(id),
  quantity_needed INT,
  unit_price DECIMAL(15,2),
  total_cost DECIMAL(15,2),
  lead_time_days INT,
  rank INT, -- 1 = cheapest, 2 = fastest, etc
  is_selected BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_supplier_quotes_order ON mfg.supplier_quotes(order_id);

-- Working capital financing
CREATE TABLE IF NOT EXISTS mfg.financing (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  order_id UUID REFERENCES mfg.orders(id),
  maker_id UUID REFERENCES mfg.makers(id),

  -- Financing flow
  amount DECIMAL(15,2),
  financing_fee DECIMAL(15,2),
  interest_rate FLOAT DEFAULT 0.015, -- 1.5%

  -- Timeline
  advance_payment_date TIMESTAMP,
  production_completion_date TIMESTAMP,
  final_payment_date TIMESTAMP,

  -- Status
  status VARCHAR(50) DEFAULT 'pending', -- pending, approved, funded, completed

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_financing_tenant ON mfg.financing(tenant_id);
CREATE INDEX idx_financing_maker ON mfg.financing(maker_id);

-- Digital passports (product identity & compliance)
CREATE TABLE IF NOT EXISTS mfg.digital_passports (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  order_id UUID REFERENCES mfg.orders(id),
  passport_number VARCHAR(50) UNIQUE,
  product_sku VARCHAR(100),

  -- Supply chain journey
  materials_sourced JSONB DEFAULT '[]',
  production_location VARCHAR(255),
  production_date TIMESTAMP,
  quality_checks JSONB DEFAULT '[]',

  -- Compliance
  destination_country VARCHAR(2),
  tariff_code VARCHAR(20),
  compliance_verified BOOLEAN DEFAULT FALSE,
  compliance_checks JSONB DEFAULT '[]', -- labor, environment, conflict-free, etc

  -- ESG & Impact
  carbon_footprint_kg FLOAT,
  ethical_labor_verified BOOLEAN DEFAULT FALSE,
  conflict_free_materials BOOLEAN DEFAULT FALSE,

  -- Financing capability
  can_be_financed BOOLEAN DEFAULT FALSE,
  insurance_eligible BOOLEAN DEFAULT FALSE,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_passports_tenant ON mfg.digital_passports(tenant_id);
CREATE INDEX idx_passports_order ON mfg.digital_passports(order_id);

-- Pricing intelligence & market data
CREATE TABLE IF NOT EXISTS mfg.market_signals (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  signal_type VARCHAR(50), -- 'tariff_change', 'demand_spike', 'currency_shift', 'competitor_price'
  product_category VARCHAR(100),
  country VARCHAR(2),
  signal_value FLOAT,
  impact_pct FLOAT, -- -15% to +25%
  prediction_days_ahead INT, -- how far ahead was this predicted
  signal_date TIMESTAMP,
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_signals_tenant ON mfg.market_signals(tenant_id);
CREATE INDEX idx_signals_type ON mfg.market_signals(signal_type);

-- Autonomous routing history (ML training data)
CREATE TABLE IF NOT EXISTS mfg.routing_decisions (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  order_id UUID REFERENCES mfg.orders(id),
  routed_to UUID, -- maker_id or hub_id
  routing_type VARCHAR(50), -- 'maker' or 'hub'
  cost_score FLOAT,
  speed_score FLOAT,
  quality_score FLOAT,
  combined_score FLOAT,
  outcome VARCHAR(50), -- 'success', 'delay', 'defect', etc
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_routing_tenant ON mfg.routing_decisions(tenant_id);
CREATE INDEX idx_routing_outcome ON mfg.routing_decisions(outcome);

-- Network performance metrics
CREATE TABLE IF NOT EXISTS mfg.network_metrics (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL,
  metric_date DATE,
  total_orders_count INT,
  total_order_value DECIMAL(15,2),
  avg_routing_quality_score FLOAT,
  avg_production_lead_time INT,
  on_time_delivery_pct FLOAT,
  avg_margin_pct FLOAT,
  total_financing_value DECIMAL(15,2),
  active_makers INT,
  active_hubs INT,
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_metrics_tenant ON mfg.network_metrics(tenant_id);
CREATE INDEX idx_metrics_date ON mfg.network_metrics(metric_date);

-- Grant public read access for real-time dashboards
GRANT SELECT ON mfg.makers TO PUBLIC;
GRANT SELECT ON mfg.hubs TO PUBLIC;
GRANT SELECT ON mfg.orders TO PUBLIC;
GRANT SELECT ON mfg.digital_passports TO PUBLIC;
GRANT SELECT ON mfg.network_metrics TO PUBLIC;
