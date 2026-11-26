import { FormEvent, Fragment, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import FieldNav from '@/components/FieldNav';
import Modal from '@/components/Modal';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Vehicles() {
  return <AppShell><VehiclesApp /></AppShell>;
}

const KINDS = ['van', 'truck', 'car', 'motorbike', 'bicycle', 'other'];
const daysTo = (d: string | null) => (d ? Math.round((new Date(`${d}T00:00:00`).getTime() - new Date(`${today()}T00:00:00`).getTime()) / 86400000) : null);

// The things that need doing soon, in plain words
function dueFlags(v: any) {
  const flags: { text: string; tone: string }[] = [];
  const check = (label: string, d: string | null) => {
    const n = daysTo(d);
    if (n == null) return;
    if (n < 0) flags.push({ text: `${label} overdue`, tone: 'danger' });
    else if (n <= 30) flags.push({ text: `${label} in ${n} days`, tone: 'warn' });
  };
  check('Insurance', v.insurance_expiry);
  check('Inspection', v.inspection_due);
  check('Service', v.next_service_date);
  if (v.next_service_km != null) {
    const left = Number(v.next_service_km) - Number(v.odometer_km);
    if (left <= 0) flags.push({ text: 'Service due by km', tone: 'danger' });
    else if (left <= 1000) flags.push({ text: `Service in ${left.toLocaleString()} km`, tone: 'warn' });
  }
  return flags;
}

function VehiclesApp() {
  const { data, error, reload } = useRpc<any>('field', 'vehicles_overview');
  const [editing, setEditing] = useState<any>(null);
  const [logging, setLogging] = useState<any>(null);
  const [open, setOpen] = useState('');
  const [show, setShow] = useState<'all' | 'due' | 'active' | 'in_workshop' | 'retired'>('all');
  const [search, setSearch] = useState('');

  const vehicles: any[] = data?.vehicles || [];
  const due = vehicles.filter((v) => v.status !== 'retired' && dueFlags(v).length);
  const overdue = due.filter((v) => dueFlags(v).some((f) => f.tone === 'danger'));
  const countOf = (key: string) => (key === 'all' ? vehicles.length : key === 'due' ? due.length : vehicles.filter((v) => v.status === key).length);
  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return vehicles.filter((v) => (show === 'all' || (show === 'due' ? due.includes(v) : v.status === show))
      && (!q || [v.registration, v.make_model, v.driver].some((x) => String(x || '').toLowerCase().includes(q))));
  }, [vehicles, show, search]);
  const clear = () => { setShow('all'); setSearch(''); };
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div><h1>Vehicles</h1><p className="muted">Every van and truck, who drives it, and when its service, inspection and insurance are due.</p></div>
        <button className="primary" onClick={() => setEditing({})}>Add a vehicle</button>
      </div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : vehicles.length === 0 ? (
        <div className="card"><EmptyState icon="field" title="No vehicles yet" line="Add your fleet to track services, inspections and insurance." action={{ label: 'Add a vehicle', onClick: () => setEditing({}) }} /></div>
      ) : (
        <>
          <div className={s.tiles}>
            <Stat label="Need attention" value={<span className={s.num}>{due.length}</span>} note={overdue.length ? `${overdue.length} overdue` : due.length ? 'Due within 30 days' : 'Nothing due soon'} tone={overdue.length ? 'bad' : due.length ? 'warn' : 'good'} />
            <Stat label="Active" value={<span className={s.num}>{countOf('active')}</span>} />
            <Stat label="In the workshop" value={<span className={s.num}>{countOf('in_workshop')}</span>} />
            <Stat label="Upkeep, last 12 months" value={<span className={s.num}>{money(vehicles.reduce((sum, v) => sum + Number(v.cost_12m), 0))}</span>} />
          </div>
          {due.length > 0 && (
            <div className={`${s.attention} ${overdue.length ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
              <Icon name="warn" size={16} />
              <span>
                <strong>{overdue.length ? `${overdue.length} ${overdue.length === 1 ? 'vehicle is' : 'vehicles are'} overdue` : `${due.length} ${due.length === 1 ? 'vehicle needs' : 'vehicles need'} attention soon`}</strong>
                {due.slice(0, 3).map((v) => `${v.registration}: ${dueFlags(v).map((f) => f.text).join(', ')}`).join(' · ')}{due.length > 3 ? ` · and ${due.length - 3} more` : ''}
              </span>
              <button type="button" className="small" onClick={() => setShow('due')}>Show them</button>
            </div>
          )}
          <div className={s.toolbar} role="search" aria-label="Find vehicles">
            <input type="search" aria-label="Search vehicles" placeholder="Search by registration, model or driver" value={search} onChange={(e) => setSearch(e.target.value)} />
            <div className={s.segWrap}>
              <Segmented label="Show vehicles" value={show} onChange={setShow} options={[
                { value: 'all', label: `All (${countOf('all')})` }, { value: 'due', label: `Need attention (${countOf('due')})` },
                { value: 'active', label: `Active (${countOf('active')})` }, { value: 'in_workshop', label: `Workshop (${countOf('in_workshop')})` },
                { value: 'retired', label: `Retired (${countOf('retired')})` }
              ]} />
            </div>
            {(show !== 'all' || search) && <button type="button" className="small ghost" onClick={clear}>Clear filters</button>}
            <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'vehicle' : 'vehicles'}</span>
          </div>
          {shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="No vehicles match" line="Try another word or show every vehicle." action={{ label: 'Clear filters', onClick: clear }} /></div>
          ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Vehicle</th><th className={s.hidePhone}>Driver</th><th className={`num ${s.hidePhone}`}>Odometer</th><th className={s.hidePhone}>Next service</th><th className={s.hidePhone}>Inspection</th><th className={s.hidePhone}>Insurance</th><th>Needs</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{shown.map((v) => (
                <Fragment key={v.id}>
                  <tr>
                    <td><b>{v.registration}</b><span className="muted small" style={{ display: 'block' }}>{[v.make_model, v.year, v.kind].filter(Boolean).join(' · ')}{v.status !== 'active' ? ` · ${v.status === 'in_workshop' ? 'In the workshop' : 'Retired'}` : ''}</span></td>
                    <td className={s.hidePhone}>{v.driver || <span className="muted">Unassigned</span>}</td>
                    <td className={`num ${s.hidePhone}`}>{Number(v.odometer_km).toLocaleString()} km</td>
                    <td className={`${s.hidePhone} ${s.num}`}>{v.next_service_date ? formatDate(v.next_service_date) : ''}{v.next_service_km ? <span className="muted small" style={{ display: 'block' }}>or {Number(v.next_service_km).toLocaleString()} km</span> : null}{!v.next_service_date && !v.next_service_km && <span className="muted">No interval</span>}</td>
                    <td className={`${s.hidePhone} ${s.num}`}>{v.inspection_due ? formatDate(v.inspection_due) : <span className="muted">Not set</span>}</td>
                    <td className={`${s.hidePhone} ${s.num}`}>{v.insurance_expiry ? formatDate(v.insurance_expiry) : <span className="muted">Not set</span>}</td>
                    <td>{v.status === 'retired' ? null : (dueFlags(v).length ? dueFlags(v).map((f) => <span key={f.text} className={`badge ${f.tone}`} style={{ marginRight: 4 }}>{f.tone === 'danger' ? '! ' : ''}{f.text}</span>) : <span className="muted small">Nothing due</span>)}</td>
                    <td className={`wrap ${s.rowActions}`}><div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
                      <button className="small" onClick={() => setLogging(v)} aria-label={`Log work on ${v.registration}`}>Log work</button>
                      <button className="small" onClick={() => setEditing(v)} aria-label={`Edit ${v.registration}`}>Edit</button>
                      <button className="small" aria-expanded={open === v.id} onClick={() => setOpen(open === v.id ? '' : v.id)} aria-label={`History of ${v.registration}`}>History</button>
                    </div></td>
                  </tr>
                  {open === v.id && (
                    <tr><td colSpan={8}>
                      {v.history.length === 0 ? <span className="muted">No work logged yet.</span> : (
                        <table><thead><tr><th>Date</th><th>Work</th><th className="num">Odometer</th><th>Details</th><th className="num">Cost</th></tr></thead>
                          <tbody>{v.history.map((h: any) => (
                            <tr key={h.id}><td>{formatDate(h.service_date)}</td><td>{h.kind}</td><td className="num">{h.odometer_km != null ? Number(h.odometer_km).toLocaleString() : ''}</td><td className="wrap">{h.description}</td><td className="num">{h.cost != null ? money(h.cost) : ''}</td></tr>
                          ))}</tbody></table>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}</tbody>
            </table>
          </div>
          )}
        </>
      )}
      {editing && data && <VehicleForm v={editing} technicians={data.technicians} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {logging && <LogForm v={logging} onClose={() => setLogging(null)} onSaved={() => { setLogging(null); reload(); }} />}
    </div>
  );
}

function VehicleForm({ v, technicians, onClose, onSaved }: { v: any; technicians: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({
    registration: v.registration || '', make_model: v.make_model || '', year: v.year ?? '', kind: v.kind || 'van', technician_id: v.technician_id || '',
    odometer_km: v.odometer_km ?? '', insurance_expiry: v.insurance_expiry || '', inspection_due: v.inspection_due || '',
    service_every_km: v.service_every_km ?? '', service_every_months: v.service_every_months ?? '', status: v.status || 'active', notes: v.notes || ''
  });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('field', 'save_vehicle', { p_id: v.id || null, p_data: Object.fromEntries(Object.entries(f).map(([k, val]) => [k, String(val)])) });
        toast.success(v.id ? 'Vehicle saved' : 'Vehicle added');
        onSaved();
      } catch (err: any) {
        toast.error('Could not save the vehicle', { detail: err.message });
      }
    });
  };
  return (
    <Modal title={v.id ? v.registration : 'Add a vehicle'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Registration<input required value={f.registration} onChange={set('registration')} /></label>
          <label>Make and model<input value={f.make_model} onChange={set('make_model')} /></label>
          <label>Year<input type="number" min="1950" max="2100" value={f.year} onChange={set('year')} inputMode="numeric" /></label>
          <label>Kind<select value={f.kind} onChange={set('kind')}>{KINDS.map((k) => <option key={k} value={k}>{k[0].toUpperCase() + k.slice(1)}</option>)}</select></label>
          <label>Driver<select value={f.technician_id} onChange={set('technician_id')}><option value="">Unassigned</option>{technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
          <label>Odometer km<input type="number" min="0" value={f.odometer_km} onChange={set('odometer_km')} inputMode="numeric" /></label>
          <label>Service every km<input type="number" min="1" value={f.service_every_km} onChange={set('service_every_km')} inputMode="numeric" /></label>
          <label>Service every months<input type="number" min="1" max="60" value={f.service_every_months} onChange={set('service_every_months')} inputMode="numeric" /></label>
          <label>Inspection due<input type="date" value={f.inspection_due} onChange={set('inspection_due')} /></label>
          <label>Insurance expires<input type="date" value={f.insurance_expiry} onChange={set('insurance_expiry')} /></label>
          <label>Status<select value={f.status} onChange={set('status')}><option value="active">Active</option><option value="in_workshop">In the workshop</option><option value="retired">Retired</option></select></label>
        </div>
        <label>Notes<textarea rows={2} value={f.notes} onChange={set('notes')} /></label>
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function LogForm({ v, onClose, onSaved }: { v: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({ date: today(), odometer: v.odometer_km ?? '', kind: 'service', description: '', cost: '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('field', 'log_vehicle_service', { p_vehicle: v.id, p_date: f.date, p_odometer: f.odometer === '' ? null : Number(f.odometer), p_kind: f.kind,
          p_description: f.description, p_cost: f.cost === '' ? null : Number(f.cost) });
        toast.success('Work logged');
        onSaved();
      } catch (err: any) {
        toast.error('Could not log the work', { detail: err.message });
      }
    });
  };
  return (
    <Modal title={`Log work on ${v.registration}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Date<input type="date" max={today()} value={f.date} onChange={set('date')} /></label>
          <label>Work<select value={f.kind} onChange={set('kind')}><option value="service">Service</option><option value="repair">Repair</option><option value="tyres">Tyres</option><option value="inspection">Inspection</option><option value="other">Other</option></select></label>
          <label>Odometer km<input type="number" min="0" value={f.odometer} onChange={set('odometer')} inputMode="numeric" /></label>
          <label>Cost<input type="number" min="0" step="0.01" inputMode="decimal" value={f.cost} onChange={set('cost')} /></label>
        </div>
        <label>What was done<textarea rows={2} value={f.description} onChange={set('description')} /></label>
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
