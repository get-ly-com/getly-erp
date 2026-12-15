import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Customer price erosion (6560): customers whose realised price per item keeps falling over the year, and the revenue
// (which is margin, the cost did not fall) given up. Owners, admins and accountants only (same as the CEO view).
// Hides itself until 6560 is applied, when the person may not see it, or when nobody is eroding.

type Cause = 'discounts' | 'price_drift' | 'bigger_orders';
type Item = {
  item: string; cause: Cause; days_bought: number; first_on: string; last_on: string; was: number; now: number; drop_pct: number;
  lost: number; cost: number | null; margin_was_pct: number | null; margin_now_pct: number | null; below_cost: boolean;
  series: { on: string; price: number }[];
};
type Cust = { customer_id: string; name: string; lost: number; items_count: number; items: Item[] };
type View = {
  base: string; days: number; sentence: string | null; customers_flagged: number; items_flagged: number; lost: number;
  set_aside: { list_price: number; bigger_orders: number }; foreign_orders_skipped: number; customers: Cust[];
};

const CAUSE: Record<Cause, string> = {
  discounts: 'Bigger discounts, same list price',
  price_drift: 'Lower price each time they buy',
  bigger_orders: 'Buying more, so a volume price'
};
const SHOWN = 5;

export default function CustomerPriceErosion() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => {
    let live = true;
    rpc<View>('analytics', 'customer_price_erosion', { p_days: 365, p_limit: 50 }).then((x) => live && setV(x)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);
  if (!v || v.customers_flagged === 0) return null;

  const m = (n: number) => money(n, v.base, 2);
  const rows = all ? v.customers : v.customers.slice(0, SHOWN);

  return (
    <div id="price-erosion">
      <Card title={<><NewTag />Customers paying less per item than before</>} aside={<span className="muted">{m(v.lost)} lost in {v.days} days</span>}>
        {v.sentence && <p style={{ margin: 0 }}>{v.sentence}</p>}
        <ul style={{ listStyle: 'none', padding: 0, margin: '12px 0 0' }}>
          {rows.map((c) => (
            <li key={c.customer_id} style={{ padding: '8px 0', borderTop: '1px solid var(--border, #e4e7ec)' }}>
              <strong>{c.name}</strong>
              <span className="muted"> · {m(c.lost)} lost on {c.items_count} item{c.items_count === 1 ? '' : 's'}</span>
              <ul style={{ listStyle: 'none', padding: 0, margin: '4px 0 0' }}>
                {c.items.map((i) => (
                  <li key={i.item} className="small" style={{ margin: '2px 0' }}>
                    {i.item}: {m(i.was)} to {m(i.now)} a unit (down {i.drop_pct}%), {m(i.lost)} lost
                    <span className="muted"> · {CAUSE[i.cause]}{i.cause === 'bigger_orders' ? ', not counted' : ''} · {i.days_bought} orders, {formatDate(i.first_on)} to {formatDate(i.last_on)}</span>
                    {i.below_cost && i.cost != null && <span style={{ color: 'var(--bad)' }}> · now below cost ({m(i.cost)})</span>}
                    {!i.below_cost && i.margin_was_pct != null && i.margin_now_pct != null && (
                      <span className="muted"> · margin {i.margin_was_pct}% to {i.margin_now_pct}%</span>
                    )}
                  </li>
                ))}
              </ul>
            </li>
          ))}
        </ul>
        {v.customers.length > SHOWN && (
          <button type="button" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${v.customers.length}`}</button>
        )}
        <p className="muted small" style={{ margin: '8px 0 0' }}>
          Compares the earlier and later half of each customer&apos;s purchases of an item (at least 4 order days, down 3% or more, falling on 2 or more steps).
          {v.set_aside.list_price > 0 && ` ${v.set_aside.list_price} set aside because your price to everyone fell.`}
          {v.set_aside.bigger_orders > 0 && ` ${v.set_aside.bigger_orders} set aside as volume prices.`}
          {v.foreign_orders_skipped > 0 && ` ${v.foreign_orders_skipped} till or shop order${v.foreign_orders_skipped === 1 ? '' : 's'} in another currency left out.`}
        </p>
      </Card>
    </div>
  );
}
