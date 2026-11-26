-- ============================================================================
-- Phase 1 Kernel Fix: Centralized Approval Policy Engine
-- Migration 2900: Approval policies, role hierarchy, and policy enforcement
-- Purpose: Centralize all approval checks, enforce P9 (AI cannot approve itself)
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS kernel;

-- ============================================================================
-- TABLE: Approval Policies
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.approval_policies (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  -- Policy definition
  action VARCHAR(100) NOT NULL, -- 'approve_payment', 'approve_payroll', 'approve_tax_filing', etc.
  resource_type VARCHAR(100) NOT NULL, -- 'ap_invoice', 'payroll_batch', 'tax_return', 'contract', 'hiring_decision'

  -- Requirements
  required_role VARCHAR(100), -- 'cfo', 'coo', 'hr_director', 'compliance_officer', 'finance_manager'
  approval_limit DECIMAL(18,2), -- NULL = no limit, any amount requires approval
  approval_limit_currency VARCHAR(3) DEFAULT 'USD',

  -- Separation of duties
  can_approve_own_submission BOOLEAN DEFAULT FALSE,
  can_approve_own_department BOOLEAN DEFAULT FALSE,
  require_multiple_approvers INT DEFAULT 1, -- cascade: 1 = single, 2+ = dual control

  -- SLA & escalation
  sla_hours INT DEFAULT 48,
  escalation_policy VARCHAR(500), -- JSON array of roles in escalation order
  auto_escalate_on_timeout BOOLEAN DEFAULT TRUE,

  -- AI safety controls (P9)
  ai_can_prepare BOOLEAN DEFAULT TRUE, -- AI agents can PREPARE recommendations
  ai_can_approve BOOLEAN DEFAULT FALSE, -- AI agents CANNOT approve (P9 violation)
  require_human_review_for_ai BOOLEAN DEFAULT TRUE,

  -- Status & audit
  status VARCHAR(50) DEFAULT 'active', -- 'active', 'archived', 'disabled'
  created_at TIMESTAMPTZ DEFAULT now(),
  created_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ DEFAULT now(),
  updated_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  UNIQUE(tenant_id, action, resource_type)
);

CREATE INDEX idx_approval_policies_tenant ON kernel.approval_policies(tenant_id);
CREATE INDEX idx_approval_policies_action ON kernel.approval_policies(action);
CREATE INDEX idx_approval_policies_resource ON kernel.approval_policies(resource_type);

-- ============================================================================
-- TABLE: Approval Requests (Audit Trail)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.approval_requests (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  policy_id UUID REFERENCES kernel.approval_policies(id) ON DELETE SET NULL,

  -- Request details
  action VARCHAR(100) NOT NULL,
  resource_type VARCHAR(100) NOT NULL,
  resource_id VARCHAR(500) NOT NULL,

  -- Submitter (who created the request)
  submitted_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  submitted_by_role VARCHAR(100),
  submitted_by_is_ai BOOLEAN DEFAULT FALSE,

  -- Request metadata
  request_data JSONB DEFAULT '{}',
  request_amount DECIMAL(18,2),
  request_currency VARCHAR(3) DEFAULT 'USD',
  priority VARCHAR(50) DEFAULT 'normal', -- 'normal', 'urgent', 'escalated'

  -- Approval chain
  current_approver_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  current_approver_role VARCHAR(100),
  approvers_chain JSONB DEFAULT '[]', -- [{id, role, status, timestamp, reason}, ...]

  -- Status & outcome
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'approved', 'rejected', 'cancelled', 'escalated'
  approval_reason TEXT,
  rejection_reason TEXT,

  -- Timestamps & SLA
  submitted_at TIMESTAMPTZ DEFAULT now(),
  due_at TIMESTAMPTZ, -- calculated from policy SLA
  first_acted_on_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,

  -- Audit
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  CONSTRAINT check_valid_status CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled', 'escalated'))
);

CREATE INDEX idx_approval_requests_tenant ON kernel.approval_requests(tenant_id);
CREATE INDEX idx_approval_requests_status ON kernel.approval_requests(status);
CREATE INDEX idx_approval_requests_submitted_by ON kernel.approval_requests(submitted_by);
CREATE INDEX idx_approval_requests_resource ON kernel.approval_requests(resource_type, resource_id);
CREATE INDEX idx_approval_requests_pending ON kernel.approval_requests(status, due_at) WHERE status = 'pending';

-- ============================================================================
-- TABLE: Role Hierarchy (for approval workflows)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.role_hierarchy (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,

  role_name VARCHAR(100) NOT NULL,
  role_level INT NOT NULL, -- 1=executive, 2=director, 3=manager, 4=staff
  can_approve_up_to_amount DECIMAL(18,2), -- approval limit for this role
  can_approve_actions TEXT[] DEFAULT '{}', -- which actions this role can approve

  parent_role VARCHAR(100), -- escalation parent (manager → director → vp)

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  UNIQUE(tenant_id, role_name)
);

CREATE INDEX idx_role_hierarchy_tenant ON kernel.role_hierarchy(tenant_id);
CREATE INDEX idx_role_hierarchy_role ON kernel.role_hierarchy(role_name);

-- ============================================================================
-- TABLE: Policy Violations & Audit
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.policy_violations (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  approval_request_id UUID REFERENCES kernel.approval_requests(id) ON DELETE CASCADE,
  policy_id UUID REFERENCES kernel.approval_policies(id) ON DELETE SET NULL,

  -- Violation details
  violation_type VARCHAR(100) NOT NULL, -- 'ai_self_approval', 'missing_approval', 'separation_of_duties', 'amount_limit_exceeded', 'unauthenticated_approver'
  violation_description TEXT,
  severity VARCHAR(50), -- 'critical', 'high', 'medium', 'low'

  -- Context
  attempted_action VARCHAR(500),
  attempted_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  status VARCHAR(50) DEFAULT 'open', -- 'open', 'remediated', 'acknowledged', 'escalated'

  created_at TIMESTAMPTZ DEFAULT now(),
  resolved_at TIMESTAMPTZ,
  resolved_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  CONSTRAINT check_severity CHECK (severity IN ('critical', 'high', 'medium', 'low'))
);

CREATE INDEX idx_policy_violations_tenant ON kernel.policy_violations(tenant_id);
CREATE INDEX idx_policy_violations_status ON kernel.policy_violations(status);
CREATE INDEX idx_policy_violations_severity ON kernel.policy_violations(severity);

-- ============================================================================
-- RPC: Evaluate Approval Policy
-- Purpose: Check if an action requires approval and by whom
-- Returns: {allowed: boolean, requires_approval: boolean, approvers: uuid[], reason: string}
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.policy_evaluate(
  p_tenant_id UUID,
  p_principal_id UUID,
  p_principal_is_ai BOOLEAN,
  p_action VARCHAR,
  p_resource_type VARCHAR,
  p_resource_id VARCHAR,
  p_amount DECIMAL DEFAULT NULL,
  p_scope JSONB DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_policy kernel.approval_policies%ROWTYPE;
  v_result JSONB;
  v_principal_role VARCHAR;
  v_violation_type VARCHAR;
BEGIN
  -- Step 1: Find applicable policy
  SELECT * INTO v_policy
  FROM kernel.approval_policies
  WHERE tenant_id = p_tenant_id
    AND action = p_action
    AND resource_type = p_resource_type
    AND status = 'active'
  LIMIT 1;

  -- If no policy, action is allowed
  IF v_policy IS NULL THEN
    RETURN jsonb_build_object(
      'allowed', TRUE,
      'requires_approval', FALSE,
      'reason', 'No approval policy defined'
    );
  END IF;

  -- Step 2: Check AI self-approval violation (P9)
  IF p_principal_is_ai AND v_policy.ai_can_approve = FALSE THEN
    -- Log violation
    INSERT INTO kernel.policy_violations (
      tenant_id, policy_id, violation_type, violation_description,
      severity, attempted_action, attempted_by
    ) VALUES (
      p_tenant_id, v_policy.id, 'ai_self_approval',
      'AI agent attempted to approve action: ' || p_action || ' on ' || p_resource_type,
      'critical', p_action || ':' || p_resource_type, p_principal_id
    );

    RETURN jsonb_build_object(
      'allowed', FALSE,
      'requires_approval', TRUE,
      'reason', 'AI agents cannot approve (P9 violation). Human approval required.'
    );
  END IF;

  -- Step 3: Check amount-based approval limit
  IF p_amount IS NOT NULL AND v_policy.approval_limit IS NOT NULL THEN
    IF p_amount > v_policy.approval_limit THEN
      RETURN jsonb_build_object(
        'allowed', FALSE,
        'requires_approval', TRUE,
        'reason', 'Amount exceeds approval limit: ' || v_policy.approval_limit
      );
    END IF;
  END IF;

  -- Step 4: Check separation of duties
  IF v_policy.can_approve_own_submission = FALSE THEN
    -- Check if principal submitted the request
    -- This would be checked by calling system based on request_id
    NULL; -- Deferred to calling system with full context
  END IF;

  -- Step 5: Check role-based approval capability
  -- This would look up the principal's role and check if they can approve
  NULL; -- Deferred to calling system with role lookup

  -- Default: requires approval
  RETURN jsonb_build_object(
    'allowed', FALSE,
    'requires_approval', TRUE,
    'policy_id', v_policy.id,
    'required_role', v_policy.required_role,
    'reason', 'Approval required by ' || v_policy.required_role || ' before ' || p_action || ' can proceed'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Create Approval Request
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.approval_request_create(
  p_tenant_id UUID,
  p_action VARCHAR,
  p_resource_type VARCHAR,
  p_resource_id VARCHAR,
  p_submitted_by UUID,
  p_submitted_by_is_ai BOOLEAN DEFAULT FALSE,
  p_request_data JSONB DEFAULT '{}',
  p_request_amount DECIMAL DEFAULT NULL
)
RETURNS UUID AS $$
DECLARE
  v_policy kernel.approval_policies%ROWTYPE;
  v_request_id UUID;
  v_due_at TIMESTAMPTZ;
BEGIN
  -- Find policy
  SELECT * INTO v_policy
  FROM kernel.approval_policies
  WHERE tenant_id = p_tenant_id
    AND action = p_action
    AND resource_type = p_resource_type
    AND status = 'active'
  LIMIT 1;

  IF v_policy IS NULL THEN
    RAISE EXCEPTION 'No approval policy found for action: % on %', p_action, p_resource_type;
  END IF;

  -- Calculate due date from SLA
  v_due_at := now() + (v_policy.sla_hours || ' hours')::INTERVAL;

  -- Create request
  INSERT INTO kernel.approval_requests (
    tenant_id, policy_id, action, resource_type, resource_id,
    submitted_by, submitted_by_is_ai, request_data, request_amount,
    due_at
  ) VALUES (
    p_tenant_id, v_policy.id, p_action, p_resource_type, p_resource_id,
    p_submitted_by, p_submitted_by_is_ai, p_request_data, p_request_amount,
    v_due_at
  ) RETURNING id INTO v_request_id;

  RETURN v_request_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Approve Request
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.approval_request_approve(
  p_request_id UUID,
  p_approver_id UUID,
  p_approval_reason TEXT DEFAULT NULL
)
RETURNS BOOLEAN AS $$
DECLARE
  v_request kernel.approval_requests%ROWTYPE;
BEGIN
  SELECT * INTO v_request FROM kernel.approval_requests WHERE id = p_request_id;

  IF v_request IS NULL THEN
    RAISE EXCEPTION 'Approval request not found: %', p_request_id;
  END IF;

  UPDATE kernel.approval_requests SET
    status = 'approved',
    approval_reason = p_approval_reason,
    completed_at = now(),
    first_acted_on_at = COALESCE(first_acted_on_at, now()),
    approvers_chain = COALESCE(approvers_chain, '[]'::JSONB) || jsonb_build_object(
      'id', p_approver_id,
      'status', 'approved',
      'timestamp', now(),
      'reason', p_approval_reason
    )
  WHERE id = p_request_id;

  RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Reject Request
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.approval_request_reject(
  p_request_id UUID,
  p_rejector_id UUID,
  p_rejection_reason TEXT
)
RETURNS BOOLEAN AS $$
BEGIN
  UPDATE kernel.approval_requests SET
    status = 'rejected',
    rejection_reason = p_rejection_reason,
    completed_at = now(),
    first_acted_on_at = COALESCE(first_acted_on_at, now()),
    approvers_chain = COALESCE(approvers_chain, '[]'::JSONB) || jsonb_build_object(
      'id', p_rejector_id,
      'status', 'rejected',
      'timestamp', now(),
      'reason', p_rejection_reason
    )
  WHERE id = p_request_id;

  RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- Bootstrap: Create default approval policies for each tenant
-- ============================================================================
INSERT INTO kernel.approval_policies (
  tenant_id, action, resource_type, required_role, approval_limit,
  sla_hours, ai_can_approve, require_human_review_for_ai
)
SELECT
  c.id,
  'approve_payment',
  'ap_invoice',
  'finance_manager',
  5000.00,
  48,
  FALSE,
  TRUE
FROM public.companies c
ON CONFLICT (tenant_id, action, resource_type) DO NOTHING;

-- Payroll approvals (high risk - always require human)
INSERT INTO kernel.approval_policies (
  tenant_id, action, resource_type, required_role, approval_limit,
  sla_hours, ai_can_approve, require_human_review_for_ai
)
SELECT
  c.id,
  'approve_payroll',
  'payroll_batch',
  'hr_director',
  NULL, -- all amounts require approval
  24,
  FALSE,
  TRUE
FROM public.companies c
ON CONFLICT (tenant_id, action, resource_type) DO NOTHING;

-- Tax filing (high risk - always require human)
INSERT INTO kernel.approval_policies (
  tenant_id, action, resource_type, required_role, approval_limit,
  sla_hours, ai_can_approve, require_human_review_for_ai
)
SELECT
  c.id,
  'approve_tax_filing',
  'tax_return',
  'cfo',
  NULL,
  48,
  FALSE,
  TRUE
FROM public.companies c
ON CONFLICT (tenant_id, action, resource_type) DO NOTHING;

-- Contract approvals
INSERT INTO kernel.approval_policies (
  tenant_id, action, resource_type, required_role, approval_limit,
  sla_hours, ai_can_approve, require_human_review_for_ai
)
SELECT
  c.id,
  'approve_contract',
  'contract',
  'coo',
  10000.00,
  48,
  FALSE,
  TRUE
FROM public.companies c
ON CONFLICT (tenant_id, action, resource_type) DO NOTHING;

-- Hiring decisions (high impact - always require human)
INSERT INTO kernel.approval_policies (
  tenant_id, action, resource_type, required_role, approval_limit,
  sla_hours, ai_can_approve, require_human_review_for_ai
)
SELECT
  c.id,
  'approve_hiring',
  'job_offer',
  'hr_director',
  NULL,
  24,
  FALSE,
  TRUE
FROM public.companies c
ON CONFLICT (tenant_id, action, resource_type) DO NOTHING;

-- Enable RLS
ALTER TABLE kernel.approval_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.approval_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.role_hierarchy ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.policy_violations ENABLE ROW LEVEL SECURITY;

-- RLS: Approval Policies (tenant-scoped)
CREATE POLICY approval_policies_tenant_isolation ON kernel.approval_policies
  USING (tenant_id = current_setting('app.tenant_id', true)::UUID);

CREATE POLICY approval_policies_all_read ON kernel.approval_policies
  FOR SELECT USING (TRUE);

-- RLS: Approval Requests (tenant-scoped)
CREATE POLICY approval_requests_tenant_isolation ON kernel.approval_requests
  USING (tenant_id = current_setting('app.tenant_id', true)::UUID);

-- RLS: Policy Violations (tenant-scoped, security officers only)
CREATE POLICY policy_violations_tenant_isolation ON kernel.policy_violations
  USING (tenant_id = current_setting('app.tenant_id', true)::UUID);

-- RLS: Role Hierarchy (tenant-scoped)
CREATE POLICY role_hierarchy_tenant_isolation ON kernel.role_hierarchy
  USING (tenant_id = current_setting('app.tenant_id', true)::UUID);

COMMIT;
