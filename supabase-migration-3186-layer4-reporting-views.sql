-- Migration 3186: Layer 4 Reporting Views & Analytics

CREATE VIEW ai_commerce.transaction_pipeline AS
SELECT
  negotiation_status,
  COUNT(*) as transaction_count,
  ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM ai_commerce.autonomous_transactions), 2) as percentage,
  ROUND(AVG(EXTRACT(EPOCH FROM (now() - created_at)) / 3600), 2) as avg_hours_in_stage
FROM ai_commerce.autonomous_transactions
GROUP BY negotiation_status;

CREATE VIEW ai_commerce.negotiation_round_analytics AS
SELECT
  t.transaction_type,
  COUNT(*) as total_rounds,
  ROUND(AVG(nr.round_num), 2) as avg_round_number,
  MAX(nr.round_num) as max_rounds,
  MIN(nr.round_num) as min_rounds
FROM ai_commerce.autonomous_transactions t
JOIN ai_commerce.negotiation_rounds nr ON t.id = nr.transaction_id
GROUP BY t.transaction_type;

CREATE VIEW ai_commerce.contract_execution_summary AS
SELECT
  COALESCE(sec.is_self_executed, FALSE) as executed,
  COUNT(*) as count,
  ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM ai_commerce.self_executing_contracts), 2) as percentage
FROM ai_commerce.self_executing_contracts sec
GROUP BY COALESCE(sec.is_self_executed, FALSE);

CREATE VIEW ai_commerce.performance_benchmarks AS
SELECT
  'Quality' as metric,
  ROUND(AVG(delivery_quality_score), 4) as average_score,
  ROUND(MIN(delivery_quality_score), 4) as min_score,
  ROUND(MAX(delivery_quality_score), 4) as max_score
FROM ai_commerce.transaction_performance
UNION ALL
SELECT
  'Timeliness',
  ROUND(AVG(payment_timeliness_score), 4),
  ROUND(MIN(payment_timeliness_score), 4),
  ROUND(MAX(payment_timeliness_score), 4)
FROM ai_commerce.transaction_performance
UNION ALL
SELECT
  'Dispute Resolution',
  ROUND(AVG(dispute_resolution_score), 4),
  ROUND(MIN(dispute_resolution_score), 4),
  ROUND(MAX(dispute_resolution_score), 4)
FROM ai_commerce.transaction_performance;
