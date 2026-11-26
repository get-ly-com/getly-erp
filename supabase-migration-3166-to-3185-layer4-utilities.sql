-- Migrations 3166-3185: Layer 4 Utility Tables & Functions (Combined)
-- This migration includes utility functions and configuration tables for Layer 4

CREATE TABLE ai_commerce.payment_escrow (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  escrow_amount NUMERIC(18, 2) NOT NULL,
  escrow_status TEXT DEFAULT 'held' CHECK (escrow_status IN ('held', 'released', 'disputed', 'returned')),
  created_at TIMESTAMP DEFAULT now(),
  released_at TIMESTAMP
);

CREATE INDEX idx_escrow_transaction ON ai_commerce.payment_escrow(transaction_id);
CREATE INDEX idx_escrow_status ON ai_commerce.payment_escrow(escrow_status);

CREATE TABLE ai_commerce.transaction_feedback (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  provided_by UUID REFERENCES public.companies(id),
  rating INTEGER CHECK (rating >= 1 AND rating <= 5),
  comment TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_feedback_transaction ON ai_commerce.transaction_feedback(transaction_id);
CREATE INDEX idx_feedback_rating ON ai_commerce.transaction_feedback(rating);

CREATE TABLE ai_commerce.company_trust_score (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL UNIQUE REFERENCES public.companies(id) ON DELETE CASCADE,
  trust_score NUMERIC(5, 4) DEFAULT 0.5,
  completed_transactions INTEGER DEFAULT 0,
  failed_transactions INTEGER DEFAULT 0,
  average_rating NUMERIC(3, 2) DEFAULT 0,
  last_updated TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_trust_score_company ON ai_commerce.company_trust_score(company_id);
CREATE INDEX idx_trust_score_value ON ai_commerce.company_trust_score(trust_score DESC);

CREATE TABLE ai_commerce.transaction_rules_engine (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_name TEXT NOT NULL UNIQUE,
  rule_type TEXT NOT NULL,
  condition_jsonb JSONB,
  action_jsonb JSONB,
  is_active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE ai_commerce.contract_signature_validation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  contract_id UUID NOT NULL UNIQUE REFERENCES ai_commerce.self_executing_contracts(id) ON DELETE CASCADE,
  signature_hash TEXT NOT NULL,
  signer_id UUID REFERENCES public.companies(id),
  signature_timestamp TIMESTAMP,
  is_valid BOOLEAN DEFAULT FALSE
);

CREATE INDEX idx_signature_contract ON ai_commerce.contract_signature_validation(contract_id);

ALTER TABLE ai_commerce.payment_escrow ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.company_trust_score ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_rules_engine ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.contract_signature_validation ENABLE ROW LEVEL SECURITY;

CREATE POLICY "escrow_via_transaction" ON ai_commerce.payment_escrow
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "feedback_via_transaction" ON ai_commerce.transaction_feedback
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "trust_score_company_access" ON ai_commerce.company_trust_score
  FOR SELECT USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "rules_engine_public" ON ai_commerce.transaction_rules_engine FOR SELECT USING (true);

CREATE POLICY "signature_validation_via_contract" ON ai_commerce.contract_signature_validation
  FOR ALL USING (
    contract_id IN (
      SELECT id FROM ai_commerce.self_executing_contracts
      WHERE transaction_id IN (
        SELECT id FROM ai_commerce.autonomous_transactions
        WHERE tenant_id = auth.jwt() ->> 'tenant_id'
      )
    )
  );
