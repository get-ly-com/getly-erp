import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ThreatWatch from '@/components/ThreatWatch';
import SecurityScoreCard from '@/components/SecurityScoreCard';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

// Behaviour anomalies: when someone acts very differently from their usual pattern
export default function Anomalies() {
  return <AppShell><AnomaliesApp /></AppShell>;
}

type Anomaly = {
  id: number;
  user_id: string;
  action_type: string;
  baseline_typical_count: number;
  actual_count: number;
  deviation_percent: number;
  expected_data_size_mb: number;
  actual_data_size_mb: number;
  anomaly_score: number;
  anomaly_reason: string;
  created_at: string;
};

type Baseline = {
  user_id: string;
  action_type: string;
  typical_daily_count: number;
  typical_daily_data_mb: number;
  typical_hour_start: number;
  typical_hour_end: number;
  std_dev_count: number;
  anomaly_threshold_multiplier: number;
  samples: number;
};

const SHOWN_ANOMALIES = 50;
const SHOWN_BASELINES = 20;
const shortId = (id: string) => `${id.substring(0, 8)}…`;
const words = (value: string) => value.replace(/_/g, ' ');
const num = (value: number | null | undefined) => (value == null ? '-' : Number(value).toLocaleString());
const scoreBadge = (score: number) => (score > 70 ? 'failed' : score > 40 ? 'pending' : 'inactive');
const deviationClass = (pct: number) => (pct > 100 ? a.no : '');

const STEPS = [
  ['Learn the usual pattern', 'track how much, when and how big each person’s actions usually are'],
  ['Work out the normal range', 'the average and how much it usually varies'],
  ['Set the threshold', 'by default, 2 times the normal amount counts as unusual (can differ per person)'],
  ['Watch new activity', 'compare each new action with the usual pattern'],
  ['Score it', 'the further from normal, the higher the score'],
  ['Record it', 'unusual activity is logged for security to review']
];

function AnomaliesApp() {
  const [anomalies, setAnomalies] = useState<Anomaly[] | null>(null);
  const [baselines, setBaselines] = useState<Baseline[] | null>(null);
  const [failed, setFailed] = useState('');
  const [selectedUser, setSelectedUser] = useState<string | null>(null);
  const [search, setSearch] = useState('');

  const load = async () => {
    const data = await rpc<{ anomalies: Anomaly[]; baselines: Baseline[] }>('grc', 'zt_anomalies');
    setAnomalies(data.anomalies || []);
    setBaselines(data.baselines || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Anomaly data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && (!anomalies || !baselines)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Behaviour anomalies</h1></div></div>
        <ErrorNotice title="Anomaly data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!anomalies || !baselines) {
    return <div className="stack" role="status" aria-label="Loading anomalies"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const today = new Date().toDateString();
  const todayAnomalies = anomalies.filter((x) => new Date(x.created_at).toDateString() === today);
  const userList = [...new Set(anomalies.map((x) => x.user_id))];
  const term = search.trim().toLowerCase();
  const filteredAnomalies = (selectedUser ? anomalies.filter((x) => x.user_id === selectedUser) : anomalies)
    .filter((x) => !term || `${x.action_type} ${words(x.action_type)} ${x.anomaly_reason || ''}`.toLowerCase().includes(term));
  const learning = baselines.filter((b) => b.samples < 5).length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Behaviour anomalies</h1>
          <p className="muted">Risky sign-ins and actions to check, and when someone acts very differently from their usual pattern: unusual volume, out-of-hours access or unexpected data size.</p>
        </div>
      </div>

      <SecurityScoreCard />

      <ThreatWatch />

      <div className="stats">
        <div className="card"><div className="stat-label">Today</div><div className="stat-value">{todayAnomalies.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">High score (over 70)</div><div className={`stat-value ${anomalies.some((x) => x.anomaly_score > 70) ? a.no : ''}`}>{anomalies.filter((x) => x.anomaly_score > 70).length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">People involved</div><div className="stat-value">{userList.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Patterns still learning</div><div className="stat-value">{learning.toLocaleString()}</div></div>
      </div>

      <section className="card stack">
        <h2>Today</h2>
        {todayAnomalies.length === 0
          ? <EmptyState compact tone="done" icon="check" title="Nothing unusual today" line="Anything far from someone’s usual pattern will show up here." />
          : <TodayTable rows={todayAnomalies} />}
      </section>

      <section className="card stack">
        <h2>Recent anomalies</h2>
        {anomalies.length === 0 ? (
          <EmptyState compact icon="warn" title="No anomalies yet" line="Once usual patterns are learned, anything unusual is listed here." />
        ) : (
          <>
            <div className={a.row}>
              <label>
                Person
                <select value={selectedUser ?? ''} onChange={(e) => setSelectedUser(e.target.value || null)}>
                  <option value="">Everyone ({anomalies.length.toLocaleString()})</option>
                  {userList.map((user) => (
                    <option key={user} value={user}>{shortId(user)} ({anomalies.filter((x) => x.user_id === user).length.toLocaleString()})</option>
                  ))}
                </select>
              </label>
              <label>
                Search
                <input type="search" aria-label="Search anomalies by action or reason" placeholder="Action or reason" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
            </div>
            {filteredAnomalies.length === 0
              ? <EmptyState compact icon="search" title="No matching anomalies" line="Try another person or search." />
              : <RecentTable rows={filteredAnomalies} />}
          </>
        )}
      </section>

      <section className="card stack">
        <h2>Usual patterns</h2>
        {baselines.length === 0
          ? <EmptyState compact icon="clock" title="No usual patterns learned yet" line="Each person needs at least 5 days of activity before their pattern is set." />
          : <BaselineTable rows={baselines} />}
      </section>

      <section className="card">
        <h2>How anomaly detection works</h2>
        <ol>{STEPS.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ol>
      </section>
    </div>
  );
}

function TodayTable({ rows }: { rows: Anomaly[] }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>User</th>
            <th>Action</th>
            <th className="num">Usual → actual</th>
            <th className="num">Change</th>
            <th>Reason</th>
            <th className="num">Score</th>
            <th>Time</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((anom) => (
            <tr key={anom.id}>
              <td><code title={anom.user_id}>{shortId(anom.user_id)}</code></td>
              <td><strong>{words(anom.action_type)}</strong></td>
              <td className="num">{num(anom.baseline_typical_count)} → <strong>{num(anom.actual_count)}</strong></td>
              <td className={`num ${deviationClass(anom.deviation_percent)}`}><strong>{num(anom.deviation_percent)}%</strong></td>
              <td className="small wrap">{anom.anomaly_reason}</td>
              <td className="num"><span className={`badge ${scoreBadge(anom.anomaly_score)}`}>{num(anom.anomaly_score)}</span></td>
              <td className="small">{new Date(anom.created_at).toLocaleTimeString(undefined, { timeStyle: 'short' })}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function RecentTable({ rows }: { rows: Anomaly[] }) {
  return (
    <>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Action</th>
              <th className="num">Usual</th>
              <th className="num">Actual</th>
              <th className="num">Change</th>
              <th className="num">Data size (MB)</th>
              <th>Reason</th>
              <th className="num">Score</th>
              <th>Time</th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, SHOWN_ANOMALIES).map((anom) => (
              <tr key={anom.id}>
                <td><strong>{words(anom.action_type)}</strong></td>
                <td className="num">{num(anom.baseline_typical_count)}</td>
                <td className="num"><strong>{num(anom.actual_count)}</strong></td>
                <td className={`num ${deviationClass(anom.deviation_percent)}`}>{anom.deviation_percent > 0 ? '+' : ''}{num(anom.deviation_percent)}%</td>
                <td className="num">{num(anom.expected_data_size_mb)} → {num(anom.actual_data_size_mb)}</td>
                <td className="small wrap">{anom.anomaly_reason}</td>
                <td className="num"><span className={`badge ${scoreBadge(anom.anomaly_score)}`}>{num(anom.anomaly_score)}</span></td>
                <td className="small">{new Date(anom.created_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > SHOWN_ANOMALIES && <p className="muted small">Showing the latest {SHOWN_ANOMALIES} of {rows.length.toLocaleString()}.</p>}
    </>
  );
}

function BaselineTable({ rows }: { rows: Baseline[] }) {
  return (
    <>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>User</th>
              <th>Action</th>
              <th className="num">Usual amount</th>
              <th>Usual hours</th>
              <th className="num">Usual variation</th>
              <th className="num">Threshold</th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, SHOWN_BASELINES).map((baseline) => (
              <tr key={`${baseline.user_id}-${baseline.action_type}`}>
                <td><code title={baseline.user_id}>{shortId(baseline.user_id)}</code></td>
                <td>{words(baseline.action_type)}</td>
                <td className="num">{baseline.samples < 5 ? <span className="badge new">Learning ({baseline.samples}/5)</span> : `${num(baseline.typical_daily_count)} a day`}</td>
                <td>{baseline.typical_hour_start != null && baseline.typical_hour_end != null ? `${baseline.typical_hour_start}:00–${baseline.typical_hour_end}:00 UTC` : 'Not set'}</td>
                <td className="num">{num(baseline.std_dev_count)}</td>
                <td className="num"><strong>{num(baseline.anomaly_threshold_multiplier)}×</strong></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > SHOWN_BASELINES && <p className="muted small">Showing {SHOWN_BASELINES} of {rows.length.toLocaleString()}.</p>}
    </>
  );
}
