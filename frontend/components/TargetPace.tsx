import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Sales target pace (migration 7180): each salesperson's sales this month against their target, and the pace they now need.
// Owners, admins and accountants only; for anyone else, with no targets this month, or before 7180 is applied, nothing is drawn.

type Status = 'hit' | 'on_track' | 'behind' | 'out_of_reach';
type Person = {
  user_id: string; email: string | null; target: number; sold: number; deals_won: number; deals_n: number;
  direct_sales: number; direct_n: number; pct_of_target: number; pace_to_date: number; run_rate: number;
  projected: number; gap: number; needed_per_day: number; needed_vs_rate: number | null; status: Status;
};
type Pace = {
  currency: string; day_of_month: number; days_in_month: number; days_left: number;
  totals: { people: number; target: number; sold: number; projected: number; hit: number; on_track: number; behind: number; out_of_reach: number };
  people: Person[];
};

const LABEL: Record<Status, string> = { hit: 'Target hit', on_track: 'On track', behind: 'Behind', out_of_reach: 'Out of reach' };
const COLOR: Record<Status, string> = {
  hit: 'var(--ok, #067647)', on_track: 'var(--ok, #067647)', behind: 'var(--warn, #b54708)', out_of_reach: 'var(--danger, #b42318)',
};

export default function TargetPace({ tenant }: { tenant: string }) {
  const [p, setP] = useState<Pace | null>(null);

  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Pace>('analytics', 'target_pace').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || !p.people.length) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, p.currency);
  const t = p.totals;

  return (
    <section className="card stack" id="target-pace" aria-labelledby="target-pace-title">
      <h2 id="target-pace-title" style={{ margin: 0 }}>Sales target pace</h2>
      <p className="muted" style={{ margin: 0 }}>
        Day {p.day_of_month} of {p.days_in_month}, {p.days_left} days left. Team {m(t.sold)} of {m(t.target)}, heading for {m(t.projected)}.
        {t.out_of_reach ? ` ${t.out_of_reach} out of reach.` : ''}
      </p>
      <div className="table-wrap">
        <table>
          <thead>
            <tr><th>Salesperson</th><th>Sold</th><th>Target</th><th>Heading for</th><th>Needed a day</th><th>Status</th></tr>
          </thead>
          <tbody>
            {p.people.map((r) => (
              <tr key={r.user_id}>
                <td>{r.email ?? 'A former member'}</td>
                <td title={`Deals won ${m(r.deals_won)} (${r.deals_n}), direct sales ${m(r.direct_sales)} (${r.direct_n})`}>
                  {m(r.sold)} ({Math.round(r.pct_of_target)}%)
                </td>
                <td>{m(r.target)}</td>
                <td>{m(r.projected)}</td>
                <td>
                  {r.gap > 0 ? m(r.needed_per_day) : '-'}
                  {r.needed_vs_rate != null && r.needed_vs_rate > 1 ? ` (${r.needed_vs_rate}x current)` : ''}
                </td>
                <td style={{ color: COLOR[r.status] }}>{LABEL[r.status]}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0 }}>
        Sales are deals won this month plus till, shop and van sales the person made. Office invoices are not counted here. For money paid and still owed on invoices, see <Link href="/dashboard/crm/sales-targets">Sales targets</Link>.
      </p>
    </section>
  );
}
