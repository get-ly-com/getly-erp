import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer lifetime forecast (6340): what the customers you already have are expected to bring in over the next 12
// months, from each one's own buying rhythm and how long they have been quiet, set against the sales plan when there
// is one. Existing customers only, so a shortfall is what new customers or growth must cover. Rules only, no AI.
// Owners, admins and accountants only; hides until 6340 is applied or when the person may not see it.

type State = 'on_rhythm' | 'slowing' | 'quiet' | 'gone';
type Cust = {
  customer_id: string; name: string; invoices: number; last_on: string; days_quiet: number; usual_gap: number;
  orders_per_year: number; avg_order: number; survival: number; state: State; expected: number; at_risk: number;
};
type Plan = {
  source: 'goals' | 'budget'; label: string; plan: number; covered_days: number;
  forecast_same_days: number; gap: number; pct_of_plan: number | null;
};
type Forecast = {
  base: string; as_of: string; from: string; to: string;
  totals: { customers: number; forecast: number; potential: number; at_risk: number; last_12m: number; change_pct: number | null; top10_share_pct: number | null };
  states: { state: State; customers: number; forecast: number; at_risk: number }[];
  plans: Plan[]; previous: { as_of: string; forecast: number } | null; top: Cust[]; at_risk_top: Cust[];
};

const STATE_LABEL: Record<State, string> = { on_rhythm: 'Ordering as usual', slowing: 'Slowing down', quiet: 'Gone quiet', gone: 'Probably gone' };
const STATE_HELP: Record<State, string> = {
  on_rhythm: 'Quiet for up to 1.5 of their usual gaps between orders', slowing: '1.5 to 2.5 gaps', quiet: '2.5 to 4 gaps', gone: 'More than 4 gaps, or 2 years'
};

export default function LtvForecast() {
  const [f, setF] = useState<Forecast | null>(null);
  useEffect(() => { rpc<Forecast>('analytics', 'ltv_forecast').then(setF).catch(() => setF(null)); }, []);
  if (!f || f.totals.customers === 0) return null;

  const t = f.totals;
  const cur = (v: number) => money(v, f.base);
  const prev = f.previous;
  const prevChange = prev && prev.forecast > 0 ? Math.round(((t.forecast - prev.forecast) / prev.forecast) * 1000) / 10 : null;

  return (
    <section className="card" id="ltv-forecast" aria-labelledby="ltv-forecast-title">
      <h2 id="ltv-forecast-title" style={{ marginTop: 0 }}><NewTag />What your customers will bring in over the next 12 months</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        From {formatDate(f.from)} to {formatDate(f.to)}, worked out per customer from how often they order, how much they spend each
        time and how long it has been since their last order. It counts the customers you already have, so anything on top has to come
        from new customers.
      </p>
      <p className="small">
        <b>{cur(t.forecast)}</b> expected from <b>{t.customers}</b> customers
        {t.change_pct !== null && <> · {t.change_pct >= 0 ? 'up' : 'down'} <b className={t.change_pct < 0 ? 'text-danger' : ''}>{Math.abs(t.change_pct)}%</b> on the {cur(t.last_12m)} they spent in the last 12 months</>}
        {prevChange !== null && prev && <> · {prevChange >= 0 ? 'up' : 'down'} {Math.abs(prevChange)}% since {formatDate(prev.as_of)}</>}
        {t.at_risk > 0 && <> · <b className="text-danger">{cur(t.at_risk)}</b> lost so far to customers slowing down</>}
        {t.top10_share_pct !== null && <> · top 10 customers are {t.top10_share_pct}% of it</>}
      </p>

      {f.plans.length > 0 && (
        <div className="table-wrap" style={{ marginBottom: 12 }}><table>
          <thead><tr><th>Your plan</th><th className="num">Plan</th><th className="num">Expected from current customers</th><th className="num">Still to find</th></tr></thead>
          <tbody>{f.plans.map((p) => (
            <tr key={p.source}>
              <td><b>{p.label}</b>
                {p.covered_days < 360 && <div className="muted small">Covers {p.covered_days} of the 365 days, so only those days are compared</div>}</td>
              <td className="num">{cur(p.plan)}</td>
              <td className="num">{cur(p.forecast_same_days)}{p.pct_of_plan !== null && <span className="muted small"> ({p.pct_of_plan}%)</span>}</td>
              <td className="num">{p.gap >= 0 ? <span className="muted">Covered</span> : <b className="text-danger">{cur(-p.gap)}</b>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}

      <div className="table-wrap" style={{ marginBottom: 12 }}><table>
        <thead><tr><th>Buying pattern</th><th className="num">Customers</th><th className="num">Expected</th><th className="num">Lost to slowing</th></tr></thead>
        <tbody>{f.states.map((s) => (
          <tr key={s.state}>
            <td><b>{STATE_LABEL[s.state]}</b> <span className="muted small">{STATE_HELP[s.state]}</span></td>
            <td className="num">{s.customers}</td><td className="num">{cur(s.forecast)}</td>
            <td className="num">{s.at_risk > 0 ? cur(s.at_risk) : <span className="muted">-</span>}</td>
          </tr>
        ))}</tbody>
      </table></div>

      <div className="table-wrap"><table>
        <thead><tr><th>Customer</th><th className="num">Orders a year</th><th className="num">Average order</th><th className="num">Chance still buying</th><th className="num">Expected</th></tr></thead>
        <tbody>{f.top.map((c) => (
          <tr key={c.customer_id}>
            <td><b>{c.name}</b>
              <div className="muted small">
                {c.invoices} order{c.invoices === 1 ? '' : 's'}, last {formatDate(c.last_on)} ·{' '}
                {c.state === 'on_rhythm' ? STATE_LABEL.on_rhythm : <span className={`badge ${c.state === 'slowing' ? 'pending' : 'failed'}`}>{STATE_LABEL[c.state]}</span>}
              </div></td>
            <td className="num">{c.orders_per_year}</td><td className="num">{cur(c.avg_order)}</td>
            <td className="num">{Math.round(c.survival * 100)}%</td><td className="num"><b>{cur(c.expected)}</b></td>
          </tr>
        ))}</tbody>
      </table></div>

      {f.at_risk_top.length > 0 && (
        <>
          <h3>Most to win back</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Customer</th><th className="num">Quiet for</th><th className="num">Usual gap</th><th className="num">Expected</th><th className="num">Lost to slowing</th></tr></thead>
            <tbody>{f.at_risk_top.map((c) => (
              <tr key={c.customer_id}>
                <td><b>{c.name}</b></td>
                <td className="num">{c.days_quiet} days</td><td className="num">{Math.round(c.usual_gap)} days</td>
                <td className="num">{cur(c.expected)}</td><td className="num"><b className="text-danger">{cur(c.at_risk)}</b></td>
              </tr>
            ))}</tbody>
          </table></div>
        </>
      )}
      <p className="muted small">
        How it works: average order x orders a year x the chance they are still buying x how much to trust their rhythm. The chance is 90% while
        they order as usual, 60% when slowing, 30% when quiet and 5% when probably gone, measured in their own usual gap between orders.
        Customers with only one or two orders count for less (40% and 70%) because there is no rhythm yet. The plan is your monthly sales goals
        and, if there is one, your approved budget, counted over the same days. Seasons are not modelled: every month counts the same.
      </p>
    </section>
  );
}
