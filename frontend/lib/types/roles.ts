// Get-ly 11-Role Hierarchy Types

export type RoleSlug =
  | 'super_admin'
  | 'company_owner'
  | 'manager_approver'
  | 'employee'
  | 'compliance_officer'
  | 'field_supervisor'
  | 'quality_inspector'
  | 'contractor_temp'
  | 'vendor_portal'
  | 'customer_portal'
  | 'external_api';

export type RoleType = 'system' | 'internal' | 'external' | 'service';

export type ResourceType =
  | 'accounting'
  | 'sales'
  | 'inventory'
  | 'hr'
  | 'manufacturing'
  | 'field_service'
  | 'compliance'
  | 'api';

export type ActionType = 'read' | 'write' | 'sign' | 'approve' | 'geo_track' | 'token' | 'webhook';

export type ScopeType = 'system' | 'company' | 'team' | 'project' | 'region' | 'self';

export interface Role {
  id: number;
  slug: RoleSlug;
  name: string;
  description?: string;
  roleType: RoleType;
  parentRoleId?: number;
  priority: number;
  createdAt: Date;
  updatedAt: Date;
}

export interface Permission {
  id: number;
  resource: ResourceType;
  action: ActionType;
  scope: ScopeType;
  description?: string;
  createdAt: Date;
}

export interface RolePermission {
  id: number;
  roleId: number;
  permissionId: number;
  approvalGateLevel?: number;  // $10k, $100k
  geoRequired: boolean;
  auditTrailRequired: boolean;
  timeLimited: boolean;
  createdAt: Date;
}

export interface UserRole {
  id: number;
  userId: string;
  companyId: number;
  roleId: number;
  assignedBy: string;
  assignedAt: Date;
  expiresAt?: Date;  // For Contractors
  teamId?: number;   // For team-scoped roles
  regionCode?: string;  // For Field Supervisor
  isActive: boolean;
  createdAt: Date;
  updatedAt: Date;

  // Joined data
  role?: Role;
}

export interface RoleAuditLog {
  id: number;
  userId: string;
  companyId: number;
  action: 'created' | 'approved' | 'signed' | 'rejected';
  resourceType: string;
  resourceId?: number;
  oldValues?: Record<string, any>;
  newValues?: Record<string, any>;
  approvalGateAmount?: number;
  geoLocation?: { latitude: number; longitude: number };
  deviceInfo?: Record<string, any>;
  ipAddress?: string;
  createdAt: Date;
}

export interface UserPermissions {
  resource: ResourceType;
  action: ActionType;
  scope: ScopeType;
  approvalGateLevel?: number;
  geoRequired: boolean;
}

// Role hierarchy constants
export const ROLE_HIERARCHY: Record<RoleSlug, RoleSlug | null> = {
  'super_admin': null,
  'company_owner': 'super_admin',
  'manager_approver': 'company_owner',
  'employee': 'manager_approver',
  'compliance_officer': 'company_owner',
  'field_supervisor': 'company_owner',
  'quality_inspector': 'company_owner',
  'contractor_temp': 'manager_approver',
  'vendor_portal': null,
  'customer_portal': null,
  'external_api': null,
};

export const ROLE_PRIORITY: Record<RoleSlug, number> = {
  'super_admin': 0,
  'company_owner': 10,
  'manager_approver': 20,
  'compliance_officer': 25,
  'field_supervisor': 25,
  'quality_inspector': 25,
  'employee': 30,
  'contractor_temp': 35,
  'vendor_portal': 50,
  'customer_portal': 50,
  'external_api': 100,
};

export const ROLE_DISPLAY_NAMES: Record<RoleSlug, string> = {
  'super_admin': 'Super Admin',
  'company_owner': 'Company Owner',
  'manager_approver': 'Manager/Approver',
  'employee': 'Employee',
  'compliance_officer': 'Compliance Officer',
  'field_supervisor': 'Field Supervisor',
  'quality_inspector': 'Quality Inspector',
  'contractor_temp': 'Contractor/Temp',
  'vendor_portal': 'Vendor Portal',
  'customer_portal': 'Customer Portal',
  'external_api': 'External API',
};

// Permission check helper
export const DEFAULT_PERMISSIONS: Record<RoleSlug, Array<[ResourceType, ActionType]>> = {
  'super_admin': [
    ['accounting', 'read'], ['accounting', 'write'], ['accounting', 'approve'],
    ['sales', 'read'], ['sales', 'write'], ['sales', 'approve'],
    ['inventory', 'read'], ['inventory', 'write'], ['inventory', 'sign'],
    ['hr', 'read'], ['hr', 'write'], ['hr', 'approve'],
    ['manufacturing', 'read'], ['manufacturing', 'write'], ['manufacturing', 'sign'],
    ['field_service', 'read'], ['field_service', 'write'], ['field_service', 'geo_track'],
    ['compliance', 'read'], ['compliance', 'sign'],
    ['api', 'token'], ['api', 'webhook'],
  ],
  'company_owner': [
    ['accounting', 'read'], ['accounting', 'write'], ['accounting', 'approve'],
    ['sales', 'read'], ['sales', 'write'], ['sales', 'approve'],
    ['inventory', 'read'], ['inventory', 'write'], ['inventory', 'sign'],
    ['hr', 'read'], ['hr', 'write'], ['hr', 'approve'],
    ['manufacturing', 'read'], ['manufacturing', 'write'], ['manufacturing', 'sign'],
    ['field_service', 'read'], ['field_service', 'write'],
    ['compliance', 'read'], ['compliance', 'sign'],
  ],
  'manager_approver': [
    ['accounting', 'read'], ['accounting', 'write'], ['accounting', 'approve'],
    ['sales', 'read'], ['sales', 'write'], ['sales', 'approve'],
    ['inventory', 'read'], ['inventory', 'write'],
    ['hr', 'read'], ['hr', 'write'], ['hr', 'approve'],
    ['manufacturing', 'read'], ['manufacturing', 'write'],
    ['field_service', 'read'], ['field_service', 'write'],
  ],
  'employee': [
    ['accounting', 'read'], ['accounting', 'write'],
    ['sales', 'read'], ['sales', 'write'],
    ['inventory', 'read'], ['inventory', 'write'],
    ['hr', 'read'], ['hr', 'write'],
    ['manufacturing', 'read'], ['manufacturing', 'write'],
    ['field_service', 'read'], ['field_service', 'write'],
  ],
  'compliance_officer': [
    ['accounting', 'read'], ['sales', 'read'], ['inventory', 'read'],
    ['hr', 'read'], ['manufacturing', 'read'], ['field_service', 'read'],
    ['compliance', 'read'], ['compliance', 'sign'],
  ],
  'field_supervisor': [
    ['field_service', 'read'], ['field_service', 'write'], ['field_service', 'geo_track'],
    ['hr', 'read'], ['hr', 'approve'],
  ],
  'quality_inspector': [
    ['manufacturing', 'read'], ['manufacturing', 'write'], ['manufacturing', 'sign'],
    ['inventory', 'read'], ['inventory', 'sign'],
  ],
  'contractor_temp': [
    ['sales', 'read'], ['sales', 'write'],
    ['field_service', 'read'], ['field_service', 'write'],
    ['hr', 'read'],
  ],
  'vendor_portal': [
    ['sales', 'read'], ['accounting', 'read'],
  ],
  'customer_portal': [
    ['sales', 'read'], ['accounting', 'read'],
  ],
  'external_api': [
    ['api', 'token'], ['api', 'webhook'],
  ],
};
