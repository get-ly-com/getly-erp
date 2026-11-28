-- Migration 1662: Fine-Grained Permission Levels (READ|PREPARE|EXECUTE|APPROVE)
-- Four-level permission hierarchy for sensitive operations
-- Self-approval is explicitly forbidden on critical operations

CREATE TABLE security.permission_level (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  resource_type TEXT NOT NULL,  -- 'payment', 'payroll', 'tax_filing', 'contract', 'invoice'
  resource_id BIGINT,  -- NULL = blanket permission for all resources of this type
  read_permission BOOLEAN DEFAULT false,
  prepare_permission BOOLEAN DEFAULT false,
  execute_permission BOOLEAN DEFAULT false,
  approve_permission BOOLEAN DEFAULT false,
  approval_requires_separate_user BOOLEAN DEFAULT false,  -- self-approval forbidden
  approval_requires_mfa BOOLEAN DEFAULT false,
  approval_limit_amount DECIMAL(15,2),  -- max amount user can approve
  approval_limit_count INT,  -- max number of items user can approve per day
  granted_by UUID NOT NULL REFERENCES auth.users(id),
  granted_at TIMESTAMP DEFAULT now(),
  expires_at TIMESTAMP,
  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, user_id, resource_type, resource_id)
);

-- Permission approval chain: who must approve each level
CREATE TABLE security.approval_chain (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  resource_type TEXT NOT NULL,
  level TEXT NOT NULL CHECK (level IN ('prepare', 'execute', 'approve')),
  required_role TEXT NOT NULL,  -- 'manager', 'director', 'cfo', 'owner'
  min_approval_count INT DEFAULT 1,  -- number of approvers needed
  can_self_approve BOOLEAN DEFAULT false,  -- hard guard: usually false for sensitive
  time_limit_hours INT,  -- approval must happen within N hours
  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, resource_type, level, required_role)
);

-- Permission change audit
CREATE TABLE security.permission_change_audit (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  modified_user_id UUID NOT NULL REFERENCES auth.users(id),
  modified_by UUID NOT NULL REFERENCES auth.users(id),
  resource_type TEXT NOT NULL,
  old_permission_level JSONB,  -- {read: true, prepare: true, execute: false, approve: false}
  new_permission_level JSONB,
  change_reason TEXT,
  created_at TIMESTAMP DEFAULT now()
);

-- Enable RLS
ALTER TABLE security.permission_level ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.approval_chain ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.permission_change_audit ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "permission_level_read_own_tenant" ON security.permission_level FOR SELECT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "permission_level_read_self" ON security.permission_level FOR SELECT
  USING (user_id = auth.uid() OR tenant_id = auth.tenant_id());
CREATE POLICY "permission_level_insert_admin_only" ON security.permission_level FOR INSERT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );
CREATE POLICY "permission_level_update_admin_only" ON security.permission_level FOR UPDATE
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

-- Approval chain
CREATE POLICY "approval_chain_read_own_tenant" ON security.approval_chain FOR SELECT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "approval_chain_write_admin_only" ON security.approval_chain FOR INSERT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role = 'owner'
    )
  );

-- Permission change audit
CREATE POLICY "permission_change_audit_read_own_tenant" ON security.permission_change_audit FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );

-- Seed approval chains for critical operations
INSERT INTO security.approval_chain (tenant_id, resource_type, level, required_role, min_approval_count, can_self_approve, time_limit_hours)
  SELECT
    t.id,
    'payment',
    'execute',
    'owner',
    1,
    false,  -- HARD GUARD: owner cannot self-approve payments
    4
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.approval_chain (tenant_id, resource_type, level, required_role, min_approval_count, can_self_approve, time_limit_hours)
  SELECT
    t.id,
    'payroll',
    'execute',
    'owner',
    1,
    false,  -- HARD GUARD: owner cannot self-approve payroll
    24
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.approval_chain (tenant_id, resource_type, level, required_role, min_approval_count, can_self_approve, time_limit_hours)
  SELECT
    t.id,
    'contract',
    'execute',
    'owner',
    1,
    false,  -- HARD GUARD: owner cannot self-approve contracts
    48
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

-- Revoke public access
REVOKE ALL ON security.permission_level FROM PUBLIC, anon;
REVOKE ALL ON security.approval_chain FROM PUBLIC, anon;
REVOKE ALL ON security.permission_change_audit FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON security.permission_level TO authenticated;
GRANT SELECT ON security.approval_chain TO authenticated;
GRANT SELECT ON security.permission_change_audit TO authenticated;

-- Notify PostgREST
NOTIFY pgrst, 'reload schema';
