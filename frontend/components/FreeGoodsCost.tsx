import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Free goods and samples cost (migration 6510): stock given away on zero-price or fully discounted lines, by staff member and customer.
// Owners, admins and accountants only; for anyone else, or before 6510 is applied, nothing is drawn.

type Staff = { user_id: string | null; name: string; free_lines: number; units: number; retail: number; cost: number; share_pct: number | null; flagged: boolean };
type Customer = { customer: string; free_lines: number; retail: number; cost: number; paid: number; flagged: boolean };
type Report = {
  currency: string; days: number; sentence: string; flagged_staff: number; flagged_customers: number;
  totals: { lines: number; units: number; retail: number; cost: number; unknown: number; whole_orders: number };
  previous: { lines: number; retail: number; cost: number };
  staff: Staff[]; customers: Customer[]; items: { name: string; units: number; retail: number; cost: number }[];
};

export default function FreeGoodsCost({ tenant }: { tenant?: string }) {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Report>('analytics', 'free_goods_cost', { p_days: 30 }).then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || (r.totals.lines === 0 && r.previous.lines === 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const flagged = r.staff.filter((s) => s.flagged);
  const flaggedCustomers = r.customers.filter((c) => c.flagged);

  return (
    <section className="card stack" id="free-goods" aria-label="Free goods and samples cost">
      <span><NewTag /><span className="muted">Free goods and samples, last {r.days} days</span></span>
      <strong style={{ fontSize: 28 }}>{m(r.totals.cost)}</strong>
      <span className="muted" style={{ margin: 0 }}>Stock cost of {r.totals.lines} free line{r.totals.lines === 1 ? '' : 's'}, worth {m(r.totals.retail)} at list price</span>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      {!!flagged.length && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          Look at: {flagged.map((s) => `${s.name} (${s.free_lines} free lines, ${m(s.cost)}${s.share_pct != null ? `, ${s.share_pct}% of what they handled` : ''})`).join('; ')}
        </p>
      )}
      {!!flaggedCustomers.length && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          Getting more free than they pay for: {flaggedCustomers.map((c) => `${c.customer} (${m(c.retail)} free, ${m(c.paid)} paid)`).join('; ')}
        </p>
      )}
      {!!r.staff.length && (
        <p className="muted" style={{ margin: 0 }}>
          Given out by: {r.staff.slice(0, 4).map((s) => `${s.name} ${m(s.cost)}`).join(', ')}
        </p>
      )}
      {!!r.customers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Given to: {r.customers.slice(0, 4).map((c) => `${c.customer} ${m(c.cost)}`).join(', ')}
        </p>
      )}
    </section>
  );
}
