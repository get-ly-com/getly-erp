-- Genesis market research data
-- Migration: 3022

CREATE TABLE genesis.market_research (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  research_type text NOT NULL,
  research_data jsonb DEFAULT '{}'::jsonb,
  source text,
  confidence_score numeric(3,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_market_research_company ON genesis.market_research(company_id);
CREATE INDEX idx_market_research_type ON genesis.market_research(research_type);

-- Enable RLS
ALTER TABLE genesis.market_research ENABLE ROW LEVEL SECURITY;

CREATE POLICY market_research_via_company ON genesis.market_research
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY market_research_service_role ON genesis.market_research
  FOR ALL USING (auth.role() = 'service_role');
