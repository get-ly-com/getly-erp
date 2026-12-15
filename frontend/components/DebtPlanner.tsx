import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money, shortDay } from '@/lib/treasury';

// Debt payoff planner (migration 5850): every loan and credit line with its payoff date and interest left, and what paying an
// extra amount each month on the costliest one first would save. Owners, admins and accountants only; for anyone else, or
// before 5850 is applied, nothing is drawn.

type Debt = {
  id: string; name: string; balance: number; rate: number | null; payment: number | null; payment_basis: string;
  priority?: number; payoff_date?: string | null; months_left?: number | null; interest_left?: number | null;
  plan_payoff_date?: string | null; plan_interest?: number | null; rate_assumed?: boolean;
};
type Plan = {
  extra_requested: number; extra_applied: number; capped: boolean; cash_checked: boolean; safe_extra: number | null; target: string;
  interest_saved: number | null; months_saved: number | null; debt_free_date: string | null;
};
type Result = {
  currency: string; source: 'treasury' | 'ledger' | 'none'; debts: Debt[]; unpriced: Debt[]; sentence: string; notes: string[];
  totals: { balance: number; monthly_payment: number; interest_left: number | null; months_left: number | null; debt_free_date: string | null };
  plan: Plan | null;
};

const EXTRA_DELAY_MS = 400;

export default function DebtPlanner({ tenant, sofr }: { tenant: string; sofr: number | null }) {
  const [r, setR] = useState<Result | null>(null);
  const [text, setText] = useState('');
  const [extra, setExtra] = useState(0);

  useEffect(() => {
    const parsed = Number(text.replace(/,/g, ''));
    const t = setTimeout(() => setExtra(Number.isFinite(parsed) && parsed > 0 ? parsed : 0), EXTRA_DELAY_MS);
    return () => clearTimeout(t);
  }, [text]);

  useEffect(() => {
    let live = true;
    rpc<Result>('analytics', 'debt_plan', { p_extra: extra, p_sofr: sofr }).then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant, extra, sofr]);

  if (!r || r.source === 'none') return null;
  const m = (v: number | null | undefined) => money(Number(v) || 0, r.currency);
  const p = r.plan;
  const rows = [...r.debts, ...r.unpriced];

  return (
    <section className="card stack" id="debt-plan" aria-label="Debt payoff planner">
      <span><NewTag /><span className="muted">Debt payoff planner</span></span>
      <p style={{ margin: 0 }}><strong>{r.sentence}</strong></p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Debt</th><th className="num">Owed</th><th className="num">Rate</th><th className="num">Payment a month</th><th>Paid off</th><th className="num">Interest left</th>{p && p.extra_applied > 0 && <th>With extra</th>}</tr></thead>
          <tbody>
            {rows.map((d) => (
              <tr key={d.id}>
                <td>{d.priority === 1 && p ? <strong>{d.name} (first)</strong> : d.name}</td>
                <td className="num">{m(d.balance)}</td>
                <td className="num">{d.rate == null ? 'No rate' : `${Number(d.rate).toFixed(2)}%`}</td>
                <td className="num">{d.payment == null ? '-' : m(d.payment)}{d.payment_basis === 'assumed' ? ' *' : ''}</td>
                <td>{d.payoff_date ? shortDay(d.payoff_date) + ' ' + new Date(d.payoff_date).getUTCFullYear() : '-'}</td>
                <td className="num">{d.interest_left == null ? '-' : m(d.interest_left)}</td>
                {p && p.extra_applied > 0 && <td>{d.plan_payoff_date ? shortDay(d.plan_payoff_date) + ' ' + new Date(d.plan_payoff_date).getUTCFullYear() : '-'}</td>}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {r.debts.length > 0 && (
        <>
          <label className="stack" style={{ maxWidth: 320 }}>
            <span>Extra to pay each month</span>
            <input type="number" min={0} step="any" inputMode="decimal" value={text} placeholder="0" onChange={(e) => setText(e.target.value)} />
          </label>
          {p && p.cash_checked && p.safe_extra != null && (
            <p className="muted" style={{ margin: 0 }}>
              Safe to add from the cash forecast: {m(p.safe_extra)} a month.
              {p.capped ? ` Your ${m(p.extra_requested)} was lowered to ${m(p.extra_applied)} so cash stays above your minimum.` : ''}
            </p>
          )}
          {p && p.interest_saved != null && (
            <p style={{ margin: 0 }}>
              Interest saved {m(p.interest_saved)}
              {p.months_saved != null ? ` · ${p.months_saved} ${p.months_saved === 1 ? 'month' : 'months'} sooner` : ''}
              {p.debt_free_date ? ` · debt free ${shortDay(p.debt_free_date)} ${new Date(p.debt_free_date).getUTCFullYear()}` : ''}
            </p>
          )}
        </>
      )}
      {r.notes.map((n) => <p key={n} className="muted" style={{ margin: 0 }}>{n}</p>)}
      {rows.some((d) => d.payment_basis === 'assumed') && <p className="muted" style={{ margin: 0 }}>* Assumed payment: interest plus 1% of the balance.</p>}
    </section>
  );
}
