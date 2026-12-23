import Link from 'next/link';
import { ReactNode, useEffect, useState } from 'react';
import CommissionOutlook from '@/components/CommissionOutlook';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';
import s from '@/styles/sales-targets.module.css';

// How to hit this month's sales target (migration 8900): the gap, and the real invoices and deals that close it.
// As a card on Today it shows only to someone who has a target this month. In the team report a manager opens anyone's.

type Invoice = { id: string; number: string; customer: string | null; // null when this person may not see invoices
  amount: number; due_date?: string | null; late?: boolean };
type Deal = { id: string; title: string; amount: number; stage: string; chance: number; expected_close: string | null };
// With no target the database sends only target: null, and nothing else is read
type Plan = {
  target: number | null; currency: string; days_left: number; paid: number; forecast: number; gap: number; pct: number; can_open_invoices: boolean;
  collect: Invoice[]; collect_total: number; send: Invoice[]; send_total: number; close: Deal[]; close_total: number;
  missing: number; pct_if_done: number;
};

export default function TargetPlan({ user, card }: { user?: string; card?: boolean }) {
  const [plan, setPlan] = useState<Plan | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    let live = true;
    setPlan(null);
    setError('');
    rpc<Plan>('crm', 'target_plan', user ? { p_user: user } : {})
      .then((data) => live && setPlan(data)).catch((err) => live && setError(err.message));
    return () => { live = false; };
  }, [user]);

  if (card && (error || !plan || plan.target === null)) return null;
  if (error) return <ErrorNotice message={error} />;
  if (!plan) return <Skeleton height={120} />;
  if (plan.target === null) return <p className="muted">No target is set for this month.</p>;

  const m = (value: number) => money(value, plan.currency);
  const invoiceName = (row: Invoice) => {
    const text = row.customer ? `${row.number}, ${row.customer}` : row.number;
    return plan.can_open_invoices ? <Link href={`/dashboard/accounting/invoice/${row.id}`}>{text}</Link> : text;
  };
  const days = plural(plan.days_left, 'day');
  const headline = plan.gap > 0 ? `${m(plan.gap)} short with ${days} left` : plan.forecast > 0
    ? `Target reached. ${m(plan.forecast)} still to collect` : 'Target reached and paid';
  const hasSteps = plan.collect.length > 0 || plan.send.length > 0 || plan.close.length > 0 || plan.missing > 0;

  const body = (
    <>
      <p className="muted" style={{ margin: '4px 0 12px' }}>
        {m(plan.paid)} paid and {m(plan.forecast)} still owed, of a {m(plan.target)} target ({Math.floor(plan.pct)}%). Before tax.
      </p>
      {hasSteps && (
        <ul className={s.steps}>
          {plan.close.length > 0 && (
            <Step title={`Close ${plural(plan.close.length, 'deal')}`} total={m(plan.close_total)}>
              {plan.close.map((row) => (
                <li key={row.id}>
                  <span><Link href={`/dashboard/crm/deal/${row.id}`}>{row.title}</Link> <span className="muted">{row.stage}, {row.chance}% chance</span></span>
                  <span className={s.money}>{m(row.amount)}</span>
                </li>
              ))}
            </Step>
          )}
          {plan.send.length > 0 && (
            <Step title="Send draft invoices" total={m(plan.send_total)}>
              {plan.send.map((row) => <li key={row.id}><span>{invoiceName(row)}</span><span className={s.money}>{m(row.amount)}</span></li>)}
            </Step>
          )}
          {plan.missing > 0 && (
            <Step title="Find new sales" total={m(plan.missing)}>
              <li><span className="muted">Your open deals and drafts do not cover this part.</span><Link href="/dashboard/crm/leads">Open leads</Link></li>
            </Step>
          )}
          {plan.collect.length > 0 && (
            <Step title="Collect what is owed" total={m(plan.collect_total)}>
              {plan.collect.map((row) => (
                <li key={row.id}>
                  <span>{invoiceName(row)}{row.due_date && <span className="muted"> {row.late ? 'was due' : 'due'} {formatDate(row.due_date)}</span>}</span>
                  <span className={s.money}>{m(row.amount)}</span>
                </li>
              ))}
            </Step>
          )}
        </ul>
      )}
      {plan.gap > 0 && plan.close.length + plan.send.length > 0 && (
        <p style={{ margin: '12px 0 0' }}><b>Close these deals and send these drafts, and the month ends at {Math.floor(plan.pct_if_done)}% of target.</b></p>
      )}
      <CommissionOutlook user={user} />
    </>
  );

  if (!card) return <div><h3 style={{ margin: 0 }}>{headline}</h3>{body}</div>;
  return (
    <section className="card" aria-labelledby="my-target-title" style={{ marginBottom: 16 }}>
      <div className="section-head">
        <h2 id="my-target-title" style={{ margin: 0 }}>Your sales target: {headline.charAt(0).toLowerCase() + headline.slice(1)}</h2>
        <Link href="/dashboard/crm/sales-targets" className="button small">See the year</Link>
      </div>
      {body}
    </section>
  );
}

function Step({ title, total, children }: { title: string; total: string; children: ReactNode }) {
  return (
    <li>
      <div className={s.stepHead}><span>{title}</span><span className={s.money}>{total}</span></div>
      <ul className={s.items}>{children}</ul>
    </li>
  );
}
