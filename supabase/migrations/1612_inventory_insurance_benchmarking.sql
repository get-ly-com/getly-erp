-- Inventory Godmode Phase 3: Insurance, Benchmarking & Analytics
-- Migration 1612: Zero-stockout insurance, competitor benchmarking, demand arbitrage
-- Applied: 2026-11-26

CREATE SCHEMA IF NOT EXISTS inventory_analytics;
GRANT USAGE ON SCHEMA inventory_analytics TO authenticated;

-- Zero-stockout insurance enrollment and pool
CREATE TABLE IF NOT EXISTS inventory_analytics.stockout_insurance (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES inventory_godmode.inventory_items(id) ON DELETE CASCADE,
  coverage_type TEXT CHECK (coverage_type IN ('full_item', 'partial_coverage')) DEFAULT 'full_item',
  annual_premium_percent NUMERIC(5, 2) DEFAULT 2.5,
  avg_inventory_value NUMERIC(14, 2) NOT NULL,
  annual_premium NUMERIC(12, 2) GENERATED ALWAYS AS (avg_inventory_value * annual_premium_percent / 100) STORED,
  coverage_limit NUMERIC(14, 2),
  reimbursement_percent NUMERIC(5, 2) DEFAULT 50.0,
  status TEXT CHECK (status IN ('active', 'inactive', 'cancelled')) DEFAULT 'active',
  enrollment_date DATE NOT NULL DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, inventory_item_id)
);

-- Insurance claims tracking
CREATE TABLE IF NOT EXISTS inventory_analytics.insurance_claims (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  insurance_id UUID NOT NULL REFERENCES inventory_analytics.stockout_insurance(id) ON DELETE CASCADE,
  incident_date TIMESTAMP NOT NULL,
  estimated_lost_sales NUMERIC(14, 2) NOT NULL,
  lost_profit NUMERIC(14, 2) NOT NULL,
  reimbursement_amount NUMERIC(14, 2) GENERATED ALWAYS AS (lost_profit * 0.5) STORED,
  status TEXT CHECK (status IN ('filed', 'under_review', 'approved', 'denied', 'paid')) DEFAULT 'filed',
  evidence_description TEXT,
  claim_number TEXT UNIQUE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Competitor benchmarking by trade and region
CREATE TABLE IF NOT EXISTS inventory_analytics.inventory_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id INT NOT NULL,
  region TEXT NOT NULL,
  benchmark_period DATE NOT NULL,
  avg_inventory_days INT,
  avg_turnover_ratio NUMERIC(5, 2),
  avg_carrying_cost_percent NUMERIC(5, 2),
  avg_stockout_rate NUMERIC(5, 2),
  median_inventory_value NUMERIC(14, 2),
  p75_inventory_efficiency NUMERIC(5, 2),
  p25_inventory_efficiency NUMERIC(5, 2),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(trade_id, region, benchmark_period)
);

-- Competitor performance comparison
CREATE TABLE IF NOT EXISTS inventory_analytics.inventory_performance_comparison (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  trade_id INT NOT NULL,
  region TEXT NOT NULL,
  your_inventory_days INT,
  benchmark_avg_days INT,
  gap_days INT GENERATED ALWAYS AS (your_inventory_days - benchmark_avg_days) STORED,
  opportunity_cost_per_day NUMERIC(12, 2),
  annual_opportunity_loss NUMERIC(14, 2) GENERATED ALWAYS AS (opportunity_cost_per_day * gap_days * 365) STORED,
  your_turnover_ratio NUMERIC(5, 2),
  benchmark_turnover NUMERIC(5, 2),
  improvement_recommendation TEXT,
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, trade_id, region, calculated_at)
);

-- Demand signal arbitrage tracking
CREATE TABLE IF NOT EXISTS inventory_analytics.demand_arbitrage (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  source_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source_region TEXT NOT NULL,
  source_signal_sku TEXT NOT NULL,
  signal_type TEXT CHECK (signal_type IN ('trend', 'seasonal', 'viral', 'forecast', 'competitor')) NOT NULL,
  signal_strength NUMERIC(3, 2),
  time_to_effect_days INT,
  predicted_demand INT,
  target_regions TEXT[] NOT NULL,
  status TEXT CHECK (status IN ('detected', 'notified', 'acted_upon', 'completed')) DEFAULT 'detected',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Track arbitrage outcomes
CREATE TABLE IF NOT EXISTS inventory_analytics.arbitrage_outcomes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  arbitrage_id UUID NOT NULL REFERENCES inventory_analytics.demand_arbitrage(id) ON DELETE CASCADE,
  target_tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_region TEXT NOT NULL,
  quantity_ordered INT,
  unit_price NUMERIC(12, 4),
  quantity_sold INT,
  selling_price NUMERIC(12, 4),
  profit NUMERIC(14, 2),
  getly_commission NUMERIC(12, 2) GENERATED ALWAYS AS (profit * 0.01) STORED,
  status TEXT CHECK (status IN ('pending', 'completed', 'cancelled')) DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE inventory_analytics.stockout_insurance ENABLE ROW LEVEL SECURITY;
CREATE POLICY stockout_insurance_view ON inventory_analytics.stockout_insurance FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY stockout_insurance_insert ON inventory_analytics.stockout_insurance FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY stockout_insurance_update ON inventory_analytics.stockout_insurance FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));

ALTER TABLE inventory_analytics.insurance_claims ENABLE ROW LEVEL SECURITY;
CREATE POLICY insurance_claims_view ON inventory_analytics.insurance_claims FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY insurance_claims_insert ON inventory_analytics.insurance_claims FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY insurance_claims_update ON inventory_analytics.insurance_claims FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));

ALTER TABLE inventory_analytics.inventory_benchmarks ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_benchmarks_view ON inventory_analytics.inventory_benchmarks FOR SELECT
  USING (TRUE);

ALTER TABLE inventory_analytics.inventory_performance_comparison ENABLE ROW LEVEL SECURITY;
CREATE POLICY performance_comparison_view ON inventory_analytics.inventory_performance_comparison FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));

ALTER TABLE inventory_analytics.demand_arbitrage ENABLE ROW LEVEL SECURITY;
CREATE POLICY demand_arbitrage_view ON inventory_analytics.demand_arbitrage FOR SELECT
  USING (source_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement')));

ALTER TABLE inventory_analytics.arbitrage_outcomes ENABLE ROW LEVEL SECURITY;
CREATE POLICY arbitrage_outcomes_view ON inventory_analytics.arbitrage_outcomes FOR SELECT
  USING (target_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'procurement'))
    OR arbitrage_id IN (SELECT id FROM inventory_analytics.demand_arbitrage WHERE source_tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager'))));

-- Indexes
CREATE INDEX idx_insurance_status ON inventory_analytics.stockout_insurance(status);
CREATE INDEX idx_insurance_tenant ON inventory_analytics.stockout_insurance(tenant_id);
CREATE INDEX idx_claims_status ON inventory_analytics.insurance_claims(status);
CREATE INDEX idx_benchmarks_trade_region ON inventory_analytics.inventory_benchmarks(trade_id, region);
CREATE INDEX idx_comparison_tenant ON inventory_analytics.inventory_performance_comparison(tenant_id);
CREATE INDEX idx_arbitrage_status ON inventory_analytics.demand_arbitrage(status);
CREATE INDEX idx_outcomes_status ON inventory_analytics.arbitrage_outcomes(status);

-- Grants
GRANT SELECT, INSERT, UPDATE ON inventory_analytics.stockout_insurance TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory_analytics.insurance_claims TO authenticated;
GRANT SELECT ON inventory_analytics.inventory_benchmarks TO authenticated;
GRANT SELECT ON inventory_analytics.inventory_performance_comparison TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory_analytics.demand_arbitrage TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory_analytics.arbitrage_outcomes TO authenticated;
