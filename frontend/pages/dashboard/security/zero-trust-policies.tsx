import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { getSupabase } from '@/lib/supabase';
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
  condition_expr: string;
  action: 'allow' | 'deny' | 'alert';
  priority: number;
  is_active: boolean;
};

function PolicyApp() {
  const [policies, setPolicies] = useState<ABACPolicy[] | null>(null);
  const [testResult, setTestResult] = useState<any>(null);
  const [testUser, setTestUser] = useState('');
  const [testResource, setTestResource] = useState('');
  const [testAction, setTestAction] = useState('read');
  const [failed, setFailed] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    const { data, error } = await getSupabase()
      .from('security.abac_policy')
      .select('*')
      .order('priority', { ascending: true });
    if (error) throw error;
    setPolicies(data || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Policies didn\'t load.'));
  };

  useEffect(retry, []);

  const testPolicy = (event: FormEvent) => {
    event.preventDefault();
    once(async () => {
      try {
        const { data, error } = await getSupabase().rpc('evaluate_abac_policy', {
          p_tenant_id: (await getSupabase().auth.getUser()).data.user?.user_metadata?.tenant_id,
          p_user_id: (await getSupabase().auth.getUser()).data.user?.id,
          p_resource_type: testResource,
          p_resource_id: null,
          p_action: testAction,
          p_attributes: {
            user: { role: testUser },
            resource: { sensitivity: 'high' },
            time: { hour: new Date().getHours() },
            ip: '127.0.0.1'
          }
        });
        if (error) throw error;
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
        <span className="badge approved">{policies.length} policies active</span>
      </div>

      {/* Active Policies */}
      <div>
        <h2>Active Policies</h2>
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
            {policies.filter(p => p.is_active).map((policy) => (
              <tr key={policy.id}>
                <td><strong>{policy.policy_name}</strong><br/><span className="muted" style={{ fontSize: '0.9em' }}>{policy.description}</span></td>
                <td><code style={{ fontSize: '0.85em' }}>{policy.condition_expr.substring(0, 50)}...</code></td>
                <td><span className={`badge ${policy.action === 'deny' ? 'danger' : policy.action === 'alert' ? 'warning' : 'approved'}`}>{policy.action}</span></td>
                <td>{policy.priority}</td>
                <td><span className="badge approved">Active</span></td>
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
            <label>User Role</label>
            <input
              type="text"
              placeholder="e.g., accountant, manager, viewer"
              value={testUser}
              onChange={(e) => setTestUser(e.target.value)}
              required
            />
          </div>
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

      {/* Policy Decision Path */}
      <div>
        <h2>How Access Decisions Work</h2>
        <div className="card muted" style={{ padding: '1rem', background: '#f9f9f9', borderRadius: '8px' }}>
          <ol>
            <li><strong>User Context:</strong> Extract user role, department, location, device fingerprint</li>
            <li><strong>Resource Attributes:</strong> Determine resource sensitivity, data classification, amount</li>
            <li><strong>Environment:</strong> Check time of day, IP address, historical patterns</li>
            <li><strong>Policy Evaluation:</strong> Evaluate all active ABAC policies in priority order</li>
            <li><strong>Decision:</strong> First matching policy (allow/deny/alert) wins</li>
            <li><strong>Logging:</strong> Record decision with full audit trail for compliance</li>
          </ol>
        </div>
      </div>
    </div>
  );
}
