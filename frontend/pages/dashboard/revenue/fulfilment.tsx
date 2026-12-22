import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import RevenueNav from '@/components/RevenueNav';
import LateOrders from '@/components/LateOrders';
import StaleReservations from '@/components/StaleReservations';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import SignatureModal from '@/components/SignatureModal';

export default function Fulfilment() {
  return <AppShell><FulfilmentApp /></AppShell>;
}

type Line = { line_no: number; item_id: string | null; sku: string | null; description: string; ordered: number; delivered: number;
  picking: number; owed: number; in_stock: number | null; unit_price: number };
type Delivery = { id: string; number: string; status: 'picking' | 'delivered' | 'cancelled'; delivered_on: string | null; carrier: string | null;
  tracking_number: string | null; received_by: string | null; notes: string | null; location: string | null; stock_cost: number;
  invoice_id: string | null; invoice_number: string | null; invoice_status: string | null;
  lines: { line_no: number; description: string; quantity: number; item_id: string | null; bin: string | null }[] };
type Order = { id: string; number: number; status: string; order_date: string; currency: string; total: number; customer: string;
  whole_invoice: boolean; lines: Line[]; deliveries: Delivery[] };
type Place = { id: string; name: string; is_main: boolean };
// Signatures and customer emails for each delivery note (migration 8963)
type Extras = { signed: string[]; emails: Record<string, { status: 'queued' | 'skipped' | 'failed'; detail: string | null; address: string | null }> };
const EMAIL_LABEL = { queued: 'Customer email queued', skipped: 'No email sent', failed: 'Email failed' };

const so = (n: number) => `SO-${String(n).padStart(4, '0')}`;
const n = (v: number | string | null | undefined) => Number(v || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });
const today = () => new Date().toISOString().slice(0, 10);
const DN_STATUS: Record<string, [string, string]> = { picking: ['pending', 'Picking'], delivered: ['posted', 'Delivered'], cancelled: ['cancelled', 'Cancelled'] };

function FulfilmentApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<{ orders: Order[]; locations: Place[] } | null>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'owed' | 'all'>('owed');
  const [picking, setPicking] = useState<Order | null>(null);
  const [delivering, setDelivering] = useState<{ order: Order; dn: Delivery } | null>(null);
  const [extras, setExtras] = useState<Extras>({ signed: [], emails: {} });
  const [signing, setSigning] = useState<Delivery | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('revenue', 'fulfilment_list')); setError(''); } catch (err) { setError(errorText(err)); }
    rpc<Extras>('inventory', 'delivery_extras').then(setExtras).catch(() => undefined);
  }, []);
  useEffect(() => { load(); }, [load]);

  const orders = useMemo(() => (data?.orders || []).filter((o) => !o.whole_invoice), [data]);
  const owing = orders.filter((o) => o.lines.some((l) => Number(l.owed) > 0));
  const list = show === 'owed' ? owing : orders;
  const backorderUnits = owing.reduce((s, o) => s + o.lines.reduce((t, l) => t + Math.max(Number(l.owed) - Number(l.picking), 0), 0), 0);
  const toInvoice = orders.flatMap((o) => o.deliveries.filter((d) => d.status === 'delivered' && (!d.invoice_id || d.invoice_status === 'void')));
  const onPick = orders.flatMap((o) => o.deliveries.filter((d) => d.status === 'picking'));

  const act = (fn: string, args: Record<string, unknown>, done: string, detail: string) => run(async () => {
    try { await rpc('revenue', fn, args); toast.success(done, { detail }); await load(); }
    catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Fulfilment</h1>
        <p className="muted">Pick each sales order onto a delivery note, deliver it to take the stock out, then invoice what went. Whatever is still owed stays on backorder.</p>
      </div>
      <Link href="/dashboard/revenue/returns" className="button">Customer returns</Link>
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Fulfilment didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={4} columns={6} /></div>;

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      {account?.isManager && <LateOrders tenant={account.tenantId} />}
      <div className="stats">
        <div className="card"><div className="stat-label">Orders with stock owed</div><div className="stat-value">{owing.length}</div><span className="muted">{n(backorderUnits)} units on backorder</span></div>
        <div className="card"><div className="stat-label">Being picked</div><div className="stat-value">{onPick.length}</div><span className="muted">delivery notes not yet out</span></div>
        <div className="card"><div className="stat-label">Delivered, not invoiced</div><div className="stat-value">{toInvoice.length}</div><span className="muted">delivery notes to bill</span></div>
      </div>
      <StaleReservations />
      {orders.length === 0 ? (
        <div className="card"><EmptyState icon="quote" title="No orders to fulfil" line="Accept a sent quote as an order, then pick and deliver it here." action={{ label: 'Go to orders', href: '/dashboard/revenue/orders' }} /></div>
      ) : (
        <>
          <div className={r.toolbar}>
            <Segmented label="Show orders" size="sm" value={show} onChange={setShow} options={[
              { value: 'owed', label: `Still owed ${owing.length}` }, { value: 'all', label: `All ${orders.length}` }]} />
          </div>
          {list.length === 0 && <div className="card"><EmptyState icon="check" title="Nothing owed" line="Every order has been delivered in full." action={{ label: 'Show all orders', onClick: () => setShow('all') }} /></div>}
          {list.map((o) => (
            <section key={o.id} className="card stack" aria-label={`${so(o.number)} for ${o.customer}`}>
              <div className="page-head" style={{ margin: 0 }}>
                <div><h2 style={{ margin: 0 }}>{so(o.number)} · {o.customer}</h2>
                  <span className="muted small">Ordered {day(o.order_date)} · {cur(o.total, o.currency)}</span></div>
                {canEdit && o.lines.some((l) => Number(l.owed) - Number(l.picking) > 0) && (
                  <button className="primary small" onClick={() => setPicking(o)}>Pick for delivery</button>
                )}
              </div>
              <div className="table-wrap">
                <table className={r.collapse}>
                  <thead><tr><th>Line</th><th className="num">Ordered</th><th className="num">Delivered</th><th className="num">Picking</th><th className="num">Backorder</th><th className={`num ${r.lo}`}>In stock</th></tr></thead>
                  <tbody>
                    {o.lines.map((l) => {
                      const back = Math.max(Number(l.owed) - Number(l.picking), 0);
                      return (
                        <tr key={l.line_no}>
                          <td className="wrap">{l.description}{l.sku && <span className="muted small"> · {l.sku}</span>}</td>
                          <td className="num">{n(l.ordered)}</td>
                          <td className="num">{n(l.delivered)}</td>
                          <td className="num">{n(l.picking)}</td>
                          <td className="num">{back > 0 ? <span className="badge pending">{n(back)}</span> : <span className="muted">0</span>}</td>
                          <td className={`num ${r.lo}`}>{l.item_id ? n(l.in_stock) : <span className="muted small">Not stock</span>}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {o.deliveries.length > 0 && (
                <div className="table-wrap">
                  <table className={r.collapse}>
                    <thead><tr><th>Delivery note</th><th>Goods</th><th className={r.lo}>From</th><th>Shipped</th><th>Invoice</th><th>Status</th><th /></tr></thead>
                    <tbody>
                      {o.deliveries.map((d) => {
                        const [cls, label] = DN_STATUS[d.status] || ['', d.status];
                        return (
                          <tr key={d.id}>
                            <td><strong>{d.number}</strong>{d.notes && <span className="muted small" style={{ display: 'block' }}>{d.notes}</span>}</td>
                            <td className="wrap">{d.lines.map((x) => `${n(x.quantity)} × ${x.description}${x.bin ? ` (bin ${x.bin})` : ''}`).join(', ')}</td>
                            <td className={r.lo}>{d.location || '-'}</td>
                            <td className="wrap">{d.delivered_on ? <>{day(d.delivered_on)}{d.carrier && <span className="muted small" style={{ display: 'block' }}>{d.carrier}{d.tracking_number ? ` · ${d.tracking_number}` : ''}</span>}{d.received_by && <span className="muted small" style={{ display: 'block' }}>Signed: {d.received_by}</span>}{extras.emails[d.id] && <span className="muted small" style={{ display: 'block' }} title={extras.emails[d.id].detail || extras.emails[d.id].address || undefined}>{EMAIL_LABEL[extras.emails[d.id].status]}{extras.emails[d.id].status !== 'queued' && extras.emails[d.id].detail ? `: ${extras.emails[d.id].detail}` : ''}</span>}</> : <span className="muted">Not yet</span>}</td>
                            <td>{d.invoice_id ? <><Link href={`/dashboard/accounting/invoice/${d.invoice_id}`}>{d.invoice_number}</Link> <span className={`badge ${d.invoice_status}`}>{d.invoice_status}</span></> : <span className="muted">Not yet</span>}</td>
                            <td><span className={`badge ${cls}`}>{label}</span></td>
                            <td>
                              <div className="row-actions">
                                {d.status !== 'cancelled' && <Link className="button small" href={`/dashboard/inventory/print/delivery/${d.id}`} aria-label={`Print ${d.number}`}>Print</Link>}
                                {canEdit && <>
                                  {d.status === 'delivered' && !extras.signed.includes(d.id) && <button className="small" disabled={busy} onClick={() => setSigning(d)}>Get signature</button>}
                                  {d.status === 'picking' && <>
                                    <button className="small primary" disabled={busy} onClick={() => setDelivering({ order: o, dn: d })}>Mark delivered</button>
                                    <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${d.number}? The goods go back to owed.`))) act('cancel_delivery', { p_delivery: d.id }, 'Delivery note cancelled', d.number); }}>Cancel</button>
                                  </>}
                                  {d.status === 'delivered' && (!d.invoice_id || d.invoice_status === 'void') && (
                                    <button className="small" disabled={busy} onClick={() => act('invoice_delivery', { p_delivery: d.id }, 'Invoice drafted', `${d.number} is ready to send from Accounting`)}>Invoice delivery</button>
                                  )}
                                </>}
                              </div>
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </section>
          ))}
        </>
      )}
      {picking && <PickModal order={picking} places={data.locations} onClose={() => setPicking(null)} onDone={async (num) => { setPicking(null); toast.success('Delivery note ready to pick', { detail: num }); await load(); }} />}
      {signing && <SignatureModal title={`Sign for ${signing.number}`} action="Save signature" line="The person receiving the goods signs here. It prints on the delivery note." onClose={() => setSigning(null)}
        onSign={async (name, signature) => { await rpc('inventory', 'delivery_sign', { p_delivery: signing.id, p_name: name, p_signature: signature }); setSigning(null); toast.success('Signature saved', { detail: signing.number }); await load(); }} />}
      {delivering && <DeliverModal order={delivering.order} dn={delivering.dn} onClose={() => setDelivering(null)} onDone={async () => { const num = delivering.dn.number; setDelivering(null); toast.success('Delivered', { detail: `${num}: stock is out and cost of sales posted` }); await load(); }} />}
    </div>
  );
}

function PickModal({ order, places, onClose, onDone }: { order: Order; places: Place[]; onClose: () => void; onDone: (num: string) => void }) {
  const open = order.lines.filter((l) => Number(l.owed) - Number(l.picking) > 0);
  const [place, setPlace] = useState(places.find((p) => p.is_main)?.id || places[0]?.id || '');
  const [notes, setNotes] = useState('');
  const [want, setWant] = useState<Record<number, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const res = await rpc<{ number: string }>('revenue', 'create_delivery', { p_order: order.id, p_data: {
          location_id: place, notes, lines: open.map((l) => ({ line_no: l.line_no, quantity: Number(want[l.line_no] || 0) })) } });
        onDone(res.number);
      } catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title={`Pick ${so(order.number)} for ${order.customer}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Pick from
            <select value={place} onChange={(e) => setPlace(e.target.value)}>{places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select>
          </label>
          <label>Notes for the driver<input maxLength={500} placeholder="Dock, access times, packing" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        </div>
        <div className="row-actions" style={{ margin: 'var(--s-3) 0 var(--s-2)' }}>
          <span className="muted small">Enter what goes on this delivery. Anything left stays on backorder.</span>
          <button type="button" className="small" onClick={() => setWant(Object.fromEntries(open.map((l) => [l.line_no, String(l.item_id ? Math.min(Number(l.owed) - Number(l.picking), Number(l.in_stock || 0)) : Number(l.owed) - Number(l.picking))])))}>Everything in stock</button>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Line</th><th className="num">Owed</th><th className="num">In stock</th><th className="num">Deliver now</th></tr></thead>
            <tbody>
              {open.map((l) => (
                <tr key={l.line_no}>
                  <td className="wrap">{l.description}</td>
                  <td className="num">{n(Number(l.owed) - Number(l.picking))}</td>
                  <td className="num">{l.item_id ? n(l.in_stock) : '-'}</td>
                  <td className="num"><input aria-label={`Deliver now of ${l.description}`} type="number" min="0" max={Number(l.owed) - Number(l.picking)} step={l.item_id ? '1' : '0.01'} style={{ width: 90 }}
                    value={want[l.line_no] || ''} onChange={(e) => setWant({ ...want, [l.line_no]: e.target.value })} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Creating…' : 'Create delivery note'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function DeliverModal({ order, dn, onClose, onDone }: { order: Order; dn: Delivery; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(today());
  const [carrier, setCarrier] = useState('');
  const [tracking, setTracking] = useState('');
  const [signed, setSigned] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        await rpc('revenue', 'confirm_delivery', { p_delivery: dn.id, p_data: { delivered_on: date, carrier, tracking_number: tracking, received_by: signed } });
        onDone();
      } catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title={`Deliver ${dn.number} to ${order.customer}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">{dn.lines.map((x) => `${n(x.quantity)} × ${x.description}`).join(', ')} leave {dn.location || 'the warehouse'}.</p>
        <div className="form-grid">
          <label>Delivered on<input type="date" required max={today()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Carrier<input maxLength={80} placeholder="DHL, own van, collected" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking number<input maxLength={100} placeholder="Optional" value={tracking} onChange={(e) => setTracking(e.target.value)} /></label>
          <label>Signed for by<input maxLength={120} placeholder="Name on the proof of delivery" value={signed} onChange={(e) => setSigned(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Recording…' : 'Mark delivered'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
