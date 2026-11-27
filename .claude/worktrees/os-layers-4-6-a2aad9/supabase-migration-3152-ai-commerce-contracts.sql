-- Migration 3152: Self-Executing Contracts & Performance Tracking

CREATE TABLE ai_commerce.self_executing_contracts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  contract_hash TEXT NOT NULL UNIQUE,
  parties_signatures JSONB NOT NULL DEFAULT '{}',
  execution_trigger TEXT,
  is_self_executed BOOLEAN DEFAULT FALSE,
  executed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_self_executing_contracts_transaction ON ai_commerce.self_executing_contracts(transaction_id);
CREATE INDEX idx_self_executing_contracts_hash ON ai_commerce.self_executing_contracts(contract_hash);
CREATE INDEX idx_self_executing_contracts_executed ON ai_commerce.self_executing_contracts(is_self_executed);

CREATE TABLE ai_commerce.transaction_performance (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  delivery_quality_score NUMERIC(3, 2) CHECK (delivery_quality_score >= 0 AND delivery_quality_score <= 1),
  payment_timeliness_score NUMERIC(3, 2) CHECK (payment_timeliness_score >= 0 AND payment_timeliness_score <= 1),
  dispute_resolution_score NUMERIC(3, 2) CHECK (dispute_resolution_score >= 0 AND dispute_resolution_score <= 1),
  repeat_likelihood NUMERIC(3, 2) CHECK (repeat_likelihood >= 0 AND repeat_likelihood <= 1),
  review_summary TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_transaction_performance_transaction ON ai_commerce.transaction_performance(transaction_id);

ALTER TABLE ai_commerce.self_executing_contracts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_performance ENABLE ROW LEVEL SECURITY;

CREATE POLICY "self_executing_contracts_via_transaction" ON ai_commerce.self_executing_contracts
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "transaction_performance_via_transaction" ON ai_commerce.transaction_performance
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
