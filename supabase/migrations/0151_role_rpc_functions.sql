-- RPC Functions for Role Management
-- Migration: 0151

-- List user roles for a company
CREATE OR REPLACE FUNCTION setup.list_user_roles(p_company_id BIGINT)
RETURNS TABLE(
  id BIGINT,
  user_id UUID,
  user_email TEXT,
  user_name TEXT,
  company_id BIGINT,
  role_id BIGINT,
  assigned_by UUID,
  assigned_at TIMESTAMP,
  expires_at TIMESTAMP,
  team_id BIGINT,
  region_code TEXT,
  is_active BOOLEAN,
  created_at TIMESTAMP,
  updated_at TIMESTAMP,
  role JSONB
) AS $$
  SELECT
    ur.id,
    ur.user_id,
    u.email::TEXT,
    (u.user_metadata->>'full_name')::TEXT,
    ur.company_id,
    ur.role_id,
    ur.assigned_by,
    ur.assigned_at,
    ur.expires_at,
    ur.team_id,
    ur.region_code,
    ur.is_active,
    ur.created_at,
    ur.updated_at,
    jsonb_build_object(
      'id', r.id,
      'slug', r.slug,
      'name', r.name,
      'role_type', r.role_type,
      'priority', r.priority
    )
  FROM public.user_roles ur
  LEFT JOIN auth.users u ON ur.user_id = u.id
  LEFT JOIN public.roles r ON ur.role_id = r.id
  WHERE ur.company_id = p_company_id
  ORDER BY ur.assigned_at DESC;
$$ LANGUAGE SQL STABLE;

-- Assign role to user
CREATE OR REPLACE FUNCTION setup.assign_user_role(
  p_user_id UUID,
  p_company_id BIGINT,
  p_role_slug TEXT,
  p_team_id BIGINT DEFAULT NULL,
  p_region_code TEXT DEFAULT NULL,
  p_expires_at TIMESTAMP DEFAULT NULL
)
RETURNS TABLE(
  success BOOLEAN,
  message TEXT,
  user_role_id BIGINT
) AS $$
DECLARE
  v_role_id BIGINT;
  v_user_role_id BIGINT;
  v_current_user_id UUID;
BEGIN
  v_current_user_id := auth.uid();

  -- Check if assigner is Company Owner or Super Admin
  IF NOT EXISTS(
    SELECT 1 FROM public.user_roles ur
    JOIN public.roles r ON ur.role_id = r.id
    WHERE ur.user_id = v_current_user_id
      AND ur.company_id = p_company_id
      AND r.slug IN ('company_owner', 'super_admin')
      AND ur.is_active = true
  ) THEN
    RETURN QUERY SELECT false, 'Only Company Owner can assign roles'::TEXT, 0::BIGINT;
    RETURN;
  END IF;

  -- Get role ID from slug
  SELECT id INTO v_role_id FROM public.roles WHERE slug = p_role_slug;
  IF v_role_id IS NULL THEN
    RETURN QUERY SELECT false, 'Invalid role'::TEXT, 0::BIGINT;
    RETURN;
  END IF;

  -- Remove existing roles for this user in this company
  DELETE FROM public.user_roles
  WHERE user_id = p_user_id AND company_id = p_company_id;

  -- Insert new role
  INSERT INTO public.user_roles (
    user_id, company_id, role_id, assigned_by,
    team_id, region_code, expires_at, is_active
  )
  VALUES (
    p_user_id, p_company_id, v_role_id, v_current_user_id,
    p_team_id, p_region_code, p_expires_at, true
  )
  RETURNING user_roles.id INTO v_user_role_id;

  -- Log to audit trail
  INSERT INTO public.role_audit_log (
    user_id, company_id, action, resource_type, resource_id
  )
  VALUES (v_current_user_id, p_company_id, 'created', 'user_role', v_user_role_id);

  RETURN QUERY SELECT true, 'Role assigned'::TEXT, v_user_role_id;
END;
$$ LANGUAGE PLPGSQL SECURITY DEFINER;

-- Revoke user role
CREATE OR REPLACE FUNCTION setup.revoke_user_role(
  p_user_role_id BIGINT,
  p_company_id BIGINT
)
RETURNS TABLE(
  success BOOLEAN,
  message TEXT
) AS $$
DECLARE
  v_current_user_id UUID;
BEGIN
  v_current_user_id := auth.uid();

  -- Check if revoker is Company Owner or Super Admin
  IF NOT EXISTS(
    SELECT 1 FROM public.user_roles ur
    JOIN public.roles r ON ur.role_id = r.id
    WHERE ur.user_id = v_current_user_id
      AND ur.company_id = p_company_id
      AND r.slug IN ('company_owner', 'super_admin')
      AND ur.is_active = true
  ) THEN
    RETURN QUERY SELECT false, 'Only Company Owner can revoke roles'::TEXT;
    RETURN;
  END IF;

  -- Log to audit trail before deletion
  INSERT INTO public.role_audit_log (
    user_id, company_id, action, resource_type, resource_id
  )
  VALUES (v_current_user_id, p_company_id, 'deleted', 'user_role', p_user_role_id);

  -- Delete the role
  DELETE FROM public.user_roles WHERE id = p_user_role_id AND company_id = p_company_id;

  RETURN QUERY SELECT true, 'Role revoked'::TEXT;
END;
$$ LANGUAGE PLPGSQL SECURITY DEFINER;

-- Get role audit log
CREATE OR REPLACE FUNCTION setup.get_role_audit_log(
  p_company_id BIGINT,
  p_limit INT DEFAULT 100
)
RETURNS TABLE(
  id BIGINT,
  user_id UUID,
  company_id BIGINT,
  action TEXT,
  resource_type TEXT,
  resource_id BIGINT,
  approval_gate_amount DECIMAL,
  device_info JSONB,
  ip_address INET,
  created_at TIMESTAMP
) AS $$
  SELECT
    ral.id,
    ral.user_id,
    ral.company_id,
    ral.action,
    ral.resource_type,
    ral.resource_id,
    ral.approval_gate_amount,
    ral.device_info,
    ral.ip_address,
    ral.created_at
  FROM public.role_audit_log ral
  WHERE ral.company_id = p_company_id
  ORDER BY ral.created_at DESC
  LIMIT p_limit;
$$ LANGUAGE SQL STABLE SECURITY DEFINER;

-- Check if user can perform action
CREATE OR REPLACE FUNCTION setup.can_user_perform(
  p_user_id UUID,
  p_company_id BIGINT,
  p_resource TEXT,
  p_action TEXT
)
RETURNS TABLE(
  can_perform BOOLEAN,
  approval_gate_level INT,
  geo_required BOOLEAN
) AS $$
  SELECT
    true,
    rp.approval_gate_level,
    rp.geo_required
  FROM public.user_roles ur
  JOIN public.role_permissions rp ON ur.role_id = rp.role_id
  JOIN public.permissions p ON rp.permission_id = p.id
  WHERE ur.user_id = p_user_id
    AND ur.company_id = p_company_id
    AND ur.is_active = true
    AND (ur.expires_at IS NULL OR ur.expires_at > now())
    AND p.resource = p_resource
    AND p.action = p_action
  LIMIT 1;
$$ LANGUAGE SQL STABLE SECURITY DEFINER;

-- Approve/sign operation (logs to audit trail)
CREATE OR REPLACE FUNCTION setup.approve_operation(
  p_user_id UUID,
  p_company_id BIGINT,
  p_resource_type TEXT,
  p_resource_id BIGINT,
  p_action TEXT DEFAULT 'approved',
  p_amount DECIMAL DEFAULT NULL,
  p_device_info JSONB DEFAULT NULL
)
RETURNS TABLE(
  success BOOLEAN,
  message TEXT
) AS $$
BEGIN
  -- Insert audit log entry
  INSERT INTO public.role_audit_log (
    user_id, company_id, action, resource_type, resource_id,
    approval_gate_amount, device_info, ip_address
  )
  VALUES (
    p_user_id, p_company_id, p_action, p_resource_type, p_resource_id,
    p_amount, p_device_info, inet_client_addr()
  );

  RETURN QUERY SELECT true, 'Operation logged'::TEXT;
END;
$$ LANGUAGE PLPGSQL SECURITY DEFINER;

COMMIT;
