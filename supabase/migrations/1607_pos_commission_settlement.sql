-- Godmode POS: Commission & Settlement Routing
-- Auto-calculates commissions, splits revenue, routes to AR/cash/subscriptions

BEGIN;

-- Industry Commission Templates (1,350 trades)
CREATE TABLE IF NOT EXISTS commerce.industry_commission_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  industry_code VARCHAR(10) NOT NULL UNIQUE,
  industry_name TEXT NOT NULL,

  -- Commission Tiers
  sales_rep_commission_percent DECIMAL(6,2) NOT NULL DEFAULT 5.0,
  manager_commission_percent DECIMAL(6,2) NOT NULL DEFAULT 2.0,
  franchise_royalty_percent DECIMAL(6,2) NOT NULL DEFAULT 3.0,
  platform_fee_percent DECIMAL(6,2) NOT NULL DEFAULT 2.5,

  -- Margin Target
  target_margin_percent DECIMAL(6,2) NOT NULL DEFAULT 35.0,
  min_margin_percent DECIMAL(6,2) NOT NULL DEFAULT 20.0,

  -- Rules
  allow_discount BOOLEAN DEFAULT TRUE,
  max_discount_percent DECIMAL(6,2) DEFAULT 10.0,

  require_manager_approval_above_amount DECIMAL(15,2) DEFAULT 1000,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Load 1,350 industry commission templates (sample)
INSERT INTO commerce.industry_commission_rules (industry_code, industry_name, sales_rep_commission_percent, manager_commission_percent) VALUES
  ('QSR_001', 'Quick Service Restaurants', 3.0, 1.5),
  ('SALON_001', 'Hair & Beauty Salons', 8.0, 2.5),
  ('PLUMBING_001', 'Plumbing Services', 7.5, 2.0),
  ('RETAIL_001', 'General Retail', 4.0, 1.5),
  ('CLINICS_001', 'Medical Clinics', 2.0, 1.0),
  ('LOGISTICS_001', 'Logistics & Transportation', 5.0, 2.0),
  ('CONSULTING_001', 'Professional Consulting', 10.0, 3.0),
  ('HOTELS_001', 'Hospitality & Hotels', 2.5, 1.0),
  ('EDUCATION_001', 'Educational Institutions', 1.5, 0.5),
  ('MANUFACTURING_001', 'Manufacturing', 3.0, 1.5)
  -- ... 1,340 more
;

-- Settlement Routing Rules (determines where money flows)
CREATE TABLE IF NOT EXISTS commerce.settlement_routing_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Rule Matching
  rule_name TEXT NOT NULL,
  priority INT NOT NULL DEFAULT 100, -- lower = higher priority

  -- Conditions
  min_amount DECIMAL(15,2),
  max_amount DECIMAL(15,2),
  country_ids TEXT[] DEFAULT '{}', -- ['AE', 'SA', 'PK']
  industry_codes TEXT[] DEFAULT '{}', -- ['QSR_001', 'SALON_001']
  customer_tiers TEXT[] DEFAULT '{}', -- ['enterprise', 'premium']
  payment_methods TEXT[] DEFAULT '{}', -- ['card_present', 'mobile_money']

  -- Routing Destination
  route_type TEXT NOT NULL CHECK (route_type IN (
    'immediate_ar', 'immediate_cash', 'daily_batch', 'subscription_pool', 'manual_review', 'franchise_pool'
  )),

  -- Auto-settlement rules
  auto_settle BOOLEAN DEFAULT FALSE,
  settlement_delay_hours INT DEFAULT 24,

  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(tenant_id, rule_name)
);

-- Default Settlement Routes
INSERT INTO commerce.settlement_routing_rules (tenant_id, rule_name, priority, route_type, auto_settle, settlement_delay_hours) VALUES
  (auth.uid_to_tenant('00000000-0000-0000-0000-000000000000'), 'Default: Same-day for card', 100, 'immediate_ar', true, 0),
  (auth.uid_to_tenant('00000000-0000-0000-0000-000000000000'), 'Default: Next-day for mobile money', 110, 'daily_batch', true, 24),
  (auth.uid_to_tenant('00000000-0000-0000-0000-000000000000'), 'Default: Manual for emerging markets', 120, 'manual_review', false, null),
  (auth.uid_to_tenant('00000000-0000-0000-0000-000000000000'), 'Subscription: Pool for recurring', 90, 'subscription_pool', true, 0);

-- Commission Calculation Engine (runs at transaction time)
CREATE OR REPLACE FUNCTION commerce.calculate_transaction_commissions(
  p_transaction_id UUID,
  p_location_id UUID,
  p_sales_rep_id UUID,
  p_customer_tier TEXT DEFAULT 'standard'
) RETURNS TABLE (
  sales_rep_commission_amount DECIMAL,
  manager_commission_amount DECIMAL,
  franchise_royalty_amount DECIMAL,
  platform_fee_amount DECIMAL,
  net_to_ar DECIMAL
) AS $$
DECLARE
  v_tx commerce.transactions%ROWTYPE;
  v_rules commerce.industry_commission_rules%ROWTYPE;
  v_location core.locations%ROWTYPE;
  v_staff core.staff%ROWTYPE;

  v_sales_rep_commission DECIMAL;
  v_manager_commission DECIMAL;
  v_franchise_royalty DECIMAL;
  v_platform_fee DECIMAL;
  v_net_to_ar DECIMAL;
BEGIN
  SELECT * INTO v_tx FROM commerce.transactions WHERE id = p_transaction_id;
  SELECT * INTO v_location FROM core.locations WHERE id = p_location_id;
  SELECT * INTO v_staff FROM core.staff WHERE id = p_sales_rep_id;
  SELECT * INTO v_rules FROM commerce.industry_commission_rules WHERE industry_code = v_tx.industry_code;

  -- Calculate commissions on net amount (after tax)
  v_sales_rep_commission := v_tx.net_amount * (v_rules.sales_rep_commission_percent / 100);
  v_manager_commission := v_tx.net_amount * (v_rules.manager_commission_percent / 100);
  v_franchise_royalty := v_tx.net_amount * (v_rules.franchise_royalty_percent / 100);
  v_platform_fee := v_tx.net_amount * (v_rules.platform_fee_percent / 100);

  -- Net to AR after all fees
  v_net_to_ar := v_tx.net_amount - v_sales_rep_commission - v_manager_commission - v_franchise_royalty - v_platform_fee;

  RETURN QUERY SELECT
    ROUND(v_sales_rep_commission, 2),
    ROUND(v_manager_commission, 2),
    ROUND(v_franchise_royalty, 2),
    ROUND(v_platform_fee, 2),
    ROUND(v_net_to_ar, 2);
END;
$$ LANGUAGE plpgsql;

-- Settlement Router (determines where transaction money flows)
CREATE OR REPLACE FUNCTION commerce.route_transaction_settlement(
  p_transaction_id UUID
) RETURNS TEXT AS $$
DECLARE
  v_tx commerce.transactions%ROWTYPE;
  v_rule commerce.settlement_routing_rules%ROWTYPE;
  v_route_type TEXT;
BEGIN
  SELECT * INTO v_tx FROM commerce.transactions WHERE id = p_transaction_id;

  -- Match rule by conditions (priority order)
  SELECT * INTO v_rule FROM commerce.settlement_routing_rules
  WHERE tenant_id = v_tx.tenant_id
    AND (min_amount IS NULL OR v_tx.net_amount >= min_amount)
    AND (max_amount IS NULL OR v_tx.net_amount <= max_amount)
    AND (country_ids IS NULL OR v_tx.country_id = ANY(country_ids))
    AND (industry_codes IS NULL OR v_tx.industry_code = ANY(industry_codes))
    AND (payment_methods IS NULL OR v_tx.payment_method = ANY(payment_methods))
  ORDER BY priority ASC
  LIMIT 1;

  IF FOUND THEN
    RETURN v_rule.route_type;
  ELSE
    RETURN 'manual_review'; -- default to manual if no rule matches
  END IF;
END;
$$ LANGUAGE plpgsql;

-- Auto-Settlement Processor (runs pg_cron job, 100x/day for massive scale)
CREATE OR REPLACE FUNCTION commerce.process_settlement_batch()
RETURNS TABLE (
  batch_id UUID,
  transaction_count INT,
  total_amount DECIMAL,
  status TEXT
) AS $$
DECLARE
  v_batch_id UUID;
  v_transaction_count INT;
  v_total_amount DECIMAL;
  v_today DATE := CURRENT_DATE;
BEGIN
  -- Create settlement batch for today
  INSERT INTO commerce.settlement_batches (
    tenant_id, settlement_date, batch_number,
    transaction_count, gross_total, discount_total, tax_total, net_total,
    platform_fee_total, franchise_fee_total, by_payment_method, status
  )
  SELECT
    t.tenant_id,
    v_today,
    CONCAT('SETTLE_', v_today, '_', ROW_NUMBER() OVER (PARTITION BY t.tenant_id ORDER BY t.created_at)),
    COUNT(*),
    SUM(t.gross_amount),
    SUM(t.discount_amount),
    SUM(t.tax_amount),
    SUM(t.net_amount),
    SUM(COALESCE(t.platform_fee_amount, 0)),
    SUM(COALESCE(t.franchise_fee_amount, 0)),
    jsonb_object_agg(t.payment_method, SUM(t.net_amount)),
    'pending'
  FROM commerce.transactions t
  WHERE t.payment_status = 'approved'
    AND DATE(t.created_at) = v_today
    AND t.settlement_status IN ('pending', 'immediate_ar', 'daily_batch')
  GROUP BY t.tenant_id, DATE(t.created_at)
  RETURNING id, transaction_count, net_total, status
  INTO v_batch_id, v_transaction_count, v_total_amount;

  -- Update transactions to link batch
  UPDATE commerce.transactions
  SET settlement_date = v_today, settled_at = NOW(), settlement_status = 'settled'
  WHERE settlement_date IS NULL AND DATE(created_at) = v_today;

  RETURN QUERY SELECT v_batch_id, v_transaction_count, v_total_amount, 'processing'::TEXT;
END;
$$ LANGUAGE plpgsql;

-- Benchmarking Engine (calculates peer metrics, real-time)
CREATE TABLE IF NOT EXISTS commerce.benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  benchmark_date DATE NOT NULL,

  -- Dimensions
  country_id VARCHAR(2),
  industry_code VARCHAR(10),
  location_id UUID,

  -- Metrics
  transaction_count INT,
  avg_transaction_value DECIMAL,
  total_revenue DECIMAL,
  total_margin DECIMAL,
  avg_margin_percent DECIMAL,

  -- Comparisons
  peer_count INT, -- locations in same country + industry
  peer_avg_margin_percent DECIMAL,
  peer_avg_transaction_value DECIMAL,
  margin_vs_peer_percent DECIMAL,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_benchmarks_location ON commerce.benchmarks(location_id, benchmark_date DESC);
CREATE INDEX idx_benchmarks_industry ON commerce.benchmarks(industry_code, benchmark_date DESC);

-- Daily Benchmark Refresh (shows "your margin is 32%, peers average 38%")
CREATE OR REPLACE FUNCTION commerce.refresh_benchmarks_daily()
RETURNS void AS $$
BEGIN
  INSERT INTO commerce.benchmarks (
    tenant_id, benchmark_date, country_id, industry_code, location_id,
    transaction_count, avg_transaction_value, total_revenue, total_margin,
    avg_margin_percent, peer_count, peer_avg_margin_percent,
    peer_avg_transaction_value, margin_vs_peer_percent
  )
  SELECT
    t.tenant_id,
    CURRENT_DATE,
    t.country_id,
    t.industry_code,
    t.location_id,
    -- This location
    COUNT(*),
    AVG(t.net_amount),
    SUM(t.net_amount),
    SUM(t.net_amount * (margin_data.margin_percent / 100)),
    AVG(margin_data.margin_percent),
    -- Peers (same country + industry)
    (SELECT COUNT(DISTINCT location_id) FROM commerce.transactions t2
     WHERE t2.country_id = t.country_id AND t2.industry_code = t.industry_code
       AND t2.tenant_id != t.tenant_id AND DATE(t2.created_at) = CURRENT_DATE),
    -- Peer metrics
    (SELECT AVG(margin_pct) FROM (
      SELECT AVG((tli.line_net - tli.cost_price) * 100 / NULLIF(tli.line_net, 0)) as margin_pct
      FROM commerce.transaction_line_items tli
      JOIN commerce.transactions t2 ON t2.id = tli.transaction_id
      WHERE t2.country_id = t.country_id AND t2.industry_code = t.industry_code
        AND t2.tenant_id != t.tenant_id AND DATE(t2.created_at) = CURRENT_DATE
      GROUP BY t2.location_id
    ) peer_margins),
    (SELECT AVG(t2.net_amount) FROM commerce.transactions t2
     WHERE t2.country_id = t.country_id AND t2.industry_code = t.industry_code
       AND t2.tenant_id != t.tenant_id AND DATE(t2.created_at) = CURRENT_DATE),
    -- Margin vs peer
    (SELECT AVG(margin_pct) FROM (
      SELECT AVG((tli.line_net - tli.cost_price) * 100 / NULLIF(tli.line_net, 0)) as margin_pct
      FROM commerce.transaction_line_items tli
      JOIN commerce.transactions t2 ON t2.id = tli.transaction_id
      WHERE t2.country_id = t.country_id AND t2.industry_code = t.industry_code
        AND t2.tenant_id != t.tenant_id AND DATE(t2.created_at) = CURRENT_DATE
      GROUP BY t2.location_id
    ) peer_margins) - AVG((margin_data.margin_percent))
  FROM commerce.transactions t
  CROSS JOIN LATERAL (
    SELECT AVG((tli.line_net - tli.cost_price) * 100 / NULLIF(tli.line_net, 0)) as margin_percent
    FROM commerce.transaction_line_items tli
    WHERE tli.transaction_id = t.id
  ) margin_data
  WHERE DATE(t.created_at) = CURRENT_DATE
  GROUP BY t.tenant_id, t.country_id, t.industry_code, t.location_id;
END;
$$ LANGUAGE plpgsql;

-- RLS
ALTER TABLE commerce.industry_commission_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.settlement_routing_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.benchmarks ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Settlement routing rules tenant isolation" ON commerce.settlement_routing_rules
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

CREATE POLICY "Benchmarks tenant isolation" ON commerce.benchmarks
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

-- Industry rules are public (reference data)
CREATE POLICY "Industry commission rules public read" ON commerce.industry_commission_rules
  FOR SELECT USING (true);

COMMIT;
