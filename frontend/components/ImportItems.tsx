import { money } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { count } from '@/lib/format';
import { ITEM_EXAMPLE, ItemBody, ItemCategory, itemPlanTotals } from '@/lib/importItems';

// The parts of the Import screen that only the item list needs
export function ItemExample() {
  return (
    <div>
      <button type="button" className="small always" onClick={() => downloadCsv('items-example.csv', ITEM_EXAMPLE)}>Download an example file</button>
    </div>
  );
}

export function ItemNotice() {
  return (
    <p className="muted small" style={{ margin: 0 }}>
      New categories are added for you. Suppliers and warehouses must already be here. To put one item in two warehouses, give it a row for each with the same SKU. Its name and other details come from the first row.
    </p>
  );
}

export function ItemPlan({ bodies, categories }: { bodies: ItemBody[]; categories: ItemCategory[] }) {
  const { units, value, uncosted, costUnused, newCategories } = itemPlanTotals(bodies, categories);
  const more = bodies.reduce((sum, { stock }) => sum + Math.max(0, stock.length - 1), 0);
  if (!units && !costUnused && !newCategories.length) return null;
  return (
    <div className="notice">
      {units > 0 && (
        <p style={{ margin: 0 }}>
          <strong>Opening stock of {count(units)} worth {money(value)}</strong>
          {value > 0 && <> goes on the books against Owner&apos;s Equity. If your opening balances already include this stock, go back and set Cost of each to &quot;Not in this file&quot;.</>}
        </p>
      )}
      {uncosted > 0 && <p style={{ margin: '6px 0 0' }}>{count(uncosted)} {uncosted === 1 ? 'item has' : 'items have'} stock but no cost. Sales show full profit until you set a cost.</p>}
      {more > 0 && <p style={{ margin: '6px 0 0' }}>{count(more)} {more === 1 ? 'row adds' : 'rows add'} stock of the same item in another warehouse.</p>}
      {costUnused > 0 && <p style={{ margin: '6px 0 0' }}>{count(costUnused)} {costUnused === 1 ? 'item has' : 'items have'} a cost but no stock. The cost isn&apos;t saved; it&apos;s set when stock first comes in.</p>}
      {newCategories.length > 0 && <p style={{ margin: '6px 0 0' }}>New categories: {newCategories.slice(0, 8).join(', ')}{newCategories.length > 8 ? ` and ${count(newCategories.length - 8)} more` : ''}.</p>}
    </div>
  );
}
