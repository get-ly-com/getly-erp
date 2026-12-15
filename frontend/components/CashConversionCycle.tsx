import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Cash conversion cycle (migration 6380): days in stock + days to get paid - days to pay suppliers, for 12 months.
// Owners, admins and accountants only; for anyone else, or before 6380 is applied, nothing is drawn.

type Point = {
  as_of: string; window_days: number; dio: number | null; dso: number | null; dpo: number | null; ccc: number | null;
};
type Cycle = {
  currency: string; enough_data: boolean; sentence: string;
  now: Point; points: Point[];
  change: { ccc: number | null; mover: 'dio' | 'dso' | 'dpo' | null; cash: number | null };
  per_day: { stock: number; receivables: number; payables: number };
};

const STEP = { dio: 'Days in stock', dso: 'Days to get paid', dpo: 'Days to pay suppliers' } as const;
const d1 = (v: number | null | undefined) => (v == null ? '-' : String(Math.round(v * 10) / 10));
const monthLabel = (iso: string, last: boolean) =>
  last ? 'Now' : new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-GB', { month: 'short', year: '2-digit', timeZone: 'UTC' });

export default function CashConversionCycle({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Cycle | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Cycle>('analytics', 'cash_conversion_cycle').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || !c.enough_data) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const rows = c.points.filter((p) => p.window_days >= 30);
  const mover = c.change.mover;

  return (
    <section className="card stack" id="ccc" aria-label="Cash conversion cycle">
      <span><NewTag /><span className="muted">Cash conversion cycle</span></span>
      <strong style={{ fontSize: 28 }}>{c.now.ccc == null ? 'Not yet' : `${d1(c.now.ccc)} days`}</strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {c.now.ccc != null && (
        <p className="muted" style={{ margin: 0 }}>
          One day shorter frees about {m(c.per_day.stock)} in stock, {m(c.per_day.receivables)} in what customers owe,
          and one day longer to pay suppliers keeps {m(c.per_day.payables)}.
          {mover && c.change.cash != null ? ` Biggest move since last month end: ${STEP[mover].toLowerCase()}.` : ''}
        </p>
      )}
      <div className="table-wrap">
        <table>
          <thead>
            <tr><th>Month end</th><th className="num">In stock</th><th className="num">To get paid</th><th className="num">To pay suppliers</th><th className="num">Cycle</th></tr>
          </thead>
          <tbody>
            {rows.map((p, i) => (
              <tr key={p.as_of}>
                <td>{monthLabel(p.as_of, i === rows.length - 1)}</td>
                <td className="num">{d1(p.dio)}</td><td className="num">{d1(p.dso)}</td><td className="num">{d1(p.dpo)}</td>
                <td className="num"><b>{d1(p.ccc)}</b></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ margin: 0 }}>Each step uses the last 90 days of sales, purchases and cost of goods from the books. Blank means it cannot be measured yet.</p>
    </section>
  );
}
