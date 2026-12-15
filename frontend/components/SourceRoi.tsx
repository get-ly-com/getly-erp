import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Lead source ROI (migration 6170): per lead source and per campaign over the last 12 months, from first lead through
// deals to the customer's paid invoices, margin and what the campaign cost. Rules only, no AI.
// Owners, admins and accountants only; hides until 6170 is applied, for anyone else, or when there are no leads.

type Verdict = 'pays' | 'loses' | 'no_sales' | 'cost_unknown' | 'free';
type Row = {
  key: string; label: string; leads: number; customers: number; conversion_pct: number | null; deals_won: number;
  revenue: number; margin: number | null; margin_pct: number | null; cost_known_pct: number | null;
  spend: number; cost_per_customer: number | null; roi_pct: number | null; revenue_roi_pct: number | null; verdict: Verdict;
};
type Roi = {
  currency: string; sentence: string; sources: Row[]; campaigns: Row[];
  totals: { leads: number; customers: number; revenue: number; spend: number; deals_won: number; spend_without_leads: number };
};

const VERDICT: Record<Verdict, { text: string; help: string; bad?: boolean }> = {
  pays: { text: 'Pays', help: 'Margin is more than the cost' },
  loses: { text: 'Loses money', help: 'Cost is more than it brought back', bad: true },
  no_sales: { text: 'No sales yet', help: 'Cost recorded, nobody has paid yet', bad: true },
  cost_unknown: { text: 'Margin unknown', help: 'Paid, but the stock cost of most sales is not known' },
  free: { text: 'No cost recorded', help: 'No spend is recorded against this' }
};
const SHOWN = 8;

export default function SourceRoi() {
  const [d, setD] = useState<Roi | null>(null);
  const [by, setBy] = useState<'sources' | 'campaigns'>('sources');
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Roi>('analytics', 'source_roi').then(setD).catch(() => setD(null)); }, []);
  if (!d || d.totals.leads === 0) return null;

  const cur = (v: number) => money(v, d.currency);
  const list = by === 'sources' ? d.sources : d.campaigns;
  const rows = all ? list : list.slice(0, SHOWN);

  return (
    <section className="card" id="source-roi" aria-labelledby="source-roi-title">
      <h2 id="source-roi-title" style={{ marginTop: 0 }}><NewTag />Which lead sources pay</h2>
      <p style={{ marginTop: 0 }}>{d.sentence}</p>
      <p className="muted small">
        Leads from the last 12 months, followed to the money their customers have paid. Customers you already had before the lead
        came in are not counted. Margin is shown when most of the sales have a known stock cost.
      </p>
      <p className="small">
        <b>{d.totals.leads}</b> leads · <b>{d.totals.customers}</b> paying customers · <b>{cur(d.totals.revenue)}</b> received ·{' '}
        <b>{cur(d.totals.spend)}</b> recorded marketing cost
        {d.totals.spend_without_leads > 0 && <> ({cur(d.totals.spend_without_leads)} of it on campaigns with no leads)</>}
      </p>
      <div role="tablist" aria-label="Group by" style={{ display: 'flex', gap: 8, marginBottom: 8 }}>
        {(['sources', 'campaigns'] as const).map((k) => (
          <button key={k} role="tab" aria-selected={by === k} className={by === k ? 'btn' : 'btn secondary'}
            onClick={() => { setBy(k); setAll(false); }}>{k === 'sources' ? 'By source' : 'By campaign'}</button>
        ))}
      </div>
      {rows.length === 0 ? <p className="muted">Nothing to show here yet.</p> : (
        <div style={{ overflowX: 'auto' }}>
          <table className="table">
            <thead>
              <tr>
                <th>{by === 'sources' ? 'Source' : 'Campaign'}</th><th>Leads</th><th>Customers</th><th>Received</th>
                <th>Margin</th><th>Cost</th><th>Return</th><th>Verdict</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => {
                const v = VERDICT[r.verdict];
                return (
                  <tr key={r.key}>
                    <td>{r.label}</td>
                    <td>{r.leads}</td>
                    <td title={r.conversion_pct != null ? `${r.conversion_pct}% of leads` : undefined}>{r.customers}</td>
                    <td>{cur(r.revenue)}</td>
                    <td>{r.margin != null ? `${cur(r.margin)} (${r.margin_pct}%)` : <span className="muted" title="Most sales have no known stock cost">-</span>}</td>
                    <td>{r.spend > 0 ? cur(r.spend) : <span className="muted">-</span>}</td>
                    <td title={r.roi_pct != null ? 'Margin after cost, as a share of cost' : 'Revenue after cost, as a share of cost'}>
                      {r.roi_pct != null ? `${r.roi_pct}%` : r.revenue_roi_pct != null ? `${r.revenue_roi_pct}%*` : <span className="muted">-</span>}
                    </td>
                    <td className={v.bad ? 'text-danger' : undefined} title={v.help}>{v.text}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted small" style={{ marginBottom: 0 }}>* Based on revenue, because the stock cost is not known.</p>
      {list.length > SHOWN && (
        <button className="btn secondary" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${list.length}`}</button>
      )}
    </section>
  );
}
