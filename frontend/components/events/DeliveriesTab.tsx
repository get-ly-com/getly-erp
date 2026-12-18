import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { dateTime } from '@/components/IntegrationsNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { Connection, Delivery, DeliveryStatus, STATUS_LABEL } from './types';

const MAX_REPLAY = 200;

// Every delivery across all connections. Failed is the default view: the "what went wrong" inbox.
export default function DeliveriesTab({ connections, subscriptionId, onReplayed }: {
  connections: Connection[];
  subscriptionId: string;
  onReplayed: () => Promise<void>;
}) {
  const [status, setStatus] = useState<DeliveryStatus | ''>(subscriptionId ? '' : 'failed');
  const [subscription, setSubscription] = useState(subscriptionId);
  const [rows, setRows] = useState<Delivery[] | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [open, setOpen] = useState<Delivery | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setRows(await rpc<Delivery[]>('core', 'bus_deliveries', {
        p_status: status || null, p_subscription: subscription || null, p_event_type: null, p_limit: 200
      }));
      setPicked([]);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [status, subscription]);

  useEffect(() => { setSubscription(subscriptionId); setStatus(subscriptionId ? '' : 'failed'); }, [subscriptionId]);
  useEffect(() => { setRows(null); load(); }, [load]);

  const replay = (ids: string[]) => run(async () => {
    try {
      const done = await rpc<{ queued: number; skipped: number }>('core', 'bus_replay_many', { p_deliveries: ids });
      toast.success(`${done.queued} sent again`, { detail: done.skipped ? `${done.skipped} could not be (connection off or still sending).` : 'They go out within a minute.' });
      await load();
      await onReplayed();
    } catch (err: any) {
      toast.error('Not sent again', { detail: err.message });
    }
  });

  const finished = (rows || []).filter((r) => r.status === 'failed' || r.status === 'skipped' || r.status === 'delivered');
  const allPicked = finished.length > 0 && finished.every((r) => picked.includes(r.id));
  const togglePick = (id: string) => setPicked(picked.includes(id) ? picked.filter((x) => x !== id) : [...picked, id]);

  return (
    <div className="stack">
      <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Status
          <select value={status} onChange={(e) => setStatus(e.target.value as DeliveryStatus | '')}>
            <option value="">All</option>
            {(Object.keys(STATUS_LABEL) as DeliveryStatus[]).map((s) => <option key={s} value={s}>{STATUS_LABEL[s].label}</option>)}
          </select>
        </label>
        <label>Connection
          <select value={subscription} onChange={(e) => setSubscription(e.target.value)}>
            <option value="">All connections</option>
            {connections.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <button onClick={() => load()} disabled={busy}>Refresh</button>
        <button className="primary" disabled={busy || picked.length === 0 || picked.length > MAX_REPLAY} onClick={() => replay(picked)}>
          Send {picked.length || ''} again
        </button>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {rows === null && !error && <SkeletonTable />}
      {rows && (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th><input type="checkbox" aria-label="Choose every finished delivery" checked={allPicked}
                  onChange={() => setPicked(allPicked ? [] : finished.slice(0, MAX_REPLAY).map((r) => r.id))} /></th>
                <th>Event</th><th>Connection</th><th>Status</th><th>Answer</th><th>When</th><th />
              </tr>
            </thead>
            <tbody>
              {rows.length === 0 && (
                <tr><td colSpan={7}><EmptyState compact icon="inbox"
                  title={status === 'failed' ? 'Nothing failed' : 'No deliveries'}
                  line={status === 'failed' ? 'Every event reached its system.' : 'Deliveries show here once events are sent.'} /></td></tr>
              )}
              {rows.map((r) => (
                <tr key={r.id}>
                  <td><input type="checkbox" aria-label={`Choose ${r.event_type} from ${dateTime(r.created_at)}`}
                    disabled={!finished.includes(r)} checked={picked.includes(r.id)} onChange={() => togglePick(r.id)} /></td>
                  <td className="small"><code>{r.event_type}</code>{r.replay && <span className="badge" style={{ marginLeft: 6 }}>Sent again</span>}</td>
                  <td className="small">{r.subscription_name}</td>
                  <td>
                    <span className={`badge ${STATUS_LABEL[r.status].badge}`}>{STATUS_LABEL[r.status].label}</span>
                    {r.last_error && <div className="muted small">{r.last_error}</div>}
                    {r.next_attempt_at && <div className="muted small">Next try {dateTime(r.next_attempt_at)}</div>}
                  </td>
                  <td className="small">{r.status_code ?? '—'}{r.duration_ms != null && <span className="muted"> · {r.duration_ms} ms</span>}</td>
                  <td className="small">{dateTime(r.created_at)}</td>
                  <td><button onClick={() => setOpen(r)}>Open</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {open && <DeliveryDetail delivery={open} busy={busy} onReplay={() => { replay([open.id]); setOpen(null); }} onClose={() => setOpen(null)} />}
    </div>
  );
}

function DeliveryDetail({ delivery, busy, onReplay, onClose }: { delivery: Delivery; busy: boolean; onReplay: () => void; onClose: () => void }) {
  const canReplay = delivery.status === 'failed' || delivery.status === 'skipped' || delivery.status === 'delivered';
  return (
    <Modal title={`${delivery.event_type} to ${delivery.subscription_name}`} onClose={onClose} wide>
      <dl className="small">
        <dt>Status</dt><dd>{STATUS_LABEL[delivery.status].label} after {delivery.attempts} of {delivery.max_attempts} tries</dd>
        <dt>Idempotency key</dt><dd><code>{delivery.idempotency_key}</code></dd>
        <dt>Record</dt><dd>{delivery.entity_table} <code>{delivery.entity_id}</code></dd>
        <dt>Happened</dt><dd>{dateTime(delivery.occurred_at)}</dd>
        {delivery.last_error && (<><dt>Problem</dt><dd>{delivery.last_error}</dd></>)}
      </dl>
      <h3>What we sent</h3>
      <pre style={{ maxHeight: 260, overflow: 'auto' }}>{delivery.request_body ? JSON.stringify(delivery.request_body, null, 2) : 'Not sent yet.'}</pre>
      <h3>What your system answered{delivery.status_code ? ` (${delivery.status_code})` : ''}</h3>
      <pre style={{ maxHeight: 200, overflow: 'auto' }}>{delivery.response_body || 'No answer body.'}</pre>
      <div className="form-actions">
        <button type="button" onClick={onClose}>Close</button>
        {canReplay && <button className="primary" disabled={busy} onClick={onReplay}>Send again</button>}
      </div>
    </Modal>
  );
}
