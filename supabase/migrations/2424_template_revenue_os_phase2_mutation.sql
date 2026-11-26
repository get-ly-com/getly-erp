-- Template Revenue OS - Phase 2: Autonomous Template Mutation Engine

-- ============================================
-- TRACK 2: Template Mutation & Generation
-- ============================================

CREATE TABLE core.template_mutations (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  -- Source material
  source_template_id BIGINT REFERENCES core.templates(id),
  source_dna_id BIGINT REFERENCES core.template_dna_industry_map(id),

  -- Mutation parameters
  target_industry_id BIGINT NOT NULL REFERENCES core.ind_industries(id),
  target_country_code CHAR(2) NOT NULL REFERENCES core.country_codes(code),

  -- Mutation engine metadata
  mutation_strategy TEXT NOT NULL CHECK (mutation_strategy IN ('industry_adapt', 'country_adapt', 'ai_enhance', 'ab_test', 'network_learn')),
  mutation_seed BIGINT, -- for reproducibility

  -- Generated template content
  generated_headline TEXT,
  generated_subheadline TEXT,
  generated_hook TEXT,
  generated_cta_text TEXT,
  generated_body_copy TEXT,
  generated_design_config JSONB, -- colors, fonts, layout
  generated_compliance_rules JSONB, -- country-specific rules applied

  -- Quality metrics
  similarity_to_source NUMERIC(3,2), -- 0.0-1.0, stays close to winning DNA
  compliance_score NUMERIC(3,2),
  predicted_conversion_rate NUMERIC(5,3),
  predicted_revenue_lift_pct NUMERIC(5,2),

  -- AI confidence
  generation_confidence NUMERIC(3,2),
  generation_method TEXT, -- 'rule_based', 'ml_transformer', 'hybrid'

  -- Status
  status TEXT DEFAULT 'generated' CHECK (status IN ('generated', 'validating', 'ready', 'deployed', 'archived')),
  validation_errors TEXT[],

  -- Deployment tracking
  times_deployed INT DEFAULT 0,
  total_conversions INT DEFAULT 0,
  total_revenue NUMERIC(15,2),
  actual_conversion_rate NUMERIC(5,3),

  -- Performance vs prediction
  prediction_accuracy NUMERIC(3,2),

  -- Versioning
  version INT DEFAULT 1,
  parent_mutation_id BIGINT REFERENCES core.template_mutations(id),

  INDEX idx_target_industry (target_industry_id),
  INDEX idx_target_country (target_country_code),
  INDEX idx_status (status),
  INDEX idx_predicted_conversion (predicted_conversion_rate DESC),
  INDEX idx_created_at (created_at DESC)
);

CREATE TABLE core.template_mutation_batches (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,

  -- Batch parameters
  batch_name TEXT,
  batch_description TEXT,

  -- Source
  source_template_id BIGINT REFERENCES core.templates(id),
  source_winning_dna_id BIGINT REFERENCES core.template_dna_patterns(id),

  -- Scope
  target_industries BIGINT[],
  target_countries CHAR(2)[],
  scope_count INT, -- total permutations (e.g., 3 industries × 189 countries = 567)

  -- Processing
  status TEXT DEFAULT 'queued' CHECK (status IN ('queued', 'processing', 'completed', 'failed', 'paused')),
  processed_count INT DEFAULT 0,
  error_count INT DEFAULT 0,

  -- Performance aggregate
  avg_predicted_conversion_rate NUMERIC(5,3),
  avg_predicted_lift_pct NUMERIC(5,2),

  -- Quality control
  sample_validation_pct INT DEFAULT 10, -- validate 10% of mutations
  validation_passed INT DEFAULT 0,
  validation_failed INT DEFAULT 0,

  -- Triggered by
  triggered_by UUID REFERENCES public.users(id),
  trigger_reason TEXT, -- 'manual', 'scheduled', 'auto_discovery', 'network_learning'

  INDEX idx_status (status),
  INDEX idx_created_at (created_at DESC)
);

CREATE TABLE core.template_mutation_queue (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Job metadata
  batch_id BIGINT NOT NULL REFERENCES core.template_mutation_batches(id),
  mutation_id BIGINT REFERENCES core.template_mutations(id),

  -- Priority
  priority INT DEFAULT 50, -- 1 (highest) to 100 (lowest)

  -- Retry logic
  attempt_count INT DEFAULT 0,
  max_attempts INT DEFAULT 3,
  last_error TEXT,

  -- Status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'completed', 'failed', 'retry')),
  processed_at TIMESTAMPTZ,

  INDEX idx_batch_id (batch_id),
  INDEX idx_status (status),
  INDEX idx_priority (priority)
);

CREATE TABLE core.template_design_config_library (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Design system
  config_name TEXT NOT NULL,
  config_category TEXT, -- 'minimal', 'bold', 'startup', 'enterprise', 'nonprofit'

  -- Color system
  primary_color CHAR(7),
  secondary_color CHAR(7),
  accent_color CHAR(7),
  neutral_colors JSONB, -- {"50": "#f9fafb", "100": "#f3f4f6", ...}

  -- Typography
  font_family_heading TEXT,
  font_family_body TEXT,
  font_weights JSONB,

  -- Layout
  layout_config JSONB, -- {"max_width": 1200, "gutter": 24, "grid_cols": 12}

  -- Component styles
  button_styles JSONB,
  form_styles JSONB,
  card_styles JSONB,

  -- Responsiveness
  breakpoints JSONB, -- {"mobile": 375, "tablet": 768, "desktop": 1024}

  -- Accessibility
  contrast_ratio NUMERIC(3,2),
  wcag_level TEXT, -- 'AA', 'AAA'

  -- Industry applicability
  applicable_industries BIGINT[],
  applicable_countries CHAR(2)[],

  -- Performance
  lighthouse_score INT,
  page_load_ms INT,

  INDEX idx_config_category (config_category),
  INDEX idx_lighthouse_score (lighthouse_score DESC)
);

CREATE TABLE core.template_design_mappings (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Design config applied to industry/country
  design_config_id BIGINT NOT NULL REFERENCES core.template_design_config_library(id),
  industry_id BIGINT NOT NULL REFERENCES core.ind_industries(id),
  country_code CHAR(2) NOT NULL REFERENCES core.country_codes(code),

  -- Customizations for this industry/country
  overrides JSONB, -- specific color/font overrides

  -- Performance in this context
  conversion_rate NUMERIC(5,3),
  engagement_score NUMERIC(3,2),

  -- Cultural fit
  cultural_appropriateness_score NUMERIC(3,2),
  localization_completeness NUMERIC(3,2),

  UNIQUE(design_config_id, industry_id, country_code),
  INDEX idx_industry_country (industry_id, country_code)
);

CREATE TABLE core.template_compliance_rules (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),

  -- Rule definition
  rule_name TEXT NOT NULL,
  country_code CHAR(2) REFERENCES core.country_codes(code),
  industry_id BIGINT REFERENCES core.ind_industries(id),

  -- Rule logic
  rule_type TEXT NOT NULL CHECK (rule_type IN ('text_restriction', 'data_restriction', 'design_requirement', 'disclosure_requirement', 'privacy_requirement', 'financial_requirement')),
  rule_condition TEXT,
  rule_action TEXT,

  -- Enforcement
  is_enforced BOOLEAN DEFAULT TRUE,
  enforcement_method TEXT, -- 'auto_replace', 'flag_warning', 'block_deployment'

  -- Examples & patterns
  pattern_examples TEXT[],

  -- References
  legal_reference TEXT,
  source_url TEXT,

  -- Versioning
  effective_date DATE,
  deprecation_date DATE,

  INDEX idx_country_code (country_code),
  INDEX idx_rule_type (rule_type)
);

CREATE TABLE core.template_ab_tests (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMPTZ DEFAULT now(),
  started_at TIMESTAMPTZ,
  ended_at TIMESTAMPTZ,

  -- Test setup
  company_id UUID NOT NULL REFERENCES public.companies(id),
  template_a_mutation_id BIGINT REFERENCES core.template_mutations(id),
  template_b_mutation_id BIGINT REFERENCES core.template_mutations(id),

  -- Traffic allocation
  traffic_split_pct INT, -- e.g., 50 = 50/50 split

  -- Results
  results_a JSONB,
  results_b JSONB,
  winner_id BIGINT,
  confidence_level NUMERIC(3,2),
  is_significant BOOLEAN,

  -- Follow-up
  follow_up_mutation_id BIGINT REFERENCES core.template_mutations(id),

  INDEX idx_company_id (company_id),
  INDEX idx_started_at (started_at DESC)
);

-- ============================================
-- Grants
-- ============================================

GRANT SELECT, INSERT, UPDATE ON core.template_mutations TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_mutation_batches TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_mutation_queue TO authenticated;
GRANT SELECT ON core.template_design_config_library TO authenticated;
GRANT SELECT ON core.template_design_mappings TO authenticated;
GRANT SELECT ON core.template_compliance_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE ON core.template_ab_tests TO authenticated;

-- ============================================
-- RLS Policies
-- ============================================

ALTER TABLE core.template_mutations ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_mutation_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_mutation_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_ab_tests ENABLE ROW LEVEL SECURITY;

CREATE POLICY "template_mutations_all" ON core.template_mutations
  FOR ALL USING (TRUE); -- system managed

CREATE POLICY "template_mutation_batches_select" ON core.template_mutation_batches
  FOR SELECT USING (
    triggered_by = auth.uid()
    OR trigger_reason IN ('auto_discovery', 'network_learning')
  );

CREATE POLICY "template_ab_tests_select" ON core.template_ab_tests
  FOR SELECT USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'::text
    )
  );
