import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills } from '@/components/AccountingKit';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

// Permission levels: read, prepare, execute and approve, per person and per kind of record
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

type LevelFilter = 'all' | 'approve' | 'execute' | 'prepare' | 'read';
type LevelKey = Exclude<LevelFilter, 'all'>;

const hasLevel = (p: PermissionLevel, key: LevelKey) =>
  ({ approve: p.approve_permission, execute: p.execute_permission, prepare: p.prepare_permission, read: p.read_permission })[key];

const SHOWN = 50;
const shortId = (id: string) => `${id.substring(0, 8)}…`;
const words = (value: string) => value.replace(/_/g, ' ');

const LEVELS = [
  { name: 'Read', line: 'View records. Nothing can be changed. Every view is logged.' },
  { name: 'Prepare', line: 'Create drafts and send them for approval. Nothing is committed yet.' },
  { name: 'Execute', line: 'Finalise changes. Goes through an approval chain where one is set.' },
  { name: 'Approve', line: 'Sign off on other people’s changes, within amount and count limits.' }
];

const CRITICAL = [
  ['Payment execution', 'needs a separate manager or owner to approve'],
  ['Payroll release', 'needs a separate owner to approve, within 24 hours'],
  ['Tax filing', 'needs the compliance officer and the owner'],
  ['Contract signature', 'needs the owner, within 48 hours'],
  ['Permission escalation', 'needs the owner and a compliance review']
];

function PermissionsApp() {
  const [permissions, setPermissions] = useState<PermissionLevel[] | null>(null);
  const [chains, setChains] = useState<ApprovalChain[] | null>(null);
  const [failed, setFailed] = useState('');
  const [selectedUser, setSelectedUser] = useState<string | null>(null);
  const [level, setLevel] = useState<LevelFilter>('all');
  const [search, setSearch] = useState('');

  // Owners and admins see every grant; everyone else sees their own.
  const load = async () => {
    const data = await rpc<{ permissions: PermissionLevel[]; chains: ApprovalChain[] }>('grc', 'zt_permissions');
    setPermissions(data.permissions || []);
    setChains(data.chains || []);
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

  const active = permissions.filter((p) => p.is_active);
  const userList = [...new Set(permissions.map((p) => p.user_id))];
  const term = search.trim().toLowerCase();
  const byUser = selectedUser ? active.filter((p) => p.user_id === selectedUser) : active;
  const levelCount = (key: LevelKey) => byUser.filter((p) => hasLevel(p, key)).length;
  const filteredPerms = byUser
    .filter((p) => level === 'all' || hasLevel(p, level))
    .filter((p) => !term || p.resource_type.toLowerCase().includes(term) || p.user_id.toLowerCase().includes(term));
  const selfApprove = chains.filter((c) => c.can_self_approve).length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Permissions</h1>
          <p className="muted">Who can read, prepare, execute and approve each kind of record. Critical work always needs a second person to approve.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Active grants</div><div className="stat-value">{active.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">People with grants</div><div className="stat-value">{userList.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Can approve</div><div className="stat-value">{active.filter((p) => p.approve_permission).length.toLocaleString()}</div></div>
        <div className="card">
          <div className="stat-label">Chains allowing self-approval</div>
          <div className={`stat-value ${selfApprove ? a.no : ''}`}>{selfApprove.toLocaleString()}</div>
        </div>
      </div>

      <section className="card stack">
        <h2>Permissions by person</h2>
        <div className={a.row}>
          <label>
            Person
            <select value={selectedUser ?? ''} onChange={(e) => setSelectedUser(e.target.value || null)}>
              <option value="">Everyone ({userList.length.toLocaleString()})</option>
              {userList.map((user) => <option key={user} value={user}>{shortId(user)}</option>)}
            </select>
          </label>
          <label>
            Search
            <input type="search" aria-label="Search permissions by record type or user" placeholder="Record type or user ID" value={search} onChange={(e) => setSearch(e.target.value)} />
          </label>
        </div>
        <FilterPills<LevelFilter>
          label="Filter by level"
          value={level}
          onChange={setLevel}
          options={[
            { id: 'all', label: 'All', count: byUser.length },
            { id: 'approve', label: 'Approve', count: levelCount('approve') },
            { id: 'execute', label: 'Execute', count: levelCount('execute') },
            { id: 'prepare', label: 'Prepare', count: levelCount('prepare') },
            { id: 'read', label: 'Read', count: levelCount('read') }
          ]}
        />
        {filteredPerms.length === 0 ? (
          active.length === 0
            ? <EmptyState compact icon="team" title="No permissions granted yet" line="Grants appear here once someone is given read, prepare, execute or approve rights." />
            : <EmptyState compact icon="search" title="No matching permissions" line="Try another person, level or search." />
        ) : (
          <PermissionTable rows={filteredPerms} />
        )}
      </section>

      <ChainSection chains={chains} />

      <section className="stack">
        <h2>What each level allows</h2>
        <div className="stats">
          {LEVELS.map((item) => (
            <div key={item.name} className="card">
              <div className="stat-label">{item.name}</div>
              <p className="small">{item.line}</p>
            </div>
          ))}
        </div>
      </section>

      <section className="card">
        <h2>Critical work that always needs approval</h2>
        <ul>
          {CRITICAL.map(([name, rule]) => <li key={name}><strong>{name}</strong> {rule}</li>)}
        </ul>
      </section>
    </div>
  );
}

function Mark({ has, label }: { has: boolean; label: string }) {
  return <span className={has ? a.yes : a.no} aria-label={`${label}: ${has ? 'yes' : 'no'}`}>{has ? '✓' : '✗'}</span>;
}

function PermissionTable({ rows }: { rows: PermissionLevel[] }) {
  return (
    <>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>User</th>
              <th>Record type</th>
              <th>Read</th>
              <th>Prepare</th>
              <th>Execute</th>
              <th>Approve</th>
              <th className="num">Approval limit</th>
              <th>Expires</th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, SHOWN).map((perm) => (
              <tr key={perm.id}>
                <td><code title={perm.user_id}>{shortId(perm.user_id)}</code></td>
                <td><strong>{words(perm.resource_type)}</strong></td>
                <td><Mark has={perm.read_permission} label="Read" /></td>
                <td><Mark has={perm.prepare_permission} label="Prepare" /></td>
                <td><Mark has={perm.execute_permission} label="Execute" /></td>
                <td><Mark has={perm.approve_permission} label="Approve" /></td>
                <td className="num">
                  {perm.approve_permission && perm.approval_limit_amount ? (
                    <>
                      {money(perm.approval_limit_amount)}
                      {perm.approval_limit_count ? ` / ${perm.approval_limit_count.toLocaleString()} items` : ''}
                    </>
                  ) : (
                    <span className="muted">-</span>
                  )}
                </td>
                <td className="small">{perm.expires_at ? formatDate(perm.expires_at) : 'Never'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > SHOWN && <p className="muted small">Showing the first {SHOWN} of {rows.length.toLocaleString()}. Search or pick a person to narrow the list.</p>}
    </>
  );
}

function ChainSection({ chains }: { chains: ApprovalChain[] }) {
  return (
    <section className="card stack">
      <h2>Approval chains</h2>
      <p className="muted small">Payments, payroll, tax filing and contracts always need a different person to approve. Nobody can approve their own work there.</p>
      {chains.length === 0 ? (
        <EmptyState compact icon="governance" title="No approval chains yet" line="Install the starter rules on the Zero-trust policies page to add chains for payments, payroll and contracts." action={{ label: 'Open policies', href: '/dashboard/security/zero-trust-policies' }} />
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Record type</th>
                <th>Level</th>
                <th>Required role</th>
                <th className="num">Approvers needed</th>
                <th>Self-approval</th>
                <th className="num">Time limit</th>
              </tr>
            </thead>
            <tbody>
              {chains.map((chain) => (
                <tr key={chain.id}>
                  <td><strong>{words(chain.resource_type)}</strong></td>
                  <td>{chain.level.charAt(0).toUpperCase() + chain.level.slice(1)}</td>
                  <td>{words(chain.required_role)}</td>
                  <td className="num">{chain.min_approval_count.toLocaleString()}</td>
                  <td>
                    <span className={`badge ${chain.can_self_approve ? 'pending' : 'active'}`}>
                      {chain.can_self_approve ? 'Allowed' : 'Not allowed'}
                    </span>
                  </td>
                  <td className="num">{chain.time_limit_hours.toLocaleString()} hours</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
