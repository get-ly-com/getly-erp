import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney, count } from '@/lib/format';

// Returns analyzer (migration 5880): return rate and cost by product, customer, reason and month, plus a warning when a
// product's return rate doubles. Owners, admins and accountants only; for anyone else, or before 5880 is applied, nothing is drawn.
// Staff-level refund checks live in the leak detector, not here.

type Row = { key: string; name: string; returned: number; net_cost: number; events: number; sold?: number; rate_pct: number | null };
type Report = {
  currency: string; days: number; returned: number; net_cost: number; events: number; sold: number;
  rate_pct: number | null; prior_rate_pct: number | null;
  by_month: { month: string; returned: number; sold: number; events: number; rate_pct: number | null }[];
  by_product: Row[]; worst_products: Row[]; by_customer: Row[];
  by_reason: { reason: string; returned: number; net_cost: number; events: number; share_pct: number | null }[];
  doubled: { key: string; name: string; kind: 'doubled' | 'new'; recent_rate_pct: number; earlier_rate_pct: number; recent_returns: number }[];
};

type View = 'product' | 'customer' | 'reason' | 'month';

export default function ReturnsAnalyzer({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Report | null>(null);
  const [view, setView] = useState<View>('product');

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Report>('analytics', 'returns_analyzer').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || (r.events === 0 && r.doubled.length === 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const pct = (v: number | null | undefined) => (v == null ? 'n/a' : `${v}%`);
  const trend = r.rate_pct != null && r.prior_rate_pct != null && r.prior_rate_pct > 0
    ? (r.rate_pct > r.prior_rate_pct ? ` (up from ${r.prior_rate_pct}% in the 90 days before)` : r.rate_pct < r.prior_rate_pct ? ` (down from ${r.prior_rate_pct}% in the 90 days before)` : '')
    : '';
  const rowsFor = (rows: Row[]) => rows.map((x) => (
    <tr key={x.key}>
      <td className="wrap">{x.name}</td>
      <td className="num">{m(x.returned)}</td>
      <td className="num">{pct(x.rate_pct)}</td>
      <td className="num">{count(x.events)}</td>
    </tr>
  ));
  const head = (first: string) => <thead><tr><th>{first}</th><th className="num">Returned</th><th className="num">Rate</th><th className="num">Returns</th></tr></thead>;

  return (
    <section className="card stack" id="returns" aria-label="Returns analyzer">
      <span><NewTag /><span className="muted">Returns, last {r.days} days</span></span>
      <strong style={{ fontSize: 28 }}>{pct(r.rate_pct)} of sales came back</strong>
      <p style={{ margin: 0 }}>
        {m(r.returned)} returned in {count(r.events)} {r.events === 1 ? 'return' : 'returns'}, costing you {m(r.net_cost)} after stock put back{trend}.
      </p>
      {r.doubled.map((d) => (
        <p key={d.key} role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {d.kind === 'new'
            ? `${d.name}: returns have started, ${d.recent_rate_pct}% of sales in the last 30 days (${d.recent_returns} returns), none before.`
            : `${d.name}: return rate doubled to ${d.recent_rate_pct}% in the last 30 days, from ${d.earlier_rate_pct}% before (${d.recent_returns} returns).`}
        </p>
      ))}
      <div role="tablist" aria-label="Returns view" style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        {(['product', 'customer', 'reason', 'month'] as View[]).map((v) => (
          <button key={v} type="button" role="tab" aria-selected={view === v} className={view === v ? '' : 'ghost'} onClick={() => setView(v)}>
            By {v}
          </button>
        ))}
      </div>
      <div className="table-wrap">
        <table>
          {view === 'product' && (<>{head('Product')}<tbody>{rowsFor(r.by_product)}</tbody></>)}
          {view === 'customer' && (<>{head('Customer')}<tbody>{rowsFor(r.by_customer)}</tbody></>)}
          {view === 'reason' && (
            <>
              <thead><tr><th>Reason</th><th className="num">Returned</th><th className="num">Share</th><th className="num">Returns</th></tr></thead>
              <tbody>{r.by_reason.map((x) => (
                <tr key={x.reason}><td className="wrap">{x.reason}</td><td className="num">{m(x.returned)}</td><td className="num">{pct(x.share_pct)}</td><td className="num">{count(x.events)}</td></tr>
              ))}</tbody>
            </>
          )}
          {view === 'month' && (
            <>
              <thead><tr><th>Month</th><th className="num">Returned</th><th className="num">Rate</th><th className="num">Returns</th></tr></thead>
              <tbody>{r.by_month.map((x) => (
                <tr key={x.month}><td>{x.month}</td><td className="num">{m(x.returned)}</td><td className="num">{pct(x.rate_pct)}</td><td className="num">{count(x.events)}</td></tr>
              ))}</tbody>
            </>
          )}
        </table>
      </div>
      {view === 'product' && r.worst_products.length > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Worst return rates: {r.worst_products.slice(0, 3).map((x) => `${x.name} ${pct(x.rate_pct)}`).join(', ')}
        </p>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Rate is value returned over value sold, before tax. Shop and till refunds, credited returns and credit notes are counted once each.
        Credit notes are not split by product, so they show as one line.
      </p>
    </section>
  );
}
