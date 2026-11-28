import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';

// Permission Levels: READ|PREPARE|EXECUTE|APPROVE fine-grained control
export default function Permissions() {
  return <AppShell><PermissionsApp /></AppShell>;
}

type PermissionLevel = {
  id: number;
  user_id: string;
  resource_type: string;
  read_permission: boolean;
  prepare_permission: boolean;
  execute_permission: boolean;
  approve_permission: boolean;
  approval_requires_separate_user: boolean;
  approval_requires_mfa: boolean;
  approval_limit_amount: number;
  approval_limit_count: number;
  granted_at: string;
  expires_at?: string;
  is_active: boolean;
};

type ApprovalChain = {
  id: number;
  resource_type: string;
  level: string;
  required_role: string;
  min_approval_count: number;
  can_self_approve: boolean;
  time_limit_hours: number;
};

function PermissionsApp() {
  const [permissions, setPermissions] = useState<PermissionLevel[] | null>(null);
  const [chains, setChains] = useState<ApprovalChain[] | null>(null);
  const [failed, setFailed] = useState('');
  const [selectedUser, setSelectedUser] = useState<string | null>(null);

  const load = async () => {
    const [permResult, chainResult] = await Promise.all([
      getSupabase()
        .from('security.permission_level')
        .select('*')
        .order('resource_type'),
      getSupabase()
        .from('security.approval_chain')
        .select('*')
    ]);

    if (permResult.error) throw permResult.error;
    if (chainResult.error) throw chainResult.error;

    setPermissions(permResult.data || []);
    setChains(chainResult.data || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Permission data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && (!permissions || !chains)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Permissions</h1></div></div>
        <ErrorNotice title="Permission data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!permissions || !chains) {
    return <div className="stack" role="status" aria-label="Loading permissions"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const userList = [...new Set(permissions.map(p => p.user_id))];
  const filteredPerms = selectedUser
    ? permissions.filter(p => p.user_id === selectedUser && p.is_active)
    : permissions.filter(p => p.is_active);

  const permissionIcon = (has: boolean) => has ? '✓' : '✗';

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Permission Levels</h1>
          <p className="muted">Fine-grained 4-level permissions: READ, PREPARE, EXECUTE, APPROVE. Self-approval forbidden on critical operations.</p>
        </div>
        <span className="badge approved">{permissions.length} active permissions</span>
      </div>

      {/* Permission Matrix by User */}
      <div>
        <h2>Permissions by User</h2>
        <div style={{ marginBottom: '1rem', display: 'flex', gap: '0.5rem', flexWrap: 'wrap' }}>
          <button
            onClick={() => setSelectedUser(null)}
            style={{ background: selectedUser === null ? '#007bff' : '', color: selectedUser === null ? 'white' : '' }}
          >
            All Users ({userList.length})
          </button>
          {userList.slice(0, 10).map((user) => (
            <button
              key={user}
              onClick={() => setSelectedUser(user)}
              style={{ background: selectedUser === user ? '#007bff' : '', color: selectedUser === user ? 'white' : '' }}
            >
              {user.substring(0, 8)}...
            </button>
          ))}
        </div>

        <table>
          <thead>
            <tr>
              <th>User</th>
              <th>Resource Type</th>
              <th style={{ textAlign: 'center' }}>Read</th>
              <th style={{ textAlign: 'center' }}>Prepare</th>
              <th style={{ textAlign: 'center' }}>Execute</th>
              <th style={{ textAlign: 'center' }}>Approve</th>
              <th>Approve Limit</th>
              <th>Expires</th>
            </tr>
          </thead>
          <tbody>
            {filteredPerms.slice(0, 50).map((perm) => (
              <tr key={perm.id}>
                <td><code style={{ fontSize: '0.85em' }}>{perm.user_id.substring(0, 8)}...</code></td>
                <td><strong>{perm.resource_type}</strong></td>
                <td style={{ textAlign: 'center', color: perm.read_permission ? '#28a745' : '#dc3545' }}>{permissionIcon(perm.read_permission)}</td>
                <td style={{ textAlign: 'center', color: perm.prepare_permission ? '#28a745' : '#dc3545' }}>{permissionIcon(perm.prepare_permission)}</td>
                <td style={{ textAlign: 'center', color: perm.execute_permission ? '#28a745' : '#dc3545' }}>{permissionIcon(perm.execute_permission)}</td>
                <td style={{ textAlign: 'center', color: perm.approve_permission ? '#28a745' : '#dc3545' }}>{permissionIcon(perm.approve_permission)}</td>
                <td>
                  {perm.approve_permission && perm.approval_limit_amount ? (
                    <>
                      ${perm.approval_limit_amount.toLocaleString()}
                      {perm.approval_limit_count && ` / ${perm.approval_limit_count} items`}
                    </>
                  ) : (
                    <span className="muted">-</span>
                  )}
                </td>
                <td><small>{perm.expires_at ? new Date(perm.expires_at).toLocaleDateString() : 'Never'}</small></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* Approval Chain Configuration */}
      <div>
        <h2>Approval Chain Configuration</h2>
        <div className="card muted" style={{ marginBottom: '1rem', padding: '1rem' }}>
          <strong>Hard Guards:</strong>
          <ul style={{ marginTop: '0.5rem', fontSize: '0.9em' }}>
            <li>Payments: Require separate approver (self-approval forbidden)</li>
            <li>Payroll: Require separate approver (self-approval forbidden)</li>
            <li>Tax Filing: Require separate approver (self-approval forbidden)</li>
            <li>Contracts: Require separate approver (self-approval forbidden)</li>
          </ul>
        </div>

        <table>
          <thead>
            <tr>
              <th>Resource Type</th>
              <th>Level</th>
              <th>Required Role</th>
              <th>Min Approvers</th>
              <th>Self-Approve</th>
              <th>Time Limit</th>
            </tr>
          </thead>
          <tbody>
            {chains.map((chain) => (
              <tr key={chain.id} style={{ background: chain.can_self_approve ? '' : '#f8f9fa' }}>
                <td><strong>{chain.resource_type}</strong></td>
                <td>{chain.level.toUpperCase()}</td>
                <td>{chain.required_role}</td>
                <td>{chain.min_approval_count}</td>
                <td>
                  <span className={`badge ${chain.can_self_approve ? 'warning' : 'approved'}`}>
                    {chain.can_self_approve ? 'Allowed (risky!)' : 'Forbidden'}
                  </span>
                </td>
                <td>{chain.time_limit_hours} hours</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* Permission Legend */}
      <div>
        <h2>Permission Levels Explained</h2>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))', gap: '1rem' }}>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>READ</h3>
            <p><small>View records. No modifications. Audit logged.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>PREPARE</h3>
            <p><small>Create draft records. Submit for approval. No commit to system.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>EXECUTE</h3>
            <p><small>Finalize changes in the system. Subject to approval chain if required.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>APPROVE</h3>
            <p><small>Authorize others' execute actions. Subject to amount/count limits.</small></p>
          </div>
        </div>
      </div>

      {/* Critical Operations */}
      <div>
        <h2>Critical Operations Requiring Approval</h2>
        <div className="card danger" style={{ padding: '1rem', background: '#ffe6e6' }}>
          <ul>
            <li><strong>Payment Execution:</strong> Requires separate manager/owner approval</li>
            <li><strong>Payroll Release:</strong> Requires separate owner approval, 24h window</li>
            <li><strong>Tax Filing:</strong> Requires compliance officer + owner approval</li>
            <li><strong>Contract Signature:</strong> Requires owner approval, 48h window</li>
            <li><strong>Permission Escalation:</strong> Requires owner + compliance review</li>
          </ul>
        </div>
      </div>
    </div>
  );
}
