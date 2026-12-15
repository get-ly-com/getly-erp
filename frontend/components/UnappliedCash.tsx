import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Unapplied cash (migration 6620): customer payments received but not matched to any invoice, by age and customer.
// Owners, admins and accountants only; for anyone else, before 6620 is applied, or when nothing is waiting, nothing is drawn.

type Bucket = { label: string; amount: number; count: number };
type Customer = { id: string; name: string; total: number; payments: number; oldest_days: number; open_invoices: number };
type Result = {
  currency: string; total: number; count: number; customers_count: number; oldest_days: number | null; over_30: number; credit_notes: number;
  buckets: Bucket[]; customers: Customer[]; sentence: string;
  bank_waiting: { total: number; count: number; oldest_days: number | null };
};

export default function UnappliedCash({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'unapplied_cash').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || (r.count === 0 && r.bank_waiting.count === 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const max = Math.max(...r.buckets.map((b) => Number(b.amount)), 1);
  const old = r.over_30 > 0;

  return (
    <section className="card stack" id="unapplied-cash" aria-label="Unapplied cash">
      <span><NewTag /><span className="muted">Unapplied cash</span></span>
      <strong style={{ fontSize: 28, color: old ? 'var(--danger, #b42318)' : undefined }}>{m(r.total)}</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      {r.count > 0 && (
        <div className="stack" role="list" aria-label="Waiting by age in days">
          {r.buckets.map((b) => (
            <div key={b.label} role="listitem" style={{ display: 'grid', gridTemplateColumns: '64px 1fr 90px', gap: 8, alignItems: 'center' }}>
              <span className="muted">{b.label} days</span>
              <div style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
                <div style={{ width: `${(100 * Number(b.amount)) / max}%`, height: '100%',
                  background: b.label === '0-7' || b.label === '8-30' ? 'var(--ok, #067647)' : 'var(--warn, #b54708)' }} />
              </div>
              <span style={{ textAlign: 'right' }}>{m(b.amount)}</span>
            </div>
          ))}
        </div>
      )}
      {!!r.customers.length && (
        <ul className="muted" style={{ margin: 0, paddingLeft: 18 }}>
          {r.customers.slice(0, 5).map((c) => (
            <li key={c.id}>
              {c.name}: {m(c.total)}, oldest {c.oldest_days} days{c.open_invoices > 0 ? `, still owes ${m(c.open_invoices)} on invoices` : ''}
            </li>
          ))}
        </ul>
      )}
      {r.bank_waiting.count > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Also {r.bank_waiting.count} bank deposit{r.bank_waiting.count === 1 ? '' : 's'} ({m(r.bank_waiting.total)}) not matched to a customer yet.
        </p>
      )}
      <Link href="/dashboard/accounting/receive-payment?tab=credit">Match credit to invoices</Link>
    </section>
  );
}
