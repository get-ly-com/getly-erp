import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// Zero-trust policies: view, test and change the attribute rules every request is checked against
export default function ZeroTrustPolicies() {
  return <AppShell><PolicyApp /></AppShell>;
}

type ABACPolicy = {
  id: number;
  policy_name: string;
  description: string;
  conditions: Record<string, unknown>;
  action: 'allow' | 'deny' | 'alert';
  priority: number;
  is_active: boolean;
};

type StatusFilter = 'all' | 'on' | 'off';

// Badge class and plain words for each decision
const DECISION: Record<string, { badge: string; label: string }> = {
  allow: { badge: 'active', label: 'Allow' },
  deny: { badge: 'failed', label: 'Deny' },
  alert: { badge: 'pending', label: 'Alert' }
};
const decision = (value: string) => DECISION[value] || { badge: 'info', label: value };

const HOW_IT_WORKS = [
  ['Who you are', 'your role comes from your company membership, never from the request'],
  ['What is asked for', 'sensitivity, data type, row count and other details sent with the request'],
  ['When and where', 'hour and weekday from the server clock (UTC), plus the caller’s IP address'],
  ['Checking policies', 'active policies run in priority order; every condition in a policy must match'],
  ['Decision', 'the first matching allow or deny stops the check; matching alerts are recorded along the way'],
  ['Record', 'every decision is written to the audit trail']
];

function PolicyApp() {
  const [policies, setPolicies] = useState<ABACPolicy[] | null>(null);
  const [testResult, setTestResult] = useState<any>(null);
  const [testResource, setTestResource] = useState('');
  const [testAction, setTestAction] = useState('read');
  const [testSensitivity, setTestSensitivity] = useState('high');
  const [testRows, setTestRows] = useState('');
  const [newName, setNewName] = useState('');
  const [newConditions, setNewConditions] = useState('{"user.role": "viewer", "resource.sensitivity": "high"}');
  const [newAction, setNewAction] = useState<'allow' | 'deny' | 'alert'>('deny');
  const [newPriority, setNewPriority] = useState('50');
  const [failed, setFailed] = useState('');
  const [status, setStatus] = useState<StatusFilter>('all');
  const [search, setSearch] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    setPolicies(await rpc<ABACPolicy[]>('grc', 'zt_policies'));
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Policies didn\'t load.'));
  };

  useEffect(retry, []);

  const installDefaults = () => once(async () => {
    try {
      const added = await rpc<{ policies_added: number; chains_added: number; rules_added: number }>('grc', 'zt_install_defaults');
      toast.success(`Added ${added.policies_added} policies, ${added.chains_added} approval chains and ${added.rules_added} fraud rules`);
      await load();
    } catch (err: any) {
      toast.error(err.message || 'Starter rules were not added');
    }
  });

  const togglePolicy = async (policy: ABACPolicy) => {
    const ok = await confirmDialog(
      policy.is_active ? `Switch off “${policy.policy_name}”?` : `Switch on “${policy.policy_name}”?`,
      policy.is_active
        ? { detail: 'Requests will no longer be checked against this policy until you switch it back on.', confirmLabel: 'Switch off', danger: true }
        : { detail: 'Every new request will be checked against this policy straight away.', confirmLabel: 'Switch on', danger: false }
    );
    if (!ok) return;
    once(async () => {
      try {
        await rpc('grc', 'zt_save_policy', {
          p_id: policy.id,
          p_name: policy.policy_name,
          p_description: policy.description,
          p_conditions: policy.conditions,
          p_action: policy.action,
          p_priority: policy.priority,
          p_active: !policy.is_active
        });
        toast.success(policy.is_active ? 'Policy switched off' : 'Policy switched on', { detail: policy.policy_name });
        await load();
      } catch (err: any) {
        toast.error(err.message || 'Policy was not changed');
      }
    });
  };

  const addPolicy = (event: FormEvent) => {
    event.preventDefault();
    let conditions: unknown;
    try {
      conditions = JSON.parse(newConditions);
    } catch {
      toast.error('Conditions must be valid JSON, for example {"user.role": "viewer"}');
      return;
    }
    once(async () => {
      try {
        await rpc('grc', 'zt_save_policy', {
          p_name: newName,
          p_conditions: conditions,
          p_action: newAction,
          p_priority: Number(newPriority) || 50
        });
        toast.success('Policy saved');
        setNewName('');
        await load();
      } catch (err: any) {
        toast.error(err.message || 'Policy was not saved');
      }
    });
  };

  // Your real role and the server's clock (UTC) are used; nothing here can change them.
  const testPolicy = (event: FormEvent) => {
    event.preventDefault();
    once(async () => {
      try {
        const resource: Record<string, unknown> = { sensitivity: testSensitivity };
        if (testRows) resource.row_count = Number(testRows);
        const data = await rpc('grc', 'zt_evaluate', {
          p_resource_type: testResource,
          p_action: testAction,
          p_attributes: { resource }
        });
        setTestResult(data);
        toast.success('Policy test completed');
      } catch (err: any) {
        toast.error(err.message || 'Policy test failed');
      }
    });
  };

  if (failed && !policies) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Zero-trust policies</h1></div></div>
        <ErrorNotice title="Policies didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!policies) {
    return <div className="stack" role="status" aria-label="Loading policies"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const activeCount = policies.filter((p) => p.is_active).length;
  const term = search.trim().toLowerCase();
  const shown = policies
    .filter((p) => status === 'all' || (status === 'on' ? p.is_active : !p.is_active))
    .filter((p) => !term || `${p.policy_name} ${p.description || ''} ${JSON.stringify(p.conditions)}`.toLowerCase().includes(term));

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Zero-trust policies</h1>
          <p className="muted">Every request is checked against these rules about the person, the record and the time. Nothing is trusted by default.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Policies on</div><div className="stat-value">{activeCount.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Policies off</div><div className="stat-value">{(policies.length - activeCount).toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Deny rules on</div><div className="stat-value">{policies.filter((p) => p.is_active && p.action === 'deny').length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Alert rules on</div><div className="stat-value">{policies.filter((p) => p.is_active && p.action === 'alert').length.toLocaleString()}</div></div>
      </div>

      <section className="card stack">
        <h2>Policies</h2>
        {policies.length === 0 ? (
          <EmptyState
            icon="governance"
            title="No policies yet"
            line="The owner can install starter rules: three policies, approval chains for payments, payroll and contracts, and four fraud rules."
            action={{ label: busy ? 'Installing…' : 'Install starter rules', onClick: installDefaults }}
          />
        ) : (
          <>
            <div className={a.row}>
              <label>
                Search
                <input type="search" aria-label="Search policies" placeholder="Name, description or condition" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
            </div>
            <FilterPills<StatusFilter>
              label="Filter by status"
              value={status}
              onChange={setStatus}
              options={[
                { id: 'all', label: 'All', count: policies.length },
                { id: 'on', label: 'On', count: activeCount },
                { id: 'off', label: 'Off', count: policies.length - activeCount }
              ]}
            />
            {shown.length === 0
              ? <EmptyState compact icon="search" title="No matching policies" line="Try another search or status." />
              : <PolicyTable rows={shown} busy={busy} onToggle={togglePolicy} />}
          </>
        )}
      </section>

      <section className="card stack">
        <h2>Test an access decision</h2>
        <form onSubmit={testPolicy} className="stack">
          <div className="form-grid">
            <label>
              Record type
              <input type="text" placeholder="e.g. invoice, payment, payroll" value={testResource} onChange={(e) => setTestResource(e.target.value)} required />
            </label>
            <label>
              Action
              <select value={testAction} onChange={(e) => setTestAction(e.target.value)}>
                <option value="read">Read</option>
                <option value="write">Write</option>
                <option value="export">Export</option>
                <option value="delete">Delete</option>
                <option value="approve">Approve</option>
              </select>
            </label>
            <label>
              Sensitivity
              <select value={testSensitivity} onChange={(e) => setTestSensitivity(e.target.value)}>
                <option value="low">Low</option>
                <option value="medium">Medium</option>
                <option value="high">High</option>
              </select>
            </label>
            <label>
              Rows (for exports)
              <input type="number" inputMode="numeric" min="0" placeholder="e.g. 6000" value={testRows} onChange={(e) => setTestRows(e.target.value)} />
            </label>
          </div>
          <p className="muted small">The test runs as you, with your real role and the server clock (UTC).</p>
          <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Testing…' : 'Test access'}</button></div>
        </form>
        {testResult && <TestResult result={testResult} />}
      </section>

      <section className="card stack">
        <h2>Add a policy</h2>
        <form onSubmit={addPolicy} className="stack">
          <div className="form-grid">
            <label>
              Name
              <input type="text" value={newName} onChange={(e) => setNewName(e.target.value)} required placeholder="e.g. deny_viewer_payroll" />
            </label>
            <label>
              Action
              <select value={newAction} onChange={(e) => setNewAction(e.target.value as 'allow' | 'deny' | 'alert')}>
                <option value="deny">Deny</option>
                <option value="alert">Alert</option>
                <option value="allow">Allow</option>
              </select>
            </label>
            <label>
              Priority (0 runs first)
              <input type="number" inputMode="numeric" min="0" max="100" value={newPriority} onChange={(e) => setNewPriority(e.target.value)} />
            </label>
          </div>
          <label>
            Conditions (all must match)
            <textarea rows={3} value={newConditions} onChange={(e) => setNewConditions(e.target.value)} required />
          </label>
          <p className="muted small">
            Use a plain value to mean equal, or an operator: {'{"gt": 5000}'}, {'{"in": ["viewer", "accountant"]}'}, {'{"outside": [6, 18]}'} for hours.
          </p>
          <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save policy'}</button></div>
        </form>
      </section>

      <section className="card">
        <h2>How access decisions work</h2>
        <ol>
          {HOW_IT_WORKS.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}
        </ol>
      </section>
    </div>
  );
}

function PolicyTable({ rows, busy, onToggle }: { rows: ABACPolicy[]; busy: boolean; onToggle: (policy: ABACPolicy) => void }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Policy</th>
            <th>Condition</th>
            <th>Action</th>
            <th className="num">Priority</th>
            <th>Status</th>
            <th><span className="sr-only">Change</span></th>
          </tr>
        </thead>
        <tbody>
          {rows.map((policy) => (
            <tr key={policy.id}>
              <td className="wrap"><strong>{policy.policy_name}</strong>{policy.description && <div className="muted small">{policy.description}</div>}</td>
              <td className="wrap"><code className="small">{JSON.stringify(policy.conditions)}</code></td>
              <td><span className={`badge ${decision(policy.action).badge}`}>{decision(policy.action).label}</span></td>
              <td className="num">{policy.priority.toLocaleString()}</td>
              <td><span className={`badge ${policy.is_active ? 'active' : 'inactive'}`}>{policy.is_active ? 'On' : 'Off'}</span></td>
              <td>
                <div className="row-actions">
                  <button
                    type="button"
                    className={policy.is_active ? 'danger' : ''}
                    onClick={() => onToggle(policy)}
                    disabled={busy}
                    aria-label={`${policy.is_active ? 'Switch off' : 'Switch on'} ${policy.policy_name}`}
                  >
                    {policy.is_active ? 'Switch off' : 'Switch on'}
                  </button>
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function TestResult({ result }: { result: any }) {
  const verdict = result.decision === 'deny' ? 'Denied' : result.decision === 'alert' ? 'Allowed with an alert' : 'Allowed';
  return (
    <div className="card stack" role="status" aria-live="polite">
      <h3>Result</h3>
      <div className={`${a.verdict} ${result.decision === 'deny' ? a.no : a.yes}`}>{verdict}</div>
      {result.denial_reason && <p><strong>Reason:</strong> {result.denial_reason}</p>}
      {result.evaluated_policies?.length > 0 && (
        <div>
          <strong>Policies checked</strong>
          <pre className="code-block">{JSON.stringify(result.evaluated_policies, null, 2)}</pre>
        </div>
      )}
    </div>
  );
}
