import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Duplicate items (migration 7450): likely duplicate stock item records side by side, with the stock and the last 12 months
// of sales and purchases on each one. Read only: nothing is merged here. Rules only, no AI.
// Owners, admins and accountants only; hides until 7450 is applied, when the person may not see it, or when nothing is found.

type Side = {
  id: string; name: string; sku: string | null; barcode: string | null; unit: string | null; on_hand: number; stock_value: number;
  price: number | null; avg_cost: number | null; created_at: string; sales_lines: number; sold_qty: number; last_sold: string | null;
  purchase_lines: number; last_bought: string | null;
};
type Reason = 'barcode' | 'sku' | 'name' | 'similar_name';
type Pair = {
  a: Side; b: Side; reasons: Reason[]; score: number; confidence: 'high' | 'medium'; name_similarity: number | null;
  different_barcodes: boolean; price_differs: boolean; unit_differs: boolean; split: boolean;
  combined_on_hand: number; combined_stock_value: number;
};
type Report = {
  currency: string; as_of: string; items: number; pairs: number; likely: number; split: number; split_stock_value: number;
  search: string; rows: Pair[];
};

const REASON_LABEL: Record<Reason, string> = { barcode: 'Same barcode', sku: 'Same SKU', name: 'Same name', similar_name: 'Similar name' };
const SHOWN = 8;

function SideCell({ s, cur }: { s: Side; cur: (v: number) => string }) {
  return (
    <td>
      <a href={`/dashboard/inventory?open=${s.id}`}><b>{s.name}</b></a>
      <div className="muted small">{[s.sku && `SKU ${s.sku}`, s.barcode && `Barcode ${s.barcode}`, s.unit].filter(Boolean).join(' · ')}</div>
      <div className="small">
        {s.on_hand} on hand ({cur(s.stock_value)}){s.price != null ? ` · sells at ${cur(s.price)}` : ''}
      </div>
      <div className="small">
        {s.sales_lines} sale line{s.sales_lines === 1 ? '' : 's'}{s.last_sold ? `, last ${formatDate(s.last_sold)}` : ''} ·{' '}
        {s.purchase_lines} purchase line{s.purchase_lines === 1 ? '' : 's'} in 12 months
      </div>
    </td>
  );
}

export default function DuplicateItems() {
  const [r, setR] = useState<Report | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Report>('analytics', 'di7450_dup_items').then(setR).catch(() => setR(null)); }, []);
  if (!r || r.pairs === 0) return null;
  const cur = (v: number) => money(v, r.currency);
  const rows = all ? r.rows : r.rows.slice(0, SHOWN);

  return (
    <section className="card" id="duplicate-items" aria-labelledby="duplicate-items-title">
      <h2 id="duplicate-items-title" style={{ marginTop: 0 }}>Items that may be the same</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Stock items that share a barcode or SKU, or have the same or a very similar name. When one product sits on two records, its
        stock and sales are split, so reorder and slow-stock numbers are wrong on both. Nothing is merged for you: open each item and decide.
      </p>
      <p className="small">
        <b>{r.likely}</b> likely · <b>{r.pairs}</b> possible pair{r.pairs === 1 ? '' : 's'}
        {r.split > 0 && <> · <b>{r.split}</b> with stock or sales on both records ({cur(r.split_stock_value)} of stock)</>}
      </p>
      <div className="table-wrap"><table>
        <thead><tr><th>One record</th><th>Other record</th><th>Why they look the same</th></tr></thead>
        <tbody>{rows.map((p) => (
          <tr key={`${p.a.id}-${p.b.id}`}>
            <SideCell s={p.a} cur={cur} />
            <SideCell s={p.b} cur={cur} />
            <td>
              <span className={`badge ${p.confidence === 'high' ? 'failed' : 'pending'}`}>{p.confidence === 'high' ? 'Likely' : 'Possible'}</span>
              {p.reasons.map((x) => <div key={x} className="small">{REASON_LABEL[x]}</div>)}
              {p.different_barcodes && <div className="small text-danger">Barcodes differ</div>}
              {p.unit_differs && <div className="small">Units differ</div>}
              {p.price_differs && <div className="small">Prices differ</div>}
              {p.split && <div className="small">Split: {p.combined_on_hand} on hand across both</div>}
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      {r.rows.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? `Show the top ${SHOWN}` : `Show all ${r.rows.length}`}</button></p>
      )}
      <p className="muted small">
        Likely = score 80 or more. Names with different sizes (5kg and 10kg) or different colours or sizes (red and blue, S and L) are
        not paired, and two items with different barcodes count as different products unless the SKU also matches. Search: {r.search}.
        Checked {formatDate(r.as_of)}.
      </p>
    </section>
  );
}
