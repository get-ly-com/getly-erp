-- Migration 3161: Transaction Event Queue

CREATE TABLE ai_commerce.transaction_event_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL,
  event_payload JSONB,
  processing_status TEXT DEFAULT 'pending' CHECK (processing_status IN ('pending', 'processing', 'completed', 'failed')),
  created_at TIMESTAMP DEFAULT now(),
  processed_at TIMESTAMP
);

CREATE INDEX idx_event_queue_transaction ON ai_commerce.transaction_event_queue(transaction_id);
CREATE INDEX idx_event_queue_status ON ai_commerce.transaction_event_queue(processing_status);
CREATE INDEX idx_event_queue_created ON ai_commerce.transaction_event_queue(created_at);
CREATE INDEX idx_event_queue_type_status ON ai_commerce.transaction_event_queue(event_type, processing_status);

ALTER TABLE ai_commerce.transaction_event_queue ENABLE ROW LEVEL SECURITY;

CREATE POLICY "event_queue_via_transaction" ON ai_commerce.transaction_event_queue
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
