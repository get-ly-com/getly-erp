import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Customer overpayments (migration 7030): credit on account that is larger than everything the customer still owes,
// so it has to be paid back. By age. Owners, admins and accountants only; for anyone else, or before 7030 is applied,
// nothing is drawn.

type Row = {
  id: string; name: string; owed_back: number; credit: number; open_due: number; days: number; bucket: string;
  last_invoice: string | null; quiet: boolean;
};
type Overpayments = {
  currency: string; total: number; count: number; oldest_days: number | null; over_60: number; quiet_count: number;
  quiet_total: number; buckets: { label: string; amount: number; count: number }[]; customers: Row[]; sentence: string;
};

export default function CustomerOverpayments({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Overpayments | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Overpayments>('analytics', 'customer_overpayments').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const late = Number(d.over_60) > 0;

  return (
    <section className="card stack" id="overpayments" aria-label="Customer overpayments">
      <span className="muted">Money owed back to customers</span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{m(d.total)}</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        By age: {d.buckets.filter((b) => b.count > 0).map((b) => `${b.label} days ${m(b.amount)} (${b.count})`).join(' · ')}
      </p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {d.customers.map((c) => (
          <li key={c.id}>
            <strong>{c.name}</strong> {m(c.owed_back)} for {c.days} days
            <span className="muted">
              {' '}(credit {m(c.credit)}{Number(c.open_due) > 0 ? `, still owes ${m(c.open_due)}` : ''}
              {c.quiet ? ', nothing invoiced in 90 days: refund it' : ''})
            </span>
          </li>
        ))}
      </ul>
    </section>
  );
}
