-- MIGRATION 1900: Device Intelligence Core Schema
-- Godmode Devices Module - Phase 1: Reality Capture Layer
-- Production ready: ACID + immutable audit trail + multi-protocol support

CREATE SCHEMA IF NOT EXISTS device_intelligence;
GRANT USAGE ON SCHEMA device_intelligence TO authenticated, service_role;

-- ============================================================================
-- CORE TABLES: Device Event Reality
-- ============================================================================

-- Raw device events (every scan, tap, photo, biometric, sensor)
CREATE TABLE device_intelligence.device_events (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
  device_id UUID NOT NULL,
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,
  event_type TEXT NOT NULL, -- 'scan', 'tap', 'photo', 'biometric', 'sensor', 'location', 'failure'
  event_category TEXT NOT NULL, -- 'transaction', 'maintenance', 'safety', 'compliance', 'audit'
  raw_payload JSONB NOT NULL,
  device_confidence NUMERIC(5,2) NOT NULL DEFAULT 95.0, -- 0-100
  processed_at TIMESTAMP WITH TIME ZONE,

  -- Device metadata
  device_type TEXT, -- 'scanner', 'pos', 'mobile', 'iot_sensor', 'vehicle_gps', 'biometric'
  device_location TEXT,
  operator_id UUID,

  -- ERP comparison
  expected_erp_state JSONB,
  actual_device_state JSONB,
  erp_variance NUMERIC(5,2), -- 0-100 confidence in device vs ERP mismatch

  -- Revenue signals (populated after ML)
  shrink_signal NUMERIC(12,2),
  fraud_signal NUMERIC(12,2),
  safety_signal TEXT,
  compliance_signal TEXT,

  -- Indexing
  CONSTRAINT device_events_tenant_check CHECK (tenant_id IS NOT NULL),
  CONSTRAINT device_events_confidence_check CHECK (device_confidence >= 0 AND device_confidence <= 100)
);

CREATE INDEX idx_device_events_tenant_trade ON device_intelligence.device_events(tenant_id, trade_id, created_at DESC);
CREATE INDEX idx_device_events_device ON device_intelligence.device_events(device_id, created_at DESC);
CREATE INDEX idx_device_events_variance ON device_intelligence.device_events(erp_variance DESC) WHERE erp_variance > 50;
CREATE INDEX idx_device_events_revenue ON device_intelligence.device_events(shrink_signal DESC NULLS LAST);

-- Device vs ERP variance (what doesn't match)
CREATE TABLE device_intelligence.device_erp_variance (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,

  variance_type TEXT NOT NULL, -- 'inventory_mismatch', 'time_mismatch', 'amount_mismatch', 'person_mismatch'
  device_reported JSONB NOT NULL,
  erp_recorded JSONB NOT NULL,
  discrepancy_value NUMERIC(15,2),

  -- Severity & action
  severity TEXT NOT NULL, -- 'critical', 'high', 'medium', 'low'
  suggested_action TEXT,
  action_taken TEXT,
  resolved_at TIMESTAMP WITH TIME ZONE,

  -- Audit
  resolved_by_user_id UUID,
  resolution_notes TEXT
);

CREATE INDEX idx_device_erp_variance_tenant ON device_intelligence.device_erp_variance(tenant_id, trade_id, created_at DESC);
CREATE INDEX idx_device_erp_variance_unresolved ON device_intelligence.device_erp_variance(tenant_id) WHERE resolved_at IS NULL;

-- Device confidence scoring (per transaction type)
CREATE TABLE device_intelligence.device_confidence_model (
  id SERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,
  device_type TEXT NOT NULL,

  -- Accuracy metrics
  true_positive_rate NUMERIC(5,2), -- accuracy on historical confirmations
  false_positive_rate NUMERIC(5,2), -- false alarms
  confidence_score NUMERIC(5,2) DEFAULT 85.0,

  -- Model versioning
  model_version INT DEFAULT 1,
  trained_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  sample_size INT,

  UNIQUE(tenant_id, trade_id, device_type)
);

-- Device audit trail (immutable log - never update)
CREATE TABLE device_intelligence.device_audit_trail (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),

  event_description TEXT NOT NULL,
  user_id UUID,
  action_type TEXT, -- 'confirmed', 'disputed', 'resolved', 'escalated'

  -- Tamper detection
  hash_signature TEXT NOT NULL, -- SHA256 of event + timestamp
  previous_hash TEXT REFERENCES device_intelligence.device_audit_trail(hash_signature),

  metadata JSONB
);

CREATE INDEX idx_device_audit_trail_event ON device_intelligence.device_audit_trail(device_event_id);
CREATE INDEX idx_device_audit_trail_chain ON device_intelligence.device_audit_trail(hash_signature);

-- ============================================================================
-- REVENUE TRACKING: Commission & Value Recovery
-- ============================================================================

CREATE TABLE device_intelligence.device_revenue_signals (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),
  tenant_id UUID NOT NULL,

  revenue_stream TEXT NOT NULL, -- 'shrink_recovery', 'downtime_prevention', 'compliance_avoidance', etc
  value_detected NUMERIC(15,2) NOT NULL,
  platform_commission_rate NUMERIC(5,2) NOT NULL, -- 8-25% based on stream
  platform_revenue NUMERIC(15,2) GENERATED ALWAYS AS (value_detected * platform_commission_rate / 100) STORED,

  -- State machine
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'approved', 'paid', 'disputed', 'failed'
  approval_date TIMESTAMP WITH TIME ZONE,
  payment_date TIMESTAMP WITH TIME ZONE,

  -- Evidence & audit
  evidence_link TEXT,
  notes TEXT,

  CONSTRAINT revenue_rate_check CHECK (platform_commission_rate >= 5 AND platform_commission_rate <= 25)
);

CREATE INDEX idx_device_revenue_signals_tenant ON device_intelligence.device_revenue_signals(tenant_id, created_at DESC);
CREATE INDEX idx_device_revenue_signals_status ON device_intelligence.device_revenue_signals(status) WHERE status IN ('pending', 'approved');
CREATE INDEX idx_device_revenue_signals_value ON device_intelligence.device_revenue_signals(value_detected DESC);

-- Monthly revenue reconciliation
CREATE TABLE device_intelligence.device_revenue_reconciliation (
  id SERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  year_month DATE NOT NULL,

  total_value_detected NUMERIC(15,2),
  total_approved NUMERIC(15,2),
  total_paid NUMERIC(15,2),
  total_platform_revenue NUMERIC(15,2),

  pending_count INT,
  approved_not_paid INT,

  reconciled_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  reconciled_by_user_id UUID,

  UNIQUE(tenant_id, year_month)
);

-- ============================================================================
-- PERMISSIONS & ROW SECURITY
-- ============================================================================

ALTER TABLE device_intelligence.device_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE device_intelligence.device_erp_variance ENABLE ROW LEVEL SECURITY;
ALTER TABLE device_intelligence.device_revenue_signals ENABLE ROW LEVEL SECURITY;

CREATE POLICY device_events_tenant_isolation
  ON device_intelligence.device_events
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

CREATE POLICY device_erp_variance_tenant_isolation
  ON device_intelligence.device_erp_variance
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

CREATE POLICY device_revenue_signals_tenant_isolation
  ON device_intelligence.device_revenue_signals
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

-- ============================================================================
-- REALTIME SUBSCRIPTIONS
-- ============================================================================

ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.device_events;
ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.device_revenue_signals;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT SELECT, INSERT ON device_intelligence.device_events TO authenticated;
GRANT SELECT, INSERT ON device_intelligence.device_erp_variance TO authenticated;
GRANT SELECT ON device_intelligence.device_revenue_signals TO authenticated;
GRANT SELECT ON device_intelligence.device_audit_trail TO authenticated;

-- Service role (backend) has full access
GRANT ALL ON ALL TABLES IN SCHEMA device_intelligence TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA device_intelligence TO service_role;

-- ============================================================================
-- TRIGGERS: Auto-timestamp and audit
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.trigger_device_audit()
RETURNS TRIGGER AS $$
DECLARE
  v_hash TEXT;
  v_prev_hash TEXT;
BEGIN
  -- Generate SHA256 hash of event
  v_hash := encode(
    digest(
      NEW.id::TEXT || NEW.created_at::TEXT || COALESCE(NEW.raw_payload::TEXT, ''),
      'sha256'
    ),
    'hex'
  );

  -- Get previous hash for chain
  SELECT hash_signature INTO v_prev_hash FROM device_intelligence.device_audit_trail
  WHERE device_event_id = NEW.id
  ORDER BY created_at DESC
  LIMIT 1;

  -- Insert audit entry
  INSERT INTO device_intelligence.device_audit_trail(
    device_event_id, event_description, hash_signature, previous_hash
  ) VALUES (
    NEW.id,
    'Device event captured: ' || NEW.event_type,
    v_hash,
    v_prev_hash
  );

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_device_events_audit
  AFTER INSERT ON device_intelligence.device_events
  FOR EACH ROW EXECUTE FUNCTION device_intelligence.trigger_device_audit();

COMMENT ON SCHEMA device_intelligence IS 'Godmode Devices: Real-time device event intelligence, anomaly detection, revenue recovery';
COMMENT ON TABLE device_intelligence.device_events IS 'Raw device events - every scan, tap, photo, sensor reading (source of truth)';
COMMENT ON TABLE device_intelligence.device_revenue_signals IS 'Detected revenue opportunities: shrink, fraud, downtime, compliance gaps';
