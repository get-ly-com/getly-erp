-- Phase 8: Supply Chain Optimization Exchange - Excess Inventory Listings
-- Suppliers post excess inventory for resale on the marketplace

CREATE TABLE supply_chain.excess_inventory_listings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Product details
  product_name text NOT NULL,
  product_category text,
  sku text,
  quantity_available numeric NOT NULL CHECK (quantity_available > 0),
  quantity_unit text DEFAULT 'units',

  -- Pricing
  original_unit_cost numeric NOT NULL CHECK (original_unit_cost >= 0),
  asking_price_per_unit numeric NOT NULL CHECK (asking_price_per_unit >= 0),
  currency text DEFAULT 'USD',
  total_value numeric NOT NULL GENERATED ALWAYS AS (quantity_available * asking_price_per_unit) STORED,

  -- Condition and details
  condition text NOT NULL DEFAULT 'new' CHECK (condition IN ('new', 'like_new', 'excellent', 'good', 'fair')),
  manufacturing_date date,
  expiry_date date,
  batch_lot_number text,
  storage_location text,

  -- Marketplace details
  description text,
  images jsonb DEFAULT '[]'::jsonb, -- array of image URLs
  tags jsonb DEFAULT '[]'::jsonb, -- searchable tags

  -- Logistics
  location_latitude numeric,
  location_longitude numeric,
  available_for_pickup boolean DEFAULT false,
  available_for_shipping boolean DEFAULT true,
  shipping_method text DEFAULT 'standard',

  -- Status
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'sold', 'withdrawn', 'expired')),
  posted_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '90 days'),

  -- Metadata
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_excess_listings_network ON supply_chain.excess_inventory_listings(network_id);
CREATE INDEX idx_excess_listings_node ON supply_chain.excess_inventory_listings(node_id);
CREATE INDEX idx_excess_listings_tenant ON supply_chain.excess_inventory_listings(tenant_id);
CREATE INDEX idx_excess_listings_status ON supply_chain.excess_inventory_listings(status);
CREATE INDEX idx_excess_listings_posted ON supply_chain.excess_inventory_listings(posted_at DESC);
CREATE INDEX idx_excess_listings_category ON supply_chain.excess_inventory_listings(product_category);
CREATE INDEX idx_excess_listings_expires ON supply_chain.excess_inventory_listings(expires_at);

CREATE OR REPLACE FUNCTION supply_chain.update_excess_listings_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER excess_listings_update_timestamp
BEFORE UPDATE ON supply_chain.excess_inventory_listings
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_excess_listings_timestamp();

GRANT SELECT, INSERT, UPDATE ON supply_chain.excess_inventory_listings TO authenticated;
