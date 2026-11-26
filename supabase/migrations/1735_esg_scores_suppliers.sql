-- Phase 7: ESG Transparency - Supplier ESG Scores & Certifications

CREATE TABLE supply_chain.esg_scores (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Overall ESG score
  esg_score numeric NOT NULL DEFAULT 0 CHECK (esg_score >= 0 AND esg_score <= 100),

  -- Component scores
  environmental_score numeric NOT NULL DEFAULT 0 CHECK (environmental_score >= 0 AND environmental_score <= 100),
  social_score numeric NOT NULL DEFAULT 0 CHECK (social_score >= 0 AND social_score <= 100),
  governance_score numeric NOT NULL DEFAULT 0 CHECK (governance_score >= 0 AND governance_score <= 100),

  -- Environmental details
  carbon_intensity numeric DEFAULT 0,
  water_usage numeric DEFAULT 0,
  waste_reduction_percent numeric DEFAULT 0,
  renewable_energy_percent numeric DEFAULT 0,

  -- Social details
  employee_satisfaction_score numeric DEFAULT 0,
  health_safety_score numeric DEFAULT 0,
  diversity_inclusion_score numeric DEFAULT 0,
  community_engagement_score numeric DEFAULT 0,

  -- Governance details
  board_diversity_percent numeric DEFAULT 0,
  executive_compensation_ratio numeric DEFAULT 1,
  ethics_training_coverage numeric DEFAULT 0,
  sustainability_strategy_exists boolean DEFAULT false,

  -- Data quality
  data_completeness_percent numeric DEFAULT 0 CHECK (data_completeness_percent >= 0 AND data_completeness_percent <= 100),
  verification_level text DEFAULT 'unverified' CHECK (verification_level IN ('unverified', 'self-reported', 'third-party-verified', 'certified')),

  -- Timestamps
  rating_date timestamptz NOT NULL DEFAULT now(),
  next_review_date timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  -- Attribution
  calculated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,

  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(tenant_id, supplier_id, rating_date)
);

CREATE INDEX idx_esg_scores_tenant ON supply_chain.esg_scores(tenant_id);
CREATE INDEX idx_esg_scores_supplier ON supply_chain.esg_scores(supplier_id);
CREATE INDEX idx_esg_scores_overall ON supply_chain.esg_scores(esg_score);
CREATE INDEX idx_esg_scores_verification ON supply_chain.esg_scores(verification_level);
CREATE INDEX idx_esg_scores_date ON supply_chain.esg_scores(rating_date DESC);

-- ESG certifications table
CREATE TABLE supply_chain.esg_certifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Certification details
  certification_type text NOT NULL,
  certification_name text NOT NULL,
  issuing_body text NOT NULL,
  certification_number text,

  -- Validity
  issued_date date NOT NULL,
  expiry_date date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'expired', 'revoked')),

  -- Verification
  verification_url text,
  scope text, -- e.g., 'facility', 'product', 'company-wide'
  certif_data jsonb DEFAULT '{}'::jsonb,

  -- Audit trail
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,

  UNIQUE(tenant_id, supplier_id, certification_type, certification_number)
);

CREATE INDEX idx_certifications_tenant ON supply_chain.esg_certifications(tenant_id);
CREATE INDEX idx_certifications_supplier ON supply_chain.esg_certifications(supplier_id);
CREATE INDEX idx_certifications_type ON supply_chain.esg_certifications(certification_type);
CREATE INDEX idx_certifications_status ON supply_chain.esg_certifications(status);
CREATE INDEX idx_certifications_expiry ON supply_chain.esg_certifications(expiry_date);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_esg_scores_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER esg_scores_update_timestamp
BEFORE UPDATE ON supply_chain.esg_scores
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_esg_scores_timestamp();

CREATE OR REPLACE FUNCTION supply_chain.update_esg_certifications_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER esg_certifications_update_timestamp
BEFORE UPDATE ON supply_chain.esg_certifications
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_esg_certifications_timestamp();
