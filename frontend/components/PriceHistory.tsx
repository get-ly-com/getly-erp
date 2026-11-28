// Price history for purchase requests (migration 1594): what this company paid for each stock item before.
// Only this company's own purchase orders are used. Rules only, no AI.
// If the function is missing or fails, nothing is shown, so the page looks as it did before.
import { useEffect, useState } from 'react';
import { call, ops } from '@/components/OpsKit';
import { DrawerSection } from '@/components/AccountingKit';
import { formatDate, money } from '@/lib/api';

type Buy = { price: number; vendor_id: string | null; vendor: string | null; date: string; po_number: string | null };
export type History = {
  item_id: string; orders: number; last: Buy; year_orders: number; year_avg: number | null; year_best: Buy | null;
  by_vendor: Buy[];
};

type Line = { item_id?: string; description?: string; est_price?: string | number; quantity?: string | number; vendor_id?: string };

// How far above a past price an estimate can be before it is pointed out
const ABOVE_PCT = 5;

export function usePriceHistory(itemIds: string[]) {
  const [data, setData] = useState<Map<string, History> | null>(null);
  const ids = Array.from(new Set(itemIds.filter(Boolean))).sort();
  const key = ids.join(',');
  useEffect(() => {
    if (!ids.length) { setData(new Map()); return; }
    let live = true;
    call<History[]>('price_history', { p_items: ids })
      .then((rows) => { if (live) setData(new Map((rows || []).map((row) => [row.item_id, row]))); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return data;
}

const diffPct = (price: number, base: number) => (base > 0 ? Math.round(((price - base) / base) * 100) : 0);

// Plain sentences about one line's estimate against what was paid before. Empty when there is nothing to say.
export function priceNotes(hist: History | undefined, line: Line) {
  if (!hist) return [] as string[];
  const notes: string[] = [];
  const est = Number(line.est_price || 0);
  const last = hist.last;
  notes.push(`Last paid ${money(last.price)}${last.vendor ? ` to ${last.vendor}` : ''} on ${formatDate(last.date)}${last.po_number ? ` (${last.po_number})` : ''}.`);
  if (est > 0 && diffPct(est, Number(last.price)) > ABOVE_PCT) notes.push(`This estimate is ${diffPct(est, Number(last.price))}% above that.`);
  const fromChosen = line.vendor_id ? hist.by_vendor.find((b) => b.vendor_id === line.vendor_id) : null;
  if (fromChosen && fromChosen.vendor_id !== last.vendor_id) notes.push(`From the chosen supplier, last ${money(fromChosen.price)} on ${formatDate(fromChosen.date)}.`);
  const best = hist.year_best;
  if (best && Number(best.price) < Number(last.price) && best.vendor_id !== last.vendor_id) {
    notes.push(`Lowest in the last 12 months: ${money(best.price)}${best.vendor ? ` from ${best.vendor}` : ''} on ${formatDate(best.date)}.`);
  }
  return notes;
}

const lineName = (line: Line, items: any[]) => {
  const item = items.find((row) => row.id === line.item_id);
  return item ? item.name : line.description || 'Item';
};

// Under the lines of the request form: one short paragraph per stock item that was bought before
export function PriceNotes({ lines, items }: { lines: Line[]; items: any[] }) {
  const history = usePriceHistory(lines.map((line) => line.item_id || ''));
  if (!history) return null;
  const rows = lines
    .map((line, index) => ({ line, index, notes: priceNotes(history.get(line.item_id || ''), line) }))
    .filter((row) => row.notes.length);
  if (!rows.length) return null;
  const above = rows.some((row) => row.notes.some((note) => note.startsWith('This estimate')));
  return (
    <div className={ops.callout} style={{ margin: 'var(--s-3) 0' }}>
      <p style={{ marginBottom: 6 }}><strong>{above ? 'Higher than you paid before' : 'What you paid before'}</strong></p>
      {rows.map((row) => (
        <p key={row.index} className="small" style={{ margin: '0 0 4px' }}>
          <strong>{lineName(row.line, items)}:</strong> {row.notes.join(' ')}
        </p>
      ))}
      <p className="muted small" style={{ margin: '6px 0 0' }}>From your own purchase orders, in your own currency.</p>
    </div>
  );
}

// In the request drawer, so whoever approves sees the same thing
export function PriceHistorySection({ lines }: { lines: any[] }) {
  const history = usePriceHistory(lines.map((line) => line.item_id || ''));
  if (!history || !lines.some((line) => history.has(line.item_id))) return null;
  return (
    <DrawerSection title="Price paid before">
      <div className="table-wrap">
        <table>
          <thead><tr><th>Item</th><th className="num">Estimate</th><th className="num">Last paid</th><th className="num">12-month average</th><th className="num">Lowest in 12 months</th></tr></thead>
          <tbody>
            {lines.filter((line) => history.has(line.item_id)).map((line) => {
              const hist = history.get(line.item_id)!;
              const gap = diffPct(Number(line.est_price), Number(hist.last.price));
              return (
                <tr key={line.id || line.item_id}>
                  <td className="wrap">{line.description}<span className={ops.sub}>{hist.orders} {hist.orders === 1 ? 'order' : 'orders'} so far</span></td>
                  <td className="num">{money(line.est_price)}{gap > ABOVE_PCT && <span className={ops.sub}><span className="badge overdue">{gap}% higher</span></span>}</td>
                  <td className="num">{money(hist.last.price)}<span className={ops.sub}>{hist.last.vendor || 'No supplier'} · {formatDate(hist.last.date)}</span></td>
                  <td className="num">{hist.year_avg === null ? <span className="muted">None</span> : money(hist.year_avg)}</td>
                  <td className="num">{hist.year_best ? <>{money(hist.year_best.price)}<span className={ops.sub}>{hist.year_best.vendor || 'No supplier'}</span></> : <span className="muted">None</span>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ marginTop: 8 }}>From your own placed purchase orders (not drafts or cancelled ones), in your own currency. The average is weighted by quantity.</p>
    </DrawerSection>
  );
}
