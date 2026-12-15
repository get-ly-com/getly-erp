import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Refund abuse watch (6520): shoppers and staff whose refunds are far above normal, refunds on orders that were never
// paid (or paid less), and refunds paid back a different way from how the order was paid. Owners, admins and
// accountants only. A flag is a reason to look, not proof. Hides itself until 6520 is applied, for anyone else,
// or when nothing stands out.

type Customer = { key: string; name: string; refunds: number; refund_amount: number; bought: number; share_pct: number; no_sale: number; wrong_method: number };
type Staff = { user_id: string; name: string; refunds: number; refund_amount: number; sold: number; share_pct: number; middle_pct: number | null; no_sale: number; wrong_method: number };
type NoSale = { order: number; amount: number; method: string; order_total: number; paid: number; kind: 'unpaid' | 'over'; who: string; when: string };
type WrongMethod = { order: number; amount: number; method: string; paid_with: string[]; who: string; when: string };
type View = {
  days: number; currency: string; refunds: number; refund_amount: number; company_share_pct: number | null;
  customer_threshold_pct: number; flagged: number; sentence: string;
  customers: Customer[]; staff: Staff[];
  no_sale: { count: number; amount: number; rows: NoSale[] };
  wrong_method: { count: number; amount: number; rows: WrongMethod[] };
};

const METHOD: Record<string, string> = { cash: 'cash', card: 'card', bank: 'bank', store_credit: 'store credit' };
const label = (m: string) => METHOD[m] || m;

export default function RefundAbuseWatch() {
  const [v, setV] = useState<View | null>(null);

  useEffect(() => {
    let live = true;
    rpc<View>('analytics', 'refund_abuse_watch', { p_days: 90 }).then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);
  if (!v || (v.flagged === 0 && v.no_sale.count === 0 && v.wrong_method.count === 0)) return null;
  const m = (n: number) => money(n, v.currency);

  return (
    <div id="refund-abuse">
      <Card title={<><NewTag />Refund abuse watch</>} aside={<span className="muted small">Last {v.days} days · {v.refunds} refunds · {m(v.refund_amount)}</span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          {v.sentence} Normal here is {v.company_share_pct ?? 0}% of sales refunded. A flag is a reason to look, not proof.
        </p>

        {v.customers.length > 0 && (<>
          <h3 className="small">Shoppers refunding far more than normal</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Shopper</th><th className="num">Refunds</th><th className="num">Refunded</th><th className="num">Bought</th><th className="num">Share</th></tr></thead>
            <tbody>{v.customers.map((c) => (
              <tr key={c.key}>
                <td className="wrap"><b>{c.name}</b></td>
                <td className="num">{c.refunds}</td>
                <td className="num">{m(c.refund_amount)}</td>
                <td className="num">{m(c.bought)}</td>
                <td className="num"><b>{c.share_pct}%</b></td>
              </tr>
            ))}</tbody>
          </table></div>
        </>)}

        {v.staff.length > 0 && (<>
          <h3 className="small">Staff refunding far more than their team</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Staff</th><th className="num">Refunds</th><th className="num">Refunded</th><th className="num">Sold</th><th className="num">Share</th><th className="num">Team middle</th></tr></thead>
            <tbody>{v.staff.map((s) => (
              <tr key={s.user_id}>
                <td className="wrap"><b>{s.name}</b></td>
                <td className="num">{s.refunds}</td>
                <td className="num">{m(s.refund_amount)}</td>
                <td className="num">{m(s.sold)}</td>
                <td className="num"><b>{s.share_pct}%</b></td>
                <td className="num">{s.middle_pct ?? 0}%</td>
              </tr>
            ))}</tbody>
          </table></div>
        </>)}

        {v.no_sale.count > 0 && (<>
          <h3 className="small">Refunds with no matching sale ({v.no_sale.count}, {m(v.no_sale.amount)})</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Order</th><th>Shopper</th><th>When</th><th>Why flagged</th><th className="num">Refunded</th></tr></thead>
            <tbody>{v.no_sale.rows.map((r, i) => (
              <tr key={`${r.order}-${i}`}>
                <td>#{r.order}</td>
                <td className="wrap">{r.who}</td>
                <td className="small">{formatDate(r.when)}</td>
                <td className="small">{r.kind === 'unpaid' ? 'Order was never paid' : `Order paid ${m(r.paid)}, refunds add up to more`}</td>
                <td className="num"><b>{m(r.amount)}</b> <span className="muted small">{label(r.method)}</span></td>
              </tr>
            ))}</tbody>
          </table></div>
        </>)}

        {v.wrong_method.count > 0 && (<>
          <h3 className="small">Refunded a different way from how it was paid ({v.wrong_method.count}, {m(v.wrong_method.amount)})</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Order</th><th>Shopper</th><th>When</th><th>Paid with</th><th className="num">Refunded</th></tr></thead>
            <tbody>{v.wrong_method.rows.map((r, i) => (
              <tr key={`${r.order}-${i}`}>
                <td>#{r.order}</td>
                <td className="wrap">{r.who}</td>
                <td className="small">{formatDate(r.when)}</td>
                <td className="small">{(r.paid_with || []).map(label).join(', ')}</td>
                <td className="num"><b>{m(r.amount)}</b> <span className="muted small">by {label(r.method)}</span></td>
              </tr>
            ))}</tbody>
          </table></div>
        </>)}
      </Card>
    </div>
  );
}
