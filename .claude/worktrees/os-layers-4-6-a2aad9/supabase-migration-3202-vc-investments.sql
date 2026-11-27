-- Migration 3202: Investment Decisions & Portfolio Management

CREATE TABLE venture_capital.investment_decisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  target_company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  investment_amount NUMERIC(18, 2) NOT NULL,
  investment_decision_maker TEXT NOT NULL DEFAULT 'AI',
  approval_timestamp TIMESTAMP DEFAULT now(),
  expected_return_multiple NUMERIC(5, 2),
  investment_status TEXT NOT NULL DEFAULT 'proposed' CHECK (investment_status IN ('proposed', 'approved', 'deployed', 'returned')),
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_investment_decisions_fund ON venture_capital.investment_decisions(fund_id);
CREATE INDEX idx_investment_decisions_company ON venture_capital.investment_decisions(target_company_id);
CREATE INDEX idx_investment_decisions_status ON venture_capital.investment_decisions(investment_status);

CREATE TABLE venture_capital.portfolio_companies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  investment_date DATE NOT NULL,
  initial_investment NUMERIC(18, 2) NOT NULL,
  current_valuation NUMERIC(18, 2),
  return_multiple NUMERIC(5, 4),
  shares_owned NUMERIC(10, 2),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (fund_id, company_id)
);

CREATE INDEX idx_portfolio_fund ON venture_capital.portfolio_companies(fund_id);
CREATE INDEX idx_portfolio_company ON venture_capital.portfolio_companies(company_id);
CREATE INDEX idx_portfolio_valuation ON venture_capital.portfolio_companies(current_valuation DESC);

ALTER TABLE venture_capital.investment_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.portfolio_companies ENABLE ROW LEVEL SECURITY;

CREATE POLICY "investment_decisions_via_fund" ON venture_capital.investment_decisions
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "portfolio_companies_via_fund" ON venture_capital.portfolio_companies
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
