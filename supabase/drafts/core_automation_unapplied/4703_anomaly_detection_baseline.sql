-- 4703: Anomaly Detection Baseline
-- Statistical models for detecting unusual customer behavior

CREATE TABLE core_automation.anomaly_baseline (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  
  -- Baseline metrics (from historical data)
  avg_order_value numeric(18, 2),
  std_dev_order_value numeric(18, 2),
  
  avg_orders_per_week numeric(5, 2),
  std_dev_orders_per_week numeric(5, 2),
  
  typical_days_between_orders numeric(10, 2),
  
  -- Risk scoring
  current_z_score numeric(10, 2), -- Standard deviations from mean
  is_anomalous boolean DEFAULT false,
  
  calculated_at timestamptz DEFAULT now(),
  UNIQUE (tenant_id, customer_id)
);

CREATE INDEX idx_anomaly_baseline_tenant ON core_automation.anomaly_baseline(tenant_id);
CREATE INDEX idx_anomaly_baseline_anomalous ON core_automation.anomaly_baseline(tenant_id) WHERE is_anomalous;

ALTER TABLE core_automation.anomaly_baseline ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anomaly baseline: service key access" ON core_automation.anomaly_baseline
  FOR ALL USING (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.anomaly_baseline TO authenticated;

COMMENT ON TABLE core_automation.anomaly_baseline IS 'Statistical baseline for anomaly detection. Z-score > 3 indicates anomaly.';
