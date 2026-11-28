import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';

// User Behavior Anomaly Detection: Monitor deviations from baseline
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
};

function AnomaliesApp() {
  const [anomalies, setAnomalies] = useState<Anomaly[] | null>(null);
  const [baselines, setBaselines] = useState<Baseline[] | null>(null);
  const [failed, setFailed] = useState('');
  const [selectedUser, setSelectedUser] = useState<string | null>(null);

  const load = async () => {
    const [anomResult, baseResult] = await Promise.all([
      getSupabase()
        .from('security.user_behavior_anomaly')
        .select('*')
        .order('created_at', { ascending: false })
        .limit(100),
      getSupabase()
        .from('security.user_behavior_baseline')
        .select('*')
    ]);

    if (anomResult.error) throw anomResult.error;
    if (baseResult.error) throw baseResult.error;

    setAnomalies(anomResult.data || []);
    setBaselines(baseResult.data || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Anomaly data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && (!anomalies || !baselines)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Behavior Anomalies</h1></div></div>
        <ErrorNotice title="Anomaly data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!anomalies || !baselines) {
    return <div className="stack" role="status" aria-label="Loading anomalies"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const todayAnomalies = anomalies.filter(a => {
    const date = new Date(a.created_at);
    const today = new Date();
    return date.toDateString() === today.toDateString();
  });

  const userList = [...new Set(anomalies.map(a => a.user_id))];
  const filteredAnomalies = selectedUser
    ? anomalies.filter(a => a.user_id === selectedUser)
    : anomalies;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>User Behavior Anomalies</h1>
          <p className="muted">Detect deviations from baseline patterns: unusual volume, off-hours access, or unexpected data size.</p>
        </div>
        <span className={`badge ${todayAnomalies.length > 0 ? 'warning' : 'muted'}`}>{todayAnomalies.length} today</span>
      </div>

      {/* Today's Anomalies */}
      <div>
        <h2>Anomalies Today</h2>
        {todayAnomalies.length === 0 ? (
          <p className="muted">No anomalies detected today.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>User</th>
                <th>Action</th>
                <th>Baseline vs Actual</th>
                <th>Deviation</th>
                <th>Reason</th>
                <th>Score</th>
                <th>Time</th>
              </tr>
            </thead>
            <tbody>
              {todayAnomalies.map((anom) => (
                <tr key={anom.id} style={{ background: anom.anomaly_score > 70 ? '#fff5f5' : '' }}>
                  <td><code style={{ fontSize: '0.85em' }}>{anom.user_id.substring(0, 8)}...</code></td>
                  <td><strong>{anom.action_type.replace(/_/g, ' ')}</strong></td>
                  <td>{anom.baseline_typical_count} → <strong>{anom.actual_count}</strong></td>
                  <td><strong>{anom.deviation_percent}%</strong></td>
                  <td><small>{anom.anomaly_reason}</small></td>
                  <td><span className={`badge ${anom.anomaly_score > 70 ? 'danger' : anom.anomaly_score > 40 ? 'warning' : ''}`}>{anom.anomaly_score}</span></td>
                  <td><small>{new Date(anom.created_at).toLocaleTimeString()}</small></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* Filter by User */}
      <div>
        <h2>Filter by User</h2>
        <div style={{ display: 'flex', gap: '0.5rem', flexWrap: 'wrap', marginBottom: '1rem' }}>
          <button
            onClick={() => setSelectedUser(null)}
            style={{ background: selectedUser === null ? '#007bff' : '', color: selectedUser === null ? 'white' : '' }}
          >
            All Users
          </button>
          {userList.slice(0, 5).map((user) => (
            <button
              key={user}
              onClick={() => setSelectedUser(user)}
              style={{ background: selectedUser === user ? '#007bff' : '', color: selectedUser === user ? 'white' : '' }}
            >
              {user.substring(0, 8)}... ({anomalies.filter(a => a.user_id === user).length})
            </button>
          ))}
        </div>
      </div>

      {/* Anomalies (Filtered) */}
      <div>
        <h2>Recent Anomalies {selectedUser && `(${selectedUser.substring(0, 8)}...)`}</h2>
        {filteredAnomalies.length === 0 ? (
          <p className="muted">No anomalies for this user.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>Action Type</th>
                <th>Baseline</th>
                <th>Actual</th>
                <th>Deviation</th>
                <th>Data Size (MB)</th>
                <th>Reason</th>
                <th>Score</th>
                <th>Timestamp</th>
              </tr>
            </thead>
            <tbody>
              {filteredAnomalies.slice(0, 50).map((anom) => (
                <tr key={anom.id}>
                  <td><strong>{anom.action_type.replace(/_/g, ' ')}</strong></td>
                  <td>{anom.baseline_typical_count}</td>
                  <td><strong>{anom.actual_count}</strong></td>
                  <td className={anom.deviation_percent > 100 ? 'danger' : anom.deviation_percent > 50 ? 'warning' : ''}>
                    {anom.deviation_percent > 0 ? '+' : ''}{anom.deviation_percent}%
                  </td>
                  <td>{anom.expected_data_size_mb} → {anom.actual_data_size_mb}</td>
                  <td><small>{anom.anomaly_reason}</small></td>
                  <td><span className={`badge ${anom.anomaly_score > 70 ? 'danger' : anom.anomaly_score > 40 ? 'warning' : ''}`}>{anom.anomaly_score}</span></td>
                  <td><small>{new Date(anom.created_at).toLocaleString()}</small></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* User Baselines */}
      <div>
        <h2>User Behavior Baselines</h2>
        {baselines.length === 0 ? (
          <p className="muted">No baselines established yet.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>User</th>
                <th>Action Type</th>
                <th>Typical Count</th>
                <th>Typical Hours</th>
                <th>Std Dev</th>
                <th>Threshold Multiplier</th>
              </tr>
            </thead>
            <tbody>
              {baselines.slice(0, 20).map((baseline) => (
                <tr key={`${baseline.user_id}-${baseline.action_type}`}>
                  <td><code style={{ fontSize: '0.85em' }}>{baseline.user_id.substring(0, 8)}...</code></td>
                  <td>{baseline.action_type.replace(/_/g, ' ')}</td>
                  <td>{baseline.typical_daily_count} items/day</td>
                  <td>{baseline.typical_hour_start}:00 - {baseline.typical_hour_end}:00</td>
                  <td>{baseline.std_dev_count}</td>
                  <td><strong>{baseline.anomaly_threshold_multiplier}x</strong></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* How Anomaly Detection Works */}
      <div>
        <h2>How Anomaly Detection Works</h2>
        <div className="card muted" style={{ padding: '1rem', background: '#f9f9f9' }}>
          <ol>
            <li><strong>Establish Baseline:</strong> Track user's typical behavior for each action (volume, time, data size)</li>
            <li><strong>Calculate Normal Range:</strong> Compute mean and standard deviation</li>
            <li><strong>Set Thresholds:</strong> Default 2.0x normal = anomaly (configurable per user)</li>
            <li><strong>Monitor Activity:</strong> Compare new actions against baseline</li>
            <li><strong>Score Deviations:</strong> Assign anomaly score based on severity</li>
            <li><strong>Alert & Log:</strong> Record anomalies for security review</li>
          </ol>
        </div>
      </div>
    </div>
  );
}
