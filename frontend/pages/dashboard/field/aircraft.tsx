import { useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import FieldNav from '@/components/FieldNav';
import { asText, call, isoLocal, QuickForm, Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Aircraft() {
  return <AppShell><AircraftApp /></AppShell>;
}

const TABS = [
  { key: 'aircraft', label: 'Aircraft' },
  { key: 'maint', label: 'Maintenance due' },
  { key: 'charters', label: 'Charters' },
  { key: 'flights', label: 'Flight log' },
  { key: 'crew', label: 'Crew duty' },
  { key: 'limits', label: 'Limits' }
];
const STATUS: Record<string, string> = { quote: 'Quote', booked: 'Booked', flown: 'Flown', invoiced: 'Invoiced', cancelled: 'Cancelled' };
const num = (v: any, d = 1) => (v == null || v === '' ? '' : Number(v).toLocaleString(undefined, { maximumFractionDigits: d }));
const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
const daysTo = (d: string) => Math.round((new Date(`${d}T00:00:00`).getTime() - new Date(`${today()}T00:00:00`).getTime()) / 86400000);

function dueTone(m: any) {
  const bad = (m.hours_left != null && Number(m.hours_left) <= 0) || (m.cycles_left != null && Number(m.cycles_left) <= 0) || (m.due_on && daysTo(m.due_on) < 0);
  const soon = (m.hours_left != null && Number(m.hours_left) <= 10) || (m.cycles_left != null && Number(m.cycles_left) <= 10) || (m.due_on && daysTo(m.due_on) <= 30);
  return bad ? { tone: 'danger', text: 'Overdue' } : soon ? { tone: 'warn', text: 'Due soon' } : { tone: 'success', text: 'In date' };
}

function AircraftApp() {
  const [tab, setTab] = useState('aircraft');
  const { data, error, reload } = useRpc<any>('field', 'air_overview');
  const [form, setForm] = useState<null | { kind: string; row?: any }>(null);
  const { busy, run } = useSubmit();
  const close = () => setForm(null);
  const saved = () => { setForm(null); reload(); };

  const aircraft = (data?.aircraft || []).map((a: any) => ({ value: a.id, label: `${a.registration}${a.type ? ` (${a.type})` : ''}` }));
  const customers = (data?.customers || []).map((c: any) => ({ value: c.id, label: c.name }));
  const crewOpts = (data?.crew || []).filter((c: any) => c.active).map((c: any) => ({ value: c.id, label: c.name }));
  const booked = (data?.charters || []).filter((c: any) => c.status === 'booked' || c.status === 'flown').map((c: any) => ({ value: c.id, label: `#${c.number} ${c.route}` }));
  const flightOpts = (data?.flights || []).slice(0, 50).map((f: any) => ({ value: f.id, label: `${formatDate(f.flight_date)} ${f.registration} ${[f.from_place, f.to_place].filter(Boolean).join('-')}` }));
  const maint: any[] = data?.maintenance || [];
  const limits = data?.settings || {};

  const act = (fn: () => Promise<any>, ok: string) => run(async () => {
    try { await fn(); toast.success(ok); reload(); } catch (err: any) { toast.error('That did not work', { detail: err.message }); }
  });
  const invoice = async (c: any) => {
    const hours = c.bill_on === 'quoted' || c.flown_hours == null ? Number(c.est_hours) : Number(c.flown_hours);
    const total = hours * Number(c.hourly_rate) + Number(c.fees);
    if (!(await confirmDialog(`Send ${c.customer} an invoice for ${money(total)} (${num(hours)} h at ${money(c.hourly_rate)} plus ${money(c.fees)} fees)? It goes into your books straight away.`))) return;
    act(() => call('field', 'invoice_charter', { p_id: c.id, p_confirm: true }), 'Invoice sent');
  };
  const markDone = (m: any) => {
    const cost = window.prompt(`Sign off "${m.title}" on ${m.registration} as done today at the current hours and cycles. Cost (optional):`, '');
    if (cost === null) return;
    act(() => call('field', 'maint_done', { p_item: m.id, p_date: today(), p_cost: cost === '' ? null : Number(cost), p_notes: '' }), 'Signed off');
  };

  const add: Record<string, string> = { aircraft: 'Add an aircraft', maint: 'Add a maintenance item', charters: 'New charter quote', flights: 'Log a flight', crew: 'Log crew duty' };
  const overdue = maint.filter((m) => dueTone(m).tone === 'danger').length;
  const soon = maint.filter((m) => dueTone(m).tone === 'warn').length;
  const charters: any[] = data?.charters || [];
  const flownNotInvoiced = charters.filter((c) => c.status === 'flown');
  const crewExpiring = (data?.crew || []).filter((c: any) => c.active && [c.licence_expiry, c.medical_expiry].some((d) => d && daysTo(d) <= 30));
  const tabs = TABS.map((x) => ({
    ...x,
    count: !data ? undefined : x.key === 'aircraft' ? data.aircraft.length : x.key === 'maint' ? maint.length : x.key === 'charters' ? charters.length : x.key === 'flights' ? data.flights.length : x.key === 'crew' ? data.crew.length : undefined,
    flag: (x.key === 'maint' && overdue > 0) || (x.key === 'charters' && flownNotInvoiced.length > 0) || (x.key === 'crew' && crewExpiring.length > 0)
  }));
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div><h1>Aircraft and charters</h1><p className="muted">Your aircraft, hours and cycles, what maintenance is due, charter quotes through to invoices, and crew duty hours.</p></div>
        {add[tab] && <button className="primary" disabled={tab !== 'aircraft' && !aircraft.length && tab !== 'crew'} onClick={() => setForm({ kind: tab })}>{add[tab]}</button>}
      </div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <>
          <div className={s.tiles}>
            <Stat label="Maintenance overdue" value={<span className={s.num}>{overdue}</span>} note={overdue ? 'Ground or sign off before flying' : soon ? `${soon} due soon` : 'Everything in date'} tone={overdue ? 'bad' : soon ? 'warn' : 'good'} />
            <Stat label="Flown, not invoiced" value={<span className={s.num}>{flownNotInvoiced.length}</span>} note={flownNotInvoiced.length ? money(flownNotInvoiced.reduce((sum, c) => sum + Number(c.quoted_total || 0), 0)) + ' quoted' : 'All billed'} tone={flownNotInvoiced.length ? 'warn' : undefined} />
            <Stat label="Booked charters" value={<span className={s.num}>{charters.filter((c) => c.status === 'booked').length}</span>} />
            <Stat label="Aircraft" value={<span className={s.num}>{data.aircraft.length}</span>} />
          </div>
          {(overdue > 0 || flownNotInvoiced.length > 0 || crewExpiring.length > 0) && (
            <div className={`${s.attention} ${overdue ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
              <Icon name="warn" size={16} />
              <span>
                <strong>Needs attention</strong>
                {[overdue ? `${overdue} maintenance ${overdue === 1 ? 'item is' : 'items are'} overdue` : '',
                  flownNotInvoiced.length ? `${flownNotInvoiced.length} flown ${flownNotInvoiced.length === 1 ? 'charter is' : 'charters are'} not invoiced` : '',
                  crewExpiring.length ? `${crewExpiring.map((c: any) => c.name).join(', ')}: licence or medical expiring` : ''].filter(Boolean).join(' · ')}
              </span>
              {overdue > 0 && tab !== 'maint' && <button type="button" className="small" onClick={() => setTab('maint')}>See maintenance</button>}
              {flownNotInvoiced.length > 0 && tab !== 'charters' && <button type="button" className="small" onClick={() => setTab('charters')}>See charters</button>}
            </div>
          )}
          <Tabs tabs={tabs} value={tab} onChange={setTab} label="Aircraft sections" />

          {tab === 'aircraft' && (data.aircraft.length === 0 ? <div className="card"><EmptyState icon="field" title="No aircraft yet" line="Add each aircraft with its current hours and cycles." action={{ label: 'Add an aircraft', onClick: () => setForm({ kind: 'aircraft' }) }} /></div> : (
            <div className="card table-wrap"><table>
              <thead><tr><th>Aircraft</th><th className={s.hidePhone}>Base</th><th className={`num ${s.hidePhone}`}>Seats</th><th className="num">Total hours</th><th className={`num ${s.hidePhone}`}>Cycles</th><th className={`num ${s.hidePhone}`}>Hours, last 30 days</th><th className={`num ${s.hidePhone}`}>Hourly rate</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{data.aircraft.map((a: any) => (
                <tr key={a.id}><td><b>{a.registration}</b><span className="muted small" style={{ display: 'block' }}>{[a.type, a.year, a.serial_no].filter(Boolean).join(' · ')}</span></td>
                  <td className={s.hidePhone}>{a.base}</td><td className={`num ${s.hidePhone}`}>{a.seats}</td><td className="num">{num(a.total_hours)}</td><td className={`num ${s.hidePhone}`}>{num(a.total_cycles, 0)}</td><td className={`num ${s.hidePhone}`}>{num(a.hours_30d)}</td>
                  <td className={`num ${s.hidePhone}`}>{a.hourly_rate != null ? money(a.hourly_rate) : ''}</td>
                  <td><span className={`badge ${a.status === 'active' ? 'success' : 'warn'}`}>{a.status === 'active' ? 'Active' : a.status === 'maintenance' ? 'In maintenance' : 'Retired'}</span></td>
                  <td className={s.rowActions}><button className="small" onClick={() => setForm({ kind: 'aircraft', row: a })} aria-label={`Edit ${a.registration}`}>Edit</button></td></tr>
              ))}</tbody>
            </table></div>
          ))}

          {tab === 'maint' && (maint.length === 0 ? <div className="card"><EmptyState icon="field" title="No maintenance items" line="Add each inspection, check or life-limited part with its interval in hours, cycles or months, as set by your approved maintenance programme." action={{ label: 'Add a maintenance item', onClick: () => setForm({ kind: 'maint' }) }} /></div> : (
            <div className="card table-wrap"><table>
              <thead><tr><th>Aircraft</th><th>Item</th><th className={s.hidePhone}>Interval</th><th className={s.hidePhone}>Last done</th><th className={s.hidePhone}>Next due</th><th>Left</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{[...maint].sort((a, b) => ['danger', 'warn', 'success'].indexOf(dueTone(a).tone) - ['danger', 'warn', 'success'].indexOf(dueTone(b).tone)).map((m) => { const due = dueTone(m); return (
                <tr key={m.id}><td>{m.registration}</td><td><b>{m.title}</b></td>
                  <td className={s.hidePhone}>{[m.every_hours && `${num(m.every_hours)} h`, m.every_cycles && `${m.every_cycles} cycles`, m.every_months && `${m.every_months} months`].filter(Boolean).join(' / ')}</td>
                  <td className={s.hidePhone}>{m.last_done_on ? formatDate(m.last_done_on) : ''}{m.last_done_hours != null && <span className="muted small" style={{ display: 'block' }}>{num(m.last_done_hours)} h, {m.last_done_cycles ?? 0} cycles</span>}</td>
                  <td className={s.hidePhone}>{[m.due_hours != null && `${num(m.due_hours)} h`, m.due_cycles != null && `${m.due_cycles} cycles`, m.due_on && formatDate(m.due_on)].filter(Boolean).join(' or ')}</td>
                  <td className={s.num}>{[m.hours_left != null && `${num(m.hours_left)} h`, m.cycles_left != null && `${m.cycles_left} cycles`, m.due_on && `${daysTo(m.due_on)} days`].filter(Boolean).join(', ')}</td>
                  <td><span className={`badge ${due.tone}`}>{due.text}</span></td>
                  <td className={`wrap ${s.rowActions}`}><div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}><button className="small" disabled={busy} aria-busy={busy} onClick={() => markDone(m)} aria-label={`Sign off ${m.title} on ${m.registration}`}>Sign off</button><button className="small" onClick={() => setForm({ kind: 'maint', row: m })} aria-label={`Edit ${m.title}`}>Edit</button></div></td></tr>
              ); })}</tbody>
            </table></div>
          ))}

          {tab === 'charters' && (data.charters.length === 0 ? <div className="card"><EmptyState icon="field" title="No charters yet" line="Quote a charter, book it, log the flight, then invoice it." action={{ label: 'New charter quote', onClick: () => setForm({ kind: 'charters' }) }} /></div> : (
            <div className="card table-wrap"><table>
              <thead><tr><th>#</th><th>Date</th><th className={s.hidePhone}>Customer</th><th>Route</th><th className={s.hidePhone}>Aircraft</th><th className={`num ${s.hidePhone}`}>Hours</th><th className="num">Quoted</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{data.charters.map((c: any) => (
                <tr key={c.id}><td>{c.number}</td><td className={s.num}>{formatDate(c.depart_on)}</td><td className={s.hidePhone}>{c.customer}</td><td className="wrap">{c.route}{c.passengers ? <span className="muted small" style={{ display: 'block' }}>{c.passengers} passengers</span> : null}</td>
                  <td className={s.hidePhone}>{c.registration || <span className="muted">Not chosen</span>}</td>
                  <td className={`num ${s.hidePhone}`}>{num(c.est_hours)}{c.flown_hours != null && <span className="muted small" style={{ display: 'block' }}>flown {num(c.flown_hours)}</span>}</td>
                  <td className="num">{money(c.quoted_total)}</td>
                  <td><span className={`badge ${c.status === 'invoiced' ? 'success' : c.status === 'flown' ? 'warn' : ''}`}>{STATUS[c.status]}</span></td>
                  <td className={`wrap ${s.rowActions}`}><div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
                    {(c.status === 'quote' || c.status === 'booked') && <button className="small" onClick={() => setForm({ kind: 'charters', row: c })} aria-label={`Edit charter ${c.number}`}>Edit</button>}
                    {c.status === 'quote' && <button className="small" disabled={busy} aria-label={`Book charter ${c.number}`} onClick={() => act(() => call('field', 'set_charter_status', { p_id: c.id, p_status: 'booked' }), 'Charter booked')}>Book</button>}
                    {c.status === 'booked' && <button className="small" onClick={() => setForm({ kind: 'flights', row: { charter_id: c.id, aircraft_id: c.aircraft_id, flight_date: c.depart_on <= today() ? c.depart_on : today(), passengers: c.passengers ?? '' } })}>Log flight</button>}
                    {c.status === 'flown' && <button className="small" disabled={busy} aria-busy={busy} onClick={() => invoice(c)} aria-label={`Invoice charter ${c.number}`}>Invoice</button>}
                    {(c.status === 'quote' || c.status === 'booked') && <button className="small ghost danger" disabled={busy} aria-label={`Cancel charter ${c.number}`} onClick={async () => (await confirmDialog(`Cancel charter #${c.number}? It can’t be booked again.`)) && act(() => call('field', 'set_charter_status', { p_id: c.id, p_status: 'cancelled' }), 'Charter cancelled')}>Cancel</button>}
                  </div></td></tr>
              ))}</tbody>
            </table></div>
          ))}

          {tab === 'flights' && (data.flights.length === 0 ? <div className="card"><EmptyState icon="field" title="No flights logged" line="Each flight adds its hours and cycles to the aircraft, so maintenance due stays right." action={{ label: 'Log a flight', onClick: () => setForm({ kind: 'flights' }) }} /></div> : (
            <div className="card table-wrap"><table>
              <thead><tr><th>Date</th><th>Aircraft</th><th>From</th><th>To</th><th className="num">Block h</th><th className={`num ${s.hidePhone}`}>Air h</th><th className={`num ${s.hidePhone}`}>Cycles</th><th className={s.hidePhone}>Charter</th><th className={s.hidePhone}>Notes</th></tr></thead>
              <tbody>{data.flights.map((f: any) => (
                <tr key={f.id}><td>{formatDate(f.flight_date)}</td><td>{f.registration}</td><td>{f.from_place}</td><td>{f.to_place}</td><td className="num">{num(f.block_hours)}</td><td className={`num ${s.hidePhone}`}>{num(f.air_hours)}</td><td className={`num ${s.hidePhone}`}>{f.cycles}</td><td className={s.hidePhone}>{f.charter_number ? `#${f.charter_number}` : ''}</td><td className={`wrap ${s.hidePhone}`}>{f.notes}</td></tr>
              ))}</tbody>
            </table></div>
          ))}

          {tab === 'crew' && (
            <>
              <div className="card table-wrap"><table>
                <thead><tr><th>Crew</th><th className={s.hidePhone}>Role</th><th>Licence</th><th>Medical</th><th className="num">Flight h, 28 days</th><th className={`num ${s.hidePhone}`}>Flight h, 12 months</th><th className={s.hidePhone}>Last duty ended</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.crew.length === 0 ? <tr><td colSpan={8} className="muted">Add your pilots and cabin crew to log duty hours.</td></tr> : data.crew.map((c: any) => (
                  <tr key={c.id}><td><b>{c.name}</b>{!c.active && <span className="muted small"> (inactive)</span>}</td><td className={s.hidePhone}>{c.role}</td>
                    <td>{c.licence_no}{c.licence_expiry && <span className={`badge ${daysTo(c.licence_expiry) < 0 ? 'danger' : daysTo(c.licence_expiry) <= 30 ? 'warn' : ''}`} style={{ marginLeft: 4 }}>{daysTo(c.licence_expiry) < 0 ? 'Expired ' : 'Expires '}{formatDate(c.licence_expiry)}</span>}</td>
                    <td>{c.medical_expiry && <span className={`badge ${daysTo(c.medical_expiry) < 0 ? 'danger' : daysTo(c.medical_expiry) <= 30 ? 'warn' : ''}`}>{daysTo(c.medical_expiry) < 0 ? 'Expired ' : 'Expires '}{formatDate(c.medical_expiry)}</span>}</td>
                    <td className="num">{num(c.flight_28d)}{limits.max_flight_hours_28d && <span className="muted small"> / {num(limits.max_flight_hours_28d)}</span>}</td>
                    <td className={`num ${s.hidePhone}`}>{num(c.flight_year)}{limits.max_flight_hours_year && <span className="muted small"> / {num(limits.max_flight_hours_year)}</span>}</td>
                    <td className={s.hidePhone}>{c.last_duty_end ? when(c.last_duty_end) : ''}</td>
                    <td className={s.rowActions}><button className="small" onClick={() => setForm({ kind: 'crewmember', row: c })} aria-label={`Edit ${c.name}`}>Edit</button></td></tr>
                ))}</tbody>
              </table></div>
              <div><button className="small" onClick={() => setForm({ kind: 'crewmember' })}>Add a crew member</button></div>
              {data.duty.length > 0 && (
                <div className="card table-wrap"><table>
                  <thead><tr><th>Crew</th><th>Duty start</th><th>Duty end</th><th className="num">Flight h</th><th>Over limit</th></tr></thead>
                  <tbody>{data.duty.map((d: any) => (
                    <tr key={d.id}><td>{d.crew_name}</td><td>{when(d.duty_start)}</td><td>{when(d.duty_end)}</td><td className="num">{num(d.flight_hours)}</td>
                      <td className="wrap">{d.over_limit ? <><span className="badge danger">{d.over_limit}</span><span className="muted small" style={{ display: 'block' }}>Reason: {d.override_reason}</span></> : ''}</td></tr>
                  ))}</tbody>
                </table></div>
              )}
            </>
          )}

          {tab === 'limits' && <AirLimits limits={limits} onSaved={reload} />}
        </>
      )}

      {form?.kind === 'aircraft' && (
        <QuickForm title={form.row ? form.row.registration : 'Add an aircraft'} okText="Aircraft saved" onClose={close} onSaved={saved} initial={form.row || { status: 'active' }}
          fields={[
            { key: 'registration', label: 'Registration', required: true }, { key: 'type', label: 'Type', hint: 'For example King Air 350' },
            { key: 'serial_no', label: 'Serial number' }, { key: 'year', label: 'Year', type: 'number' }, { key: 'seats', label: 'Passenger seats', type: 'number' },
            { key: 'base', label: 'Home base' },
            { key: 'total_hours', label: 'Total hours now', type: 'number', hint: form.row ? 'Can only go up. Flights add to it.' : undefined },
            { key: 'total_cycles', label: 'Total cycles now', type: 'number' },
            { key: 'hourly_rate', label: 'Charter rate per hour', type: 'number' },
            { key: 'status', label: 'Status', type: 'select', required: true, options: [{ value: 'active', label: 'Active' }, { value: 'maintenance', label: 'In maintenance' }, { value: 'retired', label: 'Retired' }] },
            { key: 'notes', label: 'Notes', type: 'textarea' }
          ]}
          submit={(v) => call('field', 'save_aircraft', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
      {form?.kind === 'maint' && (
        <QuickForm title={form.row ? form.row.title : 'Add a maintenance item'} okText="Item saved" onClose={close} onSaved={saved} initial={form.row}
          intro={<p className="muted small">Enter the intervals from your approved maintenance programme. It is due at whichever comes first.</p>}
          fields={[
            { key: 'aircraft_id', label: 'Aircraft', type: 'select', options: aircraft, required: true }, { key: 'title', label: 'Check or part', required: true },
            { key: 'every_hours', label: 'Every flight hours', type: 'number' }, { key: 'every_cycles', label: 'Every cycles', type: 'number' }, { key: 'every_months', label: 'Every months', type: 'number' },
            { key: 'last_done_on', label: 'Last done on', type: 'date' }, { key: 'last_done_hours', label: 'Aircraft hours when last done', type: 'number' }, { key: 'last_done_cycles', label: 'Cycles when last done', type: 'number' },
            { key: 'notes', label: 'Notes', type: 'textarea' }
          ]}
          submit={(v) => call('field', 'save_maint_item', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
      {form?.kind === 'charters' && (
        <QuickForm title={form.row ? `Charter #${form.row.number}` : 'New charter quote'} okText="Charter saved" onClose={close} onSaved={saved} initial={form.row || { depart_on: today(), bill_on: 'actual' }}
          fields={[
            { key: 'customer_id', label: 'Customer', type: 'select', options: customers, required: true },
            { key: 'aircraft_id', label: 'Aircraft', type: 'select', options: aircraft },
            { key: 'route', label: 'Route', required: true, hint: 'For example KHI to ISB and back' },
            { key: 'depart_on', label: 'Departure date', type: 'date', required: true }, { key: 'passengers', label: 'Passengers', type: 'number' },
            { key: 'est_hours', label: 'Estimated flight hours', type: 'number', required: true },
            { key: 'hourly_rate', label: 'Rate per hour', type: 'number', hint: 'Empty uses the aircraft rate' },
            { key: 'fees', label: 'Landing, handling and other fees', type: 'number' },
            { key: 'bill_on', label: 'Invoice on', type: 'select', required: true, options: [{ value: 'actual', label: 'Actual block hours flown' }, { value: 'quoted', label: 'Quoted hours (fixed price)' }] },
            { key: 'notes', label: 'Notes', type: 'textarea' }
          ]}
          submit={(v) => call('field', 'save_charter', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
      {form?.kind === 'flights' && (
        <QuickForm title="Log a flight" okText="Flight logged" onClose={close} onSaved={saved} initial={{ flight_date: today(), cycles: 1, ...(form.row || {}) }}
          fields={[
            { key: 'aircraft_id', label: 'Aircraft', type: 'select', options: aircraft, required: true },
            { key: 'charter_id', label: 'Charter', type: 'select', options: booked },
            { key: 'flight_date', label: 'Date', type: 'date', required: true },
            { key: 'from_place', label: 'From' }, { key: 'to_place', label: 'To' },
            { key: 'block_hours', label: 'Block hours', type: 'number', required: true },
            { key: 'air_hours', label: 'Air hours', type: 'number', hint: 'Added to the aircraft total. Empty uses block hours.' },
            { key: 'cycles', label: 'Cycles (landings)', type: 'number' }, { key: 'passengers', label: 'Passengers', type: 'number' },
            { key: 'notes', label: 'Notes or defects', type: 'textarea' }
          ]}
          submit={(v) => call('field', 'log_flight', { p_data: asText(v) })} />
      )}
      {form?.kind === 'crewmember' && (
        <QuickForm title={form.row ? form.row.name : 'Add a crew member'} okText="Crew saved" onClose={close} onSaved={saved} initial={form.row || { role: 'pilot', active: true }}
          fields={[
            { key: 'name', label: 'Name', required: true },
            { key: 'role', label: 'Role', type: 'select', required: true, options: ['captain', 'pilot', 'cabin', 'engineer', 'other'].map((r) => ({ value: r, label: r[0].toUpperCase() + r.slice(1) })) },
            { key: 'licence_no', label: 'Licence number' }, { key: 'licence_expiry', label: 'Licence expires', type: 'date' }, { key: 'medical_expiry', label: 'Medical expires', type: 'date' },
            { key: 'active', label: 'Active', type: 'checkbox' }
          ]}
          submit={(v) => call('field', 'save_crew', { p_id: form.row?.id || null, p_data: asText(v) })} />
      )}
      {form?.kind === 'crew' && <DutyForm crew={crewOpts} flights={flightOpts} onClose={close} onSaved={saved} />}
    </div>
  );
}

function DutyForm({ crew, flights, onClose, onSaved }: { crew: any[]; flights: any[]; onClose: () => void; onSaved: () => void }) {
  const [warn, setWarn] = useState('');
  return (
    <QuickForm title="Log crew duty" okText="Duty logged" onClose={onClose} onSaved={onSaved}
      intro={warn ? <p className="error" role="alert">{warn}</p> : null}
      fields={[
        { key: 'crew_id', label: 'Crew member', type: 'select', options: crew, required: true },
        { key: 'flight_id', label: 'Flight', type: 'select', options: flights },
        { key: 'duty_start', label: 'Duty started', type: 'datetime-local', required: true },
        { key: 'duty_end', label: 'Duty ended', type: 'datetime-local', required: true },
        { key: 'flight_hours', label: 'Flight hours in this duty', type: 'number' },
        { key: 'override_reason', label: 'Reason for going over a limit', hint: 'Only needed if the duty goes over your limits' },
        { key: 'notes', label: 'Notes', type: 'textarea' }
      ]}
      submit={async (v) => {
        try {
          return await call('field', 'log_crew_duty', { p_data: { ...asText(v), duty_start: isoLocal(v.duty_start), duty_end: isoLocal(v.duty_end) } });
        } catch (err: any) {
          if (/Over your limits/.test(err.message)) setWarn(err.message);
          throw err;
        }
      }} />
  );
}

function AirLimits({ limits, onSaved }: { limits: any; onSaved: () => void }) {
  const [f, setF] = useState<any>({
    max_duty_hours_day: limits.max_duty_hours_day ?? '', max_flight_hours_28d: limits.max_flight_hours_28d ?? '',
    max_flight_hours_year: limits.max_flight_hours_year ?? '', min_rest_hours: limits.min_rest_hours ?? ''
  });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  return (
    <form className="card stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
      try { await call('field', 'save_air_settings', { p_data: asText(f) }); toast.success('Limits saved'); onSaved(); }
      catch (err: any) { toast.error('Could not save the limits', { detail: err.message }); }
    }); }}>
      <div><h2>Crew duty limits</h2><p className="muted">Enter the flight and duty time limits from your operations manual and your aviation authority. Duty that goes over, or a crew member with an expired licence or medical, needs a reason and is flagged. Leave a box empty for no limit.</p></div>
      <div className="form-grid">
        <label>Most duty hours in one duty<input type="number" inputMode="decimal" min="0" step="0.25" value={f.max_duty_hours_day} onChange={set('max_duty_hours_day')} /></label>
        <label>Most flight hours in 28 days<input type="number" inputMode="decimal" min="0" step="0.5" value={f.max_flight_hours_28d} onChange={set('max_flight_hours_28d')} /></label>
        <label>Most flight hours in 12 months<input type="number" inputMode="decimal" min="0" step="1" value={f.max_flight_hours_year} onChange={set('max_flight_hours_year')} /></label>
        <label>Least rest before a duty (hours)<input type="number" inputMode="decimal" min="0" step="0.25" value={f.min_rest_hours} onChange={set('min_rest_hours')} /></label>
      </div>
      <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save limits'}</button></div>
    </form>
  );
}
