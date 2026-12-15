import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Customer deposit tracker (migration 6020): money customers paid before it was earned, where it sits, how old it is,
// which deposits are stale, and whether the deposit accounts in the books agree. Owners, admins and accountants only;
// for anyone else, or before 6020 is applied, nothing is drawn.

type Source = { source: string; label: string; count: number; amount: number; stale: number; in_ledger: boolean };
type Stale = { source: string; party: string; ref: string | null; amount: number; since: string | null; age_days: number; overdue_days: number; action: string };
type Tracker = {
  currency: string; sentence: string; total_held: number; deposits: number; stale_days: number; closed_days: number;
  unapplied: number; applicable_now: number; stale_amount: number; stale_count: number;
  sources: Source[]; age_buckets: { label: string; amount: number; count: number }[];
  customers: { name: string; amount: number; items: number; oldest_days: number; stale: number }[];
  stale: Stale[];
  reconciliation: { status: string; sentence: string; ledger_balance: number; tracked_in_ledger: number; difference: number;
    accounts: { code: string; name: string; balance: number }[] };
};

export default function DepositTracker({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Tracker | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Tracker>('analytics', 'deposit_tracker').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || (d.deposits === 0 && d.reconciliation.status === 'none')) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const off = ['ledger_higher', 'deposits_higher', 'no_account'].includes(d.reconciliation.status);

  return (
    <section className="card stack" id="deposits" aria-label="Customer deposits held">
      <span><NewTag /><span className="muted">Customer deposits held</span></span>
      <strong style={{ fontSize: 28 }}>{m(d.total_held)}</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {d.unapplied > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {m(d.unapplied)} is not applied to any invoice{d.applicable_now > 0 ? `, and ${m(d.applicable_now)} of it could be applied to what those customers already owe` : ''}.
        </p>
      )}
      {!!d.sources.length && (
        <ul className="muted" style={{ margin: 0, paddingLeft: 18 }}>
          {d.sources.map((s) => (
            <li key={s.source}>
              {s.label}: {m(s.amount)} ({s.count}){s.stale > 0 ? `, ${m(s.stale)} stale` : ''}{s.in_ledger ? '' : ' (not in a deposit account)'}
            </li>
          ))}
        </ul>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Age: {d.age_buckets.filter((b) => b.count > 0).map((b) => `${b.label} ${m(b.amount)}`).join(' · ') || 'none'}
      </p>
      {!!d.stale.length && (
        <div className="stack">
          <strong>Apply or refund ({d.stale_count})</strong>
          <span className="muted" style={{ margin: 0 }}>
            Unapplied money and proforma advances after {d.stale_days} days; deposits for a cancelled booking, discharged stay, ended lease or cancelled proforma after {d.closed_days} days.
          </span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.stale.slice(0, 6).map((s, i) => (
              <li key={`${s.source}-${s.party}-${s.ref ?? ''}-${i}`}>
                <strong>{s.party}</strong> {m(s.amount)}{s.ref ? ` (${s.ref})` : ''}, held {s.age_days} days, {s.overdue_days} days past due. <span className="muted">{s.action}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!d.customers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Most held: {d.customers.slice(0, 4).map((c) => `${c.name} ${m(c.amount)}`).join(', ')}
        </p>
      )}
      <p className="muted" style={{ margin: 0, color: off ? 'var(--warn, #b54708)' : undefined }}>
        Books: {m(d.reconciliation.ledger_balance)} in {d.reconciliation.accounts.map((a) => a.name).join(' and ') || 'no deposit account'}
        {' '}vs {m(d.reconciliation.tracked_in_ledger)} tracked. {d.reconciliation.sentence}
      </p>
    </section>
  );
}
