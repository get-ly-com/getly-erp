-- Phase 6: Global Compliance Rules Engine - ESG Standards (1730)
-- Environmental, Social, Governance standards per industry and country

CREATE TABLE supply_chain.esg_standards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code text NOT NULL,
  industry_name text NOT NULL,
  country_code text,
  scope text NOT NULL DEFAULT 'global' CHECK (scope IN ('global', 'regional', 'country-specific')),

  -- Environmental standards
  carbon_footprint_max_kg_per_unit numeric,
  emissions_reduction_target_percent numeric,
  renewable_energy_requirement_percent numeric,
  water_usage_limit_liters numeric,
  waste_recycling_target_percent numeric,
  hazardous_material_restrictions text[] DEFAULT '{}',

  -- Social standards
  labor_practice_requirements text[] DEFAULT '{}',
  health_safety_standards text[] DEFAULT '{}',
  community_impact_assessment_required boolean DEFAULT false,
  supply_chain_transparency_required boolean DEFAULT false,

  -- Governance standards
  third_party_audit_required boolean DEFAULT false,
  audit_frequency_months integer DEFAULT 12,
  certification_required text[] DEFAULT '{}',
  whistleblower_policy_required boolean DEFAULT false,
  anti_corruption_policy_required boolean DEFAULT false,

  -- Compliance tracking
  compliance_verification_method text,
  documentation_required text[] DEFAULT '{}',
  penalties_for_non_compliance text,

  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, industry_code, country_code)
);

CREATE INDEX idx_esg_industry ON supply_chain.esg_standards(industry_code);
CREATE INDEX idx_esg_country ON supply_chain.esg_standards(country_code);
CREATE INDEX idx_esg_tenant ON supply_chain.esg_standards(tenant_id);
CREATE INDEX idx_esg_status ON supply_chain.esg_standards(status);

-- Trigger to update timestamp
CREATE OR REPLACE FUNCTION supply_chain.update_esg_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER esg_update_timestamp
BEFORE UPDATE ON supply_chain.esg_standards
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_esg_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.esg_standards TO authenticated;
