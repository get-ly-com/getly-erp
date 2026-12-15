import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate, money } from '@/lib/api';

// Stock count variance cost (migration 6320): money lost and found in applied stock counts over 12 months, by place, counter
// and month, and the items that keep coming up short at the same place. Owners and admins only (it names counters); for
// anyone else, or before 6320 is applied, nothing is drawn. A flag is a reason to recount with a second person, not proof.

type Month = { month: string; lost: number; gained: number; net: number; lines: number; off: number; counts: number };
type Place = { location_id: string; location: string; lines: number; off: number; lost: number; gained: number; net: number; loss_pct: number | null };
type Counter = {
  user_id: string | null; name: string; lines: number; off: number; lost: number; gained: number; net: number;
  loss_pct: number | null; team_loss_pct: number | null; months_short: number; months_active: number; flag: boolean;
};
type Pair = { user_id: string | null; name: string; location: string; lines: number; lost: number; gained: number; loss_pct: number | null };
type Repeat = {
  item_id: string; item: string; location: string; counts: number; short: number; lost: number; last_short: string | null;
  main_counter: string | null; main_counter_short: number | null;
};
type Variance = {
  sentence: string; months: number;
  totals: { lines: number; off: number; counts: number; lost: number; gained: number; net: number; lost_pct: number | null };
  monthly: Month[]; trend: { direction: 'up' | 'down' | 'flat' | null; change_pct: number | null; recent_avg: number; prior_avg: number };
  places: Place[]; counters: Counter[]; counter_places: Pair[]; repeat: Repeat[];
};

const SHOWN = 5;

export default function CountVariance({ tenant }: { tenant: string }) {
  const [v, setV] = useState<Variance | null>(null);

  useEffect(() => {
    let live = true;
    setV(null);
    rpc<Variance>('inventory', 'count_variance').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, [tenant]);

  if (!v || v.totals.lines === 0) return null;
  const t = v.totals;
  const up = v.trend.direction === 'up';
  const peak = Math.max(1, ...v.monthly.map((x) => Number(x.lost) || 0));
  const month = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short' });
  const flagged = v.counters.some((c) => c.flag);

  return (
    <section className="card stack" id="count-variance" aria-label="Stock count variance cost">
      <span><NewTag /><span className="muted">Stock count variance cost, last {v.months} months</span></span>
      <strong style={{ fontSize: 28, color: up ? 'var(--danger, #b42318)' : undefined }}>{money(t.lost)}</strong>
      <span className="muted" style={{ margin: 0 }}>
        lost in counts{t.gained > 0 ? ` · ${money(t.gained)} found over` : ''} · net {money(t.net)}
        {t.lost_pct != null ? ` · ${t.lost_pct}% of the stock counted` : ''}
      </span>
      <div role="img" aria-label={`Lost by month: ${v.monthly.map((x) => `${month(x.month)} ${money(x.lost)}`).join(', ')}`}
        style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 48 }}>
        {v.monthly.map((x) => (
          <div key={x.month} title={`${month(x.month)}: ${money(x.lost)} lost, ${money(x.gained)} found`}
            style={{ flex: 1, height: `${Math.max(4, (100 * (Number(x.lost) || 0)) / peak)}%`, background: up ? 'var(--warn, #b54708)' : 'var(--ok, #067647)', borderRadius: 2 }} />
        ))}
      </div>
      <p style={{ margin: 0 }}>{v.sentence}</p>
      {v.trend.change_pct != null && v.trend.direction && v.trend.direction !== 'flat' && (
        <p className="muted" style={{ margin: 0 }}>
          Last 3 full months averaged {money(v.trend.recent_avg)} a month against {money(v.trend.prior_avg)} in the 3 before ({v.trend.change_pct > 0 ? '+' : ''}{v.trend.change_pct}%).
        </p>
      )}

      {v.places.length > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          By place: {v.places.slice(0, 4).map((p) => `${p.location} ${money(p.lost)}${p.loss_pct != null ? ` (${p.loss_pct}%)` : ''}`).join(', ')}
        </p>
      )}

      {v.counters.length > 0 && (
        <div className="stack" style={{ gap: 4 }}>
          <strong>By counter</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {v.counters.slice(0, SHOWN).map((c) => (
              <li key={c.user_id || 'none'}>
                {c.name}: {money(c.lost)} lost{c.gained > 0 ? `, ${money(c.gained)} found over` : ''} on {c.lines} lines, short in {c.months_short} of {c.months_active} months
                {c.flag ? <strong style={{ color: 'var(--danger, #b42318)' }}> well above the team ({c.loss_pct}% against {c.team_loss_pct}%)</strong> : null}
              </li>
            ))}
          </ul>
          {flagged && <span className="muted">A flag is a reason to recount with a second person, not proof of anything.</span>}
        </div>
      )}

      {v.counter_places.length > 0 && (
        <div className="stack" style={{ gap: 4 }}>
          <strong>Counter and place together</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {v.counter_places.slice(0, SHOWN).map((p) => (
              <li key={`${p.user_id}-${p.location}`}>{p.name} at {p.location}: {money(p.lost)} lost on {p.lines} lines{p.loss_pct != null ? ` (${p.loss_pct}%)` : ''}</li>
            ))}
          </ul>
        </div>
      )}

      {v.repeat.length > 0 && (
        <div className="stack" style={{ gap: 4 }}>
          <strong>Repeat offenders</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {v.repeat.slice(0, SHOWN).map((r) => (
              <li key={`${r.item_id}-${r.location}`}>
                {r.item} at {r.location}: short in {r.short} of {r.counts} counts, {money(r.lost)} lost
                {r.main_counter ? <span className="muted">, most often counted by {r.main_counter} ({r.main_counter_short})</span> : null}
                {r.last_short ? <span className="muted">, last {formatDate(r.last_short)}</span> : null}
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}
