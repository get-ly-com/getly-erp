import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Missing monthly bills (migration 6650): suppliers that bill most months but have not billed yet this month, with the
// amount to expect. Owners, admins and accountants only. For anyone else, before 6650 is applied, or when nothing is
// missing, nothing is drawn.

type Supplier = {
  vendor_id: string; vendor: string; months_billed: number; usual_day: number; days_late: number;
  expected_amount: number; last_bill_date: string | null;
};
type Missing = { currency: string; count: number; expected_total: number; sentence: string; suppliers: Supplier[] };

const SHOWN = 6;

export default function MissingMonthlyBills({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Missing | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    if (!tenant) return undefined;
    rpc<Missing>('analytics', 'missing_monthly_bills').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const rest = d.suppliers.length - SHOWN;

  return (
    <section className="card stack" id="missing-bills" aria-label="Missing monthly bills">
      <span><NewTag /><span className="muted">Missing monthly bills</span></span>
      <strong style={{ fontSize: 22 }}>{d.count} supplier{d.count === 1 ? '' : 's'} not billed yet, about {m(d.expected_total)}</strong>
      <p className="muted" style={{ margin: 0 }}>{d.sentence} Enter them, or note them for month-end, so costs are not understated.</p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {d.suppliers.slice(0, SHOWN).map((s) => (
          <li key={s.vendor_id}>
            <b>{s.vendor}</b> about {m(s.expected_amount)}
            <span className="muted"> · usually bills around day {s.usual_day} ({s.days_late} day{s.days_late === 1 ? '' : 's'} past), billed {s.months_billed} of the last 4 months</span>
          </li>
        ))}
      </ul>
      {rest > 0 && <span className="muted">and {rest} more</span>}
    </section>
  );
}
