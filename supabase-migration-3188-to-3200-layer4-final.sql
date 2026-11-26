-- Migrations 3188-3200: Layer 4 Final Infrastructure & Utilities (Combined)

CREATE TABLE ai_commerce.transaction_caching (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  cache_key TEXT,
  cached_data JSONB,
  cache_expiry TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_cache_transaction ON ai_commerce.transaction_caching(transaction_id);
CREATE INDEX idx_cache_expiry ON ai_commerce.transaction_caching(cache_expiry);

CREATE TABLE ai_commerce.batch_operations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_type TEXT NOT NULL,
  transaction_ids UUID[] NOT NULL DEFAULT '{}',
  operation_status TEXT DEFAULT 'queued' CHECK (operation_status IN ('queued', 'processing', 'completed', 'failed')),
  created_at TIMESTAMP DEFAULT now(),
  completed_at TIMESTAMP
);

CREATE INDEX idx_batch_status ON ai_commerce.batch_operations(operation_status);

CREATE TABLE ai_commerce.transaction_migration_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  source_system TEXT,
  migration_timestamp TIMESTAMP DEFAULT now()
);

CREATE TABLE ai_commerce.integration_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  integration_type TEXT NOT NULL,
  request_data JSONB,
  response_data JSONB,
  status_code INTEGER,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_integration_transaction ON ai_commerce.integration_logs(transaction_id);
CREATE INDEX idx_integration_type ON ai_commerce.integration_logs(integration_type);

CREATE TABLE ai_commerce.performance_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_name TEXT NOT NULL,
  metric_value NUMERIC(18, 4),
  measurement_timestamp TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_metrics_name ON ai_commerce.performance_metrics(metric_name);
CREATE INDEX idx_metrics_timestamp ON ai_commerce.performance_metrics(measurement_timestamp DESC);

CREATE TABLE ai_commerce.system_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  config_key TEXT NOT NULL UNIQUE,
  config_value JSONB,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE ai_commerce.transaction_rollback_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  rollback_reason TEXT,
  original_state JSONB,
  rolled_back_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_rollback_transaction ON ai_commerce.transaction_rollback_log(transaction_id);

CREATE TABLE ai_commerce.transaction_state_machine (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  current_state TEXT,
  previous_state TEXT,
  state_change_reason TEXT,
  transitioned_at TIMESTAMP DEFAULT now()
);

CREATE TABLE ai_commerce.compliance_audit_trail (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  compliance_check TEXT,
  check_result TEXT CHECK (check_result IN ('pass', 'fail', 'warning')),
  details JSONB,
  checked_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_compliance_transaction ON ai_commerce.compliance_audit_trail(transaction_id);
CREATE INDEX idx_compliance_result ON ai_commerce.compliance_audit_trail(check_result);

ALTER TABLE ai_commerce.transaction_caching ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.batch_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_migration_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.integration_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.performance_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.system_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_rollback_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_state_machine ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.compliance_audit_trail ENABLE ROW LEVEL SECURITY;

-- Public read policies for system tables
CREATE POLICY "cache_via_transaction" ON ai_commerce.transaction_caching
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "batch_operations_public_read" ON ai_commerce.batch_operations FOR SELECT USING (true);
CREATE POLICY "metrics_public_read" ON ai_commerce.performance_metrics FOR SELECT USING (true);
CREATE POLICY "system_config_public_read" ON ai_commerce.system_config FOR SELECT USING (true);
