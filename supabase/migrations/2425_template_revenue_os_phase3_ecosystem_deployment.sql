-- Template Revenue OS - Phase 3: Ecosystem Deployment & Network Learning

-- ============================================
-- TRACK 4 Expanded: Ecosystem Orchestration
-- ============================================

CREATE TABLE core.template_ecosystem_deployments (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  deployed_at TIMESTAMPTZ,

  -- Deployment source
  sharing_id BIGINT NOT NULL REFERENCES core.template_ecosystem_sharing(id),
  source_company_id UUID NOT NULL REFERENCES public.companies(id),
  source_mutation_id BIGINT REFERENCES core.template_mutations(id),

  -- Recipient
  recipient_company_id UUID NOT NULL REFERENCES public.companies(id),

  -- Deployment customization
  customizations_applied JSONB,
  localization_applied BOOLEAN,
  compliance_checked BOOLEAN,

  -- Performance tracking
  impressions INT DEFAULT 0,
  clicks INT DEFAULT 0,
  conversions INT DEFAULT 0,
  revenue NUMERIC(15,2) DEFAULT 0,

  -- Comparison metrics
  source_conversion_rate NUMERIC(5,3),
  recipient_conversion_rate NUMERIC(5,3),
  recipient_revenue_lift NUMERIC(5,2), -- improvement vs. baseline

  -- Attribution
  attribution_model TEXT DEFAULT 'shared_dna', -- 'shared_dna', 'direct_clone', 'inspired'

  -- Lifecycle
  status TEXT DEFAULT 'active' CHECK (status IN ('pending', 'active', 'paused', 'archived')),
  pause_reason TEXT,
  paused_at TIMESTAMPTZ,

  INDEX idx_source_recipient (source_company_id, recipient_company_id),
  INDEX idx_recipient_conversion (recipient_conversion_rate DESC),
  INDEX idx_status (status)
);

CREATE TABLE core.template_ecosystem_network_graph (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  -- Network edge
  source_company_id UUID NOT NULL REFERENCES public.companies(id),
  recipient_company_id UUID NOT NULL REFERENCES public.companies(id),

  -- Relationship type
  relationship_type TEXT CHECK (relationship_type IN ('direct_sharing', 'industry_peer', 'geographic_cluster', 'performance_tier')),

  -- Strength of connection
  shared_templates_count INT DEFAULT 0,
  avg_lift_pct NUMERIC(5,2),
  network_effect_multiplier NUMERIC(4,2), -- 1.2 = 20% boost from network

  -- Learning flow
  learnings_shared INT DEFAULT 0,
  bidirectional BOOLEAN DEFAULT FALSE,

  UNIQUE(source_company_id, recipient_company_id),
  INDEX idx_source_company (source_company_id),
  INDEX idx_recipient_company (recipient_company_id)
);

CREATE TABLE core.template_ecosystem_market_clusters (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Cluster definition
  cluster_name TEXT,
  industry_id BIGINT REFERENCES core.ind_industries(id),
  country_code CHAR(2) REFERENCES core.country_codes(code),

  -- Members
  member_companies UUID[],
  member_count INT,

  -- Cluster performance
  avg_conversion_rate NUMERIC(5,3),
  avg_revenue_per_visitor NUMERIC(10,2),
  performance_tier TEXT, -- 'top_10pct', 'top_25pct', 'median', 'developing'

  -- Winning DNA for this cluster
  dominant_patterns BIGINT[], -- pattern IDs that define this cluster
  dominant_design_configs BIGINT[],

  -- Cross-pollination
  templates_shared_internally INT DEFAULT 0,
  avg_lift_from_sharing NUMERIC(5,2),

  -- Trend detection
  trending_patterns JSONB,
  emerging_opportunities JSONB,

  UNIQUE(industry_id, country_code)
);

CREATE TABLE core.template_ecosystem_recommendations (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  expires_at TIMESTAMPTZ,

  -- For company
  for_company_id UUID NOT NULL REFERENCES public.companies(id),

  -- Recommendation
  recommendation_type TEXT CHECK (recommendation_type IN ('template_clone', 'pattern_adopt', 'design_adapt', 'ab_test_suggested')),
  recommended_mutation_id BIGINT REFERENCES core.template_mutations(id),
  recommended_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),

  -- Source of recommendation
  source_type TEXT, -- 'cluster_leader', 'direct_peer', 'ai_analysis', 'trend_detection'
  source_company_id UUID REFERENCES public.companies(id),

  -- Confidence & reasoning
  confidence_score NUMERIC(3,2),
  reasoning TEXT,
  predicted_lift_pct NUMERIC(5,2),
  predicted_revenue_lift NUMERIC(15,2),

  -- Engagement
  recommended_at TIMESTAMPTZ DEFAULT now(),
  clicked_at TIMESTAMPTZ,
  adopted_at TIMESTAMPTZ,

  status TEXT DEFAULT 'recommended' CHECK (status IN ('recommended', 'viewed', 'adopted', 'declined', 'expired')),

  INDEX idx_for_company (for_company_id),
  INDEX idx_confidence_score (confidence_score DESC),
  INDEX idx_status (status)
);

CREATE TABLE core.template_ecosystem_learning_log (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Learning event
  learning_type TEXT CHECK (learning_type IN ('network_winning_pattern', 'cluster_trend', 'cross_industry_pattern', 'seasonal_pattern', 'failed_pattern')),

  -- What was learned
  pattern_id BIGINT REFERENCES core.template_dna_patterns(id),

  -- Who learned it
  companies_affected UUID[],

  -- Proof
  sample_size INT,
  confidence_level NUMERIC(3,2),
  avg_lift_pct NUMERIC(5,2),

  -- Application
  ready_for_deployment BOOLEAN DEFAULT FALSE,
  deployment_scope TEXT, -- 'global', 'industry', 'cluster', 'pilot'

  INDEX idx_learning_type (learning_type),
  INDEX idx_created_at (created_at DESC)
);

CREATE TABLE core.template_ecosystem_incentives (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Company
  company_id UUID NOT NULL REFERENCES public.companies(id),

  -- Incentive type
  incentive_type TEXT NOT NULL CHECK (incentive_type IN ('revenue_sharing', 'feature_unlock', 'discount', 'badge', 'leaderboard')),

  -- Terms
  incentive_description TEXT,
  incentive_value NUMERIC(15,2),
  incentive_currency CHAR(3),

  -- Trigger
  trigger_condition TEXT, -- e.g., "share_template_adopted_10x"
  trigger_metric_name TEXT,
  trigger_metric_target INT,

  -- Status
  earned_date TIMESTAMPTZ,
  claimed_date TIMESTAMPTZ,

  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'earned', 'claimed', 'expired')),

  INDEX idx_company_id (company_id),
  INDEX idx_status (status)
);

-- ============================================
-- Integration & External Data
-- ============================================

CREATE TABLE core.template_external_sources (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  last_synced TIMESTAMPTZ,

  -- Integration
  integration_type TEXT NOT NULL CHECK (integration_type IN ('linkedin', 'crunchbase', 'shopify', 'google_ads', 'facebook_ads', 'custom_webhook')),
  integration_key TEXT,

  -- Auth
  api_key TEXT ENCRYPTED, -- store securely
  webhook_url TEXT,

  -- Configuration
  config JSONB, -- type-specific config

  -- Status
  is_active BOOLEAN DEFAULT TRUE,
  last_error TEXT,
  consecutive_errors INT DEFAULT 0,

  -- Rate limits
  daily_limit INT,
  daily_used INT DEFAULT 0,
  daily_reset_at TIMESTAMPTZ,

  INDEX idx_integration_type (integration_type)
);

CREATE TABLE core.template_extraction_jobs (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,

  -- Job metadata
  job_type TEXT CHECK (job_type IN ('winner_extraction', 'pattern_learning', 'ecosystem_sync', 'recommendation_generation')),
  source_id BIGINT REFERENCES core.template_external_sources(id),

  -- Parameters
  parameters JSONB,

  -- Results
  records_processed INT DEFAULT 0,
  records_created INT DEFAULT 0,
  records_updated INT DEFAULT 0,

  -- Status
  status TEXT DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed', 'retry')),
  error_message TEXT,

  -- Retry
  attempt_count INT DEFAULT 1,
  next_retry_at TIMESTAMPTZ,

  INDEX idx_job_type (job_type),
  INDEX idx_status (status),
  INDEX idx_created_at (created_at DESC)
);

-- ============================================
-- Grants
-- ============================================

GRANT SELECT, INSERT, UPDATE ON core.template_ecosystem_deployments TO authenticated;
GRANT SELECT ON core.template_ecosystem_network_graph TO authenticated;
GRANT SELECT ON core.template_ecosystem_market_clusters TO authenticated;
GRANT SELECT ON core.template_ecosystem_recommendations TO authenticated;
GRANT SELECT ON core.template_ecosystem_learning_log TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_ecosystem_incentives TO authenticated;
GRANT SELECT ON core.template_external_sources TO authenticated;
GRANT SELECT ON core.template_extraction_jobs TO authenticated;

-- ============================================
-- RLS Policies
-- ============================================

ALTER TABLE core.template_ecosystem_deployments ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_ecosystem_network_graph ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_ecosystem_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_ecosystem_incentives ENABLE ROW LEVEL SECURITY;

CREATE POLICY "ecosystem_deployments_view" ON core.template_ecosystem_deployments
  FOR SELECT USING (
    source_company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text)
    OR recipient_company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text)
  );

CREATE POLICY "ecosystem_recommendations_view" ON core.template_ecosystem_recommendations
  FOR SELECT USING (
    for_company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text)
  );

CREATE POLICY "ecosystem_recommendations_update" ON core.template_ecosystem_recommendations
  FOR UPDATE USING (
    for_company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text)
  );

CREATE POLICY "ecosystem_incentives_view" ON core.template_ecosystem_incentives
  FOR SELECT USING (
    company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text)
  );
