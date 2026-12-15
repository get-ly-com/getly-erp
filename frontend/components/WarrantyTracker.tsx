import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compactMoney, count } from '@/lib/format';

// Warranty tracker (migration 6100): units still under warranty, what warranty claims cost by product, and warranties
// ending in 30 / 60 days with the customer to call (a chance to sell an extension). Owners, admins and accountants only;
// for anyone else, before 6100 is applied, or when no warranty data exists, nothing is drawn.

type Product = {
  item_id: string | null; name: string; units: number; claims: number; open_claims: number; claim_rate: number | null;
  parts_cost: number; labour_given: number; cost: number; cost_per_claim: number | null; high: boolean;
};
type Expiring = {
  serial_id: string; item: string; serial: string; customer_id: string | null; customer: string | null; email: string | null;
  sold_on: string; warranty_end: string; days_left: number; window: 30 | 60; claims_on_unit: number; offer: string;
};
type Tracker = {
  status: 'no_data' | 'ok' | 'ending_soon' | 'high_claims'; currency: string; months: number; sentence: string;
  units_in_warranty: number; units_covered: number; ending_30: number; ending_60: number;
  claims: number; open_claims: number; claim_cost: number; parts_cost: number; labour_given: number; claim_rate: number | null;
  high_rate_pct: number; products: Product[]; expiring: Expiring[];
};

const SHOWN_PRODUCTS = 6;
const SHOWN_EXPIRING = 8;

export default function WarrantyTracker({ tenant }: { tenant?: string }) {
  const [t, setT] = useState<Tracker | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    setT(null);
    rpc<Tracker>('analytics', 'warranty_tracker').then((d) => live && setT(d)).catch(() => live && setT(null));
    return () => { live = false; };
  }, [tenant]);

  if (!t || t.status === 'no_data') return null;
  const m = (v: number) => compactMoney(Number(v) || 0, t.currency);
  const products = all ? t.products : t.products.slice(0, SHOWN_PRODUCTS);
  const expiring = all ? t.expiring : t.expiring.slice(0, SHOWN_EXPIRING);

  return (
    <section className="card stack" id="warranty" aria-label="Warranty tracker">
      <div className="section-head">
        <div>
          <h2 style={{ margin: 0 }}><NewTag />Warranty tracker</h2>
          <p className="muted" style={{ margin: 0 }}>{t.sentence}</p>
        </div>
      </div>

      <div className="grid" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 12 }}>
        <div><span className="stat-label">Under warranty now</span><div className="stat-value">{count(t.units_in_warranty)}</div></div>
        <div><span className="stat-label">Ending in 30 days</span><div className="stat-value" style={t.ending_30 ? { color: 'var(--warn)' } : undefined}>{count(t.ending_30)}</div></div>
        <div><span className="stat-label">Ending in 60 days</span><div className="stat-value">{count(t.ending_60)}</div></div>
        <div>
          <span className="stat-label">Claims, last {t.months} months</span>
          <div className="stat-value">{count(t.claims)}{t.claim_rate != null ? <span className="muted small"> ({t.claim_rate}% of covered units)</span> : null}</div>
        </div>
        <div>
          <span className="stat-label">Claim cost</span>
          <div className="stat-value">{m(t.claim_cost)}</div>
          <span className="muted small">{m(t.parts_cost)} parts{t.labour_given > 0 ? `, ${m(t.labour_given)} labour given` : ''}</span>
        </div>
      </div>

      {!!t.products.length && (
        <div>
          <h3 style={{ margin: '4px 0' }}>Claims by product</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Product</th><th className="num">Covered units</th><th className="num">Claims</th><th className="num">Claim rate</th><th className="num">Cost</th></tr></thead>
              <tbody>
                {products.map((p) => (
                  <tr key={p.item_id || p.name}>
                    <td>{p.name}{p.high ? <span style={{ color: 'var(--bad)' }}> · high claim rate</span> : null}</td>
                    <td className="num">{count(p.units)}</td>
                    <td className="num">{count(p.claims)}{p.open_claims ? <span className="muted small"> ({p.open_claims} open)</span> : null}</td>
                    <td className="num">{p.claim_rate != null ? `${p.claim_rate}%` : '—'}</td>
                    <td className="num">{m(p.cost)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small" style={{ margin: '4px 0 0' }}>
            Claim rate is claims divided by units whose warranty ran in the last {t.months} months. A product is flagged at {t.high_rate_pct}% with 3 or more claims. Cost is parts used plus labour that was not charged.
          </p>
        </div>
      )}

      {!!t.expiring.length && (
        <div>
          <h3 style={{ margin: '4px 0' }}>Ending soon: offer an extension</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Customer</th><th>Product</th><th>Warranty ends</th><th>Suggestion</th></tr></thead>
              <tbody>
                {expiring.map((e) => (
                  <tr key={e.serial_id}>
                    <td>{e.customer || 'Customer not recorded'}{e.email ? <> · <a href={`mailto:${e.email}`}>{e.email}</a></> : null}</td>
                    <td>{e.item} <span className="muted small">{e.serial}</span></td>
                    <td>{formatDate(e.warranty_end)} <span className="muted small">({e.days_left} {e.days_left === 1 ? 'day' : 'days'})</span></td>
                    <td className="muted small">{e.offer}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {(t.products.length > SHOWN_PRODUCTS || t.expiring.length > SHOWN_EXPIRING) && (
        <button type="button" className="link" onClick={() => setAll(!all)}>{all ? 'Show less' : 'Show all'}</button>
      )}
    </section>
  );
}
