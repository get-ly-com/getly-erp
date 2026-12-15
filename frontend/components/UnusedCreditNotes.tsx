import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Unused credit notes (migration 7260): credit notes on account and store credit given to customers that were never set
// against an invoice or paid back, by age and customer. Owners, admins and accountants only; for anyone else, before 7260
// is applied, or when nothing is unused, nothing is drawn.

type Bucket = { label: string; amount: number; count: number };
type Customer = { id: string; name: string; total: number; credits: number; oldest_days: number; open_invoices: number };
type Item = { source: 'credit_note' | 'store_credit'; ref: string; customer: string; left: number; age: number; stale: boolean; usable_now: boolean };
type Result = {
  currency: string; total: number; count: number; stale: number; stale_count: number; stale_days: number;
  usable_now: number; usable_count: number; buckets: Bucket[]; customers: Customer[]; items: Item[]; sentence: string;
};

export default function UnusedCreditNotes({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'unused_credit_notes').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || r.count === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const max = Math.max(...r.buckets.map((b) => Number(b.amount)), 1);
  const old = r.stale_count > 0;

  return (
    <section className="card stack" id="unused-credit-notes" aria-label="Unused credit notes">
      <span className="muted">Unused credit notes</span>
      <strong style={{ fontSize: 28, color: old ? 'var(--danger, #b42318)' : undefined }}>{m(r.total)}</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(5, 1fr)', gap: 8, alignItems: 'end' }} aria-label="By age in days">
        {r.buckets.map((b) => (
          <div key={b.label} style={{ textAlign: 'center' }}>
            <div style={{ height: 48, display: 'flex', alignItems: 'flex-end', justifyContent: 'center' }}>
              <div style={{ width: '70%', height: `${Math.max(4, (Number(b.amount) / max) * 48)}px`, borderRadius: 4,
                background: b.count > 0 ? 'var(--accent, #2563eb)' : 'var(--border, #e5e7eb)' }} />
            </div>
            <small className="muted">{b.label} days</small>
            <div><small>{b.count > 0 ? m(b.amount) : '-'}</small></div>
          </div>
        ))}
      </div>

      {r.customers.length > 0 && (
        <div>
          <span className="muted">By customer</span>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {r.customers.slice(0, 5).map((c) => (
              <li key={c.id}>
                <strong>{c.name}</strong>: {m(c.total)} in {c.credits} credit{c.credits === 1 ? '' : 's'}, oldest {c.oldest_days} days
                {c.open_invoices > 0 ? ` · owes ${m(c.open_invoices)} on open invoices, so it can be set against them` : ''}
              </li>
            ))}
          </ul>
        </div>
      )}

      {r.items.length > 0 && (
        <div>
          <span className="muted">Oldest first</span>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {r.items.slice(0, 5).map((i) => (
              <li key={`${i.source}-${i.ref}`} style={{ color: i.stale ? 'var(--danger, #b42318)' : undefined }}>
                {i.source === 'store_credit' ? 'Store credit' : 'Credit note'} {i.ref} for {i.customer}: {m(i.left)} unused for {i.age} days
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}
