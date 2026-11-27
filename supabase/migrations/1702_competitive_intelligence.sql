-- Revenue Intelligence Phase 3: Competitor Analysis + Price Optimization
-- Migration 1702: Win/loss analysis and pricing tables
-- Applied: 2026-11-27

-- Win/loss analysis
CREATE TABLE IF NOT EXISTS revenue_intelligence.deal_outcomes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  opportunity_id UUID NOT NULL REFERENCES revenue_intelligence.opportunities(id) ON DELETE CASCADE,
  outcome TEXT CHECK (outcome IN ('won', 'lost', 'no_decision')) NOT NULL,
  final_value NUMERIC(14, 2),
  close_date DATE,
  competitor_won_against TEXT,
  win_reason TEXT,
  loss_reason TEXT,
  price_sensitivity NUMERIC(3, 2),
  solution_fit_score NUMERIC(3, 2),
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Competitive intelligence and benchmarking
CREATE TABLE IF NOT EXISTS revenue_intelligence.competitor_analysis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  competitor_name TEXT NOT NULL,
  win_rate_vs_competitor NUMERIC(3, 2),
  avg_discount_given NUMERIC(5, 2),
  common_objections TEXT[],
  strengths TEXT[],
  weaknesses TEXT[],
  pricing_strategy TEXT,
  feature_gaps TEXT[],
  last_analysis_date DATE DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Dynamic pricing optimization
CREATE TABLE IF NOT EXISTS revenue_intelligence.price_optimization (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_sku TEXT NOT NULL,
  current_price NUMERIC(12, 4) NOT NULL,
  recommended_price NUMERIC(12, 4) NOT NULL,
  price_elasticity NUMERIC(5, 3),
  revenue_impact_percent NUMERIC(5, 2),
  win_rate_at_price NUMERIC(3, 2),
  market_demand_level TEXT CHECK (market_demand_level IN ('high', 'medium', 'low')),
  competitor_pricing NUMERIC(12, 4)[],
  recommendation_reason TEXT,
  status TEXT CHECK (status IN ('pending', 'approved', 'implemented')) DEFAULT 'pending',
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, product_sku)
);

-- RLS Policies
ALTER TABLE revenue_intelligence.deal_outcomes ENABLE ROW LEVEL SECURITY;
CREATE POLICY deal_outcomes_view ON revenue_intelligence.deal_outcomes FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY deal_outcomes_insert ON revenue_intelligence.deal_outcomes FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.competitor_analysis ENABLE ROW LEVEL SECURITY;
CREATE POLICY competitor_view ON revenue_intelligence.competitor_analysis FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.price_optimization ENABLE ROW LEVEL SECURITY;
CREATE POLICY price_opt_view ON revenue_intelligence.price_optimization FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY price_opt_update ON revenue_intelligence.price_optimization FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Indexes
CREATE INDEX idx_outcomes_opp ON revenue_intelligence.deal_outcomes(opportunity_id);
CREATE INDEX idx_outcomes_competitor ON revenue_intelligence.deal_outcomes(competitor_won_against);
CREATE INDEX idx_competitor_name ON revenue_intelligence.competitor_analysis(competitor_name);
CREATE INDEX idx_price_opt_sku ON revenue_intelligence.price_optimization(product_sku);

-- Grants
GRANT SELECT, INSERT ON revenue_intelligence.deal_outcomes TO authenticated;
GRANT SELECT ON revenue_intelligence.competitor_analysis TO authenticated;
GRANT SELECT, UPDATE ON revenue_intelligence.price_optimization TO authenticated;
