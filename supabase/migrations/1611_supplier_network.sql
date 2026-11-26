-- Inventory Godmode Phase 2: Autonomous Supplier Network & Replacement
-- Migration 1611: Supplier network, inventory mesh, and auto-replacement
-- Applied: 2026-11-26

CREATE SCHEMA IF NOT EXISTS supplier_network;
GRANT USAGE ON SCHEMA supplier_network TO authenticated;

-- Supplier network registry
CREATE TABLE IF NOT EXISTS supplier_network.suppliers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supplier_name TEXT NOT NULL,
  supplier_code TEXT NOT NULL,
  country TEXT NOT NULL,
  region TEXT,
  distance_km INT,
  reliability_score NUMERIC(3, 2) DEFAULT 0.7,
  avg_lead_time_days INT DEFAULT 7,
  lead_time_variance INT DEFAULT 2,
  quality_score NUMERIC(3, 2) DEFAULT 0.85,
  cost_index NUMERIC(5, 2) DEFAULT 1.0,
  payment_terms TEXT DEFAULT 'Net 30',
  api_connected BOOLEAN DEFAULT FALSE,
  api_endpoint TEXT,
  is_network_member BOOLEAN DEFAULT FALSE,
  status TEXT CHECK (status IN ('active', 'inactive', 'blocked')) DEFAULT 'active',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, supplier_code)
);

-- Supplier inventory visibility
CREATE TABLE IF NOT EXISTS supplier_network.supplier_inventory (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supplier_id UUID NOT NULL REFERENCES supplier_network.suppliers(id) ON DELETE CASCADE,
  sku TEXT NOT NULL,
  quantity_available INT NOT NULL,
  unit_price NUMERIC(12, 4) NOT NULL,
  lead_time_days INT NOT NULL,
  min_order_qty INT DEFAULT 1,
  stock_last_updated TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, supplier_id, sku)
);

-- Multi-warehouse network inventory (inter-business transfers)
CREATE TABLE IF NOT EXISTS supplier_network.network_inventory_mesh (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  source_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sku TEXT NOT NULL,
  quantity INT NOT NULL,
  source_location TEXT,
  target_location TEXT,
  distance_km INT,
  transfer_cost NUMERIC(12, 4),
  expected_arrival_date DATE,
  status TEXT CHECK (status IN ('proposed', 'accepted', 'rejected', 'in_transit', 'delivered', 'cancelled')) DEFAULT 'proposed',
  source_price NUMERIC(12, 4),
  target_selling_price NUMERIC(12, 4),
  getly_commission_percent NUMERIC(5, 2) DEFAULT 1.0,
  getly_commission NUMERIC(12, 2) GENERATED ALWAYS AS (source_price * quantity * getly_commission_percent / 100) STORED,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Automatic replacement offers when stockout detected
CREATE TABLE IF NOT EXISTS supplier_network.replacement_offers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES inventory_godmode.inventory_items(id) ON DELETE CASCADE,
  source_type TEXT CHECK (source_type IN ('supplier', 'network_member')) NOT NULL,
  source_id UUID,
  source_name TEXT NOT NULL,
  sku TEXT NOT NULL,
  quantity INT NOT NULL,
  unit_price NUMERIC(12, 4) NOT NULL,
  lead_time_days INT NOT NULL,
  total_cost NUMERIC(14, 2) GENERATED ALWAYS AS (quantity * unit_price) STORED,
  delivery_location TEXT,
  confidence_score NUMERIC(3, 2),
  status TEXT CHECK (status IN ('offered', 'accepted', 'rejected', 'fulfilled', 'failed')) DEFAULT 'offered',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  accepted_at TIMESTAMP,
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Completed network transactions
CREATE TABLE IF NOT EXISTS supplier_network.network_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  source_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  offer_id UUID REFERENCES supplier_network.replacement_offers(id) ON DELETE SET NULL,
  sku TEXT NOT NULL,
  quantity INT NOT NULL,
  unit_price NUMERIC(12, 4) NOT NULL,
  total_amount NUMERIC(14, 2) NOT NULL,
  getly_commission NUMERIC(12, 2) NOT NULL,
  status TEXT CHECK (status IN ('pending', 'confirmed', 'shipped', 'delivered', 'failed')) DEFAULT 'pending',
  shipped_date TIMESTAMP,
  delivered_date TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE supplier_network.suppliers ENABLE ROW LEVEL SECURITY;
CREATE POLICY suppliers_view ON supplier_network.suppliers FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));
CREATE POLICY suppliers_insert ON supplier_network.suppliers FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));
CREATE POLICY suppliers_update ON supplier_network.suppliers FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));

ALTER TABLE supplier_network.supplier_inventory ENABLE ROW LEVEL SECURITY;
CREATE POLICY supplier_inventory_view ON supplier_network.supplier_inventory FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement', 'inventory')));

ALTER TABLE supplier_network.network_inventory_mesh ENABLE ROW LEVEL SECURITY;
CREATE POLICY network_mesh_view ON supplier_network.network_inventory_mesh FOR SELECT
  USING (source_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));

ALTER TABLE supplier_network.replacement_offers ENABLE ROW LEVEL SECURITY;
CREATE POLICY replacement_offers_view ON supplier_network.replacement_offers FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement', 'inventory')));
CREATE POLICY replacement_offers_insert ON supplier_network.replacement_offers FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));
CREATE POLICY replacement_offers_update ON supplier_network.replacement_offers FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));

ALTER TABLE supplier_network.network_transactions ENABLE ROW LEVEL SECURITY;
CREATE POLICY network_transactions_view ON supplier_network.network_transactions FOR SELECT
  USING (source_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager'))
    OR target_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Indexes
CREATE INDEX idx_suppliers_tenant ON supplier_network.suppliers(tenant_id);
CREATE INDEX idx_suppliers_reliability ON supplier_network.suppliers(reliability_score DESC);
CREATE INDEX idx_supplier_inventory_sku ON supplier_network.supplier_inventory(tenant_id, sku);
CREATE INDEX idx_supplier_inventory_available ON supplier_network.supplier_inventory(quantity_available);
CREATE INDEX idx_network_mesh_status ON supplier_network.network_inventory_mesh(status);
CREATE INDEX idx_replacement_offers_status ON supplier_network.replacement_offers(status);
CREATE INDEX idx_replacement_offers_tenant ON supplier_network.replacement_offers(tenant_id);
CREATE INDEX idx_network_transactions_status ON supplier_network.network_transactions(status);

-- Grants
GRANT SELECT, INSERT, UPDATE ON supplier_network.suppliers TO authenticated;
GRANT SELECT ON supplier_network.supplier_inventory TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supplier_network.network_inventory_mesh TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supplier_network.replacement_offers TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supplier_network.network_transactions TO authenticated;
