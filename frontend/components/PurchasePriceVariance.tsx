import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Purchase price variance (migration 7220): every stock purchase line in the period against the price paid the time before
// (or the item's average cost when there was no earlier purchase), and the extra paid. Prices come from procure._purchase_prices (5330).
// Owners, admins and accountants only; for anyone else, or before 7220 is applied, nothing is drawn.

type Worst = { vendor: string | null; bought_on: string; paid: number; ref: number; ref_on: string | null; basis: 'last_price' | 'average_cost'; pct: number; variance: number };
type Item = { item_id: string; item: string; sku: string | null; lines: number; qty: number; extra: number; saved: number; net: number; check_units: boolean; worst: Worst };
type Report = {
  currency: string; days: number; min_pct: number; from: string;
  summary: { lines_checked: number; lines_up: number; lines_down: number; items_up: number; extra: number; saved: number; net: number; check_units: number };
  suppliers: { vendor_id: string; vendor: string; lines: number; extra: number }[];
  items: Item[];
};

const PERIODS = [30, 90, 180, 365];
const FIRST_SHOWN = 8;

export default function PurchasePriceVariance() {
  const [r, setR] = useState<Report | null>(null);
  const [days, setDays] = useState(90);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Report>('analytics', 'pv7220_variance', { p_days: days }).then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [days]);

  if (!r || !r.summary || r.summary.lines_checked === 0) return null;
  const s = r.summary;
  const shown = all ? r.items : r.items.slice(0, FIRST_SHOWN);

  return (
    <section className="card stack" id="ppv" aria-label="Purchase price variance">
      <h3 style={{ margin: 0 }}>Purchase price variance</h3>
      <label>Period{' '}
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
          {PERIODS.map((p) => <option key={p} value={p}>Last {p} days</option>)}
        </select>
      </label>
      {s.lines_up === 0 && s.lines_down === 0 ? (
        <p className="muted" style={{ margin: 0 }}>
          {s.lines_checked} purchase line{s.lines_checked === 1 ? '' : 's'} since {formatDate(r.from)}, all within {r.min_pct}% of the price paid the time before.
        </p>
      ) : (
        <>
          <strong style={{ fontSize: 18 }}>
            You paid {money(s.extra, r.currency)} more than the price before, and saved {money(s.saved, r.currency)} where prices fell.
          </strong>
          <p className="muted" style={{ margin: 0 }}>
            Net variance {money(s.net, r.currency)} on {s.lines_checked} purchase lines since {formatDate(r.from)}. Each line is compared with the
            last price paid for the item (any supplier), or its average cost when it was not bought before. Changes under {r.min_pct}% are ignored.
            {s.check_units > 0 && ` ${s.check_units} line${s.check_units === 1 ? '' : 's'} more than 3 times away from the price before look like a different unit and are left out.`}
          </p>
          {r.suppliers.length > 0 && (
            <p className="muted" style={{ margin: 0 }}>
              Most extra paid to: {r.suppliers.map((v) => `${v.vendor} ${money(v.extra, r.currency)}`).join(', ')}
            </p>
          )}
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Biggest change</th><th>Paid</th><th>Price before</th><th>Extra paid</th><th>Saved</th></tr></thead>
            <tbody>{shown.map((it) => (
              <tr key={it.item_id}>
                <td>
                  <Link href={`/dashboard/inventory?item=${it.item_id}`}>{it.item}</Link>
                  {it.sku && <div className="muted small">{it.sku}</div>}
                  {it.check_units && <div className="muted small">Check units on some lines</div>}
                </td>
                <td>{it.worst.vendor || '—'}<div className="muted small">{formatDate(it.worst.bought_on)} · {it.worst.pct > 0 ? '+' : ''}{it.worst.pct}%</div></td>
                <td>{money(it.worst.paid, r.currency)}</td>
                <td>{money(it.worst.ref, r.currency)}<div className="muted small">{it.worst.basis === 'average_cost' ? 'Average cost' : it.worst.ref_on ? formatDate(it.worst.ref_on) : ''}</div></td>
                <td>{it.extra > 0 ? money(it.extra, r.currency) : '—'}</td>
                <td>{it.saved > 0 ? money(it.saved, r.currency) : '—'}</td>
              </tr>))}</tbody>
          </table></div>
          {r.items.length > FIRST_SHOWN && (
            <button type="button" className="btn" onClick={() => setAll(!all)}>
              {all ? 'Show fewer' : `Show all ${r.items.length} items`}
            </button>
          )}
        </>
      )}
    </section>
  );
}
