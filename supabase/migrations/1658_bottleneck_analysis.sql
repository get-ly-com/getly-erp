-- Migration 1658: Business Process Intelligence - Bottleneck Analysis
-- Computed hourly from event logs to identify workflow bottlenecks
-- Tracks wait times, stuck counts, and common blockers per workflow step

CREATE TABLE operations.bottleneck_analysis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  -- Reference
  process_id UUID NOT NULL REFERENCES operations.process_definitions(id) ON DELETE CASCADE,
  step_id TEXT NOT NULL,
  step_name TEXT NOT NULL,

  -- Wait time metrics (all in milliseconds)
  avg_wait_time_ms NUMERIC,  -- Average time task waits at this step
  p50_wait_time_ms NUMERIC,  -- Median
  p95_wait_time_ms NUMERIC,  -- 95th percentile
  p99_wait_time_ms NUMERIC,  -- 99th percentile
  max_wait_time_ms NUMERIC,  -- Worst case

  -- Duration metrics (time actually spent at step)
  avg_duration_ms NUMERIC,
  p95_duration_ms NUMERIC,

  -- Stuck/stuck patterns
  stuck_count INT DEFAULT 0,  -- Tasks currently waiting beyond p95
  stuck_hours_total NUMERIC,  -- Total hours all tasks spent stuck
  common_blocker TEXT,  -- Most common reason for being stuck

  -- Rework analysis
  rework_count INT DEFAULT 0,
  rework_rate_pct NUMERIC,  -- Percentage of tasks reworked at this step

  -- Error tracking
  error_count INT DEFAULT 0,
  common_error_code TEXT,  -- Most frequent error

  -- Thresholds and flags
  is_bottleneck BOOLEAN DEFAULT false,  -- True if wait > p95 by significant margin
  priority_score NUMERIC,  -- 0-100: higher = more critical bottleneck

  -- Trending
  wait_time_trend TEXT DEFAULT 'stable' CHECK (wait_time_trend IN ('improving', 'stable', 'degrading')),
  previous_avg_wait_ms NUMERIC,  -- For trending

  -- Analysis period
  analysis_window_hours INT DEFAULT 24,
  sample_size INT DEFAULT 0,  -- Number of events analyzed

  -- Audit
  calculated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Time series tracking
  UNIQUE(tenant_id, process_id, step_id, date_trunc('hour', calculated_at))
);

CREATE INDEX IF NOT EXISTS bottleneck_analysis_tenant_process ON operations.bottleneck_analysis(tenant_id, process_id);
CREATE INDEX IF NOT EXISTS bottleneck_analysis_bottleneck_flag ON operations.bottleneck_analysis(tenant_id, is_bottleneck) WHERE is_bottleneck = true;
CREATE INDEX IF NOT EXISTS bottleneck_analysis_priority ON operations.bottleneck_analysis(tenant_id, priority_score DESC);
CREATE INDEX IF NOT EXISTS bottleneck_analysis_calculated ON operations.bottleneck_analysis(calculated_at DESC);

-- Enable RLS
ALTER TABLE operations.bottleneck_analysis ENABLE ROW LEVEL SECURITY;

CREATE POLICY "bottleneck_analysis_read_own_tenant" ON operations.bottleneck_analysis FOR SELECT
  USING (tenant_id = auth.tenant_id());

-- Service/admin can insert/update analysis results
CREATE POLICY "bottleneck_analysis_write" ON operations.bottleneck_analysis FOR INSERT
  WITH CHECK (tenant_id = auth.tenant_id());

CREATE POLICY "bottleneck_analysis_update" ON operations.bottleneck_analysis FOR UPDATE
  USING (tenant_id = auth.tenant_id());

REVOKE ALL ON operations.bottleneck_analysis FROM PUBLIC, anon;
GRANT SELECT ON operations.bottleneck_analysis TO authenticated;

-- RPC to calculate bottlenecks for a process (hourly refresh)
CREATE OR REPLACE FUNCTION operations.analyze_process_bottlenecks(
  p_process_id UUID,
  p_analysis_hours INT DEFAULT 24
)
RETURNS TABLE(
  step_id TEXT,
  step_name TEXT,
  avg_wait_ms NUMERIC,
  p95_wait_ms NUMERIC,
  stuck_count INT,
  common_blocker TEXT,
  is_bottleneck BOOLEAN,
  priority_score NUMERIC
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH recent_events AS (
    SELECT
      pe.step_id,
      pe.step_name,
      pe.wait_time_ms,
      pe.duration_ms,
      pe.error_code,
      pe.is_rework,
      pe.status
    FROM operations.process_events pe
    WHERE pe.process_id = p_process_id
      AND pe.tenant_id = auth.tenant_id()
      AND pe.created_at > now() - (p_analysis_hours || ' hours')::interval
  ),
  step_stats AS (
    SELECT
      step_id,
      step_name,
      AVG(COALESCE(wait_time_ms, 0))::NUMERIC as avg_wait_ms,
      percentile_cont(0.95) WITHIN GROUP (ORDER BY COALESCE(wait_time_ms, 0))::NUMERIC as p95_wait_ms,
      percentile_cont(0.99) WITHIN GROUP (ORDER BY COALESCE(wait_time_ms, 0))::NUMERIC as p99_wait_ms,
      COUNT(*) FILTER (WHERE status IN ('assigned', 'escalated')) as stuck_count,
      COUNT(*) FILTER (WHERE error_code IS NOT NULL) as error_count,
      COUNT(*) FILTER (WHERE is_rework = true) as rework_count,
      COUNT(*) as total_count,
      MODE() WITHIN GROUP (ORDER BY error_code) as common_error
    FROM recent_events
    GROUP BY step_id, step_name
  )
  SELECT
    step_id,
    step_name,
    avg_wait_ms,
    p95_wait_ms,
    stuck_count,
    COALESCE(common_error, 'timeout_waiting')::TEXT,
    (avg_wait_ms > p95_wait_ms * 1.5)::BOOLEAN as is_bottleneck,
    (
      (stuck_count::NUMERIC / total_count * 50) +  -- 50% weight on stuck tasks
      (error_count::NUMERIC / total_count * 30) +   -- 30% weight on errors
      (p95_wait_ms / NULLIF(avg_wait_ms, 0) * 20)   -- 20% weight on variance
    )::NUMERIC as priority_score
  FROM step_stats
  WHERE total_count > 0
  ORDER BY priority_score DESC;
$$;

NOTIFY pgrst, 'reload schema';
