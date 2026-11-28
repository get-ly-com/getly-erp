-- Migration 1661: Attribute-Based Access Control (ABAC) Policies
-- Zero-Trust Security: Every request evaluated; no "trust authenticated user"
-- Policies use attributes: user role, resource sensitivity, time, location, action type

CREATE SCHEMA IF NOT EXISTS security;

-- ABAC Policy Engine: Conditions and decisions
CREATE TABLE security.abac_policy (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_name TEXT NOT NULL,
  description TEXT,
  condition_expr TEXT NOT NULL,  -- if-condition JSON: {"user.role": "accountant", "resource.sensitivity": "high"}
  action TEXT NOT NULL CHECK (action IN ('allow', 'deny', 'alert')),
  priority INT DEFAULT 50,  -- 0=highest, 100=lowest
  is_active BOOLEAN DEFAULT true,
  created_by UUID NOT NULL REFERENCES auth.users(id),
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(tenant_id, policy_name)
);

-- ABAC Request Log: Audit all access decisions
CREATE TABLE security.abac_request_log (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  resource_type TEXT NOT NULL,  -- 'invoice', 'payment', 'payroll', 'contract'
  resource_id BIGINT,
  action TEXT NOT NULL,  -- 'read', 'write', 'export', 'delete'
  request_attributes JSONB NOT NULL,  -- {user: {role, department, location}, resource: {sensitivity, amount}, time: {hour, day}, ip, device}
  evaluated_policies JSONB NOT NULL,  -- [{policy_id, condition_match, action}]
  final_decision TEXT NOT NULL CHECK (final_decision IN ('allow', 'deny', 'alert')),
  denial_reason TEXT,  -- why denied
  ip_address INET,
  user_location TEXT,
  user_device_fingerprint TEXT,
  created_at TIMESTAMP DEFAULT now()
);

-- Enable RLS
ALTER TABLE security.abac_policy ENABLE ROW LEVEL SECURITY;
ALTER TABLE security.abac_request_log ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "abac_policy_read_own_tenant" ON security.abac_policy FOR SELECT
  USING (tenant_id = auth.tenant_id());
CREATE POLICY "abac_policy_write_admin_only" ON security.abac_policy FOR INSERT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );
CREATE POLICY "abac_policy_update_admin_only" ON security.abac_policy FOR UPDATE
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin')
    )
  );

-- Request log is append-only for all authenticated
CREATE POLICY "abac_request_log_read_own_tenant" ON security.abac_request_log FOR SELECT
  USING (
    tenant_id = auth.tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = tenant_id
        AND tm.user_id = auth.uid()
        AND tm.role IN ('owner', 'admin', 'compliance_officer')
    )
  );
CREATE POLICY "abac_request_log_insert_own_tenant" ON security.abac_request_log FOR INSERT
  USING (tenant_id = auth.tenant_id());

-- Seed sample ABAC policies for Northwind-like scenario
INSERT INTO security.abac_policy (tenant_id, policy_name, description, condition_expr, action, priority, created_by)
  SELECT
    t.id,
    'deny_after_hours_high_sensitivity',
    'Block access to high-sensitivity resources outside business hours',
    '{"user.role":"accountant","resource.sensitivity":"high","time.hour":">18 OR <6"}',
    'deny',
    10,
    auth.uid()
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.abac_policy (tenant_id, policy_name, description, condition_expr, action, priority, created_by)
  SELECT
    t.id,
    'alert_bulk_export_high_volume',
    'Alert on bulk exports >5000 rows in 1 minute',
    '{"action":"export","data_volume":">5000","time_window":"1 minute"}',
    'alert',
    20,
    auth.uid()
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

INSERT INTO security.abac_policy (tenant_id, policy_name, description, condition_expr, action, priority, created_by)
  SELECT
    t.id,
    'deny_read_customer_pii_without_approval',
    'Deny read of customer data with PII for non-approval roles',
    '{"resource.contains_pii":true,"resource.data_type":"customer","user.role":"viewer"}',
    'deny',
    15,
    auth.uid()
  FROM public.tenants t
  WHERE t.slug = 'northwind'
  ON CONFLICT DO NOTHING;

-- Revoke public access
REVOKE ALL ON security.abac_policy FROM PUBLIC, anon;
REVOKE ALL ON security.abac_request_log FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON security.abac_policy TO authenticated;
GRANT SELECT, INSERT ON security.abac_request_log TO authenticated;

-- Notify PostgREST to reload schema
NOTIFY pgrst, 'reload schema';
