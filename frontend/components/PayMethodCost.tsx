import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Payment method cost (migration 7060): card, gateway and cash-on-delivery fees by payment method and channel, as a share
// of the sales taken that way, for the last 3 months. Owners, admins and accountants only; for anyone else, or before 7060
// is applied, nothing is drawn.

type Method = {
  method: string; channel: string; orders: number; sales: number; fees: number; gateway_fees: number; courier_fees: number;
  fee_pct: number | null; known_pct: number | null; rate_known: number | null; prev_rate_known: number | null;
};
type Flag = { kind: 'costly' | 'rising'; method: string; channel: string; rate: number; average?: number; before?: number; cost: number };
type Cost = {
  currency: string; sales: number; fees: number; fee_pct: number | null; average_rate_known: number | null; sentence: string;
  methods: Method[]; flags: Flag[]; providers: { provider: string; fees: number; rate_known: number | null }[];
};

const label = (m: string) => {
  const s = m.replace(/_/g, ' ');
  return s.charAt(0).toUpperCase() + s.slice(1);
};
const CHANNEL: Record<string, string> = { shop: 'Online shop', till: 'Till', marketplace: 'Marketplace' };

export default function PayMethodCost({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Cost | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Cost>('analytics', 'pay_method_cost').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || c.sales <= 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const rows = c.methods.filter((r) => r.orders > 0).slice(0, 8);

  return (
    <section className="card stack" id="pay-method-cost" aria-labelledby="pmc-title">
      <h2 id="pmc-title" style={{ margin: 0 }}>What each way of paying costs <span className="muted small">last 3 months</span></h2>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {c.flags.map((f) => (
        <p key={`${f.kind}-${f.method}-${f.channel}`} style={{ margin: 0, color: 'var(--warn, #b54708)' }}>
          {f.kind === 'costly'
            ? `${label(f.method)} (${CHANNEL[f.channel] || f.channel}) takes ${f.rate}% against your average of ${f.average}%: about ${m(f.cost)} more than average.`
            : `${label(f.method)} (${CHANNEL[f.channel] || f.channel}) went from ${f.before}% to ${f.rate}%: about ${m(f.cost)} more.`}
        </p>
      ))}
      <div className="table-wrap">
        <table>
          <thead>
            <tr><th>Method</th><th>Channel</th><th className="num">Orders</th><th className="num">Sales</th><th className="num">Fees</th><th className="num">Share of sales</th></tr>
          </thead>
          <tbody>
            {rows.map((r) => {
              const rate = r.known_pct != null && r.known_pct < 100 && r.rate_known != null ? r.rate_known : r.fee_pct;
              return (
                <tr key={`${r.method}-${r.channel}`}>
                  <td>{label(r.method)}</td>
                  <td>{CHANNEL[r.channel] || r.channel}</td>
                  <td className="num">{r.orders}</td>
                  <td className="num">{m(r.sales)}</td>
                  <td className="num">{r.fees ? m(r.fees) : '—'}</td>
                  <td className="num">
                    {r.fees ? `${rate}%` : '0%'}
                    {r.fees > 0 && r.known_pct != null && r.known_pct < 100 && <span className="muted small"> (fee known on {r.known_pct}%)</span>}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {!!c.providers.length && (
        <p className="muted small" style={{ margin: 0 }}>
          Card fees by gateway: {c.providers.slice(0, 4).map((p) => `${p.provider} ${m(p.fees)}${p.rate_known != null ? ` (${p.rate_known}%)` : ''}`).join(', ')}
        </p>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        Fees come from imported gateway payouts and courier cash-on-delivery remittances. Marketplace commission is on Channel profit; bank charges are on Fee finder.
      </p>
    </section>
  );
}
