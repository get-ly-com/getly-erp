-- Governance OS Phase 3: AI Co-Pilots + Regulatory Intelligence
-- Migration 1640: AI agent execution + regulatory change detection + lobbying

CREATE TABLE governance.ai_copilot_runs (
  id BIGSERIAL PRIMARY KEY,
  industry_id BIGINT NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  run_number INT DEFAULT 1,
  agent_model VARCHAR(50) DEFAULT 'claude-haiku-5-5', -- AI model used
  execution_start TIMESTAMP DEFAULT NOW(),
  execution_end TIMESTAMP,
  status VARCHAR(20) DEFAULT 'running', -- running, completed, failed
  predictions_count INT DEFAULT 0,
  insights_generated INT DEFAULT 0,
  error_log TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_industry_country_run (industry_id, country_code, run_number DESC)
);

-- Regulatory changes detected: Real-time regulatory intelligence
CREATE TABLE governance.regulatory_changes_detected (
  id BIGSERIAL PRIMARY KEY,
  country_code VARCHAR(2) NOT NULL,
  industry_id BIGINT NOT NULL,
  change_title VARCHAR(255) NOT NULL,
  change_description TEXT,
  change_type VARCHAR(50), -- new_regulation, amendment, repeal, deadline
  source_url TEXT,
  source_body VARCHAR(100), -- government agency
  effective_date DATE,
  impact_severity SMALLINT, -- 1-5
  affected_companies_estimate INT,
  implementation_deadline DATE,
  implementation_complexity VARCHAR(20), -- low, medium, high
  estimated_compliance_cost NUMERIC(15,2),
  detected_at TIMESTAMP DEFAULT NOW(),
  status VARCHAR(20) DEFAULT 'detected', -- detected, analyzed, acted_upon
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_detected_at (detected_at DESC),
  INDEX idx_effective_date (effective_date)
);

-- Regulatory feedback campaigns: Auto-generated lobbying
CREATE TABLE governance.regulatory_feedback_campaigns (
  id BIGSERIAL PRIMARY KEY,
  campaign_title VARCHAR(255) NOT NULL,
  related_regulation_id BIGINT REFERENCES governance.regulatory_changes_detected(id),
  aggregated_issues TEXT[], -- issues aggregated from all companies
  affected_companies_count INT,
  estimated_economic_impact NUMERIC(15,2),
  feedback_summary TEXT,
  feedback_arguments TEXT[], -- JSON array of lobbying points
  target_agencies TEXT[], -- government agencies to send to
  status VARCHAR(20) DEFAULT 'drafted', -- drafted, submitted, acknowledged, implemented
  submitted_at TIMESTAMP,
  submitted_to TEXT,
  response_received TIMESTAMP,
  response_text TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_status (status),
  INDEX idx_submitted_at (submitted_at)
);

-- Industry AI insights: Per-trade recommendations
CREATE TABLE governance.ai_copilot_insights (
  id BIGSERIAL PRIMARY KEY,
  industry_id BIGINT NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  insight_type VARCHAR(50), -- violation_prediction, regulation_change, opportunity, risk
  insight_title VARCHAR(255),
  insight_description TEXT,
  confidence_score SMALLINT, -- 0-100
  recommended_action TEXT,
  estimated_impact VARCHAR(50), -- low, medium, high, critical
  timeline_days INT,
  priority INT DEFAULT 5, -- 1-10, higher = more urgent
  generated_by_run_id BIGINT REFERENCES governance.ai_copilot_runs(id),
  status VARCHAR(20) DEFAULT 'active', -- active, implemented, dismissed, expired
  created_at TIMESTAMP DEFAULT NOW(),
  expires_at TIMESTAMP,
  INDEX idx_industry_country_priority (industry_id, country_code, priority DESC),
  INDEX idx_created_at (created_at DESC)
);

-- Regulatory prediction model: 90-day forecasts
CREATE TABLE governance.regulatory_predictions_90day (
  id BIGSERIAL PRIMARY KEY,
  industry_id BIGINT NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  predicted_change_type VARCHAR(50),
  prediction_confidence SMALLINT, -- 0-100
  estimated_announcement_date DATE,
  estimated_effective_date DATE,
  predicted_severity SMALLINT, -- 1-5
  preparation_time_weeks INT,
  preparation_actions TEXT[], -- recommended prep actions
  model_accuracy SMALLINT, -- historical accuracy of this prediction model
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_announcement_date (estimated_announcement_date),
  INDEX idx_industry_country_confidence (industry_id, country_code, prediction_confidence DESC)
);

-- AI agent configuration: Parameters per industry
CREATE TABLE governance.ai_agent_config (
  id BIGSERIAL PRIMARY KEY,
  industry_id BIGINT NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  agent_name VARCHAR(100),
  model_version VARCHAR(50) DEFAULT 'claude-haiku-5-5',
  regulatory_sources TEXT[], -- URLs/feeds to monitor
  key_regulations TEXT[], -- primary regulations to track
  violation_patterns TEXT[], -- known violation patterns
  prediction_model_id VARCHAR(100),
  run_frequency VARCHAR(20) DEFAULT 'daily', -- daily, weekly, hourly
  last_run TIMESTAMP,
  next_scheduled_run TIMESTAMP,
  enabled BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(industry_id, country_code)
);

-- RLS policies
ALTER TABLE governance.ai_copilot_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.regulatory_changes_detected ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.regulatory_feedback_campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.ai_copilot_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.regulatory_predictions_90day ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.ai_agent_config ENABLE ROW LEVEL SECURITY;

CREATE POLICY ai_runs_public ON governance.ai_copilot_runs FOR SELECT USING (TRUE);
CREATE POLICY regulatory_changes_public ON governance.regulatory_changes_detected FOR SELECT USING (TRUE);
CREATE POLICY feedback_campaigns_public ON governance.regulatory_feedback_campaigns FOR SELECT USING (TRUE);
CREATE POLICY ai_insights_public ON governance.ai_copilot_insights FOR SELECT USING (TRUE);
CREATE POLICY predictions_public ON governance.regulatory_predictions_90day FOR SELECT USING (TRUE);
CREATE POLICY agent_config_public ON governance.ai_agent_config FOR SELECT USING (TRUE);
