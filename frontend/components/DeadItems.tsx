import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Dead item clean-up (migration 6940): items still in the catalogue with no sale, purchase or stock movement in 12 months.
// Report only: nothing is changed from here. Hidden for people without inventory access, or before 6940 is applied.

type Item = {
  item_id: string; sku: string | null; name: string; unit: string | null; quantity: number; stock_value: number;
  created_on: string; last_activity: string | null; last_kind: string | null; grp: 'empty' | 'holding'; on_price_book: boolean;
};
type Report = {
  currency: string; idle_days: number; catalogue: number; count: number; empty: number; holding: number;
  never_used: number; holding_value: number; on_price_book: number; items: Item[]; sentence: string;
};

const SHOW = 8;

export default function DeadItems() {
  const [r, setR] = useState<Report | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Report>('inventory', 'di6940_dead_items').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);

  if (!r || !r.count) return null;
  const list = all ? r.items : r.items.slice(0, SHOW);
  const last = (i: Item) => (i.last_activity ? `last ${i.last_kind} ${i.last_activity}` : 'never used');

  return (
    <section className="card stack" id="dead-items" aria-label="Dead item clean-up">
      <span className="muted">Dead item clean-up</span>
      <strong style={{ fontSize: 24 }}>{r.count} idle {r.count === 1 ? 'item' : 'items'}</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        {r.never_used} never used{r.on_price_book ? ` · ${r.on_price_book} still on a price book` : ''}
        {r.holding ? ` · stock on hand ${compactMoney(Number(r.holding_value) || 0, r.currency)}, see the list below to clear it` : ''}
      </p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {list.map((i) => (
          <li key={i.item_id}>
            {i.name}{i.sku ? ` (${i.sku})` : ''}: {i.grp === 'holding' ? `${i.quantity} on hand, ` : 'nothing on hand, '}{last(i)}
          </li>
        ))}
      </ul>
      {r.items.length > SHOW && (
        <button type="button" className="link" onClick={() => setAll((v) => !v)}>
          {all ? 'Show fewer' : `Show all ${r.items.length}${r.count > r.items.length ? ` of ${r.count}` : ''}`}
        </button>
      )}
      <p className="muted" style={{ margin: 0 }}>Nothing is changed for you. Review each item and retire the ones you no longer sell.</p>
    </section>
  );
}
