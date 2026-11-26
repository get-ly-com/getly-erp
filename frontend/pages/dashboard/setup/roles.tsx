import { useState, useEffect } from 'react';
import Link from 'next/link';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Modal from '@/components/Modal';
import s from '@/styles/setup.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Setup > Roles: give team members Access Brain roles for the open company (tenant).
// Data comes from public.roles_page / roles_page_assign / roles_page_log (migration 610).
// Only owners and admins can open it; only owners can change an owner or give admin roles.

interface Role { id: string; name: string; tier: string; description?: string }
interface MemberRole { id: string; name: string; tier: string; valid_until?: string | null; granted_at: string }
interface Member {
  user_id: string;
  email?: string;
  name?: string;
  base_role: string;
  is_me: boolean;
  joined_at?: string;
  roles: MemberRole[];
}
interface PageData { my_role: string; is_owner: boolean; roles: Role[]; templates: string[]; members: Member[] }

const OWNER_ONLY_TIERS = ['admin', 'super_admin'];

export default function RolesPage() {
  const [data, setData] = useState<PageData | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Member | null>(null);
  const [auditLog, setAuditLog] = useState<any[] | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try {
      setData(await rpc<PageData>('public', 'roles_page'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const loadAuditLog = async () => {
    try {
      setAuditLog(await rpc<any[]>('public', 'roles_page_log', { p_limit: 100 }));
    } catch (err: any) {
      toast.error(err.message || 'Failed to load audit log');
    }
  };

  const change = async (userId: string, roleId: string, until: string | null, remove: boolean) => {
    setBusy(true);
    try {
      await rpc('public', 'roles_page_assign', { p_user: userId, p_role: roleId, p_until: until, p_remove: remove });
      toast.success(remove ? 'Role removed' : 'Role assigned');
      await load();
      return true;
    } catch (err: any) {
      toast.error(err.message);
      return false;
    } finally {
      setBusy(false);
    }
  };

  const installTemplate = async (industry: string) => {
    setBusy(true);
    try {
      const n = await rpc<number>('public', 'access_install_template', { p_industry: industry });
      toast.success(n ? `Added ${n} roles` : 'Those roles are already here');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setBusy(false);
    }
  };

  const canChange = (m: Member) => !!data && (data.is_owner || m.base_role !== 'owner');

  return (
    <div className="stack">
      <div className={s.head}>
        <div>
          <h1>Role Management</h1>
          <p>Give team members roles. Roles and their permissions are set up in <Link href="/dashboard/access">Access</Link>.</p>
        </div>
        {data && data.members.length > 0 && (
          <button onClick={() => { loadAuditLog(); }}>View Audit Log</button>
        )}
      </div>

      {error && <ErrorNotice title="Failed to load roles" message={error} onRetry={load} />}

      {!data && !error ? (
        <SkeletonTable rows={5} columns={4} />
      ) : data && (
        <>
          {data.roles.length === 0 && (
            <div className="card stack">
              <strong>This company has no roles yet</strong>
              <p className="muted">Start from a ready-made set, or build your own in <Link href="/dashboard/access">Access</Link>.</p>
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                {data.templates.map((t) => (
                  <button key={t} disabled={busy} onClick={() => installTemplate(t)}>
                    Add {t} roles
                  </button>
                ))}
              </div>
            </div>
          )}

          {data.members.length === 0 ? (
            <div className="card">
              <EmptyState icon="people" title="No team members yet" line="Invite people from the Team page first"
                action={{ label: 'Open Team', onClick: () => { window.location.href = '/dashboard/team'; } }} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>User</th>
                    <th>Membership</th>
                    <th>Roles</th>
                    <th>Joined</th>
                    <th>Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {data.members.map((m) => (
                    <tr key={m.user_id}>
                      <td>
                        <strong>{m.email || m.user_id}</strong>
                        {m.is_me && <span className="badge" style={{ marginLeft: 6 }}>You</span>}
                        {m.name && <div className="small muted">{m.name}</div>}
                      </td>
                      <td>{m.base_role}</td>
                      <td>
                        {m.roles.length === 0 ? '—' : m.roles.map((r) => {
                          const expired = r.valid_until && new Date(r.valid_until) < new Date();
                          return (
                            <div key={r.id} className="small">
                              {r.name}
                              {r.valid_until && (
                                <span className={expired ? 'danger' : 'muted'}> · until {formatDate(r.valid_until)}</span>
                              )}
                              {expired && <span className="badge danger" style={{ marginLeft: 4 }}>Expired</span>}
                              {canChange(m) && (data.is_owner || !OWNER_ONLY_TIERS.includes(r.tier)) && (
                                <button className="link danger" style={{ marginLeft: 8 }} disabled={busy}
                                  onClick={async () => { if ((await confirmDialog(`Remove ${r.name} from ${m.email || 'this person'}?`))) change(m.user_id, r.id, null, true); }}>
                                  Remove
                                </button>
                              )}
                            </div>
                          );
                        })}
                      </td>
                      <td className="small">{m.joined_at ? formatDate(m.joined_at) : '—'}</td>
                      <td>
                        {canChange(m) && data.roles.length > 0 ? (
                          <button className="link" onClick={() => setEditing(m)}>Assign role</button>
                        ) : <span className="small muted">{m.base_role === 'owner' ? 'Owner only' : '—'}</span>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {editing && data && (
        <RoleAssignmentModal
          member={editing}
          roles={data.roles.filter((r) => data.is_owner || !OWNER_ONLY_TIERS.includes(r.tier))}
          busy={busy}
          onAssign={async (roleId, until) => { if (await change(editing.user_id, roleId, until, false)) setEditing(null); }}
          onClose={() => setEditing(null)}
        />
      )}

      {auditLog && <AuditLogModal log={auditLog} onClose={() => setAuditLog(null)} />}
    </div>
  );
}

interface RoleAssignmentModalProps {
  member: Member;
  roles: Role[];
  busy: boolean;
  onAssign: (roleId: string, until: string | null) => Promise<void>;
  onClose: () => void;
}

function RoleAssignmentModal({ member, roles, busy, onAssign, onClose }: RoleAssignmentModalProps) {
  const [roleId, setRoleId] = useState('');
  const [expiryType, setExpiryType] = useState<'none' | 'days' | 'date'>('none');
  const [expiryDays, setExpiryDays] = useState(30);
  const [expiryDate, setExpiryDate] = useState('');
  const role = roles.find((r) => r.id === roleId);

  const submit = () => {
    let until: string | null = null;
    if (expiryType === 'days') {
      const d = new Date();
      d.setDate(d.getDate() + expiryDays);
      until = d.toISOString();
    } else if (expiryType === 'date' && expiryDate) {
      until = new Date(`${expiryDate}T23:59:59`).toISOString();
    }
    onAssign(roleId, until);
  };

  return (
    <Modal title={`Assign Role${member.email ? ` - ${member.email}` : ''}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); if (roleId) submit(); }}>
        <label className="field">
          Role
          <select value={roleId} onChange={(e) => setRoleId(e.target.value)} required>
            <option value="">Select a role</option>
            {roles.map((r) => (
              <option key={r.id} value={r.id} disabled={member.roles.some((x) => x.id === r.id)}>
                {r.name} ({r.tier}){member.roles.some((x) => x.id === r.id) ? ' - already has it' : ''}
              </option>
            ))}
          </select>
          {role?.description && <span className="helper">{role.description}</span>}
        </label>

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
            <input type="number" value={expiryDays} min="1" max="365"
              onChange={(e) => setExpiryDays(parseInt(e.target.value) || 30)} />
          </label>
        )}

        {expiryType === 'date' && (
          <label className="field">
            Expiry Date
            <input type="date" value={expiryDate} min={new Date().toISOString().split('T')[0]}
              onChange={(e) => setExpiryDate(e.target.value)} required />
          </label>
        )}

        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || !roleId}>
            {busy ? 'Assigning...' : 'Assign Role'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

function AuditLogModal({ log, onClose }: { log: any[]; onClose: () => void }) {
  return (
    <Modal title="Role Audit Log" onClose={onClose}>
      {log.length === 0 ? <p className="muted">No role changes yet.</p> : (
        <div className="table-wrap" style={{ maxHeight: '70vh', overflowY: 'auto' }}>
          <table>
            <thead>
              <tr><th>Date</th><th>By</th><th>Action</th><th>Person</th><th>Role</th><th>Until</th></tr>
            </thead>
            <tbody>
              {log.map((e, i) => (
                <tr key={i}>
                  <td className="small">{formatDate(e.at)}</td>
                  <td className="small">{e.by || '—'}</td>
                  <td><span className={`badge ${e.kind === 'role_removed' ? 'danger' : 'success'}`}>{e.kind === 'role_removed' ? 'removed' : 'assigned'}</span></td>
                  <td className="small">{e.target || '—'}</td>
                  <td className="small">{e.role || '(deleted role)'}</td>
                  <td className="small">{e.until ? formatDate(e.until) : '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Modal>
  );
}
