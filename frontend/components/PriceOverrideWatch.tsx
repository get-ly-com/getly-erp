import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Price override watch (migration 6760): sales lines of the last 90 days sold below the price list or the customer group's price,
// by the user who raised them and by customer, with the money given away. Owners, admins and accountants only;
// for anyone else, before 6760 is applied, or when nothing was sold under the list, nothing is drawn.

type UserRow = { user_id: string | null; name: string; lines: number; below: number; below_pct: number; given: number; avg_gap_pct: number; others_below_pct: number | null; outlier: boolean };
type CustRow = { name: string; lines: number; below: number; below_pct: number; given: number; avg_gap_pct: number; outlier: boolean };
type LineRow = { source: string; ref: string; date: string; customer: string; user: string; item: string; qty: number; list_price: number; basis: 'list' | 'group'; sold_at: number; gap_pct: number; given: number; outlier: boolean; below_floor: boolean };
type Watch = {
  currency: string; days: number; lines_checked: number; lines_below: number; below_pct: number | null; given: number; not_checked: number;
  outlier_users: number; sentence: string; by_user: UserRow[]; by_customer: CustRow[]; biggest: LineRow[];
};

export default function PriceOverrideWatch({ tenant }: { tenant: string }) {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Watch>('analytics', 'price_override_watch').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || !w.lines_below) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const flag = (on: boolean) => (on ? <strong style={{ color: 'var(--danger, #b42318)' }}> stands out</strong> : null);

  return (
    <section className="card stack" id="price-overrides" aria-label="Price override watch">
      <span><NewTag /><span className="muted">Price override watch · last {w.days} days</span></span>
      <strong style={{ fontSize: 28 }}>{m(w.given)} given away</strong>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      {!!w.by_user.length && (
        <div className="stack">
          <span className="muted">By user</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {w.by_user.slice(0, 5).map((u) => (
              <li key={u.user_id || 'none'}>
                {u.name}: {u.below} of {u.lines} lines under list ({Math.round(u.below_pct)}%), {m(u.given)}, about {u.avg_gap_pct}% under{flag(u.outlier)}
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!w.by_customer.length && (
        <div className="stack">
          <span className="muted">By customer</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {w.by_customer.slice(0, 5).map((c) => (
              <li key={c.name}>{c.name}: {c.below} of {c.lines} lines under list, {m(c.given)}{flag(c.outlier)}</li>
            ))}
          </ul>
        </div>
      )}
      {!!w.biggest.length && (
        <div className="stack">
          <span className="muted">Biggest single lines</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {w.biggest.slice(0, 5).map((l) => (
              <li key={`${l.source}-${l.ref}-${l.item}-${l.sold_at}`}>
                {l.item} for {l.customer} ({l.ref}, {l.user}): sold at {m(l.sold_at)} against {m(l.list_price)}{l.basis === 'group' ? ' group price' : ''}, {m(l.given)} given away
                {l.below_floor ? ' · below the floor price' : ''}{l.outlier && !l.below_floor ? ' · 30% or more under' : ''}
              </li>
            ))}
          </ul>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        {w.lines_checked} sales lines compared. Lines with a discount or a discount code are left to the discount reports.
        {w.not_checked > 0 ? ` ${w.not_checked} lines without a stock item could not be compared.` : ''}
      </p>
    </section>
  );
}
