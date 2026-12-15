import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Supplier reject rate (migration 7120): goods rejected or damaged at goods-in over the last 90 days, by supplier and item,
// with the money and the reason. Anyone who may see purchasing; for anyone else, before 7120 is applied, or when nothing
// was rejected, nothing is drawn.

type Reason = 'damaged' | 'expired' | 'wrong_item' | 'quality' | 'other' | 'no_reason';
type Supplier = {
  vendor_id: string; name: string; deliveries: number; bad_deliveries: number; received: number; rejected: number;
  rate: number; value: number; prev_rate: number | null; change: number | null; top_reason: Reason | null;
  example_reason: string | null; flag: 'high' | 'rising' | null;
};
type Item = {
  vendor_id: string; supplier: string; item: string; deliveries: number; received: number; rejected: number;
  rate: number; value: number; top_reason: Reason | null; flag: boolean;
};
type Rejects = {
  currency: string; days: number;
  summary: { deliveries: number; received: number; rejected: number; value: number; rate: number | null; flag_bar: number;
    flagged_suppliers: number; rising_suppliers: number };
  suppliers: Supplier[]; items: Item[]; reasons: { reason: Reason; rejected: number; value: number }[];
};

const REASON: Record<Reason, string> = {
  damaged: 'Damaged', expired: 'Expired or short-dated', wrong_item: 'Wrong item', quality: 'Quality', other: 'Other', no_reason: 'No reason given',
};
const warn = 'var(--danger, #b42318)';

export default function SupplierRejectRate() {
  const [d, setD] = useState<Rejects | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Rejects>('analytics', 'supplier_reject_rate', {}).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.summary || Number(d.summary.rejected) <= 0) return null;
  const s = d.summary;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const sups = all ? d.suppliers : d.suppliers.slice(0, 5);
  const items = d.items.filter((i) => i.flag).slice(0, 5);

  return (
    <section className="card stack" id="supplier-rejects" aria-label="Supplier reject rate">
      <span className="muted">Goods rejected on receipt, last {d.days} days</span>
      <strong style={{ fontSize: 24 }}>{s.rate ?? 0}% rejected · {m(s.value)}</strong>
      <p className="muted" style={{ margin: 0 }}>
        {Number(s.rejected).toLocaleString()} of {Number(s.received).toLocaleString()} units across {s.deliveries} deliveries.
        Flagged when a supplier rejects twice the rate of your other suppliers (5% at least) over 2+ deliveries, or is up 5 points on the 90 days before.
      </p>
      {!!d.reasons.length && (
        <p className="muted" style={{ margin: 0 }}>
          Why: {d.reasons.slice(0, 4).map((r) => `${REASON[r.reason] ?? r.reason} ${m(r.value)}`).join(', ')}
        </p>
      )}
      <table className="table">
        <thead><tr><th>Supplier</th><th>Rejected</th><th>Rate</th><th>Value</th><th>Main reason</th></tr></thead>
        <tbody>
          {sups.map((x) => (
            <tr key={x.vendor_id}>
              <td>{x.name}{x.flag && <span style={{ color: warn }}> · {x.flag === 'high' ? 'high' : 'rising'}</span>}</td>
              <td>{Number(x.rejected).toLocaleString()} / {Number(x.received).toLocaleString()}</td>
              <td style={{ color: x.flag ? warn : undefined }}>
                {x.rate}%{x.change != null && x.change !== 0 ? ` (${x.change > 0 ? '+' : ''}${x.change})` : ''}
              </td>
              <td>{m(x.value)}</td>
              <td title={x.example_reason ?? undefined}>{x.top_reason ? REASON[x.top_reason] : ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {d.suppliers.length > 5 && (
        <button type="button" className="btn btn-ghost" onClick={() => setAll(!all)}>
          {all ? 'Show fewer' : `Show all ${d.suppliers.length} suppliers`}
        </button>
      )}
      {!!items.length && (
        <p className="muted" style={{ margin: 0 }}>
          Problem items: {items.map((i) => `${i.item} from ${i.supplier} ${i.rate}% (${m(i.value)})`).join('; ')}
        </p>
      )}
    </section>
  );
}
