-- MIGRATION 1903: Device Revenue Stacking Engine
-- Multi-stream revenue calculation (shrink, downtime, compliance, labor, safety, fraud)

CREATE TABLE device_intelligence.revenue_stream_config (
  id SERIAL PRIMARY KEY,

  -- Revenue stream definition
  stream_name TEXT NOT NULL UNIQUE, -- 'shrink_recovery', 'downtime_prevention', etc
  stream_description TEXT,

  -- Commission structure
  platform_commission_percent NUMERIC(5,2) NOT NULL, -- default %
  min_value_to_trigger NUMERIC(15,2), -- minimum $ to record
  recovery_verification_required BOOLEAN DEFAULT TRUE,

  -- Auto-scaling (commission increases with volume)
  volume_tier_1_max NUMERIC(15,2), -- up to this value
  volume_tier_1_percent NUMERIC(5,2),
  volume_tier_2_max NUMERIC(15,2),
  volume_tier_2_percent NUMERIC(5,2),
  volume_tier_3_percent NUMERIC(5,2), -- over tier_2_max

  -- Related actions
  related_response_actions TEXT[], -- ['create_investigation_case', 'file_insurance_claim']

  -- Status
  is_active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  CONSTRAINT commission_percent_check CHECK (platform_commission_percent >= 5 AND platform_commission_percent <= 25)
);

-- Revenue streams (pre-configured)
INSERT INTO device_intelligence.revenue_stream_config(
  stream_name, stream_description, platform_commission_percent, min_value_to_trigger,
  volume_tier_1_max, volume_tier_1_percent,
  volume_tier_2_max, volume_tier_2_percent,
  volume_tier_3_percent,
  related_response_actions
) VALUES
  ('shrink_recovery', 'Inventory shrink detected and recovered', 12, 50,
   10000, 12, 50000, 14, 16,
   '{create_investigation_case,file_insurance_claim,update_inventory}'),

  ('downtime_prevention', 'Equipment failure predicted and prevented', 8, 100,
   25000, 8, 100000, 10, 12,
   '{create_maintenance_order,order_spare_part,notify_field_service}'),

  ('compliance_avoidance', 'Regulatory violations detected early', 10, 200,
   50000, 10, 250000, 12, 15,
   '{file_compliance_report,notify_audit,lock_device}'),

  ('labor_efficiency', 'Actual vs logged time optimized', 5, 50,
   15000, 5, 75000, 7, 9,
   '{update_rota,adjust_schedule,calculate_adjustment}'),

  ('safety_incident_prevention', 'Safety hazards detected', 7, 100,
   20000, 7, 100000, 9, 11,
   '{create_safety_case,notify_safety_officer,update_training}'),

  ('fraud_detection', 'Embezzlement/payment fraud caught early', 15, 200,
   10000, 15, 50000, 18, 20,
   '{create_investigation_case,notify_audit,file_police_report}'),

  ('device_lifecycle_optimization', 'Device failures prevented, utilization optimized', 10, 75,
   30000, 10, 150000, 12, 15,
   '{order_spare_device,schedule_replacement,update_assets}');

-- ============================================================================
-- REVENUE CALCULATION & TRACKING
-- ============================================================================

CREATE TABLE device_intelligence.revenue_detection (
  id BIGSERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,

  -- Relationship
  device_event_id BIGINT REFERENCES device_intelligence.device_events(id),
  executed_response_id BIGINT REFERENCES device_intelligence.executed_response(id),

  -- Identification
  tenant_id UUID NOT NULL,
  trade_id SMALLINT NOT NULL,

  -- Which revenue stream
  revenue_stream_id INT REFERENCES device_intelligence.revenue_stream_config(id),

  -- Detection details
  detection_method TEXT, -- 'ml_anomaly', 'rule_based', 'pattern_match', 'threshold_breach'
  raw_value_detected NUMERIC(15,2) NOT NULL,

  -- Commission calculation (tiered)
  applied_commission_percent NUMERIC(5,2) NOT NULL,
  platform_revenue NUMERIC(15,2) GENERATED ALWAYS AS (raw_value_detected * applied_commission_percent / 100) STORED,

  -- State machine
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'approved', 'paid', 'disputed', 'failed'

  -- Approval workflow
  submitted_for_approval_at TIMESTAMP WITH TIME ZONE,
  approved_at TIMESTAMP WITH TIME ZONE,
  approved_by_user_id UUID,

  -- Payment
  paid_at TIMESTAMP WITH TIME ZONE,
  payment_reference TEXT,

  -- Verification
  verification_status TEXT DEFAULT 'unverified', -- 'unverified', 'verified', 'disputed'
  verification_evidence_link TEXT,
  verified_at TIMESTAMP WITH TIME ZONE,

  -- Dispute
  disputed_at TIMESTAMP WITH TIME ZONE,
  dispute_reason TEXT,
  dispute_resolved_at TIMESTAMP WITH TIME ZONE,

  -- Metadata
  confidence_score NUMERIC(5,2),
  tags TEXT[],
  notes TEXT,

  CONSTRAINT commission_percent_check CHECK (applied_commission_percent >= 5 AND applied_commission_percent <= 25),
  CONSTRAINT value_check CHECK (raw_value_detected >= 0)
);

CREATE INDEX idx_revenue_detection_tenant ON device_intelligence.revenue_detection(tenant_id, created_at DESC);
CREATE INDEX idx_revenue_detection_status ON device_intelligence.revenue_detection(status) WHERE status IN ('pending', 'approved');
CREATE INDEX idx_revenue_detection_stream ON device_intelligence.revenue_detection(revenue_stream_id);
CREATE INDEX idx_revenue_detection_pending_payment ON device_intelligence.revenue_detection(approved_at) WHERE status = 'approved' AND paid_at IS NULL;

-- ============================================================================
-- REVENUE AGGREGATION & REPORTING
-- ============================================================================

CREATE TABLE device_intelligence.daily_revenue_summary (
  id SERIAL PRIMARY KEY,
  date DATE NOT NULL,

  -- Totals
  total_value_detected NUMERIC(15,2) DEFAULT 0,
  total_pending NUMERIC(15,2) DEFAULT 0,
  total_approved NUMERIC(15,2) DEFAULT 0,
  total_paid NUMERIC(15,2) DEFAULT 0,
  total_platform_revenue NUMERIC(15,2) DEFAULT 0,

  -- By stream
  revenue_by_stream JSONB DEFAULT '{}'::JSONB,

  -- Counts
  detection_count INT DEFAULT 0,
  pending_count INT DEFAULT 0,
  approved_count INT DEFAULT 0,
  paid_count INT DEFAULT 0,

  -- Performance
  avg_time_to_approval_hours NUMERIC(10,2),
  avg_time_to_payment_hours NUMERIC(10,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(date)
);

CREATE TABLE device_intelligence.customer_revenue_tracking (
  id SERIAL PRIMARY KEY,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  -- Customer
  tenant_id UUID NOT NULL UNIQUE,

  -- Lifetime revenue
  lifetime_value_detected NUMERIC(15,2) DEFAULT 0,
  lifetime_platform_revenue NUMERIC(15,2) DEFAULT 0,

  -- Current month
  month_value_detected NUMERIC(15,2),
  month_platform_revenue NUMERIC(15,2),

  -- By stream (top 3)
  top_revenue_streams JSONB, -- [{stream, total_revenue, detection_count}, ...]

  -- Performance
  detections_this_month INT,
  approval_rate_percent NUMERIC(5,2),
  payment_rate_percent NUMERIC(5,2),

  -- Last activity
  last_detection_at TIMESTAMP WITH TIME ZONE,
  last_payment_at TIMESTAMP WITH TIME ZONE,

  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_customer_revenue_tracking_tenant ON device_intelligence.customer_revenue_tracking(tenant_id);

-- ============================================================================
-- REVENUE CALCULATION FUNCTIONS
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.calculate_revenue_tier(
  p_stream_id INT,
  p_value NUMERIC
)
RETURNS TABLE(
  applied_percent NUMERIC,
  platform_revenue NUMERIC
) AS $$
DECLARE
  v_config RECORD;
  v_applied_percent NUMERIC;
BEGIN
  SELECT * INTO v_config FROM device_intelligence.revenue_stream_config WHERE id = p_stream_id;

  -- Determine tier based on value
  IF p_value <= COALESCE(v_config.volume_tier_1_max, 10000) THEN
    v_applied_percent := v_config.volume_tier_1_percent;
  ELSIF p_value <= COALESCE(v_config.volume_tier_2_max, 50000) THEN
    v_applied_percent := v_config.volume_tier_2_percent;
  ELSE
    v_applied_percent := v_config.volume_tier_3_percent;
  END IF;

  RETURN QUERY SELECT
    v_applied_percent,
    p_value * v_applied_percent / 100;
END;
$$ LANGUAGE plpgsql;

-- Record revenue detection
CREATE OR REPLACE FUNCTION device_intelligence.record_revenue_detection(
  p_device_event_id BIGINT,
  p_revenue_stream_id INT,
  p_value_detected NUMERIC,
  p_confidence_score NUMERIC
)
RETURNS TABLE(
  revenue_detection_id BIGINT,
  platform_revenue NUMERIC,
  status TEXT
) AS $$
DECLARE
  v_device_event RECORD;
  v_applied_percent NUMERIC;
  v_platform_revenue NUMERIC;
  v_revenue_detection_id BIGINT;
BEGIN
  -- Get device event context
  SELECT * INTO v_device_event FROM device_intelligence.device_events WHERE id = p_device_event_id;
  IF NOT FOUND THEN
    RETURN QUERY SELECT NULL::BIGINT, NULL::NUMERIC, 'Device event not found'::TEXT;
    RETURN;
  END IF;

  -- Calculate tiered commission
  SELECT * INTO v_applied_percent, v_platform_revenue
  FROM device_intelligence.calculate_revenue_tier(p_revenue_stream_id, p_value_detected);

  -- Insert revenue detection
  INSERT INTO device_intelligence.revenue_detection(
    device_event_id,
    tenant_id,
    trade_id,
    revenue_stream_id,
    detection_method,
    raw_value_detected,
    applied_commission_percent,
    confidence_score,
    status
  ) VALUES (
    p_device_event_id,
    v_device_event.tenant_id,
    v_device_event.trade_id,
    p_revenue_stream_id,
    'ml_anomaly',
    p_value_detected,
    v_applied_percent,
    p_confidence_score,
    'pending'
  )
  RETURNING revenue_detection.id INTO v_revenue_detection_id;

  -- Update daily summary
  INSERT INTO device_intelligence.daily_revenue_summary(
    date, total_value_detected, total_pending, total_platform_revenue, detection_count, pending_count
  ) VALUES (
    CURRENT_DATE, p_value_detected, v_platform_revenue, v_platform_revenue, 1, 1
  )
  ON CONFLICT (date) DO UPDATE SET
    total_value_detected = daily_revenue_summary.total_value_detected + EXCLUDED.total_value_detected,
    total_pending = daily_revenue_summary.total_pending + EXCLUDED.total_pending,
    total_platform_revenue = daily_revenue_summary.total_platform_revenue + EXCLUDED.total_platform_revenue,
    detection_count = daily_revenue_summary.detection_count + EXCLUDED.detection_count,
    pending_count = daily_revenue_summary.pending_count + EXCLUDED.pending_count,
    updated_at = NOW();

  RETURN QUERY SELECT v_revenue_detection_id, v_platform_revenue, 'recorded'::TEXT;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- REALTIME SUBSCRIPTIONS
-- ============================================================================

ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.revenue_detection;
ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.daily_revenue_summary;
ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.customer_revenue_tracking;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT SELECT ON device_intelligence.revenue_stream_config TO authenticated;
GRANT SELECT ON device_intelligence.revenue_detection TO authenticated;
GRANT SELECT ON device_intelligence.daily_revenue_summary TO authenticated;
GRANT SELECT ON device_intelligence.customer_revenue_tracking TO authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA device_intelligence TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA device_intelligence TO service_role;

COMMENT ON TABLE device_intelligence.revenue_detection IS 'Individual revenue detections - shrink, fraud, downtime, compliance, labor, safety, device lifecycle';
COMMENT ON TABLE device_intelligence.daily_revenue_summary IS 'Aggregated daily revenue metrics across all streams';
COMMENT ON TABLE device_intelligence.customer_revenue_tracking IS 'Customer lifetime and monthly revenue tracking';
