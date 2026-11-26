import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Attention, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { BarChart } from '@/components/ui/DataViz';
import ms from '@/styles/manufacturing.module.css';
import ManufacturingNav from '@/components/ManufacturingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Sites and production for mining, oil and gas, and energy: daily output per site, machine hours
// (which drive maintenance by running hours), safety incidents, royalties posted to the books, and meter billing.
export default function Resources() {
  return <AppShell><ResourcesApp /></AppShell>;
}

type Tab = 'production' | 'hours' | 'safety' | 'royalties' | 'meters';
const TABS: [Tab, string][] = [['production', 'Sites and production'], ['hours', 'Equipment hours'], ['safety', 'Safety (HSE)'], ['royalties', 'Royalties and levies'], ['meters', 'Meters and billing']];
const num = (v: any) => Number(v || 0);
const qty = (v: any) => num(v).toLocaleString(undefined, { maximumFractionDigits: 3 });
const KINDS: Record<string, string> = { mine: 'Mine', quarry: 'Quarry', well: 'Well', field: 'Oil or gas field', plant: 'Plant', solar: 'Solar farm', wind: 'Wind farm', hydro: 'Hydro', other: 'Other' };
const UNITS = ['tonne', 'kg', 'ounce', 'carat', 'm3', 'barrel', 'mcf', 'MMBtu', 'litre', 'MWh', 'kWh'];
const monthStart = () => today().slice(0, 8) + '01';

function ResourcesApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('production');
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const load = () => rpc('mfg', 'res_overview', { p_from: range.from, p_to: range.to }).then((d) => { setData(d); setError(''); }).catch((err) => { setError(err.message); setData({ sites: [], production: [], equipment: [], hours: [], incidents: [], levy_rules: [], levy_runs: [], meters: [], readings: [], customers: [], safety: {} }); });
  useEffect(() => { const q = router.query.tab; if (typeof q === 'string' && TABS.some(([k]) => k === q)) setTab(q as Tab); }, [router.query.tab]);
  useEffect(() => { load(); }, [range.from, range.to]);

  const go = (t: Tab) => () => setTab(t);
  const attention = !data ? [] : [
    ...(data.equipment || []).filter((e: any) => e.next_service && num(e.next_service.hours_left) <= 0).map((e: any) => ({
      key: `svc-${e.id}`, tag: 'Service overdue', text: <>{e.name}: {e.next_service.name} is {qty(-num(e.next_service.hours_left))} h overdue</>, href: '/dashboard/manufacturing/maintenance', action: 'Open maintenance'
    })),
    ...(num(data.safety?.actions_overdue) > 0 ? [{ key: 'hse', tag: 'Safety', text: <>{data.safety.actions_overdue} incident {num(data.safety.actions_overdue) === 1 ? 'action is' : 'actions are'} overdue</>, onClick: go('safety'), action: 'See incidents' }] : []),
    ...(data.incidents || []).filter((i: any) => i.status !== 'closed' && (i.severity === 'high' || i.severity === 'critical')).map((i: any) => ({
      key: `inc-${i.id}`, tag: `${i.severity} incident open`, text: <>{i.title}{i.site ? ` · ${i.site}` : ''}</>, onClick: go('safety'), action: 'See incidents'
    })),
    ...(data.sites || []).filter((s: any) => s.status === 'active' && !num(s.period_qty)).map((s: any) => ({
      key: `site-${s.id}`, tag: 'No output logged', text: <>{s.name} has nothing logged in this period</>, onClick: go('production'), action: 'Log production'
    }))
  ];

  return (
    <div className={`stack ${ms.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Sites and production</h1>
          <p className="muted">Mines, wells and plants: what each one produced, machine hours, safety, royalties and energy sold.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
          <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
          <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => { setData(null); load(); }} />
      {data && !error && <Attention tone="danger" items={attention} />}
      <div className="tabs" role="tablist" aria-label="Sites and production" style={{ overflowX: 'auto' }}>
        {TABS.map(([key, label]) => <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
      </div>
      {!data ? <div className="card"><SkeletonTable rows={4} columns={6} /></div>
        : tab === 'production' ? <Production data={data} reload={load} />
        : tab === 'hours' ? <Hours data={data} reload={load} />
        : tab === 'safety' ? <Safety data={data} reload={load} />
        : tab === 'royalties' ? <Royalties data={data} reload={load} range={range} />
        : <Meters data={data} reload={load} />}
    </div>
  );
}

type P = { data: any; reload: () => Promise<any> };
const Actions = ({ onClose, busy, label = 'Save' }: { onClose: () => void; busy: boolean; label?: string }) => (
  <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end', flexWrap: 'wrap' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : label}</button></div>
);

function useForm(initial: Record<string, any>) {
  const [form, setForm] = useState<Record<string, any>>(initial);
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.type === 'checkbox' ? e.target.checked : e.target.value });
  return { form, setForm, set };
}

// ---------- Sites and production ----------

function Production({ data, reload }: P) {
  const [site, setSite] = useState<any>(null);
  const [logging, setLogging] = useState(false);
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();
  const words = search.trim().toLowerCase();
  const log = data.production.filter((p: any) => !words || `${p.site} ${p.shift || ''} ${p.grade || ''}`.toLowerCase().includes(words));
  const totalValue = data.sites.reduce((sum: number, s: any) => sum + num(s.period_value), 0);
  const remove = (p: any) => run(async () => {
    if (!(await confirmDialog(`Remove ${qty(p.quantity)} ${p.unit} logged for ${p.site} on ${formatDate(p.log_date)}?`))) return;
    try { await rpc('mfg', 'res_production_remove', { p_id: p.id }); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
        <button type="button" onClick={() => setSite({ kind: 'mine', unit: 'tonne', status: 'active' })}>New site</button>
        <button className="primary" disabled={data.sites.length === 0} onClick={() => setLogging(true)}>Log production</button>
      </div>
      {data.sites.length === 0 ? (
        <div className="card"><EmptyState icon="manufacturing" title="No sites yet" line="Add each mine, well or plant with the unit it produces in, such as tonnes, barrels or MWh."
          action={{ label: 'New site', onClick: () => setSite({ kind: 'mine', unit: 'tonne', status: 'active' }) }} /></div>
      ) : (
        <>
        <section className="card" aria-label="Production value by site">
          <BarChart label="Production value by site in this period" fmt={money}
            rows={data.sites.map((s: any) => ({ key: s.id, label: s.name, value: num(s.period_value) }))}
            summary={<><b>{money(totalValue)}</b> produced across {data.sites.length} {data.sites.length === 1 ? 'site' : 'sites'}</>} />
        </section>
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Site</th><th className={ms.hideSm}>Type</th><th className={ms.hideSm}>Licence</th><th className="num">Produced in period</th><th className="num">Value</th><th className={ms.hideSm}>Last log</th><th className={ms.hideSm}>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.sites.map((s: any) => (
              <tr key={s.id}>
                <td><strong>{s.name}</strong>{s.location && <span className="muted"> · {s.location}</span>}</td>
                <td className={ms.hideSm}>{KINDS[s.kind]}</td><td className={ms.hideSm}>{s.licence_ref || '—'}</td>
                <td className="num">{qty(s.period_qty)} {s.unit}</td>
                <td className="num">{money(s.period_value)}</td>
                <td className={ms.hideSm}>{s.last_log ? formatDate(s.last_log) : '—'}</td>
                <td className={ms.hideSm}><span className={`badge ${s.status === 'active' ? 'success' : ''}`}>{s.status}</span></td>
                <td className="num"><button type="button" className="link" aria-label={`Edit ${s.name}`} onClick={() => setSite(s)}>Edit</button></td>
              </tr>
            ))}</tbody>
          </table>
        </div>
        </>
      )}
      {data.production.length > 0 && (
        <div className="card table-wrap">
          <h3 style={{ marginTop: 0 }}>Production log</h3>
          <div className={ms.toolbar} style={{ marginBottom: 8 }}>
            <input type="search" aria-label="Search production log" placeholder="Search by site, shift or grade" value={search} onChange={(e) => setSearch(e.target.value)} />
            {search && <button type="button" className="ghost small" onClick={() => setSearch('')}>Clear filters</button>}
            <span className={ms.toolbarEnd} aria-live="polite">{log.length} {log.length === 1 ? 'entry' : 'entries'}</span>
          </div>
          {log.length === 0 ? <EmptyState compact icon="search" title="No entries match" action={{ label: 'Clear filters', onClick: () => setSearch('') }} /> : (
          <table>
            <thead><tr><th>Date</th><th>Site</th><th className={ms.hideSm}>Shift</th><th className={ms.hideSm}>Grade</th><th className="num">Quantity</th><th className={`num ${ms.hideSm}`}>Value</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{log.map((p: any) => (
              <tr key={p.id}>
                <td>{formatDate(p.log_date)}</td><td>{p.site}</td><td className={ms.hideSm}>{p.shift || '—'}</td><td className={ms.hideSm}>{p.grade || '—'}</td>
                <td className="num">{qty(p.quantity)} {p.unit}</td><td className={`num ${ms.hideSm}`}>{money(p.value)}</td>
                <td className="num">{p.levied ? <span className="badge">Royalty posted</span> : <button type="button" className="link" disabled={busy} aria-busy={busy || undefined} aria-label={`Remove ${p.site} entry for ${formatDate(p.log_date)}`} onClick={() => remove(p)}>Remove</button>}</td>
              </tr>
            ))}</tbody>
          </table>
          )}
        </div>
      )}
      {site && <SiteForm row={site} onClose={() => setSite(null)} onSaved={reload} />}
      {logging && <LogProduction sites={data.sites.filter((s: any) => s.status === 'active')} onClose={() => setLogging(false)} onSaved={reload} />}
    </div>
  );
}

function SiteForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['name', 'kind', 'unit', 'unit_price', 'licence_ref', 'location', 'status', 'notes'];
  const { form, set } = useForm(Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])));
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_site_save', { p_id: row.id || null, p_data: form }); toast.success('Site saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit site' : 'New site'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input value={form.name} onChange={set('name')} required maxLength={120} placeholder="North pit" /></label>
          <label>Type<select value={form.kind} onChange={set('kind')}>{Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Produces in<input list="res-units" value={form.unit} onChange={set('unit')} required maxLength={20} /></label>
          <label>Price per unit (for value and royalties)<input type="number" min="0" step="any" value={form.unit_price} onChange={set('unit_price')} /></label>
        </div>
        <datalist id="res-units">{UNITS.map((u) => <option key={u} value={u} />)}</datalist>
        <div className="form-grid">
          <label>Licence or lease number<input value={form.licence_ref} onChange={set('licence_ref')} maxLength={120} /></label>
          <label>Location<input value={form.location} onChange={set('location')} maxLength={200} /></label>
        </div>
        <label>Status<select value={form.status} onChange={set('status')}><option value="active">Active</option><option value="paused">Paused</option><option value="closed">Closed</option></select></label>
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function LogProduction({ sites, onClose, onSaved }: { sites: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, setForm, set } = useForm({ site: sites[0]?.id || '', date: today(), quantity: '', value: '', shift: '', grade: '', notes: '' });
  const site = sites.find((s) => s.id === form.site);
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('mfg', 'res_production_log', { p_site: form.site, p_date: form.date, p_quantity: Number(form.quantity), p_value: form.value === '' ? null : Number(form.value), p_shift: form.shift, p_grade: form.grade, p_notes: form.notes });
      toast.success('Production logged'); setForm({ ...form, quantity: '', value: '', notes: '' }); await onSaved();
    } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title="Log production" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Site<select value={form.site} onChange={set('site')} required>{sites.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>Date<input type="date" value={form.date} max={today()} onChange={set('date')} required /></label>
        </div>
        <div className="form-grid">
          <label>Quantity ({site?.unit || 'units'})<input type="number" min="0" step="any" value={form.quantity} onChange={set('quantity')} required /></label>
          <label>Value<input type="number" min="0" step="0.01" value={form.value} onChange={set('value')} placeholder={site?.unit_price ? `Default ${money(num(form.quantity) * num(site.unit_price))}` : 'Optional'} /></label>
        </div>
        <div className="form-grid">
          <label>Shift<input value={form.shift} onChange={set('shift')} maxLength={40} placeholder="Day" /></label>
          <label>Grade or quality<input value={form.grade} onChange={set('grade')} maxLength={60} /></label>
        </div>
        <label>Notes<input value={form.notes} onChange={set('notes')} maxLength={300} /></label>
        <Actions onClose={onClose} busy={busy} label="Log and add another" />
      </form>
    </Modal>
  );
}

// ---------- Equipment hours ----------

function Hours({ data, reload }: P) {
  const { form, setForm, set } = useForm({ equipment: '', site: '', date: today(), hours: '', operator: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      const r = await rpc<any>('mfg', 'res_hours_log', { p_equipment: form.equipment, p_site: form.site || null, p_date: form.date, p_hours: Number(form.hours), p_operator: form.operator });
      toast.success(r.maintenance_raised ? `Hours saved. ${r.maintenance_raised} service request raised.` : 'Hours saved');
      setForm({ ...form, hours: '' }); await reload();
    } catch (err: any) { toast.error(err.message); }
  }); };
  if (data.equipment.length === 0) return <div className="card"><EmptyState icon="manufacturing" title="No equipment yet" line="Add your trucks, rigs, pumps and generators under Maintenance, with a service every so many hours. Then log their running hours here." action={{ label: 'Open maintenance', href: '/dashboard/manufacturing/maintenance' }} /></div>;
  return (
    <div className="stack">
      <form className="card stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Equipment<select value={form.equipment} onChange={set('equipment')} required><option value="">Choose</option>{data.equipment.map((e: any) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></label>
          <label>Site<select value={form.site} onChange={set('site')}><option value="">None</option>{data.sites.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>Date<input type="date" value={form.date} max={today()} onChange={set('date')} required /></label>
          <label>Hours run<input type="number" min="0.1" max="24" step="0.1" value={form.hours} onChange={set('hours')} required /></label>
          <label>Operator<input value={form.operator} onChange={set('operator')} maxLength={120} /></label>
        </div>
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Log hours'}</button></div>
      </form>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Equipment</th><th className={`num ${ms.hideSm}`}>Total hours</th><th className={`num ${ms.hideSm}`}>Hours in period</th><th>Next service</th><th className={ms.hideSm}>Open requests</th></tr></thead>
          <tbody>{data.equipment.map((e: any) => {
            const left = e.next_service ? num(e.next_service.hours_left) : null;
            return (
              <tr key={e.id}>
                <td><strong>{e.name}</strong>{e.category && <span className="muted"> · {e.category}</span>}</td>
                <td className={`num ${ms.hideSm}`}>{qty(e.usage_hours)}</td>
                <td className={`num ${ms.hideSm}`}>{qty(e.period_hours)}</td>
                <td>{e.next_service ? <span className={`badge ${left! <= 0 ? 'danger' : left! < 50 ? 'warning' : ''}`}>{e.next_service.name}: {left! <= 0 ? `${qty(-left!)} h overdue` : `in ${qty(left)} h`}</span> : <span className="muted">No hours-based service set</span>}</td>
                <td className={ms.hideSm}>{num(e.open_requests) > 0 ? <a href="/dashboard/manufacturing/maintenance">{e.open_requests} open</a> : '—'}</td>
              </tr>
            );
          })}</tbody>
        </table>
      </div>
      {data.hours.length > 0 && (
        <div className="card table-wrap">
          <h3 style={{ marginTop: 0 }}>Hours logged</h3>
          <table><thead><tr><th>Date</th><th>Equipment</th><th className={ms.hideSm}>Site</th><th className={ms.hideSm}>Operator</th><th className="num">Hours</th></tr></thead>
            <tbody>{data.hours.map((h: any) => <tr key={h.id}><td>{formatDate(h.log_date)}</td><td>{h.equipment}</td><td className={ms.hideSm}>{h.site || '—'}</td><td className={ms.hideSm}>{h.operator || '—'}</td><td className="num">{qty(h.hours)}</td></tr>)}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}

// ---------- Safety ----------

const INCIDENT_KINDS: Record<string, string> = { injury: 'Injury', near_miss: 'Near miss', spill: 'Spill', fire: 'Fire', environmental: 'Environmental', property: 'Property damage', vehicle: 'Vehicle', other: 'Other' };
const SEVERITY_BADGE: Record<string, string> = { low: '', medium: 'warning', high: 'danger', critical: 'danger' };

function Safety({ data, reload }: P) {
  const [editing, setEditing] = useState<any>(null);
  const [actionsFor, setActionsFor] = useState<any>(null);
  const [show, setShow] = useState<'open' | 'closed' | 'all'>('open');
  const s = data.safety || {};
  const incidents = data.incidents.filter((i: any) => show === 'all' || (show === 'closed' ? i.status === 'closed' : i.status !== 'closed'));
  return (
    <div className="stack">
      <div className="stats">
        <div className="card"><span className="muted">Days since a lost-time incident</span><strong>{s.days_since_lost_time ?? 'None recorded'}</strong></div>
        <div className="card"><span className="muted">Open incidents</span><strong>{s.open || 0}</strong></div>
        <div className="card"><span className="muted">Actions overdue</span><strong className={num(s.actions_overdue) > 0 ? ms.bad : ''}>{s.actions_overdue || 0}{num(s.actions_overdue) > 0 ? ' · act now' : ''}</strong></div>
        <div className="card"><span className="muted">Days lost this year</span><strong>{s.year_lost_days || 0}</strong></div>
      </div>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
        <Segmented label="Show incidents" value={show} onChange={setShow} options={[
          { value: 'open', label: withCount('Open', data.incidents.filter((i: any) => i.status !== 'closed').length) },
          { value: 'closed', label: withCount('Closed', data.incidents.filter((i: any) => i.status === 'closed').length) },
          { value: 'all', label: withCount('All', data.incidents.length) }
        ]} />
        <button type="button" className="primary" onClick={() => setEditing({ occurred_on: today(), kind: 'injury', severity: 'low', status: 'open', people_hurt: 0, lost_days: 0 })}>Report incident</button></div>
      {data.incidents.length === 0 ? <div className="card"><EmptyState icon="manufacturing" title="No incidents recorded" line="Log injuries, near misses, spills and fires with what will be done so it does not happen again." /></div>
        : incidents.length === 0 ? <div className="card"><EmptyState compact tone="done" icon="check" title={show === 'open' ? 'No open incidents' : 'Nothing here'} action={{ label: 'Show all', onClick: () => setShow('all') }} /></div> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th className={ms.hideSm}>Date</th><th>What happened</th><th className={ms.hideSm}>Site</th><th className={ms.hideSm}>Type</th><th>Severity</th><th className={`num ${ms.hideSm}`}>Hurt</th><th className={`num ${ms.hideSm}`}>Days lost</th><th className={ms.hideSm}>Actions</th><th className={ms.hideSm}>Status</th><th><span className="sr-only">Manage</span></th></tr></thead>
            <tbody>{incidents.map((i: any) => {
              const open = i.actions.filter((a: any) => !a.done_on).length;
              return (
                <tr key={i.id}>
                  <td className={ms.hideSm}>{formatDate(i.occurred_on)}</td><td><strong>{i.title}</strong></td><td className={ms.hideSm}>{i.site || '—'}</td><td className={ms.hideSm}>{INCIDENT_KINDS[i.kind]}</td>
                  <td><span className={`badge ${SEVERITY_BADGE[i.severity]}`}>{i.severity}</span></td>
                  <td className={`num ${ms.hideSm}`}>{i.people_hurt}</td><td className={`num ${ms.hideSm}`}>{i.lost_days}</td>
                  <td className={ms.hideSm}>{i.actions.length === 0 ? <span className="muted">None</span> : `${i.actions.length - open} of ${i.actions.length} done`}</td>
                  <td className={ms.hideSm}><span className={`badge ${i.status === 'closed' ? 'success' : ''}`}>{i.status}</span></td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button type="button" className="link" aria-label={`Actions for ${i.title}`} onClick={() => setActionsFor(i)}>Actions</button>{' '}<button type="button" className="link" aria-label={`Edit ${i.title}`} onClick={() => setEditing(i)}>Edit</button></td>
                </tr>
              );
            })}</tbody>
          </table>
        </div>
      )}
      {editing && <IncidentForm row={editing} sites={data.sites} onClose={() => setEditing(null)} onSaved={reload} />}
      {actionsFor && <IncidentActions incident={data.incidents.find((i: any) => i.id === actionsFor.id) || actionsFor} onClose={() => setActionsFor(null)} onChanged={reload} />}
    </div>
  );
}

function IncidentForm({ row, sites, onClose, onSaved }: { row: any; sites: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['site_id', 'occurred_on', 'kind', 'severity', 'people_hurt', 'lost_days', 'title', 'description', 'root_cause', 'status'];
  const { form, set } = useForm({ ...Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])), reported_to_authority: !!row.reported_to_authority });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_incident_save', { p_id: row.id || null, p_data: form }); toast.success('Incident saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit incident' : 'Report incident'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>What happened<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="Slip on wet ramp" /></label>
        <div className="form-grid">
          <label>Date<input type="date" value={form.occurred_on} max={today()} onChange={set('occurred_on')} required /></label>
          <label>Site<select value={form.site_id} onChange={set('site_id')}><option value="">None</option>{sites.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Type<select value={form.kind} onChange={set('kind')}>{Object.entries(INCIDENT_KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Severity<select value={form.severity} onChange={set('severity')}>{['low', 'medium', 'high', 'critical'].map((k) => <option key={k}>{k}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>People hurt<input type="number" min="0" step="1" value={form.people_hurt} onChange={set('people_hurt')} /></label>
          <label>Work days lost<input type="number" min="0" step="1" value={form.lost_days} onChange={set('lost_days')} /></label>
        </div>
        <label>Details<textarea rows={3} value={form.description} onChange={set('description')} /></label>
        <label>Root cause<textarea rows={2} value={form.root_cause} onChange={set('root_cause')} /></label>
        <div className="form-grid">
          <label><span><input type="checkbox" checked={form.reported_to_authority} onChange={set('reported_to_authority')} /> Reported to the authority</span></label>
          <label>Status<select value={form.status} onChange={set('status')}><option value="open">Open</option><option value="closed">Closed</option></select></label>
        </div>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function IncidentActions({ incident, onClose, onChanged }: { incident: any; onClose: () => void; onChanged: () => Promise<any> }) {
  const { form, setForm, set } = useForm({ action: '', owner: '', due: '' });
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_incident_action', { p_incident: incident.id, p_action: form.action, p_owner: form.owner, p_due: form.due || null }); setForm({ action: '', owner: '', due: '' }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  }); };
  const toggle = (a: any) => run(async () => { try { await rpc('mfg', 'res_incident_action_done', { p_action: a.id, p_done: !a.done_on }); await onChanged(); } catch (err: any) { toast.error(err.message); } });
  return (
    <Modal title={`Actions: ${incident.title}`} onClose={onClose}>
      <div className="stack">
        {incident.actions.length === 0 ? <p className="muted">No actions yet.</p> : (
          <div className="table-wrap"><table><thead><tr><th>Action</th><th>Who</th><th>Due</th><th /></tr></thead>
            <tbody>{incident.actions.map((a: any) => (
              <tr key={a.id}><td>{a.done_on ? <s>{a.action}</s> : a.action}</td><td>{a.owner_name || '—'}</td>
                <td>{a.due_on ? <span className={!a.done_on && a.due_on < today() ? 'badge danger' : ''}>{!a.done_on && a.due_on < today() ? 'Overdue · ' : ''}{formatDate(a.due_on)}</span> : '—'}</td>
                <td className="num"><button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => toggle(a)}>{a.done_on ? 'Reopen' : 'Mark done'}</button></td></tr>
            ))}</tbody></table></div>
        )}
        <form className="stack" onSubmit={add}>
          <label>New action<input value={form.action} onChange={set('action')} required maxLength={500} placeholder="Fit anti-slip strips to the ramp" /></label>
          <div className="form-grid">
            <label>Who<input value={form.owner} onChange={set('owner')} maxLength={120} /></label>
            <label>Due<input type="date" value={form.due} onChange={set('due')} /></label>
          </div>
          <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>Add action</button></div>
        </form>
      </div>
    </Modal>
  );
}

// ---------- Royalties and levies ----------

function Royalties({ data, reload, range }: P & { range: { from: string; to: string } }) {
  const [editing, setEditing] = useState<any>(null);
  const [preview, setPreview] = useState<any>(null);
  const { busy, run } = useSubmit();
  const work = () => run(async () => { try { setPreview(await rpc('mfg', 'res_levy_run', { p_from: range.from, p_to: range.to, p_post: false })); } catch (err: any) { toast.error(err.message); } });
  const post = () => run(async () => {
    if (!(await confirmDialog(`Post ${money(preview.total)} of royalties and levies for ${formatDate(range.from)} to ${formatDate(range.to)} to the books? This records the expense and the amount owed.`))) return;
    try { await rpc('mfg', 'res_levy_run', { p_from: range.from, p_to: range.to, p_post: true }); toast.success('Royalties posted'); setPreview(null); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  useEffect(() => { setPreview(null); }, [range.from, range.to]);
  return (
    <div className="stack">
      <div className="card stack">
        <p className="muted" style={{ margin: 0 }}>Enter each royalty, levy or tax exactly as your licence, lease or the law sets it. GET-LY does not supply rates. Posting records Royalties and Levies (expense) against Royalties and Levies Payable; pay it later as a normal bill or payment.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}>{data.can_post && <button onClick={() => setEditing({ basis: 'percent_of_value', active: true })}>New rule</button>}</div>
        {data.levy_rules.length === 0 ? <p className="muted">No rules yet.</p> : (
          <div className="table-wrap"><table><thead><tr><th>Name</th><th className={ms.hideSm}>Applies to</th><th>Worked out as</th><th className={ms.hideSm}>Paid to</th><th className={ms.hideSm}>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.levy_rules.map((r: any) => (
              <tr key={r.id}><td><strong>{r.name}</strong></td><td className={ms.hideSm}>{r.site || 'All sites'}</td>
                <td>{r.basis === 'per_unit' ? `${money(r.rate)} per unit produced` : `${num(r.rate)}% of production value`}</td>
                <td className={ms.hideSm}>{r.payable_to || '—'}</td><td className={ms.hideSm}><span className={`badge ${r.active ? 'success' : ''}`}>{r.active ? 'On' : 'Off'}</span></td>
                <td className="num">{data.can_post && <button type="button" className="link" aria-label={`Edit ${r.name}`} onClick={() => setEditing(r)}>Edit</button>}</td></tr>
            ))}</tbody></table></div>
        )}
      </div>
      <div className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <strong>Production {formatDate(range.from)} to {formatDate(range.to)} not yet charged</strong>
          <button type="button" disabled={busy || data.levy_rules.length === 0} aria-busy={busy || undefined} onClick={work}>Work it out</button>
        </div>
        <div aria-live="polite">
        {preview && (preview.lines.length === 0 ? <p className="muted">Nothing new to charge in this period.</p> : (
          <>
            <div className="table-wrap"><table><thead><tr><th>Rule</th><th className={ms.hideSm}>Site</th><th className="num">Quantity</th><th className="num">Value</th><th className="num">Amount</th></tr></thead>
              <tbody>{preview.lines.map((l: any, i: number) => <tr key={i}><td>{l.rule}</td><td className={ms.hideSm}>{l.site}</td><td className="num">{qty(l.quantity)} {l.unit}</td><td className="num">{money(l.value)}</td><td className="num">{money(l.amount)}</td></tr>)}
                <tr><td colSpan={3}><strong>Total</strong></td><td className={ms.hideSm} /><td className="num"><strong>{money(preview.total)}</strong></td></tr></tbody></table></div>
            <div style={{ display: 'flex', justifyContent: 'flex-end' }}>{data.can_post ? <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={post}>Post to the books</button> : <span className="muted">An owner or admin posts this.</span>}</div>
          </>
        ))}
        </div>
      </div>
      {data.levy_runs.length > 0 && (
        <div className="card table-wrap"><h3 style={{ marginTop: 0 }}>Posted</h3>
          <table><thead><tr><th>Period</th><th>Posted on</th><th className="num">Total</th></tr></thead>
            <tbody>{data.levy_runs.map((r: any) => <tr key={r.id}><td>{formatDate(r.period_from)} to {formatDate(r.period_to)}</td><td>{formatDate(r.created_at)}</td><td className="num">{money(r.total)}</td></tr>)}</tbody></table></div>
      )}
      {editing && <LevyForm row={editing} sites={data.sites} onClose={() => setEditing(null)} onSaved={reload} />}
    </div>
  );
}

function LevyForm({ row, sites, onClose, onSaved }: { row: any; sites: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ name: row.name || '', basis: row.basis, rate: row.rate == null ? '' : String(row.rate), site_id: row.site_id || '', payable_to: row.payable_to || '', active: row.active !== false });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_levy_rule_save', { p_id: row.id || null, p_data: form }); toast.success('Rule saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit rule' : 'New royalty or levy'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Name<input value={form.name} onChange={set('name')} required maxLength={120} placeholder="Mineral royalty" /></label>
        <div className="form-grid">
          <label>Worked out as<select value={form.basis} onChange={set('basis')}><option value="percent_of_value">Percent of production value</option><option value="per_unit">Fixed amount per unit produced</option></select></label>
          <label>{form.basis === 'per_unit' ? 'Amount per unit' : 'Percent'}<input type="number" min="0" step="any" value={form.rate} onChange={set('rate')} required /></label>
        </div>
        <div className="form-grid">
          <label>Applies to<select value={form.site_id} onChange={set('site_id')}><option value="">All sites</option>{sites.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>Paid to<input value={form.payable_to} onChange={set('payable_to')} maxLength={120} placeholder="Mines department" /></label>
        </div>
        <label><span><input type="checkbox" checked={form.active} onChange={set('active')} /> Rule is on</span></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

// ---------- Meters and billing ----------

function Meters({ data, reload }: P) {
  const [editing, setEditing] = useState<any>(null);
  const [reading, setReading] = useState<any>(null);
  const { busy, run } = useSubmit();
  const byCustomer = Object.values((data.meters as any[]).reduce((acc: any, m: any) => {
    acc[m.customer_id] = acc[m.customer_id] || { id: m.customer_id, name: m.customer, amount: 0 };
    acc[m.customer_id].amount += num(m.unbilled) * num(m.tariff); return acc;
  }, {})) as any[];
  const bill = (c: any) => run(async () => {
    if (!(await confirmDialog(`Send an invoice to ${c.name} for about ${money(c.amount)} of unbilled readings? It goes to receivables straight away.`))) return;
    try { await rpc('mfg', 'res_energy_invoice', { p_customer: c.id }); toast.success(`Invoice sent to ${c.name}`); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const unbilled = byCustomer.reduce((sum, c) => sum + c.amount, 0);
  return (
    <div className="stack">
      {unbilled > 0 && <Attention title="Ready to bill" items={[{ key: 'bill', tag: 'Unbilled', text: <>{money(unbilled)} of readings across {byCustomer.filter((c) => c.amount > 0).length} customers not yet invoiced</> }]} />}
      <div style={{ display: 'flex', justifyContent: 'flex-end' }}>{data.can_post && <button type="button" className="primary" disabled={data.customers.length === 0} onClick={() => setEditing({ unit: 'kWh', multiplier: 1, opening_reading: 0, active: true })}>New meter</button>}</div>
      {data.meters.length === 0 ? <div className="card"><EmptyState icon="manufacturing" title="No meters yet" line={data.customers.length === 0 ? 'Add a customer in Sales first, then a meter for each one you sell energy to.' : 'Add a meter for each customer or offtaker you sell energy to, with the agreed price per unit. Readings then turn into invoices.'}
        action={data.can_post && data.customers.length > 0 ? { label: 'New meter', onClick: () => setEditing({ unit: 'kWh', multiplier: 1, opening_reading: 0, active: true }) } : undefined} /></div> : (
        <>
          <div className="card table-wrap">
            <table><thead><tr><th>Meter</th><th>Customer</th><th className={ms.hideSm}>Site</th><th className={`num ${ms.hideSm}`}>Price per unit</th><th className={`num ${ms.hideSm}`}>Last reading</th><th className="num">Unbilled</th><th /></tr></thead>
              <tbody>{data.meters.map((m: any) => (
                <tr key={m.id}><td><strong>{m.name}</strong>{num(m.multiplier) !== 1 && <span className="muted"> × {num(m.multiplier)}</span>}</td><td>{m.customer}</td><td className={ms.hideSm}>{m.site || '—'}</td>
                  <td className={`num ${ms.hideSm}`}>{money(m.tariff)}/{m.unit}</td>
                  <td className={`num ${ms.hideSm}`}>{m.last_reading == null ? <span className="muted">Opening {qty(m.opening_reading)}</span> : <>{qty(m.last_reading)} <span className="muted">{formatDate(m.last_read_on)}</span></>}</td>
                  <td className="num">{qty(m.unbilled)} {m.unit}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button type="button" className="link" aria-label={`Add reading for ${m.name}`} onClick={() => setReading(m)}>Add reading</button>{data.can_post && <>{' '}<button type="button" className="link" aria-label={`Edit ${m.name}`} onClick={() => setEditing(m)}>Edit</button></>}</td></tr>
              ))}</tbody></table>
          </div>
          <div className="card table-wrap"><h3 style={{ marginTop: 0 }}>Ready to bill</h3>
            <table><thead><tr><th>Customer</th><th className="num">Unbilled amount</th><th /></tr></thead>
              <tbody>{byCustomer.map((c) => <tr key={c.id}><td>{c.name}</td><td className="num">{money(c.amount)}</td>
                <td className="num">{c.amount > 0 && (data.can_post ? <button type="button" className="link" disabled={busy} aria-busy={busy || undefined} aria-label={`Send invoice to ${c.name}`} onClick={() => bill(c)}>Send invoice</button> : <span className="muted">An owner or admin bills</span>)}</td></tr>)}</tbody></table>
          </div>
        </>
      )}
      {data.readings.length > 0 && (
        <div className="card table-wrap"><h3 style={{ marginTop: 0 }}>Readings</h3>
          <table><thead><tr><th>Date</th><th>Meter</th><th className={`num ${ms.hideSm}`}>Previous</th><th className={`num ${ms.hideSm}`}>Reading</th><th className="num">Used</th><th>Billed</th></tr></thead>
            <tbody>{data.readings.map((r: any) => <tr key={r.id}><td>{formatDate(r.read_on)}</td><td>{r.meter}</td><td className={`num ${ms.hideSm}`}>{qty(r.previous)}</td><td className={`num ${ms.hideSm}`}>{qty(r.reading)}</td><td className="num">{qty(r.consumption)} {r.unit}</td>
              <td>{r.invoice_id ? <a href={`/dashboard/accounting/invoice/${r.invoice_id}`}>Invoiced</a> : <span className="muted">Not yet</span>}</td></tr>)}</tbody></table></div>
      )}
      {editing && <MeterForm row={editing} data={data} onClose={() => setEditing(null)} onSaved={reload} />}
      {reading && <ReadingForm meter={reading} onClose={() => setReading(null)} onSaved={reload} />}
    </div>
  );
}

function MeterForm({ row, data, onClose, onSaved }: { row: any; data: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['name', 'customer_id', 'site_id', 'unit', 'tariff', 'multiplier', 'opening_reading'];
  const { form, set } = useForm({ ...Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])), active: row.active !== false });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_meter_save', { p_id: row.id || null, p_data: form }); toast.success('Meter saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit meter' : 'New meter'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Meter name<input value={form.name} onChange={set('name')} required maxLength={120} placeholder="Export meter 1" /></label>
          <label>Customer or offtaker<select value={form.customer_id} onChange={set('customer_id')} required><option value="">Choose</option>{data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Site<select value={form.site_id} onChange={set('site_id')}><option value="">None</option>{data.sites.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>Unit<select value={form.unit} onChange={set('unit')}>{['kWh', 'MWh', 'm3', 'MMBtu', 'litre'].map((u) => <option key={u}>{u}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Agreed price per unit<input type="number" min="0" step="any" value={form.tariff} onChange={set('tariff')} required /></label>
          <label>Meter multiplier<input type="number" min="0.0001" step="any" value={form.multiplier} onChange={set('multiplier')} /></label>
        </div>
        <label>Opening reading<input type="number" step="any" value={form.opening_reading} onChange={set('opening_reading')} disabled={!!row.last_reading} /></label>
        <label><span><input type="checkbox" checked={form.active} onChange={set('active')} /> In use</span></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function ReadingForm({ meter, onClose, onSaved }: { meter: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ date: today(), reading: '' });
  const prev = num(meter.last_reading ?? meter.opening_reading);
  const used = form.reading === '' ? null : (Number(form.reading) - prev) * num(meter.multiplier);
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('mfg', 'res_meter_read', { p_meter: meter.id, p_date: form.date, p_reading: Number(form.reading) }); toast.success('Reading saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={`Reading: ${meter.name}`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Date<input type="date" value={form.date} max={today()} onChange={set('date')} required /></label>
          <label>Reading<input type="number" min={prev} step="any" value={form.reading} onChange={set('reading')} required /></label>
        </div>
        <p className="muted" style={{ margin: 0 }}>Last reading {qty(prev)}.{used !== null && used >= 0 && ` That is ${qty(used)} ${meter.unit}, about ${money(used * num(meter.tariff))}.`}</p>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}
