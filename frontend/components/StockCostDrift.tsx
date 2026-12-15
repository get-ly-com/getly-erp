import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Stock cost drift (migration 6000): items whose average cost is far from the latest purchase price, what that does to the
// stock on hand and the last 30 days of margin, and items selling below their latest cost.
// Owners, admins and accountants only; for anyone else, or before 6000 is applied, nothing is drawn.

const DEFAULT_THRESHOLD_PCT = 10;
const SHOWN_ITEMS = 6;
const THRESHOLDS = [5, 10, 20, 30];

type DriftItem = {
  item_id: string; sku: string; item: string; quantity: number; avg_cost: number; latest_cost: number; latest_on: string;
  drift_pct: number; direction: 'up' | 'down'; is_drift: boolean; list_price: number | null;
  list_margin_booked_pct: number | null; list_margin_latest_pct: number | null;
  stock_effect: number; sold_qty: number; sold_effect: number;
  list_below_cost: boolean; below_qty: number; below_loss: number;
};
type Drift = {
  currency: string; min_pct: number; sentence: string; items: DriftItem[];
  drift_items: number; below_cost_items: number; stock_effect_net: number; sold_effect_30d: number;
  below_loss_30d: number; uncosted_items: number;
};

export default function StockCostDrift() {
  const [d, setD] = useState<Drift | null>(null);
  const [pct, setPct] = useState(DEFAULT_THRESHOLD_PCT);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Drift>('analytics', 'cost_drift', { p_min_pct: pct }).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [pct]);

  if (!d) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const nothing = d.items.length === 0;
  const shown = all ? d.items : d.items.slice(0, SHOWN_ITEMS);

  return (
    <section className="card stack" id="cost-drift" aria-label="Stock cost drift">
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
        <NewTag /><strong>Stock cost drift</strong>
        <label className="muted small">Flag a difference of{' '}
          <select value={pct} onChange={(e) => setPct(Number(e.target.value))} aria-label="Cost difference to flag">
            {THRESHOLDS.map((t) => <option key={t} value={t}>{t}% or more</option>)}
          </select>
        </label>
      </div>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {!nothing && (
        <>
          <p className="muted" style={{ margin: 0 }}>
            Stock on hand: {m(Math.abs(d.stock_effect_net))} {d.stock_effect_net >= 0 ? 'under' : 'over'} today&apos;s cost
            {' · '}Last 30 days of sales: margin {d.sold_effect_30d >= 0 ? 'overstated' : 'understated'} by {m(Math.abs(d.sold_effect_30d))}
            {d.below_loss_30d > 0 ? ` · Sold under latest cost: ${m(d.below_loss_30d)}` : ''}
          </p>
          <div style={{ overflowX: 'auto' }}>
            <table>
              <thead>
                <tr><th>Item</th><th>Average cost</th><th>Latest cost</th><th>Difference</th><th>Stock effect</th><th>Note</th></tr>
              </thead>
              <tbody>
                {shown.map((i) => (
                  <tr key={i.item_id}>
                    <td>{i.item}<span className="muted small"> {i.sku}</span></td>
                    <td>{m(i.avg_cost)}</td>
                    <td>{m(i.latest_cost)}</td>
                    <td>{`${i.drift_pct > 0 ? '+' : ''}${i.drift_pct}%`}</td>
                    <td>{i.is_drift ? m(i.stock_effect) : ''}</td>
                    <td style={{ color: i.list_below_cost || i.below_qty > 0 ? 'var(--danger, #b42318)' : undefined }}>
                      {i.list_below_cost ? `List price ${m(i.list_price || 0)} is below cost` : i.below_qty > 0 ? `${i.below_qty} sold below cost (${m(i.below_loss)})` : ''}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {d.items.length > SHOWN_ITEMS && (
            <button type="button" className="small ghost" onClick={() => setAll((v) => !v)}>
              {all ? 'Show fewer' : `Show all ${d.items.length}`}
            </button>
          )}
        </>
      )}
      {d.uncosted_items > 0 && (
        <p className="muted small" style={{ margin: 0 }}>
          {d.uncosted_items} item{d.uncosted_items === 1 ? '' : 's'} bought recently {d.uncosted_items === 1 ? 'has' : 'have'} stock but no average cost, so they cannot be compared.
        </p>
      )}
    </section>
  );
}
