-- Phase 6: Global Compliance Rules Engine - Country Pair Compliance (1731)
-- Pre-computed compliance requirements for each country pair × industry combination

CREATE TABLE supply_chain.country_pair_compliance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  origin_country_code text NOT NULL,
  destination_country_code text NOT NULL,
  industry_code text NOT NULL,

  -- Applicable agreements
  applicable_trade_agreements text[] DEFAULT '{}',

  -- Tariff and duties
  base_tariff_rate numeric DEFAULT 0,
  total_duty_rate numeric DEFAULT 0,
  preferential_rate numeric,

  -- Compliance requirements
  required_documentation text[] DEFAULT '{}',
  certificate_of_origin_required boolean DEFAULT false,
  health_permits_required boolean DEFAULT false,
  environmental_permits_required boolean DEFAULT false,
  security_certifications_required text[] DEFAULT '{}',

  -- Labor compliance
  labor_compliance_verified boolean DEFAULT false,
  esg_compliance_verified boolean DEFAULT false,

  -- Lead time impact
  estimated_clearance_days integer DEFAULT 5,

  -- Restrictions
  prohibited boolean DEFAULT false,
  quota_limited boolean DEFAULT false,
  quota_remaining_units numeric,

  -- Metadata
  last_verified_at timestamptz,
  verification_status text DEFAULT 'unverified' CHECK (verification_status IN ('verified', 'unverified', 'outdated')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, origin_country_code, destination_country_code, industry_code)
);

CREATE INDEX idx_country_pair_origin_dest ON supply_chain.country_pair_compliance(origin_country_code, destination_country_code);
CREATE INDEX idx_country_pair_industry ON supply_chain.country_pair_compliance(industry_code);
CREATE INDEX idx_country_pair_tenant ON supply_chain.country_pair_compliance(tenant_id);
CREATE INDEX idx_country_pair_prohibited ON supply_chain.country_pair_compliance(prohibited);

-- Trigger to update timestamp
CREATE OR REPLACE FUNCTION supply_chain.update_country_pair_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER country_pair_update_timestamp
BEFORE UPDATE ON supply_chain.country_pair_compliance
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_country_pair_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.country_pair_compliance TO authenticated;
