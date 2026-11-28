-- Migration 1656: Business Process Intelligence - Process Definitions
-- Foundation for workflow mining, bottleneck detection, and process optimization
-- Defines workflow structures, steps, decision points, and approval nodes

CREATE SCHEMA IF NOT EXISTS operations;

-- Process workflow definitions with version control
CREATE TABLE operations.process_definitions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  -- Workflow identity
  workflow_name TEXT NOT NULL,
  workflow_key TEXT NOT NULL,
  description TEXT,

  -- Structure
  steps JSONB NOT NULL DEFAULT '[]'::jsonb,  -- Array of {step_id, step_name, type, requires_approval, timeout_hours}
  decision_points JSONB DEFAULT '[]'::jsonb,  -- Array of {condition_id, step_id, condition_logic, paths}
  approval_nodes JSONB DEFAULT '[]'::jsonb,  -- Array of {node_id, step_id, approver_role, escalation_hours}

  -- Configuration
  is_active BOOLEAN NOT NULL DEFAULT true,
  supports_parallel BOOLEAN DEFAULT false,
  auto_escalate_on_timeout BOOLEAN DEFAULT true,

  -- Audit
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

  UNIQUE(tenant_id, workflow_key)
);

CREATE INDEX IF NOT EXISTS process_definitions_tenant ON operations.process_definitions(tenant_id);
CREATE INDEX IF NOT EXISTS process_definitions_active ON operations.process_definitions(tenant_id, is_active);

-- Enable RLS
ALTER TABLE operations.process_definitions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "process_definitions_read_own_tenant" ON operations.process_definitions FOR SELECT
  USING (tenant_id = auth.tenant_id());

CREATE POLICY "process_definitions_write_owner_only" ON operations.process_definitions FOR UPDATE
  USING (tenant_id = auth.tenant_id() AND EXISTS (
    SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = tenant_id AND tm.user_id = auth.uid() AND tm.role = 'owner'
  ));

-- Revoke public access
REVOKE ALL ON operations.process_definitions FROM PUBLIC, anon;
GRANT SELECT ON operations.process_definitions TO authenticated;

NOTIFY pgrst, 'reload schema';
