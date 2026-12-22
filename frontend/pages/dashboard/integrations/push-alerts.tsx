// Integrations > Push alerts: connect the company's Pushover account, pick which of 24 events send an alert, how loud
// and when, send a test, and see what was sent or held back. Owners and admins only. Database: core.pushover_* (8930).
import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers, dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { LOUDNESS, SEND_WHEN } from '@/lib/pushoverChoices';
import useSubmit from '@/lib/useSubmit';

type Alert = { key: string; area: string; label: string; enabled: boolean; priority: number; send_when: string };
type Connection = {
  key_hint: string; device: string | null; sound: string | null; enabled: boolean; include_details: boolean; time_zone: string;
  work_from: number; work_to: number; work_days: number[]; blocked: string | null; quota_left: number | null; quota_limit: number | null;
};
type LogRow = { id: number; source: string; label: string; title: string; status: 'queued' | 'sending' | 'sent' | 'failed' | 'held'; reason: string | null; at: string };
type Data = { connection: Connection | null; alerts: Alert[]; log: LogRow[] };

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const SOUNDS = ['pushover', 'bike', 'bugle', 'cashregister', 'classical', 'cosmic', 'echo', 'gamelan', 'incoming', 'intermission', 'magic', 'mechanical', 'pianobar', 'siren', 'spacealarm', 'tugboat', 'vibrate', 'none'];
const STATUS: Record<LogRow['status'], [string, string]> = {
  queued: ['pending', 'Waiting'], sending: ['pending', 'Sending'], sent: ['done', 'Sent'], failed: ['failed', 'Failed'], held: ['void', 'Not sent']
};
const TEST_CHECKS = 15;
const TEST_CHECK_MS = 2000;
const hourLabel = (h: number) => (h === 24 ? 'Midnight' : new Date(2000, 0, 1, h).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }));
const browserZone = () => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } };
const editable = ({ enabled, device, sound, include_details, time_zone, work_from, work_to, work_days }: Connection) =>
  ({ enabled, device, sound, include_details, time_zone, work_from, work_to, work_days });
const row = { display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'center' } as const;

export default function PushAlertsPage() {
  return <AppShell><PushAlerts /></AppShell>;
}

function PushAlerts() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState<'' | 'missing' | 'role'>('');
  const [changingKeys, setChangingKeys] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('core', 'pushover_get')); setError(''); } catch (err: any) {
      if (err?.status === 404 || err?.status === 501) setOff('missing');
      else if (/owner or admin/i.test(err.message)) setOff('role');
      else setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const test = () => run(async () => {
    try {
      const id = await rpc<number>('core', 'pushover_test');
      for (let i = 0; i < TEST_CHECKS; i += 1) {
        await new Promise((done) => setTimeout(done, TEST_CHECK_MS));
        const fresh = await rpc<Data>('core', 'pushover_get');
        setData(fresh);
        const sent = fresh.log.find((l) => l.id === id);
        if (sent?.status === 'sent') { toast.success('Pushover accepted the test', { detail: 'Check that it arrived on your device.' }); return; }
        if (sent?.status === 'failed') { toast.error('The test didn’t go out', { detail: sent.reason || undefined }); return; }
      }
      toast.info('The test is still waiting', { detail: 'It should go within a minute. Look under Recent alerts.' });
    } catch (err: any) { toast.error('The test didn’t go out', { detail: err.message }); }
  });

  const disconnect = () => run(async () => {
    if (!(await confirmDialog('Disconnect Pushover?', { detail: 'Your keys are deleted and alerts stop. Your choices below are kept for next time.', confirmLabel: 'Disconnect' }))) return;
    try { setData(await rpc<Data>('core', 'pushover_disconnect')); toast.success('Pushover disconnected'); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <>
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Push alerts</h1>
          <p className="muted">Send chosen ErpJoy events to your team’s phones through Pushover.</p>
        </div>
        <div className="actions"><Link href="/dashboard/setup/phone-alerts" className="button ghost">My phone alerts</Link></div>
      </div>
    </>
  );
  if (off === 'missing') return <div className="stack">{head}<div className="card"><EmptyState compact icon="integrations" title="Not switched on yet" line="Push alerts appear here once they are set up." /></div></div>;
  if (off === 'role') return <div className="stack">{head}<OnlyManagers /></div>;
  if (!data) return <div className="stack">{head}{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const c = data.connection;
  return (
    <div className="stack">
      {head}
      <ErrorNotice message={error} onRetry={load} />
      {c && !changingKeys ? (
        <section className="card stack">
          <div style={{ ...row, justifyContent: 'space-between' }}>
            <div>
              <h2 style={{ margin: 0 }}>Pushover <span className={`badge ${c.blocked ? 'failed' : 'connected'}`}>{c.blocked ? 'Not sending' : 'Connected'}</span></h2>
              <p className="muted small" style={{ margin: '4px 0 0' }}>
                User or group key ending {c.key_hint}.{c.quota_left !== null && ` ${c.quota_left.toLocaleString()}${c.quota_limit ? ` of ${c.quota_limit.toLocaleString()}` : ''} messages left this month.`}
              </p>
            </div>
            <div style={row}>
              <button type="button" className="primary" disabled={busy || !!c.blocked} onClick={test}>{busy ? 'Working…' : 'Send a test'}</button>
              <button type="button" className="ghost" disabled={busy} onClick={() => setChangingKeys(true)}>Change keys</button>
              <button type="button" className="ghost" disabled={busy} onClick={disconnect}>Disconnect</button>
            </div>
          </div>
          {c.blocked && <p className="error small" role="alert" style={{ margin: 0 }}>{c.blocked}</p>}
        </section>
      ) : <Connect again={!!c} onDone={(d) => { setData(d); setChangingKeys(false); }} onCancel={c ? () => setChangingKeys(false) : undefined} />}

      {c && <Choices key={JSON.stringify([editable(c), data.alerts])} connection={c} alerts={data.alerts} onSaved={setData} />}
      {!c && (
        <section className="card">
          <h2>What you can be alerted about</h2>
          <p className="muted">Every alert starts switched off. Connect Pushover to choose.</p>
          <ul>{Array.from(new Set(data.alerts.map((a) => a.area))).map((area) => (
            <li key={area}><strong>{area}:</strong> {data.alerts.filter((a) => a.area === area).map((a) => a.label.toLowerCase()).join(', ')}</li>
          ))}</ul>
        </section>
      )}
      {(c || data.log.length > 0) && <Recent log={data.log} onRefresh={load} />}
    </div>
  );
}

function Connect({ again, onDone, onCancel }: { again: boolean; onDone: (d: Data) => void; onCancel?: () => void }) {
  const [token, setToken] = useState('');
  const [user, setUser] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        onDone(await rpc<Data>('core', 'pushover_connect', { p_token: token, p_user: user, p_time_zone: browserZone() }));
        toast.success('Keys saved', { detail: 'Send a test to check them.' });
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <form className="card stack" onSubmit={save}>
      <h2 style={{ margin: 0 }}>{again ? 'Change your Pushover keys' : 'Connect Pushover'}</h2>
      <ol className="small" style={{ margin: 0, paddingLeft: 20 }}>
        <li>Make an account at <a href="https://pushover.net" target="_blank" rel="noreferrer">pushover.net</a> and sign in to its app on each phone.</li>
        <li>On the Pushover website, create an application called ErpJoy. Copy its API token.</li>
        <li>Copy your user key. To alert a whole team, make a delivery group and copy the group key instead.</li>
      </ol>
      <ErrorNotice message={error} />
      <label>Application token<input required type="password" autoComplete="off" spellCheck={false} minLength={30} maxLength={40} value={token} onChange={(e) => setToken(e.target.value)} /></label>
      <label>User or group key<input required type="password" autoComplete="off" spellCheck={false} minLength={30} maxLength={40} value={user} onChange={(e) => setUser(e.target.value)} /></label>
      <p className="muted small" style={{ margin: 0 }}>Keys are stored encrypted and never shown again. Pushover is a separate company with its own charges.</p>
      <div className="form-actions">
        <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save keys'}</button>
        {onCancel && <button type="button" className="ghost" onClick={onCancel}>Cancel</button>}
      </div>
    </form>
  );
}

function Choices({ connection, alerts, onSaved }: { connection: Connection; alerts: Alert[]; onSaved: (d: Data) => void }) {
  const [opts, setOpts] = useState(connection);
  const [list, setList] = useState(alerts);
  const { busy, run } = useSubmit();
  const areas = useMemo(() => Array.from(new Set(alerts.map((a) => a.area))), [alerts]);
  const patch = (key: string, p: Partial<Alert>) => setList((l) => l.map((a) => (a.key === key ? { ...a, ...p } : a)));
  const set = (p: Partial<Connection>) => setOpts((o) => ({ ...o, ...p }));
  const changed = JSON.stringify([editable(opts), list]) !== JSON.stringify([editable(connection), alerts]);
  const on = list.filter((a) => a.enabled).length;

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        onSaved(await rpc<Data>('core', 'pushover_save', {
          p_options: editable(opts),
          p_alerts: list.map(({ key, enabled, priority, send_when }) => ({ key, enabled, priority, send_when }))
        }));
        toast.success('Push alerts saved');
      } catch (err: any) { toast.error('Your changes didn’t save', { detail: err.message }); }
    });
  };

  return (
    <form className="stack" onSubmit={save}>
      <section className="card stack">
        <div style={{ ...row, justifyContent: 'space-between' }}>
          <h2 style={{ margin: 0 }}>Alerts <span className="muted small">{on} of {list.length} on</span></h2>
          <label className="check"><input type="checkbox" checked={opts.enabled} onChange={(e) => set({ enabled: e.target.checked })} /> Send alerts</label>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Send an alert when</th><th>How loud</th><th>When to send</th></tr></thead>
            {areas.map((area) => (
              <tbody key={area}>
                <tr><th colSpan={3} scope="rowgroup" style={{ textAlign: 'left' }}>{area}</th></tr>
                {list.filter((a) => a.area === area).map((a) => (
                  <tr key={a.key}>
                    <td><label className="check"><input type="checkbox" checked={a.enabled} onChange={(e) => patch(a.key, { enabled: e.target.checked })} /> {a.label}</label></td>
                    <td><select style={{ minWidth: 190 }} aria-label={`How loud: ${a.label}`} disabled={!a.enabled} value={a.priority} onChange={(e) => patch(a.key, { priority: Number(e.target.value) })}>{LOUDNESS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></td>
                    <td><select style={{ minWidth: 210 }} aria-label={`When to send: ${a.label}`} disabled={!a.enabled} value={a.send_when} onChange={(e) => patch(a.key, { send_when: e.target.value })}>{SEND_WHEN.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></td>
                  </tr>
                ))}
              </tbody>
            ))}
          </table>
        </div>
        <p className="muted small" style={{ margin: 0 }}>Need your own conditions, such as only invoices over 10,000? Add a Pushover action in <Link href="/dashboard/integrations/workflows">Workflows</Link>.</p>
      </section>

      <section className="card stack">
        <h2 style={{ margin: 0 }}>Working hours</h2>
        <p className="muted small" style={{ margin: 0 }}>Used by alerts set to send only in or outside working hours. An alert that falls at the wrong time is not sent later. At most 30 alerts go out in 10 minutes; after that you get one message saying there are more.</p>
        <div style={row}>{DAYS.map((d, i) => (
          <label key={d} className="check"><input type="checkbox" checked={opts.work_days.includes(i + 1)} onChange={(e) => set({ work_days: e.target.checked ? [...opts.work_days, i + 1].sort() : opts.work_days.filter((x) => x !== i + 1) })} /> {d}</label>
        ))}</div>
        <div style={row}>
          <label>From<select value={opts.work_from} onChange={(e) => set({ work_from: Number(e.target.value) })}>{Array.from({ length: 24 }, (_, h) => <option key={h} value={h}>{hourLabel(h)}</option>)}</select></label>
          <label>Until<select value={opts.work_to} onChange={(e) => set({ work_to: Number(e.target.value) })}>{Array.from({ length: 24 }, (_, h) => <option key={h + 1} value={h + 1}>{hourLabel(h + 1)}</option>)}</select></label>
          <label>Time zone<input required value={opts.time_zone} onChange={(e) => set({ time_zone: e.target.value })} placeholder="e.g. Asia/Dubai" /></label>
        </div>
      </section>

      <section className="card stack">
        <h2 style={{ margin: 0 }}>Message</h2>
        <label className="check"><input type="checkbox" checked={opts.include_details} onChange={(e) => set({ include_details: e.target.checked })} /> Include names, subjects and amounts</label>
        <p className="muted small" style={{ margin: 0 }}>Messages pass through Pushover’s servers. Switch this off and the alerts above say only what happened and the record’s number. Workflows send whatever you write in them.</p>
        <div style={row}>
          <label>Sound<select value={opts.sound || ''} onChange={(e) => set({ sound: e.target.value || null })}>
            <option value="">Each person’s own choice</option>
            {Array.from(new Set([...SOUNDS, ...(opts.sound ? [opts.sound] : [])])).map((s) => <option key={s} value={s}>{s}</option>)}
          </select></label>
          <label>Only this device (optional)<input value={opts.device || ''} maxLength={25} placeholder="All devices" onChange={(e) => set({ device: e.target.value || null })} /></label>
        </div>
      </section>
      <div className="form-actions">
        <button className="primary" disabled={busy || !changed}>{busy ? 'Saving…' : 'Save'}</button>
        {changed && <button type="button" className="ghost" disabled={busy} onClick={() => { setOpts(connection); setList(alerts); }}>Undo changes</button>}
      </div>
    </form>
  );
}

function Recent({ log, onRefresh }: { log: LogRow[]; onRefresh: () => void }) {
  return (
    <section className="card">
      <div style={{ ...row, justifyContent: 'space-between' }}><h2>Recent alerts</h2><button type="button" className="ghost small" onClick={onRefresh}>Refresh</button></div>
      {log.length === 0 ? <EmptyState compact icon="inbox" title="Nothing sent yet" line="Send a test, or switch on an alert above." /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Message</th><th>From</th><th>Result</th></tr></thead>
          <tbody>{log.map((l) => (
            <tr key={l.id}>
              <td className="small">{dateTime(l.at)}</td>
              <td className="wrap">{l.title}</td>
              <td className="small">{l.source === 'workflow' ? `Workflow: ${l.label}` : l.label}</td>
              <td><span className={`badge ${STATUS[l.status][0]}`}>{STATUS[l.status][1]}</span>{l.reason && <div className="muted small">{l.reason}</div>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}
