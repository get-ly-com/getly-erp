-- Legal filing and compliance tracking
-- Migration: 3006

CREATE TABLE genesis.legal_filing_status (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  country_id uuid NOT NULL,
  filing_type text NOT NULL,
  submission_date timestamptz,
  approval_date timestamptz,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'rejected', 'appealed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_legal_filing_company ON genesis.legal_filing_status(company_id);
CREATE INDEX idx_legal_filing_country ON genesis.legal_filing_status(country_id);
CREATE INDEX idx_legal_filing_status ON genesis.legal_filing_status(status);
CREATE INDEX idx_legal_filing_type ON genesis.legal_filing_status(filing_type);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_legal_filing_status_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER legal_filing_status_update_timestamp
BEFORE UPDATE ON genesis.legal_filing_status
FOR EACH ROW
EXECUTE FUNCTION genesis.update_legal_filing_status_timestamp();
