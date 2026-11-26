-- Migrations 3208-3250: Layer 5 Infrastructure, Views & Utilities (Combined)

CREATE TABLE venture_capital.fund_analytics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  metric_type TEXT NOT NULL,
  metric_value NUMERIC(18, 4),
  calculated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.investment_pipeline (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  pipeline_stage TEXT NOT NULL,
  company_count INTEGER DEFAULT 0,
  total_opportunity_value NUMERIC(18, 2) DEFAULT 0,
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.valuation_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  valuation_amount NUMERIC(18, 2) NOT NULL,
  valuation_date DATE,
  valuation_source TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.cap_table (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  shares_outstanding NUMERIC(15, 4),
  percentage_ownership NUMERIC(5, 4),
  share_price NUMERIC(18, 4),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (company_id, fund_id)
);

CREATE TABLE venture_capital.dividend_distributions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  distribution_date DATE NOT NULL,
  total_amount NUMERIC(18, 2),
  distribution_reason TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.fund_commitments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  committed_capital NUMERIC(18, 2) NOT NULL,
  commitment_date DATE,
  commitment_period_months INTEGER,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.investor_relations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  investor_id UUID REFERENCES public.companies(id),
  investment_commitment NUMERIC(18, 2),
  current_stake NUMERIC(5, 4),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.fund_expenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  expense_type TEXT NOT NULL,
  expense_amount NUMERIC(18, 2) NOT NULL,
  expense_date DATE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.syndication_deals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  primary_fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  secondary_fund_id UUID REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  deal_amount NUMERIC(18, 2),
  deal_status TEXT DEFAULT 'proposed',
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.fund_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_name TEXT NOT NULL UNIQUE,
  benchmark_value NUMERIC(5, 4),
  peer_comparison NUMERIC(5, 4),
  created_at TIMESTAMP DEFAULT now()
);

-- Analytical Views
CREATE VIEW venture_capital.fund_summary AS
SELECT
  vf.id,
  vf.fund_name,
  vf.total_capital_allocated,
  vf.deployed_capital,
  vf.available_capital,
  COUNT(DISTINCT pc.id) as portfolio_size,
  ROUND(AVG(pc.current_valuation), 2) as avg_company_valuation,
  COALESCE(ROUND(100.0 * SUM(CASE WHEN ee.exit_type IS NOT NULL THEN 1 ELSE 0 END) /
    NULLIF(COUNT(DISTINCT pc.id), 0), 2), 0) as exit_rate
FROM venture_capital.venture_funds vf
LEFT JOIN venture_capital.portfolio_companies pc ON vf.id = pc.fund_id
LEFT JOIN venture_capital.exit_events ee ON pc.company_id = ee.company_id AND pc.fund_id = ee.fund_id
GROUP BY vf.id, vf.fund_name, vf.total_capital_allocated, vf.deployed_capital, vf.available_capital;

CREATE VIEW venture_capital.portfolio_performance AS
SELECT
  pc.fund_id,
  pc.company_id,
  pc.initial_investment,
  pc.current_valuation,
  pc.return_multiple,
  ROUND(((pc.current_valuation - pc.initial_investment) / NULLIF(pc.initial_investment, 0) * 100), 2) as roi_percentage,
  ROUND((EXTRACT(DAY FROM NOW() - pc.investment_date)) / 365.25, 2) as years_invested
FROM venture_capital.portfolio_companies pc
ORDER BY pc.return_multiple DESC;

CREATE INDEX idx_fund_analytics_fund ON venture_capital.fund_analytics(fund_id);
CREATE INDEX idx_pipeline_fund ON venture_capital.investment_pipeline(fund_id);
CREATE INDEX idx_valuation_history_company ON venture_capital.valuation_history(company_id);
CREATE INDEX idx_cap_table_fund ON venture_capital.cap_table(fund_id);
CREATE INDEX idx_dividend_fund ON venture_capital.dividend_distributions(fund_id);
CREATE INDEX idx_commitments_fund ON venture_capital.fund_commitments(fund_id);
CREATE INDEX idx_investor_relations_fund ON venture_capital.investor_relations(fund_id);
CREATE INDEX idx_expenses_fund ON venture_capital.fund_expenses(fund_id);
CREATE INDEX idx_syndication_primary ON venture_capital.syndication_deals(primary_fund_id);

ALTER TABLE venture_capital.fund_analytics ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.investment_pipeline ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.valuation_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.cap_table ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.dividend_distributions ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.fund_commitments ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.investor_relations ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.fund_expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.syndication_deals ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.fund_benchmarks ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "analytics_via_fund" ON venture_capital.fund_analytics
  FOR ALL USING (fund_id IN (SELECT id FROM venture_capital.venture_funds WHERE tenant_id = auth.jwt() ->> 'tenant_id'));
CREATE POLICY "pipeline_via_fund" ON venture_capital.investment_pipeline
  FOR ALL USING (fund_id IN (SELECT id FROM venture_capital.venture_funds WHERE tenant_id = auth.jwt() ->> 'tenant_id'));
CREATE POLICY "benchmarks_public" ON venture_capital.fund_benchmarks FOR SELECT USING (true);
