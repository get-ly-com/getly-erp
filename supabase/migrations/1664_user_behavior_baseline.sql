-- Migration 1664: User Behavior Baseline for Anomaly Detection
-- Tracks typical user patterns: volume, time, action type, data size
-- Flags deviations: 2x typical volume, access at unusual hours, etc.

CREATE TABLE security.user_behavior_baseline (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  action_type TEXT NOT NULL CHECK (action_type IN (
    'read_records',
    'export_data',
    'write_record',
    'api_call',
    'login',
    'permission_change',
    'payment_approval'
  )),

  -- Typical volume
  typical_daily_count INT DEFAULT 0,  -- avg records accessed per day
  typical_daily_data_mb DECIMAL(10,2) DEFAULT 0,  -- avg data volume per day

  -- Typical times
  typical_hour_start INT,  -- business hours start (8)
  typical_hour_end INT,  -- business hours end (18)
  typical_days TEXT,  -- 'monday-friday', 'daily', etc.

  -- Standard deviation for anomaly detection
  std_dev_count INT DEFAULT 0,  -- standard deviation of daily counts
  std_dev_hour INT DEFAULT 0,  -- std dev of hour accessed

  -- Thresholds for anomaly (multiples of std dev)
  anomaly_threshold_multiplier DECIMAL(3,1) DEFAULT 2.0,  -- 2.0x normal = anomaly

  last_updated_at TIMESTAMP DEFAULT now(),
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, user_id, action_type)
);

-- User behavior anomaly events
CREATE TABLE security.user_behavior_anomaly (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  action_type TEXT NOT NULL,

  baseline_typical_count INT,
  actual_count INT,
  deviation_percent INT,  -- (actual - baseline) / baseline * 100

  expected_time_range TEXT,  -- 'business_hours', 'peak_hours'
  actual_time TIMESTAMP,
  is_outside_hours BOOLEAN,

  expected_data_size_mb DECIMAL(10,2),
  actual_data_size_mb DECIMAL(10,2),

  anomaly_score INT DEFAULT 0,  -- 0-100
  anomaly_reason TEXT,  -- 'volume_spike', 'off_hours_access', 'unusual_data_size'
  action_taken TEXT CHECK (action_taken IN ('logged', 'alerted', 'blocked')),

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Enable RLS
ALTER TABLE security.user_behavior_baseline ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.user_behavior_anomaly ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "user_behavior_baseline_read_own_tenant" ON security.user_behavior_baseline FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "user_behavior_baseline_read_self" ON security.user_behavior_baseline FOR SELECT
  USING (user_id = auth.uid());
CREATE POLICY "user_behavior_baseline_insert_own_tenant" ON security.user_behavior_baseline FOR INSERT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "user_behavior_baseline_update_own_tenant" ON security.user_behavior_baseline FOR UPDATE
  USING (tenant_id = auth.tenant_id());

CREATE POLICY "user_behavior_anomaly_read_admin_only" ON security.user_behavior_anomaly FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "user_behavior_anomaly_insert_own_tenant" ON security.user_behavior_anomaly FOR INSERT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "user_behavior_anomaly_update_own_tenant" ON security.user_behavior_anomaly FOR UPDATE
  USING (tenant_id = auth.tenant_id());

-- Seed baseline for typical accountant at Northwind
INSERT INTO security.user_behavior_baseline (
  tenant_id, user_id, action_type,
  typical_daily_count, typical_daily_data_mb,
  typical_hour_start, typical_hour_end,
  std_dev_count, std_dev_hour
)
  SELECT
    t.id,
    u.id,
    'export_data',
    100,  -- typical 100 rows/day
    5,    -- typical 5 MB/day
    8,    -- starts 8 AM
    18,   -- ends 6 PM
    20,   -- std dev 20
    2     -- std dev 2 hours
  FROM public.tenants t
  CROSS JOIN auth.users u
  WHERE t.slug = 'northwind'
    AND u.email ILIKE '%accountant%'
  ON CONFLICT DO NOTHING;

INSERT INTO security.user_behavior_baseline (
  tenant_id, user_id, action_type,
  typical_daily_count, typical_daily_data_mb,
  typical_hour_start, typical_hour_end,
  std_dev_count, std_dev_hour
)
  SELECT
    t.id,
    u.id,
    'read_records',
    500,  -- typical 500 records/day
    10,   -- typical 10 MB/day
    8,
    18,
    100,
    2
  FROM public.tenants t
  CROSS JOIN auth.users u
  WHERE t.slug = 'northwind'
    AND u.email ILIKE '%accountant%'
  ON CONFLICT DO NOTHING;

-- Revoke public access
REVOKE ALL ON security.user_behavior_baseline FROM PUBLIC, anon;
REVOKE ALL ON security.user_behavior_anomaly FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON security.user_behavior_baseline TO authenticated;
GRANT SELECT, INSERT, UPDATE ON security.user_behavior_anomaly TO authenticated;

-- Notify PostgREST
NOTIFY pgrst, 'reload schema';
