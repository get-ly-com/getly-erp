-- Migration 1661: Business Process Intelligence - Analytics RPCs
-- Frontend-facing RPCs for process discovery, performance analytics, and dashboard views

-- RPC: Get list of workflows available for analysis
CREATE OR REPLACE FUNCTION operations.list_process_workflows()
RETURNS TABLE(
  id UUID,
  workflow_name TEXT,
  workflow_key TEXT,
  step_count INT,
  total_instances BIGINT,
  avg_cycle_time_ms NUMERIC,
  error_rate_pct NUMERIC
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    pd.id,
    pd.workflow_name,
    pd.workflow_key,
    jsonb_array_length(pd.steps)::INT as step_count,
    COUNT(DISTINCT pe.workflow_instance_id)::BIGINT as total_instances,
    AVG(pe.duration_ms)::NUMERIC as avg_cycle_time_ms,
    (COUNT(*) FILTER (WHERE pe.error_code IS NOT NULL)::NUMERIC / COUNT(*) * 100)::NUMERIC as error_rate_pct
  FROM operations.process_definitions pd
  LEFT JOIN operations.process_events pe ON pd.id = pe.process_id AND pe.tenant_id = auth.tenant_id()
  WHERE pd.tenant_id = auth.tenant_id()
    AND pd.is_active = true
  GROUP BY pd.id, pd.workflow_name, pd.workflow_key
  ORDER BY total_instances DESC;
$$;

-- RPC: Analyze workflow structure and step performance
CREATE OR REPLACE FUNCTION operations.analyze_process_discovery(p_process_id UUID)
RETURNS TABLE(
  id UUID,
  workflow_name TEXT,
  workflow_key TEXT,
  steps JSONB,
  total_cycle_time_ms NUMERIC,
  avg_cycle_time_ms NUMERIC,
  total_instances BIGINT,
  step_data JSONB
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH step_analysis AS (
    SELECT
      pe.step_id,
      pe.step_name,
      AVG(pe.duration_ms)::NUMERIC as avg_duration_ms,
      percentile_cont(0.95) WITHIN GROUP (ORDER BY COALESCE(pe.duration_ms, 0))::NUMERIC as p95_duration_ms,
      COUNT(DISTINCT pe.workflow_instance_id)::BIGINT as instance_count,
      (COUNT(*) FILTER (WHERE pe.error_code IS NOT NULL)::NUMERIC / COUNT(*) * 100)::NUMERIC as error_rate_pct
    FROM operations.process_events pe
    WHERE pe.process_id = p_process_id
      AND pe.tenant_id = auth.tenant_id()
    GROUP BY pe.step_id, pe.step_name
  )
  SELECT
    pd.id,
    pd.workflow_name,
    pd.workflow_key,
    pd.steps,
    SUM(sa.avg_duration_ms)::NUMERIC as total_cycle_time_ms,
    AVG(sa.avg_duration_ms)::NUMERIC as avg_cycle_time_ms,
    COUNT(DISTINCT pe.workflow_instance_id)::BIGINT as total_instances,
    jsonb_agg(jsonb_build_object(
      'step_id', sa.step_id,
      'step_name', sa.step_name,
      'avg_duration_ms', sa.avg_duration_ms,
      'p95_duration_ms', sa.p95_duration_ms,
      'instance_count', sa.instance_count,
      'error_rate_pct', sa.error_rate_pct
    ))::JSONB as step_data
  FROM operations.process_definitions pd
  LEFT JOIN step_analysis sa ON true
  LEFT JOIN operations.process_events pe ON pd.id = pe.process_id AND pe.tenant_id = auth.tenant_id()
  WHERE pd.id = p_process_id
    AND pd.tenant_id = auth.tenant_id()
  GROUP BY pd.id, pd.workflow_name, pd.workflow_key, pd.steps;
$$;

-- RPC: List bottlenecks
CREATE OR REPLACE FUNCTION operations.list_process_bottlenecks()
RETURNS TABLE(
  id UUID,
  workflow_name TEXT,
  step_name TEXT,
  avg_wait_time_ms NUMERIC,
  p95_wait_time_ms NUMERIC,
  stuck_count INT,
  common_blocker TEXT,
  rework_rate_pct NUMERIC,
  priority_score NUMERIC,
  is_bottleneck BOOLEAN
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    ba.id,
    pd.workflow_name,
    ba.step_name,
    ba.avg_wait_time_ms,
    ba.p95_wait_time_ms,
    ba.stuck_count,
    ba.common_blocker,
    ba.rework_rate_pct,
    ba.priority_score,
    ba.is_bottleneck
  FROM operations.bottleneck_analysis ba
  JOIN operations.process_definitions pd ON ba.process_id = pd.id
  WHERE ba.tenant_id = auth.tenant_id()
  ORDER BY ba.priority_score DESC NULLS LAST, ba.avg_wait_time_ms DESC NULLS LAST;
$$;

-- RPC: List recommendations
CREATE OR REPLACE FUNCTION operations.list_process_recommendations(p_status TEXT DEFAULT NULL)
RETURNS TABLE(
  id UUID,
  workflow_key TEXT,
  pattern_detected TEXT,
  recommendation_title TEXT,
  improvement_suggestion TEXT,
  cycle_time_improvement_hours NUMERIC,
  estimated_annual_savings_usd NUMERIC,
  difficulty_score INT,
  confidence_score NUMERIC,
  status TEXT,
  can_ab_test BOOLEAN
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    pr.id,
    pr.workflow_key,
    pr.pattern_detected,
    pr.recommendation_title,
    pr.improvement_suggestion,
    pr.cycle_time_improvement_hours,
    pr.estimated_annual_savings_usd,
    pr.difficulty_score,
    pr.confidence_score,
    pr.status,
    pr.can_ab_test
  FROM operations.process_recommendations pr
  WHERE pr.tenant_id = auth.tenant_id()
    AND (p_status IS NULL OR pr.status = p_status)
  ORDER BY pr.estimated_annual_savings_usd DESC NULLS LAST, pr.confidence_score DESC;
$$;

-- RPC: Get performance metrics over time
CREATE OR REPLACE FUNCTION operations.get_process_performance_metrics(p_days INT DEFAULT 30)
RETURNS TABLE(
  id UUID,
  workflow_name TEXT,
  workflow_key TEXT,
  time_period TEXT,
  avg_cycle_time_ms NUMERIC,
  cycle_time_trend TEXT,
  error_rate_pct NUMERIC,
  throughput_per_week NUMERIC,
  rework_rate_pct NUMERIC
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH weekly_metrics AS (
    SELECT
      pd.id,
      pd.workflow_name,
      pd.workflow_key,
      date_trunc('week', pe.created_at)::DATE as week_start,
      AVG(pe.duration_ms)::NUMERIC as avg_cycle_time_ms,
      (COUNT(*) FILTER (WHERE pe.error_code IS NOT NULL)::NUMERIC / COUNT(*) * 100)::NUMERIC as error_rate_pct,
      (COUNT(*) FILTER (WHERE pe.is_rework = true)::NUMERIC / COUNT(*) * 100)::NUMERIC as rework_rate_pct,
      COUNT(DISTINCT pe.workflow_instance_id)::NUMERIC as instance_count,
      AVG(AVG(pe.duration_ms)) OVER (PARTITION BY pd.id ORDER BY date_trunc('week', pe.created_at) ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) as prev_avg_cycle_time
    FROM operations.process_definitions pd
    JOIN operations.process_events pe ON pd.id = pe.process_id
    WHERE pd.tenant_id = auth.tenant_id()
      AND pe.created_at > now() - (p_days || ' days')::interval
    GROUP BY pd.id, pd.workflow_name, pd.workflow_key, date_trunc('week', pe.created_at)
  )
  SELECT
    id,
    workflow_name,
    workflow_key,
    to_char(week_start, 'YYYY-MM-DD')::TEXT as time_period,
    avg_cycle_time_ms,
    CASE
      WHEN prev_avg_cycle_time IS NULL THEN 'stable'
      WHEN avg_cycle_time_ms < prev_avg_cycle_time * 0.95 THEN 'improving'
      WHEN avg_cycle_time_ms > prev_avg_cycle_time * 1.05 THEN 'degrading'
      ELSE 'stable'
    END as cycle_time_trend,
    error_rate_pct,
    (instance_count / 7.0)::NUMERIC as throughput_per_week,
    rework_rate_pct
  FROM weekly_metrics
  ORDER BY workflow_name, week_start DESC;
$$;

-- RPC: Get A/B test list
CREATE OR REPLACE FUNCTION operations.list_ab_tests(p_status TEXT DEFAULT NULL)
RETURNS TABLE(
  id UUID,
  workflow_key TEXT,
  workflow_name TEXT,
  version_label TEXT,
  ab_test_traffic_pct NUMERIC,
  status TEXT,
  change_summary TEXT,
  test_metrics_before JSONB,
  test_metrics_after JSONB,
  recommendation TEXT,
  success_confidence_pct NUMERIC,
  created_at TIMESTAMPTZ
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    wv.id,
    pd.workflow_key,
    pd.workflow_name,
    wv.version_label,
    wv.ab_test_traffic_pct,
    wv.status,
    wv.change_summary,
    wv.test_metrics_before,
    wv.test_metrics_after,
    wv.recommendation,
    wv.success_confidence_pct,
    wv.created_at
  FROM operations.workflow_versions wv
  JOIN operations.process_definitions pd ON wv.process_id = pd.id
  WHERE wv.tenant_id = auth.tenant_id()
    AND wv.is_ab_test = true
    AND (p_status IS NULL OR wv.status = p_status)
  ORDER BY wv.created_at DESC;
$$;

-- RPC: Get operations dashboard summary
CREATE OR REPLACE FUNCTION operations.get_operations_dashboard_summary()
RETURNS TABLE(
  total_workflows INT,
  workflows_in_test INT,
  critical_bottlenecks INT,
  pending_recommendations INT,
  avg_cycle_time_ms NUMERIC,
  avg_error_rate_pct NUMERIC
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    (SELECT COUNT(*) FROM operations.process_definitions WHERE tenant_id = auth.tenant_id() AND is_active = true)::INT as total_workflows,
    (SELECT COUNT(*) FROM operations.workflow_versions WHERE tenant_id = auth.tenant_id() AND is_ab_test = true AND status IN ('in_test', 'ready_for_rollout'))::INT as workflows_in_test,
    (SELECT COUNT(*) FROM operations.bottleneck_analysis WHERE tenant_id = auth.tenant_id() AND is_bottleneck = true)::INT as critical_bottlenecks,
    (SELECT COUNT(*) FROM operations.process_recommendations WHERE tenant_id = auth.tenant_id() AND status = 'suggested')::INT as pending_recommendations,
    (SELECT AVG(avg_wait_time_ms) FROM operations.bottleneck_analysis WHERE tenant_id = auth.tenant_id())::NUMERIC as avg_cycle_time_ms,
    (SELECT AVG(error_count::NUMERIC / (sample_size + 1) * 100) FROM operations.bottleneck_analysis WHERE tenant_id = auth.tenant_id())::NUMERIC as avg_error_rate_pct;
$$;

-- RPC: Update recommendation status
CREATE OR REPLACE FUNCTION operations.update_recommendation_status(
  p_recommendation_id UUID,
  p_status TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE operations.process_recommendations
  SET status = p_status, reviewed_by = auth.uid(), reviewed_at = now()
  WHERE id = p_recommendation_id AND tenant_id = auth.tenant_id();
  SELECT true;
$$;

-- RPC: Rollout workflow version (activate it)
CREATE OR REPLACE FUNCTION operations.rollout_workflow_version(p_version_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE operations.workflow_versions
  SET status = 'rolled_out', active_since = now(), is_active = true, ab_test_traffic_pct = 100
  WHERE id = p_version_id AND tenant_id = auth.tenant_id();
  SELECT true;
$$;

NOTIFY pgrst, 'reload schema';
