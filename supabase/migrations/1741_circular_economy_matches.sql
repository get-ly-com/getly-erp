-- Phase 8: Supply Chain Optimization Exchange - AI-Matched Pairs
-- Tracks matches between excess inventory and demands, routes, and transactions

CREATE TABLE supply_chain.circular_matches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,

  -- Matched parties
  excess_listing_id uuid NOT NULL REFERENCES supply_chain.excess_inventory_listings(id) ON DELETE CASCADE,
  demand_listing_id uuid NOT NULL REFERENCES supply_chain.inventory_demand_listings(id) ON DELETE CASCADE,

  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE, -- has excess
  buyer_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE, -- needs it

  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Match scoring
  match_score numeric NOT NULL CHECK (match_score >= 0 AND match_score <= 1),
  score_components jsonb DEFAULT '{}'::jsonb, -- { product_match: 0.9, price_fit: 0.85, timing: 0.8, logistics: 0.9 }

  -- Quantities
  matched_quantity numeric NOT NULL CHECK (matched_quantity > 0),
  quantity_unit text DEFAULT 'units',

  -- Pricing
  agreed_price_per_unit numeric NOT NULL CHECK (agreed_price_per_unit >= 0),
  currency text DEFAULT 'USD',
  total_agreed_amount numeric NOT NULL GENERATED ALWAYS AS (matched_quantity * agreed_price_per_unit) STORED,
  platform_fee_percent numeric DEFAULT 2.5 CHECK (platform_fee_percent >= 0 AND platform_fee_percent <= 5),
  platform_fee_amount numeric GENERATED ALWAYS AS (total_agreed_amount * platform_fee_percent / 100) STORED,

  -- Status
  status text NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'accepted', 'rejected', 'transaction_created', 'cancelled')),
  proposed_at timestamptz NOT NULL DEFAULT now(),
  accepted_at timestamptz,
  expected_transaction_date date,

  -- Auto-proposal details
  auto_proposed boolean DEFAULT false,
  proposal_method text DEFAULT 'ai_match', -- 'ai_match', 'manual', 'api'

  -- Created/Updated tracking
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  CONSTRAINT different_parties CHECK (supplier_node_id != buyer_node_id),
  CONSTRAINT valid_listings_match CHECK (
    (SELECT product_category FROM supply_chain.excess_inventory_listings WHERE id = excess_listing_id) IS NOT NULL
  )
);

CREATE INDEX idx_circular_matches_network ON supply_chain.circular_matches(network_id);
CREATE INDEX idx_circular_matches_supplier ON supply_chain.circular_matches(supplier_node_id);
CREATE INDEX idx_circular_matches_buyer ON supply_chain.circular_matches(buyer_node_id);
CREATE INDEX idx_circular_matches_status ON supply_chain.circular_matches(status);
CREATE INDEX idx_circular_matches_score ON supply_chain.circular_matches(match_score DESC);
CREATE INDEX idx_circular_matches_proposed ON supply_chain.circular_matches(proposed_at DESC);
CREATE INDEX idx_circular_matches_tenant ON supply_chain.circular_matches(tenant_id);
CREATE INDEX idx_circular_matches_excess ON supply_chain.circular_matches(excess_listing_id);
CREATE INDEX idx_circular_matches_demand ON supply_chain.circular_matches(demand_listing_id);

CREATE OR REPLACE FUNCTION supply_chain.update_circular_matches_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER circular_matches_update_timestamp
BEFORE UPDATE ON supply_chain.circular_matches
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_circular_matches_timestamp();

GRANT SELECT, INSERT, UPDATE ON supply_chain.circular_matches TO authenticated;
