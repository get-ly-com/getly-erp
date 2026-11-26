-- Phase 1: Supply Chain Network Graph - Networks table
-- Maps of multi-tier suppliers, foundation for all supply chain operations

CREATE SCHEMA IF NOT EXISTS supply_chain;

CREATE TABLE supply_chain.networks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  name text NOT NULL,
  description text,
  product_category text NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'archived')),
  tier_depth integer NOT NULL DEFAULT 3 CHECK (tier_depth > 0 AND tier_depth <= 5),
  total_supplier_count integer DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(tenant_id, buyer_id, name)
);

CREATE INDEX idx_networks_tenant ON supply_chain.networks(tenant_id);
CREATE INDEX idx_networks_buyer ON supply_chain.networks(buyer_id);
CREATE INDEX idx_networks_status ON supply_chain.networks(status);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_networks_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER networks_update_timestamp
BEFORE UPDATE ON supply_chain.networks
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_networks_timestamp();
