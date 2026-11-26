import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { useCustomers, usePlans } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/subscriptions.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Internet and telecom providers: service plans, subscriber connections, usage and overage billing,
// suspend and reconnect for non-payment, network assets and outages.
export default function Isp() {
  return <AppShell><IspApp /></AppShell>;
}

type Tab = 'connections' | 'usage' | 'overdue' | 'network' | 'plans';
const TABS: [Tab, string][] = [['connections', 'Connections'], ['usage', 'Usage'], ['overdue', 'Unpaid'], ['network', 'Network and outages'], ['plans', 'Service plans']];
const num = (v: any) => Number(v || 0);
const right = { textAlign: 'right' as const };
const STATUS: Record<string, [string, string]> = { pending: ['Pending', ''], active: ['Active', 'success'], suspended: ['Suspended', 'danger'], disconnected: ['Disconnected', ''] };
const monthStart = (d = today()) => `${d.slice(0, 7)}-01`;
const lastMonth = () => { const d = new Date(); d.setDate(1); d.setMonth(d.getMonth() - 1); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-01`; };

function Field({ label, children }: { label: string; children: ReactNode }) {
  return <label>{label}{children}</label>;
}

function IspApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('connections');
  const [data, setData] = useState<any>(null);
  const [loadError, setLoadError] = useState('');
  const load = () => rpc('billing', 'isp_overview').then((next) => { setData(next); setLoadError(''); }).catch((err) => { setLoadError(err.message); setData((prev: any) => prev || { plans: [], assets: [], connections: [], usage: [], outages: [], settings: {} }); });
  useEffect(() => { load(); }, []);
  useEffect(() => { const q = router.query.tab as Tab; if (TABS.some(([k]) => k === q)) setTab(q); }, [router.query.tab]);
  const c = data?.connections || [];
  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Internet service</h1>
          <p className="muted">Every subscriber line with its router and login, data usage and extra-data billing, and cutting off and reconnecting for unpaid bills. <Link href="/dashboard/subscriptions/telecom">Telecom tools: network connections, calls and texts, numbers, SIMs, IP addresses and regulator returns</Link>.</p>
        </div>
      </div>
      <ErrorNotice title="Internet service didn’t load" message={loadError} onRetry={load} />
      {data && (() => {
        const overdueLines = c.filter((x: any) => x.status === 'active' && num(x.overdue) > 0);
        const outages = data.outages.filter((o: any) => !o.resolved_at);
        const overCap = c.filter((x: any) => x.last_usage && x.data_cap_gb && num(x.last_usage.gb_used) > num(x.data_cap_gb));
        return <>
          <div className="stats">
            <div className="card"><span className="stat-label">Active lines</span><span className="stat-value">{c.filter((x: any) => x.status === 'active').length}</span></div>
            <div className="card"><span className="stat-label">Suspended</span><span className="stat-value">{c.filter((x: any) => x.status === 'suspended').length}</span></div>
            <div className="card"><span className="stat-label">Overdue past {data.settings.grace_days} days</span><span className="stat-value">{money(overdueLines.reduce((s: number, x: any) => s + num(x.overdue), 0))}</span></div>
            <div className="card"><span className="stat-label">Open outages</span><span className="stat-value">{outages.length}</span></div>
          </div>
          {(overdueLines.length > 0 || outages.length > 0 || overCap.length > 0) && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                {outages.length > 0 && <li><b>{outages.length}</b> open {outages.length === 1 ? 'outage' : 'outages'}. <button type="button" className="link" onClick={() => setTab('network')}>See network</button></li>}
                {overdueLines.length > 0 && <li><b>{overdueLines.length}</b> active {overdueLines.length === 1 ? 'line is' : 'lines are'} overdue. Chase or suspend. <button type="button" className="link" onClick={() => setTab('overdue')}>See unpaid</button></li>}
                {overCap.length > 0 && <li><b>{overCap.length}</b> {overCap.length === 1 ? 'line went' : 'lines went'} over the data allowance. Bill the extra data. <button type="button" className="link" onClick={() => setTab('usage')}>See usage</button></li>}
              </ul>
            </div>
          )}
        </>;
      })()}
      <div className="tabs" role="tablist" aria-label="Internet service">
        {TABS.map(([key, label]) => <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
      </div>
      {!data ? <SkeletonTable rows={5} columns={6} /> : (
        <>
          {tab === 'connections' && <Connections data={data} reload={load} />}
          {tab === 'usage' && <Usage data={data} reload={load} />}
          {tab === 'overdue' && <Overdue data={data} reload={load} />}
          {tab === 'network' && <Network data={data} reload={load} />}
          {tab === 'plans' && <Plans data={data} reload={load} />}
        </>
      )}
    </div>
  );
}

// ---------- Connections ----------

function Connections({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [editing, setEditing] = useState<any>(null);
  const [history, setHistory] = useState<any>(null);
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();
  const isManager = !!useAccount()?.isManager;
  const shown = useMemo(() => {
    const w = search.trim().toLowerCase();
    return data.connections.filter((x: any) => !w || `${x.customer_name} ${x.address} ${x.username || ''} ${x.device_serial || ''} ${x.ip_address || ''} ${x.account_no || ''}`.toLowerCase().includes(w));
  }, [data.connections, search]);
  const suspend = (x: any) => run(async () => {
    if (!(await confirmDialog(`Suspend ${x.customer_name} at ${x.address}? Turn the line off on your network as well.`))) return;
    try { await rpc('billing', 'isp_suspend', { p_connection: x.id, p_reason: 'non_payment' }); toast.success('Connection suspended'); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const reconnect = (x: any) => run(async () => {
    const fee = num(data.settings.reconnect_fee);
    const override = num(x.overdue) > 0;
    if (override && !isManager) { toast.error(`${x.customer_name} still owes ${money(x.overdue)} past due`, { detail: 'Take the payment first, or ask an owner or admin to reconnect anyway.' }); return; }
    const ask = `${override ? `${x.customer_name} still owes ${money(x.overdue)} past due. Reconnect anyway?` : `Reconnect ${x.customer_name}?`}${fee > 0 ? ` A ${money(fee)} reconnection fee invoice will be sent.` : ''}`;
    if (!(await confirmDialog(ask))) return;
    try { await rpc('billing', 'isp_reconnect', { p_connection: x.id, p_charge_fee: true, p_override: override }); toast.success('Connection is back on'); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const disconnect = (x: any) => run(async () => {
    if (!(await confirmDialog(`Disconnect ${x.customer_name} for good? Use this when the service ends. Cancel their subscription separately.`))) return;
    try { await rpc('billing', 'isp_disconnect', { p_connection: x.id, p_note: null }); toast.success('Disconnected'); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const openHistory = async (x: any) => {
    try { setHistory({ x, events: await rpc<any[]>('billing', 'isp_connection_events', { p_connection: x.id }) }); } catch (err: any) { toast.error(err.message); }
  };
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
        <input type="search" aria-label="Search connections" placeholder="Search name, address, username, serial or IP" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 360 }} />
        <button className="primary" onClick={() => setEditing({})}>New connection</button>
      </div>
      {data.connections.length === 0 ? (
        <div className="card"><EmptyState icon="subscriptions" title="No subscriber lines yet" line="Add each line with its address, router serial and login. Link it to the customer's subscription so the monthly fee keeps billing as normal." /></div>
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Subscriber</th><th className={k.lo}>Address</th><th>Plan</th><th className={k.lo}>Router and login</th><th className={k.lo}>Last usage</th><th style={right}>Owed</th><th>Status</th><th /></tr></thead>
            <tbody>{shown.map((x: any) => (
              <tr key={x.id}>
                <td><strong>{x.customer_name}</strong>{x.account_no && <span className="muted"> · {x.account_no}</span>}{x.subscription_id && <div><Link href={`/dashboard/subscriptions/${x.subscription_id}`} className="muted small">Subscription {x.subscription_number}</Link></div>}</td>
                <td className={k.lo}>{x.address}{x.area && <span className="muted"> · {x.area}</span>}</td>
                <td>{x.plan_name || '—'}</td>
                <td className={`small ${k.lo}`}>{x.device_serial || '—'}{x.username && <div className="muted">{x.username}{x.ip_address && ` · ${x.ip_address}`}</div>}</td>
                <td className={k.lo}>{x.last_usage ? `${num(x.last_usage.gb_used)} GB${x.data_cap_gb ? ` of ${num(x.data_cap_gb)}` : ''}` : '—'}</td>
                <td style={right}>{money(x.balance)}{num(x.overdue) > 0 && <div className="badge danger">{money(x.overdue)} overdue</div>}</td>
                <td><span className={`badge ${STATUS[x.status][1]}`}>{STATUS[x.status][0]}</span></td>
                <td style={{ ...right, whiteSpace: 'nowrap' }}>
                  {x.status === 'active' && <button className="link" disabled={busy} onClick={() => suspend(x)}>Suspend</button>}
                  {x.status === 'suspended' && <button className="link" disabled={busy} onClick={() => reconnect(x)}>Reconnect</button>}{' '}
                  <button className="link" onClick={() => openHistory(x)}>History</button>{' '}
                  <button className="link" onClick={() => setEditing(x)}>Edit</button>{' '}
                  {x.status !== 'disconnected' && <button className="link" disabled={busy} onClick={() => disconnect(x)}>End</button>}
                </td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {editing && <ConnectionForm row={editing} data={data} onClose={() => setEditing(null)} onSaved={reload} />}
      {history && (
        <Modal title={`History · ${history.x.customer_name}`} onClose={() => setHistory(null)}>
          {history.events.length === 0 ? <p className="muted">Nothing yet.</p> : (
            <ul className="stack" style={{ listStyle: 'none', padding: 0 }}>
              {history.events.map((e: any) => <li key={e.id}><strong>{e.kind.replace(/_/g, ' ')}</strong> <span className="muted">{formatDate(e.at)}</span>{e.note && <div className="muted small">{e.note}</div>}</li>)}
            </ul>
          )}
        </Modal>
      )}
    </div>
  );
}

function ConnectionForm({ row, data, onClose, onSaved }: { row: any; data: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const keys = ['customer_id', 'subscription_id', 'isp_plan_id', 'asset_id', 'account_no', 'address', 'area', 'device_serial', 'mac_address', 'ip_address', 'username', 'installed_on', 'notes'];
  const [form, setForm] = useState<Record<string, string>>(Object.fromEntries(keys.map((k) => [k, row[k] == null ? '' : String(row[k])])));
  const customers = useCustomers();
  const [subs, setSubs] = useState<any[]>([]);
  useEffect(() => { rpc<any[]>('billing', 'list_subscriptions').then((d) => setSubs(d || [])).catch(() => undefined); }, []);
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const mine = subs.filter((s) => s.customer_id === form.customer_id);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('billing', 'isp_connection_save', { p_id: row.id || null, p_data: form }); toast.success('Connection saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit connection' : 'New connection'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Subscriber"><select required value={form.customer_id} onChange={(e) => setForm({ ...form, customer_id: e.target.value, subscription_id: '' })}><option value="">{customers ? 'Choose a customer' : 'Loading customers…'}</option>{(customers || []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>
          <Field label="Subscription that bills the monthly fee"><select value={form.subscription_id} onChange={set('subscription_id')}><option value="">{form.customer_id && mine.length === 0 ? 'None for this customer yet' : 'None'}</option>{mine.map((s) => <option key={s.id} value={s.id}>{s.number} · {s.status}</option>)}</select></Field>
        </div>
        <div className="form-grid">
          <Field label="Service plan"><select value={form.isp_plan_id} onChange={set('isp_plan_id')}><option value="">None</option>{data.plans.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
          <Field label="Account number"><input maxLength={60} value={form.account_no} onChange={set('account_no')} /></Field>
        </div>
        <Field label="Installation address"><input required maxLength={300} value={form.address} onChange={set('address')} /></Field>
        <div className="form-grid">
          <Field label="Area"><input maxLength={120} value={form.area} onChange={set('area')} placeholder="Used to find who an outage hits" /></Field>
          <Field label="Fed from"><select value={form.asset_id} onChange={set('asset_id')}><option value="">Not set</option>{data.assets.map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
        </div>
        <div className="form-grid">
          <Field label="Router or ONT serial"><input maxLength={80} value={form.device_serial} onChange={set('device_serial')} /></Field>
          <Field label="MAC address"><input maxLength={40} value={form.mac_address} onChange={set('mac_address')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Login username (PPPoE or RADIUS)"><input maxLength={120} value={form.username} onChange={set('username')} autoComplete="off" /></Field>
          <Field label="IP address"><input maxLength={60} value={form.ip_address} onChange={set('ip_address')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Installed on"><input type="date" value={form.installed_on} onChange={set('installed_on')} /></Field>
          <Field label="Notes"><input maxLength={500} value={form.notes} onChange={set('notes')} /></Field>
        </div>
        <p className="muted small">Passwords for the line are not stored here. Keep them in your network&apos;s own login server.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save connection</button></div>
      </form>
    </Modal>
  );
}

// ---------- Usage ----------

function Usage({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [period, setPeriod] = useState(lastMonth());
  const [rows, setRows] = useState<any[]>([]);
  const [fileMonth, setFileMonth] = useState(lastMonth());
  const { busy, run } = useSubmit();
  const month = data.usage.filter((u: any) => u.period === period);
  const over = month.filter((u: any) => u.data_cap_gb && num(u.gb_used) > num(u.data_cap_gb) && num(u.overage_per_gb) > 0 && !u.invoice_id);
  const toBill = over.reduce((s: number, u: any) => s + Math.round((num(u.gb_used) - num(u.data_cap_gb)) * num(u.overage_per_gb) * 100) / 100, 0);
  const readFile = async (file?: File) => {
    if (!file) return;
    const grid = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    const head = (grid.shift() || []).map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
    const col = (names: string[]) => head.findIndex((h) => names.includes(h));
    const ui = col(['username', 'user', 'login']); const si = col(['device_serial', 'serial', 'router_serial']); const ai = col(['account_no', 'account']);
    const gi = col(['gb_used', 'gb', 'usage_gb', 'total_gb']); const mi = col(['period', 'month', 'date']);
    if (gi < 0 || (ui < 0 && si < 0 && ai < 0)) { toast.error('The file needs a GB column and a username, serial or account column'); return; }
    setRows(grid.map((r) => ({ username: ui >= 0 ? r[ui] : '', device_serial: si >= 0 ? r[si] : '', account_no: ai >= 0 ? r[ai] : '', gb_used: r[gi], period: mi >= 0 && r[mi] ? (r[mi].length === 7 ? `${r[mi]}-01` : r[mi]) : fileMonth })));
  };
  const importRows = () => run(async () => {
    try {
      const res = await rpc<any>('billing', 'isp_usage_import', { p_rows: rows });
      const extra = [res.updated && `${res.updated} updated`, res.already_billed && `${res.already_billed} already billed, left alone`, res.skipped.length && `${res.skipped.length} not matched, for example row ${res.skipped[0].row}`].filter(Boolean).join(', ');
      toast.success(`${res.added} usage rows added`, extra ? { detail: extra } : undefined);
      setRows([]);
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });
  const bill = () => run(async () => {
    if (!(await confirmDialog(`Send ${over.length} extra-data ${over.length === 1 ? 'invoice' : 'invoices'} for ${money(toBill)}? They are posted to your books.`))) return;
    try { const res = await rpc<any>('billing', 'isp_bill_overage', { p_period: period }); toast.success(`${res.invoices} invoices sent for ${money(res.total)}`); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <h2 style={{ margin: 0 }}>Import usage</h2>
        <p className="muted">Export a CSV from your RADIUS or billing server with a username (or router serial or account number) and GB used for the month. Importing the same month again replaces the figures, unless that month is already invoiced.</p>
        <div className="form-grid">
          <Field label="Month, if the file has no month column"><input type="month" value={fileMonth.slice(0, 7)} onChange={(e) => setFileMonth(`${e.target.value}-01`)} /></Field>
          <Field label="Usage file (CSV)"><input type="file" accept=".csv,text/csv" onChange={(e) => readFile(e.target.files?.[0])} /></Field>
        </div>
        {rows.length > 0 && <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}><span className="muted">{rows.length} rows read</span><button className="primary" disabled={busy} onClick={importRows}>Import {rows.length} rows</button></div>}
      </div>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
        <Field label="Month"><input type="month" value={period.slice(0, 7)} onChange={(e) => setPeriod(monthStart(`${e.target.value}-01`))} /></Field>
        <button className="primary" disabled={busy || over.length === 0} onClick={bill}>{over.length ? `Bill extra data: ${money(toBill)}` : 'Nothing over the allowance'}</button>
      </div>
      {month.length === 0 ? <div className="card"><EmptyState compact icon="analytics" title="No usage for this month" line="Import a usage file to see who went over their allowance." /></div> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Subscriber</th><th>Plan</th><th style={right}>Used</th><th style={right}>Allowance</th><th style={right}>Over</th><th>Invoice</th></tr></thead>
            <tbody>{month.map((u: any) => {
              const extra = u.data_cap_gb ? Math.max(num(u.gb_used) - num(u.data_cap_gb), 0) : 0;
              return (
                <tr key={u.id}><td>{u.customer_name}{u.username && <span className="muted"> · {u.username}</span>}</td><td>{u.plan_name || '—'}</td><td style={right}>{num(u.gb_used)} GB</td>
                  <td style={right}>{u.data_cap_gb ? `${num(u.data_cap_gb)} GB` : 'Unlimited'}</td><td style={right}>{extra > 0 ? `${extra.toFixed(1)} GB` : '—'}</td>
                  <td>{u.invoice_number ? `${u.invoice_number} · ${money(u.overage_amount)}` : '—'}</td></tr>
              );
            })}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}

// ---------- Unpaid ----------

function Overdue({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [list, setList] = useState<any[] | null>(null);
  const [grace, setGrace] = useState(String(data.settings.grace_days));
  const [fee, setFee] = useState(String(data.settings.reconnect_fee));
  const load = () => rpc<any[]>('billing', 'isp_suspend_candidates').then(setList).catch((err) => { toast.error(err.message); setList([]); });
  useEffect(() => { load(); }, [data]);
  const { busy, run } = useSubmit();
  const suspend = (x: any) => run(async () => {
    if (!(await confirmDialog(`Suspend ${x.customer_name}? They owe ${money(x.overdue)}. Turn the line off on your network as well.`))) return;
    try { await rpc('billing', 'isp_suspend', { p_connection: x.id, p_reason: 'non_payment' }); toast.success('Connection suspended'); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const saveSettings = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('billing', 'isp_settings_save', { p_grace_days: Number(grace), p_reconnect_fee: Number(fee) }); toast.success('Settings saved'); await reload(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={saveSettings} style={{ alignItems: 'end' }}>
        <Field label="Days past due before a line can be suspended"><input type="number" min="0" step="1" value={grace} onChange={(e) => setGrace(e.target.value)} /></Field>
        <Field label="Reconnection fee"><input type="number" min="0" step="0.01" value={fee} onChange={(e) => setFee(e.target.value)} /></Field>
        <button disabled={busy}>Save</button>
      </form>
      <p className="muted small">Nothing is cut off on its own. Each suspension is your call, so you can phone first. Only owners and admins can change these settings.</p>
      {!list ? <SkeletonTable rows={3} columns={5} /> : list.length === 0 ? (
        <div className="card"><EmptyState compact tone="done" icon="paid" title="Nobody is overdue" line={`No active line has bills more than ${data.settings.grace_days} days past due.`} /></div>
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Subscriber</th><th className={k.lo}>Address</th><th style={right}>Overdue</th><th>Oldest due</th><th /></tr></thead>
            <tbody>{list.map((x) => (
              <tr key={x.id}><td><strong>{x.customer_name}</strong>{x.username && <span className="muted"> · {x.username}</span>}</td><td className={k.lo}>{x.address}</td><td style={right}>{money(x.overdue)} <span className="muted">({x.invoices})</span></td>
                <td>{formatDate(x.oldest_due)}</td><td style={right}><button className="link" disabled={busy} onClick={() => suspend(x)}>Suspend</button></td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}

// ---------- Network ----------

function Network({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [asset, setAsset] = useState<any>(null);
  const [outage, setOutage] = useState<any>(null);
  const { busy, run } = useSubmit();
  const resolve = (o: any) => run(async () => {
    if (!(await confirmDialog('Mark this outage fixed?'))) return;
    try { await rpc('billing', 'isp_outage_resolve', { p_outage: o.id }); toast.success('Outage closed', { detail: 'Close the helpdesk ticket and field job when the work is signed off.' }); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
        <button onClick={() => setAsset({ kind: 'olt', status: 'up' })}>New network asset</button>
        <button className="primary" onClick={() => setOutage({ asset_id: '', area: '', summary: '', job: true })}>Report an outage</button>
      </div>
      <div className="card stack">
        <h2 style={{ margin: 0 }}>Outages</h2>
        {data.outages.length === 0 ? <p className="muted">No outages recorded.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>What</th><th>Where</th><th style={right}>Lines hit</th><th>Started</th><th>Ticket and job</th><th /></tr></thead>
              <tbody>{data.outages.map((o: any) => (
                <tr key={o.id}>
                  <td><strong>{o.summary}</strong></td>
                  <td>{o.asset_name || '—'}{o.area && <span className="muted"> · {o.area}</span>}</td>
                  <td style={right}>{o.affected}</td>
                  <td>{formatDate(o.started_at)}</td>
                  <td>{o.ticket_number && <Link href="/dashboard/chat/tickets">Ticket #{o.ticket_number}</Link>}{o.job_number && <> · <Link href={`/dashboard/field/jobs/${o.job_id}`}>Job {o.job_number}</Link></>}</td>
                  <td style={right}>{o.resolved_at ? <span className="badge success">Fixed {formatDate(o.resolved_at)}</span> : <button className="link" disabled={busy} onClick={() => resolve(o)}>Mark fixed</button>}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </div>
      <div className="card stack">
        <h2 style={{ margin: 0 }}>Network assets</h2>
        {data.assets.length === 0 ? <EmptyState compact icon="iot" title="No network assets yet" line="Add towers, OLTs, switches and cabinets, then pick which one feeds each line. An outage on an asset shows how many subscribers it hits." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Name</th><th>Type</th><th>Area and location</th><th>Serial and IP</th><th style={right}>Lines</th><th>Status</th><th /></tr></thead>
              <tbody>{data.assets.map((a: any) => (
                <tr key={a.id}><td><strong>{a.name}</strong></td><td>{a.kind}</td><td>{a.area || '—'}{a.location && <span className="muted"> · {a.location}</span>}</td><td className="small">{a.serial || '—'}{a.ip_address && <span className="muted"> · {a.ip_address}</span>}</td>
                  <td style={right}>{a.connections}</td><td><span className={`badge ${a.status === 'up' ? 'success' : a.status === 'down' ? 'danger' : ''}`}>{a.status}</span></td>
                  <td style={right}><button className="link" onClick={() => setAsset(a)}>Edit</button></td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </div>
      {asset && <AssetForm row={asset} onClose={() => setAsset(null)} onSaved={reload} />}
      {outage && <OutageForm assets={data.assets} onClose={() => setOutage(null)} onSaved={reload} />}
    </div>
  );
}

function AssetForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const keys = ['name', 'kind', 'area', 'location', 'serial', 'ip_address', 'status', 'notes'];
  const [form, setForm] = useState<Record<string, string>>(Object.fromEntries(keys.map((k) => [k, row[k] == null ? '' : String(row[k])])));
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('billing', 'isp_asset_save', { p_id: row.id || null, p_data: form }); toast.success('Asset saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit network asset' : 'New network asset'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Name"><input required maxLength={120} value={form.name} onChange={set('name')} placeholder="OLT North 1" /></Field>
          <Field label="Type"><select value={form.kind} onChange={set('kind')}>{['tower', 'olt', 'switch', 'router', 'cabinet', 'splitter', 'radio', 'other'].map((k) => <option key={k}>{k}</option>)}</select></Field>
        </div>
        <div className="form-grid">
          <Field label="Area"><input maxLength={120} value={form.area} onChange={set('area')} /></Field>
          <Field label="Location"><input maxLength={300} value={form.location} onChange={set('location')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Serial"><input maxLength={80} value={form.serial} onChange={set('serial')} /></Field>
          <Field label="Management IP"><input maxLength={60} value={form.ip_address} onChange={set('ip_address')} /></Field>
        </div>
        <Field label="Status"><select value={form.status} onChange={set('status')}>{['up', 'down', 'maintenance', 'retired'].map((k) => <option key={k}>{k}</option>)}</select></Field>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save asset</button></div>
      </form>
    </Modal>
  );
}

function OutageForm({ assets, onClose, onSaved }: { assets: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const [form, setForm] = useState({ asset_id: '', area: '', summary: '', job: true });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('billing', 'isp_outage_open', { p_asset: form.asset_id || null, p_area: form.area, p_summary: form.summary, p_field_job: form.job });
        toast.success('Outage reported', { detail: form.job ? 'An urgent helpdesk ticket and a field job were opened.' : 'An urgent helpdesk ticket was opened.' });
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="Report an outage" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <Field label="What happened"><input required maxLength={150} value={form.summary} onChange={(e) => setForm({ ...form, summary: e.target.value })} placeholder="Fibre cut on Main Road" /></Field>
        <div className="form-grid">
          <Field label="Asset"><select value={form.asset_id} onChange={(e) => setForm({ ...form, asset_id: e.target.value })}><option value="">Not sure</option>{assets.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
          <Field label="Area"><input maxLength={120} value={form.area} onChange={(e) => setForm({ ...form, area: e.target.value })} /></Field>
        </div>
        <label style={{ display: 'flex', flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.job} onChange={(e) => setForm({ ...form, job: e.target.checked })} /> Send a technician (opens a field job)</label>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Report outage</button></div>
      </form>
    </Modal>
  );
}

// ---------- Plans ----------

function Plans({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [editing, setEditing] = useState<any>(null);
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" onClick={() => setEditing({ active: true })}>New service plan</button></div>
      {data.plans.length === 0 ? (
        <div className="card"><EmptyState icon="subscriptions" title="No service plans yet" line="A service plan adds speed, data allowance and the price per extra GB to a billing plan. The billing plan sets the monthly price." action={{ label: 'Billing plans', href: '/dashboard/subscriptions/plans' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Plan</th><th>Billing plan</th><th>Speed</th><th style={right}>Allowance</th><th style={right}>Extra GB</th><th style={right}>Lines</th><th /></tr></thead>
            <tbody>{data.plans.map((p: any) => (
              <tr key={p.id}><td><strong>{p.name}</strong>{p.technology && <span className="muted"> · {p.technology}</span>}{!p.active && <span className="badge" style={{ marginLeft: 6 }}>Not selling</span>}</td>
                <td>{p.plan_name || <span className="muted">Not linked</span>}</td><td>{p.down_mbps ? `${num(p.down_mbps)}/${num(p.up_mbps)} Mbps` : '—'}</td>
                <td style={right}>{p.data_cap_gb ? `${num(p.data_cap_gb)} GB` : 'Unlimited'}</td><td style={right}>{num(p.overage_per_gb) > 0 ? money(p.overage_per_gb) : '—'}</td>
                <td style={right}>{p.subscribers}</td><td style={right}><button className="link" onClick={() => setEditing(p)}>Edit</button></td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {editing && <PlanForm row={editing} onClose={() => setEditing(null)} onSaved={reload} />}
    </div>
  );
}

function PlanForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const keys = ['name', 'plan_id', 'technology', 'down_mbps', 'up_mbps', 'data_cap_gb', 'overage_per_gb'];
  const [form, setForm] = useState<Record<string, any>>({ ...Object.fromEntries(keys.map((k) => [k, row[k] == null ? '' : String(row[k])])), active: row.active !== false });
  const plans = usePlans();
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('billing', 'isp_plan_save', { p_id: row.id || null, p_data: form }); toast.success('Plan saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit service plan' : 'New service plan'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Name"><input required maxLength={120} value={form.name} onChange={set('name')} placeholder="Fibre 50" /></Field>
          <Field label="Billing plan (monthly price)"><select value={form.plan_id} onChange={set('plan_id')}><option value="">{plans ? 'Not linked' : 'Loading plans…'}</option>{(plans || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        </div>
        <div className="form-grid">
          <Field label="Technology"><input maxLength={40} value={form.technology} onChange={set('technology')} placeholder="Fibre, wireless, DSL" /></Field>
          <Field label="Download Mbps"><input type="number" min="0" step="any" value={form.down_mbps} onChange={set('down_mbps')} /></Field>
          <Field label="Upload Mbps"><input type="number" min="0" step="any" value={form.up_mbps} onChange={set('up_mbps')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Monthly data allowance in GB (blank for unlimited)"><input type="number" min="0" step="any" value={form.data_cap_gb} onChange={set('data_cap_gb')} /></Field>
          <Field label="Price per extra GB"><input type="number" min="0" step="0.0001" value={form.overage_per_gb} onChange={set('overage_per_gb')} /></Field>
        </div>
        <label style={{ display: 'flex', flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On sale</label>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save plan</button></div>
      </form>
    </Modal>
  );
}
