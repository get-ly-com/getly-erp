import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Purchase price benchmark (migration 6050): the same stock item bought from two or more suppliers in the last 12 months,
// each supplier's average unit price, the best price, and the saving if the whole year's volume had been bought at the best price.
// Prices and supplier colours come from existing logic (procure._purchase_prices, the supplier scorecard); this only lays them side by side.
// Owners, admins and accountants only; for anyone else, or before 6050 is applied, nothing is drawn.

type Supplier = {
  vendor_id: string; name: string; avg_unit: number; last_unit: number; last_on: string; qty: number; spend: number;
  orders: number; over_best_pct: number; extra: number; is_best: boolean; risk: string | null;
};
type Item = {
  item_id: string; item: string; sku: string | null; best_unit: number; best_vendor: string | null; best_qty: number; total_qty: number;
  spend: number; gap_pct: number; saving: number; check_units: boolean; small_best: boolean; vendors: Supplier[];
};
type Benchmark = {
  currency: string;
  summary: { items_compared: number; items_flagged: number; saving: number; spend_flagged: number; check_units: number; suppliers: number };
  items: Item[];
};

const TONE: Record<string, string> = { red: 'failed', yellow: 'pending', green: 'paid' };
const FIRST_SHOWN = 8;

export default function BuyPriceBenchmark() {
  const [b, setB] = useState<Benchmark | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Benchmark>('analytics', 'buy_price_benchmark', {}).then((d) => live && setB(d)).catch(() => live && setB(null));
    return () => { live = false; };
  }, []);

  if (!b || !b.summary || b.summary.items_compared === 0) return null;
  const s = b.summary;
  const shown = all ? b.items : b.items.slice(0, FIRST_SHOWN);

  return (
    <section className="card stack" id="buy-price" aria-label="Purchase price benchmark">
      <h3 style={{ margin: 0 }}><NewTag />Same item, different supplier prices</h3>
      {s.items_flagged === 0 ? (
        <p className="muted" style={{ margin: 0 }}>
          {s.items_compared} item{s.items_compared === 1 ? '' : 's'} bought from more than one supplier in the last 12 months, and the prices are within 2% of each other.
        </p>
      ) : (
        <>
          <strong style={{ fontSize: 18 }}>
            Buying at the best supplier price would have saved {money(s.saving, b.currency)} in the last 12 months.
          </strong>
          <p className="muted" style={{ margin: 0 }}>
            {s.items_flagged} of {s.items_compared} items bought from more than one supplier cost more from one of them. Each supplier’s price is its
            average over the year, in {b.currency}. The saving assumes the best supplier could have supplied the whole volume at the same price.
            {s.check_units > 0 && ` ${s.check_units} item${s.check_units === 1 ? '' : 's'} with a gap above 3 times look like different pack sizes and are left out of the total.`}
          </p>
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Supplier</th><th>Average price</th><th>Latest price</th><th>Bought</th><th>Above best</th><th>Extra paid</th></tr></thead>
            <tbody>{shown.map((it) => it.vendors.map((v, idx) => (
              <tr key={`${it.item_id}-${v.vendor_id}`}>
                {idx === 0 && (
                  <td rowSpan={it.vendors.length}>
                    <Link href={`/dashboard/inventory?item=${it.item_id}`}>{it.item}</Link>
                    {it.sku && <div className="muted small">{it.sku}</div>}
                    <div className="small"><strong>Save {money(it.saving, b.currency)}</strong></div>
                    {it.check_units && <div className="muted small">Check units: the prices are very far apart</div>}
                    {!it.check_units && it.small_best && <div className="muted small">Best price was on a small order</div>}
                  </td>
                )}
                <td>
                  {v.name}{' '}
                  {v.is_best && <span className="badge paid">Best</span>}{' '}
                  {v.risk && v.risk !== 'green' && <span className={`badge ${TONE[v.risk] || ''}`}>{v.risk === 'red' ? 'High risk' : 'Watch'}</span>}
                </td>
                <td>{money(v.avg_unit, b.currency)}</td>
                <td>{money(v.last_unit, b.currency)}<div className="muted small">{formatDate(v.last_on)}</div></td>
                <td>{v.qty}<div className="muted small">{v.orders} order{v.orders === 1 ? '' : 's'}</div></td>
                <td>{v.is_best ? '—' : `+${v.over_best_pct}%`}</td>
                <td>{v.is_best ? '—' : money(v.extra, b.currency)}</td>
              </tr>)))}</tbody>
          </table></div>
          {b.items.length > FIRST_SHOWN && (
            <button type="button" className="btn" onClick={() => setAll(!all)}>
              {all ? 'Show fewer' : `Show all ${b.items.length} items`}
            </button>
          )}
          <p className="muted small" style={{ margin: 0 }}>
            Supplier risk comes from the Supplier Performance score. A cheaper supplier that is rated high risk may not be the right one to move to.
          </p>
        </>
      )}
    </section>
  );
}
