import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// "Where you make money" (migration 941): 12 months of sales by product and customer, where the gross profit comes
// from, what sells below cost, customer dependency, and costed strategic options. Rules only.

type Pools = {
  base: string; ready: boolean; note?: string; revenue?: number; costed_share_pct?: number; typical_margin_pct?: number | null;
  products?: { name: string; revenue: number; share_pct: number; margin_pct: number | null; gross_profit: number | null }[];
  customers?: { name: string; revenue: number; share_pct: number; margin_pct: number | null }[];
  findings?: string[];
  options?: { key: string; title: string; impact: number | null; assumption: string; risk: 'low' | 'medium' | 'high' }[];
};
const RISK = { low: 'Low risk', medium: 'Some risk', high: 'Risk to manage' };

export default function CeoProfitPools() {
  const [d, setD] = useState<Pools | null>(null);
  const [more, setMore] = useState(false);
  useEffect(() => { rpc<Pools>('analytics', 'ceo_profit_pools').then(setD).catch(() => setD(null)); }, []);
  if (!d) return null;
  if (!d.ready) return <section className="card" aria-label="Where you make money"><h2 style={{ marginTop: 0 }}>Where you make money</h2><p className="muted">{d.note}</p></section>;

  return (
    <section className="card" aria-label="Where you make money">
      <div className={c.sectionHead}>
        <h2>Where you make money</h2>
        <span className="muted small">{money(d.revenue, d.base)} of sales in 12 months{d.costed_share_pct !== undefined ? ` · ${d.costed_share_pct}% with a known cost` : ''}</span>
      </div>
      {d.findings && d.findings.length > 0 && <ul style={{ margin: '8px 0', paddingLeft: 18 }}>{d.findings.map((f) => <li key={f}>{f}</li>)}</ul>}
      {d.options && d.options.length > 0 && (
        <>
          <h3 style={{ margin: '12px 0 4px' }}>Strategic options</h3>
          <ol className={c.opps}>
            {d.options.map((o, i) => (
              <li key={o.key} className={c.opp}>
                <span className={c.rank}>{i + 1}</span>
                <div>
                  <p className={c.oppTitle}>{o.title}</p>
                  <p className={c.oppText}>{o.assumption}</p>
                  <p className={c.oppMeta}>{RISK[o.risk]}</p>
                </div>
                <div className={c.money}>{o.impact !== null ? <><strong>{money(o.impact, d.base)}</strong><span>a year</span></> : null}</div>
                <div />
              </li>
            ))}
          </ol>
        </>
      )}
      <p className="muted small" style={{ margin: '8px 0' }}>
        <button type="button" className="link" onClick={() => setMore(!more)}>{more ? 'Hide' : 'Show'} products and customers</button>
      </p>
      {more && (
        <div className="stack">
          <div className={c.tableBox}>
            <table>
              <caption className="sr-only">Top products by sales</caption>
              <thead><tr><th>Product</th><th className="num">Sales</th><th className="num">Share</th><th className="num">Margin</th></tr></thead>
              <tbody>{(d.products || []).map((p) => (
                <tr key={p.name}><td className="wrap">{p.name}</td><td className="num">{money(p.revenue, d.base)}</td><td className="num">{p.share_pct}%</td>
                  <td className="num">{p.margin_pct === null ? <span className="muted">No cost</span> : `${p.margin_pct}%`}</td></tr>
              ))}</tbody>
            </table>
          </div>
          <div className={c.tableBox}>
            <table>
              <caption className="sr-only">Top customers by sales</caption>
              <thead><tr><th>Customer</th><th className="num">Sales</th><th className="num">Share</th><th className="num">Margin on costed items</th></tr></thead>
              <tbody>{(d.customers || []).map((p) => (
                <tr key={p.name}><td className="wrap">{p.name}</td><td className="num">{money(p.revenue, d.base)}</td><td className="num">{p.share_pct}%</td>
                  <td className="num">{p.margin_pct === null ? <span className="muted">No cost</span> : `${p.margin_pct}%`}</td></tr>
              ))}</tbody>
            </table>
          </div>
        </div>
      )}
    </section>
  );
}
