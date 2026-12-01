import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import useSubmit from '@/lib/useSubmit';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Fraud Detection: Monitor suspicious activities and risk scores
export default function FraudDetection() {
  return <AppShell><FraudApp /></AppShell>;
}

type SuspiciousActivity = {
  id: number;
  user_id: string;
  pattern_type: string;
  risk_score: number;
  evidence: any;
  action_taken: string;
  user_response?: string;
  resolved_at?: string;
  created_at: string;
};

type UserRisk = {
  user_id: string;
  total_risk_score: number;
  incident_count: number;
  last_incident_at: string;
  is_flagged: boolean;
  flagged_reason?: string;
  mfa_required_until?: string;
};

function FraudApp() {
  const [activities, setActivities] = useState<SuspiciousActivity[] | null>(null);
  const [riskUsers, setRiskUsers] = useState<UserRisk[] | null>(null);
  const [failed, setFailed] = useState('');
  const [filter, setFilter] = useState<'all' | 'high' | 'alerts'>('all');

  const { busy, run: once } = useSubmit();

  // Scores are the sum over the last 24 hours, worked out on the server.
  const load = async () => {
    const data = await rpc<{ activities: SuspiciousActivity[]; risk_users: UserRisk[] }>('grc', 'zt_fraud_overview');
    setActivities(data.activities || []);
    setRiskUsers(data.risk_users || []);
  };

  const resolve = (id: number, response: 'confirmed' | 'disputed') => once(async () => {
    try {
      await rpc('grc', 'zt_resolve_activity', { p_id: id, p_response: response });
      toast.success(response === 'confirmed' ? 'Marked as confirmed' : 'Marked as disputed');
      await load();
    } catch (err: any) {
      toast.error(err.message || 'Incident was not updated');
    }
  });

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Fraud data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && (!activities || !riskUsers)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Fraud Detection</h1></div></div>
        <ErrorNotice title="Fraud data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!activities || !riskUsers) {
    return <div className="stack" role="status" aria-label="Loading fraud data"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const highRiskCount = riskUsers.filter(r => r.total_risk_score > 80).length;
  const recentAnomalies = activities.filter(a => a.risk_score > 50);

  const filteredActivities = filter === 'high'
    ? activities.filter(a => a.risk_score > 50)
    : filter === 'alerts'
    ? activities.filter(a => a.action_taken === 'alerted' || a.action_taken === 'blocked')
    : activities;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Fraud Detection</h1>
          <p className="muted">Monitor suspicious activities, risk scores, and high-risk users requiring immediate attention.</p>
        </div>
        <div style={{ display: 'flex', gap: '0.5rem' }}>
          <span className={`badge ${highRiskCount > 0 ? 'danger' : 'muted'}`}>{highRiskCount} high-risk users</span>
          <span className={`badge ${recentAnomalies.length > 0 ? 'warning' : 'muted'}`}>{recentAnomalies.length} recent anomalies</span>
        </div>
      </div>

      {/* High-Risk Users */}
      <div>
        <h2>High-Risk Users (Score &gt; 80)</h2>
        {riskUsers.filter(r => r.total_risk_score > 80).length === 0 ? (
          <p className="muted">No high-risk users at this time.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>User</th>
                <th>Risk Score</th>
                <th>Incidents (24h)</th>
                <th>Last Incident</th>
                <th>Status</th>
              </tr>
            </thead>
            <tbody>
              {riskUsers.filter(r => r.total_risk_score > 80).map((user) => (
                <tr key={user.user_id} style={{ background: user.is_flagged ? '#fff3cd' : '' }}>
                  <td><strong>{user.user_id.substring(0, 8)}...</strong><br/><span className="muted" style={{ fontSize: '0.85em' }}>{user.flagged_reason || '-'}</span></td>
                  <td><strong>{user.total_risk_score}</strong></td>
                  <td>{user.incident_count}</td>
                  <td><small>{user.last_incident_at ? new Date(user.last_incident_at).toLocaleString() : '-'}</small></td>
                  <td>
                    <span className={`badge ${user.is_flagged ? 'danger' : user.total_risk_score > 80 ? 'warning' : ''}`}>
                      {user.is_flagged ? 'Flagged' : user.mfa_required_until && new Date(user.mfa_required_until) > new Date() ? 'MFA required' : 'Monitor'}
                    </span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* Recent Suspicious Activities */}
      <div>
        <h2>Recent Suspicious Activities</h2>
        <div style={{ marginBottom: '1rem', display: 'flex', gap: '0.5rem' }}>
          <button
            onClick={() => setFilter('all')}
            style={{ background: filter === 'all' ? '#007bff' : '', color: filter === 'all' ? 'white' : '' }}
          >
            All ({activities.length})
          </button>
          <button
            onClick={() => setFilter('high')}
            style={{ background: filter === 'high' ? '#dc3545' : '', color: filter === 'high' ? 'white' : '' }}
          >
            High Risk (&gt;50)
          </button>
          <button
            onClick={() => setFilter('alerts')}
            style={{ background: filter === 'alerts' ? '#ffc107' : '', color: filter === 'alerts' ? 'white' : '' }}
          >
            Alerts/Blocked
          </button>
        </div>

        {filteredActivities.length === 0 ? (
          <p className="muted">No activities matching filter.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>Pattern Type</th>
                <th>User</th>
                <th>Risk Score</th>
                <th>Evidence</th>
                <th>Action</th>
                <th>Time</th>
                <th>Review</th>
              </tr>
            </thead>
            <tbody>
              {filteredActivities.map((activity) => (
                <tr key={activity.id}>
                  <td>
                    <strong>{activity.pattern_type.replace(/_/g, ' ')}</strong>
                  </td>
                  <td><code style={{ fontSize: '0.85em' }}>{activity.user_id.substring(0, 8)}...</code></td>
                  <td>
                    <strong className={activity.risk_score > 70 ? 'danger' : activity.risk_score > 40 ? 'warning' : ''}>
                      {activity.risk_score}
                    </strong>
                  </td>
                  <td><small>{JSON.stringify(activity.evidence).substring(0, 50)}...</small></td>
                  <td>
                    <span className={`badge ${
                      activity.action_taken === 'blocked' ? 'danger' :
                      activity.action_taken === 'alerted' ? 'warning' :
                      activity.action_taken === 'mfa_required' ? 'info' :
                      'muted'
                    }`}>
                      {activity.action_taken}
                    </span>
                  </td>
                  <td><small>{new Date(activity.created_at).toLocaleString()}</small></td>
                  <td>
                    {activity.user_response ? (
                      <span className="badge muted">{activity.user_response}</span>
                    ) : (
                      <div style={{ display: 'flex', gap: '0.25rem' }}>
                        <button type="button" disabled={busy} onClick={() => resolve(activity.id, 'confirmed')} style={{ fontSize: '0.85em', padding: '0.2rem 0.4rem' }}>Confirm</button>
                        <button type="button" disabled={busy} onClick={() => resolve(activity.id, 'disputed')} style={{ fontSize: '0.85em', padding: '0.2rem 0.4rem' }}>Dispute</button>
                      </div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* Fraud Detection Rules */}
      <div>
        <h2>Detection Rules (starter set)</h2>
        <div className="card muted" style={{ padding: '1rem' }}>
          <ul>
            <li><strong>Login from new location:</strong> New geographic location detected → 30 risk points</li>
            <li><strong>Bulk export:</strong> 5000+ rows in 1 minute → 50 risk points, alert security</li>
            <li><strong>Failed login attempts:</strong> 5+ failures in 10 minutes → 40 risk points, MFA required</li>
            <li><strong>Permission escalation:</strong> Attempt to escalate permissions → 60 risk points, alert</li>
            <li><strong>Rule actions:</strong> MFA-required rules, or a 24-hour score over 80, require MFA for 24 hours; block rules, or a score over 90, flag the user</li>
          </ul>
        </div>
      </div>

      {/* Risk Scoring Guide */}
      <div>
        <h2>Risk Scoring</h2>
        <div className="card muted" style={{ padding: '1rem' }}>
          <ul>
            <li><strong>0-25:</strong> Low risk (normal activity)</li>
            <li><strong>26-50:</strong> Medium risk (monitor)</li>
            <li><strong>51-80:</strong> High risk (MFA required)</li>
            <li><strong>81+:</strong> Critical (block + human review required)</li>
          </ul>
        </div>
      </div>
    </div>
  );
}
