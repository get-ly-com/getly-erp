-- Migration 3160: Analytical Views for AI Commerce

CREATE VIEW ai_commerce.transaction_summary AS
SELECT
  t.id,
  t.tenant_id,
  t.initiator_company_id,
  t.responder_company_id,
  t.transaction_type,
  t.negotiation_status,
  t.final_price,
  COUNT(DISTINCT nr.id) as round_count,
  tp.delivery_quality_score,
  tp.payment_timeliness_score,
  t.created_at,
  t.updated_at
FROM ai_commerce.autonomous_transactions t
LEFT JOIN ai_commerce.negotiation_rounds nr ON t.id = nr.transaction_id
LEFT JOIN ai_commerce.transaction_performance tp ON t.id = tp.transaction_id
GROUP BY t.id, t.tenant_id, t.initiator_company_id, t.responder_company_id,
         t.transaction_type, t.negotiation_status, t.final_price,
         tp.delivery_quality_score, tp.payment_timeliness_score;

CREATE VIEW ai_commerce.company_transaction_metrics AS
SELECT
  c.id as company_id,
  COUNT(DISTINCT CASE WHEN at.initiator_company_id = c.id THEN at.id END) as transactions_initiated,
  COUNT(DISTINCT CASE WHEN at.responder_company_id = c.id THEN at.id END) as transactions_responded,
  COALESCE(ROUND(100.0 * COUNT(DISTINCT CASE WHEN at.negotiation_status = 'completed' THEN at.id END)
    / NULLIF(COUNT(DISTINCT at.id), 0), 2), 0) as completion_rate,
  COALESCE(AVG(tp.delivery_quality_score), 0) as avg_quality_score
FROM public.companies c
LEFT JOIN ai_commerce.autonomous_transactions at ON (c.id = at.initiator_company_id OR c.id = at.responder_company_id)
LEFT JOIN ai_commerce.transaction_performance tp ON at.id = tp.transaction_id
GROUP BY c.id;

CREATE VIEW ai_commerce.negotiation_efficiency AS
SELECT
  t.transaction_type,
  COUNT(*) as total_transactions,
  ROUND(AVG(nr.round_num), 2) as avg_rounds_to_agreement,
  COALESCE(ROUND(100.0 * COUNT(CASE WHEN t.negotiation_status = 'completed' THEN 1 END) / COUNT(*), 2), 0) as success_rate
FROM ai_commerce.autonomous_transactions t
LEFT JOIN ai_commerce.negotiation_rounds nr ON t.id = nr.transaction_id
GROUP BY t.transaction_type;
