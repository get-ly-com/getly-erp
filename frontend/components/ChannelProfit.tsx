import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money, monthLabel } from '@/lib/planning';
import { rpc } from '@/lib/db';

// Channel profit (migration 6040): profit per way of selling (till, online shop, invoices, marketplaces) over 12 months,
// after cost of goods, payment and marketplace fees, discounts and returns. Rules only, no AI.
// Owners, admins and accountants only; hides until 6040 is applied, when the person may not see it, or with no sales.

type TrendPoint = { month: string; revenue: number; profit: number; margin_pct: number | null };
type Channel = {
  key: string; label: string; orders: number; sales: number; discounts: number; returns: number; revenue: number;
  cost_of_goods: number; fees: number; profit: number; margin_pct: number | null; fees_pct: number | null;
  cost_known_pct: number | null; share_pct: number | null; change_pts: number | null; direction: 'up' | 'down' | 'flat' | null;
  recent_margin_pct: number | null; earlier_margin_pct: number | null; trend: TrendPoint[];
};
type Alert = { channel: string; label: string; kind: 'loss' | 'margin_drop'; margin_pct: number | null; was_pct: number | null; profit: number };
type Result = {
  has_data: boolean; currency: string; channels: Channel[]; alerts: Alert[]; sentence?: string;
  total?: { revenue: number; profit: number; margin_pct: number | null };
};

const MIN_COST_KNOWN = 60;
const pct = (v: number | null | undefined) => (v == null ? '—' : `${v}%`);

// A line of 12 months of margin: no library, a screen reader gets the sentence under it
function Spark({ trend }: { trend: TrendPoint[] }) {
  const pts = trend.map((t, i) => ({ i, v: t.revenue > 0 ? t.profit : null }));
  const vals = pts.filter((p) => p.v != null).map((p) => p.v as number);
  if (vals.length < 2) return <span className="muted small">Not enough months</span>;
  const lo = Math.min(0, ...vals);
  const hi = Math.max(0, ...vals);
  const span = hi - lo || 1;
  const x = (i: number) => (i / (trend.length - 1)) * 100;
  const y = (v: number) => 24 - ((v - lo) / span) * 22;
  const d = pts.filter((p) => p.v != null).map((p, n) => `${n ? 'L' : 'M'}${x(p.i).toFixed(1)} ${y(p.v as number).toFixed(1)}`).join(' ');
  return (
    <svg viewBox="0 0 100 26" width={110} height={28} role="img" aria-label="Profit by month, last 12 months" preserveAspectRatio="none">
      <line x1="0" x2="100" y1={y(0)} y2={y(0)} stroke="var(--border, #e4e7ec)" strokeWidth="0.6" />
      <path d={d} fill="none" stroke="var(--brand, #175cd3)" strokeWidth="1.6" vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

export default function ChannelProfit() {
  const [r, setR] = useState<Result | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Result>('analytics', 'channel_profit').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);
  if (!r || !r.has_data || r.channels.length === 0) return null;

  const m = (v: number) => money(v, r.currency);
  const lowCost = r.channels.filter((c) => (c.cost_known_pct ?? 100) < MIN_COST_KNOWN);

  return (
    <section className="card stack" id="channel-profit" aria-label="Profit by sales channel">
      <h3 style={{ margin: 0 }}><NewTag />Profit by sales channel</h3>
      <p className="muted small" style={{ margin: 0 }}>
        Last 12 months, after cost of goods, payment and marketplace fees, discounts and returns.
        {r.sentence ? ` ${r.sentence}` : ''}
      </p>
      {r.alerts.map((a) => (
        <p key={`${a.channel}-${a.kind}`} role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {a.kind === 'loss'
            ? `${a.label} lost ${m(-a.profit)} last month.`
            : `${a.label}: margin fell to ${pct(a.margin_pct)} last month from ${pct(a.was_pct)} over the 3 months before.`}
        </p>
      ))}
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Channel</th><th className="num">Sales</th><th className="num">Cost of goods</th><th className="num">Fees</th>
              <th className="num">Discounts</th><th className="num">Returns</th><th className="num">Profit</th>
              <th className="num">Margin</th><th>Trend</th>
            </tr>
          </thead>
          <tbody>
            {r.channels.map((c) => (
              <tr key={c.key}>
                <td>{c.label}<div className="muted small">{c.orders} {c.key === 'invoices' ? 'invoices' : 'orders'}</div></td>
                <td className="num">{m(c.sales)}</td>
                <td className="num">{m(c.cost_of_goods)}</td>
                <td className="num">{m(c.fees)}{c.fees_pct != null && c.fees > 0 ? <div className="muted small">{c.fees_pct}% of sales</div> : null}</td>
                <td className="num">{m(c.discounts)}</td>
                <td className="num">{m(c.returns)}</td>
                <td className="num" style={{ color: c.profit < 0 ? 'var(--danger, #b42318)' : undefined }}><strong>{m(c.profit)}</strong></td>
                <td className="num">{pct(c.margin_pct)}
                  {c.change_pts != null && c.direction !== 'flat'
                    ? <div className="muted small">{c.direction === 'up' ? 'Up' : 'Down'} {Math.abs(c.change_pts)} points</div> : null}
                </td>
                <td><Spark trend={c.trend} />
                  <div className="muted small">{c.trend.length ? `${monthLabel(c.trend[0].month)} to ${monthLabel(c.trend[c.trend.length - 1].month)}` : ''}</div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {lowCost.length > 0 && (
        <p className="muted small" style={{ margin: 0 }}>
          Cost of goods is known for under {MIN_COST_KNOWN}% of sales in {lowCost.map((c) => c.label).join(', ')}, so those margins look better than they are
          (services and items without a stock cost count as free).
        </p>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        Fees are only the ones recorded: marketplace commission and matched payout fees. Invoice lines carry no discount field.
      </p>
    </section>
  );
}
