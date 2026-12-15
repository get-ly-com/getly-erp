import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Minimum order waste (migration 7480): stock bought above need because of supplier minimums and pack sizes, and the cash
// still tied up in it. Owners, admins and accountants only; for anyone else, or before 7480 is applied, nothing is drawn.

type Item = {
  item_id: string; sku: string | null; name: string; vendor: string | null;
  status: 'tied_up' | 'used_up' | 'not_bought';
  need: number; forced: number; min_order_qty: number | null; pack_size: number | null;
  overbuy_per_order: number; still_sitting: number; cash_tied: number; extra_days: number; carry_cost_year: number;
  sentence: string;
};
type Waste = {
  currency: string; holding_rate_pct: number; items: Item[]; items_count: number; tied_count: number;
  cash_tied_total: number; carry_cost_total: number; overbuy_per_cycle_total: number;
};

export default function MoqWaste({ tenant }: { tenant: string }) {
  const [w, setW] = useState<Waste | null>(null);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Waste>('procure', 'moq_waste').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || !w.items_count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const top = w.items.filter((i) => i.status === 'tied_up').slice(0, 5);

  return (
    <section className="card stack" id="moq-waste" aria-label="Minimum order waste">
      <span className="muted">Minimum order waste</span>
      <strong style={{ fontSize: 18 }}>
        {w.tied_count
          ? `${m(w.cash_tied_total)} tied up in stock bought only to meet supplier minimums`
          : 'Supplier minimums make you overbuy, but the extra has sold'}
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        {w.items_count} item{w.items_count === 1 ? '' : 's'} with a minimum or pack size above need
        {' · '}each round of orders buys {m(w.overbuy_per_cycle_total)} more than needed
        {w.carry_cost_total > 0 ? ` · about ${m(w.carry_cost_total)} a year to hold (${w.holding_rate_pct}% holding rate)` : ''}
      </p>
      {top.map((i) => (
        <div key={i.item_id} className="stack" style={{ gap: 2 }}>
          <span>
            <strong>{i.name}</strong>{i.vendor ? ` · ${i.vendor}` : ''}: {m(i.cash_tied)} tied up, {i.extra_days} days extra
          </span>
          <span className="muted">
            Need {i.need}, forced to {i.forced}
            {i.min_order_qty ? ` (minimum ${i.min_order_qty})` : ''}{i.pack_size ? ` (packs of ${i.pack_size})` : ''}
          </span>
        </div>
      ))}
    </section>
  );
}
