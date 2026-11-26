-- Tax entity and compliance setup
-- Migration: 3003

CREATE TABLE genesis.tax_entity_setup (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  country_id uuid NOT NULL,
  tax_id text,
  entity_type text,
  filing_status text DEFAULT 'not_filed' CHECK (filing_status IN ('not_filed', 'pending', 'approved', 'rejected')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, country_id)
);

CREATE INDEX idx_tax_entity_setup_company ON genesis.tax_entity_setup(company_id);
CREATE INDEX idx_tax_entity_setup_country ON genesis.tax_entity_setup(country_id);
CREATE INDEX idx_tax_entity_setup_status ON genesis.tax_entity_setup(filing_status);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_tax_entity_setup_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER tax_entity_setup_update_timestamp
BEFORE UPDATE ON genesis.tax_entity_setup
FOR EACH ROW
EXECUTE FUNCTION genesis.update_tax_entity_setup_timestamp();
