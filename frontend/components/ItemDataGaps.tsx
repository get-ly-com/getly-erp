import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Item data gaps (migration 7230): active stock items missing cost, barcode, tax code, unit or category.
// Report only. Owners, admins, accountants and stock managers; for anyone else, or before 7230 is applied, nothing is drawn.

type Gap = 'cost' | 'barcode' | 'tax' | 'unit' | 'category';
type Row = { item_id: string; sku: string; name: string; quantity: number; stock_value: number; gaps: Gap[] };
type Gaps = {
  currency: string; active_items: number; items_with_gaps: number; stock_value_affected: number;
  by_gap: Record<Gap, number>; items: Row[];
};

const LABEL: Record<Gap, string> = { cost: 'No cost', barcode: 'No barcode', tax: 'No tax code', unit: 'No unit', category: 'No category' };
const ORDER: Gap[] = ['cost', 'tax', 'barcode', 'unit', 'category'];

export default function ItemDataGaps({ tenant }: { tenant: string }) {
  const [g, setG] = useState<Gaps | null>(null);

  useEffect(() => {
    let live = true;
    setG(null);
    rpc<Gaps>('inventory', 'ig7230_item_gaps').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, [tenant]);

  if (!g || !g.items_with_gaps) return null;
  const shown = ORDER.filter((k) => g.by_gap[k] > 0);

  return (
    <section className="card stack" id="item-gaps" aria-label="Item data gaps">
      <span className="muted">Item data gaps</span>
      <strong style={{ fontSize: 22 }}>
        {g.items_with_gaps} of {g.active_items} active item{g.active_items === 1 ? '' : 's'} missing key data
      </strong>
      <p style={{ margin: 0 }}>{shown.map((k) => `${LABEL[k]}: ${g.by_gap[k]}`).join(' · ')}</p>
      {g.stock_value_affected > 0 && (
        <p className="muted" style={{ margin: 0 }}>Stock value on these items: {compactMoney(Number(g.stock_value_affected) || 0, g.currency)}</p>
      )}
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {g.items.slice(0, 6).map((r) => (
          <li key={r.item_id}>
            {r.name} <span className="muted">({r.sku})</span>: {r.gaps.map((k) => LABEL[k]).join(', ')}
          </li>
        ))}
      </ul>
      <p className="muted" style={{ margin: 0 }}>
        Duplicate SKUs and barcodes are in <a href="/dashboard/analytics/data-quality">Data quality</a>.
      </p>
    </section>
  );
}
