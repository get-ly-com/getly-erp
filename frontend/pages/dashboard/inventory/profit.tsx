import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ReturnsAnalyzer from '@/components/ReturnsAnalyzer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { BarChart } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { api, money } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import styles from '@/styles/inventory.module.css';
import { RANGES, rangeDates } from '@/lib/ranges';

const margin = (profit: number, revenue: number) => (revenue ? `${Math.round((profit / revenue) * 100)}%` : '—');

// Margin as a small bar: green healthy, amber thin (under 20%), red a loss
function MarginBar({ profit, revenue }: { profit: number; revenue: number }) {
  if (!revenue) return <span className="muted">—</span>;
  const percent = Math.round((profit / revenue) * 100);
  const tone = percent < 0 ? styles.loss : percent < 20 ? styles.thin : '';
  return (
    <span className={styles.marginBar}>
      <span className={styles.marginTrack} aria-hidden="true"><span className={tone} style={{ width: `${Math.min(100, Math.abs(percent))}%` }} /></span>
      {percent}%{percent < 0 ? ' loss' : percent < 20 ? ' thin' : ''}
    </span>
  );
}

export default function Profit() {
  return <AppShell><ProfitApp /></AppShell>;
}

function ProfitApp() {
  const account = useAccount();
  const [range, setRange] = useState('month');
  const [[from, to], setDates] = useState(rangeDates('month'));
  const [data, setData] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [tries, setTries] = useState(0);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'loss' | 'thin' | 'nocost'>('all');

  useEffect(() => {
    if (!from || !to) return;
    setLoading(true);
    api.get(`/api/inventory/profit?from=${from}&to=${to}`)
      .then((report) => {
        setData(report);
        setError('');
      })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  }, [from, to, tries]);

  const chooseRange = (id: string) => {
    setRange(id);
    if (id !== 'custom') setDates(rangeDates(id));
  };

  const items: any[] = data?.items || [];
  const pct = (row: any) => (Number(row.revenue) ? (Number(row.profit) / Number(row.revenue)) * 100 : null);
  const losses = items.filter((row) => Number(row.profit) < 0);
  const thin = items.filter((row) => { const p = pct(row); return p !== null && p >= 0 && p < 20; });
  const noCost = items.filter((row) => Number(row.revenue) > 0 && !Number(row.cost));
  const q = search.trim().toLowerCase();
  const rows = items.filter((row) => (show === 'all' || (show === 'loss' ? Number(row.profit) < 0 : show === 'nocost' ? noCost.includes(row) : thin.includes(row)))
    && (!q || `${row.name} ${row.sku}`.toLowerCase().includes(q)));
  const top = [...items].sort((a, b) => Number(b.profit) - Number(a.profit)).slice(0, 8);

  const download = () => downloadCsv(`product-profit-${from}-to-${to}.csv`, [
    ['SKU', 'Item', 'Sold', 'Sales', 'Cost', 'Profit', 'Margin', 'On hand', 'Stock value'],
    ...data.items.map((row: any) => [
      row.sku, row.name, Number(row.sold), Number(row.revenue), Number(row.cost), Number(row.profit),
      margin(Number(row.profit), Number(row.revenue)), row.on_hand, Number(row.stock_value)
    ])
  ]);

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <div>
          <h1>Profit by product</h1>
          <p className="muted">Which products earn the most, after what they cost you.</p>
        </div>
        {data && data.items.length > 0 && <button type="button" onClick={download}>Download CSV</button>}
      </div>
      <InventoryNav />

      <div className={styles.toolbar}>
        <label>Dates
          <select value={range} onChange={(e) => chooseRange(e.target.value)}>
            {RANGES.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
          </select>
        </label>
        {range === 'custom' && (
          <>
            <label>From<input type="date" value={from} onChange={(e) => setDates([e.target.value, to])} /></label>
            <label>To<input type="date" value={to} onChange={(e) => setDates([from, e.target.value])} /></label>
          </>
        )}
      </div>

      <p className="muted small">
        Stock items on invoices dated in this period, in your main currency before tax. Cost is each item's average cost when the
        invoice was sent. Credit notes aren't split by item, so they aren't taken off here.
      </p>

      {account?.isManager && account.tenantId && <ReturnsAnalyzer tenant={account.tenantId} />}

      <ErrorNotice title="Could not load profit" message={error} onRetry={() => setTries((n) => n + 1)} />
      <p className="sr-only" role="status" aria-live="polite">{loading ? 'Loading profit' : data ? `Gross profit ${money(data.profit)}, ${rows.length} products shown` : ''}</p>

      {!data && loading && <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></>}
      {data && (
        <>
          {items.length > 0 && (
            <Attention tone={losses.length ? 'bad' : 'warn'} clear="Every product sold at a healthy margin." points={[
              losses.length > 0 && { label: `${losses.length} sold at a loss. Check the price or the cost.`, action: 'Show', onClick: () => setShow('loss') },
              thin.length > 0 && { label: `${thin.length} with a thin margin, under 20%`, action: 'Show', onClick: () => setShow('thin') },
              noCost.length > 0 && { label: `${noCost.length} sold with no cost, so profit is overstated`, action: 'Show', onClick: () => setShow('nocost') }
            ]} />
          )}
          <div className={styles.statRow} aria-busy={loading || undefined} style={{ opacity: loading ? 0.6 : 1, transition: 'opacity var(--dur-2)' }}>
            <Stat label="Gross profit" value={money(data.profit)} tone={Number(data.profit) < 0 ? 'bad' : 'good'} note={`${margin(Number(data.profit), Number(data.revenue))} margin`} />
            <Stat label="Sales" value={money(data.revenue)} />
            <Stat label="Cost of stock sold" value={money(data.cost)} />
            <Stat label="Stock value now" value={money(data.stock_value)} />
          </div>
          {top.length > 1 && (
            <section className="card">
              <BarChart label="Gross profit by product, top 8" rows={top.map((row) => ({ key: row.item_id, label: row.name, value: Math.max(0, Number(row.profit)) }))}
                fmt={(n) => money(n)} summary={<><b>{top[0].name}</b> earns the most: {money(top[0].profit)}</>} />
            </section>
          )}
          {items.length > 0 && (
            <div className={styles.toolbar}>
              <SearchBox value={search} onChange={setSearch} label="Search products" placeholder="Name or SKU" />
              <Segmented label="Show" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${items.length}` },
                { value: 'loss', label: `Loss ${losses.length}` },
                { value: 'thin', label: `Thin ${thin.length}` },
                { value: 'nocost', label: `No cost ${noCost.length}` }
              ]} />
            </div>
          )}

          {data.items.length === 0 ? (
            <div className="card"><EmptyState compact icon="deal" title="No stock sold in these dates" line="Try a longer date range. Sales show up here once invoices with stock items are sent." action={{ label: 'This year', onClick: () => chooseRange('year') }} /></div>
          ) : rows.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="No products match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
          ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Item</th><th className={styles.hideSm}>SKU</th><th className={`num ${styles.hideSm}`}>Sold</th><th className={`num ${styles.hideSm}`}>Sales</th><th className={`num ${styles.hideMd}`}>Cost</th><th className="num">Profit</th><th className="num">Margin</th><th className={`num ${styles.hideMd}`}>On hand</th></tr></thead>
              <tbody>
                {rows.map((row: any) => (
                  <tr key={row.item_id}>
                    <td className="wrap"><span className={styles.itemName}>{row.name}</span></td>
                    <td className={styles.hideSm}><span className={styles.sku}>{row.sku}</span></td>
                    <td className={`num ${styles.hideSm}`}>{Number(row.sold)}</td>
                    <td className={`num ${styles.hideSm}`}>{money(row.revenue)}</td>
                    <td className={`num ${styles.hideMd}`}>{money(row.cost)}{Number(row.revenue) > 0 && !Number(row.cost) && <> <span className="badge low">no cost</span></>}</td>
                    <td className={`num ${Number(row.profit) < 0 ? 'late' : ''}`}><strong>{money(row.profit)}</strong></td>
                    <td className="num"><MarginBar profit={Number(row.profit)} revenue={Number(row.revenue)} /></td>
                    <td className={`num ${styles.hideMd}`}>{row.on_hand}</td>
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr>
                  <td><strong>Total</strong></td><td className={styles.hideSm} /><td className={styles.hideSm} />
                  <td className={`num ${styles.hideSm}`}><strong>{money(data.revenue)}</strong></td>
                  <td className={`num ${styles.hideMd}`}><strong>{money(data.cost)}</strong></td>
                  <td className="num"><strong>{money(data.profit)}</strong></td>
                  <td className="num"><strong>{margin(Number(data.profit), Number(data.revenue))}</strong></td>
                  <td className={styles.hideMd} />
                </tr>
              </tfoot>
            </table>
          </div>
          )}
        </>
      )}
    </div>
  );
}
