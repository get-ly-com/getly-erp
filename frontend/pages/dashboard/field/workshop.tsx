import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import s from '@/styles/field.module.css';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Workshop() {
  return <AppShell><VehiclesApp /></AppShell>;
}

const km = (n: any) => (n === null || n === undefined || n === '' ? '' : `${Number(n).toLocaleString()} km`);
const name = (v: any) => [v.year, v.make, v.model].filter(Boolean).join(' ');

function VehiclesApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [list, setList] = useState<any[] | null>(null);
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [dueOnly, setDueOnly] = useState(false);

  const load = async (q = search) => {
    try {
      setList(await rpc<any[]>('field', 'workshop_list_vehicles', { p_search: q || null }));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { const t = setTimeout(() => load(search), 250); return () => clearTimeout(t); }, [search]);

  const due = (list || []).filter((v) => v.service_due);
  const shown = dueOnly ? due : list || [];

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Workshop vehicles</h1>
          <p className="muted">Every car by plate or VIN: who owns it, every job, part and invoice, odometer readings and when the next service is due.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Add vehicle</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {list && due.length > 0 && (
        <div className={s.attention} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>{due.length} {due.length === 1 ? 'vehicle is' : 'vehicles are'} due a service</strong>
            {due.filter((v) => !v.reminded_at).length ? `${due.filter((v) => !v.reminded_at).length} not reminded yet. Open one to send the owner a reminder.` : 'Every owner has been reminded.'}
          </span>
          {!dueOnly && <button type="button" className="small" onClick={() => setDueOnly(true)}>Show them</button>}
        </div>
      )}

      <div className={s.toolbar} role="search" aria-label="Find vehicles">
        <input type="search" placeholder="Plate, VIN, owner or model" value={search} onChange={(e) => setSearch(e.target.value)} style={{ fontSize: 16 }} aria-label="Find a vehicle" />
        <div className={s.segWrap}>
          <Segmented label="Show vehicles" value={dueOnly ? 'due' : 'all'} onChange={(v) => setDueOnly(v === 'due')}
            options={[{ value: 'all', label: `All (${(list || []).length})` }, { value: 'due', label: `Service due (${due.length})` }]} />
        </div>
        {(dueOnly || search) && <button type="button" className="small ghost" onClick={() => { setDueOnly(false); setSearch(''); }}>Clear filters</button>}
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{list ? `${shown.length} ${shown.length === 1 ? 'vehicle' : 'vehicles'}` : 'Loading vehicles'}</span>
      </div>

      {!list ? (error ? null : <SkeletonTable rows={6} columns={6} />) : list.length === 0 && !search ? (
        <div className="card"><EmptyState icon="field" title="No vehicles yet" line="Add a car by its plate, link it to the customer, then put jobs on it. Its whole history builds up here." action={canEdit ? { label: 'Add vehicle', onClick: () => setEditing({}) } : undefined} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No vehicles match" line={search ? `Nothing for “${search}”.` : 'No vehicle is due a service.'}
          action={canEdit && search ? { label: `Add ${search.toUpperCase()}`, onClick: () => setEditing({ plate: search }) } : { label: 'Clear filters', onClick: () => { setDueOnly(false); setSearch(''); } }}
          secondary={canEdit && search ? { label: 'Clear filters', onClick: () => { setDueOnly(false); setSearch(''); } } : undefined} /></div>
      ) : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Plate</th><th className={s.hidePhone}>Vehicle</th><th className={s.hidePhone}>Owner</th><th className={`num ${s.hidePhone}`}>Odometer</th><th className={s.hidePhone}>Last service</th><th>Next service</th><th className={`num ${s.hidePhone}`}>Jobs</th></tr></thead>
          <tbody>
            {shown.map((v) => (
              <tr key={v.id} onClick={() => setOpenId(v.id)} style={{ cursor: 'pointer' }}>
                <td><button type="button" className={s.linkButton} onClick={() => setOpenId(v.id)} style={{ fontWeight: 700, letterSpacing: 1 }} aria-label={`Open ${v.plate}`}>{v.plate}</button>
                  <div className={`muted ${s.phoneOnly}`} style={{ fontSize: 12 }}>{name(v)}</div></td>
                <td className={s.hidePhone}>{name(v) || <span className="muted">Not set</span>}{v.vin && <div className="muted" style={{ fontSize: 12 }}>{v.vin}</div>}</td>
                <td className={s.hidePhone}>{v.customer_name || v.owner_name || <span className="muted">No owner</span>}</td>
                <td className={`num ${s.hidePhone}`}>{km(v.odometer_km)}</td>
                <td className={s.hidePhone}>{v.last_service_on ? formatDate(v.last_service_on) : ''}{v.last_service_km ? <div className="muted">{km(v.last_service_km)}</div> : null}</td>
                <td>
                  {v.next_service_on || v.next_service_km ? <>{v.next_service_on ? formatDate(v.next_service_on) : ''}{v.next_service_km ? <div className="muted">{km(v.next_service_km)}</div> : null}</> : <span className="muted">No interval</span>}
                  {v.service_due && <div><span className="badge due">{v.reminded_at ? 'Service due, reminded' : 'Service due'}</span></div>}
                </td>
                <td className={`num ${s.hidePhone}`}>{v.jobs}</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}

      {openId && <VehicleDrawer id={openId} canEdit={canEdit} onClose={() => setOpenId(null)} onEdit={(v) => setEditing(v)} onChanged={() => load()} />}
      {editing && <VehicleForm vehicle={editing} onClose={() => setEditing(null)} onSaved={(v) => { setEditing(null); load(); setOpenId(v.id); }} />}
    </div>
  );
}

function VehicleDrawer({ id, canEdit, onClose, onEdit, onChanged }: { id: string; canEdit: boolean; onClose: () => void; onEdit: (v: any) => void; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const [h, setH] = useState<any>(null);
  const [error, setError] = useState('');
  const [link, setLink] = useState({ job: '', odometer: '' });

  const load = async () => {
    try { setH(await rpc('field', 'workshop_vehicle_history', { p_vehicle: id })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [id]);

  const v = h?.vehicle;
  const linkJob = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('field', 'workshop_link_job', { p_job: link.job, p_vehicle: id, p_odometer: link.odometer ? Number(link.odometer) : null });
        toast.success('Job put on this vehicle');
        setLink({ job: '', odometer: '' });
        await load();
        onChanged();
      } catch (err: any) { setError(err.message); }
    });
  };
  const reminded = () => run(async () => {
    try { await rpc('field', 'workshop_reminded', { p_vehicle: id }); toast.success('Marked as reminded'); await load(); onChanged(); } catch (err: any) { setError(err.message); }
  });
  const phone = (v?.customer_phone || '').replace(/[^\d+]/g, '');
  const message = v ? `Hello ${v.customer_name || v.owner_name || ''}, your ${name(v) || 'vehicle'} (${v.plate}) is due for its service${v.next_service_on ? ` on ${formatDate(v.next_service_on)}` : ''}${v.next_service_km ? ` or at ${km(v.next_service_km)}` : ''}. Reply to book a time.` : '';

  return (
    <Drawer open title={v ? v.plate : 'Vehicle'} subtitle={v ? name(v) : ''} onClose={onClose} width={640}
      footer={v && canEdit ? <button onClick={() => onEdit(v)}>Edit vehicle</button> : undefined}>
      <ErrorNotice message={error} onRetry={load} />
      {!h ? <SkeletonTable rows={5} columns={3} /> : (
        <div className="stack">
          <div className="stats">
            <div className="card"><span className="stat-label">Owner</span><span className="stat-value" style={{ fontSize: 18 }}>{v.customer_name || v.owner_name || 'Not set'}</span><span className="muted">{v.customer_phone || v.customer_email || ''}</span></div>
            <div className="card"><span className="stat-label">Odometer</span><span className="stat-value" style={{ fontSize: 18 }}>{km(v.odometer_km) || 'Not read'}</span><span className="muted">{h.readings.length} readings</span></div>
            <div className="card"><span className="stat-label">Spent here</span><span className="stat-value" style={{ fontSize: 18 }}>{money(h.spent)}</span><span className="muted">{h.jobs.length} jobs</span></div>
          </div>

          <div className="card stack">
            <h3>Next service</h3>
            {v.next_service_on || v.next_service_km ? (
              <p>{v.next_service_on ? formatDate(v.next_service_on) : ''}{v.next_service_on && v.next_service_km ? ' or ' : ''}{v.next_service_km ? km(v.next_service_km) : ''}, whichever comes first. {v.service_due && <span className="badge due">Due</span>}</p>
            ) : <p className="muted">Set a service interval (km or months) to get reminders.</p>}
            {v.service_due && canEdit && (
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                {phone && <a className="button small" href={`https://wa.me/${phone.replace(/^\+/, '')}?text=${encodeURIComponent(message)}`} target="_blank" rel="noreferrer">WhatsApp reminder</a>}
                {v.customer_email && <a className="button small" href={`mailto:${v.customer_email}?subject=${encodeURIComponent(`Service due: ${v.plate}`)}&body=${encodeURIComponent(message)}`}>Email reminder</a>}
                <button className="small" disabled={busy} onClick={reminded}>{v.reminded_at ? `Reminded ${formatDate(v.reminded_at)}` : 'Mark as reminded'}</button>
              </div>
            )}
          </div>

          {canEdit && (
            <form onSubmit={linkJob} className="card stack">
              <h3>Put a job on this vehicle</h3>
              {h.open_jobs.length ? (
                <div className="form-grid" style={{ alignItems: 'end' }}>
                  <label>Open job<select required value={link.job} onChange={(e) => setLink({ ...link, job: e.target.value })}>
                    <option value="">Choose a job</option>
                    {h.open_jobs.map((j: any) => <option key={j.id} value={j.id}>#{j.number} {j.title}</option>)}
                  </select></label>
                  <label>Odometer now<input type="number" min={v.odometer_km || 0} step={1} value={link.odometer} onChange={(e) => setLink({ ...link, odometer: e.target.value })} placeholder={v.odometer_km ? String(v.odometer_km) : 'km'} /></label>
                  <button disabled={busy}>Link job</button>
                </div>
              ) : <p className="muted">No open jobs without a vehicle. <Link href="/dashboard/field?new=1">Create a job</Link>, then link it here.</p>}
              <p className="muted" style={{ fontSize: 13 }}>When the job is completed, the last service and next due date move on by themselves.</p>
            </form>
          )}

          <div className="stack">
            <h3>History</h3>
            {h.jobs.length === 0 ? <p className="muted">No jobs on this vehicle yet.</p> : h.jobs.map((j: any) => (
              <div key={j.id} className="card stack" style={{ gap: 6 }}>
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                  <Link href={`/dashboard/field/jobs/${j.id}`} style={{ fontWeight: 600, marginRight: 'auto' }}>#{j.number} {j.title}</Link>
                  <span className={`badge ${j.status}`}>{j.status.replace('_', ' ')}</span>
                </div>
                <div className="muted" style={{ fontSize: 13 }}>
                  {formatDate(j.completed_at || j.created_at)}{j.odometer_km ? ` · ${km(j.odometer_km)}` : ''}{j.technician ? ` · ${j.technician}` : ''}{j.labour_minutes ? ` · ${Math.round(j.labour_minutes / 6) / 10} h labour` : ''}
                </div>
                {j.work_summary && <div>{j.work_summary}</div>}
                {j.parts.length > 0 && <div style={{ fontSize: 13 }}>Parts: {j.parts.map((p: any) => `${p.quantity} × ${p.name || p.sku || 'part'}`).join(', ')}</div>}
                {j.invoice_id && <div style={{ fontSize: 13 }}>Invoice <Link href={`/dashboard/accounting/invoice/${j.invoice_id}`}>{j.invoice_number}</Link> · {money(j.invoice_amount)} <span className={`badge ${j.invoice_status}`}>{j.invoice_status}</span></div>}
              </div>
            ))}
          </div>

          {h.readings.length > 0 && (
            <div className="stack">
              <h3>Odometer readings</h3>
              <div className="table-wrap"><table>
                <tbody>{h.readings.map((r: any, i: number) => <tr key={i}><td>{formatDate(r.read_on)}</td><td style={{ textAlign: 'right' }}>{km(r.odometer_km)}</td><td className="muted">{r.job_id ? 'At a job' : 'Entered by hand'}</td></tr>)}</tbody>
              </table></div>
            </div>
          )}
        </div>
      )}
    </Drawer>
  );
}

function VehicleForm({ vehicle, onClose, onSaved }: { vehicle: any; onClose: () => void; onSaved: (v: any) => void }) {
  const { busy, run } = useSubmit();
  const [customers, setCustomers] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({
    plate: vehicle.plate || '', vin: vehicle.vin || '', make: vehicle.make || '', model: vehicle.model || '', year: vehicle.year || '', colour: vehicle.colour || '',
    customer_id: vehicle.customer_id || '', owner_name: vehicle.owner_name || '', owner_phone: vehicle.owner_phone || '', odometer_km: vehicle.id ? '' : '',
    service_every_km: vehicle.service_every_km || '', service_every_months: vehicle.service_every_months || '', last_service_on: vehicle.last_service_on || '', last_service_km: vehicle.last_service_km || '', notes: vehicle.notes || ''
  });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  useEffect(() => { api.get('/api/accounting/customers').then((l: any) => setCustomers(l || [])).catch(() => setCustomers([])); }, []);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const v = await rpc('field', 'workshop_save_vehicle', { p_id: vehicle.id || null, p_data: form });
        toast.success(vehicle.id ? 'Vehicle saved' : `${v.plate} added`);
        onSaved(v);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={vehicle.id ? `Edit ${vehicle.plate}` : 'Add vehicle'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Number plate<input required maxLength={20} value={form.plate} onChange={(e) => set('plate', e.target.value.toUpperCase())} placeholder="LEA 1234" /></label>
          <label>VIN<input maxLength={20} value={form.vin} onChange={(e) => set('vin', e.target.value.toUpperCase())} placeholder="Optional" /></label>
          <label>Make<input maxLength={40} value={form.make} onChange={(e) => set('make', e.target.value)} placeholder="Toyota" /></label>
          <label>Model<input maxLength={60} value={form.model} onChange={(e) => set('model', e.target.value)} placeholder="Corolla" /></label>
          <label>Year<input type="number" min={1900} max={2100} value={form.year} onChange={(e) => set('year', e.target.value)} /></label>
          <label>Colour<input maxLength={30} value={form.colour} onChange={(e) => set('colour', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Customer
            <select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Not linked</option>
              {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          {!form.customer_id && <label>Owner name<input maxLength={120} value={form.owner_name} onChange={(e) => set('owner_name', e.target.value)} /></label>}
          <label>Owner phone<input maxLength={40} value={form.owner_phone} onChange={(e) => set('owner_phone', e.target.value)} placeholder="For reminders" /></label>
          <label>Odometer now<input type="number" min={0} step={1} value={form.odometer_km} onChange={(e) => set('odometer_km', e.target.value)} placeholder={vehicle.odometer_km ? `Last: ${vehicle.odometer_km}` : 'km'} /></label>
          <label>Service every (km)<input type="number" min={1} step={1} value={form.service_every_km} onChange={(e) => set('service_every_km', e.target.value)} placeholder="5000" /></label>
          <label>Service every (months)<input type="number" min={1} max={60} step={1} value={form.service_every_months} onChange={(e) => set('service_every_months', e.target.value)} placeholder="6" /></label>
          <label>Last service date<input type="date" value={form.last_service_on} onChange={(e) => set('last_service_on', e.target.value)} /></label>
          <label>Last service km<input type="number" min={0} step={1} value={form.last_service_km} onChange={(e) => set('last_service_km', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 14 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
