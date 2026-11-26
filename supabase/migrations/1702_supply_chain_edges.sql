-- Phase 1: Supply Chain Network Graph - Edges table
-- Relationships between nodes: buyer→supplier, tier levels

CREATE TABLE supply_chain.edges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  buyer_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  relationship_type text NOT NULL DEFAULT 'direct' CHECK (relationship_type IN ('direct', 'backup', 'alternative', 'emergency')),
  dependency_critical boolean DEFAULT false,
  volume_units numeric DEFAULT 0,
  price_per_unit numeric DEFAULT 0,
  agreed_lead_time_days integer DEFAULT 0,
  quality_requirement text,
  contract_start_date date,
  contract_end_date date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'terminated')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(network_id, buyer_node_id, supplier_node_id),
  CONSTRAINT different_nodes CHECK (buyer_node_id != supplier_node_id)
);

CREATE INDEX idx_edges_network ON supply_chain.edges(network_id);
CREATE INDEX idx_edges_buyer_node ON supply_chain.edges(buyer_node_id);
CREATE INDEX idx_edges_supplier_node ON supply_chain.edges(supplier_node_id);
CREATE INDEX idx_edges_critical ON supply_chain.edges(dependency_critical);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_edges_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER edges_update_timestamp
BEFORE UPDATE ON supply_chain.edges
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_edges_timestamp();
