-- Migration 3163: Dispute Resolution Tables

CREATE TABLE ai_commerce.disputes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  dispute_type TEXT NOT NULL,
  initiator_id UUID REFERENCES public.companies(id),
  resolution_status TEXT DEFAULT 'open' CHECK (resolution_status IN ('open', 'in_resolution', 'settled', 'escalated')),
  evidence JSONB DEFAULT '{}',
  resolution_notes TEXT,
  created_at TIMESTAMP DEFAULT now(),
  resolved_at TIMESTAMP
);

CREATE INDEX idx_disputes_transaction ON ai_commerce.disputes(transaction_id);
CREATE INDEX idx_disputes_status ON ai_commerce.disputes(resolution_status);
CREATE INDEX idx_disputes_created ON ai_commerce.disputes(created_at DESC);

CREATE TABLE ai_commerce.dispute_resolution_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispute_type TEXT NOT NULL UNIQUE,
  escalation_threshold INTEGER DEFAULT 3,
  auto_resolution BOOLEAN DEFAULT FALSE,
  resolution_logic JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now()
);

ALTER TABLE ai_commerce.disputes ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.dispute_resolution_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "disputes_via_transaction" ON ai_commerce.disputes
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "dispute_resolution_rules_public" ON ai_commerce.dispute_resolution_rules FOR SELECT USING (true);
