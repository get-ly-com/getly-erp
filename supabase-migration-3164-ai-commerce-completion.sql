-- Migration 3164: Transaction Completion & Fulfillment

CREATE TABLE ai_commerce.transaction_completion (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  completion_status TEXT NOT NULL DEFAULT 'pending' CHECK (completion_status IN ('pending', 'in_progress', 'completed', 'failed')),
  delivery_method TEXT,
  payment_method TEXT,
  fulfillment_details JSONB DEFAULT '{}',
  completed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_completion_transaction ON ai_commerce.transaction_completion(transaction_id);
CREATE INDEX idx_completion_status ON ai_commerce.transaction_completion(completion_status);

CREATE TABLE ai_commerce.fulfillment_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  step_number INTEGER,
  step_name TEXT,
  step_status TEXT CHECK (step_status IN ('pending', 'completed', 'failed')),
  timestamp_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_fulfillment_log_transaction ON ai_commerce.fulfillment_log(transaction_id);

ALTER TABLE ai_commerce.transaction_completion ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.fulfillment_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY "completion_via_transaction" ON ai_commerce.transaction_completion
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "fulfillment_log_via_transaction" ON ai_commerce.fulfillment_log
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
