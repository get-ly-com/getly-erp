import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Budget overrun alert (migration 6990): accounts and departments over budget this month, and the month-end forecast.
// Owners, admins and accountants only; for anyone else, before 6990 is applied, or with no budget this month, nothing is drawn.

type Row = {
  kind: 'account' | 'department'; id: string; code: string | null; name: string;
  budget: number; spent: number; forecast: number; status: 'over' | 'heading';
  over_by: number; forecast_over_by: number; used_pct: number;
};
type Gap = {
  currency: string; day_of_month: number; lines_budgeted: number; over: number; heading: number;
  forecast_gap: number; rows: Row[]; sentence: string;
};

export default function BudgetGapCard() {
  const [g, setG] = useState<Gap | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Gap>('analytics', 'budget_gap').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, []);

  if (!g || !g.lines_budgeted) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);
  const bad = g.over > 0;

  return (
    <section className="card stack" id="budget-gap" aria-label="Budget overrun alert">
      <span className="muted">This month against budget (day {g.day_of_month})</span>
      <strong style={{ color: bad ? 'var(--danger, #b42318)' : g.heading ? 'var(--warn, #b54708)' : undefined }}>{g.sentence}</strong>
      {g.rows.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Line</th><th>Budget</th><th>Spent so far</th><th>Month-end forecast</th><th /></tr></thead>
            <tbody>
              {g.rows.slice(0, 8).map((r) => (
                <tr key={`${r.kind}:${r.id}`}>
                  <td>{r.kind === 'department' ? 'Department: ' : ''}{r.code ? `${r.code} ` : ''}{r.name}</td>
                  <td>{m(r.budget)}</td>
                  <td>{m(r.spent)} ({Math.round(r.used_pct)}%)</td>
                  <td>{m(r.forecast)}</td>
                  <td>{r.status === 'over' ? `Over by ${m(r.over_by)}` : `Heading over by ${m(r.forecast_over_by)}`}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Forecast is the largest of spent so far, the last 3 months&apos; average, and (from mid-month) the pace so far.
      </p>
    </section>
  );
}
