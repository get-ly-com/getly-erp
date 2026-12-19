-- 4800: Supplier Master Data & Network
-- Core supplier information, pricing, and performance

CREATE TABLE core_automation.suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  supplier_name text NOT NULL,
  supplier_code text NOT NULL,
  description text,

  -- Contact & location
  email text,
  phone text,
  api_endpoint text, -- For real-time inventory/pricing calls
  api_key_encrypted text, -- Encrypted supplier API key

  -- Operational details
  fulfillment_sla_hours integer DEFAULT 24, -- Hours to fulfill typical order
  min_order_value numeric(18, 2) DEFAULT 0,
  max_order_value numeric(18, 2),

  -- Capabilities
  can_split_orders boolean DEFAULT false,
  can_expedite boolean DEFAULT false,
  can_backorder boolean DEFAULT false,

  -- Status
  is_active boolean DEFAULT true,
  is_primary boolean DEFAULT false, -- Primary supplier for quick matching
  is_trusted boolean DEFAULT false, -- Fully trusted for auto-ordering

  -- Performance baseline
  avg_fulfillment_hours numeric(10, 2),
  avg_quality_score numeric(5, 2), -- 0-5 stars
  reliability_score numeric(5, 2) DEFAULT 0, -- 0-100

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT valid_quality CHECK (avg_quality_score >= 0 AND avg_quality_score <= 5),
  CONSTRAINT valid_reliability CHECK (reliability_score >= 0 AND reliability_score <= 100),
  UNIQUE (tenant_id, supplier_code)
);

CREATE INDEX idx_suppliers_tenant ON core_automation.suppliers(tenant_id, is_active);
CREATE INDEX idx_suppliers_primary ON core_automation.suppliers(tenant_id) WHERE is_primary;
CREATE INDEX idx_suppliers_trusted ON core_automation.suppliers(tenant_id) WHERE is_trusted;

-- Supplier inventory: real-time SKU availability
CREATE TABLE core_automation.supplier_inventory (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,
  product_name text,
  quantity_available integer NOT NULL DEFAULT 0,
  quantity_reserved integer NOT NULL DEFAULT 0,
  quantity_net integer GENERATED ALWAYS AS (quantity_available - quantity_reserved) STORED,

  reorder_level integer DEFAULT 10,
  lead_time_days integer DEFAULT 7,

  last_updated timestamptz DEFAULT now(),

  UNIQUE (supplier_id, sku)
);

CREATE INDEX idx_supplier_inventory_sku ON core_automation.supplier_inventory(supplier_id, sku);
CREATE INDEX idx_supplier_inventory_available ON core_automation.supplier_inventory(supplier_id) WHERE quantity_net > 0;

-- Supplier pricing: cost per SKU with volume discounts
CREATE TABLE core_automation.supplier_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,
  base_cost numeric(18, 4) NOT NULL,
  currency text DEFAULT 'USD',

  -- Volume discounts
  volume_1_qty integer DEFAULT 1,
  volume_1_cost numeric(18, 4),

  volume_2_qty integer,
  volume_2_cost numeric(18, 4),

  volume_3_qty integer,
  volume_3_cost numeric(18, 4),

  effective_from timestamptz DEFAULT now(),
  effective_to timestamptz,

  CONSTRAINT valid_costs CHECK (base_cost > 0),
  UNIQUE (supplier_id, sku, effective_from)
);

CREATE INDEX idx_supplier_pricing_sku ON core_automation.supplier_pricing(supplier_id, sku);
CREATE INDEX idx_supplier_pricing_effective ON core_automation.supplier_pricing(supplier_id)
  WHERE effective_to IS NULL OR effective_to > now();

-- Supplier performance: fulfillment, quality, reliability
CREATE TABLE core_automation.supplier_performance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  -- Fulfillment metrics
  total_orders integer DEFAULT 0,
  on_time_orders integer DEFAULT 0,
  on_time_rate numeric(5, 2) DEFAULT 0, -- 0-100
  avg_fulfillment_hours numeric(10, 2) DEFAULT 0,

  -- Quality metrics
  defect_rate numeric(5, 2) DEFAULT 0, -- 0-100 (% defective)
  return_rate numeric(5, 2) DEFAULT 0, -- 0-100 (% returned)
  avg_quality_rating numeric(5, 2) DEFAULT 5, -- 1-5 stars

  -- Financial metrics
  total_cost numeric(18, 2) DEFAULT 0,
  total_disputes integer DEFAULT 0,

  calculated_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  UNIQUE (supplier_id)
);

CREATE INDEX idx_supplier_performance_quality ON core_automation.supplier_performance(supplier_id);

-- RLS
ALTER TABLE core_automation.suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.supplier_inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.supplier_pricing ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.supplier_performance ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Suppliers: member read/write" ON core_automation.suppliers
  FOR ALL USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Supplier inventory: service key read/write" ON core_automation.supplier_inventory
  FOR ALL USING (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member((SELECT tenant_id FROM core_automation.suppliers WHERE id = supplier_id))
  );

CREATE POLICY "Supplier pricing: member read" ON core_automation.supplier_pricing
  FOR SELECT USING (
    accounting.user_is_member((SELECT tenant_id FROM core_automation.suppliers WHERE id = supplier_id))
  );

CREATE POLICY "Supplier performance: member read" ON core_automation.supplier_performance
  FOR SELECT USING (
    accounting.user_is_member((SELECT tenant_id FROM core_automation.suppliers WHERE id = supplier_id))
  );

GRANT SELECT ON core_automation.suppliers TO authenticated;
GRANT SELECT ON core_automation.supplier_inventory TO authenticated;
GRANT SELECT ON core_automation.supplier_pricing TO authenticated;
GRANT SELECT ON core_automation.supplier_performance TO authenticated;

COMMENT ON TABLE core_automation.suppliers IS 'Master supplier registry with operational capabilities, SLAs, and trustworthiness flags.';
COMMENT ON TABLE core_automation.supplier_inventory IS 'Real-time SKU availability from each supplier. Updated via API sync.';
COMMENT ON TABLE core_automation.supplier_pricing IS 'Cost basis for each SKU from each supplier, with volume discounts.';
COMMENT ON TABLE core_automation.supplier_performance IS 'Quality, fulfillment, and reliability metrics for supplier scoring.';
