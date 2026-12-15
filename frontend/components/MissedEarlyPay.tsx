import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

// Missed early-pay discounts (migration 7000): supplier discounts that were on offer in the last 12 months but the bill
// was paid after the window closed, and the money that cost. Owners, admins and accountants only; for anyone else, or
// before 7000 is applied, nothing is drawn.

type Supplier = { vendor_id: string; vendor: string; missed: number; taken: number; lost: number; discount_pct: number };
type Bill = { bill_id: string; bill_number: string; vendor: string; window_end: string; paid_on: string | null;
  discount_pct: number; lost: number; yearly_pct: number | null; days_late: number };
type Missed = {
  currency: string; missed_count: number; missed_amount: number; missed_90d: number;
  taken_count: number; taken_amount: number; open_count: number; open_amount: number;
  suppliers: Supplier[]; bills: Bill[];
};

export default function MissedEarlyPay() {
  const [d, setD] = useState<Missed | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Missed>('analytics', 'missed_early_pay').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || (d.missed_count === 0 && d.taken_count === 0)) return null;
  const m = (v: number) => money(Number(v) || 0, d.currency);
  const total = d.missed_count + d.taken_count;

  return (
    <section className="card stack" id="missed" aria-label="Missed early-pay discounts">
      <span className="muted">Missed early-pay discounts (last 12 months)</span>
      <strong style={{ fontSize: 28, color: d.missed_amount > 0 ? 'var(--danger, #b42318)' : undefined }}>{m(d.missed_amount)}</strong>
      <p style={{ margin: 0 }}>
        {d.missed_count} of {total} bills with a supplier discount were paid after the discount window
        {d.taken_count > 0 ? `; ${d.taken_count} were paid in time and saved ${m(d.taken_amount)}` : ''}.
        {d.missed_90d > 0 ? ` ${m(d.missed_90d)} of it in the last 90 days.` : ''}
      </p>
      {d.open_count > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {d.open_count} open bills can still get {m(d.open_amount)} if paid inside their window (listed below).
        </p>
      )}
      {!!d.suppliers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Most lost: {d.suppliers.slice(0, 3).map((s) => `${s.vendor} ${m(s.lost)} (${s.missed} bills)`).join(', ')}
        </p>
      )}
      {!!d.bills.length && (
        <ul className="muted" style={{ margin: 0, paddingLeft: 18 }}>
          {d.bills.slice(0, 5).map((b) => (
            <li key={b.bill_id}>
              {b.bill_number} from {b.vendor}: {b.discount_pct}% ({m(b.lost)}) lost, {b.paid_on ? `paid ${b.days_late} days after the window` : `still unpaid, window closed ${b.days_late} days ago`}
              {b.yearly_pct != null ? ` · worth ${b.yearly_pct}% a year` : ''}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
