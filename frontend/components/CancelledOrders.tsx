import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Cancelled orders (migration 7270): cancellation rate by reason, customer and salesperson, last 90 days.
// Owners, admins and accountants only; for anyone else, or before 7270 is applied, nothing is drawn.

type Money = Record<string, number>;
type Reason = { reason: string; cancelled: number; share: number | null; value: Money; examples: string[] };
type Person = { user_id: string; name: string; orders: number; cancelled: number; rate: number; value: Money; flagged: boolean };
type Customer = { customer_id: string; customer: string; orders: number; cancelled: number; rate: number; value: Money; top_reason: string | null; flagged: boolean };
type Report = {
  orders: number; cancelled: number; rate: number | null; prev_rate: number | null; value: Money; sentence: string;
  reasons: Reason[]; salespeople: Person[]; customers: Customer[];
  cancelled_by: { user_id: string; name: string; cancelled: number }[];
};

const money = (v: Money) => Object.entries(v || {}).map(([c, n]) => compactMoney(Number(n) || 0, c)).join(' + ') || '0';

export default function CancelledOrders({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Report>('analytics', 'cancelled_orders').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || d.orders === 0) return null;
  const up = d.rate != null && d.prev_rate != null && d.rate > d.prev_rate;

  return (
    <section className="card stack" id="cancellations" aria-label="Cancelled orders">
      <span className="muted">Cancelled orders, last 90 days</span>
      <strong style={{ fontSize: 28, color: up ? 'var(--danger, #b42318)' : undefined }}>{d.rate ?? 0}%</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {d.cancelled > 0 && <p className="muted" style={{ margin: 0 }}>Value of cancelled orders: {money(d.value)}</p>}
      {!!d.reasons.length && (
        <div>
          <span className="muted">By reason</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.reasons.slice(0, 5).map((r) => (
              <li key={r.reason}>{r.reason}: {r.cancelled} ({r.share ?? 0}%){r.examples.length ? ` · e.g. "${r.examples[0]}"` : ''}</li>
            ))}
          </ul>
        </div>
      )}
      {!!d.salespeople.length && (
        <div>
          <span className="muted">By salesperson</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.salespeople.slice(0, 5).map((p) => (
              <li key={p.user_id} style={p.flagged ? { color: 'var(--danger, #b42318)' } : undefined}>
                {p.name}: {p.cancelled} of {p.orders} ({p.rate}%){p.flagged ? ' · well above normal' : ''}
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!d.customers.length && (
        <div>
          <span className="muted">By customer</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.customers.slice(0, 5).map((c) => (
              <li key={c.customer_id} style={c.flagged ? { color: 'var(--danger, #b42318)' } : undefined}>
                {c.customer}: {c.cancelled} of {c.orders} ({c.rate}%){c.top_reason ? ` · ${c.top_reason.toLowerCase()}` : ''}
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!d.cancelled_by.length && (
        <p className="muted" style={{ margin: 0 }}>
          Sales orders cancelled by: {d.cancelled_by.map((p) => `${p.name} (${p.cancelled})`).join(', ')}
        </p>
      )}
    </section>
  );
}
