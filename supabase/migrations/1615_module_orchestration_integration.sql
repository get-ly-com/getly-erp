-- Module Orchestration: Integration with HR, Supply Chain, Finance
-- Migration 1615: Cross-module trigger setup and webhook management
-- Applied: 2026-11-26

-- ============================================================================
-- ORCHESTRATION EVENT LOG
-- Track all cross-module integration events
-- ============================================================================

CREATE TABLE IF NOT EXISTS projects.orchestration_events (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id BIGINT NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,

  -- Source decision
  decision_id BIGINT REFERENCES projects.ape_decisions(id) ON DELETE CASCADE,

  -- Target module & action
  target_module TEXT NOT NULL CHECK (target_module IN ('hr', 'supply_chain', 'finance', 'alerts')),
  target_action TEXT NOT NULL,

  -- Event details
  event_data JSONB NOT NULL,

  -- Status tracking
  status TEXT NOT NULL CHECK (status IN ('pending', 'processing', 'completed', 'failed')) DEFAULT 'pending',
  error_message TEXT,

  -- Webhook delivery
  webhook_url TEXT,
  webhook_sent_at TIMESTAMP,
  webhook_response JSONB,
  webhook_retry_count INT DEFAULT 0,

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_orchestration_project ON projects.orchestration_events(project_id, status);
CREATE INDEX idx_orchestration_module ON projects.orchestration_events(target_module, status);
CREATE INDEX idx_orchestration_pending ON projects.orchestration_events(status) WHERE status IN ('pending', 'processing');

-- ============================================================================
-- RPC: Queue Orchestration Event
-- Creates an event for cross-module integration
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.queue_orchestration_event(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_id BIGINT,
  p_target_module TEXT,
  p_target_action TEXT,
  p_event_data JSONB
)
RETURNS BIGINT AS $$
DECLARE
  v_event_id BIGINT;
BEGIN
  INSERT INTO projects.orchestration_events (
    tenant_id, project_id, decision_id, target_module, target_action, event_data
  ) VALUES (
    p_tenant_id, p_project_id, p_decision_id, p_target_module, p_target_action, p_event_data
  )
  RETURNING id INTO v_event_id;

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Process Orchestration Event
-- Routes event to appropriate module via webhook or direct API
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.process_orchestration_event(p_event_id BIGINT)
RETURNS JSONB AS $$
DECLARE
  v_event RECORD;
  v_project RECORD;
  v_webhook_url TEXT;
  v_result JSONB;
BEGIN
  -- Fetch event
  SELECT * INTO v_event FROM projects.orchestration_events WHERE id = p_event_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Event not found');
  END IF;

  -- Fetch project
  SELECT * INTO v_project FROM projects.projects WHERE id = v_event.project_id;

  -- Determine webhook URL based on module
  CASE v_event.target_module
    WHEN 'hr' THEN
      v_webhook_url := 'https://api.get-ly.com/webhook/projects/hr-trigger';
    WHEN 'supply_chain' THEN
      v_webhook_url := 'https://api.get-ly.com/webhook/projects/supply-chain-trigger';
    WHEN 'finance' THEN
      v_webhook_url := 'https://api.get-ly.com/webhook/projects/finance-trigger';
    WHEN 'alerts' THEN
      v_webhook_url := 'https://api.get-ly.com/webhook/projects/alert-escalation';
  END CASE;

  -- Update event with webhook URL
  UPDATE projects.orchestration_events SET
    webhook_url = v_webhook_url,
    status = 'processing',
    updated_at = NOW()
  WHERE id = p_event_id;

  -- Build webhook payload
  v_result := jsonb_build_object(
    'event_id', p_event_id,
    'project_id', v_event.project_id,
    'project_name', v_project.name,
    'tenant_id', v_event.tenant_id,
    'module', v_event.target_module,
    'action', v_event.target_action,
    'timestamp', NOW(),
    'data', v_event.event_data
  );

  -- Log webhook sent (actual HTTP call would be done by edge function)
  UPDATE projects.orchestration_events SET
    webhook_sent_at = NOW(),
    webhook_response = jsonb_build_object(
      'status', 'queued_for_delivery',
      'url', v_webhook_url
    ),
    status = 'completed',
    updated_at = NOW()
  WHERE id = p_event_id;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Batch Process Pending Orchestration Events
-- Runs periodically to process all queued events
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.batch_process_orchestration_events()
RETURNS TABLE(
  event_id BIGINT,
  status TEXT,
  result JSONB
) AS $$
DECLARE
  v_event_id BIGINT;
  v_cursor CURSOR FOR
    SELECT id FROM projects.orchestration_events
    WHERE status IN ('pending', 'processing')
    AND created_at > NOW() - INTERVAL '24 hours'
    LIMIT 100;
BEGIN
  OPEN v_cursor;
  LOOP
    FETCH v_cursor INTO v_event_id;
    EXIT WHEN NOT FOUND;

    RETURN QUERY SELECT
      v_event_id,
      'processed',
      projects.process_orchestration_event(v_event_id);
  END LOOP;
  CLOSE v_cursor;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: HR Module Integration - Hire Contractor
-- Called by APE when timeline risk requires additional staff
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.orchestrate_hr_hire_contractor(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_id BIGINT,
  p_contractor_data JSONB
)
RETURNS BIGINT AS $$
DECLARE
  v_event_id BIGINT;
BEGIN
  v_event_id := projects.queue_orchestration_event(
    p_tenant_id, p_project_id, p_decision_id,
    'hr', 'create_contractor_posting',
    jsonb_build_object(
      'job_title', 'Project Contractor - ' || (p_contractor_data ->> 'job_title'),
      'description', p_contractor_data ->> 'description',
      'rate_type', 'hourly',
      'hourly_rate', (p_contractor_data ->> 'hourly_rate')::NUMERIC,
      'duration_days', (p_contractor_data ->> 'duration_days')::INT,
      'required_skills', p_contractor_data -> 'required_skills',
      'start_date', p_contractor_data ->> 'start_date',
      'urgency', 'high'
    )
  );

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Supply Chain Module Integration - Create PO
-- Called by APE when procurement is needed
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.orchestrate_supply_chain_procure(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_id BIGINT,
  p_procurement_data JSONB
)
RETURNS BIGINT AS $$
DECLARE
  v_event_id BIGINT;
BEGIN
  v_event_id := projects.queue_orchestration_event(
    p_tenant_id, p_project_id, p_decision_id,
    'supply_chain', 'create_purchase_order',
    jsonb_build_object(
      'supplier_name', p_procurement_data ->> 'supplier_name',
      'items', p_procurement_data -> 'items',
      'estimated_cost', (p_procurement_data ->> 'estimated_cost')::NUMERIC,
      'required_delivery_date', p_procurement_data ->> 'required_delivery_date',
      'terms', 'Net 30',
      'priority', 'high',
      'project_reference', 'PRJ-' || p_project_id::TEXT
    )
  );

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Finance Module Integration - Rebudget Project
-- Called by APE when financial adjustments are needed
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.orchestrate_finance_rebudget(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_id BIGINT,
  p_budget_adjustment NUMERIC
)
RETURNS BIGINT AS $$
DECLARE
  v_event_id BIGINT;
  v_project RECORD;
BEGIN
  SELECT * INTO v_project FROM projects.projects WHERE id = p_project_id;

  v_event_id := projects.queue_orchestration_event(
    p_tenant_id, p_project_id, p_decision_id,
    'finance', 'rebudget_project',
    jsonb_build_object(
      'project_name', v_project.name,
      'old_budget', v_project.budget_amount,
      'new_budget', v_project.budget_amount + p_budget_adjustment,
      'adjustment_amount', p_budget_adjustment,
      'reason', 'APE autopilot risk mitigation',
      'approval_required', true
    )
  );

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Alerts Module Integration - Escalate Risk
-- Called by APE when critical risk detected
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.orchestrate_escalation(
  p_tenant_id UUID,
  p_project_id BIGINT,
  p_decision_id BIGINT,
  p_escalation_data JSONB
)
RETURNS BIGINT AS $$
DECLARE
  v_event_id BIGINT;
BEGIN
  v_event_id := projects.queue_orchestration_event(
    p_tenant_id, p_project_id, p_decision_id,
    'alerts', 'create_escalation',
    jsonb_build_object(
      'severity', p_escalation_data ->> 'severity',
      'title', p_escalation_data ->> 'title',
      'description', p_escalation_data ->> 'description',
      'recommended_actions', p_escalation_data -> 'recommended_actions',
      'deadline_hours', (p_escalation_data ->> 'deadline_hours')::INT
    )
  );

  RETURN v_event_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Get Orchestration Event Status
-- Check status of cross-module integration events
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.get_orchestration_status(
  p_tenant_id UUID,
  p_project_id BIGINT
)
RETURNS TABLE(
  event_id BIGINT,
  module TEXT,
  action TEXT,
  status TEXT,
  created_at TIMESTAMP,
  webhook_sent_at TIMESTAMP,
  webhook_response JSONB
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.id,
    e.target_module,
    e.target_action,
    e.status,
    e.created_at,
    e.webhook_sent_at,
    e.webhook_response
  FROM projects.orchestration_events e
  WHERE e.tenant_id = p_tenant_id
  AND e.project_id = p_project_id
  ORDER BY e.created_at DESC
  LIMIT 50;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA projects TO authenticated;
GRANT EXECUTE ON FUNCTION projects.queue_orchestration_event(UUID, BIGINT, BIGINT, TEXT, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.process_orchestration_event(BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.batch_process_orchestration_events() TO authenticated;
GRANT EXECUTE ON FUNCTION projects.orchestrate_hr_hire_contractor(UUID, BIGINT, BIGINT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.orchestrate_supply_chain_procure(UUID, BIGINT, BIGINT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.orchestrate_finance_rebudget(UUID, BIGINT, BIGINT, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.orchestrate_escalation(UUID, BIGINT, BIGINT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.get_orchestration_status(UUID, BIGINT) TO authenticated;

-- ============================================================================
-- 1615: MODULE ORCHESTRATION COMPLETE
-- ============================================================================
-- Functions provide:
-- - Cross-module event queuing
-- - Webhook management & delivery
-- - HR contractor hiring triggers
-- - Supply chain procurement triggers
-- - Finance rebudgeting triggers
-- - Alert escalation triggers
-- - Event status tracking
-- Next: 1616 - Performance indexes & optimization
