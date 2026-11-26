-- Phase 1: Supply Chain Network Graph - Nodes table
-- Individual companies/suppliers in a supply chain

CREATE TABLE supply_chain.nodes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  tier_level integer NOT NULL CHECK (tier_level > 0 AND tier_level <= 5),
  role text NOT NULL DEFAULT 'supplier' CHECK (role IN ('buyer', 'supplier', 'manufacturer', 'distributor', 'logistics')),
  capacity_units numeric DEFAULT 0,
  quality_score numeric DEFAULT 0 CHECK (quality_score >= 0 AND quality_score <= 100),
  reliability_score numeric DEFAULT 0 CHECK (reliability_score >= 0 AND reliability_score <= 100),
  cost_index numeric DEFAULT 100,
  lead_time_days integer DEFAULT 0,
  country_code text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'suspended')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(network_id, supplier_id)
);

CREATE INDEX idx_nodes_network ON supply_chain.nodes(network_id);
CREATE INDEX idx_nodes_supplier ON supply_chain.nodes(supplier_id);
CREATE INDEX idx_nodes_tier ON supply_chain.nodes(tier_level);
CREATE INDEX idx_nodes_status ON supply_chain.nodes(status);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_nodes_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER nodes_update_timestamp
BEFORE UPDATE ON supply_chain.nodes
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_nodes_timestamp();
