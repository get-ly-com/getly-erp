import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { act, copyText, Field, origin, Table, Tabs, useRpc } from '@/components/IndustryTools';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Telecom: network system connections (cut-off commands, usage, call records, alerts), call rating,
// numbers and porting, SIM and eSIM stock, IP pools, regulator return and telecom levies, subscriber usage pages.
export default function Telecom() {
  return <AppShell><TelecomApp /></AppShell>;
}

type Tab = 'network' | 'calls' | 'numbers' | 'sims' | 'ip' | 'regulator' | 'portal';
const TABS: [Tab, string][] = [['network', 'Network connections'], ['calls', 'Calls and texts'], ['numbers', 'Numbers and porting'],
  ['sims', 'SIMs and eSIMs'], ['ip', 'IP addresses'], ['regulator', 'Regulator and levies'], ['portal', 'Subscriber pages']];
const monthStart = () => `${today().slice(0, 7)}-01`;

const readCsv = async (file: File) => {
  const [head, ...body] = parseCsv(await file.text());
  const keys = head.map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
  return body.map((cells) => Object.fromEntries(keys.map((k, i) => [k, (cells[i] || '').trim()])));
};

function TelecomApp() {
  const [tab, setTab] = useState<Tab>('network');
  const router = useRouter();
  useEffect(() => { const q = router.query.tab as Tab; if (TABS.some(([k]) => k === q)) setTab(q); }, [router.query.tab]);
  const data = useRpc('billing', 'isp_telecom');
  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Telecom tools</h1>
          <p className="muted">Connect your network systems, rate calls and texts, keep numbers, SIMs and IP addresses in order, and prepare regulator returns. Lines and plans are on <Link href="/dashboard/subscriptions/isp">Internet service</Link>.</p>
        </div>
      </div>
      <Tabs panelId="telecom-panel" tabs={TABS} value={tab} onChange={setTab} label="Telecom tools" />
      <div role="tabpanel" id="telecom-panel" aria-labelledby={`telecom-panel-tab-${tab}`}>
      <ErrorNotice title="Telecom tools didn’t load" message={data.error || ''} onRetry={data.reload} />
      {!data.data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          {tab === 'network' && <Network d={data.data} reload={data.reload} />}
          {tab === 'calls' && <Calls d={data.data} reload={data.reload} />}
          {tab === 'numbers' && <Numbers d={data.data} reload={data.reload} />}
          {tab === 'sims' && <Sims d={data.data} reload={data.reload} />}
          {tab === 'ip' && <Ip d={data.data} reload={data.reload} />}
          {tab === 'regulator' && <Regulator d={data.data} reload={data.reload} />}
          {tab === 'portal' && <Portal d={data.data} reload={data.reload} />}
        </>
      )}
      </div>
    </div>
  );
}

type P = { d: any; reload: () => void };

// ---------- Network system connections ----------
const KIND: Record<string, string> = { router: 'Router or RADIUS (cut-off and restore)', usage: 'Usage collector', monitoring: 'Monitoring tool', switch: 'Phone switch (call records)', other: 'Other' };

function Network({ d, reload }: P) {
  const isManager = !!useAccount()?.isManager;
  const [conn, setConn] = useState<any>(null);
  const [alert, setAlert] = useState<any>(null);
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_integration_save', { p_id: conn.id || null, p_data: conn }, 'Connection saved')) { setConn(null); reload(); }
  });
  const setCmd = (c: any, status: string) => run(async () => {
    if (await act('billing', 'isp_command_set', { p_command: c.id, p_status: status, p_note: status === 'done' ? 'Done by hand' : null }, 'Updated') !== undefined) reload();
  });
  const sendAlert = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r: any = await act('billing', 'isp_alert_add', { p_row: alert });
    if (r) { toast.success(({ outage_opened: 'Outage opened', outage_resolved: 'Outage closed', already_open: 'An outage is already open', unknown_asset: 'No network asset with that name, serial or IP', nothing_open: 'Nothing was open', logged: 'Logged' } as any)[r.outcome]); setAlert(null); reload(); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <p style={{ margin: 0 }}>Each network system gets its own key and posts to <code>{origin()}/api/isp/network</code> with the key in the <code>X-Getly-Token</code> header:</p>
        <ul className="muted small" style={{ margin: 0 }}>
          <li><strong>Cut-off and restore:</strong> a small script beside your RADIUS server or router asks for <code>{'{"action":"commands"}'}</code> every minute, applies them, then confirms with <code>{'{"action":"ack","results":[{"id":"…","ok":true}]}'}</code>. Suspending or reconnecting a line in Get-ly queues the command.</li>
          <li><strong>Usage:</strong> <code>{'{"action":"usage","rows":[{"username":"…","gb_used":12.5}]}'}</code> (add <code>"mode":"add"</code> to add each session).</li>
          <li><strong>Call records:</strong> <code>{'{"action":"cdr","rows":[{"a_number":"…","b_number":"…","started_at":"…","seconds":60}]}'}</code></li>
          <li><strong>Alerts:</strong> <code>{'{"action":"alert","asset":"Tower 3","state":"down"}'}</code> opens an outage; <code>"up"</code> closes it.</li>
        </ul>
      </div>
      <div style={{ display: 'flex', gap: 8 }}>
        {isManager && <button className="primary" onClick={() => setConn({ name: '', kind: 'router', is_active: true })}>New connection</button>}
        <button onClick={() => setAlert({ asset: '', state: 'down', message: '' })}>Test an alert</button>
      </div>
      <Table empty="No network systems connected." rows={d.integrations} columns={[
        { label: 'Name', render: (c) => <strong>{c.name}</strong> },
        { label: 'Does', render: (c) => KIND[c.kind] },
        { label: 'Messages', render: (c) => c.received, right: true },
        { label: 'Last heard from', render: (c) => (c.last_at ? formatDate(c.last_at) : 'Never') },
        { label: 'Status', render: (c) => (c.is_active ? 'On' : 'Off') },
        { label: '', render: (c) => isManager && <><button onClick={() => copyText(c.token, 'Key')}>Copy key</button> <button onClick={() => setConn({ ...c })}>Edit</button></> }
      ]} />
      <h3>Cut-off and restore commands</h3>
      <Table empty="No commands yet. They appear when a line is suspended, reconnected or disconnected while a router connection is on." rows={d.commands} columns={[
        { label: 'Subscriber', render: (c) => <>{c.customer}<div className="muted small">{c.username || c.ip_address || c.device_serial}</div></> },
        { label: 'Do', render: (c) => ({ suspend: 'Cut off', restore: 'Restore', disconnect: 'Disconnect' } as any)[c.action] },
        { label: 'Status', render: (c) => <span className={`badge ${c.status === 'done' ? 'success' : c.status === 'failed' ? 'danger' : ''}`}>{({ pending: 'Waiting', sent: 'Sent to network', done: 'Done', failed: 'Failed', cancelled: 'Replaced' } as any)[c.status]}</span> },
        { label: 'Result', render: (c) => c.result || '' },
        { label: 'Queued', render: (c) => formatDate(c.created_at) },
        { label: '', render: (c) => ['pending', 'sent', 'failed'].includes(c.status) && <><button disabled={busy} onClick={() => setCmd(c, 'done')}>Done by hand</button>{c.status === 'failed' && <> <button disabled={busy} onClick={() => setCmd(c, 'pending')}>Try again</button></>}</> }
      ]} />
      <h3>Monitoring alerts</h3>
      <Table empty="No alerts received." rows={d.alerts} columns={[
        { label: 'When', render: (a) => formatDate(a.received_at) },
        { label: 'Asset', render: (a) => a.asset || '–' },
        { label: 'State', render: (a) => a.state },
        { label: 'Message', render: (a) => a.message || '' },
        { label: 'What happened', render: (a) => ({ outage_opened: 'Outage opened', outage_resolved: 'Outage closed', already_open: 'Outage already open', unknown_asset: 'Unknown asset', nothing_open: 'Nothing open', logged: 'Logged' } as any)[a.outcome] || a.outcome }
      ]} />
      {conn && (
        <Modal title={conn.id ? 'Network connection' : 'New network connection'} onClose={() => setConn(null)}>
          <form className="stack" onSubmit={save}>
            <Field label="Name"><input value={conn.name} onChange={(e) => setConn({ ...conn, name: e.target.value })} required /></Field>
            <Field label="What it does"><select value={conn.kind} onChange={(e) => setConn({ ...conn, kind: e.target.value })}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
            <label><input type="checkbox" checked={conn.is_active} onChange={(e) => setConn({ ...conn, is_active: e.target.checked })} /> On</label>
            {conn.id && <label><input type="checkbox" checked={!!conn.new_token} onChange={(e) => setConn({ ...conn, new_token: e.target.checked })} /> Make a new key (the old one stops working)</label>}
            <div className="actions"><button type="button" onClick={() => setConn(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
      {alert && (
        <Modal title="Test an alert" onClose={() => setAlert(null)}>
          <form className="stack" onSubmit={sendAlert}>
            <Field label="Asset name, serial or IP"><input value={alert.asset} onChange={(e) => setAlert({ ...alert, asset: e.target.value })} required /></Field>
            <Field label="State"><select value={alert.state} onChange={(e) => setAlert({ ...alert, state: e.target.value })}><option value="down">Down</option><option value="up">Back up</option></select></Field>
            <Field label="Message"><input value={alert.message} onChange={(e) => setAlert({ ...alert, message: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setAlert(null)}>Cancel</button><button className="primary" disabled={busy}>Send</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Calls and texts ----------
function Calls({ d, reload }: P) {
  const isManager = !!useAccount()?.isManager;
  const [card, setCard] = useState<any>(null);
  const [period, setPeriod] = useState(monthStart());
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_rate_card_save', { p_id: card.id || null, p_data: card }, 'Rate saved')) { setCard(null); reload(); }
  });
  const importCsv = (file: File) => run(async () => {
    const r: any = await act('billing', 'isp_cdr_import', { p_rows: await readCsv(file) });
    if (r) { toast.success(`${r.added} records added${r.duplicates ? `, ${r.duplicates} already here` : ''}${r.skipped.length ? `, ${r.skipped.length} skipped` : ''}`); reload(); }
  });
  const rate = () => run(async () => {
    const r: any = await act('billing', 'isp_cdr_rate', {});
    if (r) { toast.success(`${r.rated} priced${r.no_rate ? `, ${r.no_rate} with no matching rate` : ''}`); reload(); }
  });
  const bill = () => run(async () => {
    if (!(await confirmDialog('Send invoices for this month\'s calls and texts? Each line gets one invoice, and nothing is billed twice.'))) return;
    const r: any = await act('billing', 'isp_cdr_bill', { p_period: period });
    if (r) { toast.success(`${r.invoices} invoice${r.invoices === 1 ? '' : 's'} for ${money(r.total)}`); reload(); }
  });
  return (
    <div className="stack">
      <h3>Rates</h3>
      <p className="muted">Each call or text is priced by the longest matching start of the number called (for example 07 for mobiles, 00 for international). A rate with no prefix catches everything else.</p>
      {isManager && <div><button className="primary" onClick={() => setCard({ name: '', kind: 'voice', prefix: '', per_minute: '', per_sms: '', connection_fee: 0, increment_seconds: 60, is_active: true })}>New rate</button></div>}
      <Table empty="No rates yet." rows={d.rate_cards} columns={[
        { label: 'Name', render: (r) => <strong>{r.name}</strong> },
        { label: 'For', render: (r) => (r.kind === 'sms' ? 'Texts' : 'Calls') },
        { label: 'Numbers starting', render: (r) => r.prefix || 'Anything else' },
        { label: 'Price', render: (r) => (r.kind === 'sms' ? `${money(r.per_sms)} a text` : `${money(r.per_minute)} a minute, in ${r.increment_seconds}s steps${Number(r.connection_fee) ? ` + ${money(r.connection_fee)} a call` : ''}`) },
        { label: '', render: (r) => isManager && <button onClick={() => setCard(r)}>Edit</button> }
      ]} />
      <h3>Call records</h3>
      <div className="card form-grid">
        <Field label="Import call records (CSV)"><input type="file" accept=".csv,text/csv" disabled={busy} onChange={(e) => e.target.files?.[0] && importCsv(e.target.files[0])} /></Field>
        <div><button disabled={busy} onClick={rate}>Price new records</button></div>
        <Field label="Month to bill"><input type="month" value={period.slice(0, 7)} onChange={(e) => setPeriod(`${e.target.value}-01`)} /></Field>
        <div>{isManager && <button className="primary" disabled={busy} onClick={bill}>Bill calls and texts</button>}</div>
      </div>
      <p className="muted small">CSV columns: a_number (our number on the line), b_number, kind (voice or sms), started_at, seconds, external_ref.</p>
      <Table empty="No call records yet." rows={d.cdr_summary} columns={[
        { label: 'Month', render: (m) => m.month },
        { label: 'Records', render: (m) => m.records, right: true },
        { label: 'Not priced', render: (m) => m.unrated, right: true },
        { label: 'Not yet billed', render: (m) => money(m.unbilled_cost), right: true },
        { label: 'Billed records', render: (m) => m.billed, right: true }
      ]} />
      {card && (
        <Modal title="Rate" onClose={() => setCard(null)}>
          <form className="stack" onSubmit={save}>
            <Field label="Name"><input value={card.name} onChange={(e) => setCard({ ...card, name: e.target.value })} required /></Field>
            <Field label="For"><select value={card.kind} onChange={(e) => setCard({ ...card, kind: e.target.value })}><option value="voice">Calls</option><option value="sms">Texts</option></select></Field>
            <Field label="Numbers starting with (blank: anything)"><input value={card.prefix} onChange={(e) => setCard({ ...card, prefix: e.target.value })} /></Field>
            {card.kind === 'voice' ? (
              <>
                <Field label="Price a minute"><input type="number" step="0.0001" min={0} value={card.per_minute} onChange={(e) => setCard({ ...card, per_minute: e.target.value })} /></Field>
                <Field label="Charge in steps of (seconds)"><input type="number" min={1} value={card.increment_seconds} onChange={(e) => setCard({ ...card, increment_seconds: e.target.value })} /></Field>
                <Field label="Fee per call"><input type="number" step="0.0001" min={0} value={card.connection_fee} onChange={(e) => setCard({ ...card, connection_fee: e.target.value })} /></Field>
              </>
            ) : <Field label="Price a text"><input type="number" step="0.0001" min={0} value={card.per_sms} onChange={(e) => setCard({ ...card, per_sms: e.target.value })} /></Field>}
            <div className="actions"><button type="button" onClick={() => setCard(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Numbers and porting ----------
const NSTATUS: Record<string, string> = { available: 'Free', reserved: 'Reserved', assigned: 'In use', porting_in: 'Porting in', porting_out: 'Porting out', ported_out: 'Ported away', quarantine: 'Resting' };

function Numbers({ d, reload }: P) {
  const [range, setRange] = useState({ first: '', last: '' });
  const [assign, setAssign] = useState<any>(null);
  const [port, setPort] = useState<any>(null);
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r: any = await act('billing', 'isp_numbers_add_range', { p_first: range.first, p_last: range.last || range.first });
    if (r) { toast.success(`${r.added} number${r.added === 1 ? '' : 's'} added`); setRange({ first: '', last: '' }); reload(); }
  });
  const doAssign = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_number_assign', { p_number: assign.id, p_connection: assign.connection }, 'Number given to the line') !== undefined) { setAssign(null); reload(); }
  });
  const release = (n: any) => run(async () => {
    if (!(await confirmDialog(`Take ${n.number} off ${n.customer}? It rests before it can be reused.`))) return;
    if (await act('billing', 'isp_number_assign', { p_number: n.id, p_connection: null }, 'Number released') !== undefined) reload();
  });
  const savePort = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_port_save', { p_data: port }, 'Port request saved')) { setPort(null); reload(); }
  });
  const portStatus = (p: any, s: string) => run(async () => {
    const reason = s === 'rejected' ? window.prompt('Why was it rejected?') || '' : null;
    if (await act('billing', 'isp_port_set_status', { p_port: p.id, p_status: s, p_reason: reason }, 'Port updated') !== undefined) reload();
  });
  const shown = d.numbers.filter((n: any) => !search || `${n.number} ${n.customer || ''}`.toLowerCase().includes(search.toLowerCase()));
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={add}>
        <Field label="First number"><input value={range.first} onChange={(e) => setRange({ ...range, first: e.target.value })} required placeholder="+441234500000" /></Field>
        <Field label="Last number (blank: just one)"><input value={range.last} onChange={(e) => setRange({ ...range, last: e.target.value })} /></Field>
        <div><button className="primary" disabled={busy}>Add numbers</button></div>
      </form>
      <h3>Porting</h3>
      <div><button onClick={() => setPort({ direction: 'in', number: '', other_operator: '', account_ref: '', connection_id: d.connections[0]?.id || '', due_on: '' })}>New port request</button></div>
      <Table empty="No ports." rows={d.ports} columns={[
        { label: 'Number', render: (p) => <strong>{p.number}</strong> },
        { label: 'Direction', render: (p) => (p.direction === 'in' ? `In from ${p.other_operator}` : `Out to ${p.other_operator}`) },
        { label: 'Due', render: (p) => formatDate(p.due_on) || '–' },
        { label: 'Status', render: (p) => p.status + (p.reason ? ` (${p.reason})` : '') },
        { label: '', render: (p) => ['requested', 'submitted'].includes(p.status) && <>{p.status === 'requested' && <button disabled={busy} onClick={() => portStatus(p, 'submitted')}>Sent</button>} <button disabled={busy} onClick={() => portStatus(p, 'completed')}>Completed</button> <button disabled={busy} onClick={() => portStatus(p, 'rejected')}>Rejected</button> <button disabled={busy} onClick={() => portStatus(p, 'cancelled')}>Cancel</button></> }
      ]} />
      <h3>Numbers</h3>
      <input type="search" placeholder="Search numbers or subscribers" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 320 }} />
      <Table empty="No numbers yet." rows={shown.slice(0, 500)} columns={[
        { label: 'Number', render: (n) => <strong>{n.number}</strong> },
        { label: 'Status', render: (n) => NSTATUS[n.status] },
        { label: 'Subscriber', render: (n) => n.customer || '' },
        { label: '', render: (n) => (['available', 'reserved', 'quarantine'].includes(n.status) ? <button onClick={() => setAssign({ ...n, connection: d.connections[0]?.id || '' })}>Give to a line</button> : n.status === 'assigned' ? <button disabled={busy} onClick={() => release(n)}>Release</button> : null) }
      ]} />
      {assign && (
        <Modal title={`Give ${assign.number} to a line`} onClose={() => setAssign(null)}>
          <form className="stack" onSubmit={doAssign}>
            <Field label="Line"><select value={assign.connection} onChange={(e) => setAssign({ ...assign, connection: e.target.value })}>{d.connections.map((c: any) => <option key={c.id} value={c.id}>{c.name} · {c.address}</option>)}</select></Field>
            <div className="actions"><button type="button" onClick={() => setAssign(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
      {port && (
        <Modal title="Port request" onClose={() => setPort(null)}>
          <form className="stack" onSubmit={savePort}>
            <Field label="Direction"><select value={port.direction} onChange={(e) => setPort({ ...port, direction: e.target.value })}><option value="in">Into us (a new subscriber keeps their number)</option><option value="out">Away from us</option></select></Field>
            <Field label="Number"><input value={port.number} onChange={(e) => setPort({ ...port, number: e.target.value })} required /></Field>
            <Field label="Other operator"><input value={port.other_operator} onChange={(e) => setPort({ ...port, other_operator: e.target.value })} required /></Field>
            <Field label="Their account or reference"><input value={port.account_ref} onChange={(e) => setPort({ ...port, account_ref: e.target.value })} /></Field>
            {port.direction === 'in' && <Field label="Line it goes on"><select value={port.connection_id} onChange={(e) => setPort({ ...port, connection_id: e.target.value })}>{d.connections.map((c: any) => <option key={c.id} value={c.id}>{c.name} · {c.address}</option>)}</select></Field>}
            <Field label="Due"><input type="date" value={port.due_on} onChange={(e) => setPort({ ...port, due_on: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setPort(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- SIMs ----------
const SSTATUS: Record<string, string> = { in_stock: 'In stock', assigned: 'Given out', active: 'Active', suspended: 'Suspended', lost: 'Lost', retired: 'Retired' };

function Sims({ d, reload }: P) {
  const [assign, setAssign] = useState<any>(null);
  const { busy, run } = useSubmit();
  const importCsv = (file: File) => run(async () => {
    const r: any = await act('billing', 'isp_sims_add', { p_rows: await readCsv(file) });
    if (r) { toast.success(`${r.added} SIM${r.added === 1 ? '' : 's'} added`); reload(); }
  });
  const addOne = () => run(async () => {
    const iccid = window.prompt('ICCID printed on the SIM card');
    if (!iccid) return;
    const esim = (await confirmDialog('Is this an eSIM? OK for eSIM, Cancel for a plastic SIM.'));
    const code = esim ? window.prompt('eSIM activation code (LPA:…), optional') || '' : '';
    if (await act('billing', 'isp_sims_add', { p_rows: [{ iccid, kind: esim ? 'esim' : 'physical', activation_code: code }] }, 'SIM added')) reload();
  });
  const doAssign = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_sim_assign', { p_sim: assign.id, p_connection: assign.connection, p_number: assign.number || null }, 'SIM given out') !== undefined) { setAssign(null); reload(); }
  });
  const setStatus = (s: any, status: string) => run(async () => {
    if (await act('billing', 'isp_sim_set_status', { p_sim: s.id, p_status: status }, 'Updated') !== undefined) reload();
  });
  const numbersFor = (conn: string) => d.numbers.filter((n: any) => n.connection_id === conn && n.status === 'assigned');
  return (
    <div className="stack">
      <div className="card form-grid">
        <Field label="Import SIM stock (CSV: iccid, imsi, kind, activation_code)"><input type="file" accept=".csv,text/csv" disabled={busy} onChange={(e) => e.target.files?.[0] && importCsv(e.target.files[0])} /></Field>
        <div><button disabled={busy} onClick={addOne}>Add one SIM</button></div>
      </div>
      <Table empty="No SIMs in stock." rows={d.sims.slice(0, 500)} columns={[
        { label: 'ICCID', render: (s) => <code>{s.iccid}</code> },
        { label: 'Type', render: (s) => (s.kind === 'esim' ? `eSIM${s.has_activation_code ? '' : ' (no code yet)'}` : 'Plastic') },
        { label: 'Status', render: (s) => SSTATUS[s.status] },
        { label: 'Subscriber', render: (s) => (s.customer ? `${s.customer}${s.number ? ` · ${s.number}` : ''}` : '') },
        { label: '', render: (s) => (s.status === 'in_stock' ? <button onClick={() => setAssign({ ...s, connection: d.connections[0]?.id || '', number: '' })}>Give out</button>
          : <select disabled={busy} value="" onChange={(e) => e.target.value && setStatus(s, e.target.value)}><option value="">Change…</option><option value="active">Active</option><option value="suspended">Suspended</option><option value="lost">Lost</option><option value="in_stock">Back in stock</option><option value="retired">Retired</option></select>) }
      ]} />
      {assign && (
        <Modal title="Give out a SIM" onClose={() => setAssign(null)}>
          <form className="stack" onSubmit={doAssign}>
            <Field label="Line"><select value={assign.connection} onChange={(e) => setAssign({ ...assign, connection: e.target.value, number: '' })}>{d.connections.map((c: any) => <option key={c.id} value={c.id}>{c.name} · {c.address}</option>)}</select></Field>
            <Field label="Number on the SIM"><select value={assign.number} onChange={(e) => setAssign({ ...assign, number: e.target.value })}><option value="">None</option>{numbersFor(assign.connection).map((n: any) => <option key={n.id} value={n.id}>{n.number}</option>)}</select></Field>
            <div className="actions"><button type="button" onClick={() => setAssign(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- IP pools ----------
function Ip({ d, reload }: P) {
  const isManager = !!useAccount()?.isManager;
  const [pool, setPool] = useState<any>(null);
  const [assign, setAssign] = useState<any>(null);
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_ip_pool_save', { p_id: pool.id || null, p_data: pool }, 'Pool saved')) { setPool(null); reload(); }
  });
  const doAssign = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const ip = await act<string>('billing', 'isp_ip_assign', { p_pool: assign.pool, p_connection: assign.connection || null, p_ip: assign.ip || null });
    if (ip) { toast.success(`${ip} given out`); setAssign(null); reload(); }
  });
  const release = (a: any) => run(async () => {
    if (!(await confirmDialog(`Free ${a.ip}?`))) return;
    if (await act('billing', 'isp_ip_release', { p_assignment: a.id }, 'Address freed') !== undefined) reload();
  });
  return (
    <div className="stack">
      {isManager && <div><button className="primary" onClick={() => setPool({ name: '', cidr: '', gateway: '', dns: '' })}>New pool</button></div>}
      {d.pools.length === 0 ? <div className="card"><p className="muted">No pools yet. Add each address range you hand out (for example 100.64.0.0/22) and Get-ly gives each line the next free address.</p></div> : d.pools.map((p: any) => (
        <div className="card stack" key={p.id}>
          <div style={{ display: 'flex', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
            <div><h3 style={{ margin: 0 }}>{p.name} <span className="muted">{p.cidr}</span></h3><span className="muted small">{p.used} of {p.size ?? '–'} in use{p.gateway ? ` · gateway ${p.gateway}` : ''}{p.dns ? ` · DNS ${p.dns}` : ''}</span></div>
            <div style={{ display: 'flex', gap: 8 }}><button onClick={() => setAssign({ pool: p.id, connection: d.connections[0]?.id || '', ip: '' })}>Give out an address</button>{isManager && <button onClick={() => setPool(p)}>Edit</button>}</div>
          </div>
          <Table empty="Nothing given out yet." rows={p.assignments} columns={[
            { label: 'Address', render: (a) => <code>{a.ip}</code> },
            { label: 'Line', render: (a) => a.customer || 'Reserved' },
            { label: '', render: (a) => <button disabled={busy} onClick={() => release(a)}>Free</button> }
          ]} />
        </div>
      ))}
      {pool && (
        <Modal title="Address pool" onClose={() => setPool(null)}>
          <form className="stack" onSubmit={save}>
            <Field label="Name"><input value={pool.name} onChange={(e) => setPool({ ...pool, name: e.target.value })} required /></Field>
            <Field label="Range"><input value={pool.cidr} placeholder="100.64.0.0/22" onChange={(e) => setPool({ ...pool, cidr: e.target.value })} required /></Field>
            <Field label="Gateway"><input value={pool.gateway || ''} placeholder="100.64.0.1" onChange={(e) => setPool({ ...pool, gateway: e.target.value })} /></Field>
            <Field label="DNS servers"><input value={pool.dns || ''} onChange={(e) => setPool({ ...pool, dns: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setPool(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
      {assign && (
        <Modal title="Give out an address" onClose={() => setAssign(null)}>
          <form className="stack" onSubmit={doAssign}>
            <Field label="Line (blank: keep it reserved)"><select value={assign.connection} onChange={(e) => setAssign({ ...assign, connection: e.target.value })}><option value="">Reserve only</option>{d.connections.map((c: any) => <option key={c.id} value={c.id}>{c.name} · {c.address}</option>)}</select></Field>
            <Field label="Address (blank: next free)"><input value={assign.ip} onChange={(e) => setAssign({ ...assign, ip: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setAssign(null)}>Cancel</button><button className="primary" disabled={busy}>Give out</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Regulator return and levies ----------
const FIG: [string, string][] = [['active_lines', 'Active lines'], ['suspended_lines', 'Suspended lines'], ['new_lines', 'New lines'], ['disconnections', 'Disconnections'],
  ['data_used_gb', 'Data used (GB)'], ['voice_minutes', 'Call minutes'], ['texts_sent', 'Texts sent'], ['numbers_in_use', 'Numbers in use'], ['ported_in', 'Numbers ported in'],
  ['ported_out', 'Numbers ported out'], ['sims_active', 'SIMs in use'], ['outages', 'Outages'], ['outage_hours', 'Outage hours'], ['subscribers_affected', 'Subscribers affected by outages']];

function Regulator({ d, reload }: P) {
  const isManager = !!useAccount()?.isManager;
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const ret = useRpc('billing', 'isp_regulator_return', { p_from: range.from, p_to: range.to }, [range.from, range.to]);
  const [levy, setLevy] = useState<any>(null);
  const { busy, run } = useSubmit();
  const r: any = ret.data;
  const saveLevy = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('billing', 'isp_tax_rate_save', { p_id: levy.id || null, p_data: levy }, 'Levy saved')) { setLevy(null); reload(); ret.reload(); }
  });
  const file = () => run(async () => {
    const ref = window.prompt('Reference from the regulator, if you have one') ?? null;
    if (await act('billing', 'isp_regulator_file', { p_from: range.from, p_to: range.to, p_reference: ref }, 'Return saved as filed')) reload();
  });
  const csv = () => r && downloadCsv(`regulator-return-${range.from}-to-${range.to}.csv`, [
    ['Figure', 'Value'], ...FIG.map(([k, l]) => [l, r[k]]),
    ['Service revenue', r.service_revenue], ['Voice revenue', r.voice_revenue], ['Data revenue', r.data_revenue],
    ...r.taxes.map((t: any) => [`${t.name} (${t.pct}%)`, t.amount]),
    ...r.lines_by_technology_and_area.map((x: any) => [`Active lines: ${x.technology}, ${x.area}`, x.active])
  ]);
  return (
    <div className="stack">
      <div className="card form-grid">
        <Field label="From"><input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></Field>
        <Field label="To"><input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></Field>
        <div style={{ display: 'flex', gap: 8 }}><button disabled={!r} onClick={csv}>Download CSV</button>{isManager && <button className="primary" disabled={busy || !r} onClick={file}>Mark as filed</button>}</div>
      </div>
      {ret.error && <p className="error">{ret.error}</p>}
      {!r ? <SkeletonTable rows={6} columns={2} /> : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Service revenue</span><strong>{money(r.service_revenue)}</strong></div>
            <div className="card"><span className="muted">Calls and texts</span><strong>{money(r.voice_revenue)}</strong></div>
            <div className="card"><span className="muted">Levies due</span><strong>{money(r.tax_total)}</strong></div>
          </div>
          <Table empty="" rows={FIG.map(([k, l]) => ({ id: k, l, v: r[k] }))} columns={[{ label: 'Figure', render: (x) => x.l }, { label: 'Value', render: (x) => x.v, right: true }]} />
          <Table empty="No lines." rows={r.lines_by_technology_and_area} columns={[
            { label: 'Technology', render: (x) => x.technology }, { label: 'Area', render: (x) => x.area },
            { label: 'Active', render: (x) => x.active, right: true }, { label: 'Suspended', render: (x) => x.suspended, right: true }
          ]} />
          <h3>Telecom levies</h3>
          {isManager && <div><button onClick={() => setLevy({ name: '', pct: '', basis: 'service_revenue', is_active: true })}>New levy</button></div>}
          <Table empty="No levies set up. Add each telecom tax or fund contribution and its percentage." rows={r.taxes} columns={[
            { label: 'Levy', render: (t) => `${t.name} (${t.pct}%)` },
            { label: 'On', render: (t) => ({ service_revenue: 'All service revenue', voice_revenue: 'Call and text revenue', data_revenue: 'Data and line revenue' } as any)[t.basis] },
            { label: 'Base', render: (t) => money(t.base), right: true },
            { label: 'Due', render: (t) => money(t.amount), right: true },
            { label: '', render: (t) => isManager && <button onClick={() => setLevy(d.tax_rates.find((x: any) => x.id === t.id))}>Edit</button> }
          ]} />
        </>
      )}
      <h3>Filed returns</h3>
      <Table empty="Nothing filed yet." rows={d.filings} columns={[
        { label: 'Period', render: (f) => `${formatDate(f.period_start)} to ${formatDate(f.period_end)}` },
        { label: 'Reference', render: (f) => f.reference || '' },
        { label: 'Levies', render: (f) => money(f.figures.tax_total), right: true },
        { label: 'Filed', render: (f) => formatDate(f.filed_at) }
      ]} />
      {levy && (
        <Modal title="Telecom levy" onClose={() => setLevy(null)}>
          <form className="stack" onSubmit={saveLevy}>
            <Field label="Name"><input value={levy.name} onChange={(e) => setLevy({ ...levy, name: e.target.value })} required placeholder="Universal service fund" /></Field>
            <Field label="Percentage"><input type="number" step="0.001" min={0} max={100} value={levy.pct} onChange={(e) => setLevy({ ...levy, pct: e.target.value })} required /></Field>
            <Field label="Charged on"><select value={levy.basis} onChange={(e) => setLevy({ ...levy, basis: e.target.value })}><option value="service_revenue">All service revenue</option><option value="voice_revenue">Call and text revenue</option><option value="data_revenue">Data and line revenue</option></select></Field>
            <label><input type="checkbox" checked={levy.is_active} onChange={(e) => setLevy({ ...levy, is_active: e.target.checked })} /> In use</label>
            <div className="actions"><button type="button" onClick={() => setLevy(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Subscriber self-service pages ----------
function Portal({ d, reload }: P) {
  const { busy, run } = useSubmit();
  const [search, setSearch] = useState('');
  const link = (c: any, fresh = false) => run(async () => {
    const tok = await act<string>('billing', 'isp_portal_link', { p_connection: c.id, p_new: fresh });
    if (tok) { await copyText(`${origin()}/line/${tok}`, 'Usage page link'); reload(); }
  });
  const shown = d.connections.filter((c: any) => !search || `${c.name} ${c.address} ${c.account_no || ''} ${c.username || ''}`.toLowerCase().includes(search.toLowerCase()));
  return (
    <div className="stack">
      <p className="muted">Each subscriber can have a private page showing their plan, data used this month and before, calls and texts, bills and any outage in their area. Copy the link and send it by text, email or WhatsApp.</p>
      <input type="search" placeholder="Search subscribers" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 320 }} />
      <Table empty="No lines yet." rows={shown} columns={[
        { label: 'Subscriber', render: (c) => <><strong>{c.name}</strong>{c.account_no && <span className="muted"> · {c.account_no}</span>}</> },
        { label: 'Address', render: (c) => c.address },
        { label: 'Page', render: (c) => (c.has_portal ? 'Shared' : 'Not shared yet') },
        { label: '', render: (c) => <><button disabled={busy} onClick={() => link(c)}>Copy link</button> {c.has_portal && <button disabled={busy} onClick={async () => (await confirmDialog('Make a new link? The old one stops working.')) && link(c, true)}>New link</button>}</> }
      ]} />
    </div>
  );
}
