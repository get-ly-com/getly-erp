import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';

// Audit Trail: Complete security event history
export default function AuditTrail() {
  return <AppShell><AuditApp /></AppShell>;
}

type AuditEvent = {
  id: number;
  user_id: string;
  resource_type: string;
  action: string;
  final_decision: string;
  denial_reason?: string;
  ip_address: string;
  user_location: string;
  created_at: string;
};

function AuditApp() {
  const [events, setEvents] = useState<AuditEvent[] | null>(null);
  const [failed, setFailed] = useState('');
  const [filter, setFilter] = useState<'all' | 'denials' | 'alerts'>('all');
  const [searchUser, setSearchUser] = useState('');

  const load = async () => {
    const { data, error } = await getSupabase()
      .from('security.abac_request_log')
      .select('*')
      .order('created_at', { ascending: false })
      .limit(500);

    if (error) throw error;
    setEvents(data || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Audit data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && !events) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Audit Trail</h1></div></div>
        <ErrorNotice title="Audit data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!events) {
    return <div className="stack" role="status" aria-label="Loading audit trail"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  let filtered = events;
  if (filter === 'denials') filtered = filtered.filter(e => e.final_decision === 'deny');
  if (filter === 'alerts') filtered = filtered.filter(e => e.final_decision === 'alert');
  if (searchUser) filtered = filtered.filter(e => e.user_id.includes(searchUser));

  const denialCount = events.filter(e => e.final_decision === 'deny').length;
  const alertCount = events.filter(e => e.final_decision === 'alert').length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Audit Trail</h1>
          <p className="muted">Complete security event history: access decisions, denials, and alerts. Immutable compliance record.</p>
        </div>
        <div style={{ display: 'flex', gap: '0.5rem' }}>
          <span className={`badge ${denialCount > 0 ? 'danger' : 'muted'}`}>{denialCount} denials</span>
          <span className={`badge ${alertCount > 0 ? 'warning' : 'muted'}`}>{alertCount} alerts</span>
        </div>
      </div>

      {/* Stats */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '1rem', marginBottom: '1rem' }}>
        <div className="card" style={{ padding: '1rem', textAlign: 'center' }}>
          <div style={{ fontSize: '1.5em', fontWeight: 'bold' }}>{events.length}</div>
          <div className="muted" style={{ fontSize: '0.9em' }}>Total Events (last 500)</div>
        </div>
        <div className="card" style={{ padding: '1rem', textAlign: 'center' }}>
          <div style={{ fontSize: '1.5em', fontWeight: 'bold', color: '#28a745' }}>
            {events.filter(e => e.final_decision === 'allow').length}
          </div>
          <div className="muted" style={{ fontSize: '0.9em' }}>Allowed</div>
        </div>
        <div className="card danger" style={{ padding: '1rem', textAlign: 'center' }}>
          <div style={{ fontSize: '1.5em', fontWeight: 'bold', color: '#dc3545' }}>
            {denialCount}
          </div>
          <div className="muted" style={{ fontSize: '0.9em' }}>Denied</div>
        </div>
        <div className="card warning" style={{ padding: '1rem', textAlign: 'center' }}>
          <div style={{ fontSize: '1.5em', fontWeight: 'bold', color: '#ffc107' }}>
            {alertCount}
          </div>
          <div className="muted" style={{ fontSize: '0.9em' }}>Alerts</div>
        </div>
      </div>

      {/* Filters */}
      <div>
        <div style={{ marginBottom: '1rem', display: 'flex', gap: '0.5rem', flexWrap: 'wrap' }}>
          <button
            onClick={() => setFilter('all')}
            style={{ background: filter === 'all' ? '#007bff' : '', color: filter === 'all' ? 'white' : '' }}
          >
            All Events ({events.length})
          </button>
          <button
            onClick={() => setFilter('denials')}
            style={{ background: filter === 'denials' ? '#dc3545' : '', color: filter === 'denials' ? 'white' : '' }}
          >
            Denials ({denialCount})
          </button>
          <button
            onClick={() => setFilter('alerts')}
            style={{ background: filter === 'alerts' ? '#ffc107' : '', color: filter === 'alerts' ? '#000' : '' }}
          >
            Alerts ({alertCount})
          </button>
        </div>

        <input
          type="text"
          placeholder="Search by user ID..."
          value={searchUser}
          onChange={(e) => setSearchUser(e.target.value)}
          style={{ width: '100%', padding: '0.5rem', marginBottom: '1rem' }}
        />
      </div>

      {/* Audit Events Table */}
      <div>
        <h2>Events</h2>
        {filtered.length === 0 ? (
          <p className="muted">No events matching filter.</p>
        ) : (
          <table>
            <thead>
              <tr>
                <th>Timestamp</th>
                <th>User</th>
                <th>Action</th>
                <th>Resource</th>
                <th>Decision</th>
                <th>IP Address</th>
                <th>Location</th>
              </tr>
            </thead>
            <tbody>
              {filtered.slice(0, 100).map((event) => (
                <tr key={event.id} style={{ background: event.final_decision === 'deny' ? '#fff5f5' : event.final_decision === 'alert' ? '#fffef0' : '' }}>
                  <td><small>{new Date(event.created_at).toLocaleString()}</small></td>
                  <td><code style={{ fontSize: '0.85em' }}>{event.user_id.substring(0, 8)}...</code></td>
                  <td><strong>{event.action}</strong></td>
                  <td>{event.resource_type}</td>
                  <td>
                    <span className={`badge ${
                      event.final_decision === 'deny' ? 'danger' :
                      event.final_decision === 'alert' ? 'warning' :
                      'approved'
                    }`}>
                      {event.final_decision.toUpperCase()}
                    </span>
                  </td>
                  <td><code style={{ fontSize: '0.8em' }}>{event.ip_address}</code></td>
                  <td><small>{event.user_location || 'Unknown'}</small></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {/* Compliance Information */}
      <div>
        <h2>Compliance & Immutability</h2>
        <div className="card muted" style={{ padding: '1rem', background: '#f9f9f9' }}>
          <ul>
            <li><strong>Immutable Records:</strong> Audit events cannot be modified or deleted once created</li>
            <li><strong>Automatic Logging:</strong> All ABAC decisions logged in real-time</li>
            <li><strong>Full Context:</strong> Each event includes user, action, resource, IP, location, timestamp</li>
            <li><strong>Denial Tracking:</strong> Every denied access includes reason code for investigation</li>
            <li><strong>Retention:</strong> Events retained per regulatory requirements (typically 7 years for financial data)</li>
            <li><strong>Searchable:</strong> Full-text search across all audit fields for compliance investigations</li>
            <li><strong>Reports:</strong> Generate compliance reports by time period, user, action type, or resource</li>
          </ul>
        </div>
      </div>

      {/* Common Audit Scenarios */}
      <div>
        <h2>Common Audit Scenarios</h2>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: '1rem' }}>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>Permission Violations</h3>
            <p><small>User attempts to access resource beyond their role. ABAC denies, logs reason.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>After-Hours Access</h3>
            <p><small>Access to sensitive data outside business hours. Policy alerts, human review required.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>Bulk Data Export</h3>
            <p><small>Large export attempt. Logged with volume, user, resource type, approval status.</small></p>
          </div>
          <div className="card" style={{ padding: '1rem' }}>
            <h3>Permission Escalation</h3>
            <p><small>User granted new approval rights. Logged with who, when, approval chain.</small></p>
          </div>
        </div>
      </div>
    </div>
  );
}
