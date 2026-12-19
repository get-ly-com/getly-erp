-- 5105: Market Intelligence Engine - Scoring & Ranking Engines
-- Opportunity scoring, threat scoring, priority ranking

-- Opportunity scoring matrix
CREATE TABLE market_intelligence.opportunity_scores (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  opportunity_id uuid,
  opportunity_type text, -- 'product', 'geographic', 'segment', 'feature', 'channel'
  market_size_score numeric CHECK (market_size_score >= 0 AND market_size_score <= 100),
  growth_potential_score numeric CHECK (growth_potential_score >= 0 AND growth_potential_score <= 100),
  our_capability_score numeric CHECK (our_capability_score >= 0 AND our_capability_score <= 100),
  competitive_advantage_score numeric CHECK (competitive_advantage_score >= 0 AND competitive_advantage_score <= 100),
  profitability_score numeric CHECK (profitability_score >= 0 AND profitability_score <= 100),
  ease_of_entry_score numeric CHECK (ease_of_entry_score >= 0 AND ease_of_entry_score <= 100),
  speed_to_market_score numeric CHECK (speed_to_market_score >= 0 AND speed_to_market_score <= 100),
  risk_score numeric CHECK (risk_score >= 0 AND risk_score <= 100),
  strategic_fit_score numeric CHECK (strategic_fit_score >= 0 AND strategic_fit_score <= 100),
  total_opportunity_score numeric CHECK (total_opportunity_score >= 0 AND total_opportunity_score <= 100),
  priority_rank integer,
  recommendation text,
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, opportunity_id, scoring_date)
);

-- Threat scoring
CREATE TABLE market_intelligence.threat_scores (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  threat_id uuid,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  threat_type text, -- 'pricing', 'product', 'market', 'talent', 'partnership'
  likelihood_score numeric CHECK (likelihood_score >= 0 AND likelihood_score <= 100),
  impact_score numeric CHECK (impact_score >= 0 AND impact_score <= 100),
  urgency_score numeric CHECK (urgency_score >= 0 AND urgency_score <= 100),
  visibility_score numeric CHECK (visibility_score >= 0 AND visibility_score <= 100),
  preparedness_score numeric CHECK (preparedness_score >= 0 AND preparedness_score <= 100),
  total_threat_score numeric CHECK (total_threat_score >= 0 AND total_threat_score <= 100),
  threat_level text CHECK (threat_level IN ('critical', 'high', 'medium', 'low')),
  mitigation_actions jsonb,
  mitigation_priority integer,
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Market attractiveness scoring
CREATE TABLE market_intelligence.market_attractiveness (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  segment_name text,
  market_size_score numeric CHECK (market_size_score >= 0 AND market_size_score <= 100),
  growth_rate_score numeric CHECK (growth_rate_score >= 0 AND growth_rate_score <= 100),
  profitability_score numeric CHECK (profitability_score >= 0 AND profitability_score <= 100),
  price_sensitivity_score numeric CHECK (price_sensitivity_score >= 0 AND price_sensitivity_score <= 100),
  regulatory_score numeric CHECK (regulatory_score >= 0 AND regulatory_score <= 100),
  total_attractiveness_score numeric CHECK (total_attractiveness_score >= 0 AND total_attractiveness_score <= 100),
  attractiveness_category text CHECK (attractiveness_category IN ('very_attractive', 'attractive', 'neutral', 'unattractive', 'very_unattractive')),
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, segment_id, scoring_date)
);

-- Competitive position scoring
CREATE TABLE market_intelligence.competitive_position (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  segment_name text,
  product_quality_score numeric CHECK (product_quality_score >= 0 AND product_quality_score <= 100),
  price_competitiveness_score numeric CHECK (price_competitiveness_score >= 0 AND price_competitiveness_score <= 100),
  brand_strength_score numeric CHECK (brand_strength_score >= 0 AND brand_strength_score <= 100),
  distribution_score numeric CHECK (distribution_score >= 0 AND distribution_score <= 100),
  customer_service_score numeric CHECK (customer_service_score >= 0 AND customer_service_score <= 100),
  innovation_score numeric CHECK (innovation_score >= 0 AND innovation_score <= 100),
  total_competitive_score numeric CHECK (total_competitive_score >= 0 AND total_competitive_score <= 100),
  competitive_position text CHECK (competitive_position IN ('leader', 'strong', 'average', 'weak', 'very_weak')),
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, segment_id, scoring_date)
);

-- Supplier viability scoring
CREATE TABLE market_intelligence.supplier_viability_score (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  supplier_id uuid,
  supplier_name text,
  financial_stability_score numeric CHECK (financial_stability_score >= 0 AND financial_stability_score <= 100),
  operational_capability_score numeric CHECK (operational_capability_score >= 0 AND operational_capability_score <= 100),
  product_quality_score numeric CHECK (product_quality_score >= 0 AND product_quality_score <= 100),
  price_competitiveness_score numeric CHECK (price_competitiveness_score >= 0 AND price_competitiveness_score <= 100),
  relationship_stability_score numeric CHECK (relationship_stability_score >= 0 AND relationship_stability_score <= 100),
  innovation_score numeric CHECK (innovation_score >= 0 AND innovation_score <= 100),
  total_viability_score numeric CHECK (total_viability_score >= 0 AND total_viability_score <= 100),
  viability_level text CHECK (viability_level IN ('excellent', 'good', 'acceptable', 'at_risk', 'critical')),
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Market entry feasibility scoring
CREATE TABLE market_intelligence.market_entry_feasibility (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  market_code text,
  market_name text,
  regulatory_ease_score numeric CHECK (regulatory_ease_score >= 0 AND regulatory_ease_score <= 100),
  infrastructure_score numeric CHECK (infrastructure_score >= 0 AND infrastructure_score <= 100),
  local_partnership_score numeric CHECK (local_partnership_score >= 0 AND local_partnership_score <= 100),
  financial_barrier_score numeric CHECK (financial_barrier_score >= 0 AND financial_barrier_score <= 100),
  cultural_fit_score numeric CHECK (cultural_fit_score >= 0 AND cultural_fit_score <= 100),
  competitive_barrier_score numeric CHECK (competitive_barrier_score >= 0 AND competitive_barrier_score <= 100),
  total_feasibility_score numeric CHECK (total_feasibility_score >= 0 AND total_feasibility_score <= 100),
  feasibility_level text CHECK (feasibility_level IN ('highly_feasible', 'feasible', 'challenging', 'difficult', 'very_difficult')),
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, market_code, scoring_date)
);

-- Innovation score
CREATE TABLE market_intelligence.innovation_scoring (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  patent_activity_score numeric CHECK (patent_activity_score >= 0 AND patent_activity_score <= 100),
  r_and_d_investment_score numeric CHECK (r_and_d_investment_score >= 0 AND r_and_d_investment_score <= 100),
  product_launch_score numeric CHECK (product_launch_score >= 0 AND product_launch_score <= 100),
  technology_adoption_score numeric CHECK (technology_adoption_score >= 0 AND technology_adoption_score <= 100),
  total_innovation_score numeric CHECK (total_innovation_score >= 0 AND total_innovation_score <= 100),
  innovation_level text CHECK (innovation_level IN ('pioneer', 'innovator', 'early_adopter', 'follower', 'laggard')),
  scoring_date date NOT NULL,
  created_at timestamp DEFAULT now()
);

-- Indexes
CREATE INDEX idx_opportunity_scores_rank ON market_intelligence.opportunity_scores(priority_rank);
CREATE INDEX idx_threat_scores_level ON market_intelligence.threat_scores(threat_level);
CREATE INDEX idx_market_attractiveness_score ON market_intelligence.market_attractiveness(total_attractiveness_score DESC);
CREATE INDEX idx_competitive_position_score ON market_intelligence.competitive_position(total_competitive_score DESC);
CREATE INDEX idx_supplier_viability_level ON market_intelligence.supplier_viability_score(viability_level);
CREATE INDEX idx_market_entry_feasibility_score ON market_intelligence.market_entry_feasibility(total_feasibility_score DESC);
CREATE INDEX idx_innovation_level ON market_intelligence.innovation_scoring(innovation_level);

-- RLS policies
ALTER TABLE market_intelligence.opportunity_scores ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.threat_scores ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.market_attractiveness ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.competitive_position ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.supplier_viability_score ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.market_entry_feasibility ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.innovation_scoring ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_opportunity_scores" ON market_intelligence.opportunity_scores FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_threat_scores" ON market_intelligence.threat_scores FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_market_attractiveness" ON market_intelligence.market_attractiveness FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_competitive_pos" ON market_intelligence.competitive_position FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_supplier_viability" ON market_intelligence.supplier_viability_score FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_market_entry" ON market_intelligence.market_entry_feasibility FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_innovation" ON market_intelligence.innovation_scoring FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.opportunity_scores TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.threat_scores TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.market_attractiveness TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.competitive_position TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.supplier_viability_score TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.market_entry_feasibility TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.innovation_scoring TO authenticated;
