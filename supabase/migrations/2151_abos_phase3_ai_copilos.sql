-- GODMODE ABOS PHASE 3: INDUSTRY AI CO-PILOTS
-- Production deployment: 2026-11-26

CREATE SCHEMA IF NOT EXISTS abos_copilos;

CREATE TABLE abos_copilos.copilot_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  copilot_name VARCHAR,
  display_name VARCHAR,
  industry_code VARCHAR,
  country_code VARCHAR,
  expertise_domains TEXT[],
  enabled BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  copilot_profile_id UUID REFERENCES abos_copilos.copilot_profiles(id),
  insight_title TEXT,
  insight_summary TEXT,
  insight_type VARCHAR,
  priority_level INT,
  estimated_impact JSONB,
  recommended_action TEXT,
  confidence_score NUMERIC,
  status VARCHAR DEFAULT 'available',
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.cfo_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID REFERENCES abos_copilos.copilot_insights(id),
  cash_forecast_30d NUMERIC,
  pricing_strategy_recommendation TEXT,
  tax_exposure NUMERIC,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.cmo_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID REFERENCES abos_copilos.copilot_insights(id),
  channel_analysis JSONB,
  recommended_channel_mix TEXT,
  budget_reallocation_plan JSONB,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.coo_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID REFERENCES abos_copilos.copilot_insights(id),
  crew_analysis JSONB,
  vendor_recommendation TEXT,
  inventory_optimization TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.cpo_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID REFERENCES abos_copilos.copilot_insights(id),
  feature_recommendations TEXT[],
  bundle_opportunity TEXT,
  market_expansion_strategy TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE abos_copilos.conversations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  copilot_profile_id UUID REFERENCES abos_copilos.copilot_profiles(id),
  conversation_title TEXT,
  messages JSONB DEFAULT '[]'::jsonb,
  created_at TIMESTAMP DEFAULT now()
);

GRANT ALL ON abos_copilos.* TO authenticated;
