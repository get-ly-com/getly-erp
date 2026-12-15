import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer payment habit (6240): how long each customer really takes to pay (weighted by payment size) against their
// terms, six months of trend, who is slowing down, and the day each open invoice is expected to be paid.
// Owners, admins and accountants only. Rules only, no AI. Hides itself until 6240 is applied, when the person may not
// see it, or when there is nothing to show.

type Month = { month: string; avg_days: number | null; payments: number };
type Next = { id: string; number: string; due: string; amount: number; expected: string; basis: 'habit' | 'due date'; beyond_habit: boolean; days_after_due: number };
type Cust = {
  id: string; name: string; payments: number; avg_days_to_pay: number | null; terms: number | null; terms_source: string | null;
  gap: number | null; on_time_pct: number | null; recent_avg: number | null; prior_avg: number | null; change: number | null;
  trend: 'slowing' | 'faster' | 'steady' | null; habit_days: number | null; months: Month[]; open_invoices: number;
  owed: number; owed_late: number; next: Next[];
};
type Habit = {
  base: string;
  totals: { customers: number; with_history: number; slowing: number; faster: number; paying_late: number; open_invoices: number;
            open_amount: number; expected_in_days: number; expected_soon: number; expected_soon_count: number };
  customers: Cust[];
};

const SHOWN = 10;
const TREND: Record<string, { label: string; color: string }> = {
  slowing: { label: 'Slowing down', color: 'var(--bad)' },
  faster: { label: 'Getting faster', color: 'var(--good)' },
  steady: { label: 'Steady', color: 'var(--muted)' }
};

function Spark({ months }: { months: Month[] }) {
  const vals = months.map((m) => m.avg_days);
  const present = vals.filter((v): v is number => v !== null);
  if (present.length < 2) return <span className="muted small">not enough months</span>;
  const lo = Math.min(...present), hi = Math.max(...present), span = Math.max(hi - lo, 1);
  const w = 90, h = 24, step = w / (vals.length - 1);
  const pts = vals.map((v, i) => (v === null ? null : `${(i * step).toFixed(1)},${(h - 2 - ((v - lo) / span) * (h - 4)).toFixed(1)}`))
    .filter((p): p is string => p !== null);
  return (
    <svg width={w} height={h} role="img" aria-label={`Days to pay by month, ${present.map((v) => Math.round(v)).join(', ')}`}>
      <polyline points={pts.join(' ')} fill="none" stroke="currentColor" strokeWidth={1.5} />
    </svg>
  );
}

export default function CustomerPaymentHabit() {
  const [h, setH] = useState<Habit | null>(null);
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  useEffect(() => {
    rpc<Habit>('analytics', 'customer_payment_habit', { p_limit: 200 }).then(setH).catch(() => setH(null));
  }, []);
  if (!h || h.totals.customers === 0) return null;

  const t = h.totals;
  const rows = all ? h.customers : h.customers.slice(0, SHOWN);
  const days = (v: number | null) => (v === null || v === undefined ? '-' : `${Math.round(v)} days`);
  return (
    <section className="card" id="pay-habit" aria-labelledby="pay-habit-title">
      <h2 id="pay-habit-title" style={{ marginTop: 0 }}><NewTag />How customers really pay</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Average days from invoice to payment over the last 12 months, counting bigger payments for more, against each customer&apos;s terms.
        A trend needs 2 payments in each of the last two 3-month periods.
      </p>
      <p className="small">
        <b>{t.slowing}</b> slowing down · <b>{t.paying_late}</b> paying a week or more past their terms ·{' '}
        <b>{money(t.expected_soon, h.base)}</b> ({t.expected_soon_count} invoices) expected in the next {t.expected_in_days} days
        of {money(t.open_amount, h.base)} open.
      </p>
      <div className="table-wrap"><table>
        <thead><tr><th>Customer</th><th>Takes</th><th>Terms</th><th>6-month trend</th><th>Owes</th><th>Open invoices, expected</th></tr></thead>
        <tbody>{rows.map((c) => (
          <tr key={c.id}>
            <td><b>{c.name}</b><div className="small muted">{c.payments} payments</div></td>
            <td>{c.avg_days_to_pay === null
              ? <span className="muted small">Not enough payments yet</span>
              : <><b>{days(c.avg_days_to_pay)}</b>
                  {c.gap !== null && <div className="small" style={{ color: c.gap > 0 ? 'var(--bad)' : 'var(--good)' }}>
                    {c.gap > 0 ? `${Math.round(c.gap)} days slower` : c.gap < 0 ? `${Math.round(-c.gap)} days faster` : 'on terms'}</div>}
                  {c.on_time_pct !== null && <div className="small muted">{Math.round(c.on_time_pct)}% of money on time</div>}</>}</td>
            <td className="small">{c.terms === null ? '-' : `${c.terms} days`}<div className="muted">{c.terms_source}</div></td>
            <td className="small">{c.trend
              ? <><b style={{ color: TREND[c.trend].color }}>{TREND[c.trend].label}</b>
                  <div className="muted">{days(c.prior_avg)} to {days(c.recent_avg)}</div></>
              : <span className="muted">-</span>}
              <div><Spark months={c.months} /></div></td>
            <td>{c.owed > 0 ? <><b>{money(c.owed, h.base)}</b>{c.owed_late > 0 && <div className="small muted">{money(c.owed_late, h.base)} late</div>}</> : '-'}</td>
            <td className="small">{c.next.length === 0 ? '-' : (
              <>
                <button type="button" className="ghost small" onClick={() => setOpen(open === c.id ? null : c.id)}>
                  {c.next[0].number}: {formatDate(c.next[0].expected)}{c.open_invoices > 1 ? ` (+${c.open_invoices - 1})` : ''}
                </button>
                {open === c.id && <ul style={{ margin: '4px 0 0', paddingLeft: 16 }}>{c.next.map((n) => (
                  <li key={n.id}>{n.number}, {money(n.amount, h.base)}: due {formatDate(n.due)}, expected {formatDate(n.expected)}
                    {n.basis === 'due date' ? ' (no payment history, so the due date)'
                      : n.beyond_habit ? ' (later than their usual)' : n.days_after_due > 0 ? ` (${n.days_after_due} days after due)` : ''}</li>
                ))}</ul>}
              </>)}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {h.customers.length > SHOWN && (
        <button type="button" className="ghost small" onClick={() => setAll(!all)}>
          {all ? 'Show fewer' : `Show all ${h.customers.length}`}
        </button>
      )}
    </section>
  );
}
