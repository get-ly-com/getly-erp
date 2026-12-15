import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer value map (5680): per customer, lifetime revenue, margin (the True Margin Map's customer numbers),
// what they are projected to be worth from how often they order and how long they have been a customer, a tier
// from that value, and the products similar customers buy that this one has not. Rules only, no AI.
// Owners, admins and accountants only; hides until 5680 is applied or when the person may not see it.

type Offer = { product: string; buyers: number; peers: number; basis: 'tier' | 'everyone'; typical_price: number | null };
type Tier = 'champion' | 'core' | 'regular' | 'light';
type Status = 'active' | 'slipping' | 'lapsed';
type Cust = {
  id: string; name: string; tier: Tier; status: Status; invoices: number; first_on: string; last_on: string;
  tenure_days: number; revenue: number; avg_order: number; orders_per_year: number; years_ahead: number;
  projected_next: number; projected_ltv: number; margin_pct: number | null; profit_12m: number | null;
  cost_known_pct: number | null; profit_projected: number | null;
  tier_before: Tier | null; moved: 'up' | 'down' | 'same' | null; compared_on: string | null; offers: Offer[];
};
type TierRow = { tier: Tier; customers: number; revenue: number; projected_ltv: number; share_pct: number | null };
type Map_ = {
  base: string; as_of: string; tiers: TierRow[]; customers: Cust[];
  totals: { customers: number; revenue: number; projected_next: number; projected_ltv: number; slipping: number; lapsed: number; margin_pct: number | null; cost_known_pct: number | null };
};

const TIER_LABEL: Record<Tier, string> = { champion: 'Champion', core: 'Core', regular: 'Regular', light: 'Light' };
const TIER_HELP: Record<Tier, string> = {
  champion: 'Top 10% by projected value', core: 'Next 20%', regular: 'Next 40%', light: 'Everyone else'
};
const STATUS_LABEL: Record<Status, string> = { active: 'Ordering', slipping: 'Slowing down', lapsed: 'Gone quiet' };
const SHOWN = 10;
const MIN_COST_KNOWN = 50;

export default function CustomerValueMap() {
  const [m, setM] = useState<Map_ | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Map_>('analytics', 'customer_value_map').then(setM).catch(() => setM(null)); }, []);
  if (!m || m.totals.customers === 0) return null;

  const rows = all ? m.customers : m.customers.slice(0, SHOWN);
  const t = m.totals;
  const cur = (v: number) => money(v, m.base);
  const marginText = (c: Cust) => {
    if (c.margin_pct === null) return <span className="muted">-</span>;
    const known = (c.cost_known_pct ?? 0) >= MIN_COST_KNOWN;
    return <span title={known ? `Last 12 months, profit ${cur(c.profit_12m ?? 0)}` : 'Most of this customer\u2019s sales have no stock cost yet, so this margin is a rough guess'}>
      {c.margin_pct}%{known ? '' : '*'}</span>;
  };

  return (
    <section className="card" id="customer-value" aria-labelledby="customer-value-title">
      <h2 id="customer-value-title" style={{ marginTop: 0 }}><NewTag />What each customer is worth</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Sales so far, margin over the last 12 months, and what they are projected to be worth from how often they order and
        how long they have been with you. Tiers rank customers by that projected value.
      </p>
      <p className="small">
        <b>{t.customers}</b> customers · <b>{cur(t.revenue)}</b> sold so far · <b>{cur(t.projected_ltv)}</b> projected lifetime value ·{' '}
        <b className={t.slipping + t.lapsed > 0 ? 'text-danger' : ''}>{t.slipping + t.lapsed}</b> slowing down or gone quiet
        {t.margin_pct !== null && <> · margin <b>{t.margin_pct}%</b></>}
      </p>

      <div className="table-wrap" style={{ marginBottom: 12 }}><table>
        <thead><tr><th>Tier</th><th className="num">Customers</th><th className="num">Sold so far</th><th className="num">Projected lifetime value</th><th className="num">Share</th></tr></thead>
        <tbody>{m.tiers.map((x) => (
          <tr key={x.tier}>
            <td><b>{TIER_LABEL[x.tier]}</b> <span className="muted small">{TIER_HELP[x.tier]}</span></td>
            <td className="num">{x.customers}</td><td className="num">{cur(x.revenue)}</td>
            <td className="num">{cur(x.projected_ltv)}</td><td className="num">{x.share_pct === null ? '-' : `${x.share_pct}%`}</td>
          </tr>
        ))}</tbody>
      </table></div>

      <div className="table-wrap"><table>
        <thead><tr>
          <th>Customer</th><th>Tier</th><th className="num">Sold so far</th><th className="num">Margin</th>
          <th className="num">Next {rows[0]?.years_ahead ?? 3} years</th><th className="num">Lifetime value</th><th>Next best offer</th>
        </tr></thead>
        <tbody>{rows.map((c) => (
          <tr key={c.id}>
            <td>
              <b>{c.name}</b>
              <div className="muted small">
                {c.invoices} order{c.invoices === 1 ? '' : 's'}, last {formatDate(c.last_on)} ·{' '}
                {c.status === 'active' ? STATUS_LABEL.active : <span className={`badge ${c.status === 'lapsed' ? 'failed' : 'pending'}`}>{STATUS_LABEL[c.status]}</span>}
              </div>
            </td>
            <td>{TIER_LABEL[c.tier]}{c.moved === 'up' && <span className="small"> ▲ from {TIER_LABEL[c.tier_before as Tier]}</span>}
              {c.moved === 'down' && <span className="small text-danger"> ▼ from {TIER_LABEL[c.tier_before as Tier]}</span>}</td>
            <td className="num">{cur(c.revenue)}</td>
            <td className="num">{marginText(c)}</td>
            <td className="num">{cur(c.projected_next)}</td>
            <td className="num"><b>{cur(c.projected_ltv)}</b></td>
            <td>{c.offers.length === 0 ? <span className="muted">-</span> : c.offers.map((o) => (
              <div key={o.product} className="small" title={o.basis === 'tier' ? `Bought by ${o.buyers} of ${o.peers} other ${TIER_LABEL[c.tier].toLowerCase()} customers` : `Bought by ${o.buyers} of ${o.peers} other customers`}>
                {o.product}{o.typical_price ? ` (${cur(o.typical_price)})` : ''} <span className="muted">{o.buyers} of {o.peers}</span>
              </div>
            ))}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {m.customers.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show the top 10' : `Show all ${m.customers.length}`}</button></p>
      )}
      <p className="muted small">
        * Most of this customer&apos;s sales have no stock cost yet, so the margin is rough. Projection: average order x orders a year x years
        ahead (3 if they have been a customer a year or more, 2 from 90 days, otherwise 1), counted in full while they keep ordering, half
        when they slow down, and zero once they go quiet. Offers are products at least two similar customers bought that this one has not.
      </p>
    </section>
  );
}
