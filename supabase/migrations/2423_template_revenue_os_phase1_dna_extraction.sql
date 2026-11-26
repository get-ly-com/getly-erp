-- Template Revenue OS - Phase 1: Winner DNA Extraction Engine
-- Migrations 2423-2426 build the complete 10x disruption system

-- TRACK 1: Winner DNA Extraction & Storage
-- ============================================

CREATE TABLE core.template_dna_sources (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  -- Source metadata
  source_type TEXT NOT NULL CHECK (source_type IN ('linkedin', 'crunchbase', 'shopify', 'google_ads', 'facebook_ads', 'customer_upload')),
  source_name TEXT NOT NULL,
  source_url TEXT,
  source_data JSONB, -- raw API response or upload data

  -- Credibility scoring
  credibility_score NUMERIC(3,2) DEFAULT 0.5, -- 0.0-1.0
  performance_rank INT, -- 1 = top performer, 100 = top 100 in category

  -- Industry/Country mapping
  industry_id BIGINT REFERENCES core.ind_industries(id),
  country_code CHAR(2) REFERENCES core.country_codes(code),

  -- Performance metrics from source
  conversion_rate NUMERIC(5,3), -- e.g., 3.45%
  revenue_per_visitor NUMERIC(10,2),
  customer_acquisition_cost NUMERIC(10,2),
  roi_ratio NUMERIC(6,2), -- revenue / spend

  -- Extraction metadata
  extraction_method TEXT, -- 'api_scrape', 'manual_upload', 'ai_analysis'
  extracted_at TIMESTAMPTZ,
  extraction_confidence NUMERIC(3,2),

  -- Versioning
  version INT DEFAULT 1,
  is_deprecated BOOLEAN DEFAULT FALSE,

  -- Multi-tenancy
  tenant_id UUID REFERENCES public.tenants(id),

  INDEX idx_source_type_industry (source_type, industry_id),
  INDEX idx_credibility_score (credibility_score DESC),
  INDEX idx_extraction_at (extracted_at DESC),
  INDEX idx_country_code (country_code)
);

CREATE TABLE core.template_dna_patterns (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Link to source
  source_id BIGINT NOT NULL REFERENCES core.template_dna_sources(id) ON DELETE CASCADE,

  -- Pattern type (what element of winning DNA)
  pattern_type TEXT NOT NULL CHECK (pattern_type IN ('headline', 'subheadline', 'hook', 'cta_text', 'cta_color', 'design_layout', 'copy_tone', 'urgency_trigger', 'social_proof', 'risk_reversal', 'email_subject', 'email_body_rhythm', 'ad_copy', 'ad_visual', 'page_flow', 'form_fields', 'pricing_ladder')),

  -- The actual pattern data
  pattern_content TEXT NOT NULL,
  pattern_metadata JSONB, -- type-specific metadata (e.g., font_family, button_color, etc.)

  -- Performance signal
  conversion_impact NUMERIC(5,2), -- +3.2% = improvement from baseline
  engagement_score NUMERIC(3,2),
  revenue_per_pattern NUMERIC(10,2),

  -- AI-extracted characteristics
  characteristics JSONB, -- {"sentiment": "urgent", "length": "short", "formality": "casual", "language_level": "simple"}
  tags TEXT[], -- ["urgency", "social_proof", "risk_reversal"]

  -- Cross-industry applicability
  applicable_industries BIGINT[],
  applicable_countries CHAR(2)[],

  -- Versioning
  version INT DEFAULT 1,

  INDEX idx_pattern_type (pattern_type),
  INDEX idx_conversion_impact (conversion_impact DESC),
  INDEX idx_source_id (source_id)
);

CREATE TABLE core.template_dna_genealogy (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Parent-child relationship
  parent_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),
  child_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),

  -- How it evolved
  mutation_type TEXT, -- 'industry_adapt', 'country_adapt', 'ai_improve', 'ab_test_winner'
  mutation_reason TEXT,

  -- Performance comparison
  parent_conversion_rate NUMERIC(5,3),
  child_conversion_rate NUMERIC(5,3),
  improvement_pct NUMERIC(5,2),

  -- Data quality
  is_validated BOOLEAN DEFAULT FALSE,
  validation_method TEXT,

  UNIQUE(parent_pattern_id, child_pattern_id)
);

CREATE TABLE core.template_dna_industry_map (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Industry-specific DNA combinations
  industry_id BIGINT NOT NULL REFERENCES core.ind_industries(id),
  country_code CHAR(2) REFERENCES core.country_codes(code),

  -- Winning pattern combinations (top performers in this industry)
  headline_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),
  hook_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),
  cta_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),
  layout_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),
  urgency_pattern_id BIGINT REFERENCES core.template_dna_patterns(id),

  -- Composite performance
  avg_conversion_rate NUMERIC(5,3),
  avg_revenue_per_visitor NUMERIC(10,2),
  sample_size INT, -- how many companies in this combo
  confidence_score NUMERIC(3,2), -- 0.0-1.0

  -- Versioning
  version INT DEFAULT 1,
  last_updated TIMESTAMPTZ DEFAULT now(),

  UNIQUE(industry_id, country_code),
  INDEX idx_industry_country (industry_id, country_code)
);

-- ============================================
-- TRACK 3: Revenue Impact Tracking (early)
-- ============================================

CREATE TABLE core.template_revenue_tracking (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Link to template deployment
  company_id UUID NOT NULL REFERENCES public.companies(id),
  template_id BIGINT REFERENCES core.templates(id),
  template_version INT,

  -- Industry/Country context
  industry_id BIGINT REFERENCES core.ind_industries(id),
  country_code CHAR(2) REFERENCES core.country_codes(code),

  -- Revenue metrics (collected from customer events)
  conversions_total INT DEFAULT 0,
  revenue_total NUMERIC(15,2) DEFAULT 0,
  visitors_total INT DEFAULT 0,
  conversion_rate NUMERIC(5,3),
  revenue_per_visitor NUMERIC(10,2),

  -- Time series tracking
  date_period DATE NOT NULL,
  hour_period TIMESTAMPTZ,

  -- Comparison baseline
  baseline_conversion_rate NUMERIC(5,3),
  baseline_revenue NUMERIC(15,2),
  improvement_pct NUMERIC(5,2),
  revenue_lift_actual NUMERIC(15,2),

  -- Statistical significance
  sample_size INT,
  is_significant BOOLEAN,
  confidence_level NUMERIC(3,2), -- 0.90, 0.95, 0.99

  -- Attribution
  utm_campaign TEXT,
  traffic_source TEXT,
  device_type TEXT,

  INDEX idx_company_template (company_id, template_id),
  INDEX idx_date_period (date_period DESC),
  INDEX idx_improvement_pct (improvement_pct DESC),
  INDEX idx_industry_country (industry_id, country_code)
);

CREATE TABLE core.template_revenue_events (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Event tracking
  event_type TEXT NOT NULL CHECK (event_type IN ('view', 'click', 'convert', 'purchase', 'lead_qualified', 'lead_lost', 'revenue')),
  company_id UUID NOT NULL REFERENCES public.companies(id),
  template_id BIGINT REFERENCES core.templates(id),

  -- Customer context
  customer_id TEXT, -- anonymized
  session_id TEXT,

  -- Revenue event data
  revenue_amount NUMERIC(15,2),
  revenue_currency CHAR(3),

  -- Customer lifecycle
  is_new_customer BOOLEAN,
  customer_lifetime_value NUMERIC(15,2),

  -- Attribution chain
  previous_event_id BIGINT REFERENCES core.template_revenue_events(id),

  -- Raw event data
  event_data JSONB,

  INDEX idx_company_template (company_id, template_id),
  INDEX idx_created_at (created_at DESC),
  INDEX idx_event_type (event_type),
  CONSTRAINT valid_revenue CHECK (event_type != 'revenue' OR revenue_amount > 0)
);

-- ============================================
-- TRACK 4: Ecosystem Revenue Sharing (foundation)
-- ============================================

CREATE TABLE core.template_ecosystem_sharing (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  -- Template source company
  source_company_id UUID NOT NULL REFERENCES public.companies(id),
  template_id BIGINT NOT NULL REFERENCES core.templates(id),

  -- Performance metrics being shared
  source_conversion_rate NUMERIC(5,3),
  source_revenue_per_visitor NUMERIC(10,2),
  source_roi NUMERIC(6,2),

  -- Sharing scope
  share_scope TEXT NOT NULL CHECK (share_scope IN ('industry', 'country', 'global', 'private')),
  share_visibility TEXT CHECK (share_visibility IN ('public', 'internal', 'private')),

  -- Recipient targeting
  recipient_industries BIGINT[],
  recipient_countries CHAR(2)[],

  -- Shared template version
  shared_template_version INT,
  shared_at TIMESTAMPTZ,

  -- Ecosystem learning
  times_deployed INT DEFAULT 0,
  avg_recipient_conversion_rate NUMERIC(5,3),
  network_lift_pct NUMERIC(5,2), -- improvement across all recipients

  -- Revenue attribution
  attribution_method TEXT, -- 'shared_dna', 'direct_clone', 'inspired'
  revenue_attributed NUMERIC(15,2),

  -- Permissions
  requires_approval BOOLEAN DEFAULT FALSE,
  is_approved BOOLEAN DEFAULT FALSE,
  approved_by UUID REFERENCES public.users(id),
  approved_at TIMESTAMPTZ,

  INDEX idx_source_company (source_company_id),
  INDEX idx_share_scope (share_scope),
  INDEX idx_times_deployed (times_deployed DESC)
);

-- ============================================
-- Grants for roles
-- ============================================

GRANT SELECT, INSERT, UPDATE ON core.template_dna_sources TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_dna_patterns TO authenticated;
GRANT SELECT ON core.template_dna_genealogy TO authenticated;
GRANT SELECT ON core.template_dna_industry_map TO authenticated;
GRANT SELECT, INSERT ON core.template_revenue_tracking TO authenticated;
GRANT SELECT, INSERT ON core.template_revenue_events TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_ecosystem_sharing TO authenticated;

-- ============================================
-- RLS Policies
-- ============================================

ALTER TABLE core.template_dna_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_dna_patterns ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_dna_industry_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_revenue_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_revenue_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_ecosystem_sharing ENABLE ROW LEVEL SECURITY;

CREATE POLICY "template_dna_sources_select" ON core.template_dna_sources
  FOR SELECT USING (
    tenant_id = auth.jwt() ->> 'tenant_id'::text
    OR source_type IN ('linkedin', 'crunchbase', 'shopify') -- public sources
  );

CREATE POLICY "template_revenue_tracking_select" ON core.template_revenue_tracking
  FOR SELECT USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text
    )
  );

CREATE POLICY "template_revenue_events_insert" ON core.template_revenue_events
  FOR INSERT WITH CHECK (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text
    )
  );

CREATE POLICY "template_ecosystem_sharing_select" ON core.template_ecosystem_sharing
  FOR SELECT USING (
    source_company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text
    )
    OR share_visibility = 'public'
  );
