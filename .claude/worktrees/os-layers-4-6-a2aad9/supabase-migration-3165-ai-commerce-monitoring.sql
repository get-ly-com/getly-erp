-- Migration 3165: Real-time Monitoring & Alerts

CREATE TABLE ai_commerce.transaction_monitoring (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  health_score NUMERIC(3, 2) DEFAULT 1.0,
  alert_flags TEXT[] DEFAULT '{}',
  last_checked TIMESTAMP DEFAULT now(),
  next_check TIMESTAMP
);

CREATE INDEX idx_monitoring_transaction ON ai_commerce.transaction_monitoring(transaction_id);
CREATE INDEX idx_monitoring_health ON ai_commerce.transaction_monitoring(health_score);

CREATE TABLE ai_commerce.alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  alert_type TEXT NOT NULL,
  severity TEXT NOT NULL CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  message TEXT,
  acknowledged BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_alerts_transaction ON ai_commerce.alerts(transaction_id);
CREATE INDEX idx_alerts_severity ON ai_commerce.alerts(severity);
CREATE INDEX idx_alerts_acknowledged ON ai_commerce.alerts(acknowledged);

CREATE TABLE ai_commerce.alert_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  alert_type TEXT NOT NULL UNIQUE,
  condition_jsonb JSONB,
  auto_resolve BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT now()
);

ALTER TABLE ai_commerce.transaction_monitoring ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.alert_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "monitoring_via_transaction" ON ai_commerce.transaction_monitoring
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "alerts_via_transaction" ON ai_commerce.alerts
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "alert_rules_public" ON ai_commerce.alert_rules FOR SELECT USING (true);
