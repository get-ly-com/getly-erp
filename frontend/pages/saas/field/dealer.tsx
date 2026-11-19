import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Dealer() {
  return <AppShell><DealerApp /></AppShell>;
}

export const carName = (v: any) => [v?.year, v?.make, v?.model, v?.variant].filter(Boolean).join(' ');
export const km = (n: any) => (n === null || n === undefined || n === '' ? '' : `${Number(n).toLocaleString()} km`);
const STATUS: Record<string, string> = { incoming: 'Trade-in due', in_stock: 'In stock', reserved: 'On a deal', sold: 'Sold' };
const BADGE: Record<string, string> = { incoming: 'pending', in_stock: 'active', reserved: 'booked', sold: 'completed' };
const DEAL: Record<string, string> = { draft: 'Open', invoiced: 'Invoiced', cancelled: 'Cancelled' };
const DRIVE: Record<string, string> = { booked: 'Booked', done: 'Done', no_show: 'No-show', cancelled: 'Cancelled' };
type Tab = 'stock' | 'deals' | 'drives' | 'settings';

function DealerApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('stock');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [drive, setDrive] = useState<any>(null);
  const [showSold, setShowSold] = useState(false);

  const load = async () => {
    try { setData(await rpc('field', 'dealer_overview', {})); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const vehicles: any[] = data?.vehicles || [];
  const live = vehicles.filter((v) => v.status === 'in_stock' || v.status === 'reserved');
  const sold = vehicles.filter((v) => v.status === 'sold');
  const shown = showSold ? vehicles : vehicles.filter((v) => v.status !== 'sold');
  const stockValue = live.reduce((t, v) => t + Number(v.total_cost || 0), 0);
  const profit = sold.reduce((t, v) => t + Number(v.profit || 0), 0);
  const aged = live.filter((v) => (v.days_in_stock || 0) > 60).length;

  const newDeal = (vehicleId?: string) => router.push(`/saas/field/deal${vehicleId ? `?vehicle=${vehicleId}` : ''}`);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Car sales</h1>
          <p className="muted">Every car by VIN with what it really cost you, trade-ins, deal sheets that become invoices, profit per car and test drives. Cars go on the workshop register for servicing.</p>
        </div>
        {canEdit && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button onClick={() => setDrive({})} disabled={live.length === 0}>Book a test drive</button>
            <button onClick={() => newDeal()} disabled={live.length === 0}>New deal</button>
            <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Add a car</button>
          </div>
        )}
      </div>
      {error && <p className="error">{error}</p>}

      <nav className="subnav" aria-label="Car sales">
        {([['stock', 'Stock'], ['deals', 'Deals'], ['drives', 'Test drives'], ['settings', 'Settings']] as const).map(([key, label]) => (
          <a key={key} href={`#${key}`} className={tab === key ? 'active' : ''} onClick={(e) => { e.preventDefault(); setTab(key); }}>{label}</a>
        ))}
      </nav>

      {!data ? (error ? null : <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={8} /></>) : tab === 'stock' ? (
        vehicles.length === 0 ? (
          <EmptyState icon="inventory" title="Add your first car" line="Enter the VIN, make, model, mileage and what you paid. Add reconditioning costs as you spend them, and the profit works itself out when it sells."
            action={canEdit ? { label: 'Add a car', onClick: () => setEditing({}) } : undefined} />
        ) : (
          <>
            <div className="stats">
              <div className="card"><span className="stat-label">Cars for sale</span><span className="stat-value">{live.length}</span><span className="muted">{live.filter((v) => v.status === 'reserved').length} on a deal</span></div>
              <div className="card"><span className="stat-label">Money in stock</span><span className="stat-value">{money(stockValue)}</span><span className="muted">Purchase plus reconditioning</span></div>
              <div className="card"><span className="stat-label">Over 60 days</span><span className="stat-value">{aged}</span><span className="muted">{aged ? 'Think about the price' : 'Nothing standing still'}</span></div>
              <div className="card"><span className="stat-label">Profit, last 12 months</span><span className="stat-value">{money(profit)}</span><span className="muted">{sold.length} sold</span></div>
            </div>
            <div className="card stack">
              <label className="check"><input type="checkbox" checked={showSold} onChange={(e) => setShowSold(e.target.checked)} /> Show sold cars</label>
              <div className="table-wrap"><table>
                <thead><tr><th>#</th><th>Car</th><th>VIN</th><th style={{ textAlign: 'right' }}>Mileage</th><th style={{ textAlign: 'right' }}>Cost</th><th style={{ textAlign: 'right' }}>Asking</th><th style={{ textAlign: 'right' }}>Days</th><th>Status</th><th style={{ textAlign: 'right' }}>Profit</th></tr></thead>
                <tbody>
                  {shown.map((v) => (
                    <tr key={v.id}>
                      <td>{v.stock_number}</td>
                      <td><button type="button" className="link" onClick={() => setOpenId(v.id)}>{carName(v)}</button>{v.registration && <div className="muted">{v.registration}</div>}</td>
                      <td style={{ fontFamily: 'monospace', fontSize: 12 }}>{v.vin}</td>
                      <td style={{ textAlign: 'right' }}>{km(v.mileage)}</td>
                      <td style={{ textAlign: 'right' }}>{money(v.total_cost)}{Number(v.recon_cost) > 0 && <div className="muted" style={{ fontSize: 12 }}>incl. {money(v.recon_cost)} work</div>}</td>
                      <td style={{ textAlign: 'right' }}>{v.asking_price != null ? money(v.asking_price) : ''}</td>
                      <td style={{ textAlign: 'right' }}>{v.days_in_stock ?? ''}</td>
                      <td><span className={`badge ${BADGE[v.status]}`}>{STATUS[v.status]}</span></td>
                      <td style={{ textAlign: 'right', color: v.profit != null && v.profit < 0 ? 'var(--danger)' : undefined }}>{v.profit != null ? money(v.profit) : ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            </div>
          </>
        )
      ) : tab === 'deals' ? (
        <div className="card stack">
          <div className="table-wrap"><table>
            <thead><tr><th>Deal</th><th>Buyer</th><th>Car</th><th style={{ textAlign: 'right' }}>Price</th><th style={{ textAlign: 'right' }}>Trade-in</th><th style={{ textAlign: 'right' }}>Finance</th><th style={{ textAlign: 'right' }}>Profit</th><th>Status</th></tr></thead>
            <tbody>
              {data.deals.map((d: any) => (
                <tr key={d.id}>
                  <td><Link href={`/saas/field/deal?id=${d.id}`}>#{d.number}</Link></td>
                  <td>{d.customer_name}</td>
                  <td>{carName(d.vehicle)}</td>
                  <td style={{ textAlign: 'right' }}>{money(d.total)}</td>
                  <td style={{ textAlign: 'right' }}>{Number(d.trade_in_value) > 0 ? money(d.trade_in_value) : ''}</td>
                  <td style={{ textAlign: 'right' }}>{Number(d.finance_amount) > 0 ? money(d.finance_amount) : ''}</td>
                  <td style={{ textAlign: 'right' }}>{money(d.profit)}</td>
                  <td><span className={`badge ${d.status === 'invoiced' ? 'completed' : d.status === 'draft' ? 'pending' : 'cancelled'}`}>{DEAL[d.status]}</span>{d.invoice_number && <div className="muted">{d.invoice_number}</div>}</td>
                </tr>
              ))}
              {data.deals.length === 0 && <tr><td colSpan={8} className="muted">No deals yet. Start one from a car in stock.</td></tr>}
            </tbody>
          </table></div>
        </div>
      ) : tab === 'drives' ? (
        <Drives data={data} canEdit={canEdit} onBook={setDrive} onChanged={load} />
      ) : (
        <Settings data={data} onSaved={load} />
      )}

      {editing && <CarForm car={editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {openId && <CarDetail id={openId} canEdit={canEdit} onClose={() => setOpenId(null)} onEdit={(v) => { setOpenId(null); setEditing(v); }}
        onDeal={(id) => newDeal(id)} onDrive={(id) => { setOpenId(null); setDrive({ vehicle_id: id }); }} onChanged={load} />}
      {drive && <DriveForm drive={drive} cars={live} minutes={data?.settings?.test_drive_minutes || 30} onClose={() => setDrive(null)} onSaved={() => { setDrive(null); setTab('drives'); load(); }} />}
    </div>
  );
}

function CarForm({ car, onClose, onSaved }: { car: any; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({
    vin: car.vin || '', registration: car.registration || '', make: car.make || '', model: car.model || '', variant: car.variant || '',
    year: car.year || '', colour: car.colour || '', mileage: car.mileage ?? '', purchase_cost: car.purchase_cost ?? '',
    purchased_on: car.purchased_on || today(), bought_from: car.bought_from || '', asking_price: car.asking_price ?? '', notes: car.notes || ''
  });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const lockedCost = car.source === 'trade_in' && car.status !== 'incoming' && !!car.id;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const saved = await rpc('field', 'dealer_save_vehicle', { p_id: car.id || null, p_data: form });
        toast.success(car.id ? 'Car saved' : `Stock #${saved.stock_number} added`, { detail: carName(saved) });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={car.id ? `Edit stock #${car.stock_number}` : 'Add a car'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>VIN<input required minLength={11} maxLength={20} value={form.vin} onChange={(e) => set('vin', e.target.value.toUpperCase())} placeholder="17 letters and numbers" style={{ fontFamily: 'monospace' }} /></label>
          <label>Make<input required maxLength={60} value={form.make} onChange={(e) => set('make', e.target.value)} placeholder="Toyota" /></label>
          <label>Model<input required maxLength={60} value={form.model} onChange={(e) => set('model', e.target.value)} placeholder="Corolla" /></label>
          <label>Version<input maxLength={80} value={form.variant} onChange={(e) => set('variant', e.target.value)} placeholder="1.8 Hybrid Excel" /></label>
          <label>Year<input type="number" min={1900} max={2100} value={form.year} onChange={(e) => set('year', e.target.value)} /></label>
          <label>Mileage (km)<input type="number" min={0} value={form.mileage} onChange={(e) => set('mileage', e.target.value)} /></label>
          <label>Colour<input maxLength={40} value={form.colour} onChange={(e) => set('colour', e.target.value)} /></label>
          <label>Number plate<input maxLength={20} value={form.registration} onChange={(e) => set('registration', e.target.value)} /></label>
          <label>Bought from<input maxLength={120} value={form.bought_from} onChange={(e) => set('bought_from', e.target.value)} placeholder="Auction, private seller" /></label>
          <label>What you paid<input type="number" min="0" step="0.01" required disabled={lockedCost} value={form.purchase_cost} onChange={(e) => set('purchase_cost', e.target.value)} /></label>
          <label>Bought on<input type="date" value={form.purchased_on} onChange={(e) => set('purchased_on', e.target.value)} /></label>
          <label>Asking price<input type="number" min="0" step="0.01" value={form.asking_price} onChange={(e) => set('asking_price', e.target.value)} /></label>
        </div>
        {lockedCost && <p className="muted">This car came in as a trade-in, so its cost is the value agreed on that deal.</p>}
        <label style={{ marginTop: 12 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <p className="muted">Record the purchase itself as a bill in Accounting to your vehicle stock account, so the books match this cost.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CarDetail({ id, canEdit, onClose, onEdit, onDeal, onDrive, onChanged }: {
  id: string; canEdit: boolean; onClose: () => void; onEdit: (v: any) => void; onDeal: (id: string) => void; onDrive: (id: string) => void; onChanged: () => void;
}) {
  const { busy, run } = useSubmit();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [cost, setCost] = useState<any>({ description: '', amount: '', spent_on: today(), job_id: '' });
  const load = () => rpc('field', 'dealer_vehicle', { p_id: id }).then(setData).catch((err) => setError(err.message));
  useEffect(() => { load(); }, [id]);
  const act = (fn: () => Promise<any>, ok: string) => run(async () => {
    try { setData(await fn()); setError(''); toast.success(ok); onChanged(); } catch (err: any) { setError(err.message); }
  });
  const v = data?.vehicle;
  const open = v && v.status !== 'sold';
  return (
    <Modal title={v ? `#${v.stock_number} ${carName(v)}` : 'Car'} onClose={onClose}>
      {!v ? (error ? <p className="error">{error}</p> : <SkeletonTable rows={4} columns={3} />) : (
        <div className="stack">
          <div className="muted">VIN <span style={{ fontFamily: 'monospace' }}>{v.vin}</span>{v.registration ? ` · ${v.registration}` : ''}{v.mileage != null ? ` · ${km(v.mileage)}` : ''} · <span className={`badge ${BADGE[v.status]}`}>{STATUS[v.status]}</span></div>
          <div className="stats">
            <div className="card"><span className="stat-label">Paid</span><span className="stat-value">{money(v.purchase_cost)}</span></div>
            <div className="card"><span className="stat-label">Reconditioning</span><span className="stat-value">{money(v.recon_cost)}</span></div>
            <div className="card"><span className="stat-label">Total cost</span><span className="stat-value">{money(v.total_cost)}</span></div>
            <div className="card"><span className="stat-label">{v.status === 'sold' ? 'Profit' : 'Margin at asking'}</span><span className="stat-value">{v.status === 'sold' ? money(v.profit) : v.asking_price != null ? money(Number(v.asking_price) - Number(v.total_cost)) : '–'}</span></div>
          </div>
          {v.status === 'sold' && <p className="muted">Sold to {v.sold_to} on deal #{v.deal_number} for {money(v.sale_price)}, {formatDate(v.sold_on)}. Profit includes add-on margins.</p>}

          <h3>Reconditioning costs</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Date</th><th>Work</th><th style={{ textAlign: 'right' }}>Cost</th><th /></tr></thead>
            <tbody>
              {data.costs.map((c: any) => (
                <tr key={c.id}>
                  <td>{formatDate(c.spent_on)}</td>
                  <td>{c.description}{c.job_number && <div className="muted">Workshop job #{c.job_number}</div>}</td>
                  <td style={{ textAlign: 'right' }}>{money(c.amount)}</td>
                  <td style={{ textAlign: 'right' }}>{canEdit && open && <button className="small" disabled={busy} onClick={() => act(() => rpc('field', 'dealer_remove_cost', { p_cost: c.id }), 'Cost removed')}>Remove</button>}</td>
                </tr>
              ))}
              {data.costs.length === 0 && <tr><td colSpan={4} className="muted">No work recorded yet.</td></tr>}
            </tbody>
          </table></div>
          {canEdit && open && (
            <form className="form-grid" onSubmit={(e) => {
              e.preventDefault();
              act(() => rpc('field', 'dealer_add_cost', { p_vehicle: v.id, p_description: cost.description, p_amount: Number(cost.amount), p_date: cost.spent_on, p_job: cost.job_id || null }), 'Cost added')
                .then(() => setCost({ description: '', amount: '', spent_on: today(), job_id: '' }));
            }}>
              <label>Work<input required maxLength={300} value={cost.description} onChange={(e) => setCost({ ...cost, description: e.target.value })} placeholder="Valet, new tyres" /></label>
              <label>Cost<input required type="number" min="0.01" step="0.01" value={cost.amount} onChange={(e) => setCost({ ...cost, amount: e.target.value })} /></label>
              <label>Date<input type="date" value={cost.spent_on} onChange={(e) => setCost({ ...cost, spent_on: e.target.value })} /></label>
              {data.workshop_jobs.length > 0 && (
                <label>Workshop job<select value={cost.job_id} onChange={(e) => setCost({ ...cost, job_id: e.target.value })}>
                  <option value="">None</option>
                  {data.workshop_jobs.map((j: any) => <option key={j.id} value={j.id}>#{j.number} {j.title}{j.costed ? ' (costed)' : ''}</option>)}
                </select></label>
              )}
              <div className="form-actions" style={{ gridColumn: '1 / -1' }}><button disabled={busy} className="small">Add cost</button></div>
            </form>
          )}

          <h3>Workshop</h3>
          {v.workshop_vehicle_id ? (
            <p className="muted">On the workshop register as {v.workshop_plate}. Book prep or service jobs in <Link href="/saas/field">Jobs</Link> and link them to it from <Link href="/saas/field/workshop">Workshop</Link>; then cost them here.</p>
          ) : (
            <p className="muted">Not on the workshop register yet. {canEdit && <button type="button" className="small" disabled={busy} onClick={() => act(() => rpc('field', 'dealer_to_workshop', { p_vehicle: v.id }), 'Added to the workshop')}>Send to workshop</button>}</p>
          )}

          {data.test_drives.length > 0 && (
            <>
              <h3>Test drives</h3>
              <ul>{data.test_drives.map((t: any) => <li key={t.id}>{new Date(t.starts_at).toLocaleString()} · {t.customer_name} · {DRIVE[t.status]}{t.outcome ? ` · ${t.outcome}` : ''}</li>)}</ul>
            </>
          )}
          {error && <p className="error">{error}</p>}
          <div className="form-actions">
            {canEdit && v.status === 'in_stock' && <button className="primary" onClick={() => onDeal(v.id)}>Start a deal</button>}
            {canEdit && v.open_deal_id && <Link className="button primary" href={`/saas/field/deal?id=${v.open_deal_id}`}>Open its deal</Link>}
            {canEdit && open && v.status !== 'incoming' && <button onClick={() => onDrive(v.id)}>Book a test drive</button>}
            {canEdit && open && <button onClick={() => onEdit(v)}>Edit</button>}
            <button type="button" onClick={onClose}>Close</button>
          </div>
        </div>
      )}
    </Modal>
  );
}

function Drives({ data, canEdit, onBook, onChanged }: { data: any; canEdit: boolean; onBook: (d: any) => void; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const set = (id: string, status: string) => run(async () => {
    const outcome = status === 'done' ? window.prompt('How did it go? (optional)') || '' : '';
    try { await rpc('field', 'dealer_set_test_drive', { p_id: id, p_status: status, p_outcome: outcome || null }); toast.success('Test drive updated'); onChanged(); }
    catch (err: any) { toast.error(err.message); }
  });
  const drives: any[] = data.test_drives;
  return (
    <div className="card stack">
      <div className="table-wrap"><table>
        <thead><tr><th>When</th><th>Car</th><th>Driver</th><th>Licence</th><th>Status</th><th /></tr></thead>
        <tbody>
          {drives.map((t) => (
            <tr key={t.id}>
              <td>{new Date(t.starts_at).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })}</td>
              <td>#{t.stock_number} {t.vehicle}</td>
              <td>{t.customer_name}{t.customer_phone && <div className="muted">{t.customer_phone}</div>}</td>
              <td>{t.licence_checked ? 'Checked' : <span className="badge overdue">Check it</span>}</td>
              <td><span className={`badge ${t.status === 'booked' ? 'booked' : t.status === 'done' ? 'completed' : 'cancelled'}`}>{DRIVE[t.status]}</span>{t.outcome && <div className="muted">{t.outcome}</div>}</td>
              <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>
                {canEdit && t.status === 'booked' && (
                  <>
                    <button className="small" disabled={busy} onClick={() => onBook(t)}>Edit</button>{' '}
                    <button className="small" disabled={busy} onClick={() => set(t.id, 'done')}>Done</button>{' '}
                    <button className="small" disabled={busy} onClick={() => set(t.id, 'no_show')}>No-show</button>{' '}
                    <button className="small" disabled={busy} onClick={() => set(t.id, 'cancelled')}>Cancel</button>
                  </>
                )}
              </td>
            </tr>
          ))}
          {drives.length === 0 && <tr><td colSpan={6} className="muted">No test drives booked.</td></tr>}
        </tbody>
      </table></div>
    </div>
  );
}

const localInput = (iso?: string) => {
  const d = iso ? new Date(iso) : new Date(Date.now() + 3600000);
  d.setSeconds(0, 0);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

function DriveForm({ drive, cars, minutes, onClose, onSaved }: { drive: any; cars: any[]; minutes: number; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const startMins = drive.id ? Math.round((Date.parse(drive.ends_at) - Date.parse(drive.starts_at)) / 60000) : minutes;
  const [form, setForm] = useState<any>({
    vehicle_id: drive.vehicle_id || cars[0]?.id || '', customer_name: drive.customer_name || '', customer_phone: drive.customer_phone || '',
    customer_email: drive.customer_email || '', licence_checked: !!drive.licence_checked, starts_at: localInput(drive.starts_at), minutes: startMins
  });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('field', 'dealer_save_test_drive', { p_id: drive.id || null, p_data: { ...form, starts_at: new Date(form.starts_at).toISOString() } });
        toast.success('Test drive booked', { detail: form.customer_name });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={drive.id ? 'Edit test drive' : 'Book a test drive'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Car<select required value={form.vehicle_id} onChange={(e) => set('vehicle_id', e.target.value)}>
            {cars.map((c) => <option key={c.id} value={c.id}>#{c.stock_number} {carName(c)}</option>)}
          </select></label>
          <label>Driver's name<input required maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>
          <label>Phone<input maxLength={40} value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} /></label>
          <label>Email<input type="email" maxLength={254} value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} /></label>
          <label>Starts<input type="datetime-local" required value={form.starts_at} onChange={(e) => set('starts_at', e.target.value)} /></label>
          <label>Minutes<input type="number" min={10} max={480} value={form.minutes} onChange={(e) => set('minutes', e.target.value)} /></label>
        </div>
        <label className="check" style={{ marginTop: 12 }}><input type="checkbox" checked={form.licence_checked} onChange={(e) => set('licence_checked', e.target.checked)} /> I've seen the driver's licence</label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Settings({ data, onSaved }: { data: any; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({ ...data.settings });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const assets = data.accounts.filter((a: any) => a.type === 'asset' && !a.is_cash);
  const expenses = data.accounts.filter((a: any) => a.type === 'expense');
  if (!data.is_manager) return <div className="card"><p className="muted">Only owners and admins can change car sales settings.</p></div>;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('field', 'dealer_save_settings', { p_data: form }); toast.success('Settings saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <form className="card stack" onSubmit={submit}>
      <label className="check"><input type="checkbox" checked={form.post_stock} onChange={(e) => set('post_stock', e.target.checked)} /> Keep vehicle stock in the books</label>
      <p className="muted">When a deal is invoiced: the trade-in goes into stock at its agreed value, and the sold car's purchase cost moves from stock to cost of sales. Untick this if you account for car stock some other way.</p>
      <div className="form-grid">
        <label>Vehicle stock account<select value={form.stock_account_id || ''} onChange={(e) => set('stock_account_id', e.target.value)}>
          {assets.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
        </select></label>
        <label>Cost of cars sold<select value={form.cost_account_id || ''} onChange={(e) => set('cost_account_id', e.target.value)}>
          {expenses.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
        </select></label>
        <label>Test drive length (minutes)<input type="number" min={10} max={480} value={form.test_drive_minutes} onChange={(e) => set('test_drive_minutes', e.target.value)} /></label>
      </div>
      {error && <p className="error">{error}</p>}
      <div className="form-actions"><button disabled={busy} className="primary">Save</button></div>
    </form>
  );
}
