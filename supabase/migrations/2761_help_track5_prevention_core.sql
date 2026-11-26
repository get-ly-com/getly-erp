-- HELP GODMODE TRACK 5: Predictive Problem Prevention (Migrations 2761-2775)
-- Real-time telemetry, anomaly detection, predictive maintenance

CREATE SCHEMA IF NOT EXISTS help_prevention;

-- Real-time telemetry streams
CREATE TABLE help_prevention.telemetry_streams (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Telemetry classification
  metric_type TEXT NOT NULL CHECK (metric_type IN (
    'data_quality', 'workflow_health', 'integration_sync', 'rule_drift',
    'payment_pattern', 'inventory_pattern', 'pipeline_pattern', 'payroll_pattern'
  )),

  -- Values
  metric_name TEXT NOT NULL,
  current_value DECIMAL(15,2),
  previous_value DECIMAL(15,2),
  average_value DECIMAL(15,2),

  -- Trend
  trend_direction TEXT CHECK (trend_direction IN ('increasing', 'decreasing', 'stable')),
  trend_speed TEXT CHECK (trend_speed IN ('slow', 'moderate', 'fast', 'critical')),

  -- Thresholds
  warning_threshold DECIMAL(15,2),
  critical_threshold DECIMAL(15,2),

  -- Context
  module TEXT,
  affected_records INT DEFAULT 0,

  recorded_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_telemetry_tenant ON help_prevention.telemetry_streams(tenant_id, recorded_at DESC);
CREATE INDEX idx_telemetry_metric ON help_prevention.telemetry_streams(metric_type, recorded_at DESC);

-- Anomaly detection results
CREATE TABLE help_prevention.anomaly_detection (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Anomaly classification
  anomaly_type TEXT NOT NULL CHECK (anomaly_type IN (
    'data_quality_drop', 'pattern_deviation', 'sync_failure',
    'rule_calculation_drift', 'threshold_breach', 'rate_spike'
  )),

  -- Detection details
  metric_name TEXT NOT NULL,
  expected_range_min DECIMAL(15,2),
  expected_range_max DECIMAL(15,2),
  actual_value DECIMAL(15,2),
  deviation_percentage DECIMAL(5,2),

  -- Severity
  severity TEXT CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  confidence_score DECIMAL(5,2) CHECK (confidence_score >= 0 AND confidence_score <= 100),

  -- Detection context
  detection_method TEXT,
  ml_model_version TEXT,
  historical_context JSONB DEFAULT '{}',

  -- Diagnosis
  root_cause_hypothesis TEXT,
  affected_areas TEXT[] DEFAULT '{}',

  -- Status
  status TEXT DEFAULT 'detected' CHECK (status IN ('detected', 'investigated', 'confirmed', 'resolved')),

  detected_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_anomaly_detection_tenant ON help_prevention.anomaly_detection(tenant_id, detected_at DESC);
CREATE INDEX idx_anomaly_detection_severity ON help_prevention.anomaly_detection(severity);

-- Predictive failure models & scores
CREATE TABLE help_prevention.failure_predictions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Failure prediction
  predicted_failure_type TEXT NOT NULL CHECK (predicted_failure_type IN (
    'bank_feed_failure', 'payroll_calc_error', 'tax_rule_mismatch',
    'invoice_aging_anomaly', 'integration_sync_break', 'data_corruption',
    'workflow_timeout', 'rule_conflict'
  )),

  -- Prediction confidence
  confidence_score DECIMAL(5,2) CHECK (confidence_score >= 0 AND confidence_score <= 100),
  probability_percentage INT CHECK (probability_percentage >= 0 AND probability_percentage <= 100),

  -- Timeline
  predicted_failure_date DATE,
  days_until_failure INT,

  -- Precursors detected
  early_warning_signs TEXT[] DEFAULT '{}',
  triggering_factors JSONB DEFAULT '{}',

  -- Prevention strategy
  prevention_actions JSONB NOT NULL, -- { actions: [ { action, timing, automation_capable } ] }
  prevention_window_start TIMESTAMP WITH TIME ZONE,
  prevention_window_end TIMESTAMP WITH TIME ZONE,

  -- Model information
  ml_model TEXT,
  training_data_points INT,
  model_accuracy DECIMAL(5,2),

  -- Status
  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'mitigated', 'failed_anyway', 'invalid_prediction')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_failure_predictions_tenant ON help_prevention.failure_predictions(tenant_id, predicted_failure_date);
CREATE INDEX idx_failure_predictions_type ON help_prevention.failure_predictions(predicted_failure_type);

-- Preventive actions taken
CREATE TABLE help_prevention.preventive_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  prediction_id UUID NOT NULL REFERENCES help_prevention.failure_predictions(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Action details
  action_type TEXT NOT NULL,
  action_description TEXT,

  -- Execution
  execution_method TEXT CHECK (execution_method IN ('auto_fix', 'user_approval', 'manual_fix', 'investigation')),
  executed_at TIMESTAMP WITH TIME ZONE,

  -- Configuration changes made
  workflow_changes JSONB DEFAULT '{}',
  settings_changed JSONB DEFAULT '{}',
  rules_updated JSONB DEFAULT '{}',

  -- Verification
  verification_status TEXT DEFAULT 'pending' CHECK (verification_status IN ('pending', 'verified', 'failed')),
  verification_date TIMESTAMP WITH TIME ZONE,

  -- Logs
  execution_log TEXT,
  error_message TEXT,

  -- Outcome
  prevented_failure BOOLEAN DEFAULT FALSE,
  impact_prevented DECIMAL(15,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_preventive_actions_prediction ON help_prevention.preventive_actions(prediction_id);
CREATE INDEX idx_preventive_actions_status ON help_prevention.preventive_actions(verification_status);

-- Prevention impact summary
CREATE TABLE help_prevention.prevention_impact (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Tracking period
  year_month DATE NOT NULL,

  -- Totals
  predictions_made INT DEFAULT 0,
  predictions_accurate INT DEFAULT 0,
  accuracy_rate DECIMAL(5,2) DEFAULT 0,

  -- Prevention results
  preventive_actions_executed INT DEFAULT 0,
  failures_prevented INT DEFAULT 0,
  failures_still_occurred INT DEFAULT 0,

  -- Impact
  total_impact_prevented DECIMAL(15,2) DEFAULT 0,
  average_prevention_time_minutes INT DEFAULT 0,

  -- Quality
  false_positive_count INT DEFAULT 0,
  false_positive_rate DECIMAL(5,2) DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id, year_month)
);

-- Grants
GRANT SELECT, INSERT ON help_prevention.telemetry_streams TO authenticated;
GRANT SELECT ON help_prevention.anomaly_detection TO authenticated;
GRANT SELECT ON help_prevention.failure_predictions TO authenticated;
GRANT SELECT ON help_prevention.preventive_actions TO authenticated;
GRANT SELECT ON help_prevention.prevention_impact TO authenticated;

-- RLS Policies
ALTER TABLE help_prevention.telemetry_streams ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own telemetry" ON help_prevention.telemetry_streams
  FOR SELECT USING (tenant_id = auth.uid());
