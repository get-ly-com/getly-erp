import { useState, useEffect } from 'react';
import { formatDate } from '@/lib/api';
import { rpc, currentTenantId } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Modal from '@/components/Modal';
import s from '@/styles/setup.module.css';
import { ROLE_DISPLAY_NAMES, type RoleSlug } from '@/lib/types/roles';

interface UserWithRole {
  id: number;
  user_id: string;
  company_id: number;
  role_id: number;
  assigned_by: string;
  assigned_at: string;
  expires_at?: string;
  team_id?: number;
  region_code?: string;
  is_active: boolean;
  created_at: string;
  updated_at: string;
  user_email?: string;
  user_name?: string;
  role?: {
    id: number;
    slug: RoleSlug;
    name: string;
    role_type: string;
    priority: number;
  };
}

export default function RolesPage() {
  const [users, setUsers] = useState<UserWithRole[] | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<UserWithRole | null>(null);
  const [auditLog, setAuditLog] = useState<any[] | null>(null);
  const [showAudit, setShowAudit] = useState(false);

  const load = async () => {
    setLoading(true);
    try {
      const companyId = await currentTenantId();
      console.log('Loading roles for company:', companyId, 'type:', typeof companyId);
      if (!companyId) {
        throw new Error('Company ID not found - user may not be signed in to a company');
      }
      const list = await rpc<UserWithRole[]>('setup', 'list_user_roles', { p_company_id: Number(companyId) }, false);
      console.log('Roles loaded:', list);
      setUsers(list);
      setError('');
    } catch (err: any) {
      console.error('Error loading roles:', err);
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const loadAuditLog = async () => {
    try {
      const companyId = await currentTenantId();
      if (!companyId) {
        toast.error('Company ID not found');
        return;
      }
      const log = await rpc<any[]>('setup', 'get_role_audit_log', { p_company_id: Number(companyId), p_limit: 100 }, false);
      setAuditLog(log);
    } catch (err: any) {
      toast.error('Failed to load audit log');
    }
  };

  useEffect(() => {
    load();
  }, []);

  const assignRole = async (userId: string, roleSlug: RoleSlug, teamId?: number, regionCode?: string, expiresAt?: string) => {
    try {
      const companyId = await currentTenantId();
      if (!companyId) {
        toast.error('Company ID not found');
        return;
      }
      await rpc('setup', 'assign_user_role', {
        p_user_id: userId,
        p_company_id: Number(companyId),
        p_role_slug: roleSlug,
        p_team_id: teamId,
        p_region_code: regionCode,
        p_expires_at: expiresAt,
      }, false);
      toast.success(`Role assigned: ${ROLE_DISPLAY_NAMES[roleSlug]}`);
      await load();
      setEditing(null);
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  const removeRole = async (userRoleId: number) => {
    if (!confirm('Remove this role assignment?')) return;
    try {
      const companyId = await currentTenantId();
      if (!companyId) {
        toast.error('Company ID not found');
        return;
      }
      await rpc('setup', 'revoke_user_role', {
        p_user_role_id: userRoleId,
        p_company_id: Number(companyId),
      }, false);
      toast.success('Role removed');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <div className="stack">

      <div className={s.head}>
        <div>
          <h1>Role Management</h1>
          <p>Assign roles and permissions to team members</p>
        </div>
        <button className="primary" onClick={() => setEditing({} as any)}>
          Assign Role
        </button>
      </div>

      {error && <ErrorNotice title="Failed to load users" message={error} onRetry={load} />}

      {!users || loading ? (
        <SkeletonTable rows={5} columns={5} />
      ) : users.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="people"
            title="No team members yet"
            line="Invite users to your company first"
            action={{ label: 'Manage Users', onClick: () => {} }}
          />
        </div>
      ) : (
        <>
          <div className="card table-wrap">
            <table>
              <thead>
                <tr>
                  <th>User</th>
                  <th>Role</th>
                  <th>Team</th>
                  <th>Region</th>
                  <th>Expires</th>
                  <th>Assigned</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {users.map((u) => (
                  <tr key={u.id}>
                    <td>
                      <strong>{u.user_email}</strong>
                      {u.user_name && <div className="small muted">{u.user_name}</div>}
                    </td>
                    <td>{u.role?.name || '—'}</td>
                    <td>{u.team_id ? `Team ${u.team_id}` : '—'}</td>
                    <td>{u.region_code || '—'}</td>
                    <td>
                      {u.expires_at ? (
                        <>
                          <span className={new Date(u.expires_at) < new Date() ? 'danger' : ''}>
                            {formatDate(u.expires_at)}
                          </span>
                          {new Date(u.expires_at) < new Date() && <span className="badge danger">Expired</span>}
                        </>
                      ) : (
                        '—'
                      )}
                    </td>
                    <td className="small">{formatDate(u.assigned_at)}</td>
                    <td>
                      <button className="link" onClick={() => setEditing(u)}>
                        Edit
                      </button>
                      <button
                        className="link danger"
                        onClick={() => removeRole(u.id)}
                        style={{ marginLeft: 8 }}
                      >
                        Remove
                      </button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="card">
            <button className="link" onClick={() => { loadAuditLog(); setShowAudit(true); }}>
              View Audit Log
            </button>
          </div>
        </>
      )}

      {editing && (
        <RoleAssignmentModal
          user={editing}
          onAssign={assignRole}
          onClose={() => setEditing(null)}
        />
      )}

      {showAudit && auditLog && (
        <AuditLogModal log={auditLog} onClose={() => setShowAudit(false)} />
      )}
    </div>
  );
}

interface RoleAssignmentModalProps {
  user: UserWithRole;
  onAssign: (userId: string, role: RoleSlug, teamId?: number, region?: string, expires?: string) => Promise<void>;
  onClose: () => void;
}

function RoleAssignmentModal({ user, onAssign, onClose }: RoleAssignmentModalProps) {
  const [role, setRole] = useState<RoleSlug>(user.role?.slug || 'employee');
  const [teamId, setTeamId] = useState<number | undefined>(user.team_id);
  const [region, setRegion] = useState(user.region_code || '');
  const [expiryType, setExpiryType] = useState<'none' | 'days' | 'date'>(user.expires_at ? 'date' : 'none');
  const [expiryDays, setExpiryDays] = useState(30);
  const [expiryDate, setExpiryDate] = useState(user.expires_at || '');
  const [loading, setLoading] = useState(false);

  const handleAssign = async () => {
    setLoading(true);
    try {
      let expiresAt: string | undefined;
      if (expiryType === 'days') {
        const d = new Date();
        d.setDate(d.getDate() + expiryDays);
        expiresAt = d.toISOString();
      } else if (expiryType === 'date' && expiryDate) {
        expiresAt = expiryDate;
      }

      await onAssign(
        user.user_id,
        role,
        role === 'field_supervisor' ? (teamId || undefined) : undefined,
        role === 'field_supervisor' ? region : undefined,
        expiresAt
      );
    } finally {
      setLoading(false);
    }
  };

  const availableRoles: RoleSlug[] = [
    'employee',
    'manager_approver',
    'compliance_officer',
    'field_supervisor',
    'quality_inspector',
    'contractor_temp',
  ];

  return (
    <Modal title={`Assign Role${user.user_email ? ` - ${user.user_email}` : ''}`} onClose={onClose}>
      <form
        className="stack"
        onSubmit={(e) => {
          e.preventDefault();
          handleAssign();
        }}
      >
        <label className="field">
          Role
          <select value={role} onChange={(e) => setRole(e.target.value as RoleSlug)} required>
            <option value="">Select a role</option>
            {availableRoles.map((r) => (
              <option key={r} value={r}>
                {ROLE_DISPLAY_NAMES[r]}
              </option>
            ))}
          </select>
          <span className="helper">{getRoleDescription(role)}</span>
        </label>

        {role === 'field_supervisor' && (
          <>
            <label className="field">
              Team ID
              <input
                type="number"
                value={teamId || ''}
                onChange={(e) => setTeamId(e.target.value ? parseInt(e.target.value) : undefined)}
                placeholder="e.g. 1, 2, 3"
              />
              <span className="helper">Team this supervisor manages</span>
            </label>

            <label className="field">
              Region Code
              <input
                type="text"
                value={region}
                onChange={(e) => setRegion(e.target.value)}
                placeholder="e.g. WEST, NORTH"
              />
              <span className="helper">Geographic region for geolocation verification</span>
            </label>
          </>
        )}

        {role === 'contractor_temp' && (
          <>
            <label className="field">
              Access Duration
              <select value={expiryType} onChange={(e) => setExpiryType(e.target.value as any)}>
                <option value="none">No expiry</option>
                <option value="days">Days from now</option>
                <option value="date">Specific date</option>
              </select>
            </label>

            {expiryType === 'days' && (
              <label className="field">
                Days
                <input
                  type="number"
                  value={expiryDays}
                  onChange={(e) => setExpiryDays(parseInt(e.target.value) || 30)}
                  min="1"
                  max="365"
                />
              </label>
            )}

            {expiryType === 'date' && (
              <label className="field">
                Expiry Date
                <input
                  type="date"
                  value={expiryDate}
                  onChange={(e) => setExpiryDate(e.target.value)}
                  defaultValue={user.expires_at ? user.expires_at.split('T')[0] : ''}
                />
              </label>
            )}
          </>
        )}

        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button type="submit" className="primary" disabled={loading}>
            {loading ? 'Assigning...' : 'Assign Role'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

interface AuditLogModalProps {
  log: any[];
  onClose: () => void;
}

function AuditLogModal({ log, onClose }: AuditLogModalProps) {
  return (
    <Modal title="Role Audit Log" onClose={onClose}>
      <div className="table-wrap" style={{ maxHeight: '70vh', overflowY: 'auto' }}>
        <table>
          <thead>
            <tr>
              <th>Date</th>
              <th>User</th>
              <th>Action</th>
              <th>Resource</th>
              <th>Amount</th>
              <th>Details</th>
            </tr>
          </thead>
          <tbody>
            {log.map((entry, i) => (
              <tr key={i}>
                <td className="small">{formatDate(entry.created_at)}</td>
                <td className="small">{entry.user_id}</td>
                <td>
                  <span
                    className={`badge ${
                      entry.action === 'approved' || entry.action === 'signed'
                        ? 'success'
                        : entry.action === 'rejected'
                          ? 'danger'
                          : ''
                    }`}
                  >
                    {entry.action}
                  </span>
                </td>
                <td className="small">{entry.resource_type}</td>
                <td className="small">
                  {entry.approval_gate_amount ? `$${entry.approval_gate_amount.toLocaleString()}` : '—'}
                </td>
                <td className="small muted">
                  {entry.ip_address && `IP: ${entry.ip_address}`}
                  {entry.device_info && ` | Device: ${entry.device_info.type}`}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Modal>
  );
}

function getRoleDescription(role: RoleSlug): string {
  const descriptions: Record<RoleSlug, string> = {
    employee: 'Day-to-day work, record creation and viewing',
    manager_approver: 'Operational lead, can approve transactions up to $10k',
    compliance_officer: 'View-only audit access, can certify records',
    field_supervisor: 'Manage field teams with geolocation tracking',
    quality_inspector: 'Approve batches, sign quality records',
    contractor_temp: 'Limited time access to specific projects',
    super_admin: 'Full platform control',
    company_owner: 'P&L owner, budget authority',
    vendor_portal: 'External vendor access',
    customer_portal: 'External customer access',
    external_api: 'API integrations',
  };
  return descriptions[role] || '';
}
