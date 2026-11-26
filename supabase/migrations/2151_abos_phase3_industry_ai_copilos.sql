-- GODMODE ABOS PHASE 3: INDUSTRY AI CO-PILOTS (2151-2250)
-- Function-specific AI advisors (CFO, CMO, COO, CPO) trained on industry data

CREATE SCHEMA IF NOT EXISTS abos_copilos;

-- ============================================================================
-- PHASE 3: INDUSTRY AI CO-PILOTS
-- ============================================================================

-- Main copilot configuration
CREATE TABLE abos_copilos.copilot_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Copilot details
  copilot_name VARCHAR NOT NULL, -- 'CFO', 'CMO', 'COO', 'CPO'
  display_name VARCHAR, -- "Chief Financial Officer"
  description TEXT,

  -- Industry configuration
  industry_code VARCHAR NOT NULL,
  country_code VARCHAR NOT NULL,

  -- Expertise level
  expertise_domains TEXT[] NOT NULL, -- ['cash_forecasting', 'pricing', 'tax_strategy']
  confidence_scores JSONB, -- {cash_forecasting: 0.95, pricing: 0.87}

  -- AI model configuration
  model_version VARCHAR DEFAULT 'haiku-5.5',
  temperature NUMERIC DEFAULT 0.7,
  reasoning_enabled BOOLEAN DEFAULT true,

  -- Customization
  communication_style VARCHAR DEFAULT 'professional', -- 'casual', 'professional', 'executive'
  language VARCHAR DEFAULT 'en',

  -- Activation
  enabled BOOLEAN DEFAULT true,
  activation_date TIMESTAMP DEFAULT now(),
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_copilot_tenant ON abos_copilos.copilot_profiles(tenant_id);

-- Copilot insights: AI-generated recommendations
CREATE TABLE abos_copilos.copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  copilot_profile_id UUID NOT NULL REFERENCES abos_copilos.copilot_profiles(id),

  -- Insight details
  insight_title TEXT NOT NULL,
  insight_summary TEXT NOT NULL,
  detailed_analysis JSONB, -- Full reasoning from AI

  -- Insight type
  insight_type VARCHAR NOT NULL, -- 'recommendation', 'alert', 'opportunity', 'warning'
  priority_level INT DEFAULT 1, -- 1=low, 2=medium, 3=high, 4=urgent

  -- Business impact
  estimated_impact JSONB, -- {cash: 50000, arr: 120000, risk: 2, timeline_days: 14}

  -- Recommendation action
  recommended_action TEXT,
  action_parameters JSONB, -- Specific params for execution

  -- AI metadata
  reasoning_chain JSONB, -- Step-by-step reasoning
  data_sources TEXT[], -- Which tables/metrics were used
  model_version VARCHAR,
  confidence_score NUMERIC, -- 0-1

  -- User interaction
  status VARCHAR DEFAULT 'available', -- available, viewed, implemented, dismissed
  viewed_at TIMESTAMP,
  implemented_at TIMESTAMP,
  implementation_feedback TEXT,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_copilot_insights_tenant ON abos_copilos.copilot_insights(tenant_id);
CREATE INDEX idx_copilot_insights_priority ON abos_copilos.copilot_insights(priority_level DESC);

-- CFO (Chief Financial Officer) Co-Pilot specific insights
CREATE TABLE abos_copilos.cfo_copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID NOT NULL REFERENCES abos_copilos.copilot_insights(id) ON DELETE CASCADE,

  -- Cash flow specific
  cash_forecast_30d NUMERIC,
  cash_forecast_90d NUMERIC,
  runway_days_at_current_burn INT,

  -- Pricing & revenue
  pricing_strategy_recommendation TEXT,
  pricing_elasticity JSONB, -- {price_increase_10pct: revenue_increase_8pct}

  -- Tax & compliance
  tax_exposure NUMERIC,
  tax_bracket_distance NUMERIC, -- Days until next bracket
  recommended_tax_strategy TEXT,

  -- Payroll planning
  payroll_forecast_6mo JSONB,
  hiring_recommendation TEXT,

  created_at TIMESTAMP DEFAULT now()
);

-- CMO (Chief Marketing Officer) Co-Pilot specific insights
CREATE TABLE abos_copilos.cmo_copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID NOT NULL REFERENCES abos_copilos.copilot_insights(id) ON DELETE CASCADE,

  -- Channel analysis
  channel_analysis JSONB, -- {tiktok: {roi: 3.2, volume: 45000}, instagram: {roi: 1.8, volume: 32000}}
  recommended_channel_mix TEXT,
  budget_reallocation_plan JSONB,

  -- Campaign recommendations
  campaign_type_recommended VARCHAR,
  campaign_timing TEXT,
  campaign_budget NUMERIC,

  -- Pricing & positioning
  competitive_positioning TEXT,
  pricing_message TEXT,

  -- Customer segmentation
  high_value_segment_tactics TEXT,
  churn_prevention_tactics TEXT,

  created_at TIMESTAMP DEFAULT now()
);

-- COO (Chief Operations Officer) Co-Pilot specific insights
CREATE TABLE abos_copilos.coo_copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID NOT NULL REFERENCES abos_copilos.copilot_insights(id) ON DELETE CASCADE,

  -- Crew optimization
  crew_analysis JSONB, -- {high_revenue_routes: 2, low_revenue_routes: 3, idle_crew: 1}
  crew_reallocation_plan JSONB,
  hiring_recommendation TEXT,

  -- Vendor optimization
  vendor_analysis JSONB,
  vendor_switch_recommendation TEXT,
  renegotiation_opportunity TEXT,

  -- Inventory management
  inventory_optimization TEXT,
  inventory_holding_cost_annual NUMERIC,

  -- Process automation
  automation_opportunity TEXT,
  automation_roi NUMERIC,
  implementation_complexity VARCHAR, -- 'easy', 'medium', 'hard'

  created_at TIMESTAMP DEFAULT now()
);

-- CPO (Chief Product Officer) Co-Pilot specific insights
CREATE TABLE abos_copilos.cpo_copilot_insights (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_insight_id UUID NOT NULL REFERENCES abos_copilos.copilot_insights(id) ON DELETE CASCADE,

  -- Feature recommendations
  customer_requested_features TEXT[],
  feature_priority_score JSONB, -- {feature_1: 85, feature_2: 72}

  -- Service bundling
  bundle_opportunity TEXT,
  bundle_pricing NUMERIC,
  bundle_expected_adoption NUMERIC, -- 0-1

  -- Competitive analysis
  competitor_feature TEXT,
  defensive_response TEXT,

  -- Market expansion
  adjacent_market_opportunity TEXT,
  market_size_estimate NUMERIC,
  entry_strategy TEXT,

  created_at TIMESTAMP DEFAULT now()
);

-- Copilot conversation history (for context continuity)
CREATE TABLE abos_copilos.copilot_conversations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  copilot_profile_id UUID NOT NULL REFERENCES abos_copilos.copilot_profiles(id),

  user_id UUID REFERENCES auth.users(id),

  -- Conversation metadata
  conversation_title TEXT,
  conversation_summary TEXT,

  -- Message history
  messages JSONB NOT NULL DEFAULT '[]'::jsonb, -- [{role: 'user'|'assistant', content: '...', timestamp: '...'}]

  -- Outcomes
  actions_taken TEXT[],

  created_at TIMESTAMP DEFAULT now(),
  ended_at TIMESTAMP
);

CREATE INDEX idx_conversations_tenant ON abos_copilos.copilot_conversations(tenant_id);

-- Grants
GRANT ALL ON abos_copilos.copilot_profiles TO authenticated;
GRANT ALL ON abos_copilos.copilot_insights TO authenticated;
GRANT ALL ON abos_copilos.cfo_copilot_insights TO authenticated;
GRANT ALL ON abos_copilos.cmo_copilot_insights TO authenticated;
GRANT ALL ON abos_copilos.coo_copilot_insights TO authenticated;
GRANT ALL ON abos_copilos.cpo_copilot_insights TO authenticated;
GRANT ALL ON abos_copilos.copilot_conversations TO authenticated;

-- Enable RLS
ALTER TABLE abos_copilos.copilot_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.cfo_copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.cmo_copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.coo_copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.cpo_copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos_copilos.copilot_conversations ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users see own copilot profiles" ON abos_copilos.copilot_profiles
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

CREATE POLICY "Users see own insights" ON abos_copilos.copilot_insights
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

CREATE POLICY "Users see own conversations" ON abos_copilos.copilot_conversations
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

-- Function: Get copilot recommendations by priority
CREATE OR REPLACE FUNCTION abos_copilos.get_copilot_recommendations(
  p_tenant_id UUID,
  p_min_priority INT DEFAULT 2,
  p_limit INT DEFAULT 5
)
RETURNS TABLE (
  insight_id UUID,
  copilot_name VARCHAR,
  title TEXT,
  summary TEXT,
  priority INT,
  estimated_impact JSONB,
  recommended_action TEXT
)
LANGUAGE SQL
STABLE
AS $$
  SELECT
    ci.id,
    cp.display_name,
    ci.insight_title,
    ci.insight_summary,
    ci.priority_level,
    ci.estimated_impact,
    ci.recommended_action
  FROM abos_copilos.copilot_insights ci
  JOIN abos_copilos.copilot_profiles cp ON ci.copilot_profile_id = cp.id
  WHERE ci.tenant_id = p_tenant_id
    AND ci.priority_level >= p_min_priority
    AND ci.status = 'available'
  ORDER BY ci.priority_level DESC, ci.created_at DESC
  LIMIT p_limit;
$$;

-- Function: Initialize co-pilots for a tenant
CREATE OR REPLACE FUNCTION abos_copilos.initialize_copilots(
  p_tenant_id UUID,
  p_industry_code VARCHAR,
  p_country_code VARCHAR
)
RETURNS VOID
LANGUAGE SQL
AS $$
  INSERT INTO abos_copilos.copilot_profiles (
    tenant_id, copilot_name, display_name, description,
    industry_code, country_code, expertise_domains
  ) VALUES
    (p_tenant_id, 'CFO', 'Chief Financial Officer', 'Your AI-powered financial advisor',
     p_industry_code, p_country_code, ARRAY['cash_forecasting', 'pricing', 'tax_strategy', 'payroll']),
    (p_tenant_id, 'CMO', 'Chief Marketing Officer', 'Your AI-powered marketing advisor',
     p_industry_code, p_country_code, ARRAY['channel_strategy', 'pricing_messaging', 'customer_acquisition']),
    (p_tenant_id, 'COO', 'Chief Operations Officer', 'Your AI-powered operations advisor',
     p_industry_code, p_country_code, ARRAY['crew_optimization', 'vendor_strategy', 'inventory_management']),
    (p_tenant_id, 'CPO', 'Chief Product Officer', 'Your AI-powered product advisor',
     p_industry_code, p_country_code, ARRAY['feature_prioritization', 'bundling', 'market_expansion']);
$$;
