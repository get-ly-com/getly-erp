import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { cur } from '@/lib/revenue';

// Backorder ageing (migration 6710): partly delivered sales orders, what is still owed, how long customers have waited,
// and whether stock on hand can complete them. For anyone without access, or before 6710 is applied, nothing is drawn.

type Money = Record<string, number>;
type Backorders = {
  orders: number; units: number; value: Money; over_30_orders: number; oldest_days: number | null; sentence: string;
  ready: { orders: number; value: Money };
  buckets: { key: string; label: string; orders: number; units: number; value: Money }[];
  customers: { customer_id: string; customer: string; orders: number; oldest_days: number; ready_orders: number; value: Money }[];
  top_orders: { order_id: string; number: number; customer: string; age_days: number; stock_status: 'ready' | 'partial' | 'waiting'; currency: string; value: number; units: number }[];
};

const money = (m: Money) => {
  const parts = Object.entries(m || {}).map(([c, v]) => cur(v, c));
  return parts.length ? parts.join(' + ') : '-';
};
const STOCK: Record<string, string> = { ready: 'Stock on hand', partial: 'Part in stock', waiting: 'Waiting for stock' };

export default function BackorderAgeing({ tenant }: { tenant: string }) {
  const [b, setB] = useState<Backorders | null>(null);

  useEffect(() => {
    let live = true;
    setB(null);
    rpc<Backorders>('analytics', 'backorder_ageing').then((d) => live && setB(d)).catch(() => live && setB(null));
    return () => { live = false; };
  }, [tenant]);

  if (!b || !b.orders) return null;
  const widest = Math.max(1, ...b.buckets.map((x) => x.orders));

  return (
    <section className="card stack" id="backorders" aria-label="Backorder ageing">
      <span><NewTag /><span className="muted">Backorder ageing</span></span>
      <strong style={{ fontSize: 24 }}>{money(b.value)} still owed</strong>
      <p style={{ margin: 0 }}>{b.sentence}</p>
      <ul style={{ listStyle: 'none', padding: 0, margin: 0 }} aria-label="Orders by age">
        {b.buckets.map((x) => (
          <li key={x.key} style={{ display: 'grid', gridTemplateColumns: '110px 1fr auto', gap: 8, alignItems: 'center' }}>
            <span className="muted">{x.label}</span>
            <div style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
              <div style={{ width: `${(100 * x.orders) / widest}%`, height: '100%',
                background: x.key === 'd61_90' || x.key === 'd90_plus' ? 'var(--warn, #b54708)' : 'var(--ok, #067647)' }} />
            </div>
            <span>{x.orders} {x.orders === 1 ? 'order' : 'orders'}{x.orders ? `, ${money(x.value)}` : ''}</span>
          </li>
        ))}
      </ul>
      {!!b.customers.length && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Customer</th><th>Orders</th><th>Owed</th><th>Waiting</th><th>Can ship now</th></tr></thead>
            <tbody>
              {b.customers.slice(0, 5).map((c) => (
                <tr key={c.customer_id}>
                  <td>{c.customer}</td><td>{c.orders}</td><td>{money(c.value)}</td><td>{c.oldest_days} days</td>
                  <td>{c.ready_orders ? `${c.ready_orders} of ${c.orders}` : 'None'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Oldest first: {b.top_orders.slice(0, 3).map((o) => `SO-${String(o.number).padStart(4, '0')} ${o.customer}, ${o.age_days} days, ${STOCK[o.stock_status].toLowerCase()}`).join('; ')}.
        Stock is shared out oldest order first. Ship from Fulfilment.
      </p>
    </section>
  );
}
