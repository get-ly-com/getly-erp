import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import SchedulerNav from '@/components/SchedulerNav';
import { amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, MethodSelect, Tabs } from '@/components/SectorKit';
import { formatDate } from '@/lib/api';
import { csvRecords } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Funeral home: pre-need (prepaid) plans, the vehicle and venue calendar, and the cemetery / crematorium plot register.
export default function FuneralPlanning() {
  return <AppShell><PlanningApp /></AppShell>;
}

type Tab = 'plans' | 'calendar' | 'plots';
const iso = (v?: string) => (v ? new Date(v).toISOString() : '');

function PlanningApp() {
  const [tab, setTab] = useState<Tab>('plans');
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head"><div><h1>Funeral planning</h1><p className="muted"><Link href="/dashboard/scheduler/funeral">Back to cases</Link></p></div></div>
      <Tabs panelId="funeral-planning-panel" label="Funeral planning" value={tab} onChange={setTab} tabs={[['plans', 'Pre-need plans'], ['calendar', 'Vehicles and venues'], ['plots', 'Plot register']]} />
      <div role="tabpanel" id="funeral-planning-panel" aria-labelledby={`funeral-planning-panel-tab-${tab}`}>
        {tab === 'plans' && <Plans />}
        {tab === 'calendar' && <Calendar />}
        {tab === 'plots' && <Plots />}
      </div>
    </div>
  );
}

function useLoad<T>(fn: () => Promise<T>) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => fn().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), [fn]);
  useEffect(() => { load(); }, [load]);
  return { data, error, load };
}

function Plans() {
  const fetcher = useCallback(() => rpc<any>('scheduler', 'fn_plans'), []);
  const { data, error, load } = useLoad(fetcher);
  const [form, setForm] = useState<Record<string, string> | null>(null);
  const [pay, setPay] = useState<Record<string, { amount: string; method: string }>>({});
  const [use, setUse] = useState<any>(null);
  const [show, setShow] = useState<'all' | 'active' | 'behind' | 'done'>('all');
  const { busy, run } = useSubmit();
  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string, after?: () => void) => run(async () => {
    try { const r = await task(); toast.success(done(r)); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const plans: any[] = data?.plans || [];
  const isBehind = (p: any) => p.status === 'active' && Number(p.paid) < Number(p.due_by_now);
  const behindList = plans.filter(isBehind);
  const activeCount = plans.filter((p) => p.status === 'active').length;
  const shownPlans = plans.filter((p) => show === 'all' || (show === 'active' ? p.status === 'active' : show === 'behind' ? isBehind(p) : p.status !== 'active'));
  const heldTotal = plans.filter((p) => p.status === 'active').reduce((sum, p) => sum + Number(p.held ?? p.paid ?? 0), 0);
  return (
    <LoadState error={error} data={data} reload={load} what="Plans">
      {data && (
        <>
          {behindList.length > 0 && (
            <section className={s.attention} aria-labelledby="plan-attention">
              <h2 id="plan-attention"><Icon name="warn" size={16} />Needs attention</h2>
              <p>{behindList.length === 1 ? '1 plan is' : `${behindList.length} plans are`} behind on payments, {amount(behindList.reduce((sum, p) => sum + Number(p.due_by_now) - Number(p.paid), 0), data.currency)} in total.{' '}
                <button type="button" className="link" onClick={() => setShow('behind')}>Show them</button></p>
            </section>
          )}
          <div className="stats">
            <Stat label="Active plans" value={<span className={s.num}>{activeCount}</span>} />
            <Stat label="Behind on payments" value={<span className={s.num}>{behindList.length}</span>} tone={behindList.length ? 'warn' : 'good'} />
            <Stat label="Held for families" value={<span className={s.num}>{amount(heldTotal, data.currency)}</span>} note="not income until the funeral" />
          </div>
          <section className="card stack">
            <p className="muted small">A pre-need plan fixes the price of a funeral now. Payments are held for the family (not counted as income) until the funeral, when they pay the invoice. If a plan is cancelled you choose how much to refund; anything kept becomes income.</p>
            {!form && <div className="actions"><button className="primary" onClick={() => setForm({ instalments: '1', package_id: data.packages[0]?.id || '', price: data.packages[0]?.total ? String(data.packages[0].total) : '' })}>Sell a plan</button></div>}
            {form && (
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_plan_open', { p_data: form }), () => 'Plan opened. Take the first payment below.', 'Could not open the plan', () => setForm(null)); }}>
                <label>Bought by<input required value={form.holder_name || ''} onChange={(e) => setForm({ ...form, holder_name: e.target.value })} /></label>
                <label>Phone<input value={form.phone || ''} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
                <label>Email<input type="email" value={form.email || ''} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
                <label>For (if someone else)<input value={form.beneficiary_name || ''} onChange={(e) => setForm({ ...form, beneficiary_name: e.target.value })} /></label>
                <label>Package<select value={form.package_id} onChange={(e) => { const p = data.packages.find((x: any) => x.id === e.target.value); setForm({ ...form, package_id: e.target.value, price: p ? String(p.total) : form.price }); }}><option value="">No package</option>{data.packages.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
                <label>Fixed price<input type="number" min="0.01" step="0.01" required value={form.price || ''} onChange={(e) => setForm({ ...form, price: e.target.value })} /></label>
                <label>Monthly instalments<input type="number" min="1" max="120" value={form.instalments} onChange={(e) => setForm({ ...form, instalments: e.target.value })} /></label>
                <label>Wishes and notes<input value={form.description || ''} onChange={(e) => setForm({ ...form, description: e.target.value })} placeholder="Burial, hymns, flowers…" /></label>
                <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Opening…' : 'Open the plan'}</button><button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button></div>
              </form>
            )}
          </section>
          <section className="card">
            {plans.length > 0 && (
              <div className={`${s.searchRow} ${s.phoneTargets}`}>
                <Segmented label="Show plans" value={show} onChange={setShow} options={[
                  { value: 'all', label: `All (${plans.length})` }, { value: 'active', label: `Active (${activeCount})` },
                  { value: 'behind', label: `Behind (${behindList.length})` }, { value: 'done', label: `Used or cancelled (${plans.length - activeCount})` }
                ]} />
                {show !== 'all' && <button type="button" className="link" onClick={() => setShow('all')}>Clear filters</button>}
              </div>
            )}
            <p className="sr-only" role="status" aria-live="polite">{shownPlans.length} plans shown</p>
            {plans.length === 0 ? <EmptyState compact icon="inbox" title="No plans yet" line="Sell a pre-need plan to fix the price of a funeral now." /> : shownPlans.length === 0 ? (
              <EmptyState compact icon="search" title="No plans in this view" action={{ label: 'Clear filters', onClick: () => setShow('all') }} />
            ) : (
              <div className="table-wrap"><table>
                <thead><tr><th>Plan</th><th className={s.hidePhone}>For</th><th className={`num ${s.hidePhone}`}>Price</th><th className="num">Paid</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{shownPlans.map((p: any) => {
                  const behind = p.status === 'active' && Number(p.paid) < Number(p.due_by_now);
                  const pf = pay[p.id] || { amount: String(p.instalment), method: 'cash' };
                  return (
                    <tr key={p.id}>
                      <td>#{p.number}<div className="muted small">{p.holder_name}{p.phone ? `, ${p.phone}` : ''}</div></td>
                      <td className={`wrap ${s.hidePhone}`}>{p.beneficiary_name}<div className="muted small">{p.package || ''}</div></td>
                      <td className={`num ${s.hidePhone}`}>{amount(p.price, data.currency)}<div className="muted small">{p.instalments > 1 ? `${p.instalments} × ${amount(p.instalment, data.currency)}` : 'one payment'}</div></td>
                      <td className="num">{amount(p.paid, data.currency)}{behind && <div><span className="badge overdue">Behind: {amount(Number(p.due_by_now) - Number(p.paid), data.currency)}</span></div>}</td>
                      <td>{p.status === 'used' ? <>Used, case #{p.case_number}</> : p.status === 'cancelled' ? 'Cancelled' : <span className="badge active">Active</span>}</td>
                      <td>{p.status === 'active' && (
                        <div className="stack">
                          {Number(p.paid) < Number(p.price) && <div className="row-actions">
                            <input aria-label={`Payment amount for plan ${p.number}`} type="number" min="0.01" step="0.01" value={pf.amount} onChange={(e) => setPay({ ...pay, [p.id]: { ...pf, amount: e.target.value } })} style={{ width: 100 }} />
                            <MethodSelect label="" value={pf.method} onChange={(v) => setPay({ ...pay, [p.id]: { ...pf, method: v } })} />
                            <button className="small" disabled={busy} onClick={() => act(() => rpc('scheduler', 'fn_plan_pay', { p_plan: p.id, p_amount: Number(pf.amount), p_method: pf.method }), () => 'Payment recorded', 'Could not record the payment')}>Take payment</button>
                          </div>}
                          <div className="row-actions">
                            <button className="small" disabled={busy} onClick={() => setUse({ plan: p, deceased_name: p.beneficiary_name, date_of_death: '' })}>Open the funeral case</button>
                            {data.can_manage && <button className="ghost small" disabled={busy} onClick={() => {
                              const r = window.prompt(`Cancel plan #${p.number}. ${amount(p.held, data.currency)} is held. How much do you refund?`, String(p.held));
                              if (r === null) return;
                              act(() => rpc('scheduler', 'fn_plan_cancel', { p_plan: p.id, p_refund: Number(r || 0), p_method: 'bank', p_confirm: true }), (x) => `Cancelled. Refunded ${amount(x.refunded, data.currency)}, kept ${amount(x.kept, data.currency)}.`, 'Could not cancel');
                            }}>Cancel plan</button>}
                          </div>
                        </div>
                      )}</td>
                    </tr>
                  );
                })}</tbody>
              </table></div>
            )}
          </section>
          {use && (
            <section className="card stack">
              <h2>Open the funeral case for plan #{use.plan.number}</h2>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_plan_use', { p_plan: use.plan.id, p_data: { deceased_name: use.deceased_name, date_of_death: use.date_of_death } }), (c) => `Case #${c.number} opened with the plan's package at the fixed price`, 'Could not open the case', () => setUse(null)); }}>
                <label>Name of the deceased<input required value={use.deceased_name} onChange={(e) => setUse({ ...use, deceased_name: e.target.value })} /></label>
                <label>Date of death<input type="date" value={use.date_of_death} onChange={(e) => setUse({ ...use, date_of_death: e.target.value })} /></label>
                <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Opening…' : 'Open case'}</button><button type="button" className="ghost" onClick={() => setUse(null)}>Cancel</button></div>
              </form>
            </section>
          )}
        </>
      )}
    </LoadState>
  );
}

function Calendar() {
  const [from, setFrom] = useState(new Date().toISOString().slice(0, 10));
  const fetcher = useCallback(() => rpc<any>('scheduler', 'fn_calendar', { p_from: from, p_to: null }), [from]);
  const { data, error, load } = useLoad(fetcher);
  const [f, setF] = useState<Record<string, string>>({});
  const [res, setRes] = useState({ name: '', kind: 'vehicle' });
  const { busy, run } = useSubmit();
  const act = (task: () => Promise<any>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const days = Array.from({ length: 7 }, (_, i) => { const d = new Date(`${from}T00:00:00`); d.setDate(d.getDate() + i); return d; });
  return (
    <LoadState error={error} data={data} reload={load} what="The calendar">
      {data && (
        <>
          <section className="card stack">
            <div className="form-grid"><label>Week from<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label></div>
            <p className="sr-only" role="status" aria-live="polite">{data.bookings.length} bookings this week</p>
            {data.resources.length === 0 ? <EmptyState compact icon="scheduler" title="No vehicles or venues yet" line={data.can_manage ? 'Add your hearses, cars, chapels and halls below.' : 'An owner or admin adds hearses, cars, chapels and halls.'} /> : (
              <>
              <ol className={`${s.phoneOnly} ${s.dayList}`} aria-label="Bookings by day">
                {days.map((d) => {
                  const start = d.getTime(); const end = start + 86400000;
                  const here = data.bookings.filter((b: any) => new Date(b.starts_at).getTime() < end && new Date(b.ends_at).getTime() > start);
                  return (
                    <li key={start}>
                      <h3 className="small">{d.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'short' })}</h3>
                      {here.length === 0 ? <p className="muted small">Nothing booked</p> : <ul>{here.map((b: any) => {
                        const r = data.resources.find((x: any) => x.id === b.resource_id);
                        return <li key={b.id}><strong>{new Date(b.starts_at).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</strong> {b.title} <span className="muted">· {r?.name || '—'}</span>
                          <button className="ghost small" aria-label={`Remove ${b.title}`} disabled={busy} onClick={async () => (await confirmDialog('Remove this booking?')) && act(() => rpc('scheduler', 'fn_booking_remove', { p_id: b.id }), 'Booking removed', 'Could not remove')}>Remove</button></li>;
                      })}</ul>}
                    </li>
                  );
                })}
              </ol>
              <div className={`table-wrap ${s.hidePhone}`}><table>
                <thead><tr><th>Vehicle or venue</th>{days.map((d) => <th key={d.toISOString()}>{d.toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' })}</th>)}</tr></thead>
                <tbody>{data.resources.filter((r: any) => r.active).map((r: any) => (
                  <tr key={r.id}><td>{r.name}<div className="muted small">{r.kind}</div></td>
                    {days.map((d) => {
                      const start = d.getTime(); const end = start + 86400000;
                      const here = data.bookings.filter((b: any) => b.resource_id === r.id && new Date(b.starts_at).getTime() < end && new Date(b.ends_at).getTime() > start);
                      return <td key={start} className="wrap">{here.map((b: any) => (
                        <div key={b.id} className="small"><strong>{new Date(b.starts_at).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</strong> {b.title}
                          <button className="ghost small" aria-label={`Remove ${b.title}`} disabled={busy} onClick={async () => (await confirmDialog('Remove this booking?')) && act(() => rpc('scheduler', 'fn_booking_remove', { p_id: b.id }), 'Booking removed', 'Could not remove')}>×</button></div>
                      ))}</td>;
                    })}
                  </tr>
                ))}</tbody>
              </table></div>
              </>
            )}
          </section>
          {data.resources.length > 0 && (
            <section className="card stack">
              <h2>Book</h2>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_booking_save', { p_data: { ...f, starts_at: iso(f.starts_at), ends_at: iso(f.ends_at) } }), 'Booked', 'Could not book', () => setF({})); }}>
                <label>Vehicle or venue<select required value={f.resource_id || ''} onChange={(e) => setF({ ...f, resource_id: e.target.value })}><option value="">Choose</option>{data.resources.filter((r: any) => r.active).map((r: any) => <option key={r.id} value={r.id}>{r.name}</option>)}</select></label>
                <label>Case<select value={f.case_id || ''} onChange={(e) => setF({ ...f, case_id: e.target.value })}><option value="">No case</option>{data.cases.map((c: any) => <option key={c.id} value={c.id}>#{c.number} {c.deceased_name}</option>)}</select></label>
                <label>What for<input value={f.title || ''} onChange={(e) => setF({ ...f, title: e.target.value })} placeholder="Service, collection, viewing…" /></label>
                <label>From<input type="datetime-local" required value={f.starts_at || ''} onChange={(e) => setF({ ...f, starts_at: e.target.value })} /></label>
                <label>To<input type="datetime-local" required value={f.ends_at || ''} onChange={(e) => setF({ ...f, ends_at: e.target.value })} /></label>
                <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Booking…' : 'Book'}</button></div>
              </form>
            </section>
          )}
          {data.can_manage && (
            <section className="card stack">
              <h2>Vehicles and venues</h2>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_resource_save', { p_id: null, p_name: res.name, p_kind: res.kind, p_active: true }), 'Added', 'Could not add', () => setRes({ name: '', kind: 'vehicle' })); }}>
                <label>Name<input required value={res.name} onChange={(e) => setRes({ ...res, name: e.target.value })} placeholder="Hearse 1" /></label>
                <label>Kind<select value={res.kind} onChange={(e) => setRes({ ...res, kind: e.target.value })}><option value="vehicle">Vehicle</option><option value="venue">Venue</option><option value="room">Room</option><option value="other">Other</option></select></label>
                <div className="actions"><button disabled={busy}>Add</button></div>
              </form>
            </section>
          )}
        </>
      )}
    </LoadState>
  );
}

function Plots() {
  const [search, setSearch] = useState('');
  const [q, setQ] = useState('');
  const fetcher = useCallback(() => rpc<any>('scheduler', 'fn_plots', { p_search: q || null }), [q]);
  const { data, error, load } = useLoad(fetcher);
  const [f, setF] = useState<Record<string, string>>({ kind: 'grave', capacity: '1' });
  const [open, setOpen] = useState<any>(null);
  const [status, setStatus] = useState<'all' | 'available' | 'reserved' | 'occupied'>('all');
  const { busy, run } = useSubmit();
  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string, after?: () => void) => run(async () => {
    try { const r = await task(); toast.success(done(r)); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const importFile = (file: File) => act(async () => rpc('scheduler', 'fn_plots_import', { p_rows: csvRecords(await file.text()) }), (r) => `${r.added} plots added${r.skipped ? `, ${r.skipped} skipped (missing details or already in the register)` : ''}`, 'Could not import');
  return (
    <LoadState error={error} data={data} reload={load} what="The plot register">
      {data && (
        <>
          <section className="card stack">
            <form className={`${s.searchRow} ${s.phoneTargets}`} role="search" onSubmit={(e) => { e.preventDefault(); setQ(search); }}>
              <input type="search" aria-label="Find a plot, holder or person buried" placeholder="Find a plot, holder or person buried" value={search} onChange={(e) => setSearch(e.target.value)} />
              <button>Search</button>
              <Segmented label="Plot status" value={status} onChange={setStatus} options={[
                { value: 'all', label: 'All' },
                ...(['available', 'reserved', 'occupied'] as const).map((k) => ({ value: k, label: `${k[0].toUpperCase()}${k.slice(1)} (${(data.counts || {})[k] || 0})` }))
              ]} />
              {(q || status !== 'all') && <button type="button" className="link" onClick={() => { setSearch(''); setQ(''); setStatus('all'); }}>Clear filters</button>}
            </form>
            <p className="muted small">{['available', 'reserved', 'occupied', 'closed'].map((k) => `${(data.counts || {})[k] || 0} ${k}`).join(' · ')}</p>
            {Number((data.counts || {}).available || 0) === 0 && data.plots.length > 0 && <p className={`${s.attention} ${s.danger}`} role="note"><strong>No plots available.</strong> Add plots below before the next burial is agreed.</p>}
            <p className="sr-only" role="status" aria-live="polite">{data.plots.filter((p: any) => status === 'all' || p.status === status).length} plots shown</p>
            {data.plots.filter((p: any) => status === 'all' || p.status === status).length === 0 ? (
              <EmptyState compact icon="search" title={q || status !== 'all' ? 'No plots match' : 'No plots yet'}
                action={q || status !== 'all' ? { label: 'Clear filters', onClick: () => { setSearch(''); setQ(''); setStatus('all'); } } : undefined} />
            ) : (
              <div className="table-wrap"><table>
                <thead><tr><th>Plot</th><th className={s.hidePhone}>Kind</th><th className={`num ${s.hidePhone}`}>Price</th><th>Status</th><th>Holder</th><th className={s.hidePhone}>Buried or placed here</th></tr></thead>
                <tbody>{data.plots.filter((p: any) => status === 'all' || p.status === status).map((p: any) => (
                  <tr key={p.id} onClick={() => setOpen({ plot: p, holder: '', phone: '', case_id: '', name: '', interred_on: '' })} style={{ cursor: 'pointer' }}>
                    <td><button type="button" className="link" onClick={(e) => { e.stopPropagation(); setOpen({ plot: p, holder: '', phone: '', case_id: '', name: '', interred_on: '' }); }}>{[p.site, p.section, p.row_label, p.plot_no].filter(Boolean).join(' / ')}</button></td><td className={s.hidePhone}>{p.kind}{p.capacity > 1 ? ` (${p.capacity} places)` : ''}</td>
                    <td className={`num ${s.hidePhone}`}>{amount(p.price, data.currency)}</td><td><span className={`badge ${p.status === 'available' ? 'active' : p.status === 'reserved' ? 'pending' : 'closed'}`}>{p.status}</span></td>
                    <td className="wrap">{p.holder_name || ''}{p.case_number && <div className="muted small">case #{p.case_number}</div>}</td>
                    <td className={`wrap ${s.hidePhone}`}>{p.interments.map((i: any) => `${i.name} (${formatDate(i.interred_on)})`).join(', ')}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
          </section>
          {open && (
            <section className="card stack">
              <h2>{[open.plot.site, open.plot.section, open.plot.row_label, open.plot.plot_no].filter(Boolean).join(' / ')}</h2>
              {open.plot.status === 'available' && (
                <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_plot_reserve', { p_plot: open.plot.id, p_holder: open.holder, p_phone: open.phone, p_case: open.case_id || null, p_release: false }), (r) => (r.charged ? 'Reserved and added to the case bill' : 'Reserved'), 'Could not reserve', () => setOpen(null)); }}>
                  <label>For case<select value={open.case_id} onChange={(e) => setOpen({ ...open, case_id: e.target.value })}><option value="">No case</option>{data.cases.map((c: any) => <option key={c.id} value={c.id}>#{c.number} {c.deceased_name}</option>)}</select></label>
                  <label>Holder<input value={open.holder} onChange={(e) => setOpen({ ...open, holder: e.target.value })} placeholder="Defaults to the family contact" /></label>
                  <label>Phone<input value={open.phone} onChange={(e) => setOpen({ ...open, phone: e.target.value })} /></label>
                  <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Reserving…' : 'Reserve'}</button></div>
                </form>
              )}
              {open.plot.status === 'reserved' && (
                <div className="actions"><button className="ghost" disabled={busy} onClick={async () => (await confirmDialog('Release this reservation?')) && act(() => rpc('scheduler', 'fn_plot_reserve', { p_plot: open.plot.id, p_holder: null, p_phone: null, p_case: null, p_release: true }), () => 'Released', 'Could not release', () => setOpen(null))}>Release the reservation</button></div>
              )}
              {['available', 'reserved'].includes(open.plot.status) && (
                <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_interment_add', { p_plot: open.plot.id, p_data: { case_id: open.case_id, name: open.name, interred_on: open.interred_on } }), (r) => `Recorded (${r.interments} of ${r.capacity} places used)`, 'Could not record', () => setOpen(null)); }}>
                  <label>Burial or placing of ashes: case<select value={open.case_id} onChange={(e) => setOpen({ ...open, case_id: e.target.value })}><option value="">No case</option>{data.cases.map((c: any) => <option key={c.id} value={c.id}>#{c.number} {c.deceased_name}</option>)}</select></label>
                  <label>Name<input value={open.name} onChange={(e) => setOpen({ ...open, name: e.target.value })} placeholder="Defaults to the case" /></label>
                  <label>Date<input type="date" value={open.interred_on} onChange={(e) => setOpen({ ...open, interred_on: e.target.value })} /></label>
                  <div className="actions"><button disabled={busy}>Record</button></div>
                </form>
              )}
              <div className="actions"><button className="ghost" onClick={() => setOpen(null)}>Close</button></div>
            </section>
          )}
          {data.can_manage && (
            <section className="card stack">
              <h2>Add plots</h2>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('scheduler', 'fn_plot_save', { p_data: f }), () => 'Plot added', 'Could not add', () => setF({ ...f, plot_no: '' })); }}>
                <label>Cemetery or crematorium<input required value={f.site || ''} onChange={(e) => setF({ ...f, site: e.target.value })} /></label>
                <label>Section<input value={f.section || ''} onChange={(e) => setF({ ...f, section: e.target.value })} /></label>
                <label>Row<input value={f.row_label || ''} onChange={(e) => setF({ ...f, row_label: e.target.value })} /></label>
                <label>Plot number<input required value={f.plot_no || ''} onChange={(e) => setF({ ...f, plot_no: e.target.value })} /></label>
                <label>Kind<select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}><option value="grave">Grave</option><option value="vault">Vault</option><option value="niche">Niche</option><option value="cremation">Cremation plot</option></select></label>
                <label>Places<input type="number" min="1" max="20" value={f.capacity} onChange={(e) => setF({ ...f, capacity: e.target.value })} /></label>
                <label>Price<input type="number" min="0" step="0.01" value={f.price || ''} onChange={(e) => setF({ ...f, price: e.target.value })} /></label>
                <div className="actions"><button disabled={busy}>Add</button></div>
              </form>
              <label className="button ghost">Import a CSV (site, section, row_label, plot_no, kind, capacity, price)<input type="file" accept=".csv,text/csv" hidden onChange={(e) => e.target.files?.[0] && importFile(e.target.files[0])} /></label>
            </section>
          )}
        </>
      )}
    </LoadState>
  );
}
