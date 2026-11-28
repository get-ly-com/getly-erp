-- Migration 1657: Business Process Intelligence - Process Events (Immutable Event Log)
-- Append-only audit trail of all workflow step transitions
-- Every task state change is recorded with timing and actor information

CREATE TABLE operations.process_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  -- Business context
  process_id UUID NOT NULL REFERENCES operations.process_definitions(id) ON DELETE RESTRICT,
  workflow_instance_id TEXT NOT NULL,  -- Unique instance of a workflow run (e.g., PO-2024-001)
  task_id TEXT NOT NULL,  -- Unique task within that instance

  -- Step information
  step_id TEXT NOT NULL,
  step_name TEXT NOT NULL,

  -- Event state transitions
  status TEXT NOT NULL CHECK (status IN ('created', 'assigned', 'started', 'completed', 'approved', 'rejected', 'escalated', 'closed')),
  previous_status TEXT,

  -- Timing
  started_at TIMESTAMPTZ,
  ended_at TIMESTAMPTZ,
  duration_ms INT,  -- Milliseconds from start to end
  wait_time_ms INT,  -- Time spent waiting before starting

  -- Actor and decision info
  actor_id UUID,
  actor_name TEXT,
  actor_role TEXT,
  decision_reason TEXT,

  -- Error tracking
  error_code TEXT,
  error_message TEXT,

  -- Rework tracking
  is_rework BOOLEAN DEFAULT false,
  rework_reason TEXT,
  rework_count INT DEFAULT 0,

  -- Metadata
  metadata JSONB DEFAULT '{}'::jsonb,

  -- Immutable: set once at creation
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Partitioning hint for large scale
  event_month TEXT GENERATED ALWAYS AS (to_char(created_at, 'YYYY-MM')) STORED
);

-- Indexes for queries and analytics
CREATE INDEX IF NOT EXISTS process_events_tenant_workflow ON operations.process_events(tenant_id, workflow_instance_id);
CREATE INDEX IF NOT EXISTS process_events_step_status ON operations.process_events(tenant_id, step_id, status);
CREATE INDEX IF NOT EXISTS process_events_process ON operations.process_events(process_id);
CREATE INDEX IF NOT EXISTS process_events_created ON operations.process_events(created_at DESC);
CREATE INDEX IF NOT EXISTS process_events_month ON operations.process_events(event_month);
CREATE INDEX IF NOT EXISTS process_events_error ON operations.process_events(error_code) WHERE error_code IS NOT NULL;
CREATE INDEX IF NOT EXISTS process_events_rework ON operations.process_events(is_rework) WHERE is_rework = true;

-- Enable RLS
ALTER TABLE operations.process_events ENABLE ROW LEVEL SECURITY;

CREATE POLICY "process_events_read_own_tenant" ON operations.process_events FOR SELECT
  USING (tenant_id = auth.tenant_id());

-- Events can only be inserted (append-only), never updated or deleted
CREATE POLICY "process_events_insert_service" ON operations.process_events FOR INSERT
  WITH CHECK (tenant_id = auth.tenant_id());

-- Revoke public access
REVOKE ALL ON operations.process_events FROM PUBLIC, anon;
GRANT SELECT ON operations.process_events TO authenticated;
GRANT INSERT ON operations.process_events TO authenticated;

-- RPC to log a process event (enforces append-only semantics)
CREATE OR REPLACE FUNCTION operations.log_process_event(
  p_process_id UUID,
  p_workflow_instance_id TEXT,
  p_task_id TEXT,
  p_step_id TEXT,
  p_step_name TEXT,
  p_status TEXT,
  p_previous_status TEXT DEFAULT NULL,
  p_started_at TIMESTAMPTZ DEFAULT NULL,
  p_ended_at TIMESTAMPTZ DEFAULT NULL,
  p_duration_ms INT DEFAULT NULL,
  p_wait_time_ms INT DEFAULT NULL,
  p_actor_id UUID DEFAULT NULL,
  p_actor_name TEXT DEFAULT NULL,
  p_actor_role TEXT DEFAULT NULL,
  p_decision_reason TEXT DEFAULT NULL,
  p_error_code TEXT DEFAULT NULL,
  p_error_message TEXT DEFAULT NULL,
  p_is_rework BOOLEAN DEFAULT false,
  p_rework_reason TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT '{}'::jsonb
)
RETURNS UUID
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  INSERT INTO operations.process_events (
    tenant_id, process_id, workflow_instance_id, task_id,
    step_id, step_name, status, previous_status,
    started_at, ended_at, duration_ms, wait_time_ms,
    actor_id, actor_name, actor_role, decision_reason,
    error_code, error_message, is_rework, rework_reason, metadata
  ) VALUES (
    auth.tenant_id(), p_process_id, p_workflow_instance_id, p_task_id,
    p_step_id, p_step_name, p_status, p_previous_status,
    p_started_at, p_ended_at, p_duration_ms, p_wait_time_ms,
    p_actor_id, p_actor_name, p_actor_role, p_decision_reason,
    p_error_code, p_error_message, p_is_rework, p_rework_reason, p_metadata
  )
  RETURNING id;
$$;

NOTIFY pgrst, 'reload schema';
