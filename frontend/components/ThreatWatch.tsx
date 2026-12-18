import { useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

// Threat watch (migration 8600): rule-based alerts about risky sign-ins, exports, deletes and access changes.
// Shown at the top of Security > Behaviour anomalies to owners, admins and compliance officers.

type Severity = 'high' | 'medium' | 'low';
type Status = 'open' | 'acknowledged' | 'dismissed';

type Alert = {
  id: number;
  rule: string;
  severity: Severity;
  user_id: string | null;
  email: string | null;
  title: string;
  what: string;
  why: string;
  happened_at: string;
  status: Status;
  status_note: string | null;
  status_at: string | null;
  status_by_email: string | null;
};

type Watch = {
  alerts: Alert[];
  open: Record<Severity, number>;
  last_run_at: string | null;
  sign_ins_30d: number;
};

const SEVERITY_BADGE: Record<Severity, string> = { high: 'failed', medium: 'pending', low: 'inactive' };
const SEVERITY_LABEL: Record<Severity, string> = { high: 'High', medium: 'Medium', low: 'Low' };
const STATUS_LABEL: Record<Status, string> = { open: 'Open', acknowledged: 'Acknowledged', dismissed: 'Dismissed' };
const SHOWN = 50;

const RULES = [
  ['Sign-in from a new country', 'not seen in the person’s sign-ins over the 90 days before (needs 5 earlier sign-ins)'],
  ['Sign-in at an unusual hour', 'no sign-in within an hour of it in the 30 days before (needs 10 earlier sign-ins)'],
  ['Sign-ins too far apart, too fast', 'two places 500 km or more apart, faster than a plane; or two countries within an hour'],
  ['Many failed sign-ins', '5 or more wrong passwords in an hour; high at 15, or when a sign-in then works from a new address'],
  ['Large data export', '500+ rows and over 3 times the person’s usual export; high over 10 times'],
  ['Many records deleted', '50 or more deletes in an hour; high at 200'],
  ['Access raised', 'someone made owner or admin, emergency access, or a person raising their own access']
];

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

export default function ThreatWatch() {
  const [watch, setWatch] = useState<Watch | null>(null);
  const [failed, setFailed] = useState('');
  const [filter, setFilter] = useState<Status | ''>('open');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');

  const load = async (status: Status | '' = filter) => {
    setWatch(await rpc<Watch>('grc', 'threat_watch', { p_status: status || null }));
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Threat watch didn\'t load.'));
  };

  useEffect(retry, []);

  const changeFilter = (status: Status | '') => {
    setFilter(status);
    load(status).catch((err) => setFailed(err.message || 'Threat watch didn\'t load.'));
  };

  const checkNow = async () => {
    setBusy(true);
    setMessage('');
    try {
      const result = await rpc<{ new_alerts: number }>('grc', 'threat_watch_run');
      setMessage(result.new_alerts > 0 ? `${result.new_alerts} new alert(s) found.` : 'Checked the last 7 days. Nothing new.');
      await load();
    } catch (err: any) {
      setMessage(err.message || 'The check didn\'t run.');
    } finally {
      setBusy(false);
    }
  };

  const setStatus = async (alert: Alert, status: Status) => {
    setBusy(true);
    setMessage('');
    try {
      await rpc('grc', 'threat_watch_set_status', { p_id: alert.id, p_status: status });
      await load();
    } catch (err: any) {
      setMessage(err.message || 'That didn\'t save.');
    } finally {
      setBusy(false);
    }
  };

  if (failed && !watch) return <ErrorNotice title="Threat watch didn't load" message={failed} onRetry={retry} />;
  if (!watch) return <div role="status" aria-label="Loading threat watch"><Skeleton width="100%" height={120} /></div>;

  const openTotal = watch.open.high + watch.open.medium + watch.open.low;

  return (
    <section className="card stack" aria-labelledby="threat-watch-title">
      <div className="page-head">
        <div>
          <h2 id="threat-watch-title">Threat watch</h2>
          <p className="muted small">
            Risky sign-ins, big exports, mass deletes and raised access, each with the reason it was flagged.
            Checked every 15 minutes{watch.last_run_at ? `, last at ${when(watch.last_run_at)}` : ''}.
          </p>
        </div>
        <button type="button" className="btn primary" onClick={checkNow} disabled={busy}>{busy ? 'Checking…' : 'Check now'}</button>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Open, high</div><div className={`stat-value ${watch.open.high > 0 ? a.no : ''}`}>{watch.open.high.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Open, medium</div><div className="stat-value">{watch.open.medium.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Open, low</div><div className="stat-value">{watch.open.low.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Sign-ins recorded (30 days)</div><div className="stat-value">{watch.sign_ins_30d.toLocaleString()}</div></div>
      </div>

      {watch.sign_ins_30d === 0 && (
        <p className="muted small">No sign-ins recorded yet, so the sign-in rules have nothing to compare. They start working as people sign in.</p>
      )}
      {message && <p className="small" role="status">{message}</p>}

      <div className={a.row}>
        <label>
          Show
          <select value={filter} onChange={(e) => changeFilter(e.target.value as Status | '')}>
            <option value="open">Open ({openTotal.toLocaleString()})</option>
            <option value="acknowledged">Acknowledged</option>
            <option value="dismissed">Dismissed</option>
            <option value="">All</option>
          </select>
        </label>
      </div>

      {watch.alerts.length === 0
        ? <EmptyState compact tone="done" icon="check" title={filter === 'open' ? 'No open alerts' : 'No alerts here'} line="Anything risky that the rules below catch will show up here." />
        : <AlertTable rows={watch.alerts} busy={busy} onStatus={setStatus} />}

      <details>
        <summary>What gets flagged</summary>
        <ul>{RULES.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ul>
        <p className="muted small">Times are UTC. Country and position come from the sign-in’s internet address, so a VPN can trigger a false alarm.</p>
      </details>
    </section>
  );
}

function AlertTable({ rows, busy, onStatus }: { rows: Alert[]; busy: boolean; onStatus: (alert: Alert, status: Status) => void }) {
  return (
    <>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Severity</th>
              <th>Person</th>
              <th>What happened</th>
              <th>Why flagged</th>
              <th>When</th>
              <th>Status</th>
              <th aria-label="Actions" />
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, SHOWN).map((alert) => (
              <tr key={alert.id}>
                <td><span className={`badge ${SEVERITY_BADGE[alert.severity]}`}>{SEVERITY_LABEL[alert.severity]}</span></td>
                <td className="small">{alert.email || (alert.user_id ? <code title={alert.user_id}>{alert.user_id.substring(0, 8)}…</code> : 'Unknown')}</td>
                <td className="small wrap"><strong>{alert.title}</strong><br />{alert.what}</td>
                <td className="small wrap">{alert.why}</td>
                <td className="small">{when(alert.happened_at)}</td>
                <td className="small" title={alert.status_note || undefined}>
                  {STATUS_LABEL[alert.status]}
                  {alert.status_by_email && alert.status !== 'open' ? <><br /><span className="muted">by {alert.status_by_email}</span></> : null}
                </td>
                <td>
                  {alert.status === 'open' ? (
                    <>
                      <button type="button" className="btn ghost" disabled={busy} onClick={() => onStatus(alert, 'acknowledged')}>Acknowledge</button>
                      <button type="button" className="btn ghost" disabled={busy} onClick={() => onStatus(alert, 'dismissed')}>Dismiss</button>
                    </>
                  ) : (
                    <button type="button" className="btn ghost" disabled={busy} onClick={() => onStatus(alert, 'open')}>Reopen</button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > SHOWN && <p className="muted small">Showing the latest {SHOWN} of {rows.length.toLocaleString()}.</p>}
    </>
  );
}
