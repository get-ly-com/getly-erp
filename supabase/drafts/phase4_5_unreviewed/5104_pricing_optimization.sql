-- 5104: Market Intelligence Engine - Pricing Optimization & Margin Analysis
-- Dynamic pricing, competitor benchmarking, and margin optimization

-- Pricing analysis
CREATE TABLE market_intelligence.pricing_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  our_price numeric,
  competitor_avg_price numeric,
  competitor_min_price numeric,
  competitor_max_price numeric,
  price_positioning text CHECK (price_positioning IN ('premium', 'value', 'budget')),
  price_elasticity numeric,
  market_average_price numeric,
  recommended_price numeric,
  price_opportunity_percent numeric,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, analysis_date)
);

-- Dynamic pricing recommendations
CREATE TABLE market_intelligence.dynamic_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  current_price numeric,
  recommended_price numeric,
  price_change_percent numeric,
  pricing_trigger text, -- 'demand_surge', 'competition', 'inventory_high', 'inventory_low', 'seasonal'
  trigger_confidence numeric CHECK (trigger_confidence >= 0 AND trigger_confidence <= 100),
  expected_volume_impact_percent numeric,
  expected_revenue_impact_percent numeric,
  validity_period_hours integer,
  recommendation_date timestamp,
  expiration_date timestamp,
  implementation_status text CHECK (implementation_status IN ('pending', 'approved', 'active', 'expired', 'rejected')),
  created_at timestamp DEFAULT now()
);

-- Margin analysis by product
CREATE TABLE market_intelligence.margin_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  product_name text,
  current_price numeric,
  cogs numeric,
  current_margin_percent numeric,
  competitor_estimated_margin_percent numeric,
  target_margin_percent numeric,
  margin_gap_percent numeric,
  volume_at_current_price integer,
  volume_at_target_price integer,
  revenue_at_current_price numeric,
  revenue_at_target_price numeric,
  break_even_volume integer,
  profit_at_current_volume numeric,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, analysis_date)
);

-- Pricing strategy scenarios
CREATE TABLE market_intelligence.pricing_scenarios (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  scenario_name text,
  scenario_type text CHECK (scenario_type IN ('cost_plus', 'value_based', 'competitive', 'penetration', 'skimming', 'psychological')),
  product_code text,
  scenario_price numeric,
  expected_volume_change_percent numeric,
  expected_market_share_change_percent numeric,
  expected_revenue_change numeric,
  expected_profit_change numeric,
  margin_percent numeric,
  payback_period_months integer,
  risk_level text CHECK (risk_level IN ('low', 'medium', 'high')),
  scenario_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Competitor price monitoring alert
CREATE TABLE market_intelligence.price_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  product_code text,
  alert_type text CHECK (alert_type IN ('price_drop', 'price_increase', 'threshold_breach', 'trend_change')),
  previous_price numeric,
  current_price numeric,
  price_change_percent numeric,
  alert_threshold_percent numeric,
  severity_level text CHECK (severity_level IN ('critical', 'high', 'medium', 'low')),
  alert_date timestamp,
  acknowledged boolean DEFAULT false,
  action_taken text,
  created_at timestamp DEFAULT now()
);

-- Margin optimization opportunities
CREATE TABLE market_intelligence.margin_optimization (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  optimization_type text CHECK (optimization_type IN ('price_increase', 'cost_reduction', 'mix_shift', 'volume_increase', 'feature_bundling')),
  product_code text,
  current_margin_numeric,
  target_margin_numeric,
  margin_improvement_numeric,
  implementation_difficulty text, -- 'easy', 'medium', 'hard'
  time_to_implement_weeks integer,
  one_time_cost numeric,
  annual_margin_impact numeric,
  success_probability_percent numeric,
  priority_rank integer,
  recommendation_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Price sensitivity analysis
CREATE TABLE market_intelligence.price_sensitivity (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  segment_name text,
  elasticity_coefficient numeric,
  elasticity_category text CHECK (elasticity_category IN ('elastic', 'inelastic', 'unit_elastic')),
  acceptable_price_range_low numeric,
  acceptable_price_range_high numeric,
  willingness_to_pay_premium numeric,
  price_perception_score numeric,
  value_perception_score numeric,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, segment_id, analysis_date)
);

-- Promotional pricing simulation
CREATE TABLE market_intelligence.promotional_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  promotion_name text,
  product_code text,
  base_price numeric,
  promotional_price numeric,
  discount_percent numeric,
  promotion_duration_days integer,
  expected_volume_lift_percent numeric,
  expected_customer_acquisition integer,
  estimated_revenue_lift numeric,
  estimated_profit_lift numeric,
  cannibalization_risk_percent numeric,
  roi_percent numeric,
  launch_date date,
  created_at timestamp DEFAULT now()
);

-- Revenue impact analysis
CREATE TABLE market_intelligence.revenue_impact (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  change_scenario text,
  baseline_revenue numeric,
  projected_revenue numeric,
  revenue_change_percent numeric,
  volume_impact_percent numeric,
  price_impact_percent numeric,
  mix_impact_percent numeric,
  implementation_cost numeric,
  net_income_impact numeric,
  payback_months integer,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Indexes
CREATE INDEX idx_pricing_analysis_positioning ON market_intelligence.pricing_analysis(price_positioning);
CREATE INDEX idx_dynamic_pricing_trigger ON market_intelligence.dynamic_pricing(pricing_trigger);
CREATE INDEX idx_margin_analysis_gap ON market_intelligence.margin_analysis(margin_gap_percent DESC);
CREATE INDEX idx_pricing_scenarios_type ON market_intelligence.pricing_scenarios(scenario_type);
CREATE INDEX idx_price_alerts_severity ON market_intelligence.price_alerts(severity_level);
CREATE INDEX idx_margin_opt_rank ON market_intelligence.margin_optimization(priority_rank);
CREATE INDEX idx_price_sensitivity_elasticity ON market_intelligence.price_sensitivity(elasticity_category);
CREATE INDEX idx_promotional_roi ON market_intelligence.promotional_pricing(roi_percent DESC);

-- RLS policies
ALTER TABLE market_intelligence.pricing_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.dynamic_pricing ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.margin_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.pricing_scenarios ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.price_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.margin_optimization ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.price_sensitivity ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.promotional_pricing ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.revenue_impact ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_pricing_analysis" ON market_intelligence.pricing_analysis FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_dynamic_pricing" ON market_intelligence.dynamic_pricing FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_margin_analysis" ON market_intelligence.margin_analysis FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_pricing_scenarios" ON market_intelligence.pricing_scenarios FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_price_alerts" ON market_intelligence.price_alerts FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_margin_opt" ON market_intelligence.margin_optimization FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_price_sensitivity" ON market_intelligence.price_sensitivity FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_promotional" ON market_intelligence.promotional_pricing FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_revenue_impact" ON market_intelligence.revenue_impact FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.pricing_analysis TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.dynamic_pricing TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.margin_analysis TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.pricing_scenarios TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.price_alerts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.margin_optimization TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.price_sensitivity TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.promotional_pricing TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.revenue_impact TO authenticated;
