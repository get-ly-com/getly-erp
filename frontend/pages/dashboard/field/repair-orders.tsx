import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function RepairOrders() {
  return <AppShell><RepairOrdersApp /></AppShell>;
}

const km = (n: any) => (n === null || n === undefined || n === '' ? '' : `${Number(n).toLocaleString()} km`);
const ESTIMATE: Record<string, string> = { draft: 'Estimate not sent', pending: 'Waiting for customer', approved: 'Approved', declined: 'Declined' };
const STATUS: Record<string, string> = { new: 'Checked in', scheduled: 'Booked', travelling: 'Booked', on_site: 'In the bay', completed: 'Invoiced', cancelled: 'Cancelled' };

function RepairOrdersApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'open' | 'all'>('open');
  const [checkIn, setCheckIn] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);

  const load = async () => {
    try { setData(await rpc('field', 'ro_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const orders: any[] = data?.orders || [];
  const open = orders.filter((o) => !['completed', 'cancelled'].includes(o.status));
  const shown = show === 'open' ? open : orders;
  const waiting = open.filter((o) => o.estimate_status === 'pending');

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Repair orders</h1>
          <p className="muted">Job cards for the workshop: check the car in by VIN and odometer, book labour and parts, clock technicians on, get the estimate approved and turn it into an invoice.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setCheckIn(true)}><Icon name="plus" size={16} /> Check in a vehicle</button>}
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {waiting.length > 0 && (
        <div className={s.attention} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span><strong>{waiting.length} {waiting.length === 1 ? 'estimate is' : 'estimates are'} waiting for the customer</strong> Call them, then record the answer on the repair order.</span>
        </div>
      )}

      <div className={s.toolbar}>
        <div className={s.segWrap}>
          <Segmented label="Show repair orders" value={show} onChange={setShow} options={[{ value: 'open', label: `Open (${open.length})` }, { value: 'all', label: `All (${orders.length})` }]} />
        </div>
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{data ? `${shown.length} shown` : 'Loading repair orders'}</span>
      </div>

      {!data ? (error ? null : <SkeletonTable rows={5} columns={6} />) : shown.length === 0 ? (
        <div className="card"><EmptyState icon="field" title={orders.length ? 'No open repair orders' : 'No repair orders yet'} line="Check a car in with its VIN and odometer to open a job card."
          action={canEdit ? { label: 'Check in a vehicle', onClick: () => setCheckIn(true) } : undefined} /></div>
      ) : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Repair order</th><th>Vehicle</th><th className={s.hidePhone}>Customer</th><th className={`num ${s.hidePhone}`}>Odometer</th><th>Estimate</th><th className="num">Total</th></tr></thead>
          <tbody>
            {shown.map((o) => (
              <tr key={o.id} onClick={() => setOpenId(o.id)} style={{ cursor: 'pointer' }}>
                <td><button type="button" className={s.linkButton} onClick={() => setOpenId(o.id)} style={{ fontWeight: 700 }}>{o.label}</button>
                  <div className="muted" style={{ fontSize: 12 }}>{STATUS[o.status] || o.status}{o.clocked_on ? ' · clocked on' : ''} · {formatDate(o.checked_in_at)}</div></td>
                <td><strong style={{ letterSpacing: 1 }}>{o.plate}</strong><div className="muted" style={{ fontSize: 12 }}>{o.vehicle}{o.vin ? ` · ${o.vin}` : ''}</div></td>
                <td className={s.hidePhone}>{o.customer_name}{o.technician && <div className="muted" style={{ fontSize: 12 }}>{o.technician}</div>}</td>
                <td className={`num ${s.hidePhone}`}>{km(o.odometer_km)}</td>
                <td><span className={`badge ${o.estimate_status === 'approved' ? 'paid' : o.estimate_status === 'declined' ? 'overdue' : o.estimate_status === 'pending' ? 'due' : ''}`}>{ESTIMATE[o.estimate_status]}</span></td>
                <td className="num">{money(o.totals?.total)}</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}

      {checkIn && <CheckInForm technicians={data?.technicians || []} onClose={() => setCheckIn(false)} onSaved={(id) => { setCheckIn(false); load(); setOpenId(id); }} />}
      {openId && <RepairOrderDrawer id={openId} canEdit={canEdit} onClose={() => setOpenId(null)} onChanged={load} />}
    </div>
  );
}

function CheckInForm({ technicians, onClose, onSaved }: { technicians: any[]; onClose: () => void; onSaved: (id: string) => void }) {
  const { busy, run } = useSubmit();
  const [form, setForm] = useState<any>({ vin: '', plate: '', make: '', model: '', year: '', colour: '', odometer_km: '', fuel_level: '1/2', customer_name: '', customer_phone: '', customer_email: '', complaint: '', technician_id: '', promised_at: '' });
  const [vin, setVin] = useState<any>(null);
  const [error, setError] = useState('');
  const set = (k: string, v: string) => setForm((f: any) => ({ ...f, [k]: v }));

  useEffect(() => {
    const v = form.vin.replace(/\s/g, '');
    if (v.length < 17) { setVin(v ? { valid: false, reason: `${v.length} of 17 characters` } : null); return; }
    const t = setTimeout(() => rpc('field', 'ro_vin_check', { p_vin: v }).then((info) => {
      setVin(info);
      const known = info?.vehicle;
      if (known) {
        setForm((f: any) => ({ ...f, plate: f.plate || known.plate || '', make: f.make || known.make || '', model: f.model || known.model || '', year: f.year || String(known.year || ''),
          colour: f.colour || known.colour || '', customer_name: f.customer_name || known.customer_name || known.owner_name || '', customer_phone: f.customer_phone || known.owner_phone || '' }));
      } else if (info?.model_year) {
        setForm((f: any) => ({ ...f, year: f.year || String(info.model_year) }));
      }
    }).catch((err) => setVin({ valid: false, reason: err.message })), 250);
    return () => clearTimeout(t);
  }, [form.vin]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('field', 'ro_check_in', { p_data: { ...form, promised_at: form.promised_at ? new Date(form.promised_at).toISOString() : '' } });
        toast.success('Vehicle checked in', { detail: `${form.plate || form.vin} at ${km(form.odometer_km)}` });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Check in a vehicle" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <ErrorNotice message={error} />
        <label>VIN
          <input required value={form.vin} onChange={(e) => set('vin', e.target.value.toUpperCase())} maxLength={20} autoCapitalize="characters" style={{ letterSpacing: 2, fontFamily: 'monospace' }} placeholder="17 characters, from the windscreen or door pillar" />
        </label>
        {vin && <p className={vin.valid ? (vin.check_digit_ok ? s.slaMet : s.slaRisk) : s.slaBad} role="status" style={{ margin: 0 }}>
          {vin.valid ? (vin.check_digit_ok ? `VIN checks out${vin.model_year ? ` · model year ${vin.model_year}` : ''}${vin.vehicle ? ' · known vehicle, details filled in' : ''}` : vin.reason) : vin.reason}
        </p>}
        <div className="form-grid">
          <label>Plate<input value={form.plate} onChange={(e) => set('plate', e.target.value.toUpperCase())} /></label>
          <label>Odometer (km)<input required type="number" min={0} inputMode="numeric" value={form.odometer_km} onChange={(e) => set('odometer_km', e.target.value)} /></label>
          <label>Make<input value={form.make} onChange={(e) => set('make', e.target.value)} /></label>
          <label>Model<input value={form.model} onChange={(e) => set('model', e.target.value)} /></label>
          <label>Year<input type="number" min={1900} max={2100} value={form.year} onChange={(e) => set('year', e.target.value)} /></label>
          <label>Colour<input value={form.colour} onChange={(e) => set('colour', e.target.value)} /></label>
          <label>Fuel level
            <select value={form.fuel_level} onChange={(e) => set('fuel_level', e.target.value)}>{['Empty', '1/4', '1/2', '3/4', 'Full'].map((f) => <option key={f}>{f}</option>)}</select>
          </label>
          <label>Promised for<input type="datetime-local" value={form.promised_at} onChange={(e) => set('promised_at', e.target.value)} /></label>
          <label>Customer<input required value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>
          <label>Phone<input type="tel" value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} /></label>
          <label>Email<input type="email" value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} /></label>
          <label>Technician
            <select value={form.technician_id} onChange={(e) => set('technician_id', e.target.value)}><option value="">Not yet</option>{technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select>
          </label>
        </div>
        <label>What the customer reports<textarea required rows={3} value={form.complaint} onChange={(e) => set('complaint', e.target.value)} /></label>
        <div className="form-actions">
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || (vin && !vin.valid)}>{busy ? 'Checking in…' : 'Open repair order'}</button>
        </div>
      </form>
    </Modal>
  );
}

function RepairOrderDrawer({ id, canEdit, onClose, onChanged }: { id: string; canEdit: boolean; onClose: () => void; onChanged: () => void }) {
  const [ro, setRo] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [op, setOp] = useState<any>({ op_code: '', description: '', hours: '', rate: '', technician_id: '' });
  const [partSearch, setPartSearch] = useState('');
  const [stock, setStock] = useState<any>(null);
  const [part, setPart] = useState({ item: '', qty: '1' });
  const [approve, setApprove] = useState({ name: '', via: 'phone', reason: '' });
  const [clockTech, setClockTech] = useState('');
  const [clockOp, setClockOp] = useState('');

  const load = async () => {
    try { const r = await rpc('field', 'ro_detail', { p_job: id }); setRo(r); setError(''); setApprove((a) => ({ ...a, name: a.name || r.customer_name || '' })); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [id]);
  useEffect(() => {
    if (!ro || !canEdit || ro.status === 'completed') return;
    const t = setTimeout(() => rpc('field', 'van_stock', { p_location: null, p_search: partSearch || null }).then(setStock).catch(() => setStock({ items: [] })), partSearch ? 250 : 0);
    return () => clearTimeout(t);
  }, [partSearch, ro?.id]);

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try { const r = await task(); if (r && r.id) setRo(r); else await load(); toast.success(done); onChanged(); return r; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  if (!ro) return <Drawer open title="Repair order" onClose={onClose} width={720}><ErrorNotice message={error} onRetry={load} />{!error && <p className="muted">Loading…</p>}</Drawer>;

  const closed = ro.status === 'completed' || ro.status === 'cancelled' || !!ro.invoice_id;
  const editable = canEdit && !closed;
  const v = ro.vehicle || {};
  const d = ro.details || {};
  const openClocks = (ro.clocks || []).filter((c: any) => !c.ended_at);

  const addOp = (e: FormEvent) => {
    e.preventDefault();
    act(() => rpc('field', 'ro_save_operation', { p_job: ro.id, p_id: null, p_data: { ...op, rate: op.rate || ro.labour_rate || '' } }), 'Labour added')
      .then((r) => { if (r) setOp({ op_code: '', description: '', hours: '', rate: '', technician_id: op.technician_id }); });
  };
  const addPart = (e: FormEvent) => {
    e.preventDefault();
    act(() => rpc('field', 'add_part', { p_job: ro.id, p_item: part.item, p_quantity: Number(part.qty), p_location: stock?.location?.id || null }), 'Part taken from stock')
      .then(() => setPart({ item: '', qty: '1' }));
  };

  return (
    <Drawer open title={`${ro.label} · ${v.plate || ''}`} subtitle={[v.year, v.make, v.model].filter(Boolean).join(' ')} onClose={onClose} width={720}
      footer={editable ? (
        <div className={s.bigActions}>
          <button type="button" className="primary" disabled={busy || d.estimate_status !== 'approved' || ro.needs_reapproval || openClocks.length > 0}
            onClick={() => act(() => rpc('field', 'ro_invoice', { p_job: ro.id }), 'Invoice drafted')}>Convert to invoice</button>
        </div>
      ) : ro.invoice_id ? <Link className="button" href={`/dashboard/accounting/invoice/${ro.invoice_id}`}>Open invoice {ro.invoice_number}</Link> : undefined}>
      <div className="stack">
        <ErrorNotice message={error} />
        <dl className={s.dl}>
          <dt>VIN</dt><dd style={{ fontFamily: 'monospace' }}>{v.vin || '—'} {ro.vin_info?.valid && <span className={ro.vin_info.check_digit_ok ? s.slaMet : s.slaRisk}>{ro.vin_info.check_digit_ok ? 'check digit OK' : 'check digit differs'}</span>}</dd>
          <dt>Odometer in</dt><dd>{km(ro.odometer_km)}</dd>
          <dt>Fuel</dt><dd>{d.fuel_level || '—'}</dd>
          <dt>Customer</dt><dd>{ro.customer_name}{ro.customer_phone ? ` · ${ro.customer_phone}` : ''}</dd>
          <dt>Checked in</dt><dd>{formatDate(d.checked_in_at)}{d.promised_at ? ` · promised ${formatDate(d.promised_at)}` : ''}</dd>
          <dt>Complaint</dt><dd>{d.complaint}</dd>
        </dl>

        <section className="card">
          <h3>Labour</h3>
          {(ro.operations || []).length === 0 ? <p className="muted">No labour booked yet.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Op</th><th>Work</th><th className="num">Hours</th><th className="num">Rate</th><th className="num">Amount</th><th className="num">Clocked</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{ro.operations.map((o: any) => (
                <tr key={o.id}>
                  <td>{o.op_code}</td><td className="wrap">{o.description}{o.technician && <div className="muted" style={{ fontSize: 12 }}>{o.technician}</div>}</td>
                  <td className="num">{o.hours}</td><td className="num">{money(o.rate)}</td><td className="num">{money(o.amount)}</td><td className="num">{Math.round(o.clocked_minutes)} min</td>
                  <td>{editable && <button type="button" className="ghost small" disabled={busy} onClick={() => act(() => rpc('field', 'ro_remove_operation', { p_job: ro.id, p_id: o.id }), 'Labour removed')}>Remove</button>}</td>
                </tr>))}</tbody>
            </table></div>
          )}
          {editable && (
            <form onSubmit={addOp} className="form-grid" aria-label="Add labour">
              <label>Op code<input value={op.op_code} onChange={(e) => setOp({ ...op, op_code: e.target.value })} placeholder="BRK-F01" /></label>
              <label>Work<input required value={op.description} onChange={(e) => setOp({ ...op, description: e.target.value })} /></label>
              <label>Book hours<input required type="number" min={0} step="0.1" value={op.hours} onChange={(e) => setOp({ ...op, hours: e.target.value })} /></label>
              <label>Rate / hour<input type="number" min={0} step="0.01" value={op.rate} placeholder={ro.labour_rate ? String(ro.labour_rate) : ''} onChange={(e) => setOp({ ...op, rate: e.target.value })} /></label>
              <label>Technician<select value={op.technician_id} onChange={(e) => setOp({ ...op, technician_id: e.target.value })}><option value="">Anyone</option>{(ro.technicians || []).map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
              <div className="form-actions"><button type="submit" disabled={busy}>Add labour</button></div>
            </form>
          )}
        </section>

        <section className="card">
          <h3>Parts</h3>
          {(ro.parts || []).length === 0 ? <p className="muted">No parts used yet.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Part</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Amount</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{ro.parts.map((p: any) => (
                <tr key={p.id}><td className="wrap">{p.name}<div className="muted" style={{ fontSize: 12 }}>{p.sku}</div></td><td className="num">{p.quantity}</td><td className="num">{money(p.unit_price)}</td><td className="num">{money(p.amount)}</td>
                  <td>{editable && <button type="button" className="ghost small" disabled={busy} onClick={() => act(() => rpc('field', 'remove_part', { p_part: p.id }), 'Part put back in stock')}>Return</button>}</td></tr>))}</tbody>
            </table></div>
          )}
          {editable && (
            <form onSubmit={addPart} className="form-grid" aria-label="Add part from stock">
              <label>Find part<input type="search" value={partSearch} onChange={(e) => setPartSearch(e.target.value)} placeholder="Name or SKU" /></label>
              <label>Part<select required value={part.item} onChange={(e) => setPart({ ...part, item: e.target.value })}>
                <option value="">Choose</option>
                {(stock?.items || []).map((i: any) => <option key={i.id} value={i.id}>{i.name} ({Number(i.quantity)} {i.unit || 'in stock'})</option>)}
              </select></label>
              <label>Qty<input required type="number" min={1} step={1} value={part.qty} onChange={(e) => setPart({ ...part, qty: e.target.value })} /></label>
              <div className="form-actions"><button type="submit" disabled={busy || !part.item}>Take from stock</button></div>
            </form>
          )}
        </section>

        <section className="card">
          <h3>Technician clock</h3>
          {openClocks.map((c: any) => (
            <div key={c.id} className={s.statLine} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <span><strong>{c.technician}</strong> on since {new Date(c.started_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })} ({Math.round(c.minutes)} min)</span>
              {editable && <button type="button" style={{ minHeight: 44 }} disabled={busy} onClick={() => act(() => rpc('field', 'ro_clock', { p_job: ro.id, p_technician: c.technician_id, p_operation: null, p_action: 'off' }), `${c.technician} clocked off`)}>Clock off</button>}
            </div>
          ))}
          {editable && (
            <div className="form-grid">
              <label>Technician<select value={clockTech} onChange={(e) => setClockTech(e.target.value)}><option value="">Choose</option>{(ro.technicians || []).map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
              <label>On operation<select value={clockOp} onChange={(e) => setClockOp(e.target.value)}><option value="">Whole job</option>{(ro.operations || []).map((o: any) => <option key={o.id} value={o.id}>{o.op_code || o.description}</option>)}</select></label>
              <div className="form-actions"><button type="button" className="primary" style={{ minHeight: 44 }} disabled={busy || !clockTech}
                onClick={() => act(() => rpc('field', 'ro_clock', { p_job: ro.id, p_technician: clockTech, p_operation: clockOp || null, p_action: 'on' }), 'Clocked on')}><Icon name="clock" size={16} /> Clock on</button></div>
            </div>
          )}
          {(ro.clocks || []).filter((c: any) => c.ended_at).length > 0 && <p className="muted" style={{ margin: 0 }}>
            {Math.round((ro.clocks || []).filter((c: any) => c.ended_at).reduce((sum: number, c: any) => sum + Number(c.minutes), 0))} minutes clocked so far, against {ro.totals?.hours} hours booked.
          </p>}
        </section>

        <section className="card">
          <h3>Customer estimate</h3>
          <p style={{ margin: 0 }}>Labour {money(ro.totals?.labour)} + parts {money(ro.totals?.parts)} = <strong>{money(ro.totals?.total)}</strong></p>
          <p className="muted" style={{ margin: 0 }}>{ESTIMATE[d.estimate_status]}{d.estimate_total != null ? ` · ${money(d.estimate_total)}` : ''}{d.approved_name ? ` · ${d.approved_name}${d.approved_via ? ` (${d.approved_via})` : ''}` : ''}{d.decline_reason ? ` · ${d.decline_reason}` : ''}</p>
          {ro.needs_reapproval && <p className={s.slaRisk} style={{ margin: 0 }}>Work has grown since the customer approved. Get the extra approved before invoicing.</p>}
          {editable && (
            <div className="stack">
              <div className="form-grid">
                <label>Customer's name<input value={approve.name} onChange={(e) => setApprove({ ...approve, name: e.target.value })} /></label>
                <label>How<select value={approve.via} onChange={(e) => setApprove({ ...approve, via: e.target.value })}>{['phone', 'in person', 'text message', 'email'].map((x) => <option key={x}>{x}</option>)}</select></label>
                <label>Reason if declined<input value={approve.reason} onChange={(e) => setApprove({ ...approve, reason: e.target.value })} /></label>
              </div>
              <div className={s.bigActions}>
                <button type="button" disabled={busy} onClick={() => act(() => rpc('field', 'ro_estimate', { p_job: ro.id, p_action: 'request', p_data: {} }), 'Marked as waiting for the customer')}>Waiting for customer</button>
                <button type="button" className="primary" disabled={busy || !approve.name} onClick={() => act(() => rpc('field', 'ro_estimate', { p_job: ro.id, p_action: 'approve', p_data: approve }), 'Estimate approved')}>Approved</button>
                <button type="button" disabled={busy} onClick={() => act(() => rpc('field', 'ro_estimate', { p_job: ro.id, p_action: 'decline', p_data: approve }), 'Estimate declined')}>Declined</button>
              </div>
            </div>
          )}
        </section>
        {v.id && <Link href="/dashboard/field/workshop" className="muted">Vehicle history in Workshop</Link>}
      </div>
    </Drawer>
  );
}
