import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Below-cost sales on the Pricing page (migration 7210, analytics.below_cost_sales): invoice lines in the last 90 days
// sold for less than the item cost, split by who sold them, item and customer. Read only. Hides until 7210 is applied
// or for people who cannot open it.

type UserRow = { user_id: string | null; name: string; lines: number; below: number; below_pct: number; lost: number };
type ItemRow = { item_id: string; name: string; lines: number; lost: number; cost: number; cost_basis: string; avg_sold: number };
type CustRow = { customer_id: string | null; name: string; lines: number; lost: number };
type Line = { ref: string; date: string; customer: string; item: string; qty: number; user: string; cost: number;
  cost_basis: string; sold_at: number; under_pct: number; lost: number; deep: boolean };
type Result = { currency: string; days: number; lines_checked: number; lines_below: number; below_pct: number | null;
  lost: number; deep: number; last_7_days: number; not_checked: number; by_user: UserRow[]; by_item: ItemRow[];
  by_customer: CustRow[]; biggest: Line[]; sentence: string };

function Rows({ head, rows }: { head: string[]; rows: (string | number)[][] }) {
  return (
    <table className="table small">
      <thead><tr>{head.map((h) => <th key={h}>{h}</th>)}</tr></thead>
      <tbody>{rows.map((r, i) => <tr key={i}>{r.map((c, j) => <td key={j}>{c}</td>)}</tr>)}</tbody>
    </table>
  );
}

export default function BelowCostSales({ tenant }: { tenant: string }) {
  const [data, setData] = useState<Result | null>(null);
  const [hidden, setHidden] = useState(false);
  const [view, setView] = useState<'user' | 'item' | 'customer' | 'lines'>('user');

  useEffect(() => {
    let live = true;
    rpc<Result>('analytics', 'below_cost_sales')
      .then((d) => { if (live) setData(d); })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [tenant]);

  if (hidden || !data) return null;
  const cur = (v: number) => money(v ?? 0, data.currency, 2);

  return (
    <div id="below-cost">
      <Card title="Sold below cost" aside={<span className="muted small">Last {data.days} days</span>}>
        <p className="small">{data.sentence}</p>
        {data.not_checked > 0 && <p className="muted small">{data.not_checked} line{data.not_checked === 1 ? '' : 's'} not checked: the item has no cost or purchase price.</p>}
        {data.lines_below > 0 && (
          <>
            <div className="row gap">
              {(['user', 'item', 'customer', 'lines'] as const).map((v) => (
                <button key={v} className={view === v ? 'btn btn-sm btn-primary' : 'btn btn-sm'} onClick={() => setView(v)}>
                  {{ user: 'By user', item: 'By item', customer: 'By customer', lines: 'Biggest lines' }[v]}
                </button>
              ))}
            </div>
            {view === 'user' && <Rows head={['User', 'Lines below cost', 'Share of their lines', 'Lost']}
              rows={data.by_user.map((r) => [r.name, r.below, `${r.below_pct}%`, cur(r.lost)])} />}
            {view === 'item' && <Rows head={['Item', 'Lines', 'Cost', 'Average sold at', 'Lost']}
              rows={data.by_item.map((r) => [r.name, r.lines, `${cur(r.cost)} (${r.cost_basis})`, cur(r.avg_sold), cur(r.lost)])} />}
            {view === 'customer' && <Rows head={['Customer', 'Lines', 'Lost']}
              rows={data.by_customer.map((r) => [r.name, r.lines, cur(r.lost)])} />}
            {view === 'lines' && <Rows head={['Invoice', 'Date', 'Customer', 'Item', 'User', 'Cost', 'Sold at', 'Under', 'Lost']}
              rows={data.biggest.map((r) => [r.ref, r.date, r.customer, r.item, r.user, cur(r.cost), cur(r.sold_at),
                `${r.under_pct}%${r.deep ? ' (deep)' : ''}`, cur(r.lost)])} />}
            <p className="muted small">Cost is the item's average cost, or its last purchase price when there is none. Check the cost is right before acting: a wrong cost makes this look worse than it is.</p>
          </>
        )}
      </Card>
    </div>
  );
}
