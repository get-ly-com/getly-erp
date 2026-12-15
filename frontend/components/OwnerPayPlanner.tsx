import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Owner pay planner (migration 5790): how much the owner can safely take out this month, worked out as the lowest point of
// the 13-week cash forecast minus a safety buffer, the tax owed and declared dividends. Owner only: for anyone else,
// or before 5790 is applied, the request fails and nothing is drawn.

type Plan = {
  currency: string; status: 'ok' | 'nothing' | 'no_forecast'; sentence: string; safe_now: number;
  lowest: { amount: number | null; week: number | null; start: string | null };
  buffer: { amount: number; basis: 'fixed_costs' | 'min_cash' | 'none'; fixed_monthly: number };
  tax_owed: number; dividends_payable: number; drawn_this_month: number; drawn_12_months: number; avg_per_month: number;
  history: { month: string; amount: number }[]; recent: { on: string; account: string; memo: string; amount: number }[];
  notes: string[];
};

const monthName = (d: string) => new Date(d + 'T00:00:00').toLocaleString('en', { month: 'short' });

export default function OwnerPayPlanner() {
  const [plan, setPlan] = useState<Plan | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Plan>('analytics', 'owner_pay_plan').then((d) => live && setPlan(d)).catch(() => live && setPlan(null));
    return () => { live = false; };
  }, []);
  if (!plan) return null;

  const m = (v: number) => money(Number(v) || 0, plan.currency);
  const peak = Math.max(1, ...plan.history.map((h) => Number(h.amount) || 0));
  const bad = plan.status !== 'ok';
  const bufferLabel = plan.buffer.basis === 'min_cash' ? 'Minimum cash (Finance)' : 'Safety buffer (1 month of fixed costs)';

  return (
    <div id="owner-pay">
      <Card title={<><NewTag />Owner pay planner</>} aside={<span className="muted small">Only you can see this</span>}>
        <div className="stack">
          <div>
            <span className="muted small">Safe to take out this month</span>
            <div><strong style={{ fontSize: 28, color: bad ? 'var(--danger, #b42318)' : undefined }}>{plan.status === 'no_forecast' ? 'Not known yet' : m(plan.safe_now)}</strong></div>
          </div>
          <p style={{ margin: 0 }}>{plan.sentence}</p>
          {plan.status !== 'no_forecast' && (
            <table className="table small" aria-label="How the safe amount is worked out">
              <tbody>
                <tr><td>Lowest cash in the next 13 weeks{plan.lowest.start ? ` (week of ${plan.lowest.start})` : ''}</td><td className="num">{m(plan.lowest.amount ?? 0)}</td></tr>
                <tr><td>{bufferLabel}</td><td className="num">- {m(plan.buffer.amount)}</td></tr>
                <tr><td>Tax owed</td><td className="num">- {m(plan.tax_owed)}</td></tr>
                <tr><td>Dividends declared, not paid</td><td className="num">- {m(plan.dividends_payable)}</td></tr>
                <tr><td><strong>Safe to take</strong></td><td className="num"><strong>{m(plan.safe_now)}</strong></td></tr>
              </tbody>
            </table>
          )}
          <p className="muted small" style={{ margin: 0 }}>
            Taken out this month {m(plan.drawn_this_month)} · last 12 months {m(plan.drawn_12_months)} (about {m(plan.avg_per_month)} a month)
          </p>
          {plan.drawn_12_months > 0 && (
            <div aria-label="Owner pay by month" style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 56 }}>
              {plan.history.map((h) => (
                <div key={h.month} title={`${monthName(h.month)}: ${m(h.amount)}`} style={{ flex: 1, textAlign: 'center' }}>
                  <div style={{ height: Math.max(2, Math.round(40 * (Number(h.amount) || 0) / peak)), background: 'var(--accent, #2e5bff)', borderRadius: 2 }} />
                  <span className="muted" style={{ fontSize: 10 }}>{monthName(h.month)}</span>
                </div>
              ))}
            </div>
          )}
          {!!plan.recent.length && (
            <p className="muted small" style={{ margin: 0 }}>
              Latest: {plan.recent.slice(0, 3).map((r) => `${r.on} ${r.account} ${m(r.amount)}`).join(' · ')}
            </p>
          )}
          {plan.notes.slice(0, 2).map((n) => <p key={n} className="muted small" style={{ margin: 0 }}>{n}</p>)}
        </div>
      </Card>
    </div>
  );
}
