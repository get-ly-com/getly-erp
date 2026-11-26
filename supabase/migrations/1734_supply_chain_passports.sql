-- Phase 7: ESG Transparency & Supply Chain Passport
-- Main supply chain passport table linking products to their supply chain

CREATE TABLE supply_chain.passports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES commerce.shop_products(id) ON DELETE CASCADE,
  network_id uuid REFERENCES supply_chain.networks(id) ON DELETE SET NULL,
  passport_number text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'verified', 'suspended')),

  -- Transparency metrics
  transparency_score numeric DEFAULT 0 CHECK (transparency_score >= 0 AND transparency_score <= 100),
  verification_date timestamptz,
  last_verified timestamptz,

  -- ESG data
  esg_score numeric DEFAULT 0 CHECK (esg_score >= 0 AND esg_score <= 100),
  environmental_score numeric DEFAULT 0 CHECK (environmental_score >= 0 AND environmental_score <= 100),
  social_score numeric DEFAULT 0 CHECK (social_score >= 0 AND social_score <= 100),
  governance_score numeric DEFAULT 0 CHECK (governance_score >= 0 AND governance_score <= 100),

  -- Supply chain information
  tier_1_supplier_count integer DEFAULT 0,
  tier_2_supplier_count integer DEFAULT 0,
  critical_supplier_count integer DEFAULT 0,
  verified_supplier_count integer DEFAULT 0,

  -- Carbon footprint
  carbon_footprint_kg numeric DEFAULT 0,
  carbon_footprint_stage text, -- 'production', 'transportation', 'distribution', 'total'

  -- Quality & compliance
  compliance_certifications jsonb DEFAULT '[]'::jsonb, -- Array of cert types: ISO, Fair Trade, B Corp, etc.
  quality_incidents integer DEFAULT 0,
  audit_trail_count integer DEFAULT 0,

  -- Metadata
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(tenant_id, product_id)
);

CREATE INDEX idx_passports_tenant ON supply_chain.passports(tenant_id);
CREATE INDEX idx_passports_product ON supply_chain.passports(product_id);
CREATE INDEX idx_passports_network ON supply_chain.passports(network_id);
CREATE INDEX idx_passports_status ON supply_chain.passports(status);
CREATE INDEX idx_passports_esg_score ON supply_chain.passports(esg_score);
CREATE INDEX idx_passports_verification ON supply_chain.passports(last_verified);
CREATE INDEX idx_passports_passport_number ON supply_chain.passports(passport_number);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_passports_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER passports_update_timestamp
BEFORE UPDATE ON supply_chain.passports
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_passports_timestamp();

-- Function to generate passport number
CREATE OR REPLACE FUNCTION supply_chain.generate_passport_number()
RETURNS text AS $$
DECLARE
  v_passport text;
BEGIN
  v_passport := 'PP-' || to_char(now(), 'YYYYMMDDHH24MISS') || '-' ||
                SUBSTRING(md5(random()::text), 1, 6);
  RETURN v_passport;
END;
$$ LANGUAGE plpgsql;
