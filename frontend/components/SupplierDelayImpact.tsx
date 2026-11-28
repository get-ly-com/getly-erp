// "What if this supplier is late?" (migration 1593). Rules only, no AI.
// Uses 90-day usage, open purchase order dates and the company's own purchase history.
// Hides itself if the function is not there yet, so the supplier drawer is unchanged until the migration is applied.
import { useEffect, useState } from 'react';
import { DrawerSection } from '@/components/AccountingKit';
import { qty } from '@/components/OpsKit';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

type Status = 'short' | 'short_anyway' | 'covered' | 'no_sales';
type Alt = { vendor_id: string; name: string; unit_price: number | null; last_date: string | null };
type Row = {
  item_id: string; name: string; sku: string | null; unit: string | null; on_hand: number; daily: number;
  po_number: string | null; on_order: number | null; po_due: string | null; overdue: boolean; basis: 'order' | 'reorder';
  planned: string; delayed: string; other_incoming: number; runs_out: string | null;
  short_days: number; short_days_on_time: number; extra_days: number; units_short: number; sales_at_risk: number;
  status: Status; alternatives: Alt[];
};
type Data = {
  vendor: string; delay_days: number; lead_days: number; lead_source: 'supplier' | 'observed' | 'default';
  totals: { items: number; short: number; caused_by_delay: number; units_short: number; sales_at_risk: number; first_gap: string | null };
  items: Row[];
};

const DELAYS = ['7', '14', '30'] as const;
type Delay = typeof DELAYS[number];
const LEAD_NOTE = { supplier: 'set on the supplier', observed: 'from past deliveries', default: 'company default' };
const WARN = { color: 'var(--warn)' };

export default function SupplierDelayImpact({ vendorId }: { vendorId: string }) {
  const [delay, setDelay] = useState<Delay>('14');
  const [data, setData] = useState<Data | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Data>('inventory', 'supplier_delay_impact', { p_vendor: vendorId, p_delay_days: Number(delay) })
      .then((result) => { if (live) setData(result); })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [vendorId, delay]);

  if (hidden) return null;
  const t = data?.totals;
  const shown = (data?.items || []).filter((row) => row.status !== 'no_sales');
  const quiet = (data?.items || []).length - shown.length;

  return (
    <DrawerSection title="If this supplier is late">
      <Segmented label="Delay" size="sm" value={delay} onChange={setDelay}
        options={DELAYS.map((d) => ({ value: d, label: `${d} days late` }))} />
      {!data ? (
        <p className="muted small">Working it out...</p>
      ) : !t || t.items === 0 ? (
        <p className="muted small">No items are linked to this supplier and nothing is on order from them.</p>
      ) : (
        <>
          <p className="small" style={{ margin: '8px 0' }}>
            {t.short === 0
              ? `Stock on hand covers a ${data.delay_days}-day delay for all ${t.items} ${t.items === 1 ? 'item' : 'items'}.`
              : <span style={WARN}>
                  {t.short} of {t.items} {t.items === 1 ? 'item runs' : 'items run'} out
                  {t.first_gap ? ` from ${formatDate(t.first_gap)}` : ''}: about {qty(t.units_short)} units, {money(t.sales_at_risk)} of sales at selling price.
                  {t.caused_by_delay < t.short ? ` ${t.short - t.caused_by_delay} would run short even on time.` : ''}
                </span>}
          </p>
          {shown.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr><th>Item</th><th className="num">Lasts until</th><th className="num">Arrives</th><th className="num">Short</th></tr>
                </thead>
                <tbody>
                  {shown.map((row) => (
                    <tr key={row.item_id}>
                      <td>
                        <span className={styles.title}>{row.name}</span>
                        <span className={styles.sub}>
                          {qty(row.on_hand)} on hand, uses {qty(row.daily)} a day
                          {row.other_incoming > 0 ? `, ${qty(row.other_incoming)} coming from other suppliers` : ''}
                        </span>
                        {row.short_days > 0 && row.alternatives.length > 0 && (
                          <span className={styles.sub}>
                            Bought before from {row.alternatives.slice(0, 3).map((a) => `${a.name}${a.unit_price ? ` at ${money(a.unit_price)}` : ''}`).join(', ')}
                          </span>
                        )}
                      </td>
                      <td className="num">{row.runs_out ? formatDate(row.runs_out) : '-'}</td>
                      <td className="num">
                        {formatDate(row.delayed)}
                        <span className={styles.sub}>
                          {row.basis === 'order'
                            ? `${row.po_number}${row.overdue ? ', already overdue' : `, due ${formatDate(row.po_due)}`}`
                            : 'No open order: if ordered today'}
                        </span>
                      </td>
                      <td className="num">
                        {row.short_days > 0
                          ? <span style={WARN}>{row.short_days} days<span className={styles.sub}>{qty(row.units_short)} units, {money(row.sales_at_risk)}</span></span>
                          : <span className="muted">Covered</span>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small" style={{ marginTop: 8 }}>
            Daily use is what went out in the last 90 days. Lead time {data.lead_days} days ({LEAD_NOTE[data.lead_source]}).
            {quiet > 0 ? ` ${quiet} ${quiet === 1 ? 'item has' : 'items have'} no sales in 90 days and ${quiet === 1 ? 'is' : 'are'} left out.` : ''}
          </p>
        </>
      )}
    </DrawerSection>
  );
}
