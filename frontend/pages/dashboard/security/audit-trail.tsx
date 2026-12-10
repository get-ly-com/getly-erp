import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills } from '@/components/AccountingKit';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

// Audit trail: every access decision, denial and alert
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

const SHOWN = 100;
const shortId = (id: string) => `${id.substring(0, 8)}…`;
const dateTime = (value: string) => new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'medium' });

const DECISION: Record<string, { badge: string; label: string }> = {
  allow: { badge: 'active', label: 'Allowed' },
  deny: { badge: 'failed', label: 'Denied' },
  alert: { badge: 'pending', label: 'Alert' }
};
const decision = (value: string) => DECISION[value] || { badge: 'info', label: value };

const COMPLIANCE = [
  ['Cannot be changed', 'events can’t be edited or deleted once written'],
  ['Logged as it happens', 'every access decision is recorded in real time'],
  ['Full context', 'each event keeps the user, action, record type, IP, location and time'],
  ['Denials explained', 'every denied request keeps the reason, for investigation'],
  ['Kept for the long term', 'events are retained to meet record-keeping rules (often 7 years for financial data)']
];

const SCENARIOS = [
  ['Out-of-role access', 'Someone tries to open records beyond their role. The request is denied and the reason logged.'],
  ['After-hours access', 'Sensitive data is opened outside business hours. A policy raises an alert for a person to review.'],
  ['Bulk export', 'A large export is attempted. The volume, user, record type and approval status are logged.'],
  ['New approval rights', 'Someone is given approval rights. Who, when and which approval chain are logged.']
];

function AuditApp() {
  const [events, setEvents] = useState<AuditEvent[] | null>(null);
  const [failed, setFailed] = useState('');
  const [filter, setFilter] = useState<'all' | 'denials' | 'alerts'>('all');
  const [searchUser, setSearchUser] = useState('');

  const load = async () => {
    setEvents(await rpc<AuditEvent[]>('grc', 'zt_request_log', { p_limit: 500 }));
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Audit data didn\'t load.'));
  };

  useEffect(retry, []);

  if (failed && !events) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Audit trail</h1></div></div>
        <ErrorNotice title="Audit data didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!events) {
    return <div className="stack" role="status" aria-label="Loading audit trail"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const term = searchUser.trim().toLowerCase();
  let filtered = events;
  if (filter === 'denials') filtered = filtered.filter((e) => e.final_decision === 'deny');
  if (filter === 'alerts') filtered = filtered.filter((e) => e.final_decision === 'alert');
  if (term) filtered = filtered.filter((e) => `${e.user_id} ${e.action} ${e.resource_type} ${e.ip_address || ''}`.toLowerCase().includes(term));

  const denialCount = events.filter((e) => e.final_decision === 'deny').length;
  const alertCount = events.filter((e) => e.final_decision === 'alert').length;
  const allowCount = events.filter((e) => e.final_decision === 'allow').length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Audit trail</h1>
          <p className="muted">Every access decision, denial and alert. This record can’t be changed, so it stands up in a compliance review.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Events (latest 500)</div><div className="stat-value">{events.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Allowed</div><div className={`stat-value ${a.yes}`}>{allowCount.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Denied</div><div className={`stat-value ${denialCount ? a.no : ''}`}>{denialCount.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Alerts</div><div className="stat-value">{alertCount.toLocaleString()}</div></div>
      </div>

      <section className="card stack">
        <h2>Events</h2>
        {events.length === 0 ? (
          <EmptyState compact icon="clock" title="No events yet" line="Each access decision is written here as soon as someone opens, changes or exports a protected record." />
        ) : (
          <>
            <div className={a.row}>
              <label>
                Search
                <input type="search" aria-label="Search events" placeholder="User ID, action, record type or IP" value={searchUser} onChange={(e) => setSearchUser(e.target.value)} />
              </label>
            </div>
            <FilterPills<'all' | 'denials' | 'alerts'>
              label="Filter by decision"
              value={filter}
              onChange={setFilter}
              options={[
                { id: 'all', label: 'All', count: events.length },
                { id: 'denials', label: 'Denied', count: denialCount },
                { id: 'alerts', label: 'Alerts', count: alertCount }
              ]}
            />
            {filtered.length === 0
              ? <EmptyState compact icon="search" title="No matching events" line="Try another filter or search." />
              : <EventTable rows={filtered} />}
          </>
        )}
      </section>

      <div className="stats">
        <section className="card">
          <h2>Compliance</h2>
          <ul>{COMPLIANCE.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ul>
        </section>
        <section className="card">
          <h2>What you will see here</h2>
          <ul>{SCENARIOS.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ul>
        </section>
      </div>
    </div>
  );
}

function EventTable({ rows }: { rows: AuditEvent[] }) {
  return (
    <>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Time</th>
              <th>User</th>
              <th>Action</th>
              <th>Record type</th>
              <th>Decision</th>
              <th>IP address</th>
              <th>Location</th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, SHOWN).map((event) => (
              <tr key={event.id}>
                <td className="small">{dateTime(event.created_at)}</td>
                <td><code title={event.user_id}>{shortId(event.user_id)}</code></td>
                <td><strong>{event.action}</strong></td>
                <td>{event.resource_type.replace(/_/g, ' ')}</td>
                <td>
                  <span className={`badge ${decision(event.final_decision).badge}`} title={event.denial_reason || undefined}>{decision(event.final_decision).label}</span>
                  {event.denial_reason && <div className="muted small">{event.denial_reason}</div>}
                </td>
                <td><code className="small">{event.ip_address || '-'}</code></td>
                <td className="small">{event.user_location || 'Unknown'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > SHOWN && <p className="muted small">Showing the latest {SHOWN} of {rows.length.toLocaleString()}. Search or filter to narrow the list.</p>}
    </>
  );
}
