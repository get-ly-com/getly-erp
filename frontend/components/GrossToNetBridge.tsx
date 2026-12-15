import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money, monthLabel } from '@/lib/planning';
import { rpc } from '@/lib/db';

// Gross-to-net revenue bridge (migration 6350): list revenue down to cash received, step by step, 12 months, and the biggest leak.
// Rules only, no AI. Owners, admins and accountants only; hides until 6350 is applied, when the person may not see it, or with no sales.

type Month = {
  month: string; list_revenue: number; discounts: number; returns: number; net_revenue: number; fees: number; bad_debt: number;
  fx: number; expected_cash: number; timing: number; cash: number; leak: number; leak_pct: number | null; docs: number;
};
type Total = Omit<Month, 'month' | 'docs' | 'leak_pct'> & { leak_pct: number | null; kept_pct: number | null };
type Step = { key: string; label: string; amount: number; pct_of_list: number };
type Alert = { month: string; leak_pct: number; was_pct: number | null; step: string; step_label: string; step_pct: number | null; step_was_pct: number | null };
type Result = {
  has_data: boolean; currency: string; months: Month[]; total: Total; steps: Step[]; biggest: Step | null; sentence?: string; alert: Alert | null;
};

const pct = (v: number | null | undefined) => (v == null ? '—' : `${v}%`);

export default function GrossToNetBridge() {
  const [r, setR] = useState<Result | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Result>('analytics', 'gross_to_net').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);
  if (!r || !r.has_data || !r.total || !Array.isArray(r.months)) return null;

  const m = (v: number) => money(v, r.currency);
  const t = r.total;
  const list = t.list_revenue || 1;
  const maxStep = Math.max(...r.steps.map((s) => s.amount), 1);
  const rows = r.months.filter((x) => x.list_revenue > 0 || x.cash !== 0);

  // The 12-month walk, top to bottom: each line is one step of the bridge
  const walk: { label: string; value: number; sign: '' | '-' | '+'; strong?: boolean }[] = [
    { label: 'List revenue (before tax)', value: t.list_revenue, sign: '', strong: true },
    { label: 'Discounts and loyalty points', value: t.discounts, sign: '-' },
    { label: 'Returns and credit notes', value: t.returns, sign: '-' },
    { label: 'Net revenue', value: t.net_revenue, sign: '', strong: true },
    { label: 'Payment and marketplace fees', value: t.fees, sign: '-' },
    { label: 'Bad debt written off', value: t.bad_debt, sign: '-' },
    { label: t.fx < 0 ? 'Exchange-rate loss' : 'Exchange-rate gain', value: Math.abs(t.fx), sign: t.fx < 0 ? '-' : '+' },
    { label: 'Expected cash', value: t.expected_cash, sign: '', strong: true },
    { label: 'Tax and timing (not a leak)', value: Math.abs(t.timing), sign: t.timing < 0 ? '-' : '+' },
    { label: 'Cash received', value: t.cash, sign: '', strong: true },
  ];

  return (
    <section className="card stack" id="gross-to-net" aria-label="Gross to net revenue bridge">
      <h3 style={{ margin: 0 }}><NewTag />From list price to cash</h3>
      <p className="muted small" style={{ margin: 0 }}>
        Last 12 months, step by step. Each step sits in the month it happened.{r.sentence ? ` ${r.sentence}` : ''}
      </p>
      {r.alert && (
        <p role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {monthLabel(r.alert.month)}: {pct(r.alert.leak_pct)} of list revenue leaked away, against {pct(r.alert.was_pct == null ? null : Math.round(r.alert.was_pct * 10) / 10)} over
          the 3 months before. {r.alert.step_label} moved most.
        </p>
      )}

      <div className="table-wrap">
        <table>
          <caption className="muted small" style={{ textAlign: 'left' }}>12-month bridge</caption>
          <thead><tr><th>Step</th><th className="num">Amount</th><th className="num">Share of list</th></tr></thead>
          <tbody>
            {walk.map((w) => (
              <tr key={w.label}>
                <td>{w.strong ? <strong>{w.label}</strong> : w.label}</td>
                <td className="num">{w.strong ? <strong>{m(w.value)}</strong> : `${w.sign} ${m(w.value)}`}</td>
                <td className="num">{pct(Math.round((w.value / list) * 1000) / 10)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {r.steps.length > 0 && (
        <div className="stack" aria-label="Leaks, biggest first">
          <strong>Where it leaks</strong>
          {r.steps.map((s, i) => (
            <div key={s.key}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                <span>{s.label}{i === 0 ? ' (biggest)' : ''}</span>
                <span>{m(s.amount)} · {pct(s.pct_of_list)}</span>
              </div>
              <div style={{ background: 'var(--border, #e4e7ec)', borderRadius: 4, height: 8 }} aria-hidden="true">
                <div style={{ width: `${Math.max((s.amount / maxStep) * 100, 2)}%`, height: 8, borderRadius: 4,
                  background: i === 0 ? 'var(--danger, #b42318)' : 'var(--brand, #175cd3)' }} />
              </div>
            </div>
          ))}
        </div>
      )}

      <div className="table-wrap">
        <table>
          <caption className="muted small" style={{ textAlign: 'left' }}>By month</caption>
          <thead>
            <tr>
              <th>Month</th><th className="num">List revenue</th><th className="num">Discounts</th><th className="num">Returns</th>
              <th className="num">Fees</th><th className="num">Bad debt</th><th className="num">Exchange</th>
              <th className="num">Cash received</th><th className="num">Leaked</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((x) => (
              <tr key={x.month}>
                <td>{monthLabel(x.month)}</td>
                <td className="num">{m(x.list_revenue)}</td>
                <td className="num">{m(x.discounts)}</td>
                <td className="num">{m(x.returns)}</td>
                <td className="num">{m(x.fees)}</td>
                <td className="num">{m(x.bad_debt)}</td>
                <td className="num">{m(x.fx)}</td>
                <td className="num"><strong>{m(x.cash)}</strong></td>
                <td className="num">{pct(x.leak_pct)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        Fees are only the ones recorded (marketplace commission and matched payout fees). Invoice lines carry no discount field.
        Cash received is net of refunds and payout fees; the gap to expected cash is sales tax and customers who have not paid yet.
      </p>
    </section>
  );
}
