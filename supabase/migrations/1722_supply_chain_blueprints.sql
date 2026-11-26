-- Phase 5: Supply Chain Industry DNA - Blueprints table
-- Industry-specific templates that define typical tier structures for each trade

CREATE TABLE supply_chain.blueprints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_code text NOT NULL UNIQUE,
  industry_name text NOT NULL,
  description text,
  typical_tier_count integer NOT NULL DEFAULT 3 CHECK (typical_tier_count > 0 AND typical_tier_count <= 5),

  -- Tier structure as JSON: array of tier definitions
  tier_structure jsonb NOT NULL DEFAULT '[]'::jsonb,

  -- Example: Fashion has [Raw Materials, Fabric Mills, Manufacturers, Distributors, Retailers]
  -- Critical flow: Raw Materials → Fabric Mills → Cut-and-Sew → QC → Distributors → Retailers

  -- Typical lead time (in days) from raw material to final product
  typical_lead_time_days integer,

  -- Complexity score (1-10): how complex is the supply chain
  complexity_score integer DEFAULT 5 CHECK (complexity_score >= 1 AND complexity_score <= 10),

  -- Industry classification: manufacturing, service, retail, etc.
  industry_type text CHECK (industry_type IN ('manufacturing', 'service', 'retail', 'agriculture', 'extraction', 'technology', 'hybrid')),

  -- Common roles in this supply chain
  typical_roles text[] DEFAULT ARRAY['supplier', 'manufacturer', 'distributor', 'retailer'],

  -- High-risk areas in this supply chain (quality, delivery, compliance)
  high_risk_areas text[] DEFAULT ARRAY[]::text[],

  -- Regulatory requirements specific to this industry
  regulatory_requirements jsonb DEFAULT '{}'::jsonb,

  -- Certifications commonly required
  common_certifications text[] DEFAULT ARRAY[]::text[],

  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'archived')),

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(industry_code)
);

CREATE INDEX idx_blueprints_status ON supply_chain.blueprints(status);
CREATE INDEX idx_blueprints_industry_type ON supply_chain.blueprints(industry_type);
CREATE INDEX idx_blueprints_complexity ON supply_chain.blueprints(complexity_score);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_blueprints_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER blueprints_update_timestamp
BEFORE UPDATE ON supply_chain.blueprints
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_blueprints_timestamp();

-- Comments for documentation
COMMENT ON TABLE supply_chain.blueprints IS 'Industry-specific supply chain templates defining typical tier structures and flows';
COMMENT ON COLUMN supply_chain.blueprints.tier_structure IS 'JSON array: [{tier_number: 1, tier_name: "Raw Materials", typical_roles: ["supplier"], lead_time_days: 30}, ...]';
COMMENT ON COLUMN supply_chain.blueprints.regulatory_requirements IS 'JSON: {"compliance": ["ISO9001"], "certifications": ["FDA", "CE"], "documentation": ["CoO", "Invoice"]}';
