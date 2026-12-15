import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { cur } from '@/lib/revenue';

// Stale stock reservations (migration 7140): old sales orders with nothing shipped that still hold stock, and the items where
// newer orders are short because of them. For anyone without access, or before 7140 is applied, nothing is drawn.

type Money = Record<string, number>;
type Stale = {
  orders: number; units: number; value: Money; cost: number; picked_orders: number; oldest_days: number | null;
  blocking_orders: number; blocked_items: number; blocked_units: number; sentence: string;
  buckets: { key: string; label: string; orders: number; units: number; value: Money }[];
  items: { item_id: string; sku: string | null; item: string; on_hand: number; stale_held: number; fresh_demand: number; blocked: number }[];
  top_orders: { order_id: string; number: number; customer: string; age_days: number; pick_days: number | null; picked: boolean; blocking: boolean }[];
};

const money = (m: Money) => {
  const parts = Object.entries(m || {}).map(([c, v]) => cur(v, c));
  return parts.length ? parts.join(' + ') : '-';
};
const qty = (v: number) => Number(v || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });
const so = (n: number) => `SO-${String(n).padStart(4, '0')}`;

export default function StaleReservations() {
  const [s, setS] = useState<Stale | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Stale>('analytics', 'stale_reservations').then((d) => live && setS(d)).catch(() => live && setS(null));
    return () => { live = false; };
  }, []);

  if (!s || !s.orders) return null;

  return (
    <section className="card stack" id="stale-reservations" aria-label="Stale stock reservations">
      <span className="muted">Stale stock reservations</span>
      <strong style={{ fontSize: 24 }}>{qty(s.units)} units held by {s.orders} unshipped {s.orders === 1 ? 'order' : 'orders'}</strong>
      <p style={{ margin: 0 }}>{s.sentence}</p>
      <span className="muted small">Sales value {money(s.value)} · stock cost {qty(s.cost)}{s.picked_orders ? ` · ${s.picked_orders} picked over 7 days ago and not sent` : ''}</span>
      {!!s.items.length && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th>In stock</th><th>Held by old orders</th><th>Newer orders want</th><th>Newer orders short</th></tr></thead>
            <tbody>
              {s.items.slice(0, 5).map((i) => (
                <tr key={i.item_id}>
                  <td>{i.sku ? `${i.sku} · ` : ''}{i.item}</td><td>{qty(i.on_hand)}</td><td>{qty(i.stale_held)}</td>
                  <td>{qty(i.fresh_demand)}</td><td><strong>{qty(i.blocked)}</strong></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Oldest first: {s.top_orders.slice(0, 3).map((o) => `${so(o.number)} ${o.customer}, ${o.age_days} days${o.picked ? `, picked ${o.pick_days} days ago` : ''}${o.blocking ? ', blocking newer orders' : ''}`).join('; ')}.
        Ship these, or cancel the order to free the stock.
      </p>
    </section>
  );
}
