import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Labour cost % by location (6440): staff cost as a share of sales for each location and month (last 12 closed months),
// against the company's own best location, and the money gap if each matched the best.
// Owners, admins and accountants (same as the CEO view). Hides itself until 6440 is applied, or when no location has both pay and sales.

type Point = { month: string; sales: number; staff_cost: number; pct: number | null };
type Loc = {
  id: string; name: string; comparable: boolean; skip_reason: 'no_sales' | 'no_staff' | 'too_small' | null;
  last3_sales: number; last3_staff_cost: number; last3_pct: number | null; prior3_pct: number | null;
  change_pts: number | null; rising: boolean; vs_best_pts: number | null;
  gap_3m: number; gap_month: number; gap_year: number; series: Point[];
};
type Labour = {
  currency: string; to: string;
  company: { series: Point[]; last3_pct: number | null; prior3_pct: number | null; unassigned_staff_3m: number };
  locations: Loc[]; best: { id: string; name: string; pct: number } | null;
  gap_month_total: number; gap_year_total: number;
};

const SKIP_TEXT: Record<string, string> = {
  no_sales: 'no sales booked here (support cost)',
  no_staff: 'no staff cost booked here',
  too_small: 'too small to compare',
};

function Spark({ points }: { points: Point[] }) {
  const vals = points.map((p) => p.pct);
  const nums = vals.filter((v): v is number => v != null);
  if (nums.length < 2) return <span className="muted">-</span>;
  const lo = Math.min(...nums); const hi = Math.max(...nums); const span = hi - lo || 1;
  const w = 96; const h = 24;
  const path = vals.map((v, i) => (v == null ? null : `${(i / (vals.length - 1) * w).toFixed(1)},${(h - 2 - (v - lo) / span * (h - 4)).toFixed(1)}`))
    .reduce<string[]>((acc, p) => { if (p) acc.push(`${acc.length ? 'L' : 'M'}${p}`); return acc; }, []).join(' ');
  return (
    <svg width={w} height={h} role="img" aria-label="Staff cost percent of sales over 12 months"><path d={path} fill="none" stroke="currentColor" strokeWidth={1.5} /></svg>
  );
}

export default function LabourCostPct() {
  const [v, setV] = useState<Labour | null>(null);
  useEffect(() => { rpc<Labour>('hr', 'labour_cost_pct').then(setV).catch(() => setV(null)); }, []);
  if (!v) return null;
  const withBoth = v.locations.filter((l) => l.last3_pct != null);
  if (!withBoth.length) return null;

  const m = (n: number | null) => (n == null ? '-' : money(n, v.currency));
  const comparable = v.locations.filter((l) => l.comparable);
  const others = v.locations.filter((l) => !l.comparable);

  return (
    <div id="labour-pct">
      <Card title={<><NewTag />Labour cost by location</>} aside={<span className="muted small">staff cost as % of sales, last 12 months</span>}>
        <p style={{ marginTop: 0 }}>
          Whole company, last 3 months: <b>{v.company.last3_pct ?? '-'}%</b> of sales goes on staff
          {v.company.prior3_pct != null ? <span className="muted"> (the 3 months before: {v.company.prior3_pct}%)</span> : null}.
        </p>
        {v.best && v.gap_month_total > 0 && (
          <p>
            If every location matched your best, <b>{v.best.name}</b> ({v.best.pct}%), you would keep about <b>{m(v.gap_month_total)}</b> a month
            <span className="muted"> ({m(v.gap_year_total)} a year at this rate)</span>.
          </p>
        )}
        {!v.best && <p className="muted small">At least two locations with both sales and staff cost are needed to compare.</p>}
        {comparable.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Location</th><th>Staff cost % of sales</th><th>Above best</th><th>Money gap a month</th><th>12 months</th></tr></thead>
            <tbody>{comparable.map((l) => (
              <tr key={l.id}>
                <td><b>{l.name}</b>{l.id === v.best?.id && <span className="muted small"> best</span>}</td>
                <td>
                  {l.last3_pct}%
                  {l.change_pts != null && <div className="small" style={{ color: l.rising ? 'var(--bad)' : undefined }}>
                    {l.change_pts > 0 ? '+' : ''}{l.change_pts} pts vs the 3 months before</div>}
                </td>
                <td>{l.vs_best_pts ? `+${l.vs_best_pts} pts` : '-'}</td>
                <td>{l.gap_month > 0 ? m(l.gap_month) : '-'}</td>
                <td><Spark points={l.series} /></td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        <p className="muted small" style={{ marginBottom: 0 }}>
          Staff cost is gross pay plus employer contributions from approved and paid pay runs, by the cost centre on the pay line (or the person&apos;s own).
          Sales are the revenue booked to the same cost centre.
          {v.company.unassigned_staff_3m > 0 ? ` ${m(v.company.unassigned_staff_3m)} of staff cost in the last 3 months has no cost centre and is only in the company figure.` : ''}
          {others.length > 0 ? ` Not compared: ${others.map((l) => `${l.name} (${SKIP_TEXT[l.skip_reason ?? 'too_small']})`).join(', ')}.` : ''}
        </p>
      </Card>
    </div>
  );
}
