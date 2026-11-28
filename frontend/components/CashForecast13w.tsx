import { Fragment, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// 13-week cash forecast, week by week, from accounting.cash_forecast_13w_detail (migration 1646).
// Opening cash is the cash and bank accounts; money in is open invoices on the date each customer usually pays;
// money out is open bills, pay runs, recurring bills and leases. Rules only: no growth guesses, no AI.
// Hides itself if the function is not there yet, so the page is unchanged until the migration is applied.

type Why = { label: string; amount: number; kind: string; origin: 'actual' | 'estimate'; on: string; note: string };
type Week = {
  week: number; start: string; end: string; opening: number; inflow: number; outflow: number; closing: number; low: number;
  in_actual: number; in_estimate: number; out_actual: number; out_estimate: number; origin: 'actual' | 'estimate';
  below_zero: boolean; below_min: boolean; why: Why[];
};
type Forecast = {
  currency: string; opening_cash: number; min_cash: number; weeks: Week[];
  lowest: { week: number; start: string; low: number } | null;
  breach: { week: number; start: string; low: number; reason: 'below_zero' | 'below_min' } | null;
  notes: string[];
};

const short = (v: string) => new Date(`${String(v).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

function Badge({ origin }: { origin: 'actual' | 'estimate' }) {
  const est = origin === 'estimate';
  return (
    <span title={est ? 'Worked out from your records (timing or amount), not a recorded figure' : 'From recorded documents and balances'}
      style={{ fontSize: 11, padding: '1px 6px', borderRadius: 8, marginLeft: 6, whiteSpace: 'nowrap',
        border: '1px solid var(--border)', color: est ? 'var(--warn)' : 'var(--muted)' }}>
      {est ? 'Estimate' : 'Actual'}
    </span>
  );
}

export default function CashForecast13w() {
  const [data, setData] = useState<Forecast | null>(null);
  const [open, setOpen] = useState<number | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Forecast>('accounting', 'cash_forecast_13w_detail', {})
      .then((r) => { if (live && r && Array.isArray(r.weeks)) setData(r); })
      .catch(() => { /* not available yet: show nothing */ });
    return () => { live = false; };
  }, []);

  if (!data) return null;
  const cur = data.currency;
  const min = Number(data.min_cash) || 0;
  const weeks = data.weeks.map((w) => ({ ...w, closing: Number(w.closing), low: Number(w.low) }));
  const top = Math.max(1, ...weeks.map((w) => Math.abs(w.closing)), Math.abs(Number(data.opening_cash)), min);
  const tone = (w: Week) => (w.below_zero ? 'var(--danger)' : w.below_min ? 'var(--warn)' : 'var(--accent)');

  return (
    <section className="card" aria-label="13-week cash forecast">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
        <h3 style={{ margin: 0 }}>Cash, next 13 weeks</h3>
        <span className="muted small">
          In the bank now {money(data.opening_cash, cur)}<Badge origin="actual" />
          {min > 0 && <> · minimum {money(min, cur)}</>}
        </span>
      </div>
      <p className="muted small" style={{ margin: '6px 0 12px' }}>
        {data.breach
          ? `Cash drops to ${money(data.breach.low, cur)} in the week of ${short(data.breach.start)}, ${data.breach.reason === 'below_zero' ? 'below zero' : 'under your minimum'}. The Cash shortfall agent in Brain will suggest what to chase and what can wait.`
          : 'Cash stays above zero' + (min > 0 ? ' and your minimum' : '') + ' for all 13 weeks.'}
        {' '}Invoices are placed on the date each customer usually pays, from their paid invoices.
      </p>

      {/* Simple bar per week: closing cash, red below zero, amber under the minimum */}
      <div role="img" aria-label="Closing cash each week" style={{ display: 'grid', gridTemplateColumns: 'repeat(13, 1fr)', gap: 4, alignItems: 'end', height: 120, marginBottom: 8 }}>
        {weeks.map((w) => (
          <div key={w.week} title={`Week of ${short(w.start)}: ${money(w.closing, cur)}`} style={{ display: 'flex', flexDirection: 'column', justifyContent: 'flex-end', height: '100%' }}>
            <div style={{ height: `${Math.max(3, (Math.abs(w.closing) / top) * 100)}%`, background: tone(w), opacity: w.closing < 0 ? 0.85 : 0.6, borderRadius: 3 }} />
          </div>
        ))}
      </div>

      <div style={{ overflowX: 'auto' }}>
        <table className="table">
          <thead>
            <tr><th>Week of</th><th className="num">Opening</th><th className="num">In</th><th className="num">Out</th><th className="num">Closing</th><th className="num">Lowest point</th><th /></tr>
          </thead>
          <tbody>
            {weeks.map((w) => (
              <Fragment key={w.week}>
                <tr>
                  <td>{short(w.start)}</td>
                  <td className="num">{money(w.opening, cur)}</td>
                  <td className="num" title={`Actual ${money(w.in_actual, cur)}, estimate ${money(w.in_estimate, cur)}`}>
                    {money(w.inflow, cur)}{Number(w.in_estimate) > 0 && <Badge origin="estimate" />}
                  </td>
                  <td className="num" title={`Actual ${money(w.out_actual, cur)}, estimate ${money(w.out_estimate, cur)}`}>
                    {money(w.outflow, cur)}{Number(w.out_estimate) > 0 && <Badge origin="estimate" />}
                  </td>
                  <td className="num">{money(w.closing, cur)}<Badge origin={w.origin} /></td>
                  <td className="num" style={{ color: w.below_zero ? 'var(--danger)' : w.below_min ? 'var(--warn)' : undefined }}>{money(w.low, cur)}</td>
                  <td>{w.why.length > 0 && <button type="button" className="btn-link" onClick={() => setOpen(open === w.week ? null : w.week)} aria-expanded={open === w.week}>Why</button>}</td>
                </tr>
                {open === w.week && (
                  <tr>
                    <td colSpan={7}>
                      <ul style={{ margin: 0, paddingLeft: 18 }}>
                        {w.why.map((y, i) => (
                          <li key={i} className="small">
                            <strong>{y.label}</strong> {money(y.amount, cur)} on {short(y.on)}<Badge origin={y.origin} />
                            <div className="muted">{y.note}</div>
                          </li>
                        ))}
                      </ul>
                    </td>
                  </tr>
                )}
              </Fragment>
            ))}
          </tbody>
        </table>
      </div>
      {data.notes.length > 0 && <p className="muted small" style={{ marginBottom: 0 }}>{data.notes.join(' ')}</p>}
    </section>
  );
}
