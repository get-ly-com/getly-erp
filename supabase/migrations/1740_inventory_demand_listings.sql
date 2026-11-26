-- Phase 8: Supply Chain Optimization Exchange - Inventory Demand Listings
-- Suppliers post inventory needs and demand for materials

CREATE TABLE supply_chain.inventory_demand_listings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Product requirements
  product_name text NOT NULL,
  product_category text,
  sku text,
  quantity_needed numeric NOT NULL CHECK (quantity_needed > 0),
  quantity_unit text DEFAULT 'units',

  -- Budget
  budget_per_unit numeric NOT NULL CHECK (budget_per_unit >= 0),
  currency text DEFAULT 'USD',
  total_budget numeric NOT NULL GENERATED ALWAYS AS (quantity_needed * budget_per_unit) STORED,

  -- Specifications
  specifications text, -- detailed requirements
  acceptable_condition text DEFAULT 'any' CHECK (acceptable_condition IN ('new_only', 'like_new_or_better', 'any')),
  required_dates text, -- e.g., "ASAP", "within 30 days"

  -- Logistics
  preferred_location text,
  acceptable_shipping boolean DEFAULT true,
  acceptable_pickup boolean DEFAULT false,

  -- Status
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'fulfilled', 'cancelled', 'expired')),
  posted_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '90 days'),
  needed_by_date date,

  -- Matching
  priority integer DEFAULT 5 CHECK (priority >= 1 AND priority <= 10), -- 10 = highest
  match_quality_threshold numeric DEFAULT 0.7 CHECK (match_quality_threshold >= 0 AND match_quality_threshold <= 1),

  -- Metadata
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_demand_listings_network ON supply_chain.inventory_demand_listings(network_id);
CREATE INDEX idx_demand_listings_node ON supply_chain.inventory_demand_listings(node_id);
CREATE INDEX idx_demand_listings_tenant ON supply_chain.inventory_demand_listings(tenant_id);
CREATE INDEX idx_demand_listings_status ON supply_chain.inventory_demand_listings(status);
CREATE INDEX idx_demand_listings_posted ON supply_chain.inventory_demand_listings(posted_at DESC);
CREATE INDEX idx_demand_listings_category ON supply_chain.inventory_demand_listings(product_category);
CREATE INDEX idx_demand_listings_expires ON supply_chain.inventory_demand_listings(expires_at);
CREATE INDEX idx_demand_listings_priority ON supply_chain.inventory_demand_listings(priority DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_demand_listings_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER demand_listings_update_timestamp
BEFORE UPDATE ON supply_chain.inventory_demand_listings
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_demand_listings_timestamp();

GRANT SELECT, INSERT, UPDATE ON supply_chain.inventory_demand_listings TO authenticated;
