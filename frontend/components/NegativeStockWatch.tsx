import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney, count } from '@/lib/format';

// Negative stock watch (migration 6740): items that were issued with nothing on hand in the last 90 days, by place and by user,
// and what that does to the cost of sales. Anyone who can read inventory sees it; if the function is missing (6740 not
// applied), the call fails, or nothing went below zero, nothing is drawn.

type Row = {
  item_id: string; sku: string; name: string; unit: string; location: string | null; now: number; lowest: number;
  last_below: string; events: number; units_short: number; booked_cost: number; replacement_unit_cost: number | null;
  cost_basis: string | null; distortion: number | null;
};
type Watch = {
  currency: string; window_days: number; sentence: string; note: string;
  totals: { items: number; places: number; events: number; units_short: number; distortion: number; unknown_cost_items: number; now_negative: number };
  rows: Row[];
  by_location: { location: string | null; items: number; units_short: number; distortion: number }[];
  by_user: { user: string; events: number; units_short: number; distortion: number }[];
};

export default function NegativeStockWatch({ tenant }: { tenant?: string }) {
  const [w, setW] = useState<Watch | null>(null);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Watch>('analytics', 'negative_stock_watch').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || (w.totals.events === 0 && w.totals.now_negative === 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
  const t = w.totals;

  return (
    <section className="card stack" id="negative-stock" aria-label="Negative stock watch">
      <span><NewTag /><span className="muted">Negative stock watch</span></span>
      <strong style={{ fontSize: 28, color: 'var(--danger, #b42318)' }}>
        {count(t.items)} {t.items === 1 ? 'item' : 'items'} went below zero
      </strong>
      <span className="muted" style={{ margin: 0 }}>Last {w.window_days} days · {count(t.units_short)} units issued with nothing on hand</span>
      <p style={{ margin: 0 }}>{w.sentence}</p>

      {!!w.by_location.length && (
        <p className="muted" style={{ margin: 0 }}>
          By place: {w.by_location.slice(0, 4).map((l) => `${l.location || 'Unknown place'} ${count(l.units_short)} units`).join(', ')}
        </p>
      )}
      {!!w.by_user.length && (
        <p className="muted" style={{ margin: 0 }}>
          By user: {w.by_user.slice(0, 4).map((u) => `${u.user} ${count(u.units_short)} units`).join(', ')}
          {w.by_user.some((u) => u.user === 'Not recorded') ? ' (Not recorded: the source record does not store who did it.)' : ''}
        </p>
      )}

      <button type="button" onClick={() => setOpen((v) => !v)} aria-expanded={open} aria-controls="negative-stock-rows">
        {open ? 'Hide items' : `Show ${Math.min(t.places, w.rows.length)} items`}
      </button>
      {open && (
        <div id="negative-stock-rows" className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th>Place</th><th className="num">Lowest</th><th className="num">Short</th><th className="num">Cost effect</th><th>Last</th></tr></thead>
            <tbody>
              {w.rows.map((r) => (
                <tr key={`${r.item_id}-${r.location}`}>
                  <td className="wrap">{r.name} <span className="muted">{r.sku}</span></td>
                  <td>{r.location || '—'}</td>
                  <td className="num">{r.lowest} <span className="muted">{r.unit}</span></td>
                  <td className="num">{count(r.units_short)}</td>
                  <td className="num">
                    {r.distortion === null
                      ? <span className="muted" title="No supplier receipt or average cost to compare with">no cost to compare</span>
                      : <span title={`Booked ${m(r.booked_cost)}; replacement cost from ${r.cost_basis}`}>{r.distortion > 0 ? '+' : ''}{m(r.distortion)}</span>}
                  </td>
                  <td>{day(r.last_below)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>{w.note}</p>
    </section>
  );
}
