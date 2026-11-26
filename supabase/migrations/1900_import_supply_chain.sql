-- Migration 1900: Import Godmode - Pillar 1: Supply Chain Oracle
CREATE TABLE IF NOT EXISTS import_supply_chain_demand (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  source text NOT NULL CHECK (source IN ('email', 'api', 'portal', 'manual')),
  parsed_data jsonb NOT NULL,
  qty numeric NOT NULL CHECK (qty > 0),
  sku_id uuid REFERENCES inventory_skus(id),
  delivery_date date NOT NULL,
  priority text DEFAULT 'normal' CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'completed', 'cancelled')),
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_supply_chain_suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  country text NOT NULL,
  quality_score numeric DEFAULT 0 CHECK (quality_score >= 0 AND quality_score <= 100),
  delivery_score numeric DEFAULT 0 CHECK (delivery_score >= 0 AND delivery_score <= 100),
  financial_health_score numeric DEFAULT 0 CHECK (financial_health_score >= 0 AND financial_health_score <= 100),
  total_spend numeric DEFAULT 0,
  concentration_pct numeric DEFAULT 0,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_supply_chain_rfq (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  demand_id uuid NOT NULL REFERENCES import_supply_chain_demand(id) ON DELETE CASCADE,
  supplier_ids uuid[] NOT NULL,
  deadline timestamp NOT NULL,
  optimization_goal text DEFAULT 'lowest_cost' CHECK (optimization_goal IN ('lowest_cost', 'fastest_delivery', 'lowest_risk', 'balanced')),
  status text DEFAULT 'sent',
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_supply_chain_bids (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  rfq_id uuid NOT NULL REFERENCES import_supply_chain_rfq(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES import_supply_chain_suppliers(id),
  unit_price numeric NOT NULL CHECK (unit_price > 0),
  total_price numeric GENERATED ALWAYS AS ((SELECT qty FROM import_supply_chain_demand d JOIN import_supply_chain_rfq r ON d.id = r.demand_id WHERE r.id = rfq_id) * unit_price) STORED,
  delivery_days integer NOT NULL CHECK (delivery_days > 0),
  status text DEFAULT 'pending',
  created_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_supply_chain_po (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  demand_id uuid NOT NULL REFERENCES import_supply_chain_demand(id),
  supplier_id uuid NOT NULL REFERENCES import_supply_chain_suppliers(id),
  qty numeric NOT NULL CHECK (qty > 0),
  unit_price numeric NOT NULL CHECK (unit_price > 0),
  total_amount numeric GENERATED ALWAYS AS (qty * unit_price) STORED,
  status text DEFAULT 'pending',
  payment_terms text DEFAULT 'net_30',
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_supply_chain_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  reasoning jsonb NOT NULL,
  user_id uuid REFERENCES auth.users(id),
  created_at timestamp DEFAULT now()
);

-- Indexes for performance
CREATE INDEX idx_import_supply_chain_demand_tenant_created
  ON import_supply_chain_demand(tenant_id, created_at DESC);
CREATE INDEX idx_import_supply_chain_demand_status
  ON import_supply_chain_demand(tenant_id, status);
CREATE INDEX idx_import_supply_chain_rfq_demand
  ON import_supply_chain_rfq(demand_id);
CREATE INDEX idx_import_supply_chain_bids_rfq
  ON import_supply_chain_bids(rfq_id);
CREATE INDEX idx_import_supply_chain_po_supplier
  ON import_supply_chain_po(tenant_id, supplier_id);

-- RLS Policies
ALTER TABLE import_supply_chain_demand ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_rfq ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_bids ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_po ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_demand" ON import_supply_chain_demand
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation_suppliers" ON import_supply_chain_suppliers
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation_rfq" ON import_supply_chain_rfq
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation_bids" ON import_supply_chain_bids
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation_po" ON import_supply_chain_po
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation_audit" ON import_supply_chain_audit
  FOR ALL USING (tenant_id = current_tenant_id());
