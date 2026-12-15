import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate, money } from '@/lib/api';

// Price Elasticity Finder (migration 6300): every price change of the last 24 months, units a week in the 8 weeks before against
// the 8 weeks after, and the items whose volume held so they can take a rise.
// Owners, admins and accountants only; hides until 6300 is applied, when the person may not see it, or when no price ever changed.

type Ev = { on: string; source: string; result: string; price_pct: number; volume_pct: number; units_week_before: number; units_week_after: number; elasticity: number | null };
type Row = {
  item_id: string; name: string; sku: string | null; price_now?: number; median_elasticity: number; readings: number; why: string; events: Ev[];
  try_pct?: number; try_price?: number; tested_up_to_pct?: number; sales_gain_year?: number | null; profit_gain_year?: number | null;
};
type Result = {
  currency: string; sentence: string;
  rules: { weeks: number; min_units_before: number; min_days_before: number; min_price_move_pct: number; max_try_pct: number };
  counts: { changes: number; measured: number; too_thin: number; overlapping: number; unsteady_price: number; price_barely_moved: number; too_recent: number; can_rise: number; sensitive: number };
  can_rise: Row[]; sensitive: Row[]; waiting: { item_id: string; name: string; changed_on: string; readable_on: string }[];
};

const SHOWN = 6;
const pct = (v: number | null | undefined) => (v == null ? '' : `${v >= 0 ? '+' : ''}${(v * 100).toFixed(1)}%`);

export default function PriceElasticity() {
  const [d, setD] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => {
    let live = true;
    rpc<Result>('analytics', 'price_elasticity').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);
  if (!d || d.counts.changes === 0) return null;

  const c = d.counts;
  const rows = all ? d.can_rise : d.can_rise.slice(0, SHOWN);
  return (
    <section className="card stack" id="elasticity" aria-label="Price elasticity finder">
      <h2 style={{ margin: 0 }}><NewTag />Which items can take a price rise</h2>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Units a week in the {d.rules.weeks} weeks before each price change against the {d.rules.weeks} weeks after, last 24 months. A reading needs at least{' '}
        {d.rules.min_units_before} units and {d.rules.min_days_before} selling days before the change, a steady price in both windows, a realised price move of {d.rules.min_price_move_pct}% or more, and no other change within {d.rules.weeks} weeks.
        {' '}Left out: {c.too_thin} too few sales, {c.overlapping} overlapping changes, {c.unsteady_price} with a promo or unsteady price, {c.price_barely_moved} where the price you sold at hardly moved, {c.too_recent} still too recent.
      </p>

      {rows.length === 0 && <p style={{ margin: 0 }}>No item has a clean reading that says it can take a rise yet.</p>}
      {rows.length > 0 && (
        <table>
          <thead><tr><th>Item</th><th>Last change</th><th>Units a week</th><th>Try</th><th>Why</th></tr></thead>
          <tbody>
            {rows.map((r) => {
              const e = r.events[0];
              return (
                <tr key={r.item_id}>
                  <td>{r.name}{r.sku ? <span className="muted"> {r.sku}</span> : null}</td>
                  <td>{formatDate(e.on)}<br /><span className="muted">price {pct(e.price_pct)}</span></td>
                  <td>{e.units_week_before} to {e.units_week_after}<br /><span className="muted">{pct(e.volume_pct)}</span></td>
                  <td>{r.try_pct != null ? `+${r.try_pct}%` : ''}{r.try_price != null ? <><br /><span className="muted">{money(r.try_price)}</span></> : null}
                    {r.profit_gain_year != null ? <><br /><span className="muted">about {money(r.profit_gain_year)} profit a year</span></> : r.sales_gain_year != null ? <><br /><span className="muted">about {money(r.sales_gain_year)} sales a year</span></> : null}</td>
                  <td className="muted">{r.why}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}
      {d.can_rise.length > SHOWN && <button type="button" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${d.can_rise.length}`}</button>}

      {d.sensitive.length > 0 && (
        <div>
          <strong>Sales followed the price</strong>
          {d.sensitive.slice(0, 5).map((r) => <p key={r.item_id} className="muted" style={{ margin: 0 }}>{r.name}: {r.why}</p>)}
        </div>
      )}
      {d.waiting.length > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Still measuring: {d.waiting.map((w) => `${w.name} (readable ${formatDate(w.readable_on)})`).join(', ')}.
        </p>
      )}
    </section>
  );
}
