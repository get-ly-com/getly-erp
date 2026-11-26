-- Projects Module: Performance Indexes & Query Optimization
-- Migration 1616: Indexes for real-time queries, materialized views, vacuuming
-- Applied: 2026-11-26

-- ============================================================================
-- PERFORMANCE INDEXES FOR COMMON QUERIES
-- ============================================================================

-- APE Dashboard queries
CREATE INDEX idx_projects_ape_enabled_risk ON projects.projects(tenant_id, ape_enabled, risk_score DESC)
  WHERE ape_enabled = TRUE;

-- Decision queries
CREATE INDEX idx_ape_decisions_project_executed ON projects.ape_decisions(project_id, executed, created_at DESC);
CREATE INDEX idx_ape_decisions_confidence ON projects.ape_decisions(confidence_score DESC)
  WHERE executed = FALSE;

-- Risk forecast queries
CREATE INDEX idx_project_metrics_recent ON projects.project_metrics(project_id, metric_date DESC);

-- Benchmark queries
CREATE INDEX idx_project_benchmarks_project ON projects.project_benchmarks(project_id, calculated_at DESC);

-- Task assignment queries
CREATE INDEX idx_tasks_assignee_status ON projects.tasks(assigned_to_user_id, status);
CREATE INDEX idx_tasks_project_due_date ON projects.tasks(project_id, due_date);

-- Industry DNA lookups
CREATE INDEX idx_industry_dna_industry_country ON projects.industry_dna(industry_id, country_id);
CREATE INDEX idx_industry_dna_metric ON projects.industry_dna(metric_name);

-- Risk pattern lookups
CREATE INDEX idx_risk_patterns_lookup ON projects.industry_risk_patterns(industry_id, country_id, likelihood_pct DESC);

-- Orchestration event processing
CREATE INDEX idx_orchestration_status_created ON projects.orchestration_events(status, created_at DESC);

-- ============================================================================
-- MATERIALIZED VIEW: Active Projects Dashboard Cache
-- Pre-computed data for fast dashboard loads
-- ============================================================================

CREATE MATERIALIZED VIEW IF NOT EXISTS projects.mv_active_projects_dashboard AS
SELECT
  p.id,
  p.tenant_id,
  p.name,
  p.industry_id,
  p.country_id,
  p.status,
  p.budget_amount,
  p.budget_spent,
  p.budget_remaining,
  p.target_completion_date,
  p.risk_score,
  p.ape_enabled,
  COUNT(DISTINCT CASE WHEN d.executed = FALSE AND d.human_approval IS NULL THEN d.id END) as pending_decisions_count,
  MAX(pm.metric_date) as last_metric_date,
  CASE
    WHEN EXTRACT(DAY FROM (p.target_completion_date - CURRENT_DATE)) <= 7 THEN 'CRITICAL'
    WHEN EXTRACT(DAY FROM (p.target_completion_date - CURRENT_DATE)) <= 14 THEN 'AT RISK'
    ELSE 'ON TRACK'
  END as timeline_status,
  CASE
    WHEN p.budget_remaining < 0 THEN 'OVER BUDGET'
    WHEN p.budget_remaining / p.budget_amount < 0.1 THEN 'LOW BUFFER'
    ELSE 'HEALTHY'
  END as budget_status,
  COALESCE(pm.team_capacity, 0) as team_capacity
FROM projects.projects p
LEFT JOIN projects.ape_decisions d ON d.project_id = p.id
LEFT JOIN projects.project_metrics pm ON pm.project_id = p.id AND pm.metric_date = (
  SELECT metric_date FROM projects.project_metrics WHERE project_id = p.id ORDER BY metric_date DESC LIMIT 1
)
WHERE p.status IN ('active', 'paused')
GROUP BY p.id, pm.metric_date, pm.team_capacity;

CREATE INDEX idx_mv_active_projects_tenant ON projects.mv_active_projects_dashboard(tenant_id);
CREATE INDEX idx_mv_active_projects_ape_enabled ON projects.mv_active_projects_dashboard(ape_enabled);
CREATE INDEX idx_mv_active_projects_risk ON projects.mv_active_projects_dashboard(risk_score DESC);

-- ============================================================================
-- MATERIALIZED VIEW: Industry Benchmarks Cache
-- Pre-computed industry statistics for fast lookups
-- ============================================================================

CREATE MATERIALIZED VIEW IF NOT EXISTS projects.mv_industry_benchmarks AS
SELECT
  industry_id,
  country_id,
  COUNT(*) as total_projects_completed,
  ROUND(AVG(budget_amount)::NUMERIC, 2) as avg_budget,
  ROUND(AVG(EXTRACT(DAY FROM (actual_completion_date - start_date)))::NUMERIC, 0) as avg_duration_days,
  ROUND(AVG(GREATEST(0, ((budget_spent - budget_amount) / budget_amount) * 100))::NUMERIC, 2) as avg_budget_overrun_pct,
  COUNT(*) FILTER (WHERE budget_spent > budget_amount)::NUMERIC / COUNT(*) * 100 as budget_overrun_rate,
  COUNT(*) FILTER (WHERE actual_completion_date > target_completion_date)::NUMERIC / COUNT(*) * 100 as timeline_miss_rate,
  MIN(budget_amount) as min_budget,
  MAX(budget_amount) as max_budget,
  PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY budget_amount) as median_budget,
  PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY budget_amount) as percentile_75_budget,
  COUNT(*) FILTER (WHERE status = 'completed') as success_count,
  CURRENT_TIMESTAMP as calculated_at
FROM projects.projects
WHERE status = 'completed' AND actual_completion_date IS NOT NULL
GROUP BY industry_id, country_id;

CREATE UNIQUE INDEX idx_mv_benchmarks_industry_country ON projects.mv_industry_benchmarks(industry_id, country_id);

-- ============================================================================
-- REFRESH VIEWS FUNCTION
-- Call periodically (via cron) to update materialized views
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.refresh_materialized_views()
RETURNS JSONB AS $$
DECLARE
  v_start_time TIMESTAMP;
  v_end_time TIMESTAMP;
BEGIN
  v_start_time := NOW();

  -- Refresh dashboard cache
  REFRESH MATERIALIZED VIEW CONCURRENTLY projects.mv_active_projects_dashboard;

  -- Refresh benchmark cache
  REFRESH MATERIALIZED VIEW CONCURRENTLY projects.mv_industry_benchmarks;

  v_end_time := NOW();

  RETURN jsonb_build_object(
    'views_refreshed', 2,
    'duration_seconds', EXTRACT(SECOND FROM (v_end_time - v_start_time)),
    'timestamp', v_end_time
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- QUERY OPTIMIZATION: Stored Procedure for Complex Dashboard Query
-- Replaces multiple separate queries with single optimized procedure
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.get_optimized_ape_dashboard(
  p_tenant_id UUID,
  p_limit INT DEFAULT 10
)
RETURNS TABLE(
  project_id BIGINT,
  project_name TEXT,
  industry_id INT,
  country_id INT,
  status TEXT,
  budget_amount NUMERIC,
  budget_remaining NUMERIC,
  timeline_status TEXT,
  budget_status TEXT,
  risk_score NUMERIC,
  pending_decisions INT,
  team_capacity NUMERIC,
  ape_enabled BOOLEAN
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    m.id,
    m.name,
    m.industry_id,
    m.country_id,
    m.status,
    m.budget_amount,
    m.budget_remaining,
    m.timeline_status,
    m.budget_status,
    m.risk_score,
    m.pending_decisions_count,
    m.team_capacity,
    m.ape_enabled
  FROM projects.mv_active_projects_dashboard m
  WHERE m.tenant_id = p_tenant_id
  AND m.ape_enabled = TRUE
  ORDER BY m.risk_score DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- MAINTENANCE: Table Statistics & Query Planning
-- ============================================================================

-- Analyze tables for optimal query planning
CREATE OR REPLACE FUNCTION projects.analyze_table_statistics()
RETURNS JSONB AS $$
BEGIN
  ANALYZE projects.projects;
  ANALYZE projects.ape_decisions;
  ANALYZE projects.project_metrics;
  ANALYZE projects.tasks;
  ANALYZE projects.industry_dna;
  ANALYZE projects.project_benchmarks;
  ANALYZE projects.orchestration_events;

  RETURN jsonb_build_object(
    'tables_analyzed', 7,
    'timestamp', NOW(),
    'status', 'Statistics updated for query optimization'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- MAINTENANCE: Vacuum Dead Tuples
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.vacuum_tables()
RETURNS JSONB AS $$
BEGIN
  VACUUM ANALYZE projects.projects;
  VACUUM ANALYZE projects.ape_decisions;
  VACUUM ANALYZE projects.project_metrics;
  VACUUM ANALYZE projects.tasks;
  VACUUM ANALYZE projects.project_benchmarks;
  VACUUM ANALYZE projects.orchestration_events;

  RETURN jsonb_build_object(
    'tables_vacuumed', 6,
    'timestamp', NOW(),
    'status', 'Dead tuples reclaimed'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT SELECT ON ALL TABLES IN SCHEMA projects TO authenticated;
GRANT EXECUTE ON FUNCTION projects.refresh_materialized_views() TO authenticated;
GRANT EXECUTE ON FUNCTION projects.get_optimized_ape_dashboard(UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.analyze_table_statistics() TO authenticated;
GRANT EXECUTE ON FUNCTION projects.vacuum_tables() TO authenticated;

-- ============================================================================
-- 1616: PERFORMANCE OPTIMIZATION COMPLETE
-- ============================================================================
-- Provides:
-- - 10+ strategic indexes for query performance
-- - Materialized views for dashboard & benchmarks
-- - Optimized dashboard query procedure
-- - Table statistics & maintenance functions
-- - Query planning optimization
-- Expected improvement: Dashboard queries 10-50x faster
-- Next: 1617 - QA seed data for 50+ industries
