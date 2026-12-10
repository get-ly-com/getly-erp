import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import useSubmit from '@/lib/useSubmit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

// Fraud detection: suspicious activity, risk scores and the people who need a closer look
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

const HIGH_RISK_USER = 80;
const HIGH_RISK_ACTIVITY = 50;

const shortId = (id: string) => `${id.substring(0, 8)}…`;
const words = (value: string) => value.replace(/_/g, ' ');
const dateTime = (value: string) => new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
const ACTION_BADGE: Record<string, string> = { blocked: 'failed', alerted: 'pending', mfa_required: 'info' };
const scoreBadge = (score: number) => (score > 70 ? 'failed' : score > 40 ? 'pending' : 'inactive');

const RULES = [
  ['Login from a new location', '30 risk points'],
  ['Bulk export of 5,000+ rows in one minute', '50 risk points and an alert to security'],
  ['5+ failed logins in 10 minutes', '40 risk points and MFA required'],
  ['Attempt to raise own permissions', '60 risk points and an alert'],
  ['What happens next', 'MFA rules, or a 24-hour score over 80, require MFA for 24 hours; block rules, or a score over 90, flag the person']
];

const SCORES = [
  ['0–25', 'Low', 'Normal activity'],
  ['26–50', 'Medium', 'Keep an eye on it'],
  ['51–80', 'High', 'MFA required'],
  ['81+', 'Critical', 'Blocked until a person reviews it']
];

function FraudApp() {
  const [activities, setActivities] = useState<SuspiciousActivity[] | null>(null);
  const [riskUsers, setRiskUsers] = useState<UserRisk[] | null>(null);
  const [failed, setFailed] = useState('');
  const [filter, setFilter] = useState<'all' | 'high' | 'alerts'>('all');
  const [search, setSearch] = useState('');

  const { busy, run: once } = useSubmit();

  // Scores are the sum over the last 24 hours, worked out on the server.
  const load = async () => {
    const data = await rpc<{ activities: SuspiciousActivity[]; risk_users: UserRisk[] }>('grc', 'zt_fraud_overview');
    setActivities(data.activities || []);
    setRiskUsers(data.risk_users || []);
  };

  const resolve = async (activity: SuspiciousActivity, response: 'confirmed' | 'disputed') => {
    const ok = await confirmDialog(
      response === 'confirmed' ? 'Confirm this as real suspicious activity?' : 'Mark this as a false alarm?',
      {
        detail: `${words(activity.pattern_type)} by ${shortId(activity.user_id)}, risk score ${activity.risk_score}. The review is recorded and can't be changed here afterwards.`,
        confirmLabel: response === 'confirmed' ? 'Confirm' : 'Dispute',
        danger: false
      }
    );
    if (!ok) return;
    once(async () => {
      try {
        await rpc('grc', 'zt_resolve_activity', { p_id: activity.id, p_response: response });
        toast.success(response === 'confirmed' ? 'Marked as confirmed' : 'Marked as disputed');
        await load();
      } catch (err: any) {
        toast.error(err.message || 'Incident was not updated');
      }
    });
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Fraud data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && (!activities || !riskUsers)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Fraud detection</h1></div></div>
        <ErrorNotice title="Fraud data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!activities || !riskUsers) {
    return <div className="stack" role="status" aria-label="Loading fraud data"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const highRiskUsers = riskUsers.filter((r) => r.total_risk_score > HIGH_RISK_USER);
  const highActivities = activities.filter((x) => x.risk_score > HIGH_RISK_ACTIVITY);
  const alertActivities = activities.filter((x) => x.action_taken === 'alerted' || x.action_taken === 'blocked');
  const unreviewed = activities.filter((x) => !x.user_response).length;
  const term = search.trim().toLowerCase();

  const byFilter = filter === 'high' ? highActivities : filter === 'alerts' ? alertActivities : activities;
  const filteredActivities = byFilter.filter((x) => !term || `${x.pattern_type} ${words(x.pattern_type)} ${x.user_id}`.toLowerCase().includes(term));

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Fraud detection</h1>
          <p className="muted">Suspicious activity, risk scores over the last 24 hours, and the people who need a closer look.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">High-risk people</div><div className={`stat-value ${highRiskUsers.length ? a.no : ''}`}>{highRiskUsers.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Flagged</div><div className="stat-value">{riskUsers.filter((r) => r.is_flagged).length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">High-risk activity</div><div className="stat-value">{highActivities.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Waiting for review</div><div className="stat-value">{unreviewed.toLocaleString()}</div></div>
      </div>

      <section className="card stack">
        <h2>High-risk people (score over {HIGH_RISK_USER})</h2>
        {highRiskUsers.length === 0
          ? <EmptyState compact tone="done" icon="check" title="No high-risk people right now" line="Anyone whose 24-hour score passes 80 shows up here." />
          : <RiskUserTable rows={highRiskUsers} />}
      </section>

      <section className="card stack">
        <h2>Recent suspicious activity</h2>
        {activities.length === 0 ? (
          <EmptyState compact tone="done" icon="check" title="No suspicious activity yet" line="When a detection rule fires, the activity appears here for review." />
        ) : (
          <>
            <div className={a.row}>
              <label>
                Search
                <input type="search" aria-label="Search activity by pattern or user" placeholder="Pattern or user ID" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
            </div>
            <FilterPills<'all' | 'high' | 'alerts'>
              label="Filter activity"
              value={filter}
              onChange={setFilter}
              options={[
                { id: 'all', label: 'All', count: activities.length },
                { id: 'high', label: `High risk (over ${HIGH_RISK_ACTIVITY})`, count: highActivities.length },
                { id: 'alerts', label: 'Alerted or blocked', count: alertActivities.length }
              ]}
            />
            {filteredActivities.length === 0
              ? <EmptyState compact icon="search" title="No matching activity" line="Try another filter or search." />
              : <ActivityTable rows={filteredActivities} busy={busy} onResolve={resolve} />}
          </>
        )}
      </section>

      <div className="stats">
        <section className="card">
          <h2>Detection rules (starter set)</h2>
          <ul>{RULES.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ul>
        </section>
        <section className="card">
          <h2>Risk scores</h2>
          <ul>{SCORES.map(([range, level, line]) => <li key={range}><strong>{range} {level}:</strong> {line}</li>)}</ul>
        </section>
      </div>
    </div>
  );
}

function RiskUserTable({ rows }: { rows: UserRisk[] }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>User</th>
            <th className="num">Risk score</th>
            <th className="num">Incidents (24h)</th>
            <th>Last incident</th>
            <th>Status</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((user) => {
            const mfa = user.mfa_required_until && new Date(user.mfa_required_until) > new Date();
            return (
              <tr key={user.user_id}>
                <td><code title={user.user_id}>{shortId(user.user_id)}</code>{user.flagged_reason && <div className="muted small">{user.flagged_reason}</div>}</td>
                <td className={`num ${a.no}`}><strong>{user.total_risk_score.toLocaleString()}</strong></td>
                <td className="num">{user.incident_count.toLocaleString()}</td>
                <td className="small">{user.last_incident_at ? dateTime(user.last_incident_at) : '-'}</td>
                <td><span className={`badge ${user.is_flagged ? 'failed' : 'pending'}`}>{user.is_flagged ? 'Flagged' : mfa ? 'MFA required' : 'Watching'}</span></td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

function ActivityTable({ rows, busy, onResolve }: {
  rows: SuspiciousActivity[];
  busy: boolean;
  onResolve: (activity: SuspiciousActivity, response: 'confirmed' | 'disputed') => void;
}) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Pattern</th>
            <th>User</th>
            <th className="num">Risk score</th>
            <th>Evidence</th>
            <th>Action taken</th>
            <th>Time</th>
            <th>Review</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((activity) => {
            const evidence = JSON.stringify(activity.evidence) || '';
            return (
              <tr key={activity.id}>
                <td><strong>{words(activity.pattern_type)}</strong></td>
                <td><code title={activity.user_id}>{shortId(activity.user_id)}</code></td>
                <td className="num"><span className={`badge ${scoreBadge(activity.risk_score)}`}>{activity.risk_score.toLocaleString()}</span></td>
                <td className="small" title={evidence}>{evidence.length > 50 ? `${evidence.substring(0, 50)}…` : evidence}</td>
                <td><span className={`badge ${ACTION_BADGE[activity.action_taken] || 'inactive'}`}>{words(activity.action_taken)}</span></td>
                <td className="small">{dateTime(activity.created_at)}</td>
                <td>
                  {activity.user_response ? (
                    <span className={`badge ${activity.user_response === 'confirmed' ? 'failed' : 'closed'}`}>{activity.user_response}</span>
                  ) : (
                    <div className="row-actions">
                      <button type="button" disabled={busy} onClick={() => onResolve(activity, 'confirmed')} aria-label={`Confirm ${words(activity.pattern_type)} as suspicious`}>Confirm</button>
                      <button type="button" disabled={busy} onClick={() => onResolve(activity, 'disputed')} aria-label={`Dispute ${words(activity.pattern_type)} as a false alarm`}>Dispute</button>
                    </div>
                  )}
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
