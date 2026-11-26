-- Get-ly 11-Role Hierarchy & Permission System
-- Migration: 0150

-- Drop existing if upgrading
DROP TABLE IF EXISTS role_permissions CASCADE;
DROP TABLE IF EXISTS user_roles CASCADE;
DROP TABLE IF EXISTS roles CASCADE;

-- Role hierarchy table
CREATE TABLE roles (
  id BIGSERIAL PRIMARY KEY,
  slug TEXT UNIQUE NOT NULL,
  name TEXT NOT NULL,
  description TEXT,
  role_type TEXT NOT NULL CHECK (role_type IN ('system', 'internal', 'external', 'service')),
  parent_role_id BIGINT REFERENCES roles(id),
  priority INT DEFAULT 0,  -- 0=Super Admin, 100=Service/API, 50=Internal, 60=External
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Permission resources and actions
CREATE TABLE permissions (
  id BIGSERIAL PRIMARY KEY,
  resource TEXT NOT NULL,  -- 'accounting', 'sales', 'inventory', etc.
  action TEXT NOT NULL,    -- 'read', 'write', 'sign', 'approve'
  scope TEXT DEFAULT 'company',  -- 'system', 'company', 'team', 'project', 'self'
  description TEXT,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(resource, action, scope)
);

-- Role-Permission mapping
CREATE TABLE role_permissions (
  id BIGSERIAL PRIMARY KEY,
  role_id BIGINT NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
  permission_id BIGINT NOT NULL REFERENCES permissions(id) ON DELETE CASCADE,
  approval_gate_level INT,  -- $10k, $100k thresholds
  geo_required BOOLEAN DEFAULT false,
  audit_trail_required BOOLEAN DEFAULT false,
  time_limited BOOLEAN DEFAULT false,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE(role_id, permission_id)
);

-- User to Role assignment
CREATE TABLE user_roles (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  company_id BIGINT NOT NULL,
  role_id BIGINT NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
  assigned_by UUID NOT NULL,
  assigned_at TIMESTAMP DEFAULT now(),
  expires_at TIMESTAMP,  -- For Contractors/Temp
  team_id BIGINT,  -- For team-scoped roles
  region_code TEXT,  -- For Field Supervisor (geolocation)
  is_active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE(user_id, company_id, role_id)  -- One role per user per company
);

-- Audit log for role changes and approvals
CREATE TABLE role_audit_log (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES auth.users(id),
  company_id BIGINT NOT NULL,
  action TEXT NOT NULL,  -- 'created', 'approved', 'signed', 'rejected'
  resource_type TEXT NOT NULL,
  resource_id BIGINT,
  old_values JSONB,
  new_values JSONB,
  approval_gate_amount DECIMAL(15,2),
  geo_location GEOMETRY(POINT, 4326),  -- Geolocation coordinates
  device_info JSONB,
  ip_address INET,
  created_at TIMESTAMP DEFAULT now()
);

-- Insert 11 Core Roles
INSERT INTO roles (slug, name, description, role_type, parent_role_id, priority) VALUES
  ('super_admin', 'Super Admin', 'Full platform control, billing, tenant management', 'system', NULL, 0),
  ('company_owner', 'Company Owner', 'P&L owner, budget authority, user management', 'internal', 1, 10),
  ('manager_approver', 'Manager/Approver', 'Operational lead, approval gates', 'internal', 2, 20),
  ('employee', 'Employee', 'Day-to-day work, record creation', 'internal', 3, 30),
  ('compliance_officer', 'Compliance Officer', 'Audit, signed records, photo evidence', 'internal', 2, 25),
  ('field_supervisor', 'Field Supervisor', 'Remote teams, geolocation, timesheets', 'internal', 2, 25),
  ('quality_inspector', 'Quality Inspector', 'Specs, photos, batch approval, sign-off', 'internal', 2, 25),
  ('contractor_temp', 'Contractor/Temp', 'Limited time, specific tasks, no approval', 'internal', 3, 35),
  ('vendor_portal', 'Vendor Portal', 'View orders, shipments, invoices', 'external', NULL, 50),
  ('customer_portal', 'Customer Portal', 'Track orders, pay invoices', 'external', NULL, 50),
  ('external_api', 'External API', 'Integrations, webhooks, headless access', 'service', NULL, 100);

-- Insert core permissions across modules
INSERT INTO permissions (resource, action, scope, description) VALUES
  -- Accounting
  ('accounting', 'read', 'company', 'View GL, AR, AP'),
  ('accounting', 'write', 'company', 'Create/edit transactions'),
  ('accounting', 'reconcile', 'company', 'Reconciliation authority'),
  ('accounting', 'approve', 'company', 'Approve transactions >$10k'),

  -- Sales
  ('sales', 'read', 'company', 'View quotes, orders, invoices'),
  ('sales', 'write', 'company', 'Create/edit sales documents'),
  ('sales', 'approve', 'company', 'Approval authority for orders'),

  -- Inventory
  ('inventory', 'read', 'company', 'View stock, batch records'),
  ('inventory', 'write', 'team', 'Create stock movements'),
  ('inventory', 'sign', 'company', 'Sign batches/quality hold'),

  -- HR
  ('hr', 'read', 'company', 'View employee records'),
  ('hr', 'write', 'team', 'Manage team records'),
  ('hr', 'approve', 'team', 'Approve leave/timesheets'),

  -- Manufacturing
  ('manufacturing', 'read', 'company', 'View BOMs, work orders'),
  ('manufacturing', 'write', 'team', 'Create work orders'),
  ('manufacturing', 'sign', 'company', 'Sign quality records'),

  -- Field Service
  ('field_service', 'read', 'region', 'View field work by region'),
  ('field_service', 'write', 'team', 'Create/edit field work'),
  ('field_service', 'geo_track', 'team', 'Geolocation tracking'),

  -- Compliance
  ('compliance', 'read', 'company', 'Audit log access'),
  ('compliance', 'sign', 'company', 'Certify compliance'),

  -- API
  ('api', 'token', 'self', 'API token generation'),
  ('api', 'webhook', 'self', 'Webhook configuration');

-- Assign permissions to roles: Super Admin (all)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p WHERE r.slug = 'super_admin';

-- Company Owner (all except api/webhook)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p
  WHERE r.slug = 'company_owner' AND p.resource != 'api';

-- Manager/Approver (read + write, can approve)
INSERT INTO role_permissions (role_id, permission_id, approval_gate_level, audit_trail_required)
  SELECT r.id, p.id, 10000, true FROM roles r, permissions p
  WHERE r.slug = 'manager_approver'
    AND p.action IN ('read', 'write', 'approve')
    AND p.resource NOT IN ('api', 'compliance');

-- Employee (read + write own scope)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p
  WHERE r.slug = 'employee'
    AND p.action IN ('read', 'write')
    AND p.scope IN ('company', 'team', 'self')
    AND p.resource NOT IN ('api', 'compliance');

-- Compliance Officer (read-only + sign)
INSERT INTO role_permissions (role_id, permission_id, audit_trail_required)
  SELECT r.id, p.id, true FROM roles r, permissions p
  WHERE r.slug = 'compliance_officer'
    AND (p.action IN ('read', 'sign') OR p.resource = 'compliance');

-- Field Supervisor (read + write field, geo-tracking)
INSERT INTO role_permissions (role_id, permission_id, geo_required)
  SELECT r.id, p.id, true FROM roles r, permissions p
  WHERE r.slug = 'field_supervisor'
    AND p.resource = 'field_service';

-- Quality Inspector (read + write + sign quality)
INSERT INTO role_permissions (role_id, permission_id, audit_trail_required)
  SELECT r.id, p.id, true FROM roles r, permissions p
  WHERE r.slug = 'quality_inspector'
    AND (p.resource = 'manufacturing' OR (p.resource = 'inventory' AND p.action IN ('read', 'write', 'sign')));

-- Contractor/Temp (limited write, time-limited)
INSERT INTO role_permissions (role_id, permission_id, time_limited)
  SELECT r.id, p.id, true FROM roles r, permissions p
  WHERE r.slug = 'contractor_temp'
    AND p.action IN ('read', 'write')
    AND p.scope IN ('project', 'self');

-- Vendor Portal (read-only their orders)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p
  WHERE r.slug = 'vendor_portal'
    AND p.action = 'read'
    AND p.resource IN ('sales', 'accounting');

-- Customer Portal (read-only their orders)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p
  WHERE r.slug = 'customer_portal'
    AND p.action = 'read'
    AND p.resource IN ('sales', 'accounting');

-- External API (limited scope)
INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id FROM roles r, permissions p
  WHERE r.slug = 'external_api'
    AND p.resource = 'api';

-- Enable RLS on user_roles
ALTER TABLE user_roles ENABLE ROW LEVEL SECURITY;

-- Policy: Users can only view roles within their company
CREATE POLICY "users_view_own_company_roles" ON user_roles
  FOR SELECT
  USING (company_id IN (SELECT company_id FROM user_roles WHERE user_id = auth.uid()));

-- Policy: Only Super Admin or Company Owner can assign roles
CREATE POLICY "only_owner_assigns_roles" ON user_roles
  FOR INSERT
  WITH CHECK (assigned_by = auth.uid() AND (
    SELECT role_id FROM user_roles WHERE user_id = auth.uid() AND company_id = NEW.company_id
  ) IN (SELECT id FROM roles WHERE slug IN ('super_admin', 'company_owner'))
);

-- Function to get user's effective permissions
CREATE OR REPLACE FUNCTION get_user_permissions(p_user_id UUID, p_company_id BIGINT)
RETURNS TABLE(resource TEXT, action TEXT, scope TEXT, approval_gate_level INT, geo_required BOOLEAN) AS $$
  SELECT DISTINCT p.resource, p.action, p.scope, rp.approval_gate_level, rp.geo_required
  FROM user_roles ur
  JOIN role_permissions rp ON ur.role_id = rp.role_id
  JOIN permissions p ON rp.permission_id = p.id
  WHERE ur.user_id = p_user_id
    AND ur.company_id = p_company_id
    AND ur.is_active = true
    AND (ur.expires_at IS NULL OR ur.expires_at > now());
$$ LANGUAGE SQL STABLE;

-- Function to check if user can perform action
CREATE OR REPLACE FUNCTION can_user_perform(p_user_id UUID, p_company_id BIGINT, p_resource TEXT, p_action TEXT)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(
    SELECT 1 FROM get_user_permissions(p_user_id, p_company_id)
    WHERE resource = p_resource AND action = p_action
  );
$$ LANGUAGE SQL STABLE;

-- Function to auto-revoke expired Contractor roles
CREATE OR REPLACE FUNCTION expire_contractor_access()
RETURNS void AS $$
  UPDATE user_roles
  SET is_active = false, updated_at = now()
  WHERE role_id IN (SELECT id FROM roles WHERE slug = 'contractor_temp')
    AND is_active = true
    AND expires_at IS NOT NULL
    AND expires_at < now();
$$ LANGUAGE SQL;

-- Indexes for performance
CREATE INDEX idx_user_roles_user_company ON user_roles(user_id, company_id);
CREATE INDEX idx_user_roles_company_role ON user_roles(company_id, role_id);
CREATE INDEX idx_role_permissions_role ON role_permissions(role_id);
CREATE INDEX idx_audit_log_user_company ON role_audit_log(user_id, company_id);
CREATE INDEX idx_audit_log_created ON role_audit_log(created_at DESC);

-- Timestamps
ALTER TABLE roles ADD CONSTRAINT update_roles_timestamp BEFORE UPDATE ON roles FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();
ALTER TABLE user_roles ADD CONSTRAINT update_user_roles_timestamp BEFORE UPDATE ON user_roles FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

COMMIT;
