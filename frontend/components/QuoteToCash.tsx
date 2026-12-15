import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Quote-to-cash speed (6490): for deals won in the last 12 months, the median days from the quote being sent to
// accepted, ordered, delivered, invoiced and paid; the slowest step; each step's trend; and the same by salesperson.
// Owners, admins and accountants only (same as the CEO view). Rules only, no AI. Hides itself until 6490 is
// applied, when the person may not see it, or when there is nothing to show.

type Step = {
  step: number; name: string; measured: number; median_days: number | null; recent_n: number; recent_median: number | null;
  prior_n: number; prior_median: number | null; change: number | null; trend: 'slower' | 'quicker' | 'steady' | null;
};
type Rep = {
  user_id: string | null; email: string | null; won: number; steps: Record<string, { n: number; median_days: number }>;
  total_median: number | null; total_measured: number | null; vs_company: number | null; slowest_step: number | null; slowest_median: number | null;
};
type Month = { month: string; median_days: number | null; measured: number };
type Q2C = {
  months: number; min_measured: number; window_days: number;
  totals: { won: number; ordered: number; delivered: number; invoiced: number; paid: number };
  steps: Step[]; slowest: { step: number; median_days: number; measured: number } | null; reps: Rep[]; trend: Month[];
  waiting: { to_invoice: number; to_invoice_oldest_days: number | null; to_pay: number; to_pay_oldest_days: number | null };
};

const TREND: Record<string, { label: string; color: string }> = {
  slower: { label: 'Slower', color: 'var(--bad)' },
  quicker: { label: 'Quicker', color: 'var(--good)' },
  steady: { label: 'Steady', color: 'var(--muted)' }
};
const NAMES = ['Sent to paid', 'Sent to accepted', 'Accepted to order', 'Order to delivered', 'Delivered to invoiced', 'Invoiced to paid'];
const FLOW = [1, 2, 3, 4, 5];

const days = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${Math.round(v)} days`);

function Spark({ months }: { months: Month[] }) {
  const present = months.map((m) => m.median_days).filter((v): v is number => v !== null);
  if (present.length < 2) return <span className="muted small">not enough months</span>;
  const lo = Math.min(...present), hi = Math.max(...present), span = Math.max(hi - lo, 1);
  const w = 140, h = 30, step = w / (months.length - 1);
  const pts = months.map((m, i) => (m.median_days === null ? null : `${(i * step).toFixed(1)},${(h - 2 - ((m.median_days - lo) / span) * (h - 4)).toFixed(1)}`))
    .filter((p): p is string => p !== null);
  return (
    <svg width={w} height={h} role="img" aria-label={`Median days from quote sent to paid, by month the money arrived: ${present.map((v) => Math.round(v)).join(', ')}`}>
      <polyline points={pts.join(' ')} fill="none" stroke="currentColor" strokeWidth={1.5} />
    </svg>
  );
}

export default function QuoteToCash() {
  const [d, setD] = useState<Q2C | null>(null);
  useEffect(() => {
    rpc<Q2C>('analytics', 'quote_to_cash').then(setD).catch(() => setD(null));
  }, []);
  if (!d || d.totals.won === 0) return null;

  const t = d.totals;
  const flow = d.steps.filter((s) => s.step >= 1);
  const whole = d.steps.find((s) => s.step === 0);
  const max = Math.max(1, ...flow.map((s) => s.median_days ?? 0));
  const slowName = d.slowest ? NAMES[d.slowest.step] : null;
  return (
    <section className="card" id="quote-to-cash" aria-labelledby="quote-to-cash-title">
      <h2 id="quote-to-cash-title" style={{ marginTop: 0 }}><NewTag />How fast a won quote turns into cash</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Median days for each step, over the {t.won} quotes won in the last {d.months} months. A quote counts in a step only when both ends
        are recorded (a quote with no order or no delivery skips those steps). A trend compares steps finished in the last {d.window_days} days
        with the {d.window_days} days before, and needs 3 in each.
      </p>
      <p className="small">
        {slowName && d.slowest
          ? <><b>Slowest step: {slowName}</b>, about {Math.round(d.slowest.median_days)} days (from {d.slowest.measured} quotes). </>
          : <>Not enough finished quotes yet to name a slowest step (needs {d.min_measured}). </>}
        {whole && whole.median_days !== null && <>Sent to paid: <b>{days(whole.median_days)}</b> from {whole.measured} fully paid quotes. </>}
        {t.won - t.paid} of {t.won} are not fully paid yet.
      </p>
      <div className="table-wrap"><table>
        <thead><tr><th>Step</th><th>Median</th><th>Measured</th><th>Last {d.window_days} days against the {d.window_days} before</th><th>Trend</th></tr></thead>
        <tbody>{flow.map((s) => (
          <tr key={s.step}>
            <td><b>{s.name}</b>{d.slowest?.step === s.step && <span className="small" style={{ color: 'var(--bad)' }}> slowest</span>}</td>
            <td>
              {s.median_days === null ? <span className="muted small">no data</span> : <b>{days(s.median_days)}</b>}
              <div aria-hidden="true" style={{ height: 4, background: 'currentColor', opacity: 0.25, width: `${((s.median_days ?? 0) / max) * 100}%`, minWidth: s.median_days ? 2 : 0, marginTop: 2 }} />
            </td>
            <td className="small">{s.measured} quotes</td>
            <td className="small">{s.change === null ? <span className="muted">not enough in both periods</span> : `${days(s.prior_median)} to ${days(s.recent_median)}`}</td>
            <td className="small">{s.trend ? <b style={{ color: TREND[s.trend].color }}>{TREND[s.trend].label}</b> : <span className="muted">-</span>}</td>
          </tr>
        ))}</tbody>
      </table></div>
      <p className="small" style={{ marginBottom: 4 }}>
        Sent to paid by month the money arrived: <Spark months={d.trend} />
      </p>
      <p className="small muted" style={{ marginTop: 0 }}>
        Still waiting: {d.waiting.to_invoice} won quotes with no invoice yet{d.waiting.to_invoice_oldest_days !== null && ` (oldest ${d.waiting.to_invoice_oldest_days} days)`},
        {' '}{d.waiting.to_pay} invoiced and not fully paid{d.waiting.to_pay_oldest_days !== null && ` (oldest ${d.waiting.to_pay_oldest_days} days)`}.
        The detail is in Unbilled work and Customer payment habit.
      </p>
      {d.reps.length > 0 && (
        <>
          <h3>By salesperson</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Salesperson</th><th>Won</th>{FLOW.map((n) => <th key={n}>{NAMES[n]}</th>)}<th>Sent to paid</th><th>Slowest step</th></tr></thead>
            <tbody>{d.reps.map((r) => (
              <tr key={r.user_id ?? 'none'}>
                <td><b>{r.user_id ? (r.email ?? 'Unknown') : 'No owner recorded'}</b></td>
                <td>{r.won}</td>
                {FLOW.map((n) => <td key={n} className="small">{r.steps[String(n)] ? days(r.steps[String(n)].median_days) : <span className="muted">-</span>}</td>)}
                <td className="small">{r.total_median === null ? <span className="muted">-</span> : <>
                  <b>{days(r.total_median)}</b>
                  {r.vs_company !== null && r.vs_company !== 0 && <div style={{ color: r.vs_company > 0 ? 'var(--bad)' : 'var(--good)' }}>
                    {Math.abs(Math.round(r.vs_company))} days {r.vs_company > 0 ? 'slower' : 'quicker'} than the company</div>}</>}</td>
                <td className="small">{r.slowest_step === null ? <span className="muted">-</span> : `${NAMES[r.slowest_step]} (${days(r.slowest_median)})`}</td>
              </tr>
            ))}</tbody>
          </table></div>
          <p className="small muted">The salesperson is the owner of the deal, otherwise whoever made the quote. A salesperson&apos;s step needs 3 quotes before it shows.</p>
        </>
      )}
    </section>
  );
}
