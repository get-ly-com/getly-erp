-- Equity distribution and capitalization table
-- Migration: 3102

CREATE TABLE equity.equity_distribution (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  total_shares bigint NOT NULL,
  shares_outstanding bigint NOT NULL,
  shares_reserved bigint NOT NULL,
  last_updated_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_equity_distribution_company ON equity.equity_distribution(company_id);

-- Enable RLS
ALTER TABLE equity.equity_distribution ENABLE ROW LEVEL SECURITY;

CREATE POLICY equity_distribution_via_company ON equity.equity_distribution
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY equity_distribution_service_role ON equity.equity_distribution
  FOR ALL USING (auth.role() = 'service_role');
