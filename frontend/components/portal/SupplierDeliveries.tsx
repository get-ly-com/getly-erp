import { FormEvent, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { dayText } from '@/lib/marketing';

// Supplier portal: tell the company what is on the way for an order (a delivery notice).
// Their goods-in screen then opens with these quantities, lots and expiry dates filled in.

type Line = { po_line: number; description: string; sku: string | null; ordered: number; outstanding: number };
type Order = { id: string; number: string; expected: string | null; promised: string | null; lines: Line[] };
type Notice = { id: string; number: string; po: string; ship_date: string; arrive_date: string; carrier: string | null; tracking: string | null; status: string;
  lines: { description: string; quantity: number; lot: string | null; expiry: string | null }[] | null };
type Data = { orders: Order[]; notices: Notice[] };

type Props = {
  preview: boolean;
  get: <T>(what: string) => Promise<T>;
  post: (body: Record<string, unknown>) => Promise<any>;
  onError: (e: any) => void;
};

const STATUS: Record<string, [string, string]> = { sent: ['scheduled', 'On the way'], received: ['paid', 'Received'], cancelled: ['closed', 'Cancelled'] };
const num = (value: number) => Number(value).toLocaleString(undefined, { maximumFractionDigits: 3 });

export default function SupplierDeliveries({ preview, get, post, onError }: Props) {
  const [data, setData] = useState<Data | null>(null);
  const [open, setOpen] = useState<Order | null>(null);
  const load = () => get<Data>('deliveries').then(setData, onError);
  useEffect(() => { load(); }, []);

  if (!data) return <section className="card"><SkeletonTable rows={4} columns={4} /></section>;
  if (open) return <NoticeForm order={open} post={post} onClose={() => setOpen(null)} onSent={() => { setOpen(null); load(); }} />;

  return (
    <>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Orders to ship</h3>
        <p className="muted" style={{ marginTop: 0 }}>Tell us what you are sending before it leaves. We get it ready at goods in, so your delivery is checked in faster and your bill matches sooner.</p>
        {data.orders.length === 0 ? <EmptyState compact tone="done" icon="item" title="Nothing waiting to ship" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Order</th><th>Still to send</th><th>Wanted by</th><th /></tr></thead>
            <tbody>{data.orders.map((order) => (
              <tr key={order.id}>
                <td><strong>{order.number}</strong></td>
                <td className="wrap">{(order.lines || []).slice(0, 3).map((l) => `${num(l.outstanding)} × ${l.description}`).join(', ')}{(order.lines || []).length > 3 ? ` and ${order.lines.length - 3} more` : ''}</td>
                <td>{dayText(order.promised || order.expected)}{order.promised && <div className="muted small">You promised</div>}</td>
                <td className="row-actions">{!preview && <button className="small primary" onClick={() => setOpen(order)}>Send delivery notice</button>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Notices you sent</h3>
        {data.notices.length === 0 ? <p className="muted" style={{ margin: 0 }}>None yet.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Notice</th><th>Order</th><th>Items</th><th>Arrives</th><th>Status</th></tr></thead>
            <tbody>{data.notices.map((n) => {
              const [badge, label] = STATUS[n.status] || ['draft', n.status];
              return (
                <tr key={n.id}>
                  <td><strong>{n.number}</strong>{n.tracking && <div className="muted small">{n.carrier ? `${n.carrier} · ` : ''}{n.tracking}</div>}</td>
                  <td>{n.po}</td>
                  <td className="wrap">{(n.lines || []).map((l) => `${num(l.quantity)} × ${l.description}${l.lot ? ` (lot ${l.lot})` : ''}`).join(', ')}</td>
                  <td>{dayText(n.arrive_date)}</td>
                  <td><span className={`badge ${badge}`}>{label}</span></td>
                </tr>
              );
            })}</tbody>
          </table></div>
        )}
      </section>
    </>
  );
}

function NoticeForm({ order, post, onClose, onSent }: { order: Order; post: Props['post']; onClose: () => void; onSent: () => void }) {
  const today = new Date().toISOString().slice(0, 10);
  const [ship, setShip] = useState(today);
  const [arrive, setArrive] = useState(order.promised && order.promised >= today ? order.promised : today);
  const [carrier, setCarrier] = useState('');
  const [tracking, setTracking] = useState('');
  const [note, setNote] = useState('');
  const [lines, setLines] = useState(() => order.lines.map((l) => ({ ...l, quantity: String(l.outstanding), lot_number: '', expiry_date: '' })));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const set = (index: number, patch: Partial<(typeof lines)[number]>) => setLines((rows) => rows.map((row, i) => (i === index ? { ...row, ...patch } : row)));

  const sending = lines.filter((l) => Number(l.quantity) > 0);
  const tooMany = lines.find((l) => Number(l.quantity) > Number(l.outstanding));

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (tooMany) { setError(`${tooMany.description}: only ${num(tooMany.outstanding)} still to send`); return; }
    if (sending.length === 0) { setError('Enter how many of at least one item you are sending'); return; }
    setBusy(true);
    setError('');
    try {
      const result = await post({
        action: 'delivery', id: order.id, ship_date: ship, arrive_date: arrive, carrier, tracking, note,
        lines: sending.map((l) => ({ po_line: l.po_line, quantity: l.quantity, lot_number: l.lot_number, expiry_date: l.expiry_date }))
      });
      toast.success(`Delivery notice ${result?.number || ''} sent`, { detail: 'It is waiting at goods in for when it arrives.' });
      onSent();
    } catch (err: any) {
      setError(err.message);
      setBusy(false);
    }
  };

  return (
    <section className="card">
      <h3 style={{ marginTop: 0 }}>What are you sending for {order.number}?</h3>
      <form onSubmit={submit} style={{ display: 'grid', gap: 'var(--s-4)' }}>
        <div style={{ display: 'grid', gap: 'var(--s-3)', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))' }}>
          <label>Leaves on<input type="date" required min={today} value={ship} onChange={(e) => setShip(e.target.value)} /></label>
          <label>Arrives on<input type="date" required min={ship} value={arrive} onChange={(e) => setArrive(e.target.value)} /></label>
          <label>Carrier<input maxLength={80} placeholder="Optional, e.g. Aramex" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking number<input maxLength={80} placeholder="Optional" value={tracking} onChange={(e) => setTracking(e.target.value)} /></label>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Item</th><th className="num">Still to send</th><th>Sending now</th><th>Lot / batch</th><th>Expiry</th></tr></thead>
          <tbody>{lines.map((line, index) => (
            <tr key={line.po_line}>
              <td className="wrap">{line.description}{line.sku && <div className="muted small">{line.sku}</div>}</td>
              <td className="num">{num(line.outstanding)}</td>
              <td><input aria-label={`Sending now of ${line.description}`} type="number" min="0" max={line.outstanding} step="any" inputMode="decimal" style={{ width: 100 }}
                value={line.quantity} onChange={(e) => set(index, { quantity: e.target.value })} /></td>
              <td><input aria-label={`Lot of ${line.description}`} maxLength={60} placeholder="Optional" style={{ width: 120 }} value={line.lot_number} onChange={(e) => set(index, { lot_number: e.target.value })} /></td>
              <td><input aria-label={`Expiry of ${line.description}`} type="date" value={line.expiry_date} onChange={(e) => set(index, { expiry_date: e.target.value })} /></td>
            </tr>
          ))}</tbody>
        </table></div>
        <label>Note<textarea rows={2} maxLength={1000} placeholder="Optional, e.g. the rest follows next week" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions">
          <button type="button" className="ghost" onClick={onClose} disabled={busy}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send delivery notice'}</button>
        </div>
      </form>
    </section>
  );
}
