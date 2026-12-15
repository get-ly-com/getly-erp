import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { count, plural } from '@/lib/format';
import { money } from '@/lib/api';

// Dead Stock Clearance (migration 6200): items on hand with no sales for 180+ days, the cash they tie up at average cost,
// and three ways out: a markdown that still covers cost (the floor is named), a return to a supplier that has accepted
// returns before, or a bundle with a best seller. Read only; before 6200 is applied nothing is drawn.

type Markdown = { cut_pct: number; new_price: number; floor_price: number; floor_label: string; freed: number; margin: number };
type Return = { bill_id: string; bill_number: string; vendor: string; quantity: number; credit: number };
type Bundle = { item_id: string; sku: string; name: string; price: number; bundle_price: number; bundle_cost: number };
type Item = {
  item_id: string; sku: string; name: string; unit: string; quantity: number; avg_cost: number; price: number | null; tied_up: number;
  last_sale: string | null; idle_days: number; never_sold: boolean; expiring_qty: number; marked_down_on: string | null;
  markdown: Markdown | null; at_floor: boolean; no_price: boolean; return: Return | null; bundle: Bundle | null;
};
type Dead = {
  count: number; tied_up: number; markdown_freed: number; return_credit: number; markdown_count: number; return_count: number;
  bundle_count: number; items: Item[]; sentence: string; config: { idle_days: number; grace_days: number };
};

const SHOWN = 5;

export default function DeadStock() {
  const [d, setD] = useState<Dead | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Dead>('inventory', 'dead_stock').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || d.count === 0) return null;
  const rows = all ? d.items : d.items.slice(0, SHOWN);

  return (
    <section className="card stack" id="dead-stock" aria-label="Dead stock clearance">
      <div className="row-actions" style={{ justifyContent: 'space-between' }}>
        <span><NewTag /><span className="muted">Dead stock clearance</span></span>
        {d.items.length > SHOWN && (
          <button type="button" onClick={() => setAll((v) => !v)} aria-expanded={all}>{all ? 'Show less' : `Show all ${d.items.length}`}</button>
        )}
      </div>
      <p style={{ margin: 0 }}><strong>{d.sentence}</strong></p>
      <p className="muted" style={{ margin: 0 }}>
        {d.markdown_count > 0 && `Clear-out prices would bring in ${money(d.markdown_freed)}. `}
        {d.return_count > 0 && `${plural(d.return_count, 'item')} can go back to a supplier for up to ${money(d.return_credit)} in credit. `}
        {d.bundle_count > 0 && `${plural(d.bundle_count, 'item')} can ride with a best seller.`}
      </p>
      <ul className="stack" style={{ margin: 0, paddingLeft: 0, listStyle: 'none' }}>
        {rows.map((i) => (
          <li key={i.item_id} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
            <div className="row-actions" style={{ justifyContent: 'space-between' }}>
              <strong>{i.name} <span className="muted">({i.sku})</span></strong>
              <strong>{money(i.tied_up)}</strong>
            </div>
            <span className="muted">
              {count(i.quantity)} {i.unit} at {money(i.avg_cost)} each; {i.never_sold ? `no sale since it was added, ${i.idle_days} days ago` : `last sold ${i.idle_days} days ago`}
              {i.expiring_qty > 0 && `; ${count(i.expiring_qty)} expire within 30 days, clear those first`}
            </span>
            {i.markdown && (
              <span>
                Markdown {i.markdown.cut_pct}% to {money(i.markdown.new_price)} (floor {money(i.markdown.floor_price)}, {i.markdown.floor_label}); frees {money(i.markdown.freed)}
                {i.marked_down_on ? <span className="muted"> (already marked down on {i.marked_down_on})</span> : null}
              </span>
            )}
            {!i.markdown && (i.at_floor || i.no_price) && (
              <span className="muted">{i.no_price ? 'No selling price is set, so no markdown can be suggested.' : 'Already priced at its floor, so a markdown would not cover cost.'}</span>
            )}
            {i.return && (
              <span>
                Return {count(i.return.quantity)} to {i.return.vendor} on {i.return.bill_number} for about {money(i.return.credit)}.{' '}
                <Link href="/dashboard/inventory/supplier-returns">Start a return</Link>
              </span>
            )}
            {i.bundle && (
              <span>
                Bundle with {i.bundle.name} at {money(i.bundle.bundle_price)} (cost {money(i.bundle.bundle_cost)}).{' '}
                <Link href="/dashboard/shop/bundles">Make a bundle</Link>
              </span>
            )}
          </li>
        ))}
      </ul>
      <p className="muted small" style={{ margin: 0 }}>
        Not sold in {d.config.idle_days} days, and not received in the last {d.config.grace_days}. The supplier decides whether to take a return.
      </p>
    </section>
  );
}
