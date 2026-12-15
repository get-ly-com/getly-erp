import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Freight cost share (migration 7010): the courier fee as a share of each shipped order, and the orders where delivery
// turned a profit into a loss. Owners, admins and accountants only; for anyone else, or before 7010 is applied, nothing is drawn.

type Row = { courier: string; orders: number; freight: number; charged: number; share_pct: number | null; ate_margin: number };
type Order = {
  order_id: string; number: number; placed: string; customer: string; currency: string; courier: string | null; value: number;
  charged: number; freight: number; share_pct: number | null; goods_margin: number; after_freight: number; flag: 'ate_margin' | 'heavy';
};
type Share = {
  currency: string; days: number; heavy_pct: number; orders: number; freight: number; charged: number; net_freight: number;
  share_pct: number | null; recovered_pct: number | null; ate_margin: number; heavy: number; margin_lost: number;
  by_courier: Row[]; orders_to_check: Order[]; sentence: string;
};

export default function FreightShareCard({ tenant }: { tenant: string }) {
  const [s, setS] = useState<Share | null>(null);

  useEffect(() => {
    let live = true;
    setS(null);
    rpc<Share>('analytics', 'freight_share').then((d) => live && setS(d)).catch(() => live && setS(null));
    return () => { live = false; };
  }, [tenant]);

  if (!s || s.orders === 0) return null;
  const m = (v: number, cur = s.currency) => compactMoney(Number(v) || 0, cur);
  const bad = s.ate_margin > 0;

  return (
    <section className="card stack" id="freight-share" aria-label="Freight cost share">
      <span className="muted">Freight cost share · last {s.days} days</span>
      <strong style={{ fontSize: 28, color: bad ? 'var(--danger, #b42318)' : undefined }}>{s.share_pct ?? 0}% of order value</strong>
      <p style={{ margin: 0 }}>{s.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Courier fees {m(s.freight)} · charged to customers {m(s.charged)}
        {s.recovered_pct != null ? ` (${s.recovered_pct}% recovered)` : ''} · {s.heavy} {s.heavy === 1 ? 'order' : 'orders'} at {s.heavy_pct}% or more
      </p>
      {!!s.by_courier.length && (
        <p className="muted" style={{ margin: 0 }}>
          By courier: {s.by_courier.slice(0, 4).map((c) => `${c.courier} ${m(c.freight)}${c.share_pct != null ? ` (${c.share_pct}%)` : ''}`).join(', ')}
        </p>
      )}
      {!!s.orders_to_check.length && (
        <table className="table">
          <thead><tr><th>Order</th><th>Customer</th><th className="num">Value</th><th className="num">Courier fee</th><th className="num">Share</th><th className="num">Profit after delivery</th></tr></thead>
          <tbody>
            {s.orders_to_check.slice(0, 8).map((o) => (
              <tr key={o.order_id}>
                <td>#{o.number}</td>
                <td>{o.customer}</td>
                <td className="num">{m(o.value, o.currency)}</td>
                <td className="num">{m(o.freight, o.currency)}</td>
                <td className="num">{o.share_pct != null ? `${o.share_pct}%` : ''}</td>
                <td className="num" style={{ color: o.flag === 'ate_margin' ? 'var(--danger, #b42318)' : undefined }}>
                  {o.flag === 'ate_margin' ? m(o.after_freight, o.currency) : 'Heavy freight'}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}
