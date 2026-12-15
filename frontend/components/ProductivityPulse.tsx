import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Productivity pulse (5820): revenue and gross profit per paid staff hour, by team and month, for the last 12 closed
// months, with the trend, the best and worst team and a warning when a team slid three months running.
// Owners, admins and accountants (same as the CEO view). Hides itself until 5820 is applied, or when there are no staff hours.

type Point = { month: string; hours: number; revenue: number; gross_profit: number; rev_per_hour: number | null; gp_per_hour: number | null };
type Team = {
  id: string | null; name: string; has_revenue: boolean; hours_12m: number; series: Point[];
  last3_rev_per_hour: number | null; last3_gp_per_hour: number | null; prior3_rev_per_hour: number | null;
  change_pct: number | null; coverage_pct: number | null; declining: boolean;
};
type Pick = { id: string | null; name: string; rev_per_hour: number } | null;
type Pulse = {
  currency: string; to: string;
  company: { series: Point[]; last3_rev_per_hour: number | null; last3_gp_per_hour: number | null; prior3_rev_per_hour: number | null; declining: boolean };
  teams: Team[]; best: Pick; worst: Pick;
  declining: { id: string | null; name: string; from_rev_per_hour: number; to_rev_per_hour: number; drop_pct: number }[];
};

function Spark({ points }: { points: Point[] }) {
  const vals = points.map((p) => p.rev_per_hour);
  const nums = vals.filter((v): v is number => v != null);
  if (nums.length < 2) return <span className="muted">-</span>;
  const lo = Math.min(...nums); const hi = Math.max(...nums); const span = hi - lo || 1;
  const w = 96; const h = 24;
  const path = vals.map((v, i) => (v == null ? null : `${(i / (vals.length - 1) * w).toFixed(1)},${(h - 2 - (v - lo) / span * (h - 4)).toFixed(1)}`))
    .reduce<string[]>((acc, p) => { if (p) acc.push(`${acc.length ? 'L' : 'M'}${p}`); return acc; }, []).join(' ');
  return (
    <svg width={w} height={h} role="img" aria-label="Revenue per hour over 12 months"><path d={path} fill="none" stroke="currentColor" strokeWidth={1.5} /></svg>
  );
}

export default function ProductivityPulse() {
  const [v, setV] = useState<Pulse | null>(null);
  useEffect(() => { rpc<Pulse>('hr', 'productivity_pulse').then(setV).catch(() => setV(null)); }, []);
  if (!v) return null;
  const co = v.company;
  const hasHours = co.series.some((p) => p.hours > 0);
  if (!hasHours) return null;

  const m = (n: number | null) => (n == null ? '-' : money(n, v.currency));
  const pct = (n: number | null) => (n == null ? '-' : `${n > 0 ? '+' : ''}${n}%`);
  const ranked = v.teams.filter((t) => t.has_revenue);
  const hoursOnly = v.teams.filter((t) => !t.has_revenue);

  return (
    <div id="productivity">
      <Card title={<><NewTag />Productivity pulse</>} aside={<span className="muted small">per paid staff hour, last 12 months</span>}>
        <p style={{ marginTop: 0 }}>
          Whole company, last 3 months: <b>{m(co.last3_rev_per_hour)}</b> revenue and <b>{m(co.last3_gp_per_hour)}</b> gross profit per staff hour
          {co.prior3_rev_per_hour != null ? <span className="muted"> (the 3 months before: {m(co.prior3_rev_per_hour)})</span> : null}.
        </p>
        {v.declining.map((d) => (
          <p key={d.id ?? d.name} role="alert" style={{ color: 'var(--bad)', margin: '4px 0' }}>
            {d.name}: revenue per hour fell three months running, from {m(d.from_rev_per_hour)} to {m(d.to_rev_per_hour)} (down {d.drop_pct}%).
          </p>
        ))}
        {v.best && v.worst && (
          <p className="muted small">
            Best team lately: <b>{v.best.name}</b> ({m(v.best.rev_per_hour)} an hour). Lowest: <b>{v.worst.name}</b> ({m(v.worst.rev_per_hour)} an hour).
          </p>
        )}
        {ranked.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Team</th><th>Revenue per hour</th><th>Gross profit per hour</th><th>vs 3 months before</th><th>12 months</th></tr></thead>
            <tbody>{ranked.map((t) => (
              <tr key={t.id ?? 'none'}>
                <td><b>{t.name}</b>
                  {t.coverage_pct != null && t.coverage_pct < 90 && <div className="small muted">{t.coverage_pct}% of hours matched to money</div>}</td>
                <td>{m(t.last3_rev_per_hour)}</td>
                <td>{m(t.last3_gp_per_hour)}</td>
                <td style={{ color: t.declining ? 'var(--bad)' : undefined }}>{pct(t.change_pct)}</td>
                <td><Spark points={t.series} /></td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        <p className="muted small" style={{ marginBottom: 0 }}>
          Hours come from attendance (or the published rota for days with no attendance). A team&apos;s revenue is the revenue booked to the cost
          centres its people are assigned to, shared by hours.
          {hoursOnly.length > 0 ? ` No revenue is booked to the cost centres of: ${hoursOnly.map((t) => t.name).join(', ')}.` : ''}
        </p>
      </Card>
    </div>
  );
}
