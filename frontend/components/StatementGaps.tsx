import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Statement gaps (migration 7200): customers with overdue money who were not sent a statement or reminder since it fell due.
// Before 7200 is applied, or when nobody is missing a statement, nothing is drawn.

type Row = {
  customer_id: string; name: string; overdue: number; invoices: number; oldest_days: number;
  last_contact: string | null; last_channel: string | null; failed_attempts: number; reason: string;
  has_email: boolean; has_phone: boolean;
};
type Gaps = { currency: string; customers: number; amount: number; never: number; no_email: number; autochase_on: boolean; rows: Row[] };

export default function StatementGaps({ onPick }: { onPick?: (customerId: string) => void }) {
  const [g, setG] = useState<Gaps | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Gaps>('accounting', 'statement_gaps').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, []);

  if (!g || !g.customers) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);

  return (
    <section className="card stack" id="statement-gaps" aria-label="Statement gaps">
      <span className="muted">Statement gaps</span>
      <strong style={{ fontSize: 22 }}>
        {g.customers} overdue customer{g.customers === 1 ? '' : 's'} not sent a statement · {m(g.amount)}
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        Overdue 7+ days with no statement, reminder, call or message since it fell due (or in 30 days).
        {g.never ? ` ${g.never} never contacted.` : ''}
        {g.no_email ? ` ${g.no_email} have no email address.` : ''}
        {g.autochase_on ? '' : ' Auto-chase is off.'}
      </p>
      <table>
        <thead><tr><th>Customer</th><th>Overdue</th><th>Oldest</th><th>Why listed</th></tr></thead>
        <tbody>
          {g.rows.slice(0, 8).map((r) => (
            <tr key={r.customer_id}>
              <td>{onPick ? <button className="ghost" onClick={() => onPick(r.customer_id)}>{r.name}</button> : r.name}</td>
              <td>{m(r.overdue)}</td>
              <td>{r.oldest_days} days</td>
              <td>
                {r.reason}
                {r.failed_attempts ? ` · ${r.failed_attempts} send${r.failed_attempts === 1 ? '' : 's'} failed` : ''}
                {!r.has_email && !r.has_phone ? ' · no email or phone' : ''}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
