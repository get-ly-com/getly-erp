import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Missed recurring invoices (migration 6810): customers billed most months, or on a monthly subscription whose run has
// passed, who have not been invoiced yet this month, with the amount to expect. Owners, admins and accountants only.
// For anyone else, before 6810 is applied, or when nothing is missed, nothing is drawn.

type Customer = {
  customer_id: string; customer: string; source: 'habit' | 'subscription'; months_billed: number | null;
  usual_day: number; days_late: number; expected_amount: number; last_invoice_date: string | null;
  has_draft: boolean; has_template: boolean;
};
type Missed = { currency: string; count: number; expected_total: number; sentence: string; customers: Customer[] };

const SHOWN = 6;

function detail(c: Customer): string {
  const late = `${c.days_late} day${c.days_late === 1 ? '' : 's'} past`;
  const base = c.source === 'subscription'
    ? `subscription was due on day ${c.usual_day} (${late})`
    : `usually invoiced around day ${c.usual_day} (${late}), billed ${c.months_billed} of the last 4 months`;
  const notes = [c.has_draft ? 'draft not sent' : '', c.has_template ? 'check its recurring template' : ''].filter(Boolean);
  return ` · ${base}${notes.length ? ` · ${notes.join(', ')}` : ''}`;
}

export default function MissedRecurringInvoices({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Missed | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    if (!tenant) return undefined;
    rpc<Missed>('analytics', 'rm6810_missed_recurring').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const rest = d.customers.length - SHOWN;

  return (
    <section className="card stack" id="missed-recurring" aria-label="Missed recurring invoices">
      <span className="muted">Missed recurring invoices</span>
      <strong style={{ fontSize: 22 }}>{d.count} customer{d.count === 1 ? '' : 's'} not invoiced yet, about {m(d.expected_total)}</strong>
      <p className="muted" style={{ margin: 0 }}>{d.sentence} Raise them now so the money is billed and collected on time.</p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {d.customers.slice(0, SHOWN).map((c) => (
          <li key={c.customer_id}>
            <b>{c.customer}</b> about {m(c.expected_amount)}
            <span className="muted">{detail(c)}</span>
          </li>
        ))}
      </ul>
      {rest > 0 && <span className="muted">and {rest} more</span>}
    </section>
  );
}
