-- MIGRATION 2510: Security OS Layer 2 - Threat Prediction ML Foundation
-- Deep learning models for 48-72 hour breach forecasting across 1,350 industries

-- 2510.1: ML Models per industry
CREATE TABLE core.threat_ml_models (
  id BIGSERIAL PRIMARY KEY,

  -- Model identification
  model_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2),
  model_version INT DEFAULT 1,

  -- Model metadata
  model_type VARCHAR(50) DEFAULT 'gradient_boosting', -- 'gradient_boosting', 'neural_network', 'random_forest', etc
  training_samples_count BIGINT,
  accuracy_score NUMERIC(3,2), -- 0.0-1.0
  precision_score NUMERIC(3,2),
  recall_score NUMERIC(3,2),
  f1_score NUMERIC(3,2),

  -- Training data
  trained_on_transactions BIGINT,
  training_period_start TIMESTAMPTZ,
  training_period_end TIMESTAMPTZ,

  -- Performance
  model_active BOOLEAN DEFAULT true,
  last_trained TIMESTAMPTZ,
  next_retraining_scheduled TIMESTAMPTZ,

  -- Model weights (serialized)
  model_weights BYTEA,
  model_config JSONB,

  -- Versioning
  previous_model_id UUID,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_threat_ml_models_industry ON core.threat_ml_models(industry_code);
CREATE INDEX idx_threat_ml_models_active ON core.threat_ml_models(model_active) WHERE model_active = true;
CREATE INDEX idx_threat_ml_models_trained ON core.threat_ml_models(last_trained DESC);

-- 2510.2: Baseline patterns (normal transaction behavior)
CREATE TABLE core.anomaly_detection (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Baseline identification
  baseline_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  industry_code VARCHAR(10),
  user_id UUID,

  -- Baseline metrics
  avg_transaction_amount DECIMAL(20,2),
  std_dev_amount DECIMAL(20,2),
  max_typical_amount DECIMAL(20,2),
  min_typical_amount DECIMAL(20,2),

  -- Temporal patterns
  typical_transactions_per_hour NUMERIC(8,2),
  typical_transactions_per_day NUMERIC(8,2),
  peak_hours JSONB, -- Time of day patterns

  -- Recipient patterns
  typical_recipient_count INT,
  new_recipient_frequency NUMERIC(5,2), -- % new recipients per period

  -- Baseline validity
  established_at TIMESTAMPTZ,
  last_updated TIMESTAMPTZ DEFAULT now(),
  samples_used INT,
  confidence_level NUMERIC(3,2), -- 0.0-1.0

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_anomaly_detection_tenant ON core.anomaly_detection(p_tenant);
CREATE INDEX idx_anomaly_detection_user ON core.anomaly_detection(user_id);

-- 2510.3: Threat predictions (48-72 hour forecasts)
CREATE TABLE core.threat_predictions (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Prediction identification
  prediction_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  prediction_type VARCHAR(50), -- 'breach_probability', 'fraud_probability', 'ransomware_probability', etc

  -- Target
  target_entity_type VARCHAR(50), -- 'company', 'user', 'transaction_flow', 'industry_sector'
  target_entity_id UUID,

  -- Prediction data
  prediction_probability NUMERIC(3,2) CHECK (prediction_probability >= 0 AND prediction_probability <= 1),
  predicted_attack_window_start TIMESTAMPTZ,
  predicted_attack_window_end TIMESTAMPTZ,
  confidence_score NUMERIC(3,2),

  -- Attack characteristics
  predicted_attack_type VARCHAR(50), -- 'ransomware', 'credential_theft', 'supply_chain', 'insider', etc
  predicted_impact_level VARCHAR(20), -- 'low', 'medium', 'high', 'critical'
  predicted_financial_impact DECIMAL(20,2),

  -- Supporting evidence
  supporting_indicators JSONB, -- Array of contributing factors
  ml_model_used_id UUID REFERENCES core.threat_ml_models(model_id),

  -- Action taken
  automated_containment_triggered BOOLEAN DEFAULT false,
  user_notified BOOLEAN DEFAULT false,

  -- Accuracy tracking
  prediction_made_at TIMESTAMPTZ DEFAULT now(),
  prediction_actual_outcome VARCHAR(50), -- 'accurate', 'false_positive', 'false_negative', 'pending'
  actual_breach_occurred BOOLEAN,
  actual_occurrence_time TIMESTAMPTZ,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_threat_predictions_tenant ON core.threat_predictions(p_tenant);
CREATE INDEX idx_threat_predictions_probability ON core.threat_predictions(prediction_probability DESC);
CREATE INDEX idx_threat_predictions_window ON core.threat_predictions(predicted_attack_window_start, predicted_attack_window_end);
CREATE INDEX idx_threat_predictions_pending ON core.threat_predictions(prediction_actual_outcome) WHERE prediction_actual_outcome = 'pending';

-- 2510.4: Known attack signatures
CREATE TABLE core.attack_signatures (
  id BIGSERIAL PRIMARY KEY,

  -- Signature identification
  signature_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  signature_hash BYTEA NOT NULL UNIQUE, -- Hash of attack pattern
  attack_name VARCHAR(255),
  cve_id VARCHAR(50), -- CVE reference if applicable

  -- Attack metadata
  attack_category VARCHAR(50), -- 'ransomware', 'credential_theft', 'malware', 'ddos', 'supply_chain', etc
  severity_level VARCHAR(20), -- 'low', 'medium', 'high', 'critical', 'catastrophic'
  ttack_description TEXT,

  -- Industries affected
  affected_industries JSONB, -- Array of industry codes

  -- Detection patterns
  detection_patterns JSONB, -- Array of IoC (indicators of compromise)
  behavioral_signatures JSONB, -- Array of behavioral patterns

  -- Threat intelligence
  first_observed TIMESTAMPTZ,
  last_observed TIMESTAMPTZ,
  prevalence_score NUMERIC(3,2), -- How common is this signature

  -- Response recommendations
  recommended_response JSONB,

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_attack_signatures_category ON core.attack_signatures(attack_category);
CREATE INDEX idx_attack_signatures_severity ON core.attack_signatures(severity_level);
CREATE INDEX idx_attack_signatures_hash ON core.attack_signatures(signature_hash);

-- 2510.5: Behavioral baseline profiles
CREATE TABLE core.behavioral_baseline (
  id BIGSERIAL PRIMARY KEY,
  p_tenant UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,

  baseline_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  entity_type VARCHAR(50), -- 'user', 'api_key', 'ip_address', 'device', etc
  entity_identifier VARCHAR(255),

  -- Behavioral metrics
  typical_actions_per_hour NUMERIC(8,2),
  typical_response_time_ms INT,
  typical_error_rate NUMERIC(5,2),
  typical_data_transfer_mb NUMERIC(10,2),

  -- Access patterns
  typical_access_hours JSONB,
  typical_access_locations JSONB,
  typical_endpoints_accessed INT,

  -- Anomaly thresholds
  action_rate_threshold_multiplier NUMERIC(3,2) DEFAULT 2.0, -- When to flag
  error_rate_threshold NUMERIC(5,2) DEFAULT 0.10,
  new_endpoint_sensitivity VARCHAR(20) DEFAULT 'medium',

  -- Baseline statistics
  established_at TIMESTAMPTZ,
  last_updated TIMESTAMPTZ DEFAULT now(),
  update_frequency VARCHAR(20) DEFAULT 'daily',

  confidence_level NUMERIC(3,2),
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_behavioral_baseline_tenant ON core.behavioral_baseline(p_tenant);
CREATE INDEX idx_behavioral_baseline_entity ON core.behavioral_baseline(entity_type, entity_identifier);

-- 2510.6: ML model confidence tracking
CREATE TABLE core.threat_confidence_scores (
  id BIGSERIAL PRIMARY KEY,

  prediction_id UUID NOT NULL REFERENCES core.threat_predictions(prediction_id) ON DELETE CASCADE,

  -- Component scores
  data_quality_score NUMERIC(3,2),
  model_accuracy_score NUMERIC(3,2),
  pattern_match_score NUMERIC(3,2),
  temporal_consistency_score NUMERIC(3,2),

  -- Overall confidence
  overall_confidence_score NUMERIC(3,2),
  confidence_level VARCHAR(20), -- 'low', 'medium', 'high', 'critical'

  -- Scoring metadata
  scored_at TIMESTAMPTZ DEFAULT now(),
  scorer_version VARCHAR(20),
  scoring_notes JSONB,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_threat_confidence_scores_prediction ON core.threat_confidence_scores(prediction_id);

-- 2510.7: Attack chain mapping (multi-step exploits)
CREATE TABLE core.attack_chain_mapping (
  id BIGSERIAL PRIMARY KEY,

  chain_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),

  -- Chain metadata
  chain_name VARCHAR(255),
  attack_category VARCHAR(50),
  initial_access_vector VARCHAR(100),

  -- Steps in attack chain
  steps JSONB NOT NULL, -- Array of attack steps with indicators
  total_steps INT,

  -- Affected industries
  target_industries JSONB,

  -- Chain intelligence
  discovered_date TIMESTAMPTZ,
  prevalence_score NUMERIC(3,2),
  success_rate NUMERIC(3,2),

  -- Detection difficulty
  detection_difficulty VARCHAR(20), -- 'easy', 'medium', 'hard', 'very_hard'
  typical_detection_time_hours INT,

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_attack_chain_mapping_category ON core.attack_chain_mapping(attack_category);
CREATE INDEX idx_attack_chain_mapping_difficulty ON core.attack_chain_mapping(detection_difficulty);

-- 2510.8: ML model versions (audit trail)
CREATE TABLE core.threat_model_versions (
  id BIGSERIAL PRIMARY KEY,

  -- Model version tracking
  model_id UUID NOT NULL REFERENCES core.threat_ml_models(model_id) ON DELETE CASCADE,
  version_number INT,

  -- Version metadata
  created_at TIMESTAMPTZ DEFAULT now(),
  created_by_system VARCHAR(50),
  model_training_time_hours NUMERIC(5,2),

  -- Performance comparison
  previous_version_id BIGINT REFERENCES core.threat_model_versions(id),
  performance_improvement_percent NUMERIC(5,2),

  -- Deployment status
  deployed_to_production BOOLEAN DEFAULT false,
  deployment_timestamp TIMESTAMPTZ,
  rollback_available BOOLEAN DEFAULT true,

  -- Version metadata
  model_config_snapshot JSONB,
  training_data_fingerprint BYTEA,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_threat_model_versions_model ON core.threat_model_versions(model_id);
CREATE INDEX idx_threat_model_versions_deployed ON core.threat_model_versions(deployed_to_production);

-- 2510.9: Industry-specific threat profiles
CREATE TABLE core.industry_threat_profiles (
  id BIGSERIAL PRIMARY KEY,

  industry_code VARCHAR(10) UNIQUE NOT NULL,
  industry_name VARCHAR(255),

  -- Threat landscape
  primary_threats JSONB, -- Most common attack types
  threat_frequency_per_1000_companies INT,
  avg_breach_severity VARCHAR(20),

  -- Industry characteristics
  typical_company_size INT,
  typical_employee_count INT,
  typical_data_sensitivity VARCHAR(50),

  -- Security posture
  avg_security_maturity_score NUMERIC(3,2),
  typical_response_time_hours INT,

  -- Sector-specific risks
  regulatory_exposure VARCHAR(50),
  supply_chain_risk_level VARCHAR(20),
  third_party_dependency_risk NUMERIC(3,2),

  -- Recommendation for ML models
  recommended_model_type VARCHAR(50),
  recommended_retraining_frequency VARCHAR(50),

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_industry_threat_profiles_code ON core.industry_threat_profiles(industry_code);

-- 2510.10: ML training logs
CREATE TABLE core.ml_training_logs (
  id BIGSERIAL PRIMARY KEY,

  -- Training job identification
  training_job_id UUID UNIQUE NOT NULL DEFAULT gen_random_uuid(),
  model_id UUID NOT NULL REFERENCES core.threat_ml_models(model_id) ON DELETE CASCADE,

  -- Training details
  training_started_at TIMESTAMPTZ DEFAULT now(),
  training_completed_at TIMESTAMPTZ,
  training_duration_seconds INT,

  -- Data used
  training_samples_count BIGINT,
  validation_samples_count BIGINT,
  test_samples_count BIGINT,

  -- Results
  final_accuracy NUMERIC(3,2),
  final_loss NUMERIC(8,6),
  convergence_achieved BOOLEAN,

  -- Hyperparameters used
  hyperparameters JSONB,

  -- Training environment
  training_infrastructure VARCHAR(50), -- 'gpu_cluster', 'tpu', 'cpu', etc
  training_time_cost_usd NUMERIC(10,2),

  -- Status
  training_status VARCHAR(50), -- 'completed', 'failed', 'cancelled', 'in_progress'
  error_message TEXT,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_ml_training_logs_model ON core.ml_training_logs(model_id);
CREATE INDEX idx_ml_training_logs_started ON core.ml_training_logs(training_started_at DESC);
CREATE INDEX idx_ml_training_logs_status ON core.ml_training_logs(training_status);

-- Enable RLS
ALTER TABLE core.threat_ml_models ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.anomaly_detection ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.threat_predictions ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.attack_signatures ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.behavioral_baseline ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.threat_confidence_scores ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.attack_chain_mapping ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.threat_model_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.industry_threat_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.ml_training_logs ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY threat_ml_models_all_read ON core.threat_ml_models FOR SELECT USING (true);
CREATE POLICY anomaly_detection_isolation ON core.anomaly_detection USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');
CREATE POLICY threat_predictions_isolation ON core.threat_predictions USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');
CREATE POLICY behavioral_baseline_isolation ON core.behavioral_baseline USING (p_tenant = auth.uid()::uuid OR auth.jwt() ->> 'role' = 'platform_admin');

-- Status: Layer 2 Ready
