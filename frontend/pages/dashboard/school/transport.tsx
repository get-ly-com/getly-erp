import { useEffect, useMemo, useState } from 'react';
import { CompareBars } from '@/components/ui/DataViz';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { BusTexts, BusTracking } from '@/components/SchoolExtra';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// School transport: routes with their stops, which students ride each route, and the monthly transport fee invoices.
export default function Transport() {
  return <AppShell><TransportApp /></AppShell>;
}

type Stop = { id: string; name: string; pickup_time: string | null; drop_time: string | null; position: number; monthly_fee: number | null; students: number };
type Rider = { contact_id: string; name: string; stop_id: string | null; stop: string | null; fee: number; has_fee_account: boolean };
type Route = { id: string; name: string; vehicle: string | null; driver: string | null; driver_phone: string | null; capacity: number | null; monthly_fee: number; is_active: boolean; stops: Stop[]; students: Rider[] };
type Data = { can_admin: boolean; currency: string; routes: Route[]; students: { contact_id: string; name: string; class: string }[]; bills: { month: string; count: number; total: number }[] };

const thisMonth = () => new Date().toISOString().slice(0, 7);
const monthLabel = (v: string) => new Date(`${v.slice(0, 7)}-01T12:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
const n = (v: number) => Number(v || 0).toLocaleString();

function TransportApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [routeForm, setRouteForm] = useState<Record<string, any> | null>(null);
  const [stopForm, setStopForm] = useState<Record<string, any> | null>(null);
  const [assign, setAssign] = useState<{ route: Route; contact: string; stop: string } | null>(null);
  const [billMonth, setBillMonth] = useState(thisMonth());
  const [confirmBill, setConfirmBill] = useState(false);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_transport').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const save = (fn: string, params: Record<string, unknown>, done: string, after: () => void) => run(async () => {
    try { await rpc('learning', fn, params); toast.success(done); after(); await load(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const bill = () => run(async () => {
    try {
      const r = await rpc<{ invoices: number; total: number; already_billed: number; no_fee: number; no_fee_account: string[] }>('learning', 'school_transport_bill', { p_month: `${billMonth}-01`, p_confirm: true });
      const parts = [`${r.invoices} ${r.invoices === 1 ? 'invoice' : 'invoices'} for ${money(r.total, data?.currency)}`];
      if (r.already_billed) parts.push(`${r.already_billed} already billed for this month`);
      if (r.no_fee) parts.push(`${r.no_fee} with no fee`);
      if (r.no_fee_account.length) parts.push(`no fee account yet for ${r.no_fee_account.join(', ')} (set it on the class page)`);
      (r.no_fee_account.length ? toast.info : toast.success)('Transport bills done', { detail: parts.join('. ') + '.' });
      setConfirmBill(false);
      await load();
    } catch (err: any) { toast.error('Could not bill transport', { detail: err.message }); }
  });

  const riders = data ? data.routes.reduce((sum, r) => sum + r.students.length, 0) : 0;
  const [query, setQuery] = useState('');
  const routes = useMemo(() => {
    const q = query.trim().toLowerCase();
    const all = data?.routes || [];
    return q ? all.filter((r) => [r.name, r.vehicle, r.driver, ...r.stops.map((s) => s.name), ...r.students.map((s) => s.name)].some((v) => (v || '').toLowerCase().includes(q))) : all;
  }, [data, query]);
  const takeOff = async (s: Rider, route: Route) => {
    if (!(await confirmDialog(`Take ${s.name} off ${route.name}? They stop getting a transport bill from next month.`, { confirmLabel: 'Take off transport' }))) return;
    save('school_assign_transport', { p_contact: s.contact_id, p_route: null, p_stop: null }, `${s.name} taken off transport`, () => {});
  };
  const onRoute = new Map((data?.routes || []).flatMap((r) => r.students.map((s) => [s.contact_id, r.name] as const)));

  return (
    <div className="stack">
      <SchoolNav />
      <BusTracking />
      <BusTexts />
      <div className="page-head">
        <div>
          <h1>Transport</h1>
          <p className="muted">Bus and van routes, their stops and pickup times, who rides each one, and the monthly transport fee.</p>
        </div>
        {data?.can_admin && (
          <div className="row-actions">
            <button onClick={() => setConfirmBill(true)}>Bill transport for a month</button>
            <button className="primary" onClick={() => setRouteForm({ name: '', monthly_fee: '', capacity: '' })}>Add a route</button>
          </div>
        )}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <div role="status" aria-label="Loading transport"><SkeletonTable rows={5} columns={4} /></div>) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Routes running</div><div className="stat-value">{n(data.routes.filter((r) => r.is_active).length)}</div></div>
            <div className="card"><div className="stat-label">Students on transport</div><div className="stat-value">{n(riders)}</div></div>
            <div className="card"><div className="stat-label">Billed last month run</div><div className="stat-value">{data.bills[0] ? money(data.bills[0].total, data.currency) : '—'}</div>{data.bills[0] && <div className="muted small">{n(data.bills[0].count)} students, {monthLabel(data.bills[0].month)}</div>}</div>
          </div>
          {data.routes.length === 0 ? (
            <div className="card"><EmptyState icon="field" title="No routes yet" line="Add a route with its vehicle, driver, seats and monthly fee, then its stops."
              action={data.can_admin ? { label: 'Add a route', onClick: () => setRouteForm({ name: '', monthly_fee: '', capacity: '' }) } : undefined} /></div>
          ) : (
          <>
          {data.routes.length > 1 && <label className="muted small">Find a route, stop or student<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Route, driver, stop or student" /></label>}
          {routes.length === 0 && <div className="card"><EmptyState compact icon="search" title="Nothing matches" line={`No route, stop or student matches “${query}”.`} action={{ label: 'Clear search', onClick: () => setQuery('') }} /></div>}
          {routes.map((r) => (
            <section key={r.id} className="card stack">
              <div className="page-head">
                <div>
                  <h2>{r.name} {!r.is_active && <span className="badge inactive">Not running</span>}{r.capacity && r.students.length >= r.capacity ? <span className="badge overdue">Full</span> : r.capacity && r.students.length >= r.capacity * 0.9 ? <span className="badge pending">Nearly full</span> : null}</h2>
                  <p className="muted small">{[r.vehicle, r.driver && `Driver ${r.driver}${r.driver_phone ? ` (${r.driver_phone})` : ''}`, `${n(r.students.length)}${r.capacity ? ` of ${n(r.capacity)}` : ''} seats taken`, `${money(r.monthly_fee, data.currency)} a month`].filter(Boolean).join(' · ')}</p>
                </div>
                <div className="row-actions">
                  {r.is_active && <button aria-label={`Add a student to ${r.name}`} disabled={!!r.capacity && r.students.length >= r.capacity} title={r.capacity && r.students.length >= r.capacity ? 'Every seat is taken' : undefined} onClick={() => setAssign({ route: r, contact: '', stop: r.stops[0]?.id || '' })}>Add a student</button>}
                  {data.can_admin && <button className="ghost" aria-label={`Add a stop to ${r.name}`} onClick={() => setStopForm({ route_id: r.id, name: '', pickup_time: '', drop_time: '', monthly_fee: '' })}>Add a stop</button>}
                  {data.can_admin && <button className="ghost" aria-label={`Edit route ${r.name}`} onClick={() => setRouteForm({ ...r, monthly_fee: String(r.monthly_fee), capacity: r.capacity ? String(r.capacity) : '' })}>Edit route</button>}
                </div>
              </div>
              {r.capacity ? <CompareBars rows={[{ label: 'Seats taken', pct: (r.students.length / r.capacity) * 100, tone: r.students.length >= r.capacity ? 'danger' : r.students.length >= r.capacity * 0.9 ? 'warn' : 'accent' }]} note={`${n(r.students.length)} of ${n(r.capacity)} seats`} /> : null}
              <div className="form-grid">
                <div>
                  <h3>Stops</h3>
                  {r.stops.length === 0 ? <p className="muted small">No stops yet.</p> : (
                    <ol>
                      {r.stops.map((s) => (
                        <li key={s.id}>
                          <strong>{s.name}</strong> <span className="muted small">{[s.pickup_time && `pickup ${s.pickup_time}`, s.drop_time && `drop ${s.drop_time}`, s.monthly_fee !== null && `${money(s.monthly_fee, data.currency)} a month`, `${n(s.students)} riding`].filter(Boolean).join(' · ')}</span>
                          {data.can_admin && <button className="ghost small" aria-label={`Edit stop ${s.name}`} onClick={() => setStopForm({ ...s, route_id: r.id, monthly_fee: s.monthly_fee === null ? '' : String(s.monthly_fee) })}>Edit</button>}
                        </li>
                      ))}
                    </ol>
                  )}
                </div>
                <div>
                  <h3>Students</h3>
                  {r.students.length === 0 ? <p className="muted small">Nobody on this route yet.</p> : (
                    <div className="table-wrap">
                      <table>
                        <tbody>
                          {r.students.map((s) => (
                            <tr key={s.contact_id}>
                              <td>{s.name}{!s.has_fee_account && <div className="muted small">No fee account yet</div>}</td>
                              <td className="muted">{s.stop || 'Any stop'}</td>
                              <td>{money(s.fee, data.currency)}</td>
                              <td><button className="ghost small" disabled={busy} aria-label={`Take ${s.name} off ${r.name}`} onClick={() => takeOff(s, r)}>Remove</button></td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                </div>
              </div>
            </section>
          ))}
          </>
          )}
        </>
      )}

      {routeForm && (
        <Modal title={routeForm.id ? 'Edit route' : 'Add a route'} onClose={() => setRouteForm(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); save('school_save_route', { p_data: { ...routeForm, stops: undefined, students: undefined } }, 'Route saved', () => setRouteForm(null)); }}>
            <div className="form-grid">
              <label>Name<input required value={routeForm.name || ''} onChange={(e) => setRouteForm({ ...routeForm, name: e.target.value })} placeholder="Route 1, North" /></label>
              <label>Vehicle<input value={routeForm.vehicle || ''} onChange={(e) => setRouteForm({ ...routeForm, vehicle: e.target.value })} placeholder="Bus LEB-1234" /></label>
              <label>Driver<input value={routeForm.driver || ''} onChange={(e) => setRouteForm({ ...routeForm, driver: e.target.value })} /></label>
              <label>Driver’s phone<input value={routeForm.driver_phone || ''} onChange={(e) => setRouteForm({ ...routeForm, driver_phone: e.target.value })} /></label>
              <label>Seats<input type="number" inputMode="numeric" min="1" value={routeForm.capacity || ''} onChange={(e) => setRouteForm({ ...routeForm, capacity: e.target.value })} /></label>
              <label>Monthly fee<input type="number" inputMode="decimal" min="0" step="0.01" value={routeForm.monthly_fee || ''} onChange={(e) => setRouteForm({ ...routeForm, monthly_fee: e.target.value })} /></label>
              {routeForm.id && <label className="checkbox"><input type="checkbox" checked={routeForm.is_active !== false} onChange={(e) => setRouteForm({ ...routeForm, is_active: e.target.checked })} />Route is running</label>}
            </div>
            <div className="actions"><button className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={() => setRouteForm(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {stopForm && (
        <Modal title={stopForm.id ? 'Edit stop' : 'Add a stop'} onClose={() => setStopForm(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); save('school_save_stop', { p_data: { ...stopForm, students: undefined } }, 'Stop saved', () => setStopForm(null)); }}>
            <div className="form-grid">
              <label>Name<input required value={stopForm.name || ''} onChange={(e) => setStopForm({ ...stopForm, name: e.target.value })} /></label>
              <label>Pickup<input type="time" value={stopForm.pickup_time || ''} onChange={(e) => setStopForm({ ...stopForm, pickup_time: e.target.value })} /></label>
              <label>Drop-off<input type="time" value={stopForm.drop_time || ''} onChange={(e) => setStopForm({ ...stopForm, drop_time: e.target.value })} /></label>
              <label>Fee for this stop<input type="number" inputMode="decimal" min="0" step="0.01" value={stopForm.monthly_fee || ''} onChange={(e) => setStopForm({ ...stopForm, monthly_fee: e.target.value })} placeholder="Route fee" /></label>
            </div>
            <div className="actions"><button className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={() => setStopForm(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {assign && data && (
        <Modal title={`Add a student to ${assign.route.name}`} onClose={() => setAssign(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); save('school_assign_transport', { p_contact: assign.contact, p_route: assign.route.id, p_stop: assign.stop || null }, 'Student added to the route', () => setAssign(null)); }}>
            <label>Student
              <select required value={assign.contact} onChange={(e) => setAssign({ ...assign, contact: e.target.value })}>
                <option value="">Choose a student</option>
                {data.students.map((s) => <option key={s.contact_id} value={s.contact_id}>{s.name} ({s.class}){onRoute.get(s.contact_id) ? `, now on ${onRoute.get(s.contact_id)}` : ''}</option>)}
              </select>
            </label>
            <label>Stop<select value={assign.stop} onChange={(e) => setAssign({ ...assign, stop: e.target.value })}><option value="">Any stop</option>{assign.route.stops.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
            <p className="muted small">A student rides one route. Adding them here moves them off any other route.</p>
            <div className="actions"><button className="primary" disabled={busy || !assign.contact}>Add</button><button type="button" className="ghost" onClick={() => setAssign(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {confirmBill && data && (
        <Modal title="Bill transport for a month" onClose={() => setConfirmBill(false)}>
          <div className="stack">
            <label>Month<input type="month" value={billMonth} onChange={(e) => setBillMonth(e.target.value)} /></label>
            <p>This issues one invoice per student on a running route, at their stop’s fee (or the route’s fee; a student who joined during the month pays only for the days from their start date), to the fee account set on the class page. Invoices go straight into the books. Students already billed for this month are skipped, so it is safe to run again.</p>
            <div className="actions">
              <button className="primary" disabled={busy || !billMonth} onClick={bill}>{busy ? 'Billing…' : 'Yes, issue the invoices'}</button>
              <button className="ghost" onClick={() => setConfirmBill(false)}>Cancel</button>
            </div>
          </div>
        </Modal>
      )}
    </div>
  );
}
