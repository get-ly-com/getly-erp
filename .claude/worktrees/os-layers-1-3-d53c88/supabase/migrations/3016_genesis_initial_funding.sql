-- Genesis initial funding and capitalization
-- Migration: 3016

CREATE TABLE genesis.initial_funding (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  source text NOT NULL,
  amount numeric(15,2) NOT NULL,
  source_details jsonb DEFAULT '{}'::jsonb,
  funded_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_initial_funding_company ON genesis.initial_funding(company_id);
CREATE INDEX idx_initial_funding_source ON genesis.initial_funding(source);

-- Enable RLS
ALTER TABLE genesis.initial_funding ENABLE ROW LEVEL SECURITY;

CREATE POLICY initial_funding_via_company ON genesis.initial_funding
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY initial_funding_service_role ON genesis.initial_funding
  FOR ALL USING (auth.role() = 'service_role');
