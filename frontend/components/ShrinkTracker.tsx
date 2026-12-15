import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Waste and shrink tracker (migration 5770): what stock written off, damaged, expired, lost in transit or missed in counts
// cost, by cause, place, month and item, against sales. Owners, admins and accountants only; for anyone else, or before
// 5770 is applied, nothing is drawn.

type Month = { month: string; loss: number; recovered: number; sales: number; pct_of_sales: number | null };
type Item = { item_id: string; item: string; sku: string; qty: number; loss: number; pct_of_loss: number | null; events: number; main_cause_label: string };
type Shrink = {
  currency: string; months: number; sentence: string;
  total: { loss: number; recovered: number; net: number; events: number; sales: number; pct_of_sales: number | null };
  this_month: Month; last_month: Month; monthly: Month[];
  trend: { direction: 'rising' | 'falling' | 'steady' | 'none'; sentence: string };
  causes: { cause: string; label: string; loss: number; pct: number | null; events: number }[];
  places: { place: string; loss: number }[];
  top_items: Item[];
  expired_on_hand: { lots: number; value: number };
};

export default function ShrinkTracker({ tenant }: { tenant: string }) {
  const [s, setS] = useState<Shrink | null>(null);

  useEffect(() => {
    let live = true;
    setS(null);
    rpc<Shrink>('analytics', 'shrink_tracker').then((d) => live && setS(d)).catch(() => live && setS(null));
    return () => { live = false; };
  }, [tenant]);

  if (!s || (s.total.events === 0 && !s.expired_on_hand.lots)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, s.currency);
  const pct = (v: number | null) => (v == null ? 'n/a' : `${v}%`);
  const rising = s.trend.direction === 'rising';
  const peak = Math.max(1, ...s.monthly.map((x) => Number(x.loss) || 0));
  const month = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short' });

  return (
    <section className="card stack" id="shrink" aria-label="Waste and shrink tracker">
      <span><NewTag /><span className="muted">Waste and shrink, last {s.months} months</span></span>
      <strong style={{ fontSize: 28, color: rising ? 'var(--danger, #b42318)' : undefined }}>{m(s.total.loss)}</strong>
      <span className="muted" style={{ margin: 0 }}>
        lost{s.total.pct_of_sales != null ? `, ${pct(s.total.pct_of_sales)} of sales` : ''}
        {s.total.recovered > 0 ? ` · ${m(s.total.recovered)} found again` : ''}
      </span>
      <div role="img" aria-label={`Loss by month: ${s.monthly.map((x) => `${month(x.month)} ${m(x.loss)}`).join(', ')}`}
        style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 48 }}>
        {s.monthly.map((x) => (
          <div key={x.month} title={`${month(x.month)}: ${m(x.loss)}${x.pct_of_sales != null ? ` (${pct(x.pct_of_sales)} of sales)` : ''}`}
            style={{ flex: 1, height: `${Math.max(4, (100 * (Number(x.loss) || 0)) / peak)}%`, background: rising ? 'var(--warn, #b54708)' : 'var(--ok, #067647)', borderRadius: 2 }} />
        ))}
      </div>
      <p style={{ margin: 0 }}>{s.sentence}</p>
      {!!s.causes.length && (
        <p className="muted" style={{ margin: 0 }}>
          By cause: {s.causes.slice(0, 4).map((c) => `${c.label} ${m(c.loss)}${c.pct != null ? ` (${Math.round(c.pct)}%)` : ''}`).join(', ')}
        </p>
      )}
      {!!s.places.length && s.places.length > 1 && (
        <p className="muted" style={{ margin: 0 }}>By place: {s.places.slice(0, 3).map((p) => `${p.place} ${m(p.loss)}`).join(', ')}</p>
      )}
      {!!s.top_items.length && (
        <div>
          <span className="muted">Top {s.top_items.length} leaks</span>
          <ol style={{ margin: '4px 0 0', paddingLeft: 20 }}>
            {s.top_items.map((i) => (
              <li key={i.item_id}>{i.item}: {m(i.loss)} <span className="muted">({i.main_cause_label.toLowerCase()}, {i.events} {i.events === 1 ? 'time' : 'times'})</span></li>
            ))}
          </ol>
        </div>
      )}
      {s.expired_on_hand.lots > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {s.expired_on_hand.lots} {s.expired_on_hand.lots === 1 ? 'lot is' : 'lots are'} past expiry and still on the shelf, worth {m(s.expired_on_hand.value)}.{' '}
          <a href="/dashboard/inventory/expiry">Open Expiry</a>
        </p>
      )}
    </section>
  );
}
