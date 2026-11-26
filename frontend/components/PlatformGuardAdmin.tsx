import { FormEvent, useCallback, useEffect, useState } from 'react';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Platform admin: customers' on-premises installs (migration 1581). Each box checks in, reports tamper events and
// gets a short-lived licence. Revoking makes the box destroy its code copy at its next check-in; data is never touched.
type Install = { id: string; customer: string; watermark: string; status: string; fingerprint: string | null; last_seen: string;
  first_seen: string; last_ip: string | null; checkin_minutes: number; grace_hours: number; silent_alerted: boolean; alerts_24h: number;
  measurement: string | null; cvm_product: string | null };
type Image = { install_id: string; measurement: string; added_at: string };
type GuardEvent = { id: number; install_id: string; layer: number; kind: string; severity: string; detail: Record<string, unknown>; ip: string | null; at: string };

const call = <T,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);
const when = (iso: string) => new Date(iso).toLocaleString();
const TONE: Record<string, string> = { critical: 'var(--danger, #c0392b)', high: 'var(--warning, #d68910)', warn: 'var(--muted, #888)', info: 'var(--muted, #888)' };

export default function PlatformGuardAdmin() {
  const [installs, setInstalls] = useState<Install[] | null>(null);
  const [events, setEvents] = useState<GuardEvent[]>([]);
  const [focus, setFocus] = useState<string | null>(null);
  const [images, setImages] = useState<Image[]>([]);
  const [approve, setApprove] = useState({ install: '', measurement: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [i, e, im] = await Promise.all([call<Install[]>('platform_guard_installs'), call<GuardEvent[]>('platform_guard_events', { p_install: focus, p_limit: 200 }), call<Image[]>('platform_guard_images')]);
      setInstalls(i || []); setEvents(e || []); setImages(im || []);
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

  const submitImage = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('platform_guard_approve_image', { p_install: approve.install.trim(), p_measurement: approve.measurement.trim() });
        toast.success('Image approved'); setApprove({ install: '', measurement: '' }); await load();
      } catch (err: any) { toast.error(err.message); }
    });
  };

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
                <td>{i.status}{i.silent_alerted ? ' · silent' : ''}{i.measurement ? <span className="muted small" title={i.measurement}> · CVM {i.cvm_product} {i.measurement.slice(0, 8)}…</span> : null}</td>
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
        <h2 style={{ marginTop: 0 }}>Approved confidential-VM images</h2>
        <p className="muted small">Paste the measurement printed by onprem/image/build.sh. Once an install has approved images, only those get the code key; until then its first boot pins the image it runs.</p>
        <form onSubmit={submitImage} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
          <label>Install id<input value={approve.install} onChange={(e) => setApprove({ ...approve, install: e.target.value })} placeholder="acme-holdings-1a2b3c4d" required /></label>
          <label style={{ flex: '1 1 320px' }}>Measurement (96 hex)<input value={approve.measurement} onChange={(e) => setApprove({ ...approve, measurement: e.target.value })} pattern="[0-9a-fA-F]{96}" required /></label>
          <button className="primary" disabled={busy}>Approve image</button>
        </form>
        {images.length > 0 && (
          <div className="table-wrap"><table className="table">
            <thead><tr><th>Install</th><th>Measurement</th><th>Approved</th></tr></thead>
            <tbody>{images.map((im) => <tr key={im.install_id + im.measurement}><td>{im.install_id}</td><td className="small"><code>{im.measurement}</code></td><td>{when(im.added_at)}</td></tr>)}</tbody>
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
