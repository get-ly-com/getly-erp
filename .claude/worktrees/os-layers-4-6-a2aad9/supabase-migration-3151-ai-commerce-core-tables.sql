-- Layer 4: AI-to-AI Commerce Engine (3151-3200)
-- Migration 3151: Core Tables - Autonomous Transactions & Negotiation

CREATE SCHEMA IF NOT EXISTS ai_commerce;

CREATE TABLE ai_commerce.autonomous_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  initiator_company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  responder_company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  transaction_type TEXT NOT NULL CHECK (transaction_type IN ('service', 'goods', 'lease', 'data', 'capital')),
  initial_requirements JSONB NOT NULL DEFAULT '{}',
  negotiation_status TEXT NOT NULL DEFAULT 'proposed' CHECK (negotiation_status IN ('proposed', 'negotiating', 'agreed', 'executing', 'completed', 'failed')),
  final_price NUMERIC(18, 2),
  final_terms JSONB,
  contract_id UUID,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_autonomous_transactions_initiator ON ai_commerce.autonomous_transactions(initiator_company_id);
CREATE INDEX idx_autonomous_transactions_responder ON ai_commerce.autonomous_transactions(responder_company_id);
CREATE INDEX idx_autonomous_transactions_type ON ai_commerce.autonomous_transactions(transaction_type);
CREATE INDEX idx_autonomous_transactions_status ON ai_commerce.autonomous_transactions(negotiation_status);
CREATE INDEX idx_autonomous_transactions_created ON ai_commerce.autonomous_transactions(created_at);
CREATE INDEX idx_autonomous_transactions_tenant ON ai_commerce.autonomous_transactions(tenant_id);

CREATE TABLE ai_commerce.negotiation_rounds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  round_num INTEGER NOT NULL,
  initiator_offer JSONB,
  responder_offer JSONB,
  initiator_reasoning TEXT,
  responder_reasoning TEXT,
  round_timestamp TIMESTAMP DEFAULT now(),
  UNIQUE (transaction_id, round_num)
);

CREATE INDEX idx_negotiation_rounds_transaction ON ai_commerce.negotiation_rounds(transaction_id);
CREATE INDEX idx_negotiation_rounds_round ON ai_commerce.negotiation_rounds(round_num);

ALTER TABLE ai_commerce.autonomous_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.negotiation_rounds ENABLE ROW LEVEL SECURITY;

CREATE POLICY "autonomous_transactions_tenant_isolation" ON ai_commerce.autonomous_transactions
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

CREATE POLICY "negotiation_rounds_via_transaction" ON ai_commerce.negotiation_rounds
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
