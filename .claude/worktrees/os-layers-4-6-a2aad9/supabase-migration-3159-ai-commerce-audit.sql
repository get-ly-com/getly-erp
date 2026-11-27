-- Migration 3159: Audit and Logging Tables

CREATE TABLE ai_commerce.transaction_audit_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL,
  event_data JSONB,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_transaction_audit_transaction ON ai_commerce.transaction_audit_log(transaction_id);
CREATE INDEX idx_transaction_audit_event ON ai_commerce.transaction_audit_log(event_type);
CREATE INDEX idx_transaction_audit_created ON ai_commerce.transaction_audit_log(created_at DESC);

CREATE TABLE ai_commerce.negotiation_analytics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  metric_type TEXT NOT NULL,
  metric_value NUMERIC(18, 4),
  period_start DATE,
  period_end DATE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_negotiation_analytics_company ON ai_commerce.negotiation_analytics(company_id);
CREATE INDEX idx_negotiation_analytics_metric ON ai_commerce.negotiation_analytics(metric_type);
CREATE INDEX idx_negotiation_analytics_period ON ai_commerce.negotiation_analytics(period_start, period_end);

ALTER TABLE ai_commerce.transaction_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.negotiation_analytics ENABLE ROW LEVEL SECURITY;

CREATE POLICY "transaction_audit_via_transaction" ON ai_commerce.transaction_audit_log
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "negotiation_analytics_company_access" ON ai_commerce.negotiation_analytics
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
