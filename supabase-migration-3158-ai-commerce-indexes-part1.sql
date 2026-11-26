-- Migration 3158: Additional Indexes for AI Commerce

CREATE INDEX idx_autonomous_transactions_tenant_status ON ai_commerce.autonomous_transactions(tenant_id, negotiation_status);
CREATE INDEX idx_autonomous_transactions_created_tenant ON ai_commerce.autonomous_transactions(created_at DESC, tenant_id);
CREATE INDEX idx_negotiation_rounds_timestamp ON ai_commerce.negotiation_rounds(round_timestamp DESC);
CREATE INDEX idx_self_executing_contracts_tenant ON ai_commerce.self_executing_contracts(
  (v -> 'transaction_id') USING gin
);
CREATE INDEX idx_transaction_performance_scores ON ai_commerce.transaction_performance(
  delivery_quality_score DESC, payment_timeliness_score DESC
);
