import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Supplier lead time drift (migration 6530): the real days from order to first delivery, recent against the stated or earlier
// figure, and reorder levels that stopped covering the lead time. Owners, admins and accountants only; for anyone else, or
// before 6530 is applied, or when no supplier has drifted, nothing is drawn.

type Supplier = {
  vendor_id: string; name: string; status: 'slower' | 'faster'; stated_days: number | null;
  baseline_days: number; baseline_source: 'stated' | 'history'; recent_days: number; recent_deliveries: number;
  drift_days: number; drift_pct: number | null; reorder_points_low: number;
};
type Item = {
  item_id: string; sku: string | null; name: string; vendor: string; on_hand: number; reorder_level: number;
  per_day: number; lead_days_before: number; lead_days_now: number; suggested_level: number; stock_out_risk: boolean;
};
type Drift = {
  suppliers: Supplier[]; items: Item[];
  summary: { measured: number; slower: number; faster: number; reorder_points_low: number; stock_out_risk: number };
};

const days = (n: number) => `${Number(n).toFixed(Number.isInteger(Number(n)) ? 0 : 1)} days`;

export default function SupplierLeadTimeDrift() {
  const [d, setD] = useState<Drift | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Drift>('analytics', 'supplier_lead_time_drift', {}).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || (d.summary.slower === 0 && d.summary.faster === 0)) return null;
  const shown = all ? d.suppliers : d.suppliers.slice(0, 5);

  return (
    <section className="card stack" id="lead-time" aria-label="Supplier lead time drift">
      <NewTag /><strong>Supplier lead time drift</strong>
      <p className="muted small" style={{ margin: 0 }}>
        Real days from order to first delivery over the last 90 days, against the lead time set on the supplier (or, if none is set,
        their deliveries from 3 to 12 months ago). Needs 3 recent deliveries and a gap of 2 days and 20% or more.
      </p>
      <p style={{ margin: 0 }}>
        {d.summary.slower} {d.summary.slower === 1 ? 'supplier is' : 'suppliers are'} slower than before
        {d.summary.reorder_points_low > 0 ? `, and ${d.summary.reorder_points_low} reorder ${d.summary.reorder_points_low === 1 ? 'level is' : 'levels are'} now too low` : ''}
        {d.summary.stock_out_risk > 0 ? ` (${d.summary.stock_out_risk} already below what the new lead time needs)` : ''}.
      </p>
      <table className="table">
        <thead><tr><th>Supplier</th><th>{'Expected'}</th><th>Real, last 90 days</th><th>Change</th><th>Reorder levels too low</th></tr></thead>
        <tbody>
          {shown.map((s) => (
            <tr key={s.vendor_id}>
              <td>{s.name}</td>
              <td>{days(s.baseline_days)} <span className="muted small">{s.baseline_source === 'stated' ? 'set' : 'earlier'}</span></td>
              <td>{days(s.recent_days)} <span className="muted small">({s.recent_deliveries} deliveries)</span></td>
              <td style={s.status === 'slower' ? { color: 'var(--danger, #b42318)' } : { color: 'var(--ok, #067647)' }}>
                {s.drift_days > 0 ? '+' : ''}{Number(s.drift_days).toFixed(1)} days{s.drift_pct != null ? ` (${s.drift_pct > 0 ? '+' : ''}${s.drift_pct}%)` : ''}
              </td>
              <td>{s.status === 'slower' ? s.reorder_points_low : ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {d.suppliers.length > 5 && (
        <button type="button" className="btn btn-ghost" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${d.suppliers.length}`}</button>
      )}
      {d.items.length > 0 && (
        <>
          <strong>Reorder levels to raise</strong>
          <table className="table">
            <thead><tr><th>Item</th><th>Supplier</th><th>Sells per day</th><th>Level now</th><th>Suggested level</th><th>On hand</th></tr></thead>
            <tbody>
              {d.items.slice(0, 10).map((i) => (
                <tr key={i.item_id}>
                  <td>{i.name}{i.sku ? <span className="muted small"> {i.sku}</span> : null}</td>
                  <td>{i.vendor}</td>
                  <td>{i.per_day}</td>
                  <td>{i.reorder_level}</td>
                  <td><strong>{i.suggested_level}</strong> <span className="muted small">({days(i.lead_days_now)} of sales)</span></td>
                  <td style={i.stock_out_risk ? { color: 'var(--danger, #b42318)' } : undefined}>{i.on_hand}{i.stock_out_risk ? ' low' : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small" style={{ margin: 0 }}>
            Suggested level = units sold per day (last 90 days) x the real lead time. Nothing is changed for you. Items whose level was already too low before the supplier slowed are not listed.
          </p>
        </>
      )}
    </section>
  );
}
