import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Break-even clock (migration 5690): the day of the month the company covers its fixed costs, against last month.
// Owners, admins and accountants only; for anyone else, or before 5690 is applied, nothing is drawn.

type Month = {
  status: 'covered' | 'on_track' | 'behind' | 'missed' | 'no_sales' | 'no_margin' | 'no_fixed';
  days_in_month: number; revenue: number; variable_costs: number; contribution: number; cm_pct: number | null;
  fixed_costs: number; covered_pct: number | null; covered_day: number | null; projected_day: number | null;
};
type Clock = {
  currency: string; day_of_month: number; sentence: string; days_ahead: number | null; fixed_basis: 'last_3_months' | 'this_month';
  this_month: Month; last_month: Month; fixed_lines: { name: string; group: string; monthly: number }[];
};

export default function BreakEvenClock({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Clock | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Clock>('analytics', 'breakeven_clock').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || c.this_month.status === 'no_fixed') return null;
  const t = c.this_month;
  const l = c.last_month;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const pct = Math.round(t.covered_pct ?? 0);
  const day = t.covered_day ?? t.projected_day;
  const late = t.status === 'behind' || t.status === 'no_margin' || t.status === 'no_sales';
  const big = t.covered_day != null ? `Day ${t.covered_day}` : t.status === 'on_track' && day != null ? `Day ${day}` : 'Not yet';
  const label = t.covered_day != null ? 'Fixed costs covered on' : t.status === 'on_track' ? 'Fixed costs covered on (projected)' : 'Fixed costs this month';

  return (
    <section className="card stack" id="breakeven" aria-label="Break-even clock">
      <span><NewTag /><span className="muted">Break-even clock</span></span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{big}</strong>
      <span className="muted" style={{ margin: 0 }}>{label}</span>
      <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct} aria-label="Share of fixed costs covered"
        style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
        <div style={{ width: `${Math.min(100, pct)}%`, height: '100%', background: late ? 'var(--warn, #b54708)' : 'var(--ok, #067647)' }} />
      </div>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Contribution so far {m(t.contribution)} of {m(t.fixed_costs)} fixed costs ({pct}%)
        {t.cm_pct != null ? ` · Keeps ${t.cm_pct}% of each sale after variable costs` : ''}
      </p>
      <p className="muted" style={{ margin: 0 }}>
        Last month: {l.covered_day != null ? `covered on day ${l.covered_day}` : l.status === 'no_fixed' ? 'no fixed costs booked' : 'not covered'}
        {l.status !== 'no_fixed' ? ` (fixed costs ${m(l.fixed_costs)})` : ''}
      </p>
      {!!c.fixed_lines.length && (
        <p className="muted" style={{ margin: 0 }}>
          Fixed costs {c.fixed_basis === 'last_3_months' ? '(average of the last 3 months)' : '(this month so far)'}:{' '}
          {c.fixed_lines.slice(0, 4).map((f) => `${f.name} ${m(f.monthly)}`).join(', ')}
        </p>
      )}
    </section>
  );
}
