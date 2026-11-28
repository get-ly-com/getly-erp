// Supply gaps (migration 1595): items that will run out before their next purchase order is likely to land.
// Rules only: stock on hand / forecast daily demand vs the supplier's promised or expected date, pushed back by
// how late that supplier has usually been. Hides itself if the function is missing or fails.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { ops, qty } from '@/components/OpsKit';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

type Row = {
  item_id: string; name: string; sku: string | null; unit: string | null; on_hand: number; daily_demand: number; run_out_on: string;
  po_id: string; po_number: string; po_status: string; vendor: string | null; due_on: string; due_source: 'promised' | 'expected' | 'lead_time';
  usual_late_days: number; likely_on: string; overdue_days: number; inbound_qty: number; inbound_orders: number;
  gap_days: number; units_short: number; value_short: number; status: 'gap' | 'tight';
};
type Gaps = { checked: number; unchecked: number; gaps: number; tight: number; units_short: number; value_short: number; rows: Row[] };

const SOURCE = { promised: 'supplier promised', expected: 'expected on the PO', lead_time: 'order date + lead time' };
const days = (n: number) => `${n} ${n === 1 ? 'day' : 'days'}`;

export default function SupplyGaps({ onOpenItem }: { onOpenItem?: (itemId: string) => void }) {
  const [data, setData] = useState<Gaps | null>(null);

  useEffect(() => {
    rpc<Gaps>('inventory', 'supply_gaps').then(setData).catch(() => setData(null));
  }, []);

  if (!data || !data.checked) return null;

  if (!data.rows.length) {
    return (
      <p className="muted small">
        Inbound orders: the next delivery is likely to land before stock runs out for all {data.checked} {data.checked === 1 ? 'item' : 'items'} on order.
      </p>
    );
  }

  return (
    <section className="card stack" aria-labelledby="supply-gaps-title">
      <div>
        <h2 id="supply-gaps-title" style={{ margin: 0 }}>Will it run out before the delivery?</h2>
        <p className="muted small" style={{ margin: '4px 0 0' }}>
          {data.gaps > 0
            ? `${data.gaps} ${data.gaps === 1 ? 'item runs' : 'items run'} out before the next order is likely to arrive, about ${qty(data.units_short)} units short (${money(data.value_short)} at cost).`
            : 'No item runs out before its next delivery, but some are within three days.'}
          {' '}Chase or speed up these orders first, or buy a top-up elsewhere.
        </p>
      </div>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Item</th><th className="num">Runs out</th><th>Next order</th><th className="num">Likely to land</th>
              <th className="num">Gap</th><th className={`num ${styles.hideSm}`}>Short</th>
            </tr>
          </thead>
          <tbody>
            {data.rows.map((row) => (
              <tr key={row.item_id}>
                <td className="wrap">
                  {onOpenItem
                    ? <button type="button" className="link" onClick={() => onOpenItem(row.item_id)}><span className={ops.title}>{row.name}</span></button>
                    : <span className={ops.title}>{row.name}</span>}
                  <span className={ops.sub}>{qty(row.on_hand)} {row.unit || ''} on hand · {qty(row.daily_demand)} a day forecast</span>
                </td>
                <td className="num">{formatDate(row.run_out_on)}</td>
                <td className="wrap">
                  <Link href={`/dashboard/accounting/purchase-order/${row.po_id}`}>{row.po_number}</Link>
                  <span className={ops.sub}>
                    {row.vendor || 'No supplier'}{row.po_status === 'draft' || row.po_status === 'pending' ? ' · not approved yet' : ''}
                    {row.inbound_orders > 1 ? ` · ${row.inbound_orders} orders open` : ''}
                  </span>
                </td>
                <td className="num">
                  {formatDate(row.likely_on)}
                  <span className={ops.sub}>
                    {row.overdue_days > 0 ? <span className={ops.bad}>{days(row.overdue_days)} overdue</span> : `${formatDate(row.due_on)}, ${SOURCE[row.due_source]}`}
                    {Number(row.usual_late_days) > 0 && ` · usually ${days(Math.ceil(Number(row.usual_late_days)))} late`}
                  </span>
                </td>
                <td className="num">
                  {row.status === 'gap' ? <strong className={ops.bad}>{days(row.gap_days)}</strong> : <span className="muted">Tight</span>}
                </td>
                <td className={`num ${styles.hideSm}`}>{row.units_short > 0 ? qty(row.units_short) : ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {data.unchecked > 0 && (
        <p className="muted small" style={{ margin: 0 }}>
          {data.unchecked} {data.unchecked === 1 ? 'item' : 'items'} on order {data.unchecked === 1 ? 'has' : 'have'} no sales history yet, so {data.unchecked === 1 ? 'it' : 'they'} can't be checked.
        </p>
      )}
    </section>
  );
}
