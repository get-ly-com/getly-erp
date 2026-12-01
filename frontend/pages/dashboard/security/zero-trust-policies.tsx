import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// ABAC Policy Management: View, test, and modify zero-trust policies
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

  const togglePolicy = (policy: ABACPolicy) => once(async () => {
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
      await load();
    } catch (err: any) {
      toast.error(err.message || 'Policy was not changed');
    }
  });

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
        <div className="page-head"><div><h1>Zero-Trust Policies</h1></div></div>
        <ErrorNotice title="Policies didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!policies) {
    return <div className="stack" role="status" aria-label="Loading policies"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Zero-Trust Access Control</h1>
          <p className="muted">Attribute-Based Access Control (ABAC) policies: every request evaluated, never implicit trust.</p>
        </div>
        <span className="badge approved">{policies.filter(p => p.is_active).length} policies active</span>
      </div>

      {/* Active Policies */}
      <div>
        <h2>Policies</h2>
        {policies.length === 0 && (
          <div className="card" style={{ padding: '1rem' }}>
            <p>No policies yet. The owner can install starter rules: three policies, approval chains for payments, payroll and contracts, and four fraud rules.</p>
            <button type="button" onClick={installDefaults} disabled={busy}>{busy ? 'Installing...' : 'Install starter rules'}</button>
          </div>
        )}
        <table>
          <thead>
            <tr>
              <th>Policy Name</th>
              <th>Condition</th>
              <th>Action</th>
              <th>Priority</th>
              <th>Status</th>
            </tr>
          </thead>
          <tbody>
            {policies.map((policy) => (
              <tr key={policy.id}>
                <td><strong>{policy.policy_name}</strong><br/><span className="muted" style={{ fontSize: '0.9em' }}>{policy.description}</span></td>
                <td><code style={{ fontSize: '0.85em' }}>{JSON.stringify(policy.conditions)}</code></td>
                <td><span className={`badge ${policy.action === 'deny' ? 'danger' : policy.action === 'alert' ? 'warning' : 'approved'}`}>{policy.action}</span></td>
                <td>{policy.priority}</td>
                <td>
                  <button type="button" onClick={() => togglePolicy(policy)} disabled={busy} style={{ fontSize: '0.9em', padding: '0.25rem 0.5rem' }}>
                    {policy.is_active ? 'On (switch off)' : 'Off (switch on)'}
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* Test Policy Evaluation */}
      <div>
        <h2>Test Policy Evaluation</h2>
        <form onSubmit={testPolicy} className={a.form}>
          <div className={a.field}>
            <label>Resource Type</label>
            <input
              type="text"
              placeholder="e.g., invoice, payment, payroll"
              value={testResource}
              onChange={(e) => setTestResource(e.target.value)}
              required
            />
          </div>
          <div className={a.field}>
            <label>Action</label>
            <select value={testAction} onChange={(e) => setTestAction(e.target.value)}>
              <option value="read">Read</option>
              <option value="write">Write</option>
              <option value="export">Export</option>
              <option value="delete">Delete</option>
              <option value="approve">Approve</option>
            </select>
          </div>
          <div className={a.field}>
            <label>Sensitivity</label>
            <select value={testSensitivity} onChange={(e) => setTestSensitivity(e.target.value)}>
              <option value="low">Low</option>
              <option value="medium">Medium</option>
              <option value="high">High</option>
            </select>
          </div>
          <div className={a.field}>
            <label>Rows (exports)</label>
            <input type="number" min="0" placeholder="e.g., 6000" value={testRows} onChange={(e) => setTestRows(e.target.value)} />
          </div>
          <p className="muted" style={{ fontSize: '0.9em' }}>The test runs as you, with your real role and the server clock (UTC).</p>
          <button type="submit" disabled={busy}>
            {busy ? 'Testing...' : 'Test Access Decision'}
          </button>
        </form>

        {testResult && (
          <div className={`card ${testResult.decision === 'deny' ? 'danger' : testResult.decision === 'alert' ? 'warning' : ''}`} style={{ marginTop: '1rem' }}>
            <h3>Evaluation Result</h3>
            <p><strong>Decision:</strong> <span className={`badge ${testResult.decision === 'deny' ? 'danger' : testResult.decision === 'alert' ? 'warning' : 'approved'}`}>{testResult.decision.toUpperCase()}</span></p>
            {testResult.denial_reason && (
              <p><strong>Reason:</strong> {testResult.denial_reason}</p>
            )}
            {testResult.evaluated_policies?.length > 0 && (
              <div>
                <strong>Evaluated Policies:</strong>
                <pre style={{ fontSize: '0.85em', overflow: 'auto', maxHeight: '200px' }}>
                  {JSON.stringify(testResult.evaluated_policies, null, 2)}
                </pre>
              </div>
            )}
          </div>
        )}
      </div>

      {/* Add Policy */}
      <div>
        <h2>Add Policy</h2>
        <form onSubmit={addPolicy} className={a.form}>
          <div className={a.field}>
            <label>Name</label>
            <input type="text" value={newName} onChange={(e) => setNewName(e.target.value)} required placeholder="e.g., deny_viewer_payroll" />
          </div>
          <div className={a.field}>
            <label>Conditions (all must match)</label>
            <textarea rows={3} value={newConditions} onChange={(e) => setNewConditions(e.target.value)} required />
          </div>
          <div className={a.field}>
            <label>Action</label>
            <select value={newAction} onChange={(e) => setNewAction(e.target.value as 'allow' | 'deny' | 'alert')}>
              <option value="deny">Deny</option>
              <option value="alert">Alert</option>
              <option value="allow">Allow</option>
            </select>
          </div>
          <div className={a.field}>
            <label>Priority (0 runs first)</label>
            <input type="number" min="0" max="100" value={newPriority} onChange={(e) => setNewPriority(e.target.value)} />
          </div>
          <p className="muted" style={{ fontSize: '0.9em' }}>
            Use a plain value to mean equal, or an operator: {'{"gt": 5000}'}, {'{"in": ["viewer", "accountant"]}'}, {'{"outside": [6, 18]}'} for hours.
          </p>
          <button type="submit" disabled={busy}>{busy ? 'Saving...' : 'Save Policy'}</button>
        </form>
      </div>

      {/* Policy Decision Path */}
      <div>
        <h2>How Access Decisions Work</h2>
        <div className="card muted" style={{ padding: '1rem', background: '#f9f9f9', borderRadius: '8px' }}>
          <ol>
            <li><strong>User Context:</strong> Your role comes from your company membership, never from the request</li>
            <li><strong>Resource Attributes:</strong> Sensitivity, data type, row count and other details sent with the request</li>
            <li><strong>Environment:</strong> Hour and weekday from the server clock (UTC), plus the caller's IP address</li>
            <li><strong>Policy Evaluation:</strong> Active policies run in priority order; every condition in a policy must match</li>
            <li><strong>Decision:</strong> The first matching allow or deny stops evaluation; matching alerts are recorded along the way</li>
            <li><strong>Logging:</strong> Record decision with full audit trail for compliance</li>
          </ol>
        </div>
      </div>
    </div>
  );
}
