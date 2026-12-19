import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead, SortTh, useSort } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function Margins() {
  return <AppShell><MarginsApp /></AppShell>;
}

type By = 'product' | 'customer' | 'region' | 'cost_centre';
type Row = { key: string; label: string; revenue: number; cost: number; margin: number; margin_pct: number | null; invoices: number; estimated: boolean };
type Report = { by: By; from: string; to: string; currency: string; rows: Row[];
  totals: { revenue: number; cost: number; margin: number; margin_pct: number | null; groups: number } };

const BY_OPTIONS: { id: By; label: string }[] = [
  { id: 'product', label: 'By product' },
  { id: 'customer', label: 'By customer' },
  { id: 'region', label: 'By region' },
  { id: 'cost_centre', label: 'By cost centre' },
];
const LOW_MARGIN_PCT = 20;
const EST_TIP = "No cost of sales was posted for some of these invoices, so cost uses the product's cost today.";

const yearStart = () => `${today().slice(0, 4)}-01-01`;
const pct = (v: number | null | undefined) => (v === null || v === undefined ? '—' : `${Number(v).toFixed(1)}%`);
const pctColour = (v: number | null | undefined) => {
  if (v === null || v === undefined) return undefined;
  if (Number(v) < 0) return 'var(--danger, #c0392b)';
  if (Number(v) < LOW_MARGIN_PCT) return 'var(--warn, #b7791f)';
  return undefined;
};

function MarginsApp() {
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [by, setBy] = useState<By>('product');
  const [data, setData] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setData(await rpc<Report>('accounting', 'margin_analysis', { p_from: from, p_to: to, p_by: by }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [from, to, by]);

  const rows = data?.rows || [];
  const { sorted, sort, toggle } = useSort(rows, (r: Row, key: string) => (r as any)[key], { key: 'margin', dir: 'desc' });
  const regionUnset = data?.by === 'region' && rows.length > 0 && rows.every((r) => r.label === 'Not set');

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Profit margins" line="See what you make on each sale. Pick a period and how to group it." />

      <div className="card">
        <div className="report-filters">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <FilterPills<By> label="Group margins" value={by} options={BY_OPTIONS} onChange={setBy} />
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {!data ? (!error && <SkeletonTable rows={5} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="stat-label">Sales</span><span className="stat-value">{money(data.totals.revenue)}</span></div>
            <div className="card"><span className="stat-label">Cost of sales</span><span className="stat-value">{money(data.totals.cost)}</span></div>
            <div className="card"><span className="stat-label">Margin</span><span className="stat-value">{money(data.totals.margin)}</span></div>
            <div className="card"><span className="stat-label">Margin %</span>
              <span className="stat-value" style={{ color: pctColour(data.totals.margin_pct) }}>{pct(data.totals.margin_pct)}</span></div>
          </div>

          {regionUnset && (
            <div className="card" role="note"><p className="muted">Set each customer's region in Accounting → Operating segments → Set defaults.</p></div>
          )}

          {rows.length === 0 ? (
            <div className="card">
              <EmptyState icon="item" title="No sales in this period" line="Margins show once invoices are sent in the dates you picked." />
            </div>
          ) : (
            <div className="card table-wrap" aria-live="polite">
              <table>
                <thead>
                  <tr>
                    <SortTh sortKey="label" sort={sort} onSort={toggle}>Name</SortTh>
                    <SortTh sortKey="revenue" sort={sort} onSort={toggle} numeric>Sales</SortTh>
                    <SortTh sortKey="cost" sort={sort} onSort={toggle} numeric>Cost</SortTh>
                    <SortTh sortKey="margin" sort={sort} onSort={toggle} numeric>Margin</SortTh>
                    <SortTh sortKey="margin_pct" sort={sort} onSort={toggle} numeric>Margin %</SortTh>
                    <SortTh sortKey="invoices" sort={sort} onSort={toggle} numeric>Invoices</SortTh>
                  </tr>
                </thead>
                <tbody>
                  {sorted.map((r) => (
                    <tr key={r.key}>
                      <td>
                        {r.label}
                        {r.estimated && <> <span className="badge pending" title={EST_TIP} aria-label={EST_TIP}>est.</span></>}
                      </td>
                      <td className="num">{money(r.revenue)}</td>
                      <td className="num">{money(r.cost)}</td>
                      <td className="num">{money(r.margin)}</td>
                      <td className="num" style={{ color: pctColour(r.margin_pct) }}>{pct(r.margin_pct)}</td>
                      <td className="num">{r.invoices}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <p className="muted">Sales are invoices sent, part-paid or paid, before tax. Credit notes issued in the period are taken off, spread over their invoice's lines.</p>
        </>
      )}
    </div>
  );
}
