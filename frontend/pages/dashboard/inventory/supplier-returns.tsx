import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SupplierReturns() {
  return <AppShell><SupplierReturnsApp /></AppShell>;
}

type Returnable = { bill_id: string; bill_number: string; vendor: string; currency: string; balance: number; item_id: string; description: string;
  billed: number; unit_cost: number; returned: number; can_return: number; in_stock: number };
type Rtv = { id: string; number: string; status: string; reason: string; bill_id: string; bill_number: string; vendor: string; currency: string;
  location: string | null; shipped_on: string | null; carrier: string | null; tracking_number: string | null; stock_cost: number;
  credit_amount: number | null; credit_number: string | null; lines: { description: string; quantity: number; unit_cost: number }[] };
type Place = { id: string; name: string; is_main: boolean };

const STATUS: Record<string, [string, string]> = { draft: ['pending', 'Ready to ship'], shipped: ['posted', 'Shipped, credited'], cancelled: ['cancelled', 'Cancelled'] };
const msg = (err: unknown) => (err instanceof Error ? err.message : String(err));

function SupplierReturnsApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<{ returns: Rtv[]; returnable: Returnable[]; locations: Place[] } | null>(null);
  const [error, setError] = useState('');
  const [raising, setRaising] = useState(false);
  const [shipping, setShipping] = useState<Rtv | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('inventory', 'supplier_returns_list')); setError(''); } catch (err) { setError(msg(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <PageHead title="Returns to supplier" line="Send faulty or surplus stock back on the bill it came on. Shipping it takes the stock out and books a debit note as a vendor credit against the bill.">
      {canEdit && <button className="primary" disabled={!data?.returnable.length} onClick={() => setRaising(true)}>New return</button>}
    </PageHead>
  );

  if (error && !data) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Returns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><InventoryNav />{head}<SkeletonTable rows={4} columns={7} /></div>;

  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {data.returns.length === 0 ? (
        <div className="card"><EmptyState icon="quote" title="No returns to suppliers" line="Returns go against an approved bill with stock items that still has a balance." action={{ label: 'Go to goods in', href: '/dashboard/inventory/receiving' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Return</th><th>Supplier</th><th>Goods</th><th>Shipped</th><th className="num">Stock cost</th><th>Debit note</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.returns.map((x) => {
                const [cls, label] = STATUS[x.status] || ['', x.status];
                return (
                  <tr key={x.id}>
                    <td><strong>{x.number}</strong><span className="muted small" style={{ display: 'block' }}>on <Link href="/dashboard/accounting/bills">{x.bill_number}</Link></span></td>
                    <td className="wrap">{x.vendor}<span className="muted small" style={{ display: 'block' }}>{x.reason}</span></td>
                    <td className="wrap">{x.lines.map((l) => `${l.quantity} × ${l.description}`).join(', ')}</td>
                    <td className="wrap">{x.shipped_on ? <>{formatDate(x.shipped_on)}<span className="muted small" style={{ display: 'block' }}>{[x.carrier, x.tracking_number].filter(Boolean).join(' · ')}</span></> : <span className="muted">Not yet</span>}</td>
                    <td className="num">{x.status === 'shipped' ? money(x.stock_cost) : '-'}</td>
                    <td>{x.credit_number ? <>{x.credit_number} · {money(x.credit_amount || 0, x.currency)}</> : <span className="muted">Not yet</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span></td>
                    <td>
                      {canEdit && x.status === 'draft' && (
                        <div className="row-actions">
                          <button className="small primary" disabled={busy} onClick={() => setShipping(x)}>Ship and credit</button>
                          <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${x.number}?`))) run(async () => {
                            try { await rpc('inventory', 'cancel_supplier_return', { p_return: x.id }); toast.success('Return cancelled', { detail: x.number }); await load(); }
                            catch (err) { toast.error('That didn’t work', { detail: msg(err) }); }
                          }); }}>Cancel</button>
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {raising && <RaiseModal rows={data.returnable} places={data.locations} onClose={() => setRaising(false)} onDone={async (num) => { setRaising(false); toast.success('Return ready to ship', { detail: num }); await load(); }} />}
      {shipping && <ShipModal rtv={shipping} onClose={() => setShipping(null)} onDone={async () => { const num = shipping.number; setShipping(null); toast.success('Shipped back', { detail: `${num}: stock out, vendor credit booked` }); await load(); }} />}
    </div>
  );
}

function RaiseModal({ rows, places, onClose, onDone }: { rows: Returnable[]; places: Place[]; onClose: () => void; onDone: (num: string) => void }) {
  const bills = useMemo(() => Array.from(new Map(rows.map((x) => [x.bill_id, x])).values()), [rows]);
  const [bill, setBill] = useState(bills[0]?.bill_id || '');
  const [place, setPlace] = useState(places.find((p) => p.is_main)?.id || places[0]?.id || '');
  const [reason, setReason] = useState('');
  const [want, setWant] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const mine = rows.filter((x) => x.bill_id === bill);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const res = await rpc<{ number: string }>('inventory', 'create_supplier_return', { p_data: { bill_id: bill, location_id: place, reason,
          lines: mine.map((x) => ({ item_id: x.item_id, quantity: Number(want[x.item_id] || 0) })) } });
        onDone(res.number);
      } catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title="New return to supplier" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Bill
            <select value={bill} onChange={(e) => { setBill(e.target.value); setWant({}); }}>
              {bills.map((b) => <option key={b.bill_id} value={b.bill_id}>{b.bill_number} · {b.vendor} ({money(b.balance, b.currency)} owed)</option>)}
            </select>
          </label>
          <label>Ships from<select value={place} onChange={(e) => setPlace(e.target.value)}>{places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label>Reason<input required maxLength={300} placeholder="Damaged on arrival, wrong spec, supplier RA number" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
        </div>
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          <table>
            <thead><tr><th>Item</th><th className="num">Billed cost</th><th className="num">Can send back</th><th className="num">In stock</th><th className="num">Sending back</th></tr></thead>
            <tbody>
              {mine.map((x) => (
                <tr key={x.item_id}>
                  <td className="wrap">{x.description}</td>
                  <td className="num">{money(x.unit_cost, x.currency)}</td>
                  <td className="num">{x.can_return}</td>
                  <td className="num">{x.in_stock}</td>
                  <td className="num"><input aria-label={`Sending back of ${x.description}`} type="number" min="0" step="1" max={Math.min(x.can_return, x.in_stock)} style={{ width: 90 }}
                    value={want[x.item_id] || ''} onChange={(e) => setWant({ ...want, [x.item_id]: e.target.value })} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Create return'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ShipModal({ rtv, onClose, onDone }: { rtv: Rtv; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(today());
  const [carrier, setCarrier] = useState('');
  const [tracking, setTracking] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const value = rtv.lines.reduce((s, l) => s + l.quantity * Number(l.unit_cost), 0);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try { await rpc('inventory', 'ship_supplier_return', { p_return: rtv.id, p_data: { shipped_on: date, carrier, tracking_number: tracking } }); onDone(); }
      catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={`Ship ${rtv.number} to ${rtv.vendor}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">This takes the goods out of {rtv.location || 'stock'} and books a vendor credit of {money(value, rtv.currency)} against {rtv.bill_number}.</p>
        <div className="form-grid">
          <label>Shipped on<input type="date" required max={today()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Carrier<input maxLength={80} placeholder="UPS, own van, supplier collected" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking number<input maxLength={100} placeholder="Optional" value={tracking} onChange={(e) => setTracking(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Shipping…' : 'Ship and book credit'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
