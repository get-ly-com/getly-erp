import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Utility cost per location (migration 6470): electricity, water, gas and internet/phone for the last full month, per location,
// against the same month last year and against that location's sales, with the spikes named. Owners, admins and accountants
// only; for anyone else, or before 6470 is applied, nothing is drawn. Repeating-cost flags live in the recurring spend audit (5640)
// and software subscriptions in the subscription leak (6260), not here.

type Kind = { kind: string; cost: number; last_year: number; yoy_pct: number | null };
type Spike = { kind: string; cost: number; average_before: number; up_pct: number; extra: number; last_year: number };
type Loc = {
  cost_center_id: string | null; name: string; assigned: boolean; cost: number; last_year: number; yoy_pct: number | null;
  sales: number; pct_of_sales: number | null; pct_of_sales_last_year: number | null; kinds: Kind[]; spikes: Spike[];
};
type View = {
  currency: string; month: string; sentence: string;
  totals: { cost: number; last_year: number; yoy_pct: number | null; sales: number; pct_of_sales: number | null };
  locations: Loc[]; spikes: (Spike & { location: string })[];
};

const KIND: Record<string, string> = { electricity: 'Electricity', water: 'Water', gas: 'Gas', internet_phone: 'Internet and phone', utilities: 'Utilities (not split)' };
const monthName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

export default function UtilityCost({ tenant }: { tenant: string }) {
  const [v, setV] = useState<View | null>(null);

  useEffect(() => {
    let live = true;
    setV(null);
    rpc<View>('analytics', 'utility_cost').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, [tenant]);

  if (!v || !v.locations?.length) return null;
  const m = (n: number) => compactMoney(Number(n) || 0, v.currency);
  const yoy = (p: number | null) => (p == null ? 'no bill a year ago' : `${p > 0 ? '+' : ''}${p}% on last year`);

  return (
    <section className="card stack" id="utility-cost" aria-label="Utility cost per location">
      <div>
        <h2 style={{ margin: 0 }}><NewTag />Utility cost per location</h2>
        <span className="muted">{monthName(v.month)}: electricity, water, gas, internet and phone</span>
      </div>
      <p style={{ margin: 0 }}>{v.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Total {m(v.totals.cost)} · {yoy(v.totals.yoy_pct)}
        {v.totals.pct_of_sales != null ? ` · ${v.totals.pct_of_sales}% of sales` : ''}
      </p>
      {!!v.spikes.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }} aria-label="Spikes">
          {v.spikes.slice(0, 5).map((s) => (
            <li key={`${s.location}-${s.kind}`} style={{ color: 'var(--danger, #b42318)' }}>
              {s.location}: {(KIND[s.kind] || s.kind).toLowerCase()} {m(s.cost)}, {s.up_pct}% above its recent average of {m(s.average_before)}
            </li>
          ))}
        </ul>
      )}
      <div className="table-wrap">
        <table>
          <thead>
            <tr><th>Location</th><th className="num">Utilities</th><th className="num">Same month last year</th><th className="num">% of its sales</th><th>What it is</th></tr>
          </thead>
          <tbody>
            {v.locations.map((l) => (
              <tr key={l.cost_center_id ?? 'none'}>
                <td>{l.name}{l.spikes.length > 0 && <> <span className="badge rejected">Spike</span></>}</td>
                <td className="num">{m(l.cost)}</td>
                <td className="num">{l.last_year > 0 ? `${m(l.last_year)} (${l.yoy_pct != null && l.yoy_pct > 0 ? '+' : ''}${l.yoy_pct}%)` : '—'}</td>
                <td className="num">
                  {l.pct_of_sales != null ? `${l.pct_of_sales}%` : '—'}
                  {l.pct_of_sales != null && l.pct_of_sales_last_year != null ? <span className="muted"> (was {l.pct_of_sales_last_year}%)</span> : null}
                </td>
                <td className="muted">{l.kinds.filter((k) => k.cost > 0).map((k) => `${KIND[k.kind] || k.kind} ${m(k.cost)}`).join(', ') || '—'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}
