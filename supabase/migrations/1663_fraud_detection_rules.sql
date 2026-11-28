-- Migration 1663: Fraud Detection Rules and Risk Scoring
-- Suspicious patterns: new location, bulk export, permission escalation, etc.
-- Risk score >80 triggers MFA + human review; >90 blocks immediately

CREATE TABLE security.fraud_detection_rule (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_name TEXT NOT NULL,
  description TEXT,
  pattern_type TEXT NOT NULL CHECK (pattern_type IN (
    'login_new_location',
    'login_new_device',
    'bulk_export',
    'permission_escalation',
    'failed_login_attempts',
    'unusual_time_access',
    'mass_data_access',
    'api_rate_spike'
  )),
  threshold_value INT,  -- e.g., 5 failed attempts, 50K rows exported, 100 API calls/min
  threshold_time_window_seconds INT,  -- e.g., 60 seconds
  risk_score_points INT DEFAULT 25,  -- points added to user's risk score
  action TEXT NOT NULL CHECK (action IN ('log', 'alert', 'mfa_required', 'block')),
  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, pattern_type)
);

-- Suspicious activity detection log
CREATE TABLE security.suspicious_activity (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  rule_id BIGINT REFERENCES security.fraud_detection_rule(id),
  pattern_type TEXT NOT NULL,
  risk_score INT DEFAULT 0,  -- 0-100
  evidence JSONB NOT NULL,  -- {login_time, device_fp, location, ip, action_volume}
  action_taken TEXT CHECK (action_taken IN ('logged', 'alerted', 'mfa_required', 'blocked')),
  user_response TEXT,  -- 'confirmed', 'disputed'
  resolved_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- User fraud risk history (rolling window)
CREATE TABLE security.user_fraud_risk (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  total_risk_score INT DEFAULT 0,  -- cumulative from last 24 hours
  incident_count INT DEFAULT 0,  -- number of suspicious activities in last 24h
  last_incident_at TIMESTAMP,
  mfa_required_until TIMESTAMP,  -- MFA required until this time
  is_flagged BOOLEAN DEFAULT false,  -- manual flag for review
  flagged_reason TEXT,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, user_id)
);

-- Enable RLS
ALTER TABLE security.fraud_detection_rule ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.suspicious_activity ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.user_fraud_risk ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "fraud_detection_rule_read_own_tenant" ON security.fraud_detection_rule FOR SELECT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "fraud_detection_rule_write_admin_only" ON security.fraud_detection_rule FOR INSERT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

CREATE POLICY "suspicious_activity_read_admin_only" ON security.suspicious_activity FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "suspicious_activity_insert_own_tenant" ON security.suspicious_activity FOR INSERT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "suspicious_activity_update_self" ON security.suspicious_activity FOR UPDATE
  USING (
    (user_id = auth.uid() OR tenant_id = auth.tenant_id())
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );

CREATE POLICY "user_fraud_risk_read_own_tenant" ON security.user_fraud_risk FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "user_fraud_risk_read_self" ON security.user_fraud_risk FOR SELECT
  USING (user_id = auth.uid());
CREATE POLICY "user_fraud_risk_insert_own_tenant" ON security.user_fraud_risk FOR INSERT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "user_fraud_risk_update_own_tenant" ON security.user_fraud_risk FOR UPDATE
  USING (tenant_id = auth.tenant_id());

-- Seed fraud detection rules
INSERT INTO security.fraud_detection_rule (tenant_id, rule_name, pattern_type, threshold_value, threshold_time_window_seconds, risk_score_points, action)
  SELECT
    t.id,
    'Login from new geographic location',
    'login_new_location',
    1,  -- any new location
    86400,  -- 24h window
    30,
    'log'
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.fraud_detection_rule (tenant_id, rule_name, pattern_type, threshold_value, threshold_time_window_seconds, risk_score_points, action)
  SELECT
    t.id,
    'Bulk export high volume',
    'bulk_export',
    5000,  -- 5000+ rows
    60,  -- within 1 minute
    50,
    'alert'
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.fraud_detection_rule (tenant_id, rule_name, pattern_type, threshold_value, threshold_time_window_seconds, risk_score_points, action)
  SELECT
    t.id,
    'Failed login attempts',
    'failed_login_attempts',
    5,  -- 5+ failed attempts
    600,  -- within 10 minutes
    40,
    'mfa_required'
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.fraud_detection_rule (tenant_id, rule_name, pattern_type, threshold_value, threshold_time_window_seconds, risk_score_points, action)
  SELECT
    t.id,
    'Permission escalation attempt',
    'permission_escalation',
    1,  -- any escalation attempt
    3600,  -- 1 hour
    60,
    'alert'
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

-- Revoke public access
REVOKE ALL ON security.fraud_detection_rule FROM PUBLIC, anon;
REVOKE ALL ON security.suspicious_activity FROM PUBLIC, anon;
REVOKE ALL ON security.user_fraud_risk FROM PUBLIC, anon;
GRANT SELECT, INSERT ON security.fraud_detection_rule TO authenticated;
GRANT SELECT, INSERT, UPDATE ON security.suspicious_activity TO authenticated;
GRANT SELECT, INSERT, UPDATE ON security.user_fraud_risk TO authenticated;

-- Notify PostgREST
NOTIFY pgrst, 'reload schema';
