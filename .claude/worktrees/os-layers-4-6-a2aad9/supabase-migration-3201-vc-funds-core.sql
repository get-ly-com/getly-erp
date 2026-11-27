-- Layer 5: Autonomous Venture Capital (3201-3250)
-- Migration 3201: Core Venture Fund Tables

CREATE SCHEMA IF NOT EXISTS venture_capital;

CREATE TABLE venture_capital.venture_funds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  fund_id TEXT NOT NULL UNIQUE,
  fund_name TEXT NOT NULL,
  total_capital_allocated NUMERIC(18, 2) NOT NULL,
  deployed_capital NUMERIC(18, 2) DEFAULT 0,
  available_capital NUMERIC(18, 2),
  return_rate NUMERIC(5, 4) DEFAULT 0,
  fund_status TEXT NOT NULL DEFAULT 'active' CHECK (fund_status IN ('active', 'returned', 'dissolved')),
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_vc_funds_tenant ON venture_capital.venture_funds(tenant_id);
CREATE INDEX idx_vc_funds_status ON venture_capital.venture_funds(fund_status);
CREATE INDEX idx_vc_funds_id ON venture_capital.venture_funds(fund_id);

CREATE TABLE venture_capital.investment_scoring (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  revenue_growth_12mo NUMERIC(5, 2),
  profitability_score NUMERIC(3, 2) CHECK (profitability_score >= 0 AND profitability_score <= 100),
  risk_profile JSONB DEFAULT '{}',
  market_potential_score NUMERIC(3, 2) CHECK (market_potential_score >= 0 AND market_potential_score <= 100),
  team_quality_score NUMERIC(3, 2) CHECK (team_quality_score >= 0 AND team_quality_score <= 100),
  final_score NUMERIC(3, 2) CHECK (final_score >= 0 AND final_score <= 100),
  scoring_timestamp TIMESTAMP DEFAULT now(),
  UNIQUE (company_id, fund_id)
);

CREATE INDEX idx_investment_scoring_company ON venture_capital.investment_scoring(company_id);
CREATE INDEX idx_investment_scoring_fund ON venture_capital.investment_scoring(fund_id);
CREATE INDEX idx_investment_scoring_final ON venture_capital.investment_scoring(final_score DESC);

ALTER TABLE venture_capital.venture_funds ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.investment_scoring ENABLE ROW LEVEL SECURITY;

CREATE POLICY "venture_funds_tenant_isolation" ON venture_capital.venture_funds
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

CREATE POLICY "investment_scoring_via_fund" ON venture_capital.investment_scoring
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
