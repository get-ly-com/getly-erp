import { FormEvent, Fragment, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { IntegrationsLoading, OnlyManagers, dateTime } from '@/components/IntegrationsNav';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { plainError } from '@/lib/plainError';
import useSubmit from '@/lib/useSubmit';

// Event subscriptions on the database's event log (core.events): each one sends matching events to a
// built-in action or to one of the company's webhooks, keeps a delivery log, retries with backoff and can replay.

type Sub = {
  id: string; name: string; event_types: string[]; target: 'handler' | 'webhook'; handler: string | null; webhook_id: string | null;
  enabled: boolean; handler_label: string | null; webhook_name: string | null; webhook_enabled: boolean | null;
  waiting: number; delivered_7: number; failed_7: number; last_at: string | null;
};

export default function EventBusPanel() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [editing, setEditing] = useState<Sub | 'new' | null>(null);
  const [log, setLog] = useState<Sub | null>(null);
  const [replay, setReplay] = useState<Sub | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('core', 'bus_overview'));
      setError('');
    } catch (err: any) {
      if (err?.status === 501) setOff(true);
      else setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  if (off) return <div className="card"><EmptyState compact icon="integrations" title="Not switched on yet" line="Event subscriptions appear here once they are set up." /></div>;
  if (!data) return error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />;
  if (!data.is_manager) return <OnlyManagers />;

  const subs: Sub[] = data.subscriptions || [];

  const save = (form: { name: string; types: string[]; handler: string | null; webhook: string | null; enabled: boolean }) => run(async () => {
    try {
      await rpc('core', 'bus_save', {
        p_id: editing && editing !== 'new' ? editing.id : null, p_name: form.name, p_types: form.types,
        p_handler: form.handler, p_webhook: form.webhook, p_enabled: form.enabled
      });
      toast.success('Subscription saved', { detail: 'New events are picked up within a minute.' });
      setEditing(null);
      await load();
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  const remove = async (sub: Sub) => {
    if (!(await confirmDialog(`Delete "${sub.name}" and its delivery log?`))) return;
    run(async () => {
      try {
        await rpc('core', 'bus_delete', { p_id: sub.id });
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <div className="page-head">
        <p className="muted" style={{ maxWidth: 720 }}>
          The books write an event when an invoice, bill, payment, purchase order, quote, order, field job or stock alert changes.
          A subscription sends the events you pick to a built-in action or to one of your webhooks. Failed deliveries are tried again
          after 1 minute, 5 minutes, 30 minutes, 2 hours and 12 hours. Each event carries the same idempotency key every time it is sent,
          so your system can ignore copies it already handled.
        </p>
        <button className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={15} />Add subscription</button>
      </div>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Name</th><th>Events</th><th>Sends to</th><th>Last 7 days</th><th /></tr></thead>
          <tbody>
            {subs.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="integrations" title="No subscriptions yet"
              line="Add one to tell your team, check records or send events to a webhook." /></td></tr>}
            {subs.map((sub) => (
              <tr key={sub.id}>
                <td><strong>{sub.name}</strong><div>{sub.enabled ? <span className="badge active">On</span> : <span className="badge inactive">Off</span>}</div></td>
                <td className="small" style={{ fontFamily: 'var(--font-mono)' }}>{sub.event_types.join(', ')}</td>
                <td>
                  {sub.target === 'handler' ? sub.handler_label : `Webhook: ${sub.webhook_name}`}
                  {sub.target === 'webhook' && sub.webhook_enabled === false && <div className="muted small">The webhook is turned off</div>}
                </td>
                <td className="small">
                  {sub.delivered_7} delivered, {sub.failed_7} failed{sub.waiting ? `, ${sub.waiting} waiting` : ''}
                  {sub.last_at && <div className="muted">Last {dateTime(sub.last_at)}</div>}
                </td>
                <td>
                  <div className="row-actions">
                    <button onClick={() => setLog(sub)}>Log</button>
                    <button onClick={() => setReplay(sub)} disabled={!sub.enabled}>Replay</button>
                    <button onClick={() => setEditing(sub)}>Edit</button>
                    <button disabled={busy} onClick={() => remove(sub)}>Delete</button>
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {editing && <SubForm sub={editing === 'new' ? null : editing} data={data} busy={busy} onSave={save} onClose={() => setEditing(null)} />}
      {log && <BusLog sub={log} onClose={() => { setLog(null); load(); }} />}
      {replay && <ReplayRange sub={replay} onClose={() => { setReplay(null); load(); }} />}
    </div>
  );
}

function SubForm({ sub, data, busy, onSave, onClose }: {
  sub: Sub | null; data: any; busy: boolean;
  onSave: (form: { name: string; types: string[]; handler: string | null; webhook: string | null; enabled: boolean }) => void;
  onClose: () => void;
}) {
  const seen: string[] = (data.event_types || []).map((t: any) => t.type);
  const [name, setName] = useState(sub?.name || '');
  const [types, setTypes] = useState<string[]>(sub?.event_types || []);
  const [extra, setExtra] = useState('');
  const [target, setTarget] = useState<'handler' | 'webhook'>(sub?.target || 'handler');
  const [handler, setHandler] = useState(sub?.handler || data.handlers?.[0]?.key || '');
  const [webhook, setWebhook] = useState(sub?.webhook_id || data.webhooks?.[0]?.id || '');
  const [enabled, setEnabled] = useState(sub ? sub.enabled : true);
  const toggle = (t: string) => setTypes(types.includes(t) ? types.filter((x) => x !== t) : [...types, t]);
  const choices = Array.from(new Set([...seen, ...types])).sort();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const all = Array.from(new Set([...types, ...extra.split(',').map((x) => x.trim().toLowerCase()).filter(Boolean)]));
    onSave({ name, types: all, handler: target === 'handler' ? handler : null, webhook: target === 'webhook' ? webhook : null, enabled });
  };

  return (
    <Modal title={sub ? 'Edit subscription' : 'Add subscription'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Like Invoices to our warehouse" /></label>
        <h3>Events</h3>
        {choices.length === 0 && <p className="muted">No events in the last 90 days yet. Type the names below.</p>}
        <div className="form-grid">
          {choices.map((t) => (
            <label key={t} className="check"><input type="checkbox" checked={types.includes(t)} onChange={() => toggle(t)} /> <code>{t}</code></label>
          ))}
        </div>
        <label>More events (comma separated)
          <input value={extra} onChange={(e) => setExtra(e.target.value)} placeholder="invoice.* for every invoice event, * for everything" />
        </label>
        <h3>Send to</h3>
        <label className="check"><input type="radio" checked={target === 'handler'} onChange={() => setTarget('handler')} /> A built-in action</label>
        {target === 'handler' && (
          <label>Action
            <select value={handler} onChange={(e) => setHandler(e.target.value)}>
              {(data.handlers || []).map((h: any) => <option key={h.key} value={h.key}>{h.label}</option>)}
            </select>
            <span className="muted small">{(data.handlers || []).find((h: any) => h.key === handler)?.description}</span>
          </label>
        )}
        <label className="check"><input type="radio" checked={target === 'webhook'} onChange={() => setTarget('webhook')} /> One of your webhooks</label>
        {target === 'webhook' && ((data.webhooks || []).length === 0
          ? <p className="muted">You have no webhooks yet. Add one under Webhooks first; messages are signed with that webhook&apos;s secret.</p>
          : (
            <label>Webhook
              <select value={webhook} onChange={(e) => setWebhook(e.target.value)}>
                {data.webhooks.map((w: any) => <option key={w.id} value={w.id}>{w.name}{w.enabled ? '' : ' (off)'}</option>)}
              </select>
            </label>
          ))}
        <label className="check"><input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} /> On</label>
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || (target === 'webhook' && !webhook)}>{sub ? 'Save' : 'Add subscription'}</button>
        </div>
      </form>
    </Modal>
  );
}

function BusLog({ sub, onClose }: { sub: Sub; onClose: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [status, setStatus] = useState('');
  const [error, setError] = useState('');
  const [open, setOpen] = useState('');
  const { busy, run } = useSubmit();

  const load = async (s = status) => {
    try {
      setRows(await rpc('core', 'bus_log', { p_subscription: sub.id, p_status: s || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const act = (task: () => Promise<unknown>, done: string) => run(async () => {
    try {
      await task();
      toast.success(done, { detail: 'It goes out within a minute.' });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const badge = (row: any) => {
    if (row.status === 'delivered') return <span className="badge delivered">Delivered</span>;
    if (row.status === 'failed') return <span className="badge failed">Failed</span>;
    if (row.status === 'skipped') return <span className="badge inactive">Skipped</span>;
    if (row.status === 'sent') return <span className="badge pending">With the webhook sender</span>;
    return <span className="badge">{row.attempts ? 'Will try again' : 'Waiting'}</span>;
  };

  return (
    <Modal title={`Log for ${sub.name}`} onClose={onClose}>
      <div className="form-grid">
        <label>Show
          <select value={status} onChange={(e) => { setStatus(e.target.value); load(e.target.value); }}>
            <option value="">Everything</option>
            <option value="pending">Waiting</option>
            <option value="sent">With the webhook sender</option>
            <option value="delivered">Delivered</option>
            <option value="failed">Failed</option>
            <option value="skipped">Skipped</option>
          </select>
        </label>
      </div>
      <p className="muted">The last 100 deliveries. Finished ones are kept for 90 days.</p>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      <div className="table-wrap">
        <table>
          <thead><tr><th>Time</th><th>Event</th><th>Result</th><th /></tr></thead>
          <tbody>
            {rows === null && [0, 1, 2].map((n) => <tr key={n}><td colSpan={4}><Skeleton height={14} width={`${80 - n * 15}%`} /></td></tr>)}
            {rows?.length === 0 && <tr><td colSpan={4} className="empty">Nothing yet</td></tr>}
            {rows?.map((row) => (
              <Fragment key={row.id}>
                <tr>
                  <td className="small">{dateTime(row.created_at)}{row.replay && <div className="muted">Replay</div>}</td>
                  <td className="small"><code>{row.event_type}</code><div className="muted">{row.entity_table} · {dateTime(row.occurred_at)}</div></td>
                  <td className="small">
                    {badge(row)}
                    <div className="muted">Try {row.attempts} of {row.max_attempts}{row.next_attempt_at ? `, next at ${dateTime(row.next_attempt_at)}` : ''}</div>
                    {row.webhook_status_code && <div className="muted">Answer {row.webhook_status_code}</div>}
                    {row.last_error && <div className="muted">{plainError(row.last_error)}</div>}
                  </td>
                  <td>
                    <div className="row-actions">
                      <button onClick={() => setOpen(open === row.id ? '' : row.id)}>{open === row.id ? 'Hide' : 'Details'}</button>
                      {['failed', 'skipped'].includes(row.status) && <button disabled={busy} onClick={() => act(() => rpc('core', 'bus_retry', { p_delivery: row.id }), 'Sending again')}>Send again</button>}
                      <button disabled={busy || !sub.enabled} onClick={() => act(() => rpc('core', 'bus_replay', { p_subscription: sub.id, p_from: null, p_to: null, p_event: row.event_id }), 'Replay queued')}>Replay</button>
                    </div>
                  </td>
                </tr>
                {open === row.id && (
                  <tr><td colSpan={4}><pre className="code-block">{JSON.stringify({ event_id: row.event_id, idempotency_key: row.idempotency_key, record_id: row.entity_id, result: row.result }, null, 2)}</pre></td></tr>
                )}
              </Fragment>
            ))}
          </tbody>
        </table>
      </div>
      <div className="form-actions">
        <button onClick={() => load()}>Refresh</button>
        <button className="primary" onClick={onClose}>Close</button>
      </div>
    </Modal>
  );
}

const localInput = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);

function ReplayRange({ sub, onClose }: { sub: Sub; onClose: () => void }) {
  const [from, setFrom] = useState(localInput(new Date(Date.now() - 24 * 3600 * 1000)));
  const [to, setTo] = useState(localInput(new Date()));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const out: any = await rpc('core', 'bus_replay', { p_subscription: sub.id, p_from: new Date(from).toISOString(), p_to: new Date(to).toISOString(), p_event: null });
        toast.success(out.queued ? `${out.queued} events queued again` : 'No matching events in that time', { detail: out.queued ? 'They go out within a minute.' : undefined });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Replay events to ${sub.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Sends every matching event from this time again, up to 92 days or 1,000 events at once. Your time zone is used.</p>
        <div className="form-grid">
          <label>From<input type="datetime-local" required value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="datetime-local" required value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Replay</button>
        </div>
      </form>
    </Modal>
  );
}
