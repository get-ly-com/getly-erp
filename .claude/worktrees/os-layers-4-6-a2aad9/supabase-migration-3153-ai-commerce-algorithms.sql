-- Migration 3153: Negotiation Algorithms & Contract Templates

CREATE TABLE ai_commerce.negotiation_algorithms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_type TEXT NOT NULL,
  algorithm_params JSONB NOT NULL DEFAULT '{}',
  negotiation_style TEXT NOT NULL CHECK (negotiation_style IN ('aggressive', 'fair', 'collaborative')),
  price_discovery_method TEXT NOT NULL,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (transaction_type, negotiation_style)
);

CREATE INDEX idx_negotiation_algorithms_type ON ai_commerce.negotiation_algorithms(transaction_type);
CREATE INDEX idx_negotiation_algorithms_style ON ai_commerce.negotiation_algorithms(negotiation_style);

CREATE TABLE ai_commerce.contract_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_type TEXT NOT NULL,
  template_data JSONB NOT NULL DEFAULT '{}',
  success_rate NUMERIC(5, 4) DEFAULT 0.0,
  avg_negotiation_rounds INTEGER DEFAULT 0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (transaction_type)
);

CREATE INDEX idx_contract_templates_type ON ai_commerce.contract_templates(transaction_type);
CREATE INDEX idx_contract_templates_success ON ai_commerce.contract_templates(success_rate DESC);

CREATE TABLE ai_commerce.transaction_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  total_transactions BIGINT DEFAULT 0,
  total_volume NUMERIC(18, 2) DEFAULT 0,
  success_rate NUMERIC(5, 4) DEFAULT 0.0,
  avg_days_to_complete INTEGER DEFAULT 0,
  updated_at TIMESTAMP DEFAULT now()
);

CREATE UNIQUE INDEX idx_transaction_history_company ON ai_commerce.transaction_history(company_id);
CREATE INDEX idx_transaction_history_success ON ai_commerce.transaction_history(success_rate DESC);

ALTER TABLE ai_commerce.negotiation_algorithms ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.contract_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_history ENABLE ROW LEVEL SECURITY;

CREATE POLICY "negotiation_algorithms_public_read" ON ai_commerce.negotiation_algorithms
  FOR SELECT USING (true);

CREATE POLICY "contract_templates_public_read" ON ai_commerce.contract_templates
  FOR SELECT USING (true);

CREATE POLICY "transaction_history_company_access" ON ai_commerce.transaction_history
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
