-- HELP GODMODE TRACK 6: Industry Co-Pilot Command Center (Migrations 2776-2790)
-- 1,350 specialized AI models trained per industry

CREATE SCHEMA IF NOT EXISTS help_copilots;

-- Industry co-pilot instances (1 per industry)
CREATE TABLE help_copilots.industry_copilots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_code TEXT UNIQUE NOT NULL,
  industry_name TEXT NOT NULL,

  -- Model configuration
  model_version TEXT DEFAULT '1.0',
  model_type TEXT DEFAULT 'haiku-5-5-fine-tune',
  model_id TEXT,

  -- Training data
  total_training_examples INT DEFAULT 0,
  training_data_size_mb INT DEFAULT 0,
  training_completion_date TIMESTAMP WITH TIME ZONE,

  -- Model quality
  accuracy_score DECIMAL(5,2) DEFAULT 0,
  coverage_score DECIMAL(5,2) DEFAULT 0, -- How many workflows it handles

  -- Capabilities
  can_suggest_workflows BOOLEAN DEFAULT TRUE,
  can_identify_issues BOOLEAN DEFAULT TRUE,
  can_recommend_fixes BOOLEAN DEFAULT TRUE,
  can_generate_reports BOOLEAN DEFAULT TRUE,

  -- Knowledge base
  known_workflows INT DEFAULT 0,
  known_issues INT DEFAULT 0,
  known_fixes INT DEFAULT 0,

  -- Performance
  total_suggestions_made INT DEFAULT 0,
  average_suggestion_quality DECIMAL(3,2) DEFAULT 0,
  user_acceptance_rate DECIMAL(5,2) DEFAULT 0,

  status TEXT DEFAULT 'active' CHECK (status IN ('training', 'active', 'paused', 'archived')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_copilots_status ON help_copilots.industry_copilots(status);

-- Co-pilot training data
CREATE TABLE help_copilots.copilot_training_data (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id UUID NOT NULL REFERENCES help_copilots.industry_copilots(id) ON DELETE CASCADE,

  -- Training example
  example_type TEXT CHECK (example_type IN ('successful_workflow', 'issue_resolution', 'configuration', 'best_practice', 'edge_case')),

  -- Context
  module TEXT,
  feature_area TEXT,

  -- Input/output pair
  input_description TEXT NOT NULL,
  input_context JSONB DEFAULT '{}',
  expected_output TEXT NOT NULL,
  expected_outcome JSONB DEFAULT '{}',

  -- Quality
  quality_score INT CHECK (quality_score >= 1 AND quality_score <= 10),
  verified BOOLEAN DEFAULT FALSE,

  -- Source
  source_type TEXT CHECK (source_type IN ('real_customer_fix', 'documented_process', 'expert_review', 'automated_generation')),
  source_reference TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_training_data_copilot ON help_copilots.copilot_training_data(copilot_id);

-- Real-time suggestions (what co-pilot says)
CREATE TABLE help_copilots.real_time_suggestions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id UUID NOT NULL REFERENCES help_copilots.industry_copilots(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Trigger
  suggestion_context TEXT NOT NULL, -- What screen/action triggered this
  context_data JSONB DEFAULT '{}',

  -- Suggestion details
  suggestion_type TEXT CHECK (suggestion_type IN ('workflow', 'configuration', 'optimization', 'warning', 'opportunity')),
  suggestion_text TEXT NOT NULL,

  -- Confidence
  confidence_score DECIMAL(5,2) CHECK (confidence_score >= 0 AND confidence_score <= 100),

  -- Recommendation
  recommended_action TEXT,
  can_auto_apply BOOLEAN DEFAULT FALSE,

  -- User interaction
  shown_to_user BOOLEAN DEFAULT FALSE,
  shown_at TIMESTAMP WITH TIME ZONE,
  user_accepted BOOLEAN,
  user_acceptance_date TIMESTAMP WITH TIME ZONE,

  -- Learning
  was_helpful BOOLEAN,
  feedback_text TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_suggestions_copilot ON help_copilots.real_time_suggestions(copilot_id, created_at DESC);
CREATE INDEX idx_suggestions_tenant ON help_copilots.real_time_suggestions(tenant_id, shown_at DESC);
CREATE INDEX idx_suggestions_helpful ON help_copilots.real_time_suggestions(was_helpful);

-- Usage logs (for improvement)
CREATE TABLE help_copilots.copilot_usage_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id UUID NOT NULL REFERENCES help_copilots.industry_copilots(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),

  -- Usage context
  session_id TEXT,
  user_action TEXT,
  workflow_name TEXT,

  -- Co-pilot interaction
  suggestion_requested BOOLEAN DEFAULT FALSE,
  suggestion_id UUID REFERENCES help_copilots.real_time_suggestions(id),

  -- Outcome
  user_followed_suggestion BOOLEAN,
  outcome_success BOOLEAN,
  outcome_time_saved_minutes INT DEFAULT 0,

  -- Feedback
  user_rating INT CHECK (user_rating >= 1 AND user_rating <= 5),
  user_comment TEXT,

  logged_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_usage_logs_copilot ON help_copilots.copilot_usage_logs(copilot_id, logged_at DESC);

-- Co-pilot health & performance
CREATE TABLE help_copilots.copilot_health (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id UUID NOT NULL REFERENCES help_copilots.industry_copilots(id),

  -- Measurement period
  measurement_date DATE DEFAULT CURRENT_DATE,

  -- Performance metrics
  requests_handled INT DEFAULT 0,
  average_response_time_ms INT DEFAULT 0,
  suggestion_quality_score DECIMAL(3,2) DEFAULT 0,
  user_satisfaction_score DECIMAL(3,2) DEFAULT 0,

  -- Quality metrics
  accuracy_percentage INT DEFAULT 0,
  false_positive_rate DECIMAL(5,2) DEFAULT 0,
  coverage_percentage INT DEFAULT 0,

  -- Model drift detection
  model_confidence_trend TEXT CHECK (model_confidence_trend IN ('improving', 'stable', 'declining')),
  retraining_needed BOOLEAN DEFAULT FALSE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(copilot_id, measurement_date)
);

-- Learning from outcomes
CREATE TABLE help_copilots.outcome_learning (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id UUID NOT NULL REFERENCES help_copilots.industry_copilots(id),

  -- Outcome that occurred
  outcome_type TEXT,
  outcome_description TEXT,

  -- What led to it
  preceding_suggestions JSONB DEFAULT '[]',
  user_actions JSONB DEFAULT '[]',

  -- Learning
  learned_pattern TEXT,
  confidence_of_learning DECIMAL(5,2),

  -- Application
  should_increase_frequency BOOLEAN DEFAULT FALSE,
  should_decrease_frequency BOOLEAN DEFAULT FALSE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Grants
GRANT SELECT ON help_copilots.industry_copilots TO authenticated;
GRANT SELECT, INSERT ON help_copilots.real_time_suggestions TO authenticated;
GRANT SELECT ON help_copilots.copilot_health TO authenticated;

-- RLS Policies
ALTER TABLE help_copilots.real_time_suggestions ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own suggestions" ON help_copilots.real_time_suggestions
  FOR SELECT USING (tenant_id = auth.uid());
