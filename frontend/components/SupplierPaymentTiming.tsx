import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Supplier payment timing (migration 6660): bills paid well before they were due (cash given away early, amount x days)
// and bills paid after they were due (late risk), by supplier, over the last 180 days. Rules only, no AI.
// Owners, admins and accountants only. Hides itself until 6660 is applied, when the person may not see it, or when
// there is nothing early or late to show.

type Supplier = {
  id: string; name: string; payments: number; paid: number; avg_days_vs_due: number | null;
  early_payments: number; early_amount: number; avg_days_early: number | null; early_amount_days: number; early_pct: number | null;
  late_payments: number; late_amount: number; avg_days_late: number | null; late_pct: number | null;
  on_time_payments: number; discount_payments: number; flag: 'early' | 'late' | 'both' | null;
};
type Timing = {
  base: string; window_days: number; early_days: number;
  totals: { suppliers: number; payments: number; paid: number; early_payments: number; early_amount: number;
            early_amount_days: number; avg_cash_early: number; late_payments: number; late_amount: number;
            early_suppliers: number; late_suppliers: number };
  suppliers: Supplier[];
};

const SHOWN = 8;
const FLAG: Record<string, string> = { early: 'Pays early', late: 'Pays late', both: 'Early and late' };

export default function SupplierPaymentTiming() {
  const [t, setT] = useState<Timing | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => {
    rpc<Timing>('analytics', 'supplier_payment_timing', { p_limit: 100 }).then(setT).catch(() => setT(null));
  }, []);
  if (!t || t.suppliers.length === 0) return null;

  const s = t.totals;
  const rows = all ? t.suppliers : t.suppliers.slice(0, SHOWN);
  const day = (v: number | null) => (v === null || v === undefined ? '-' : `${Math.round(v)} day${Math.round(v) === 1 ? '' : 's'}`);
  return (
    <section className="card" id="pay-timing" aria-labelledby="pay-timing-title">
      <h2 id="pay-timing-title" style={{ marginTop: 0 }}><NewTag />When we pay suppliers</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Payments in the last {t.window_days} days against each bill&apos;s due date. &quot;Early&quot; means {t.early_days} or more days
        before the due date (payments inside a supplier&apos;s early-payment discount window are not counted).
        Cash given away is the amount times the days it was paid early.
      </p>
      <p className="small">
        <b>{money(s.early_amount, t.base)}</b> paid early ({s.early_payments} payments), about <b>{money(s.avg_cash_early, t.base)}</b> sitting
        with suppliers ahead of time on average · <b>{money(s.late_amount, t.base)}</b> paid late ({s.late_payments} payments) ·{' '}
        {s.early_suppliers} supplier{s.early_suppliers === 1 ? '' : 's'} usually paid early, {s.late_suppliers} usually paid late.
      </p>
      <div className="table-wrap"><table>
        <thead><tr><th>Supplier</th><th>Paid early</th><th>Paid late</th><th>Average vs due date</th><th>Pattern</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id}>
            <td><b>{r.name}</b><div className="small muted">{r.payments} payments, {money(r.paid, t.base)}</div></td>
            <td>{r.early_payments === 0 ? <span className="muted">-</span> : (
              <><b>{money(r.early_amount, t.base)}</b>
                <div className="small muted">{r.early_payments} payments, {day(r.avg_days_early)} early on average</div>
                <div className="small muted">{Math.round(r.early_amount_days).toLocaleString()} amount-days</div></>)}</td>
            <td>{r.late_payments === 0 ? <span className="muted">-</span> : (
              <><b style={{ color: 'var(--bad)' }}>{money(r.late_amount, t.base)}</b>
                <div className="small muted">{r.late_payments} payments, {day(r.avg_days_late)} late on average</div></>)}</td>
            <td className="small">{r.avg_days_vs_due === null ? '-'
              : r.avg_days_vs_due < 0 ? `${day(-r.avg_days_vs_due)} before due`
              : r.avg_days_vs_due > 0 ? `${day(r.avg_days_vs_due)} after due` : 'on the due date'}</td>
            <td className="small">{r.flag ? <b style={{ color: r.flag === 'early' ? 'var(--warn)' : 'var(--bad)' }}>{FLAG[r.flag]}</b>
              : <span className="muted">Not enough to call a pattern</span>}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {t.suppliers.length > SHOWN && (
        <button type="button" className="ghost small" onClick={() => setAll(!all)}>
          {all ? 'Show fewer' : `Show all ${t.suppliers.length}`}
        </button>
      )}
    </section>
  );
}
