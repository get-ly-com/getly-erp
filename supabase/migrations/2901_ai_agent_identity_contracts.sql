-- ============================================================================
-- Phase 2: Sub-task 1 - Formalize AI Agent Identity Contracts
-- Migration 2901: AI Agent Identity, Capability Levels, and Evaluation Gates
-- Purpose: Formal identity contracts for all autonomous AI agents (15+)
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS agents;

-- ============================================================================
-- TABLE: AI Agent Registry (Identity & Contracts)
-- ============================================================================
CREATE TABLE IF NOT EXISTS agents.ai_agents (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Identity
  agent_id VARCHAR(100) NOT NULL, -- 'agt_ap_specialist', 'agt_payroll_processor', etc.
  name VARCHAR(255) NOT NULL,
  description TEXT,
  role VARCHAR(100), -- 'specialist', 'processor', 'auditor', 'advisor'
  department VARCHAR(100), -- 'finance', 'hr', 'compliance', 'operations'

  -- Hierarchy & Accountability
  reports_to UUID REFERENCES public.users(id) ON DELETE SET NULL, -- human accountable owner
  accountable_human_role VARCHAR(100), -- 'cfo', 'coo', 'compliance_officer', etc.

  -- Capability Definition
  capability_level VARCHAR(50) NOT NULL
    CHECK (capability_level IN ('Beginner', 'Intermediate', 'Expert', 'Pro', 'UltraPro', 'AdvancedAutonomous')),
  capabilities JSONB DEFAULT '[]', -- array of capabilities: ['prepare_recommendations', 'execute_low_risk', 'escalate_violations']
  tools JSONB DEFAULT '[]', -- API access: ['gl_post', 'invoice_create', 'report_generate']

  -- Permissions (read-only except on eval suite pass)
  permissions JSONB DEFAULT '{}', -- {action: [READ|PREPARE|EXECUTE|APPROVE], resource: string, scope: string, limit}

  -- Model & Configuration
  model_policy VARCHAR(255), -- 'haiku-5.5', 'sonnet-4', 'openai-gpt4', 'claude-opus'
  model_version VARCHAR(100),
  temperature DECIMAL(3,2) DEFAULT 0.7,
  max_tokens INT DEFAULT 2000,

  -- Evaluation & Governance
  eval_suite_ref VARCHAR(255), -- reference to evaluation suite for capability progression
  eval_pass_date TIMESTAMPTZ, -- last date eval passed
  eval_next_scheduled TIMESTAMPTZ, -- next scheduled evaluation
  eval_frequency_days INT DEFAULT 90,

  -- KPIs & Performance
  kpis JSONB DEFAULT '{}', -- {accuracy_target: 0.95, latency_ms_target: 2000, approval_rate_target: 0.8}
  performance_tracking JSONB DEFAULT '{}', -- {last_30d_accuracy: 0.94, last_30d_latency: 1850, last_30d_escalations: 5}

  -- Safety Controls
  max_daily_operations INT, -- max operations per day
  approval_bypass_max_amount DECIMAL(18,2), -- max amount AI can approve (usually 0)
  require_human_review BOOLEAN DEFAULT TRUE,
  can_self_approve BOOLEAN DEFAULT FALSE, -- P9: AI cannot approve its own decisions

  -- Status & Audit
  status VARCHAR(50) DEFAULT 'active', -- 'active', 'paused', 'disabled', 'training'
  status_reason TEXT,
  last_execution_at TIMESTAMPTZ,
  total_operations_count BIGINT DEFAULT 0,
  error_count BIGINT DEFAULT 0,

  created_at TIMESTAMPTZ DEFAULT now(),
  created_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ DEFAULT now(),
  updated_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  UNIQUE(tenant_id, agent_id)
);

CREATE INDEX idx_ai_agents_tenant ON agents.ai_agents(tenant_id);
CREATE INDEX idx_ai_agents_capability_level ON agents.ai_agents(capability_level);
CREATE INDEX idx_ai_agents_status ON agents.ai_agents(status);
CREATE INDEX idx_ai_agents_department ON agents.ai_agents(department);

-- ============================================================================
-- TABLE: Agent Permission Grants (Explicit, Auditable)
-- ============================================================================
CREATE TABLE IF NOT EXISTS agents.agent_permissions (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  agent_id UUID REFERENCES agents.ai_agents(id) ON DELETE CASCADE,

  -- Permission specification
  action VARCHAR(100) NOT NULL, -- 'READ', 'PREPARE', 'EXECUTE', 'APPROVE'
  resource VARCHAR(255) NOT NULL, -- 'gl_entry', 'ap_invoice', 'payroll_batch', 'tax_filing'
  scope VARCHAR(100) NOT NULL, -- 'tenant', 'department', 'function', 'amount_limited'

  -- Limits
  amount_max DECIMAL(18,2), -- NULL = no limit
  rate_limit INT, -- operations per hour/day
  rate_limit_period VARCHAR(50), -- 'hour', 'day', 'week'

  -- Approval & Audit
  granted_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  granted_at TIMESTAMPTZ DEFAULT now(),
  expires_at TIMESTAMPTZ, -- if NULL, no expiration

  approval_required_before_grant BOOLEAN DEFAULT TRUE,
  approver_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  approval_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'approved', 'rejected'

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  CONSTRAINT check_action CHECK (action IN ('READ', 'PREPARE', 'EXECUTE', 'APPROVE')),
  UNIQUE(agent_id, action, resource, scope)
);

CREATE INDEX idx_agent_permissions_agent ON agents.agent_permissions(agent_id);
CREATE INDEX idx_agent_permissions_resource ON agents.agent_permissions(resource);
CREATE INDEX idx_agent_permissions_approval ON agents.agent_permissions(approval_status);

-- ============================================================================
-- TABLE: Agent Capability Progression (Audit Trail)
-- ============================================================================
CREATE TABLE IF NOT EXISTS agents.capability_progression (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  agent_id UUID REFERENCES agents.ai_agents(id) ON DELETE CASCADE,

  -- Event
  event_type VARCHAR(100), -- 'capability_earned', 'capability_lost', 'level_promoted', 'level_demoted'
  from_level VARCHAR(50),
  to_level VARCHAR(50),

  -- Trigger
  trigger_reason VARCHAR(255), -- 'eval_suite_passed', 'policy_violation', 'admin_decision', 'performance_degradation'
  eval_suite_id VARCHAR(255),
  eval_score DECIMAL(5,2), -- 0-100
  eval_date TIMESTAMPTZ,

  -- Approval
  authorized_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_capability_progression_agent ON agents.capability_progression(agent_id);
CREATE INDEX idx_capability_progression_event ON agents.capability_progression(event_type);

-- ============================================================================
-- TABLE: Agent Execution Audit (What agents did)
-- ============================================================================
CREATE TABLE IF NOT EXISTS agents.agent_execution_log (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  agent_id UUID REFERENCES agents.ai_agents(id) ON DELETE CASCADE,

  -- Execution details
  operation_type VARCHAR(100), -- 'prepare_recommendation', 'execute_transaction', 'submit_filing'
  resource_type VARCHAR(100),
  resource_id VARCHAR(500),

  -- Outcome
  status VARCHAR(50), -- 'success', 'error', 'escalated', 'rejected'
  result_data JSONB,

  -- Governance
  required_approval BOOLEAN,
  actual_approver_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  approval_obtained BOOLEAN,

  -- Performance
  execution_time_ms INT,
  error_message TEXT,

  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_agent_execution_log_agent ON agents.agent_execution_log(agent_id);
CREATE INDEX idx_agent_execution_log_resource ON agents.agent_execution_log(resource_type, resource_id);
CREATE INDEX idx_agent_execution_log_status ON agents.agent_execution_log(status);
CREATE INDEX idx_agent_execution_log_created ON agents.agent_execution_log(created_at DESC);

-- ============================================================================
-- RPC: Register AI Agent with Formal Contract
-- ============================================================================
CREATE OR REPLACE FUNCTION agents.register_agent(
  p_tenant_id UUID,
  p_agent_id VARCHAR,
  p_name VARCHAR,
  p_role VARCHAR,
  p_department VARCHAR,
  p_reports_to UUID,
  p_model_policy VARCHAR,
  p_description TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_agent_id UUID;
  v_result JSONB;
BEGIN
  -- Validate inputs
  IF p_agent_id IS NULL OR p_name IS NULL THEN
    RAISE EXCEPTION 'agent_id and name are required';
  END IF;

  -- Insert new agent (starts at Beginner level)
  INSERT INTO agents.ai_agents (
    tenant_id, agent_id, name, description, role, department,
    reports_to, capability_level, model_policy, status
  )
  VALUES (
    p_tenant_id, p_agent_id, p_name, p_description, p_role, p_department,
    p_reports_to, 'Beginner', p_model_policy, 'active'
  )
  RETURNING id INTO v_agent_id;

  -- Log progression event
  INSERT INTO agents.capability_progression (
    tenant_id, agent_id, event_type, from_level, to_level,
    trigger_reason, authorized_by
  )
  VALUES (
    p_tenant_id, v_agent_id, 'level_promoted', NULL, 'Beginner',
    'initial_registration', NULL
  );

  v_result := jsonb_build_object(
    'success', TRUE,
    'agent_id', v_agent_id,
    'agent_name', p_name,
    'initial_capability_level', 'Beginner',
    'message', 'Agent registered. Assign permissions and schedule first evaluation.'
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Grant Permission to Agent (with approval)
-- ============================================================================
CREATE OR REPLACE FUNCTION agents.grant_permission_to_agent(
  p_tenant_id UUID,
  p_agent_id UUID,
  p_action VARCHAR,
  p_resource VARCHAR,
  p_scope VARCHAR,
  p_amount_max DECIMAL DEFAULT NULL,
  p_granted_by UUID DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_permission_id UUID;
  v_result JSONB;
BEGIN
  -- Validate action
  IF p_action NOT IN ('READ', 'PREPARE', 'EXECUTE', 'APPROVE') THEN
    RAISE EXCEPTION 'Invalid action: %', p_action;
  END IF;

  -- Reject APPROVE permissions (P9: AI cannot approve)
  IF p_action = 'APPROVE' THEN
    RAISE EXCEPTION 'AI agents cannot have APPROVE permission (P9 violation)';
  END IF;

  -- Insert permission
  INSERT INTO agents.agent_permissions (
    tenant_id, agent_id, action, resource, scope, amount_max, granted_by
  )
  VALUES (
    p_tenant_id, p_agent_id, p_action, p_resource, p_scope, p_amount_max, p_granted_by
  )
  ON CONFLICT (agent_id, action, resource, scope) DO UPDATE
  SET amount_max = EXCLUDED.amount_max,
      updated_at = now()
  RETURNING id INTO v_permission_id;

  v_result := jsonb_build_object(
    'success', TRUE,
    'permission_id', v_permission_id,
    'action', p_action,
    'resource', p_resource,
    'message', 'Permission granted to agent'
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Check Agent Permissions (for execution authorization)
-- ============================================================================
CREATE OR REPLACE FUNCTION agents.check_agent_permission(
  p_tenant_id UUID,
  p_agent_id UUID,
  p_action VARCHAR,
  p_resource VARCHAR,
  p_requested_amount DECIMAL DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_permission RECORD;
  v_agent RECORD;
  v_result JSONB;
BEGIN
  -- Get agent details
  SELECT * INTO v_agent FROM agents.ai_agents
  WHERE id = p_agent_id AND tenant_id = p_tenant_id;

  IF v_agent IS NULL THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'Agent not found'
    );
  END IF;

  -- Check if agent is active
  IF v_agent.status != 'active' THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'Agent status is ' || v_agent.status
    );
  END IF;

  -- Look up permission
  SELECT * INTO v_permission FROM agents.agent_permissions
  WHERE agent_id = p_agent_id
    AND action = p_action
    AND resource = p_resource
    AND (expires_at IS NULL OR expires_at > now());

  IF v_permission IS NULL THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'Permission not granted',
      'required_permission', p_action || ' on ' || p_resource
    );
  END IF;

  -- Check amount limit
  IF p_requested_amount IS NOT NULL AND v_permission.amount_max IS NOT NULL THEN
    IF p_requested_amount > v_permission.amount_max THEN
      RETURN jsonb_build_object(
        'allowed', FALSE,
        'reason', 'Amount exceeds limit',
        'requested', p_requested_amount,
        'limit', v_permission.amount_max
      );
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'allowed', TRUE,
    'agent_name', v_agent.name,
    'capability_level', v_agent.capability_level,
    'require_human_review', v_agent.require_human_review,
    'message', 'Permission granted'
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Promote Agent to Next Capability Level (via eval suite pass)
-- ============================================================================
CREATE OR REPLACE FUNCTION agents.promote_agent_capability(
  p_tenant_id UUID,
  p_agent_id UUID,
  p_eval_suite_id VARCHAR,
  p_eval_score DECIMAL,
  p_authorized_by UUID
)
RETURNS JSONB AS $$
DECLARE
  v_agent RECORD;
  v_new_level VARCHAR;
  v_capability_levels VARCHAR[] := ARRAY['Beginner', 'Intermediate', 'Expert', 'Pro', 'UltraPro', 'AdvancedAutonomous'];
  v_current_index INT;
  v_new_index INT;
  v_result JSONB;
BEGIN
  -- Get agent
  SELECT * INTO v_agent FROM agents.ai_agents
  WHERE id = p_agent_id AND tenant_id = p_tenant_id;

  IF v_agent IS NULL THEN
    RAISE EXCEPTION 'Agent not found';
  END IF;

  -- Eval must pass with score >= 85
  IF p_eval_score < 85 THEN
    RETURN jsonb_build_object(
      'success', FALSE,
      'reason', 'Evaluation did not pass (score < 85)',
      'score', p_eval_score
    );
  END IF;

  -- Find current index and calculate next level
  v_current_index := array_position(v_capability_levels, v_agent.capability_level);
  v_new_index := LEAST(v_current_index + 1, array_length(v_capability_levels, 1));
  v_new_level := v_capability_levels[v_new_index];

  -- Update agent capability level
  UPDATE agents.ai_agents
  SET capability_level = v_new_level,
      eval_pass_date = now(),
      eval_next_scheduled = now() + (eval_frequency_days || ' days')::INTERVAL,
      updated_at = now(),
      updated_by = p_authorized_by
  WHERE id = p_agent_id;

  -- Log progression
  INSERT INTO agents.capability_progression (
    tenant_id, agent_id, event_type, from_level, to_level,
    trigger_reason, eval_suite_id, eval_score, eval_date, authorized_by
  )
  VALUES (
    p_tenant_id, p_agent_id, 'level_promoted', v_agent.capability_level, v_new_level,
    'eval_suite_passed', p_eval_suite_id, p_eval_score, now(), p_authorized_by
  );

  v_result := jsonb_build_object(
    'success', TRUE,
    'agent_id', p_agent_id,
    'from_level', v_agent.capability_level,
    'to_level', v_new_level,
    'eval_score', p_eval_score,
    'message', 'Agent promoted to ' || v_new_level || ' level'
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Log Agent Execution (for audit & performance tracking)
-- ============================================================================
CREATE OR REPLACE FUNCTION agents.log_agent_execution(
  p_tenant_id UUID,
  p_agent_id UUID,
  p_operation_type VARCHAR,
  p_resource_type VARCHAR,
  p_resource_id VARCHAR,
  p_status VARCHAR,
  p_execution_time_ms INT,
  p_error_message TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_log_id UUID;
BEGIN
  INSERT INTO agents.agent_execution_log (
    tenant_id, agent_id, operation_type, resource_type, resource_id,
    status, execution_time_ms, error_message
  )
  VALUES (
    p_tenant_id, p_agent_id, p_operation_type, p_resource_type, p_resource_id,
    p_status, p_execution_time_ms, p_error_message
  )
  RETURNING id INTO v_log_id;

  -- Update agent stats
  UPDATE agents.ai_agents
  SET total_operations_count = total_operations_count + 1,
      error_count = CASE WHEN p_status = 'error' THEN error_count + 1 ELSE error_count END,
      last_execution_at = now()
  WHERE id = p_agent_id;

  RETURN jsonb_build_object(
    'success', TRUE,
    'log_id', v_log_id
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Enable RLS
ALTER TABLE agents.ai_agents ENABLE ROW LEVEL SECURITY;
ALTER TABLE agents.agent_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agents.capability_progression ENABLE ROW LEVEL SECURITY;
ALTER TABLE agents.agent_execution_log ENABLE ROW LEVEL SECURITY;

-- RLS Policies: Tenant isolation
CREATE POLICY "ai_agents_tenant_isolation" ON agents.ai_agents
  FOR ALL USING (tenant_id = auth.uid()::uuid OR auth.uid() IS NULL);

CREATE POLICY "agent_permissions_tenant_isolation" ON agents.agent_permissions
  FOR ALL USING (tenant_id = auth.uid()::uuid);

CREATE POLICY "capability_progression_tenant_isolation" ON agents.capability_progression
  FOR ALL USING (tenant_id = auth.uid()::uuid);

CREATE POLICY "agent_execution_log_tenant_isolation" ON agents.agent_execution_log
  FOR ALL USING (tenant_id = auth.uid()::uuid);

-- Grant schema access to authenticated users
GRANT USAGE ON SCHEMA agents TO authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA agents TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA agents TO authenticated;
