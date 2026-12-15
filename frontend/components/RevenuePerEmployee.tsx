import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money, monthLabel } from '@/lib/planning';

// Revenue per employee (6780): revenue and gross profit per active employee, per month, for the last 12 closed months, with the
// trend, a by-department view and a warning for months where headcount rose but revenue per head fell three months running.
// Owners, admins and accountants (same as the CEO view). Hides itself until 6780 is applied, or when there are no employees or no revenue.

type Point = {
  month: string; headcount: number; revenue: number; gross_profit: number; rev_per_head: number | null; gp_per_head: number | null;
  headcount_up_output_down: boolean; flag: boolean;
};
type Team = {
  id: string | null; name: string; has_revenue: boolean; headcount_now: number | null; series: Point[];
  last3_rev_per_head: number | null; last3_gp_per_head: number | null; prior3_rev_per_head: number | null;
  change_pct: number | null; coverage_pct: number | null; flagged: boolean;
};
type Pick = { id: string | null; name: string; rev_per_head: number } | null;
type Report = {
  currency: string;
  company: {
    series: Point[]; last3_rev_per_head: number | null; last3_gp_per_head: number | null; prior3_rev_per_head: number | null;
    change_pct: number | null; headcount_now: number | null; flagged: boolean;
  };
  teams: Team[]; best: Pick; worst: Pick;
  flagged_months: { scope: 'company' | 'department'; id: string | null; name: string; month: string; headcount: number; rev_per_head: number }[];
};

function Spark({ points }: { points: Point[] }) {
  const vals = points.map((p) => p.rev_per_head);
  const nums = vals.filter((v): v is number => v != null);
  if (nums.length < 2) return <span className="muted">-</span>;
  const lo = Math.min(...nums); const hi = Math.max(...nums); const span = hi - lo || 1;
  const w = 96; const h = 24;
  const path = vals.map((v, i) => (v == null ? null : `${(i / (vals.length - 1) * w).toFixed(1)},${(h - 2 - (v - lo) / span * (h - 4)).toFixed(1)}`))
    .reduce<string[]>((acc, p) => { if (p) acc.push(`${acc.length ? 'L' : 'M'}${p}`); return acc; }, []).join(' ');
  return (
    <svg width={w} height={h} role="img" aria-label="Revenue per head over 12 months"><path d={path} fill="none" stroke="currentColor" strokeWidth={1.5} /></svg>
  );
}

export default function RevenuePerEmployee() {
  const [v, setV] = useState<Report | null>(null);
  useEffect(() => { rpc<Report>('analytics', 'revenue_per_employee').then(setV).catch(() => setV(null)); }, []);
  if (!v) return null;
  const co = v.company;
  if (!co || !co.series.some((p) => p.headcount > 0) || !co.series.some((p) => p.rev_per_head != null)) return null;

  const m = (n: number | null) => (n == null ? '-' : money(n, v.currency));
  const pct = (n: number | null) => (n == null ? '-' : `${n > 0 ? '+' : ''}${n}%`);
  const ranked = v.teams.filter((t) => t.has_revenue);
  const headsOnly = v.teams.filter((t) => !t.has_revenue);
  const monthName = (d: string) => monthLabel(d);

  return (
    <div id="revenue-per-employee">
      <Card title={<><NewTag />Revenue per employee</>} aside={<span className="muted small">per head per month, last 12 months</span>}>
        <p style={{ marginTop: 0 }}>
          Whole company, last 3 months: <b>{m(co.last3_rev_per_head)}</b> revenue and <b>{m(co.last3_gp_per_head)}</b> gross profit per head a month
          {co.prior3_rev_per_head != null ? <span className="muted"> (the 3 months before: {m(co.prior3_rev_per_head)}, {pct(co.change_pct)})</span> : null}.
          {co.headcount_now != null ? <span className="muted"> {co.headcount_now} people on average last month.</span> : null}
        </p>
        {v.flagged_months.map((f) => (
          <p key={`${f.scope}-${f.id ?? 'co'}-${f.month}`} role="alert" style={{ color: 'var(--bad)', margin: '4px 0' }}>
            {f.scope === 'company' ? 'Company' : f.name}, {monthName(f.month)}: headcount rose and revenue per head fell for the third month running
            ({f.headcount} people, {m(f.rev_per_head)} each).
          </p>
        ))}
        {v.best && v.worst && (
          <p className="muted small">
            Best department lately: <b>{v.best.name}</b> ({m(v.best.rev_per_head)} a head). Lowest: <b>{v.worst.name}</b> ({m(v.worst.rev_per_head)} a head).
          </p>
        )}
        <div className="table-wrap"><table>
          <thead><tr><th>Department</th><th>People now</th><th>Revenue per head</th><th>Gross profit per head</th><th>vs 3 months before</th><th>12 months</th></tr></thead>
          <tbody>
            <tr>
              <td><b>Whole company</b></td><td>{co.headcount_now ?? '-'}</td><td>{m(co.last3_rev_per_head)}</td><td>{m(co.last3_gp_per_head)}</td>
              <td style={{ color: co.flagged ? 'var(--bad)' : undefined }}>{pct(co.change_pct)}</td><td><Spark points={co.series} /></td>
            </tr>
            {ranked.map((t) => (
              <tr key={t.id ?? 'none'}>
                <td><b>{t.name}</b>
                  {t.coverage_pct != null && t.coverage_pct < 90 && <div className="small muted">{t.coverage_pct}% of people matched to money</div>}</td>
                <td>{t.headcount_now ?? '-'}</td>
                <td>{m(t.last3_rev_per_head)}</td>
                <td>{m(t.last3_gp_per_head)}</td>
                <td style={{ color: t.flagged ? 'var(--bad)' : undefined }}>{pct(t.change_pct)}</td>
                <td><Spark points={t.series} /></td>
              </tr>
            ))}
          </tbody>
        </table></div>
        <p className="muted small" style={{ marginBottom: 0 }}>
          People are counted by their start and end dates, averaged over the days of each month. A department&apos;s revenue is the revenue booked to the
          cost centres its people are assigned to, shared by headcount.
          {headsOnly.length > 0 ? ` No revenue is booked to the cost centres of: ${headsOnly.map((t) => t.name).join(', ')}.` : ''}
          {' '}For output per staff hour see the Productivity pulse.
        </p>
      </Card>
    </div>
  );
}
