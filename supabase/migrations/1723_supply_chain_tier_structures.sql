-- Phase 5: Supply Chain Industry DNA - Tier Structures table
-- Defines the specific tier levels and their characteristics for each blueprint

CREATE TABLE supply_chain.tier_structures (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  blueprint_id uuid NOT NULL REFERENCES supply_chain.blueprints(id) ON DELETE CASCADE,

  -- Tier number: 1 = closest to raw material, N = closest to customer
  tier_level integer NOT NULL CHECK (tier_level > 0 AND tier_level <= 5),

  -- Human readable name for this tier (e.g., "Raw Material Suppliers", "Manufacturers", "Distributors")
  tier_name text NOT NULL,

  -- Alternative names this tier might go by
  alternative_names text[] DEFAULT ARRAY[]::text[],

  -- Typical roles/functions at this tier
  typical_roles text[] DEFAULT ARRAY[]::text[],

  -- Typical company size (by employee count or annual revenue)
  typical_company_size_range jsonb DEFAULT '{"min_employees": 1, "max_employees": 10000}'::jsonb,

  -- Average lead time from this tier to next tier (in days)
  lead_time_to_next_tier_days integer,

  -- Typical order volume at this tier (units or packages)
  typical_order_volume_units integer,

  -- Average unit cost at this tier (relative index, 100 = baseline)
  average_cost_index numeric DEFAULT 100,

  -- Quality standards/metrics commonly used at this tier
  quality_metrics text[] DEFAULT ARRAY[]::text[],

  -- Typical certifications required at this tier
  required_certifications text[] DEFAULT ARRAY[]::text[],

  -- Risk factors specific to this tier
  risk_factors text[] DEFAULT ARRAY[]::text[],

  -- Percentage of supply that typically comes from this tier (0-100)
  typical_supplier_concentration integer DEFAULT 50 CHECK (typical_supplier_concentration >= 0 AND typical_supplier_concentration <= 100),

  -- Can this tier source from multiple suppliers?
  multi_sourcing_common boolean DEFAULT true,

  -- Typical geographic distribution of suppliers at this tier
  typical_geography text[] DEFAULT ARRAY[]::text[],

  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'archived')),

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(blueprint_id, tier_level)
);

CREATE INDEX idx_tier_structures_blueprint ON supply_chain.tier_structures(blueprint_id);
CREATE INDEX idx_tier_structures_tier_level ON supply_chain.tier_structures(tier_level);
CREATE INDEX idx_tier_structures_status ON supply_chain.tier_structures(status);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_tier_structures_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER tier_structures_update_timestamp
BEFORE UPDATE ON supply_chain.tier_structures
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_tier_structures_timestamp();

COMMENT ON TABLE supply_chain.tier_structures IS 'Detailed characteristics of each tier level in a supply chain blueprint';
COMMENT ON COLUMN supply_chain.tier_structures.typical_company_size_range IS 'JSON: {"min_employees": 100, "max_employees": 5000}';
