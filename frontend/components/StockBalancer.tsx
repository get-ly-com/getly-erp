import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { count, plural } from '@/lib/format';
import { money } from '@/lib/api';
import { toast } from '@/components/Toast';

// Stock Transfer Balancer (migration 5920): items piled up in one place and short in another, with the moves that fix it
// before buying more. One tap makes a DRAFT transfer with the existing transfer function; nothing moves until it is sent.
// Before 5920 is applied, or with fewer than two places, nothing is drawn.

type Line = { item_id: string; sku: string; name: string; unit: string; quantity: number; short_cover_days: number | null; giver_cover_days: number | null; giver_idle: boolean };
type Move = { from_location: string; from_name: string; to_location: string; to_name: string; units: number; value: number; lines: Line[] };
type Buy = { item_id: string; name: string; order_suggested: number; moved: number; order_after_moving: number; saved: number };
type Balance = {
  places: number; transfers: Move[]; transfer_count: number; units: number; value: number; purchase: Buy[]; order_saved: number; sentence: string;
  config: { short_days: number; over_days: number; target_days: number };
};

const days = (n: number | null) => (n == null ? 'no sales' : `${Math.round(n)} day${Math.round(n) === 1 ? '' : 's'}`);

export default function StockBalancer({ canEdit = true }: { canEdit?: boolean }) {
  const [b, setB] = useState<Balance | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [made, setMade] = useState<Record<string, number>>({});
  const [open, setOpen] = useState(false);

  const load = () => rpc<Balance>('inventory', 'stock_balance').then(setB).catch(() => setB(null));
  useEffect(() => { let live = true; rpc<Balance>('inventory', 'stock_balance').then((d) => live && setB(d)).catch(() => live && setB(null)); return () => { live = false; }; }, []);

  if (!b || b.transfer_count === 0) return null;

  const key = (m: Move) => `${m.from_location}:${m.to_location}`;
  const create = async (m: Move) => {
    setBusy(key(m));
    try {
      const r = await rpc<{ number: number }>('inventory', 'transfer_save', {
        p_id: null,
        p_data: {
          from_location: m.from_location, to_location: m.to_location, note: 'Suggested by Stock balancer',
          lines: m.lines.map((l) => ({ item_id: l.item_id, quantity: l.quantity }))
        }
      });
      setMade((x) => ({ ...x, [key(m)]: r.number }));
      toast.success(`Draft transfer ${r.number} created`);
      load();
    } catch (e: any) {
      toast.error(e?.message || 'Could not create the transfer');
    } finally { setBusy(null); }
  };

  return (
    <section className="card stack" id="stock-balance" aria-label="Stock balancer">
      <div className="row-actions" style={{ justifyContent: 'space-between' }}>
        <span><NewTag /><span className="muted">Stock balancer</span></span>
        <button type="button" onClick={() => setOpen((v) => !v)} aria-expanded={open}>{open ? 'Hide' : 'Show'} {plural(b.transfer_count, 'move')}</button>
      </div>
      <p style={{ margin: 0 }}><strong>{b.sentence}</strong> Worth {money(b.value)} at cost.</p>
      {b.order_saved > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Moving first cuts what you would order by {money(b.order_saved)} ({plural(b.purchase.length, 'item')}). Order only the rest.
        </p>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        Short means under {b.config.short_days} days of cover. Places with over {b.config.over_days} days, or no sales, give. Short places are topped up to {b.config.target_days} days.
      </p>
      {open && b.transfers.map((m) => (
        <div key={key(m)} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <strong>{m.from_name} to {m.to_name}</strong>
            {made[key(m)] ? <Link href="/dashboard/inventory/transfers">Draft {made[key(m)]} made, open</Link>
              : canEdit && <button type="button" className="primary" disabled={busy === key(m)} onClick={() => create(m)}>{busy === key(m) ? 'Creating' : 'Create transfer'}</button>}
          </div>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {m.lines.map((l) => (
              <li key={l.item_id}>
                {count(l.quantity)} {l.unit} of {l.name} <span className="muted">
                  ({l.sku}; {m.to_name} has {days(l.short_cover_days)} left; {m.from_name} {l.giver_idle ? 'has no sales' : `has ${days(l.giver_cover_days)}`})</span>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </section>
  );
}
