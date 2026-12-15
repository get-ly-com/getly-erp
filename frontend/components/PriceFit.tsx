import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Price fit per customer (5520): a comfort score for a price rise per regular customer, from how they buy,
// how they pay, and how much of your sales they are. Read-only advice. Hides until 5520 is applied.

type Row = { customer_id: string; name: string; orders: number; kind: string; year_value: number; share: number;
  late: number | null; score: number; advice: 'raise' | 'small' | 'hold'; pct: number; extra: number; why: string[] };
type Fit = { currency: string; customers: Row[]; summary: { raise: number; small: number; hold: number; extra: number } };

const ADVICE = { raise: ['Raise 5%', 'paid'], small: ['Raise 2%', 'pending'], hold: ['Hold', 'failed'] } as const;

export default function PriceFit() {
  const [f, setF] = useState<Fit | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Fit>('analytics', 'price_fit').then(setF).catch(() => setF(null)); }, []);
  if (!f) return null;
  const s = f.summary;
  const rows = all ? f.customers : f.customers.slice(0, 15);

  return (
    <section className="card" id="price-fit">
      <h3 style={{ marginTop: 0 }}><NewTag />Price fit per customer</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        How safely each regular customer could take a rise, from how they buy, how fast they pay and how big they are to you.
        Customers with fewer than 3 orders, or who have stopped buying, are left out.
      </p>
      {f.customers.length === 0 ? <p className="muted">Not enough repeat customers yet to judge.</p> : (
        <>
          <p className="small">
            <b>{s.raise}</b> can take 5% · <b>{s.small}</b> can take 2% · <b>{s.hold}</b> hold
            {s.extra > 0 && <> · about <b>{money(s.extra, f.currency)}</b> more a year if you follow it</>}
          </p>
          <div className="table-wrap"><table>
            <thead><tr><th>Customer</th><th className="num">Score</th><th>Advice</th><th>Why</th><th className="num">Last year</th><th className="num">Extra a year</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.customer_id}>
                <td><Link href="/dashboard/accounting/customers">{r.name}</Link></td>
                <td className="num">{r.score}</td>
                <td><span className={`badge ${ADVICE[r.advice][1]}`}>{ADVICE[r.advice][0]}</span></td>
                <td className="small">{r.why.join(', ')}</td>
                <td className="num">{money(r.year_value, f.currency)}</td>
                <td className="num">{r.extra > 0 ? money(r.extra, f.currency) : '—'}</td>
              </tr>
            ))}</tbody>
          </table></div>
          {f.customers.length > 15 && (
            <button type="button" className="ghost small" onClick={() => setAll(!all)}>
              {all ? 'Show top 15' : `Show all ${f.customers.length}`}
            </button>
          )}
          <p className="muted small">Rules: steady buyers, on-time payers, loyal and growing customers score higher; a customer who is more than 20% of your sales loses points. 70+ raise 5%, 45 to 69 raise 2%, under 45 hold. To set a price for a group, use prices by customer group above.</p>
        </>
      )}
    </section>
  );
}
