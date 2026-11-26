-- MIGRATION 1901: Industry ML Configuration & Auto-Training
-- 1,350 industry-specific models + continuous retraining

CREATE TABLE device_intelligence.industry_device_model (
  id SERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,

  -- Model identity
  model_version INT NOT NULL DEFAULT 1,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  trained_at TIMESTAMP WITH TIME ZONE,
  next_retrain_at TIMESTAMP WITH TIME ZONE,

  -- Baseline statistics
  baseline_sample_size INT,
  baseline_mean_value NUMERIC(15,2),
  baseline_std_dev NUMERIC(15,2),

  -- Anomaly detection thresholds (3-sigma rule)
  sigma_threshold NUMERIC(5,2) DEFAULT 3.0,
  min_confidence_trigger NUMERIC(5,2) DEFAULT 85.0,

  -- Performance metrics
  true_positive_rate NUMERIC(5,2),
  false_positive_rate NUMERIC(5,2),
  precision NUMERIC(5,2),
  recall NUMERIC(5,2),

  -- Model config (per industry)
  config JSONB NOT NULL, -- e.g., shrink_rate, refund_patterns, peak_hours, etc

  -- Status
  is_active BOOLEAN DEFAULT TRUE,
  retraining_status TEXT DEFAULT 'idle', -- 'idle', 'in_progress', 'completed', 'failed'

  UNIQUE(tenant_id, trade_id, model_version)
);

CREATE INDEX idx_industry_model_tenant ON device_intelligence.industry_device_model(tenant_id, trade_id);
CREATE INDEX idx_industry_model_active ON device_intelligence.industry_device_model(trade_id) WHERE is_active = TRUE;

-- Pattern library per industry (learned anomalies)
CREATE TABLE device_intelligence.industry_anomaly_patterns (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
  trade_id SMALLINT NOT NULL,

  pattern_name TEXT NOT NULL, -- 'inventory_shrink', 'void_fraud', 'tender_mismatch', 'time_theft'
  pattern_description TEXT,

  -- Pattern detection rules
  detection_rule JSONB NOT NULL, -- ML rule (e.g., multiple voids by same person in 1 hour)
  confidence_threshold NUMERIC(5,2) DEFAULT 85.0,

  -- Business impact
  revenue_stream TEXT, -- 'shrink_recovery', 'fraud_detection', 'compliance_avoidance'
  estimated_value_per_incident NUMERIC(15,2),

  -- Historical accuracy
  incidents_detected INT DEFAULT 0,
  confirmed_true_positives INT DEFAULT 0,
  false_alarms INT DEFAULT 0,

  -- Status
  is_enabled BOOLEAN DEFAULT TRUE,

  UNIQUE(trade_id, pattern_name)
);

CREATE INDEX idx_anomaly_patterns_trade ON device_intelligence.industry_anomaly_patterns(trade_id) WHERE is_enabled = TRUE;

-- Time-series baseline (hourly/daily patterns per industry)
CREATE TABLE device_intelligence.industry_baseline_timeseries (
  id BIGSERIAL PRIMARY KEY,
  trade_id SMALLINT NOT NULL,

  time_bucket TIMESTAMP WITH TIME ZONE NOT NULL, -- hourly bucket
  metric_type TEXT NOT NULL, -- 'transaction_volume', 'avg_transaction_value', 'shrink_rate'

  -- Statistical summary
  sample_count INT,
  mean_value NUMERIC(15,2),
  median_value NUMERIC(15,2),
  std_dev NUMERIC(15,2),
  p95_value NUMERIC(15,2), -- 95th percentile
  p99_value NUMERIC(15,2),

  -- Updated by retraining
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(trade_id, time_bucket, metric_type)
);

CREATE INDEX idx_baseline_timeseries_trade ON device_intelligence.industry_baseline_timeseries(trade_id, time_bucket DESC);

-- ML Model Retraining Queue (pg_cron jobs)
CREATE TABLE device_intelligence.model_retraining_queue (
  id SERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  trade_id SMALLINT NOT NULL,

  -- Retraining trigger
  trigger_reason TEXT, -- 'daily', 'anomaly_detected', 'model_drift', 'low_accuracy'

  -- Status
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'failed'
  started_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,

  -- Results
  new_model_version INT,
  accuracy_improvement NUMERIC(5,2),
  error_message TEXT,

  -- Priority
  priority INT DEFAULT 0 -- higher = retrains first
);

CREATE INDEX idx_retraining_queue_status ON device_intelligence.model_retraining_queue(status) WHERE status IN ('pending', 'in_progress');
CREATE INDEX idx_retraining_queue_trade ON device_intelligence.model_retraining_queue(trade_id, created_at DESC);

-- ============================================================================
-- INDUSTRY-SPECIFIC BASELINE CONFIGS
-- Pre-configured for each of 1,350 trades
-- ============================================================================

CREATE TABLE device_intelligence.industry_device_baselines (
  id SERIAL PRIMARY KEY,
  trade_id SMALLINT NOT NULL UNIQUE,
  trade_name TEXT NOT NULL,

  -- Default thresholds per industry
  normal_shrink_percent NUMERIC(5,2), -- e.g., retail = 2.3%, hospitality = 1.8%
  normal_refund_percent NUMERIC(5,2),
  normal_void_percent NUMERIC(5,2),
  abnormal_shrink_threshold NUMERIC(5,2), -- alert if > this

  -- Timing patterns
  peak_hour_start INT, -- e.g., 14 for 2pm
  peak_hour_end INT,

  -- Device types used in this industry
  common_device_types TEXT[], -- e.g., ['scanner', 'pos', 'iot_sensor']

  -- Compliance requirements
  audit_frequency TEXT, -- 'daily', 'weekly', 'monthly'
  regulatory_body TEXT,
  regulatory_requirement TEXT,

  -- ML config
  min_training_samples INT DEFAULT 1000,
  retraining_frequency TEXT DEFAULT 'daily',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_industry_baselines_trade ON device_intelligence.industry_device_baselines(trade_id);

-- ============================================================================
-- TRIGGERS & AUTOMATED RETRAINING
-- ============================================================================

-- Trigger model retraining on data drift detection
CREATE OR REPLACE FUNCTION device_intelligence.trigger_retraining_on_drift()
RETURNS void AS $$
DECLARE
  v_trade_id SMALLINT;
  v_current_rate NUMERIC;
  v_baseline_rate NUMERIC;
BEGIN
  -- Check each active trade for data drift
  FOR v_trade_id IN
    SELECT DISTINCT trade_id FROM device_intelligence.device_events
    WHERE created_at > NOW() - INTERVAL '1 day'
  LOOP
    -- Calculate current shrink rate
    SELECT AVG(shrink_signal) INTO v_current_rate
    FROM device_intelligence.device_events
    WHERE trade_id = v_trade_id AND created_at > NOW() - INTERVAL '24 hours';

    -- Get baseline for this trade
    SELECT normal_shrink_percent INTO v_baseline_rate
    FROM device_intelligence.industry_device_baselines
    WHERE trade_id = v_trade_id;

    -- If drift > 50%, trigger retraining
    IF v_current_rate > (v_baseline_rate * 1.5) THEN
      INSERT INTO device_intelligence.model_retraining_queue(trade_id, trigger_reason, priority)
      VALUES (v_trade_id, 'model_drift', 10)
      ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- REALTIME SUBSCRIPTIONS
-- ============================================================================

ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.industry_device_model;
ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.model_retraining_queue;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT SELECT ON device_intelligence.industry_device_model TO authenticated;
GRANT SELECT ON device_intelligence.industry_anomaly_patterns TO authenticated;
GRANT SELECT ON device_intelligence.industry_baseline_timeseries TO authenticated;
GRANT SELECT ON device_intelligence.industry_device_baselines TO authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA device_intelligence TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA device_intelligence TO service_role;

COMMENT ON TABLE device_intelligence.industry_device_model IS 'ML model per industry - trained on baseline, continuously improved';
COMMENT ON TABLE device_intelligence.industry_anomaly_patterns IS 'Trade-specific anomaly detection patterns (shrink, fraud, safety, compliance)';
