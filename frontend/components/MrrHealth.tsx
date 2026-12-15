import NewTag from '@/components/NewTag';
// Recurring revenue health (migration 5970): MRR by month with new, expansion, contraction and churn, failed payments,
// net revenue retention and the biggest recent cancellations. Built from the subscription ledger (billing.events).
// Owners, admins and accountants only. Hides itself for anyone else, for a company with no subscriptions,
// and until 5970 is applied.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';

type Month = {
  month: string; opening: number; new: number; expansion: number; reactivation: number; contraction: number; churn: number; closing: number;
  new_count: number; churned_count: number; failed_payments: number; recovered: number;
  nrr_pct: number | null; grr_pct: number | null; in_progress: boolean;
};
type Health = {
  has_subscriptions: boolean; currency?: string; mrr?: number; arr?: number; mrr_change_pct?: number | null; sentence?: string;
  months?: Month[];
  failed?: { past_due_subscriptions: number; past_due_mrr: number; overdue_invoices: number; overdue_balance: number };
  top_churned?: { subscription_id: string; number: string; customer_name: string | null; lost_mrr: number; date: string; reason_label: string | null }[];
};

const monthLabel = (key: string) => {
  const [year, month] = key.split('-').map(Number);
  return new Date(year, month - 1, 1).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });
};

export default function MrrHealth() {
  const [d, setD] = useState<Health | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Health>('analytics', 'mrr_health')
      .then((res) => { if (live) setD(res); })
      .catch(() => { if (live) setD(null); });
    return () => { live = false; };
  }, []);

  if (!d || !d.has_subscriptions || !d.months || !d.failed) return null;
  const cur = d.currency || 'USD';
  const m = (n: number) => money(Number(n) || 0, cur);
  const done = d.months.filter((row) => !row.in_progress);
  const last = done[done.length - 1];
  const f = d.failed;
  const change = d.mrr_change_pct;

  return (
    <section className="card" id="mrr-health" aria-labelledby="mrr-health-title" style={{ display: 'grid', gap: 12 }}>
      <div className={s.panelHead}>
        <h2 id="mrr-health-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}><NewTag />Recurring revenue health</h2>
        <span className="muted small">Month by month, from every subscription change, including subscribe and save</span>
      </div>
      <p style={{ margin: 0 }}>{d.sentence}</p>

      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 24 }}>
        <div><span className="muted small">MRR now</span><br /><strong style={{ fontSize: 24 }}>{m(d.mrr ?? 0)}</strong>
          {change != null && <span className="muted small"> {change > 0 ? '+' : ''}{change}% vs last month</span>}</div>
        <div><span className="muted small">Net revenue retention, {last ? monthLabel(last.month) : 'last month'}</span><br />
          <strong style={{ fontSize: 24 }}>{last?.nrr_pct != null ? `${last.nrr_pct}%` : 'n/a'}</strong></div>
        <div><span className="muted small">Failed payments</span><br />
          <strong style={{ fontSize: 24, color: f.past_due_subscriptions > 0 ? 'var(--danger, #b42318)' : undefined }}>{f.past_due_subscriptions}</strong>
          <span className="muted small"> past due ({m(f.past_due_mrr)} a month)</span></div>
        <div><span className="muted small">Overdue subscription invoices</span><br />
          <strong style={{ fontSize: 24 }}>{f.overdue_invoices}</strong>
          <span className="muted small"> owing {m(f.overdue_balance)}</span></div>
      </div>

      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Month</th><th className="num">New</th><th className="num">Expansion</th><th className="num">Contraction</th>
              <th className="num">Churned</th><th className="num">MRR at end</th><th className="num">Net retention</th><th className="num">Failed</th>
            </tr>
          </thead>
          <tbody>
            {d.months.map((row) => (
              <tr key={row.month}>
                <td>{monthLabel(row.month)}{row.in_progress ? ' (so far)' : ''}</td>
                <td className="num">{m(row.new)}</td>
                <td className="num">{m(Number(row.expansion) + Number(row.reactivation))}</td>
                <td className="num">{m(row.contraction)}</td>
                <td className="num">{m(row.churn)}</td>
                <td className="num">{m(row.closing)}</td>
                <td className="num">{row.nrr_pct != null ? `${row.nrr_pct}%` : 'n/a'}</td>
                <td className="num">{row.failed_payments}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        Net retention is the revenue you still have from last month’s paying subscriptions, new ones left out. Amounts are in {cur}.
      </p>

      {!!d.top_churned?.length && (
        <>
          <h3 style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Biggest cancellations, last 90 days</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Customer</th><th>Date</th><th>Reason</th><th className="num">MRR lost</th></tr></thead>
              <tbody>
                {d.top_churned.map((row) => (
                  <tr key={row.subscription_id}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/subscriptions/${row.subscription_id}`}>{row.customer_name || row.number}</Link>
                        <span className={s.sub}>{row.number}</span>
                      </div>
                    </td>
                    <td>{formatDate(row.date)}</td>
                    <td>{row.reason_label || 'No reason given'}</td>
                    <td className="num">{m(row.lost_mrr)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </section>
  );
}
