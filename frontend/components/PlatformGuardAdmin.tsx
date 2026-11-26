import { useCallback, useEffect, useState } from 'react';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Platform admin: customers' on-premises installs (migration 1581). Each box checks in, reports tamper events and
// gets a short-lived licence. Revoking makes the box destroy its code copy at its next check-in; data is never touched.
type Install = { id: string; customer: string; watermark: string; status: string; fingerprint: string | null; last_seen: string;
  first_seen: string; last_ip: string | null; checkin_minutes: number; grace_hours: number; silent_alerted: boolean; alerts_24h: number };
type GuardEvent = { id: number; install_id: string; layer: number; kind: string; severity: string; detail: Record<string, unknown>; ip: string | null; at: string };

const call = <T,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);
const when = (iso: string) => new Date(iso).toLocaleString();
const TONE: Record<string, string> = { critical: 'var(--danger, #c0392b)', high: 'var(--warning, #d68910)', warn: 'var(--muted, #888)', info: 'var(--muted, #888)' };

export default function PlatformGuardAdmin() {
  const [installs, setInstalls] = useState<Install[] | null>(null);
  const [events, setEvents] = useState<GuardEvent[]>([]);
  const [focus, setFocus] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [i, e] = await Promise.all([call<Install[]>('platform_guard_installs'), call<GuardEvent[]>('platform_guard_events', { p_install: focus, p_limit: 200 })]);
      setInstalls(i || []); setEvents(e || []);
    } catch (err: any) { toast.error(err.message); setInstalls([]); }
  }, [focus]);
  useEffect(() => { load(); }, [load]);

  const setStatus = (i: Install, status: 'active' | 'revoked') => run(async () => {
    const ok = await confirmDialog(status === 'revoked'
      ? `Revoke ${i.customer} (${i.id})? At its next check-in the box destroys its copy of the code. Their data stays intact.`
      : `Restore ${i.id}? A box that already destroyed its code needs a fresh package.`);
    if (!ok) return;
    try { await call('platform_guard_set_status', { p_install: i.id, p_status: status }); toast.success(status === 'revoked' ? 'Revoked' : 'Restored'); await load(); }
    catch (err: any) { toast.error(err.message); }
  });

  if (installs === null) return <div className="stack" role="status" aria-label="Loading"><Skeleton width="100%" height={160} /></div>;

  return (
    <div className="stack">
      <div className="card">
        <h2 style={{ marginTop: 0 }}>On-premises installs</h2>
        <p className="muted small">High and critical events are also emailed to every platform admin. A box that misses two check-ins raises a “silent” alert.</p>
        {installs.length === 0 ? <p className="muted">No on-premises installs yet. Build one with scripts/onprem/release.mjs.</p> : (
          <div className="table-wrap"><table className="table">
            <thead><tr><th>Customer</th><th>Install</th><th>Status</th><th>Last check-in</th><th className="num">Alerts 24h</th><th /></tr></thead>
            <tbody>{installs.map((i) => (
              <tr key={i.id}>
                <td>{i.customer}</td>
                <td><button className="link" onClick={() => setFocus(focus === i.id ? null : i.id)}>{i.id}</button></td>
                <td>{i.status}{i.silent_alerted ? ' · silent' : ''}</td>
                <td>{when(i.last_seen)}{i.last_ip ? <span className="muted small"> · {i.last_ip}</span> : null}</td>
                <td className="num" style={{ color: i.alerts_24h ? TONE.critical : undefined }}>{i.alerts_24h}</td>
                <td>{i.status === 'active'
                  ? <button className="small danger" disabled={busy} onClick={() => setStatus(i, 'revoked')}>Revoke</button>
                  : <button className="small ghost" disabled={busy} onClick={() => setStatus(i, 'active')}>Restore</button>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </div>
      <div className="card">
        <h2 style={{ marginTop: 0 }}>Events{focus ? ` · ${focus}` : ''}</h2>
        {events.length === 0 ? <p className="muted">Nothing recorded.</p> : (
          <div className="table-wrap"><table className="table">
            <thead><tr><th>When</th><th>Install</th><th>Layer</th><th>Event</th><th>Severity</th><th>Detail</th></tr></thead>
            <tbody>{events.map((e) => (
              <tr key={e.id}>
                <td>{when(e.at)}</td><td>{e.install_id}</td><td className="num">{e.layer}</td><td>{e.kind}</td>
                <td style={{ color: TONE[e.severity], fontWeight: e.severity === 'critical' ? 600 : undefined }}>{e.severity}</td>
                <td className="small"><code>{JSON.stringify(e.detail)}</code>{e.ip ? <span className="muted"> · {e.ip}</span> : null}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </div>
    </div>
  );
}
