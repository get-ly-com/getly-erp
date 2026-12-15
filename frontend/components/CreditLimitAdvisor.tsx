import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

// Credit limit advisor (6310): a suggested credit limit per customer from monthly sales, how long they really take
// to pay and how well they have paid, and who is over their limit right now (open invoices plus open orders).
// One tap writes the suggested limit into the customer's existing credit limit. Rules only, no AI.
// Owners, admins and accountants only; hides until 6310 is applied or when the person may not see it.

type Status = 'over' | 'unset' | 'tight' | 'loose' | 'ok' | 'new';
type Cust = {
  id: string; name: string; current_limit: number | null; invoices_owed: number; orders_open: number; exposure: number;
  over_by: number | null; oldest_overdue_days: number; sales_12m: number; monthly_volume: number; biggest_invoice: number;
  days_to_pay: number | null; on_time_pct: number | null; payments: number | null; cover: number | null; safety: number | null;
  suggested_limit: number | null; status: Status; change: boolean;
};
type Advisor = {
  base: string;
  totals: { customers: number; over_limit: number; over_by: number; unset: number; tight: number; loose: number; new: number };
  customers: Cust[];
};

const STATUS_LABEL: Record<Status, string> = {
  over: 'Over limit', unset: 'No limit set', tight: 'Limit too tight', loose: 'Limit too loose', ok: 'About right', new: 'Not enough history'
};
const SHOWN = 10;

export default function CreditLimitAdvisor({ onApplied }: { onApplied?: () => void }) {
  const [a, setA] = useState<Advisor | null>(null);
  const [all, setAll] = useState(false);
  const { run, busy } = useSubmit();
  const load = useCallback(() => { rpc<Advisor>('analytics', 'credit_limit_advisor').then(setA).catch(() => setA(null)); }, []);
  useEffect(load, [load]);
  if (!a || a.totals.customers === 0) return null;

  const cur = (v: number | null) => (v === null || v === undefined ? '-' : money(v, a.base));
  const rows = all ? a.customers : a.customers.slice(0, SHOWN);
  const apply = (c: Cust) => run(async () => {
    try {
      const r = await rpc<{ applied: boolean; reason?: string }>('analytics', 'credit_limit_apply', { p_customer: c.id });
      if (r.applied) { toast.success(`Credit limit updated for ${c.name}`); load(); onApplied?.(); }
      else toast.error(r.reason === 'no change needed' ? 'Already at the suggested limit' : 'Nothing was changed');
    } catch (e: any) { toast.error(e?.message || 'Could not apply'); }
  });

  return (
    <section className="card" id="credit-limit" aria-labelledby="credit-limit-title">
      <h2 id="credit-limit-title" style={{ marginTop: 0 }}><NewTag />Suggested credit limits</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Sized from each customer&apos;s monthly sales and how long they really take to pay. Customers need at least 3 payments in
        the last 12 months before a limit is suggested. Applying changes the credit limit only.
      </p>
      <p className="small">
        <b className={a.totals.over_limit > 0 ? 'text-danger' : ''}>{a.totals.over_limit}</b> over their limit
        {a.totals.over_limit > 0 && <> (by {cur(a.totals.over_by)} in total)</>} ·{' '}
        <b>{a.totals.unset}</b> with no limit · <b>{a.totals.tight}</b> too tight · <b>{a.totals.loose}</b> too loose
      </p>
      <div className="table-wrap"><table>
        <thead><tr>
          <th>Customer</th><th className="num">Sales / month</th><th className="num">Pays in (days)</th>
          <th className="num">Owes now</th><th className="num">Limit now</th><th>Suggested</th><th />
        </tr></thead>
        <tbody>{rows.map((c) => (
          <tr key={c.id}>
            <td>
              <b>{c.name}</b>
              <div className="muted small">{c.payments ? `${c.payments} payments · ${c.on_time_pct}% on time` : 'Fewer than 3 payments, no suggestion yet'}</div>
            </td>
            <td className="num">{cur(c.monthly_volume)}</td>
            <td className="num">{c.days_to_pay ?? '-'}</td>
            <td className="num">
              {cur(c.exposure)}
              {c.orders_open > 0 && <div className="muted small">incl. {cur(c.orders_open)} open orders</div>}
              {c.over_by !== null && <div className="small text-danger">over limit by {cur(c.over_by)}</div>}
              {c.oldest_overdue_days > 60 && <div className="muted small">oldest {c.oldest_overdue_days} days overdue</div>}
            </td>
            <td className="num">{c.current_limit ? cur(c.current_limit) : <span className="muted">none set</span>}</td>
            <td>
              {c.suggested_limit === null ? <span className="muted">-</span> : (
                <span title={`Cover ${cur(c.cover)} (sales per day x days to pay) x ${c.safety} for how well they pay, never under 1.2 x their biggest invoice`}>
                  <span className={`badge ${c.status === 'over' ? 'failed' : c.status === 'ok' ? '' : 'pending'}`}>{STATUS_LABEL[c.status]}</span>
                  <div className="small">{cur(c.suggested_limit)}{c.change ? <b> (change)</b> : ' (same)'}</div>
                </span>
              )}
              {c.suggested_limit === null && c.status === 'over' && <span className="badge failed">{STATUS_LABEL.over}</span>}
            </td>
            <td>{c.change && (
              <button type="button" className="btn" disabled={busy} onClick={() => apply(c)}>Apply</button>
            )}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {a.customers.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${a.customers.length}`}</button></p>
      )}
      <p className="muted small">
        Habit cover: limit = sales per day (last 12 months) x real days to pay x 1.5 if 80%+ of their money arrived on time, 1.25 if 50-79%,
        1.0 below that, 0.75 if an invoice is over 60 days overdue; never under 1.2 x their biggest invoice. Owes now counts open invoices
        and open orders not yet invoiced. The terms advisor suggests payment terms; this one is the limit alone.
      </p>
    </section>
  );
}
