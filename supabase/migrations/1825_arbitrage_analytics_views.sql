-- Migration 1825: Real-time Regulatory Arbitrage - Analytics Views & Dashboard Aggregations
-- Creates materialized views for performance dashboards and reporting

-- Arbitrage Summary by Route
CREATE OR REPLACE VIEW public.v_arbitrage_route_performance AS
SELECT
  r.id,
  r.source_country,
  r.destination_country,
  r.entity_type,
  r.tax_rate,
  r.compliance_cost,
  r.optimal_score,
  r.transactions_routed,
  r.total_savings_generated,
  r.avg_transaction_savings,
  ROUND((r.total_savings_generated * 0.10)::NUMERIC, 2) as getly_revenue_earned,
  CASE
    WHEN r.transactions_routed = 0 THEN 0
    ELSE ROUND((r.total_savings_generated / r.transactions_routed)::NUMERIC, 2)
  END as calculated_avg_savings,
  r.setup_cost,
  r.annual_maintenance_cost,
  r.setup_time_days,
  CASE
    WHEN r.setup_cost > 0 AND r.avg_transaction_savings > 0
    THEN CEIL((r.setup_cost / r.avg_transaction_savings)::NUMERIC)
    ELSE 999
  END as payback_transactions
FROM public.arbitrage_routes r
WHERE r.is_active = true;

-- Company-Level Arbitrage Summary
CREATE OR REPLACE VIEW public.v_company_arbitrage_summary AS
SELECT
  trh.company_id,
  COUNT(DISTINCT trh.transaction_id) as total_transactions_routed,
  COUNT(DISTINCT trh.routed_through) as unique_routes_used,
  ROUND(SUM(trh.total_estimated_savings)::NUMERIC, 2) as total_savings,
  ROUND(AVG(trh.total_estimated_savings)::NUMERIC, 2) as avg_savings_per_transaction,
  ROUND(SUM(trh.getly_revenue_earned)::NUMERIC, 2) as getly_revenue_total,
  ROUND(AVG(trh.routing_decision_confidence)::NUMERIC, 3) as avg_confidence_score,
  MIN(trh.created_at) as first_routing_date,
  MAX(trh.created_at) as last_routing_date,
  CASE
    WHEN COUNT(*) >= 100 THEN 'High Volume'
    WHEN COUNT(*) >= 10 THEN 'Medium Volume'
    ELSE 'Low Volume'
  END as usage_tier
FROM public.transaction_routing_history trh
GROUP BY trh.company_id;

-- Daily Routing Statistics
CREATE OR REPLACE VIEW public.v_daily_arbitrage_stats AS
SELECT
  DATE(trh.created_at) as routing_date,
  COUNT(*) as transactions_routed,
  ROUND(SUM(trh.total_estimated_savings)::NUMERIC, 2) as daily_savings,
  ROUND(AVG(trh.total_estimated_savings)::NUMERIC, 2) as avg_daily_savings,
  ROUND(SUM(trh.getly_revenue_earned)::NUMERIC, 2) as daily_getly_revenue,
  COUNT(DISTINCT trh.routed_through) as routes_used,
  ROUND(AVG(trh.routing_decision_confidence)::NUMERIC, 3) as avg_confidence
FROM public.transaction_routing_history trh
WHERE trh.status IN ('executed', 'settled')
GROUP BY DATE(trh.created_at)
ORDER BY routing_date DESC;

-- Top Routing Destinations
CREATE OR REPLACE VIEW public.v_top_routing_destinations AS
SELECT
  trh.routed_through as destination_country,
  COUNT(*) as times_routed,
  ROUND(SUM(trh.total_estimated_savings)::NUMERIC, 2) as total_savings,
  ROUND(AVG(trh.total_estimated_savings)::NUMERIC, 2) as avg_savings,
  COUNT(DISTINCT trh.company_id) as unique_companies,
  jr.country_name,
  jr.tax_efficiency_score,
  jr.regulatory_burden_score,
  jr.overall_rank
FROM public.transaction_routing_history trh
LEFT JOIN public.jurisdiction_ratings jr ON trh.routed_through = jr.country_code
WHERE trh.status IN ('executed', 'settled')
GROUP BY trh.routed_through, jr.country_name, jr.tax_efficiency_score, jr.regulatory_burden_score, jr.overall_rank
ORDER BY times_routed DESC;

-- Industry Arbitrage Performance
CREATE OR REPLACE VIEW public.v_industry_arbitrage_performance AS
SELECT
  COALESCE(trh.transaction_id::TEXT, 'unknown') as transaction_category,
  COUNT(*) as transactions,
  ROUND(SUM(trh.total_estimated_savings)::NUMERIC, 2) as category_savings,
  ROUND(AVG(trh.total_estimated_savings)::NUMERIC, 2) as avg_savings,
  ROUND(MIN(trh.total_estimated_savings)::NUMERIC, 2) as min_savings,
  ROUND(MAX(trh.total_estimated_savings)::NUMERIC, 2) as max_savings,
  ROUND(STDDEV(trh.total_estimated_savings)::NUMERIC, 2) as savings_stddev
FROM public.transaction_routing_history trh
WHERE trh.status IN ('executed', 'settled')
GROUP BY COALESCE(trh.transaction_id::TEXT, 'unknown');

-- FX Arbitrage Opportunity Index
CREATE OR REPLACE VIEW public.v_fx_arbitrage_opportunities AS
SELECT
  f.currency_pair,
  f.spot_rate,
  f.bid_rate,
  f.ask_rate,
  ROUND((f.ask_rate - f.bid_rate)::NUMERIC, 8) as spread,
  ROUND(((f.ask_rate - f.bid_rate) / f.spot_rate * 100)::NUMERIC, 4) as spread_pct,
  f.volatility_pct,
  f.trend,
  f.optimal_route,
  f.route_advantage_pct,
  f.forecast_7day,
  ROUND(((f.forecast_7day - f.spot_rate) / f.spot_rate * 100)::NUMERIC, 2) as forecast_advantage_pct,
  CASE
    WHEN f.route_advantage_pct > 3 THEN 'Excellent'
    WHEN f.route_advantage_pct > 1.5 THEN 'Good'
    WHEN f.route_advantage_pct > 0.5 THEN 'Acceptable'
    ELSE 'Limited'
  END as opportunity_level,
  f.rate_timestamp
FROM public.fx_arbitrage_data f
ORDER BY f.route_advantage_pct DESC;

-- Entity Type Comparison
CREATE OR REPLACE VIEW public.v_entity_structure_comparison AS
SELECT
  etr.country_code,
  etr.entity_type_name,
  etr.tax_rate,
  etr.corporate_tax_rate,
  etr.dividend_tax_rate,
  etr.capital_gains_tax_rate,
  etr.setup_cost,
  etr.annual_cost,
  etr.setup_time_days,
  etr.min_shareholders,
  etr.max_shareholders,
  etr.foreign_ownership_allowed,
  jr.country_name,
  jr.tax_efficiency_score,
  jr.regulatory_burden_score,
  jr.ease_of_doing_business,
  CASE
    WHEN etr.tax_rate < 0.15 THEN 'Low Tax'
    WHEN etr.tax_rate < 0.25 THEN 'Medium Tax'
    ELSE 'High Tax'
  END as tax_category
FROM public.entity_type_registry etr
LEFT JOIN public.jurisdiction_ratings jr ON etr.country_code = jr.country_code
WHERE etr.is_active = true
ORDER BY etr.tax_rate ASC, etr.country_code;

-- Arbitrage Route Efficiency Ranking
CREATE OR REPLACE VIEW public.v_route_efficiency_ranking AS
SELECT
  RANK() OVER (ORDER BY r.optimal_score DESC) as efficiency_rank,
  r.id,
  r.source_country,
  r.destination_country,
  r.entity_type,
  r.optimal_score,
  r.tax_rate,
  r.compliance_cost,
  r.regulatory_burden_score,
  r.foresee_risk,
  r.transactions_routed,
  r.avg_transaction_savings,
  CASE
    WHEN r.transactions_routed >= 1000 THEN 'Proven'
    WHEN r.transactions_routed >= 100 THEN 'Established'
    WHEN r.transactions_routed >= 10 THEN 'Active'
    ELSE 'New'
  END as route_maturity
FROM public.arbitrage_routes r
WHERE r.is_active = true;

-- ML Model Performance Summary
CREATE OR REPLACE VIEW public.v_ml_model_performance_summary AS
SELECT
  m.model_version,
  m.model_name,
  m.accuracy_pct,
  m.precision_pct,
  m.recall_pct,
  m.f1_score,
  m.avg_prediction_confidence,
  m.training_data_count,
  m.feature_count,
  m.is_active,
  m.is_production,
  COUNT(mp.id) as predictions_made,
  SUM(CASE WHEN mp.prediction_correct THEN 1 ELSE 0 END) as correct_predictions,
  CASE
    WHEN COUNT(mp.id) > 0
    THEN ROUND((SUM(CASE WHEN mp.prediction_correct THEN 1 ELSE 0 END)::NUMERIC / COUNT(mp.id) * 100), 2)
    ELSE NULL
  END as live_accuracy_pct,
  m.training_date,
  m.deployment_date,
  m.deprecation_date
FROM public.arbitrage_ml_models m
LEFT JOIN public.arbitrage_ml_predictions mp ON m.model_version = mp.model_version AND mp.prediction_timestamp > NOW() - INTERVAL '24 hours'
GROUP BY m.id, m.model_version, m.model_name, m.accuracy_pct, m.precision_pct, m.recall_pct, m.f1_score, m.avg_prediction_confidence, m.training_data_count, m.feature_count, m.is_active, m.is_production, m.training_date, m.deployment_date, m.deprecation_date;

-- Jurisdiction Comparison Matrix
CREATE OR REPLACE VIEW public.v_jurisdiction_comparison_matrix AS
SELECT
  jr1.country_code as country_1,
  jr2.country_code as country_2,
  ROUND((ABS(jr1.tax_efficiency_score - jr2.tax_efficiency_score))::NUMERIC, 3) as tax_difference,
  ROUND((ABS(jr1.regulatory_burden_score - jr2.regulatory_burden_score))::NUMERIC, 3) as regulatory_difference,
  ABS(jr1.overall_rank - jr2.overall_rank) as rank_difference,
  CASE
    WHEN ABS(jr1.overall_rank - jr2.overall_rank) <= 5 THEN 'Similar'
    WHEN ABS(jr1.overall_rank - jr2.overall_rank) <= 20 THEN 'Moderate Difference'
    ELSE 'Significant Difference'
  END as comparability,
  jr1.country_name as country_1_name,
  jr2.country_name as country_2_name
FROM public.jurisdiction_ratings jr1
CROSS JOIN public.jurisdiction_ratings jr2
WHERE jr1.country_code < jr2.country_code
  AND jr1.industry_code = 'general'
  AND jr2.industry_code = 'general';

-- Getly Revenue Dashboard
CREATE OR REPLACE VIEW public.v_getly_arbitrage_revenue AS
SELECT
  DATE(trh.created_at) as revenue_date,
  COUNT(*) as transactions_processed,
  ROUND(SUM(trh.total_estimated_savings)::NUMERIC, 2) as customer_savings,
  ROUND(SUM(trh.getly_revenue_earned)::NUMERIC, 2) as daily_getly_revenue,
  ROUND(AVG(trh.getly_revenue_earned)::NUMERIC, 2) as avg_revenue_per_transaction,
  ROUND(SUM(trh.getly_revenue_earned)::NUMERIC / NULLIF(SUM(trh.total_estimated_savings), 0) * 100, 2) as actual_revenue_share_pct,
  COUNT(DISTINCT trh.company_id) as active_companies
FROM public.transaction_routing_history trh
WHERE trh.status IN ('executed', 'settled') AND trh.getly_revenue_earned > 0
GROUP BY DATE(trh.created_at)
ORDER BY revenue_date DESC;

-- Create materialized view for performance (refresh periodically)
CREATE MATERIALIZED VIEW IF NOT EXISTS public.mv_arbitrage_executive_summary AS
SELECT
  (SELECT COUNT(*) FROM public.transaction_routing_history WHERE status IN ('executed', 'settled'))::INT as total_transactions,
  (SELECT ROUND(SUM(total_estimated_savings)::NUMERIC, 2) FROM public.transaction_routing_history WHERE status IN ('executed', 'settled'))::NUMERIC as total_savings_generated,
  (SELECT ROUND(SUM(getly_revenue_earned)::NUMERIC, 2) FROM public.transaction_routing_history WHERE status IN ('executed', 'settled'))::NUMERIC as total_getly_revenue,
  (SELECT COUNT(DISTINCT company_id) FROM public.transaction_routing_history WHERE status IN ('executed', 'settled'))::INT as customers_using_arbitrage,
  (SELECT COUNT(*) FROM public.arbitrage_routes WHERE is_active = true)::INT as active_routes,
  (SELECT ROUND(AVG(optimal_score)::NUMERIC, 3) FROM public.arbitrage_routes WHERE is_active = true)::NUMERIC as avg_route_efficiency,
  (SELECT model_name FROM public.arbitrage_ml_models WHERE is_production = true ORDER BY deployment_date DESC LIMIT 1)::VARCHAR as active_ml_model,
  (SELECT accuracy_pct FROM public.arbitrage_ml_models WHERE is_production = true ORDER BY deployment_date DESC LIMIT 1)::NUMERIC as ml_model_accuracy
  ;

-- Create index on materialized view
CREATE INDEX IF NOT EXISTS idx_mv_arbitrage_summary ON public.mv_arbitrage_executive_summary(total_transactions);

-- Function to refresh summary materialized view
CREATE OR REPLACE FUNCTION public.refresh_arbitrage_executive_summary()
RETURNS TEXT AS $$
BEGIN
  REFRESH MATERIALIZED VIEW CONCURRENTLY public.mv_arbitrage_executive_summary;
  RETURN 'Executive summary refreshed at ' || NOW();
END;
$$ LANGUAGE plpgsql;

-- Grant view permissions
GRANT SELECT ON public.v_arbitrage_route_performance TO authenticated;
GRANT SELECT ON public.v_company_arbitrage_summary TO authenticated;
GRANT SELECT ON public.v_daily_arbitrage_stats TO authenticated;
GRANT SELECT ON public.v_top_routing_destinations TO authenticated;
GRANT SELECT ON public.v_industry_arbitrage_performance TO authenticated;
GRANT SELECT ON public.v_fx_arbitrage_opportunities TO authenticated;
GRANT SELECT ON public.v_entity_structure_comparison TO authenticated;
GRANT SELECT ON public.v_route_efficiency_ranking TO authenticated;
GRANT SELECT ON public.v_ml_model_performance_summary TO authenticated;
GRANT SELECT ON public.v_jurisdiction_comparison_matrix TO authenticated;
GRANT SELECT ON public.v_getly_arbitrage_revenue TO authenticated;
GRANT SELECT ON public.mv_arbitrage_executive_summary TO authenticated;
GRANT EXECUTE ON FUNCTION public.refresh_arbitrage_executive_summary TO authenticated;
