-- 5103: Market Intelligence Engine - Market Gaps & Opportunity Analysis
-- Identify untapped segments, underserved niches, and growth opportunities

-- Market gaps
CREATE TABLE market_intelligence.market_gaps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  gap_name text,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  geography text,
  demographic_profile jsonb, -- {"age": "25-45", "income": "medium", "region": "urban"}
  current_coverage_percent numeric,
  gap_size_potential_revenue numeric,
  unserved_customer_count integer,
  competitor_coverage_percent numeric,
  gap_attractiveness_score numeric CHECK (gap_attractiveness_score >= 0 AND gap_attractiveness_score <= 100),
  entry_barriers text, -- 'high', 'medium', 'low'
  required_investment numeric,
  time_to_profitability_months integer,
  priority_level text CHECK (priority_level IN ('critical', 'high', 'medium', 'low')),
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Underserved segments
CREATE TABLE market_intelligence.underserved_segments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_name text,
  segment_code text,
  current_suppliers integer,
  unmet_needs jsonb, -- ["feature_1", "feature_2", ...]
  average_satisfaction_score numeric,
  willingness_to_pay_premium numeric CHECK (willingness_to_pay_premium >= 0 AND willingness_to_pay_premium <= 100),
  estimated_market_size numeric,
  currency text DEFAULT 'USD',
  growth_potential_percent numeric,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, segment_code, analysis_date)
);

-- Product opportunity analysis
CREATE TABLE market_intelligence.product_opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  opportunity_name text,
  opportunity_type text CHECK (opportunity_type IN ('new_product', 'line_extension', 'geographic', 'feature', 'pricing')),
  target_segment text,
  target_geography text,
  estimated_market_size numeric,
  our_potential_share_percent numeric,
  estimated_revenue_year1 numeric,
  estimated_revenue_year3 numeric,
  required_development_investment numeric,
  required_marketing_investment numeric,
  expected_roi_percent numeric,
  time_to_market_months integer,
  competitive_advantage text,
  risk_factors jsonb,
  success_probability_percent numeric,
  priority_rank integer,
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Market trend analysis
CREATE TABLE market_intelligence.market_trends (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  trend_name text,
  trend_category text, -- 'technology', 'consumer_behavior', 'regulatory', 'environmental', 'economic'
  impact_on_market_percent numeric,
  adoption_rate numeric,
  time_until_mainstream_months integer,
  affected_segments jsonb,
  winners jsonb, -- ["company_1", "company_2"]
  losers jsonb,
  our_position text, -- 'leader', 'early_adopter', 'follower', 'laggard'
  recommended_actions jsonb,
  trend_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Niche opportunity matrix
CREATE TABLE market_intelligence.niche_opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  niche_name text,
  niche_description text,
  current_market_size numeric,
  growth_rate_percent numeric,
  entry_ease_score numeric CHECK (entry_ease_score >= 0 AND entry_ease_score <= 100),
  profitability_potential numeric CHECK (profitability_potential >= 0 AND profitability_potential <= 100),
  competition_level text CHECK (competition_level IN ('intense', 'moderate', 'light', 'none')),
  number_of_competitors integer,
  barrier_to_entry text,
  our_competitive_advantages jsonb,
  required_capabilities jsonb,
  estimated_roi_months integer,
  attractiveness_score numeric CHECK (attractiveness_score >= 0 AND attractiveness_score <= 100),
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Geographic expansion opportunities
CREATE TABLE market_intelligence.geographic_opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  country_code text,
  country_name text,
  market_size numeric,
  growth_rate_percent numeric,
  our_current_presence boolean,
  our_market_share_percent numeric,
  top_competitors jsonb,
  regulatory_environment text, -- 'favorable', 'neutral', 'challenging', 'restricted'
  import_tariffs_percent numeric,
  local_partnerships_available boolean,
  distribution_infrastructure_rating numeric,
  consumer_purchasing_power numeric,
  digital_penetration_percent numeric,
  entry_strategy text,
  estimated_investment numeric,
  time_to_profitability_months integer,
  priority_score numeric CHECK (priority_score >= 0 AND priority_score <= 100),
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, country_code, analysis_date)
);

-- Feature gap analysis
CREATE TABLE market_intelligence.feature_gaps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  feature_name text,
  feature_category text,
  competitor_adoption_percent numeric,
  customer_demand_score numeric CHECK (customer_demand_score >= 0 AND customer_demand_score <= 100),
  our_capability text CHECK (our_capability IN ('have', 'developing', 'planned', 'not_planned')),
  implementation_complexity text, -- 'easy', 'medium', 'hard'
  estimated_dev_cost numeric,
  estimated_market_impact_percent numeric,
  priority_level text CHECK (priority_level IN ('critical', 'high', 'medium', 'low')),
  feature_lifecycle_stage text, -- 'emerging', 'mainstream', 'mature', 'declining'
  analysis_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Customer need assessment
CREATE TABLE market_intelligence.customer_needs_assessment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  need_category text,
  need_statement text,
  current_satisfaction_percent numeric,
  importance_weight numeric,
  fulfillment_gaps jsonb, -- ["gap_1", "gap_2"]
  willingness_to_pay_increase numeric,
  adoption_barrier text,
  number_of_customers_affected integer,
  collection_method text, -- 'survey', 'interviews', 'reviews', 'support_tickets'
  assessment_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Indexes
CREATE INDEX idx_market_gaps_score ON market_intelligence.market_gaps(gap_attractiveness_score DESC);
CREATE INDEX idx_underserved_growth ON market_intelligence.underserved_segments(growth_potential_percent DESC);
CREATE INDEX idx_product_opps_roi ON market_intelligence.product_opportunities(expected_roi_percent DESC);
CREATE INDEX idx_market_trends_impact ON market_intelligence.market_trends(impact_on_market_percent DESC);
CREATE INDEX idx_niche_attractiveness ON market_intelligence.niche_opportunities(attractiveness_score DESC);
CREATE INDEX idx_geographic_priority ON market_intelligence.geographic_opportunities(priority_score DESC);
CREATE INDEX idx_feature_gaps_priority ON market_intelligence.feature_gaps(priority_level);
CREATE INDEX idx_customer_needs_importance ON market_intelligence.customer_needs_assessment(importance_weight DESC);

-- RLS policies
ALTER TABLE market_intelligence.market_gaps ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.underserved_segments ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.product_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.market_trends ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.niche_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.geographic_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.feature_gaps ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.customer_needs_assessment ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_gaps" ON market_intelligence.market_gaps FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_underserved" ON market_intelligence.underserved_segments FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_product_opps" ON market_intelligence.product_opportunities FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_trends" ON market_intelligence.market_trends FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_niche" ON market_intelligence.niche_opportunities FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_geographic" ON market_intelligence.geographic_opportunities FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_feature_gaps" ON market_intelligence.feature_gaps FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_customer_needs" ON market_intelligence.customer_needs_assessment FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.market_gaps TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.underserved_segments TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.product_opportunities TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.market_trends TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.niche_opportunities TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.geographic_opportunities TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.feature_gaps TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.customer_needs_assessment TO authenticated;
