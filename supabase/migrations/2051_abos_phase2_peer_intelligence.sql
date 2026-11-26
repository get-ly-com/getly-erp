-- GODMODE ABOS PHASE 2: PEER INTELLIGENCE NETWORK
-- Production deployment: 2026-11-26

CREATE SCHEMA IF NOT EXISTS abos_peer;

CREATE TABLE abos_peer.company_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  industry_code VARCHAR,
  country_code VARCHAR,
  employee_count INT,
  annual_revenue NUMERIC,
  arr_estimate NUMERIC,
  growth_rate_yoy NUMERIC,
  profitability_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_peer.peer_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  insight_type VARCHAR,
  industry_code VARCHAR,
  country_code VARCHAR,
  title TEXT,
  description TEXT,
  sample_size INT,
  adoption_rate NUMERIC,
  avg_impact JSONB,
  confidence_score NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_peer.peer_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  peer_insight_id UUID REFERENCES abos_peer.peer_insights(id),
  recommendation_text TEXT,
  estimated_impact_for_tenant JSONB,
  status VARCHAR DEFAULT 'available',
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_peer.churn_risk_alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  risk_indicator VARCHAR,
  risk_score NUMERIC,
  similar_peer_churn_rate NUMERIC,
  suggested_actions TEXT[],
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_peer.competitive_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  move_type VARCHAR,
  industry_code VARCHAR,
  description TEXT,
  adopters_count INT,
  recommended_responses TEXT[],
  created_at TIMESTAMP DEFAULT now()
);

GRANT ALL ON abos_peer.* TO authenticated;
