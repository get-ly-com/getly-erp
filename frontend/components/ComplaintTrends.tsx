import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Complaint trends (migration 6460): support tickets, low shop reviews and product disputes by product, reason and month,
// with complaints per 100 units sold and a warning for products whose complaints are rising. Owners, admins and
// accountants only; for anyone else, or before 6460 is applied, nothing is drawn. Returns and refunds are the returns analyzer.

type ProductRow = {
  key: string; name: string; recent: number; prior: number; units_sold: number;
  per_100_units: number | null; prior_per_100_units: number | null; flag: 'new' | 'rising' | null;
};
type Report = {
  days: number; complaints: number; prior_complaints: number; tied_to_product: number;
  by_source: { tickets: number; reviews: number; disputes: number };
  units_sold: number; per_100_units: number | null; prior_per_100_units: number | null;
  by_month: { month: string; complaints: number; units_sold: number; per_100_units: number | null }[];
  by_product: ProductRow[];
  by_reason: { reason: string; recent: number; prior: number; share_pct: number | null }[];
  rising: { key: string; name: string; kind: 'new' | 'rising'; recent: number; prior: number }[];
  thresholds: { min_recent: number; rise_factor: number; min_rise: number };
};

const rate = (v: number | null) => (v == null ? 'n/a' : v.toFixed(1));

export default function ComplaintTrends({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Report>('analytics', 'complaint_trends').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || (r.complaints === 0 && r.prior_complaints === 0)) return null;
  const change = r.complaints - r.prior_complaints;
  const maxMonth = Math.max(1, ...r.by_month.map((m) => m.complaints));

  return (
    <section className="card stack" id="complaints" aria-label="Complaint trends">
      <span><NewTag /><span className="muted">Complaint trends, last {r.days} days</span></span>
      <strong style={{ fontSize: 28 }}>{r.complaints} {r.complaints === 1 ? 'complaint' : 'complaints'}</strong>
      <p className="muted" style={{ margin: 0 }}>
        {change === 0 ? 'Same as the' : `${Math.abs(change)} ${change > 0 ? 'more' : 'fewer'} than the`} {r.days} days before ({r.prior_complaints}).{' '}
        {r.by_source.tickets} from support tickets, {r.by_source.reviews} from low shop reviews, {r.by_source.disputes} from product disputes.{' '}
        {r.per_100_units != null ? `${rate(r.per_100_units)} per 100 units sold${r.prior_per_100_units != null ? ` (was ${rate(r.prior_per_100_units)})` : ''}.` : ''}
      </p>

      {r.rising.length > 0 && (
        <div role="alert" style={{ border: '1px solid var(--warn, #b54708)', borderRadius: 6, padding: '8px 12px' }}>
          <strong>{r.rising.length === 1 ? 'One product has' : `${r.rising.length} products have`} rising complaints</strong>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {r.rising.map((p) => (
              <li key={p.key}>{p.name}: {p.recent} lately, {p.prior} before{p.kind === 'new' ? ' (new)' : ''}</li>
            ))}
          </ul>
        </div>
      )}

      {r.by_product.length > 0 && (
        <table className="table">
          <thead><tr><th>Product</th><th>Lately</th><th>Before</th><th>Per 100 sold</th></tr></thead>
          <tbody>
            {r.by_product.slice(0, 6).map((p) => (
              <tr key={p.key}>
                <td>{p.name}{p.flag ? ` (${p.flag === 'new' ? 'new' : 'rising'})` : ''}</td>
                <td>{p.recent}</td><td>{p.prior}</td><td>{rate(p.per_100_units)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {r.tied_to_product < r.complaints && (
        <p className="muted" style={{ margin: 0 }}>{r.complaints - r.tied_to_product} complaints do not name a product.</p>
      )}

      {r.by_reason.length > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Why: {r.by_reason.slice(0, 4).map((x) => `${x.reason} ${x.share_pct ?? 0}%`).join(', ')}
        </p>
      )}

      <div aria-label="Complaints by month" style={{ display: 'flex', gap: 6, alignItems: 'flex-end', height: 56 }}>
        {r.by_month.map((m) => (
          <div key={m.month} title={`${m.month}: ${m.complaints}`} style={{ flex: 1, textAlign: 'center' }}>
            <div style={{ height: Math.round((m.complaints / maxMonth) * 36), background: 'var(--warn, #b54708)', borderRadius: 2, minHeight: m.complaints ? 2 : 0 }} />
            <span className="muted" style={{ fontSize: 11 }}>{m.month.slice(5)}: {m.complaints}</span>
          </div>
        ))}
      </div>
      <p className="muted" style={{ margin: 0, fontSize: 12 }}>
        Flagged when a product has {r.thresholds.min_recent}+ complaints lately and {r.thresholds.rise_factor}x the earlier count
        (at least {r.thresholds.min_rise} more), or is new.
      </p>
    </section>
  );
}
