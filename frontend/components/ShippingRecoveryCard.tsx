import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { amount } from '@/components/ShopNav';

// Unrecovered shipping (migration 7390): delivered orders where the shop's own delivery rules say the customer should
// have paid for delivery but was charged nothing or less. Owners, admins and accountants only; for anyone else, or
// before 7390 is applied, nothing is drawn.

type Row = {
  order_id: string; number: number; on: string; customer: string | null; subtotal: number; charged: number;
  expected: number; gap: number; courier_fee: number | null; basis: 'zone_rate' | 'flat_fee';
};
type Recovery = {
  days: number; currency: string; orders: number; not_charged: number; under_charged: number;
  missed: number; courier_paid: number; top: Row[];
};

export default function ShippingRecoveryCard() {
  const [d, setD] = useState<Recovery | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Recovery>('commerce', 'shipping_recovery', { p_days: 90 }).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.orders) return null;
  const m = (v: number | null) => amount(Number(v) || 0, d.currency);
  return (
    <section className="card stack" id="shipping-recovery" aria-label="Unrecovered shipping">
      <span className="muted">Unrecovered shipping · last {d.days} days</span>
      <strong style={{ fontSize: 28, color: 'var(--danger, #b42318)' }}>{m(d.missed)}</strong>
      <p style={{ margin: 0 }}>
        {d.orders} delivered {d.orders === 1 ? 'order was' : 'orders were'} charged less for delivery than your own shipping rules ask
        ({d.not_charged} not charged at all, {d.under_charged} charged too little).
        {Number(d.courier_paid) > 0 ? ` Couriers were paid ${m(d.courier_paid)} for these parcels.` : ''}
      </p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Order</th><th>Customer</th><th>Subtotal</th><th>Charged</th><th>Should be</th><th>Missed</th><th>Courier cost</th></tr></thead>
          <tbody>
            {d.top.slice(0, 8).map((r) => (
              <tr key={r.order_id}>
                <td>#{r.number}</td>
                <td>{r.customer || '—'}</td>
                <td>{m(r.subtotal)}</td>
                <td>{m(r.charged)}</td>
                <td title={r.basis === 'zone_rate' ? 'Cheapest rate for the delivery zone' : 'Flat delivery fee'}>{m(r.expected)}</td>
                <td><strong>{m(r.gap)}</strong></td>
                <td>{r.courier_fee != null ? m(r.courier_fee) : '—'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0 }}>
        Pickup orders, free-shipping codes and orders over your free-delivery line are left out. A reason to check, not proof.
      </p>
    </section>
  );
}
