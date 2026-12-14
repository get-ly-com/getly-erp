import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Price Creep Alarm (migration 5330): every stock item whose supplier price rose since the purchase before,
// what it cost over the last 90 days of buying, the margin hit, and a cheaper supplier you already used.

export default function PriceRises() {
  return <AppShell><PriceRisesApp /></AppShell>;
}

type Rise = {
  item_id: string; item: string; sku: string | null; vendor_id: string; vendor: string | null;
  prev_price: number; prev_on: string; last_price: number; last_on: string; rise_pct: number;
  qty_90d: number; impact_90d: number; sell_price: number | null;
  margin_before_pct: number | null; margin_now_pct: number | null;
  cheaper_vendor: string | null; cheaper_price: number | null; cheaper_on: string | null;
};
type Report = { days: number; min_pct: number; rises: number; impact_90d: number; with_cheaper: number; items: Rise[] };

const PERIODS = [30, 90, 180, 365];
const THRESHOLDS = [3, 5, 10, 20];

function PriceRisesApp() {
  const [days, setDays] = useState(90);
  const [pct, setPct] = useState(5);
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('procure', 'price_creep', { p_days: days, p_min_pct: pct })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days, pct]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Supplier price rises</h1>
      <p className="muted">Each time a supplier charges more for an item than the time before, it shows here with what it has cost you and who sold it cheaper. Read from your purchase orders and bills, in your home currency.</p>
    </div></div>
  );
  const filters = (
    <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
      <label>Bought in the last{' '}
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{PERIODS.map((p) => <option key={p} value={p}>{p} days</option>)}</select>
      </label>
      <label>Rise of at least{' '}
        <select value={pct} onChange={(e) => setPct(Number(e.target.value))}>{THRESHOLDS.map((p) => <option key={p} value={p}>{p}%</option>)}</select>
      </label>
    </div>
  );
  if (error) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Price rises didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><InventoryNav />{head}{filters}<SkeletonTable rows={5} columns={6} /></div>;

  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {filters}
      {r.items.length === 0 ? (
        <EmptyState title="No price rises" line={`No supplier charged ${r.min_pct}% or more than the time before, on items bought in the last ${r.days} days.`} />
      ) : (
        <>
          <section className="card">
            <strong style={{ fontSize: 18 }}>{r.rises} price rise{r.rises === 1 ? '' : 's'} cost you {money(r.impact_90d)} over the last 90 days of buying.</strong>
            {r.with_cheaper > 0 && <p className="muted" style={{ margin: '6px 0 0' }}>For {r.with_cheaper} of them, another supplier you used this year was cheaper.</p>}
          </section>
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Supplier</th><th>Was</th><th>Now</th><th>Rise</th><th>Cost to you (90 days)</th><th>Your margin</th><th>Cheaper option</th></tr></thead>
            <tbody>{r.items.map((x) => (
              <tr key={`${x.item_id}-${x.vendor_id}`}>
                <td><Link href={`/dashboard/inventory?item=${x.item_id}`}>{x.item}</Link>{x.sku && <div className="muted small">{x.sku}</div>}</td>
                <td>{x.vendor || '—'}</td>
                <td>{money(x.prev_price)}<div className="muted small">{formatDate(x.prev_on)}</div></td>
                <td>{money(x.last_price)}<div className="muted small">{formatDate(x.last_on)}</div></td>
                <td><span className="badge failed">+{x.rise_pct}%</span></td>
                <td>{money(x.impact_90d)}<div className="muted small">{x.qty_90d} bought</div></td>
                <td>{x.margin_now_pct == null ? '—' : `${x.margin_before_pct}% → ${x.margin_now_pct}%`}</td>
                <td>{x.cheaper_vendor ? <>{x.cheaper_vendor} at {money(Number(x.cheaper_price))}<div className="muted small">{formatDate(String(x.cheaper_on))}</div></> : <span className="muted">None found</span>}</td>
              </tr>))}</tbody>
          </table></div>
        </>
      )}
    </div>
  );
}
