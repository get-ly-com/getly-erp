-- Pillar 1: Autonomous Supply Chain Oracle
CREATE TABLE import_supply_chain_demand (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  source text NOT NULL, -- 'email', 'api', 'portal'
  parsed_data jsonb NOT NULL,
  qty numeric NOT NULL,
  sku_id uuid REFERENCES inventory_skus(id),
  delivery_date date NOT NULL,
  priority text DEFAULT 'normal',
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

CREATE TABLE import_supply_chain_suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  country text NOT NULL,
  quality_score numeric DEFAULT 0,
  delivery_score numeric DEFAULT 0,
  financial_health_score numeric DEFAULT 0,
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_supply_chain_rfq (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  demand_id uuid REFERENCES import_supply_chain_demand(id),
  suppliers_to_quote uuid[] NOT NULL,
  deadline timestamp NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_supply_chain_bids (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  rfq_id uuid REFERENCES import_supply_chain_rfq(id),
  supplier_id uuid REFERENCES import_supply_chain_suppliers(id),
  price numeric NOT NULL,
  delivery_days integer NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_supply_chain_po (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  demand_id uuid REFERENCES import_supply_chain_demand(id),
  supplier_id uuid REFERENCES import_supply_chain_suppliers(id),
  qty numeric NOT NULL,
  unit_price numeric NOT NULL,
  total_amount numeric GENERATED ALWAYS AS (qty * unit_price) STORED,
  status text DEFAULT 'pending',
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_supply_chain_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  action text NOT NULL,
  reasoning jsonb NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE INDEX idx_import_supply_chain_demand_tenant ON import_supply_chain_demand(tenant_id);
CREATE INDEX idx_import_supply_chain_suppliers_tenant ON import_supply_chain_suppliers(tenant_id);
CREATE INDEX idx_import_supply_chain_rfq_tenant ON import_supply_chain_rfq(tenant_id);
CREATE INDEX idx_import_supply_chain_bids_tenant ON import_supply_chain_bids(tenant_id);
CREATE INDEX idx_import_supply_chain_po_tenant ON import_supply_chain_po(tenant_id);

-- RLS Policies
ALTER TABLE import_supply_chain_demand ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_rfq ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_bids ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_po ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_supply_chain_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation" ON import_supply_chain_demand
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_supply_chain_suppliers
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_supply_chain_rfq
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_supply_chain_bids
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_supply_chain_po
  FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_supply_chain_audit
  FOR ALL USING (tenant_id = current_tenant_id());
