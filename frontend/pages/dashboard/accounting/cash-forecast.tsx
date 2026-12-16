import { useCallback, useEffect, useState } from 'react';
import { BarChart, PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import k from '@/styles/accounting.module.css';

// Cash-in and sales forecast (8021). Cash: every unpaid invoice expected on its due date plus the customer's usual
// lateness; doubtful money (disputed, or a high-risk customer already past the expected date) is kept apart.
// Sales: average of the last 3 months moved by the recent trend (capped at 25%). Read only, rules only.

type Week = { week_start: string; amount: number; invoices: number };
type Month = { month: string; amount: number };
type View = {
  base: string; as_of: string; cash_weeks: Week[];
  cash_other: { later: number; doubtful: number; doubtful_count: number };
  sales_history: Month[]; sales_forecast: Month[];
  why: { avg_last_3: number; avg_prev_3: number; trend_pct: number };
};

const monthName = (d: string) => new Date(d).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });

export default function CashForecast() {
  return <AppShell><CashForecastApp /></AppShell>;
}

function CashForecastApp() {
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setError('');
    rpc<View>('analytics', 'fc8021_forecast', {})
      .then(setView)
      .catch((e: any) => setError(e?.message || 'Could not load the forecast'));
  }, []);
  useEffect(load, [load]);

  if (!view) {
    return (
      <div className="stack">
        <AccountingNav />
        {error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={3} /></>}
      </div>
    );
  }

  const base = view.base;
  const fmt = (v: number) => money(v, base);
  const cash13 = view.cash_weeks.reduce((s, w) => s + Number(w.amount || 0), 0);
  const nextMonth = view.sales_forecast[0];
  const hasSales = view.sales_history.some((m) => Number(m.amount) > 0);
  const trend = view.why.trend_pct;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Cash and sales forecast"
        line="When the money customers owe you is likely to arrive, and what sales the next three months may bring, based on your own history."
      />

      <div className={k.statRow}>
        <div className={k.stat}>
          <span className="muted small">Expected in, next 13 weeks</span>
          <span className={k.amount} style={{ color: 'var(--accent)' }}>{fmt(cash13)}</span>
          {view.cash_other.later > 0 && <span className="muted small">{fmt(view.cash_other.later)} due later</span>}
        </div>
        <div className={k.stat}>
          <span className="muted small">Doubtful</span>
          <span className={k.amount} style={{ color: view.cash_other.doubtful > 0 ? 'var(--danger)' : undefined }}>{fmt(view.cash_other.doubtful)}</span>
          <span className="muted small">{view.cash_other.doubtful_count} invoices disputed or with a high-risk customer</span>
        </div>
        <div className={k.stat}>
          <span className="muted small">Sales forecast, {nextMonth ? monthName(nextMonth.month) : 'this month'}</span>
          <span className={k.amount}>{nextMonth ? fmt(nextMonth.amount) : '-'}</span>
          <span className="muted small">{trend === 0 ? 'Flat trend' : `Trend ${trend > 0 ? '+' : ''}${trend}% over 3 months`}</span>
        </div>
      </div>

      <div className="card">
        <h3>Cash coming in, week by week</h3>
        {cash13 === 0 ? (
          <EmptyState compact title="Nothing expected" line="No unpaid invoices are expected in the next 13 weeks." />
        ) : (
          <>
            <BarChart data={view.cash_weeks.map((w) => ({ label: formatDate(w.week_start), value: Number(w.amount) }))} format={fmt} />
            <p className="muted small">
              Each unpaid invoice is placed on its due date plus the number of days late that customer usually pays.
              Money already past that date is counted in the coming week. Disputed invoices, and high-risk customers who are
              already late, are kept out and shown as doubtful.
            </p>
          </>
        )}
      </div>

      <div className="card">
        <h3>Sales, last 12 months and next 3</h3>
        {!hasSales ? (
          <EmptyState compact title="No sales history yet" line="The forecast appears once you have sent invoices in the last 12 months." />
        ) : (
          <>
            <BarChart data={view.sales_history.map((m) => ({ label: monthName(m.month), value: Number(m.amount) }))} format={fmt} />
            <div className="table-wrap">
              <table>
                <thead><tr><th>Month</th><th>Forecast sales</th></tr></thead>
                <tbody>
                  {view.sales_forecast.map((m) => (
                    <tr key={m.month}><td>{monthName(m.month)}</td><td>{fmt(m.amount)}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="muted small">
              Why: the last 3 full months averaged {fmt(view.why.avg_last_3)} a month and the 3 before averaged {fmt(view.why.avg_prev_3)}.
              The forecast starts from {fmt(view.why.avg_last_3)} and follows that trend ({trend > 0 ? '+' : ''}{trend}%, never more than 25% either way).
            </p>
          </>
        )}
      </div>
    </div>
  );
}
