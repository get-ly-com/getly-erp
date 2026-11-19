import { useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { asText, call, Field, isoLocal, QuickForm, Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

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

  const invoiceTrip = (t: any) => {
    if (!window.confirm(`Send ${t.customer} an invoice for ${money(t.revenue)}? It goes into your books straight away.`)) return;
    run(async () => {
      try { await call('field', 'invoice_trip', { p_id: t.id, p_confirm: true }); toast.success('Invoice sent'); reload(); }
      catch (err: any) { toast.error('Could not invoice the trip', { detail: err.message }); }
    });
  };

  const add = { trips: 'Add a trip', fuel: 'Log fuel', hours: 'Log a shift', parts: 'Fit a tyre or part' } as Record<string, string>;
  return (
    <div className="stack">
      <div className="page-head">
        <div><h1>Fleet</h1><p className="muted">Trips, fuel, driver hours and tyres for every vehicle, and what each one earns after costs.</p></div>
        {add[tab] && <button className="primary" disabled={!vehicles.length && tab !== 'hours'} onClick={() => setForm({ kind: tab })}>{add[tab]}</button>}
      </div>
      <FieldNav />
      {error && <p className="error">{error}</p>}
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'end', justifyContent: 'space-between' }}>
        <Tabs tabs={TABS} value={tab} onChange={setTab} />
        {(tab === 'profit' || tab === 'trips') && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <label className="small">From<input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
            <label className="small">To<input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
          </div>
        )}
      </div>
      {!data ? <SkeletonTable rows={4} columns={6} /> : !vehicles.length ? (
        <EmptyState icon="field" title="Add your vehicles first" line="Fuel, trips and tyres are logged against a vehicle." action={{ label: 'Go to vehicles', href: '/saas/field/vehicles' }} />
      ) : (
        <>
          {tab === 'profit' && (
            <>
              <div className="stats">
                <div className="card"><span className="muted small">Trip revenue</span><b>{money(totals.revenue)}</b></div>
                <div className="card"><span className="muted small">Profit after costs</span><b>{money(totals.profit)}</b></div>
                <div className="card"><span className="muted small">Km on trips</span><b>{num(totals.km)}</b></div>
                <div className="card"><span className="muted small">Profit per km</span><b>{totals.km ? money(totals.profit / totals.km) : 'No km yet'}</b></div>
              </div>
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Vehicle</th><th className="num">Trips</th><th className="num">Km</th><th className="num">Revenue</th><th className="num">Trip costs</th><th className="num">Fuel</th><th className="num">Workshop</th><th className="num">Tyres and parts</th><th className="num">Profit</th><th className="num">Cost per km</th></tr></thead>
                  <tbody>{profit.map((p) => (
                    <tr key={p.id}>
                      <td><b>{p.registration}</b>{p.make_model && <span className="muted small" style={{ display: 'block' }}>{p.make_model}</span>}</td>
                      <td className="num">{p.trips}</td><td className="num">{num(p.km)}</td><td className="num">{money(p.revenue)}</td>
                      <td className="num">{money(p.trip_costs)}</td><td className="num">{money(p.fuel)}</td><td className="num">{money(p.maintenance)}</td><td className="num">{money(p.parts)}</td>
                      <td className="num"><b className={Number(p.profit) < 0 ? 'error' : ''}>{money(p.profit)}</b></td>
                      <td className="num">{p.cost_per_km != null ? money(p.cost_per_km) : ''}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
              <p className="muted small">Fuel, workshop work (from Vehicles) and parts count in the month they were bought. Trip costs are tolls, driver pay and other costs entered on each trip.</p>
            </>
          )}

          {tab === 'trips' && (data.trips.length === 0 ? <EmptyState icon="field" title="No trips in these dates" line="Log each trip with its price and costs to see profit per trip and per vehicle." action={{ label: 'Add a trip', onClick: () => setForm({ kind: 'trips' }) }} /> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Vehicle</th><th>Route</th><th>Customer</th><th className="num">Km</th><th className="num">Price</th><th className="num">Costs</th><th className="num">Fuel (est.)</th><th className="num">Profit</th><th>Status</th><th /></tr></thead>
                <tbody>{data.trips.map((t: any) => {
                  const costs = Number(t.toll_cost) + Number(t.driver_cost) + Number(t.other_cost);
                  return (
                    <tr key={t.id}>
                      <td>{formatDate(t.trip_date)}</td>
                      <td>{t.registration}{t.driver && <span className="muted small" style={{ display: 'block' }}>{t.driver}</span>}</td>
                      <td className="wrap">{[t.origin, t.destination].filter(Boolean).join(' to ')}{t.cargo && <span className="muted small" style={{ display: 'block' }}>{t.cargo}</span>}</td>
                      <td>{t.customer || <span className="muted">None</span>}</td>
                      <td className="num">{num(t.km)}</td><td className="num">{money(t.revenue)}</td><td className="num">{money(costs)}</td><td className="num">{money(t.fuel_est)}</td>
                      <td className="num"><b>{money(Number(t.revenue) - costs - Number(t.fuel_est))}</b></td>
                      <td><span className={`badge ${t.status === 'invoiced' ? 'success' : t.status === 'cancelled' ? '' : t.status === 'done' ? 'warn' : ''}`}>{t.status === 'done' ? 'Done' : t.status === 'invoiced' ? 'Invoiced' : t.status === 'cancelled' ? 'Cancelled' : 'Planned'}</span></td>
                      <td className="wrap"><div style={{ display: 'flex', gap: 6 }}>
                        {t.status !== 'invoiced' && <button className="small" onClick={() => setForm({ kind: 'trips', row: t })}>Edit</button>}
                        {t.status === 'done' && t.customer_id && Number(t.revenue) > 0 && <button className="small primary" disabled={busy} onClick={() => invoiceTrip(t)}>Invoice</button>}
                      </div></td>
                    </tr>
                  );
                })}</tbody>
              </table>
              <p className="muted small">Fuel per trip is estimated from the vehicle&apos;s own fuel cost per km. Actual fuel is counted once, in the profit per vehicle.</p>
            </div>
          ))}

          {tab === 'fuel' && (data.fuel.length === 0 ? <EmptyState icon="field" title="No fuel logged" line="Log each fill-up with the odometer reading to get cost per km and litres per 100 km." action={{ label: 'Log fuel', onClick: () => setForm({ kind: 'fuel' }) }} /> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Vehicle</th><th className="num">Odometer</th><th className="num">Km since last</th><th className="num">Litres</th><th className="num">Cost</th><th className="num">Cost per km</th><th className="num">L/100 km</th><th>Station</th><th>Books</th></tr></thead>
                <tbody>{data.fuel.map((f: any) => (
                  <tr key={f.id}>
                    <td>{formatDate(f.fill_date)}</td><td>{f.registration}</td><td className="num">{num(f.odometer_km)}</td><td className="num">{num(f.km_since)}</td>
                    <td className="num">{num(f.litres, 2)}</td><td className="num">{money(f.cost)}</td><td className="num">{f.cost_per_km != null ? money(f.cost_per_km) : ''}</td>
                    <td className="num">{num(f.litres_per_100km, 1)}</td><td>{f.station}</td><td>{f.in_books ? <span className="badge success">Expense</span> : <span className="muted small">Not posted</span>}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          ))}

          {tab === 'hours' && (
            <>
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Driver</th><th className="num">Driving today</th><th className="num">Last 7 days</th><th>Last shift ended</th><th>Status</th></tr></thead>
                  <tbody>{data.driver_hours.map((d: any) => {
                    const over = (limits.max_drive_hours_day && Number(d.today) > Number(limits.max_drive_hours_day)) || (limits.max_drive_hours_week && Number(d.last_7_days) > Number(limits.max_drive_hours_week));
                    const restH = d.last_shift_end ? (Date.now() - new Date(d.last_shift_end).getTime()) / 3600000 : null;
                    const resting = limits.min_rest_hours && restH != null && restH < Number(limits.min_rest_hours);
                    return (
                      <tr key={d.id}><td>{d.name}</td><td className="num">{num(d.today, 2)} h</td><td className="num">{num(d.last_7_days, 2)} h</td>
                        <td>{d.last_shift_end ? when(d.last_shift_end) : <span className="muted">None</span>}</td>
                        <td>{over ? <span className="badge danger">Over limit</span> : resting ? <span className="badge warn">Resting, {num(Number(limits.min_rest_hours) - (restH || 0), 1)} h to go</span> : <span className="badge success">Can drive</span>}</td></tr>
                    );
                  })}</tbody>
                </table>
              </div>
              {!limits.max_drive_hours_day && !limits.max_drive_hours_week && !limits.min_rest_hours && <p className="muted small">Set your driving and rest limits under Limits so shifts are checked against them.</p>}
              {data.shifts.length > 0 && (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Driver</th><th>Vehicle</th><th>Started</th><th>Ended</th><th className="num">Driving</th><th className="num">Rest before</th><th>Over limit</th></tr></thead>
                    <tbody>{data.shifts.map((s: any) => (
                      <tr key={s.id}><td>{s.driver}</td><td>{s.registration}</td><td>{when(s.started_at)}</td><td>{when(s.ended_at)}</td><td className="num">{num(s.drive_hours, 2)} h</td>
                        <td className="num">{s.rest_before_hours != null ? `${num(s.rest_before_hours, 1)} h` : ''}</td>
                        <td className="wrap">{s.over_limit ? <><span className="badge danger">{s.over_limit}</span><span className="muted small" style={{ display: 'block' }}>Reason: {s.override_reason}</span></> : ''}</td></tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </>
          )}

          {tab === 'parts' && (data.parts.length === 0 ? <EmptyState icon="field" title="No tyres or parts logged" line="Record each tyre or part you fit, with the km, to see how long they last." action={{ label: 'Fit a tyre or part', onClick: () => setForm({ kind: 'parts' }) }} /> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Vehicle</th><th>Part</th><th>Position</th><th>Brand and serial</th><th>Fitted</th><th>Removed</th><th className="num">Km run</th><th className="num">Cost</th><th className="num">Cost per 1,000 km</th><th /></tr></thead>
                <tbody>{data.parts.map((p: any) => (
                  <tr key={p.id}>
                    <td>{p.registration}</td><td>{p.part_kind}</td><td>{p.position}</td><td>{[p.brand, p.serial].filter(Boolean).join(' · ')}</td>
                    <td>{formatDate(p.fitted_on)}{p.fitted_km != null && <span className="muted small" style={{ display: 'block' }}>{num(p.fitted_km)} km</span>}</td>
                    <td>{p.removed_on ? <>{formatDate(p.removed_on)}<span className="muted small" style={{ display: 'block' }}>{p.removed_reason}</span></> : <span className="badge success">On the vehicle</span>}</td>
                    <td className="num">{num(p.km_run)}</td><td className="num">{money(p.cost)}</td>
                    <td className="num">{Number(p.km_run) > 0 ? money(Number(p.cost) * 1000 / Number(p.km_run)) : ''}</td>
                    <td><button className="small" onClick={() => setForm({ kind: 'parts', row: p })}>{p.removed_on ? 'Edit' : 'Remove or edit'}</button></td>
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
      intro={needReason ? <p className="error">{needReason}</p> : null}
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
        <label>Most driving hours in a day<input type="number" min="0" step="0.25" value={f.max_drive_hours_day} onChange={set('max_drive_hours_day')} /></label>
        <label>Most driving hours in 7 days<input type="number" min="0" step="0.25" value={f.max_drive_hours_week} onChange={set('max_drive_hours_week')} /></label>
        <label>Most hours without a break<input type="number" min="0" step="0.25" value={f.max_continuous_hours} onChange={set('max_continuous_hours')} /></label>
        <label>Least rest between shifts (hours)<input type="number" min="0" step="0.25" value={f.min_rest_hours} onChange={set('min_rest_hours')} /></label>
      </div>
      <div className="form-actions"><button className="primary" disabled={busy}>Save limits</button></div>
    </form>
  );
}
