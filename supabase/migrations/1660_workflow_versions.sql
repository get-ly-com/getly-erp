-- Migration 1660: Business Process Intelligence - Workflow Versions & A/B Testing
-- Track workflow versions, enable A/B testing of process changes, and support rollback

CREATE TABLE operations.workflow_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  -- Workflow context
  process_id UUID NOT NULL REFERENCES operations.process_definitions(id) ON DELETE CASCADE,

  -- Version tracking
  version_number INT NOT NULL,
  version_label TEXT,  -- e.g., "v1.0", "auto-approve-poc", "parallel-processing"

  -- Process definition
  definition JSONB NOT NULL,  -- Complete workflow definition (steps, decision points, approvals)

  -- Activation and testing
  is_active BOOLEAN NOT NULL DEFAULT false,
  is_ab_test BOOLEAN DEFAULT false,  -- True if this is a test variant
  ab_test_traffic_pct NUMERIC CHECK (ab_test_traffic_pct BETWEEN 0 AND 100),  -- % of traffic for this variant

  -- Timeline
  active_since TIMESTAMPTZ,
  superseded_at TIMESTAMPTZ,  -- When replaced by newer version

  -- Change information
  change_summary TEXT,
  change_reason TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Pre-implementation metrics (baseline)
  test_metrics_before JSONB DEFAULT '{}'::jsonb,  -- {avg_cycle_time, error_rate, throughput, rework_rate}

  -- Post-implementation metrics (actual results)
  test_metrics_after JSONB DEFAULT '{}'::jsonb,  -- Same as before
  test_analysis_summary TEXT,

  -- Validation and approval
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'ready_for_test', 'in_test', 'ready_for_rollout', 'rolled_out', 'rolled_back')),

  -- Rollback capability
  can_rollback_to_id UUID REFERENCES operations.workflow_versions(id) ON DELETE SET NULL,
  rollback_reason TEXT,

  -- Confidence and recommendation
  success_confidence_pct NUMERIC,  -- Analyst confidence this will improve things
  recommendation TEXT,  -- Should we rollout? Why?

  UNIQUE(tenant_id, process_id, version_number)
);

CREATE INDEX IF NOT EXISTS workflow_versions_tenant_process ON operations.workflow_versions(tenant_id, process_id);
CREATE INDEX IF NOT EXISTS workflow_versions_active ON operations.workflow_versions(tenant_id, process_id, is_active) WHERE is_active = true;
CREATE INDEX IF NOT EXISTS workflow_versions_ab_test ON operations.workflow_versions(tenant_id, is_ab_test) WHERE is_ab_test = true;
CREATE INDEX IF NOT EXISTS workflow_versions_status ON operations.workflow_versions(status);
CREATE INDEX IF NOT EXISTS workflow_versions_created ON operations.workflow_versions(created_at DESC);

-- Enable RLS
ALTER TABLE operations.workflow_versions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "workflow_versions_read_own_tenant" ON operations.workflow_versions FOR SELECT
  USING (tenant_id = auth.tenant_id());

CREATE POLICY "workflow_versions_write_owner" ON operations.workflow_versions FOR UPDATE
  USING (tenant_id = auth.tenant_id() AND EXISTS (
    SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = tenant_id AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
  ));

REVOKE ALL ON operations.workflow_versions FROM PUBLIC, anon;
GRANT SELECT ON operations.workflow_versions TO authenticated;

-- RPC to create a new workflow version for testing
CREATE OR REPLACE FUNCTION operations.create_workflow_version(
  p_process_id UUID,
  p_definition JSONB,
  p_version_label TEXT,
  p_change_summary TEXT,
  p_is_ab_test BOOLEAN DEFAULT false,
  p_ab_test_traffic_pct NUMERIC DEFAULT NULL
)
RETURNS UUID
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  INSERT INTO operations.workflow_versions (
    tenant_id, process_id, version_number, version_label, definition,
    is_ab_test, ab_test_traffic_pct, change_summary, created_by, status
  )
  SELECT
    auth.tenant_id(),
    p_process_id,
    COALESCE(MAX(version_number), 0) + 1,
    p_version_label,
    p_definition,
    p_is_ab_test,
    p_ab_test_traffic_pct,
    p_change_summary,
    auth.uid(),
    CASE WHEN p_is_ab_test THEN 'ready_for_test' ELSE 'draft' END
  FROM operations.workflow_versions
  WHERE process_id = p_process_id AND tenant_id = auth.tenant_id()
  RETURNING id;
$$;

-- RPC to activate a workflow version (rollout)
CREATE OR REPLACE FUNCTION operations.activate_workflow_version(
  p_version_id UUID,
  p_traffic_pct NUMERIC DEFAULT 100
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_process_id UUID;
  v_tenant_id UUID := auth.tenant_id();
BEGIN
  -- Get process ID and verify ownership
  SELECT wv.process_id INTO v_process_id
  FROM operations.workflow_versions wv
  WHERE wv.id = p_version_id
    AND wv.tenant_id = v_tenant_id
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = v_tenant_id AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
    );

  IF v_process_id IS NULL THEN
    RAISE EXCEPTION 'Version not found or insufficient permissions';
  END IF;

  -- Deactivate all other versions for this process
  UPDATE operations.workflow_versions
  SET is_active = false, ab_test_traffic_pct = NULL
  WHERE process_id = v_process_id
    AND tenant_id = v_tenant_id
    AND id != p_version_id;

  -- Activate this version
  UPDATE operations.workflow_versions
  SET is_active = true,
      ab_test_traffic_pct = p_traffic_pct,
      active_since = now(),
      status = CASE WHEN p_traffic_pct < 100 THEN 'in_test' ELSE 'rolled_out' END
  WHERE id = p_version_id;

  RETURN true;
END;
$$;

-- RPC to rollback to previous version
CREATE OR REPLACE FUNCTION operations.rollback_workflow_version(
  p_version_id UUID,
  p_reason TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_previous_version_id UUID;
  v_process_id UUID;
BEGIN
  -- Verify permissions and get previous version
  SELECT wv.can_rollback_to_id, wv.process_id
  INTO v_previous_version_id, v_process_id
  FROM operations.workflow_versions wv
  WHERE wv.id = p_version_id
    AND wv.tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = wv.tenant_id AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
    );

  IF v_previous_version_id IS NULL THEN
    RAISE EXCEPTION 'Cannot rollback: no previous version or insufficient permissions';
  END IF;

  -- Mark current version as rolled back
  UPDATE operations.workflow_versions
  SET status = 'rolled_back', rollback_reason = p_reason, superseded_at = now()
  WHERE id = p_version_id;

  -- Reactivate previous version
  UPDATE operations.workflow_versions
  SET is_active = true, active_since = now(), status = 'rolled_out'
  WHERE id = v_previous_version_id;

  RETURN true;
END;
$$;

-- RPC to record A/B test results
CREATE OR REPLACE FUNCTION operations.record_ab_test_results(
  p_version_id UUID,
  p_metrics_after JSONB,
  p_analysis_summary TEXT,
  p_recommendation TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE operations.workflow_versions
  SET
    test_metrics_after = p_metrics_after,
    test_analysis_summary = p_analysis_summary,
    recommendation = p_recommendation,
    status = 'ready_for_rollout'
  WHERE id = p_version_id
    AND tenant_id = auth.tenant_id();

  SELECT true;
$$;

NOTIFY pgrst, 'reload schema';
