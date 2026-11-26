import { useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Stat from '@/components/ui/Stat';
import { BarChart } from '@/components/ui/DataViz';
import s from '@/styles/field.module.css';
import FieldNav from '@/components/FieldNav';
import { asText, call, Field, isoLocal, QuickForm, Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Fleet() {
  return <AppShell><FleetApp /></AppShell>;
}

const TABS = [
  { key: 'profit', label: 'Profit per vehicle' },
  { key: 'trips', label: 'Trips' },
  { key: 'fuel', label: 'Fuel' },
  { key: 'hours', label: 'Driver hours' },
  { key: 'parts', label: 'Tyres and parts' },
  { key: 'limits', label: 'Limits' }
];
const num = (v: any, d = 0) => (v == null || v === '' ? '' : Number(v).toLocaleString(undefined, { maximumFractionDigits: d }));
const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
const ago = (days: number) => { const d = new Date(); d.setDate(d.getDate() - days); return d.toISOString().slice(0, 10); };

function FleetApp() {
  const [tab, setTab] = useState('profit');
  const [from, setFrom] = useState(ago(90));
  const [to, setTo] = useState(today());
  const { data, error, reload } = useRpc<any>('field', 'fleet_overview', { p_from: from, p_to: to });
  const [form, setForm] = useState<null | { kind: string; row?: any }>(null);
  const { busy, run } = useSubmit();

  const vehicles = (data?.vehicles || []).map((v: any) => ({ value: v.id, label: v.registration }));
  const drivers = (data?.drivers || []).map((d: any) => ({ value: d.id, label: d.name }));
  const customers = (data?.customers || []).map((c: any) => ({ value: c.id, label: c.name }));
  const profit: any[] = data?.profit || [];
  const totals = profit.reduce((s, p) => ({ revenue: s.revenue + Number(p.revenue), profit: s.profit + Number(p.profit), km: s.km + Number(p.km) }), { revenue: 0, profit: 0, km: 0 });
  const limits = data?.settings || {};
  const close = () => setForm(null);
  const saved = () => { setForm(null); reload(); };

  const invoiceTrip = async (t: any) => {
    if (!(await confirmDialog(`Send ${t.customer} an invoice for ${money(t.revenue)}? It goes into your books straight away.`))) return;
    run(async () => {
      try { await call('field', 'invoice_trip', { p_id: t.id, p_confirm: true }); toast.success('Invoice sent'); reload(); }
      catch (err: any) { toast.error('Could not invoice the trip', { detail: err.message }); }
    });
  };

  const limitOver = (d: any) => (limits.max_drive_hours_day && Number(d.today) > Number(limits.max_drive_hours_day)) || (limits.max_drive_hours_week && Number(d.last_7_days) > Number(limits.max_drive_hours_week));
  const overDrivers = (data?.driver_hours || []).filter(limitOver);
  const losing = profit.filter((p) => Number(p.profit) < 0);
  const toInvoice = (data?.trips || []).filter((t: any) => t.status === 'done' && t.customer_id && Number(t.revenue) > 0);
  const tabs = TABS.map((t) => ({
    ...t,
    count: t.key === 'profit' ? profit.length : t.key === 'trips' ? data?.trips?.length : t.key === 'fuel' ? data?.fuel?.length : t.key === 'parts' ? data?.parts?.length : t.key === 'hours' ? data?.driver_hours?.length : undefined,
    flag: (t.key === 'hours' && overDrivers.length > 0) || (t.key === 'trips' && toInvoice.length > 0)
  }));

  const add = { trips: 'Add a trip', fuel: 'Log fuel', hours: 'Log a shift', parts: 'Fit a tyre or part' } as Record<string, string>;
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div><h1>Fleet</h1><p className="muted">Trips, fuel, driver hours and tyres for every vehicle, and what each one earns after costs.</p></div>
        {add[tab] && <button className="primary" disabled={!vehicles.length && tab !== 'hours'} onClick={() => setForm({ kind: tab })}>{add[tab]}</button>}
      </div>
      <ErrorNotice message={error} onRetry={reload} />
      {data && (overDrivers.length > 0 || losing.length > 0 || toInvoice.length > 0) && (
        <div className={`${s.attention} ${overDrivers.length ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[
              overDrivers.length ? `${overDrivers.map((d: any) => d.name).join(', ')} ${overDrivers.length === 1 ? 'is' : 'are'} over the driving limit` : '',
              toInvoice.length ? `${toInvoice.length} finished ${toInvoice.length === 1 ? 'trip is' : 'trips are'} not invoiced yet` : '',
              losing.length ? `${losing.map((p) => p.registration).join(', ')} lost money in these dates` : ''
            ].filter(Boolean).join(' · ')}
          </span>
          {overDrivers.length > 0 && tab !== 'hours' && <button type="button" className="small" onClick={() => setTab('hours')}>See driver hours</button>}
          {toInvoice.length > 0 && tab !== 'trips' && <button type="button" className="small" onClick={() => setTab('trips')}>See trips</button>}
        </div>
      )}
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'end', justifyContent: 'space-between' }}>
        <Tabs tabs={tabs} value={tab} onChange={setTab} label="Fleet sections" />
        {(tab === 'profit' || tab === 'trips') && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <label className="small">From<input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
            <label className="small">To<input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
          </div>
        )}
      </div>
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : !vehicles.length ? (
        <div className="card"><EmptyState icon="field" title="Add your vehicles first" line="Fuel, trips and tyres are logged against a vehicle." action={{ label: 'Go to vehicles', href: '/dashboard/field/vehicles' }} /></div>
      ) : (
        <>
          {tab === 'profit' && (
            <>
              <div className={s.tiles}>
                <Stat label="Profit after costs" value={<span className={s.num}>{money(totals.profit)}</span>} tone={totals.profit < 0 ? 'bad' : totals.profit > 0 ? 'good' : undefined}
                  note={losing.length ? `${losing.length} ${losing.length === 1 ? 'vehicle' : 'vehicles'} at a loss` : 'Every vehicle in profit'} />
                <Stat label="Trip revenue" value={<span className={s.num}>{money(totals.revenue)}</span>} />
                <Stat label="Km on trips" value={<span className={s.num}>{num(totals.km)}</span>} />
                <Stat label="Profit per km" value={<span className={s.num}>{totals.km ? money(totals.profit / totals.km) : 'No km yet'}</span>} />
              </div>
              {profit.length > 1 && (
                <section className="card" aria-label="Profit per vehicle chart">
                  <BarChart label="Profit per vehicle" rows={profit.map((p) => ({ key: p.id, label: p.registration, value: Number(p.profit) }))}
                    fmt={(n) => money(n)} summary={<>Profit per vehicle, {formatDate(from)} to {formatDate(to)}. The table below lists every number.</>} />
                </section>
              )}
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Vehicle</th><th className={`num ${s.hidePhone}`}>Trips</th><th className={`num ${s.hidePhone}`}>Km</th><th className="num">Revenue</th><th className={`num ${s.hidePhone}`}>Trip costs</th><th className={`num ${s.hidePhone}`}>Fuel</th><th className={`num ${s.hidePhone}`}>Workshop</th><th className={`num ${s.hidePhone}`}>Tyres and parts</th><th className="num">Profit</th><th className={`num ${s.hidePhone}`}>Cost per km</th></tr></thead>
                  <tbody>{profit.map((p) => (
                    <tr key={p.id}>
                      <td><b>{p.registration}</b>{p.make_model && <span className="muted small" style={{ display: 'block' }}>{p.make_model}</span>}</td>
                      <td className={`num ${s.hidePhone}`}>{p.trips}</td><td className={`num ${s.hidePhone}`}>{num(p.km)}</td><td className="num">{money(p.revenue)}</td>
                      <td className={`num ${s.hidePhone}`}>{money(p.trip_costs)}</td><td className={`num ${s.hidePhone}`}>{money(p.fuel)}</td><td className={`num ${s.hidePhone}`}>{money(p.maintenance)}</td><td className={`num ${s.hidePhone}`}>{money(p.parts)}</td>
                      <td className="num"><b className={Number(p.profit) < 0 ? s.late : ''}>{money(p.profit)}{Number(p.profit) < 0 ? <span className="sr-only"> (loss)</span> : null}</b></td>
                      <td className={`num ${s.hidePhone}`}>{p.cost_per_km != null ? money(p.cost_per_km) : ''}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
              <p className="muted small">Fuel, workshop work (from Vehicles) and parts count in the month they were bought. Trip costs are tolls, driver pay and other costs entered on each trip.</p>
            </>
          )}

          {tab === 'trips' && (data.trips.length === 0 ? <div className="card"><EmptyState icon="field" title="No trips in these dates" line="Log each trip with its price and costs to see profit per trip and per vehicle." action={{ label: 'Add a trip', onClick: () => setForm({ kind: 'trips' }) }} /></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Vehicle</th><th className={s.hidePhone}>Route</th><th className={s.hidePhone}>Customer</th><th className={`num ${s.hidePhone}`}>Km</th><th className={`num ${s.hidePhone}`}>Price</th><th className={`num ${s.hidePhone}`}>Costs</th><th className={`num ${s.hidePhone}`}>Fuel (est.)</th><th className="num">Profit</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.trips.map((t: any) => {
                  const costs = Number(t.toll_cost) + Number(t.driver_cost) + Number(t.other_cost);
                  return (
                    <tr key={t.id}>
                      <td>{formatDate(t.trip_date)}</td>
                      <td>{t.registration}{t.driver && <span className="muted small" style={{ display: 'block' }}>{t.driver}</span>}</td>
                      <td className={`wrap ${s.hidePhone}`}>{[t.origin, t.destination].filter(Boolean).join(' to ')}{t.cargo && <span className="muted small" style={{ display: 'block' }}>{t.cargo}</span>}</td>
                      <td className={s.hidePhone}>{t.customer || <span className="muted">None</span>}</td>
                      <td className={`num ${s.hidePhone}`}>{num(t.km)}</td><td className={`num ${s.hidePhone}`}>{money(t.revenue)}</td><td className={`num ${s.hidePhone}`}>{money(costs)}</td><td className={`num ${s.hidePhone}`}>{money(t.fuel_est)}</td>
                      <td className="num"><b>{money(Number(t.revenue) - costs - Number(t.fuel_est))}</b></td>
                      <td><span className={`badge ${t.status === 'invoiced' ? 'success' : t.status === 'cancelled' ? '' : t.status === 'done' ? 'warn' : ''}`}>{t.status === 'done' ? 'Done' : t.status === 'invoiced' ? 'Invoiced' : t.status === 'cancelled' ? 'Cancelled' : 'Planned'}</span></td>
                      <td className={`wrap ${s.rowActions}`}><div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
                        {t.status !== 'invoiced' && <button className="small" onClick={() => setForm({ kind: 'trips', row: t })} aria-label={`Edit trip on ${formatDate(t.trip_date)}`}>Edit</button>}
                        {t.status === 'done' && t.customer_id && Number(t.revenue) > 0 && <button className="small" disabled={busy} aria-busy={busy} onClick={() => invoiceTrip(t)} aria-label={`Invoice ${t.customer} for this trip`}>Invoice</button>}
                      </div></td>
                    </tr>
                  );
                })}</tbody>
              </table>
              <p className="muted small">Fuel per trip is estimated from the vehicle&apos;s own fuel cost per km. Actual fuel is counted once, in the profit per vehicle.</p>
            </div>
          ))}

          {tab === 'fuel' && (data.fuel.length === 0 ? <div className="card"><EmptyState icon="field" title="No fuel logged" line="Log each fill-up with the odometer reading to get cost per km and litres per 100 km." action={{ label: 'Log fuel', onClick: () => setForm({ kind: 'fuel' }) }} /></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Vehicle</th><th className={`num ${s.hidePhone}`}>Odometer</th><th className={`num ${s.hidePhone}`}>Km since last</th><th className="num">Litres</th><th className="num">Cost</th><th className={`num ${s.hidePhone}`}>Cost per km</th><th className={`num ${s.hidePhone}`}>L/100 km</th><th className={s.hidePhone}>Station</th><th className={s.hidePhone}>Books</th></tr></thead>
                <tbody>{data.fuel.map((f: any) => (
                  <tr key={f.id}>
                    <td>{formatDate(f.fill_date)}</td><td>{f.registration}</td><td className={`num ${s.hidePhone}`}>{num(f.odometer_km)}</td><td className={`num ${s.hidePhone}`}>{num(f.km_since)}</td>
                    <td className="num">{num(f.litres, 2)}</td><td className="num">{money(f.cost)}</td><td className={`num ${s.hidePhone}`}>{f.cost_per_km != null ? money(f.cost_per_km) : ''}</td>
                    <td className={`num ${s.hidePhone}`}>{num(f.litres_per_100km, 1)}</td><td className={s.hidePhone}>{f.station}</td><td className={s.hidePhone}>{f.in_books ? <span className="badge success">Expense</span> : <span className="muted small">Not posted</span>}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          ))}

          {tab === 'hours' && (
            <>
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Driver</th><th className="num">Driving today</th><th className={`num ${s.hidePhone}`}>Last 7 days</th><th className={s.hidePhone}>Last shift ended</th><th>Status</th></tr></thead>
                  <tbody>{data.driver_hours.length === 0 && <tr><td colSpan={5} className="muted">No drivers yet. Add technicians as drivers under Settings.</td></tr>}
                  {data.driver_hours.map((d: any) => {
                    const over = (limits.max_drive_hours_day && Number(d.today) > Number(limits.max_drive_hours_day)) || (limits.max_drive_hours_week && Number(d.last_7_days) > Number(limits.max_drive_hours_week));
                    const restH = d.last_shift_end ? (Date.now() - new Date(d.last_shift_end).getTime()) / 3600000 : null;
                    const resting = limits.min_rest_hours && restH != null && restH < Number(limits.min_rest_hours);
                    return (
                      <tr key={d.id}><td>{d.name}</td><td className="num">{num(d.today, 2)} h</td><td className={`num ${s.hidePhone}`}>{num(d.last_7_days, 2)} h</td>
                        <td className={s.hidePhone}>{d.last_shift_end ? when(d.last_shift_end) : <span className="muted">None</span>}</td>
                        <td>{over ? <span className="badge danger">Over limit</span> : resting ? <span className="badge warn">Resting, {num(Number(limits.min_rest_hours) - (restH || 0), 1)} h to go</span> : <span className="badge success">Can drive</span>}</td></tr>
                    );
                  })}</tbody>
                </table>
              </div>
              {!limits.max_drive_hours_day && !limits.max_drive_hours_week && !limits.min_rest_hours && <p className="muted small">Set your driving and rest limits under Limits so shifts are checked against them.</p>}
              {data.shifts.length > 0 && (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Driver</th><th className={s.hidePhone}>Vehicle</th><th>Started</th><th className={s.hidePhone}>Ended</th><th className="num">Driving</th><th className={`num ${s.hidePhone}`}>Rest before</th><th>Over limit</th></tr></thead>
                    <tbody>{data.shifts.map((sh: any) => (
                      <tr key={sh.id}><td>{sh.driver}</td><td className={s.hidePhone}>{sh.registration}</td><td>{when(sh.started_at)}</td><td className={s.hidePhone}>{when(sh.ended_at)}</td><td className="num">{num(sh.drive_hours, 2)} h</td>
                        <td className={`num ${s.hidePhone}`}>{sh.rest_before_hours != null ? `${num(sh.rest_before_hours, 1)} h` : ''}</td>
                        <td className="wrap">{sh.over_limit ? <><span className="badge danger">{sh.over_limit}</span><span className="muted small" style={{ display: 'block' }}>Reason: {sh.override_reason}</span></> : ''}</td></tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </>
          )}

          {tab === 'parts' && (data.parts.length === 0 ? <div className="card"><EmptyState icon="field" title="No tyres or parts logged" line="Record each tyre or part you fit, with the km, to see how long they last." action={{ label: 'Fit a tyre or part', onClick: () => setForm({ kind: 'parts' }) }} /></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Vehicle</th><th>Part</th><th className={s.hidePhone}>Position</th><th className={s.hidePhone}>Brand and serial</th><th className={s.hidePhone}>Fitted</th><th>Removed</th><th className={`num ${s.hidePhone}`}>Km run</th><th className={`num ${s.hidePhone}`}>Cost</th><th className={`num ${s.hidePhone}`}>Cost per 1,000 km</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.parts.map((p: any) => (
                  <tr key={p.id}>
                    <td>{p.registration}</td><td>{p.part_kind}</td><td className={s.hidePhone}>{p.position}</td><td className={s.hidePhone}>{[p.brand, p.serial].filter(Boolean).join(' · ')}</td>
                    <td className={s.hidePhone}>{formatDate(p.fitted_on)}{p.fitted_km != null && <span className="muted small" style={{ display: 'block' }}>{num(p.fitted_km)} km</span>}</td>
                    <td>{p.removed_on ? <>{formatDate(p.removed_on)}<span className="muted small" style={{ display: 'block' }}>{p.removed_reason}</span></> : <span className="badge success">On the vehicle</span>}</td>
                    <td className={`num ${s.hidePhone}`}>{num(p.km_run)}</td><td className={`num ${s.hidePhone}`}>{money(p.cost)}</td>
                    <td className={`num ${s.hidePhone}`}>{Number(p.km_run) > 0 ? money(Number(p.cost) * 1000 / Number(p.km_run)) : ''}</td>
                    <td className={s.rowActions}><button className="small" onClick={() => setForm({ kind: 'parts', row: p })} aria-label={`${p.removed_on ? 'Edit' : 'Remove or edit'} ${p.part_kind} on ${p.registration}`}>{p.removed_on ? 'Edit' : 'Remove or edit'}</button></td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          ))}

          {tab === 'limits' && <LimitsCard limits={limits} onSaved={reload} />}
        </>
      )}

      {form?.kind === 'trips' && (
        <QuickForm title={form.row ? 'Edit trip' : 'Add a trip'} okText="Trip saved" onClose={close} onSaved={saved}
          initial={form.row || { trip_date: today(), status: 'planned' }}
          fields={[
            { key: 'vehicle_id', label: 'Vehicle', type: 'select', options: vehicles, required: true },
            { key: 'driver_id', label: 'Driver', type: 'select', options: drivers },
            { key: 'customer_id', label: 'Customer', type: 'select', options: customers },
            { key: 'trip_date', label: 'Date', type: 'date', required: true },
            { key: 'origin', label: 'From' }, { key: 'destination', label: 'To' }, { key: 'cargo', label: 'Load' },
            { key: 'start_km', label: 'Start km', type: 'number' }, { key: 'end_km', label: 'End km', type: 'number' },
            { key: 'revenue', label: 'Price charged', type: 'number' }, { key: 'toll_cost', label: 'Tolls', type: 'number' },
            { key: 'driver_cost', label: 'Driver pay and allowances', type: 'number' }, { key: 'other_cost', label: 'Other costs', type: 'number' },
            { key: 'status', label: 'Status', type: 'select', required: true, options: [{ value: 'planned', label: 'Planned' }, { value: 'done', label: 'Done' }, { value: 'cancelled', label: 'Cancelled' }] },
            { key: 'notes', label: 'Notes', type: 'textarea' }
          ]}
          submit={(v) => call('field', 'save_trip', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
      {form?.kind === 'fuel' && (
        <QuickForm title="Log fuel" okText="Fuel logged" onClose={close} onSaved={saved} initial={{ fill_date: today(), full_tank: true }}
          fields={[
            { key: 'vehicle_id', label: 'Vehicle', type: 'select', options: vehicles, required: true },
            { key: 'fill_date', label: 'Date', type: 'date', required: true },
            { key: 'odometer_km', label: 'Odometer km', type: 'number', required: true },
            { key: 'litres', label: 'Litres', type: 'number', required: true },
            { key: 'cost', label: 'Cost', type: 'number', required: true },
            { key: 'station', label: 'Station' },
            { key: 'full_tank', label: 'Filled to full', type: 'checkbox' },
            { key: 'post_to_books', label: 'Also record as a paid expense in the books', type: 'checkbox' }
          ]}
          submit={(v) => call('field', 'log_fuel', { p_data: asText(v) })} />
      )}
      {form?.kind === 'hours' && <ShiftForm drivers={drivers} vehicles={vehicles} onClose={close} onSaved={saved} />}
      {form?.kind === 'parts' && (
        <QuickForm title={form.row ? 'Tyre or part' : 'Fit a tyre or part'} okText="Saved" onClose={close} onSaved={saved}
          initial={form.row || { fitted_on: today(), part_kind: 'tyre' }}
          fields={[
            { key: 'vehicle_id', label: 'Vehicle', type: 'select', options: vehicles, required: true },
            { key: 'part_kind', label: 'Part', type: 'select', required: true, options: ['tyre', 'battery', 'brakes', 'filter', 'other'].map((k) => ({ value: k, label: k[0].toUpperCase() + k.slice(1) })) },
            { key: 'position', label: 'Position', hint: 'For example front left, rear axle inner right' },
            { key: 'brand', label: 'Brand' }, { key: 'serial', label: 'Serial number' },
            { key: 'fitted_on', label: 'Fitted on', type: 'date', required: true }, { key: 'fitted_km', label: 'Odometer when fitted', type: 'number' },
            { key: 'cost', label: 'Cost', type: 'number' },
            { key: 'removed_on', label: 'Removed on', type: 'date' }, { key: 'removed_km', label: 'Odometer when removed', type: 'number' },
            { key: 'removed_reason', label: 'Why it came off' }
          ]}
          submit={(v) => call('field', 'save_vehicle_part', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
    </div>
  );
}

function ShiftForm({ drivers, vehicles, onClose, onSaved }: { drivers: any[]; vehicles: any[]; onClose: () => void; onSaved: () => void }) {
  const [needReason, setNeedReason] = useState('');
  const fields: Field[] = [
    { key: 'driver_id', label: 'Driver', type: 'select', options: drivers, required: true },
    { key: 'vehicle_id', label: 'Vehicle', type: 'select', options: vehicles },
    { key: 'started_at', label: 'Started', type: 'datetime-local', required: true },
    { key: 'ended_at', label: 'Ended', type: 'datetime-local', required: true },
    { key: 'drive_hours', label: 'Hours driving', type: 'number', hint: 'Leave empty to use the whole shift' },
    { key: 'longest_stint_hours', label: 'Longest stretch without a break (h)', type: 'number' },
    { key: 'override_reason', label: 'Reason for going over a limit', hint: needReason ? 'Needed to save this shift' : 'Only needed if the shift goes over your limits' },
    { key: 'notes', label: 'Notes', type: 'textarea' }
  ];
  return (
    <QuickForm title="Log a shift" okText="Shift logged" onClose={onClose} onSaved={onSaved} fields={fields}
      intro={needReason ? <p className="error" role="alert">{needReason}</p> : null}
      submit={async (v) => {
        try {
          return await call('field', 'log_driver_shift', { p_data: { ...asText(v), started_at: isoLocal(v.started_at), ended_at: isoLocal(v.ended_at) } });
        } catch (err: any) {
          if (/Over your limits/.test(err.message)) setNeedReason(err.message);
          throw err;
        }
      }} />
  );
}

function LimitsCard({ limits, onSaved }: { limits: any; onSaved: () => void }) {
  const [f, setF] = useState<any>({
    max_drive_hours_day: limits.max_drive_hours_day ?? '', max_drive_hours_week: limits.max_drive_hours_week ?? '',
    max_continuous_hours: limits.max_continuous_hours ?? '', min_rest_hours: limits.min_rest_hours ?? ''
  });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  return (
    <form className="card stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
      try { await call('field', 'save_fleet_settings', { p_data: asText(f) }); toast.success('Limits saved'); onSaved(); }
      catch (err: any) { toast.error('Could not save the limits', { detail: err.message }); }
    }); }}>
      <div><h2>Driving and rest limits</h2><p className="muted">Enter the limits that apply to your drivers under your local rules and your own policy. Shifts that go over need a reason, and are flagged. Leave a box empty for no limit.</p></div>
      <div className="form-grid">
        <label>Most driving hours in a day<input type="number" min="0" step="0.25" inputMode="decimal" value={f.max_drive_hours_day} onChange={set('max_drive_hours_day')} /></label>
        <label>Most driving hours in 7 days<input type="number" min="0" step="0.25" inputMode="decimal" value={f.max_drive_hours_week} onChange={set('max_drive_hours_week')} /></label>
        <label>Most hours without a break<input type="number" min="0" step="0.25" inputMode="decimal" value={f.max_continuous_hours} onChange={set('max_continuous_hours')} /></label>
        <label>Least rest between shifts (hours)<input type="number" min="0" step="0.25" inputMode="decimal" value={f.min_rest_hours} onChange={set('min_rest_hours')} /></label>
      </div>
      <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save limits'}</button></div>
    </form>
  );
}
