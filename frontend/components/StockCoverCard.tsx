import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Stock cover days (migration 6610): days of stock left per item at the recent sales rate. Running out soon, and cash
// sitting in surplus stock. Owners, admins and accountants only; for anyone else, or before 6610 is applied, nothing is drawn.

type Row = {
  item_id: string; sku: string | null; name: string; unit: string | null; on_hand: number; daily_rate: number;
  cover_days: number | null; stock_value: number; surplus_value: number; order_qty: number | null; kind: 'out' | 'soon' | 'excess' | 'dead';
};
type Cover = {
  currency: string; sentence: string; rule: string;
  counts: { out: number; soon: number; excess: number; dead: number; excess_value: number; dead_value: number };
  running_out: Row[]; too_much: Row[]; no_sales: Row[];
};

const SHOWN = 5;
const num = (v: number) => (Math.round(Number(v) * 10) / 10).toLocaleString();

export default function StockCoverCard() {
  const tenantId = useAccount()?.tenantId || '';
  const [c, setC] = useState<Cover | null>(null);
  const [more, setMore] = useState(false);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Cover>('analytics', 'stock_cover_days').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenantId]);

  if (!c) return null;
  const k = c.counts;
  const runNow = k.out + k.soon;
  const tied = Number(k.excess_value) + Number(k.dead_value);
  if (runNow === 0 && tied <= 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const cap = (rows: Row[]) => (more ? rows : rows.slice(0, SHOWN));

  return (
    <section className="card stack" id="stock-cover" aria-label="Stock cover days">
      <span><NewTag /><span className="muted">Stock cover days</span></span>
      <p style={{ margin: 0 }}>{c.sentence}</p>

      {c.running_out.length > 0 && (
        <div className="stack">
          <strong>Running out ({runNow})</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {cap(c.running_out).map((r) => (
              <li key={r.item_id}>
                {r.name}{r.sku ? ` (${r.sku})` : ''}:{' '}
                <strong style={{ color: r.kind === 'out' ? 'var(--danger, #b42318)' : 'var(--warn, #b54708)' }}>
                  {r.kind === 'out' ? 'out of stock' : `${num(Number(r.cover_days))} days left`}
                </strong>
                <span className="muted"> · sells {num(r.daily_rate)}/day, order about {num(Number(r.order_qty))} for 30 days</span>
              </li>
            ))}
          </ul>
        </div>
      )}

      {(c.too_much.length > 0 || c.no_sales.length > 0) && (
        <div className="stack">
          <strong>Too much ({m(tied)} tied up)</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {cap(c.too_much).map((r) => (
              <li key={r.item_id}>
                {r.name}{r.sku ? ` (${r.sku})` : ''}: <strong>{Math.round(Number(r.cover_days))} days of stock</strong>
                <span className="muted"> · {m(r.surplus_value)} above 90 days of sales</span>
              </li>
            ))}
            {cap(c.no_sales).map((r) => (
              <li key={r.item_id}>
                {r.name}{r.sku ? ` (${r.sku})` : ''}: <strong>no sales in 6 months</strong>
                <span className="muted"> · {m(r.stock_value)} on the shelf</span>
              </li>
            ))}
          </ul>
        </div>
      )}

      <p className="muted" style={{ margin: 0 }}>
        {c.rule}{' '}
        {(c.running_out.length > SHOWN || c.too_much.length + c.no_sales.length > SHOWN) && (
          <button type="button" className="link" onClick={() => setMore(!more)}>{more ? 'Show fewer' : 'Show more'}</button>
        )}
        {' '}<Link href="/dashboard/inventory/smart-reorder">Plan the buying and clear-outs in Smart Reorder</Link>
      </p>
    </section>
  );
}
