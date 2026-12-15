import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import StockCostDrift from '@/components/StockCostDrift';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import NegativeStockWatch from '@/components/NegativeStockWatch';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { ShareBar } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { api, money, today } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { count } from '@/lib/format';
import styles from '@/styles/inventory.module.css';

export default function Valuation() {
  return <AppShell><ValuationApp /></AppShell>;
}

function ValuationApp() {
  const [date, setDate] = useState(today());
  const [place, setPlace] = useState('');
  const [places, setPlaces] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [tries, setTries] = useState(0);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'nocost'>('all');

  useEffect(() => {
    api.get('/api/inventory/locations').then(setPlaces).catch(() => setPlaces([]));
  }, []);

  useEffect(() => {
    if (!date) return;
    setLoading(true);
    api.get(`/api/inventory/valuation?date=${date}${place ? `&location=${place}` : ''}`)
      .then((report) => {
        setData(report);
        setError('');
      })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  }, [date, place, tries]);

  const placeName = places.find((row) => row.id === place)?.name;
  const difference = data && data.ledger !== null ? Number(data.value) - Number(data.ledger) : 0;
  const biggest = data ? Math.max(1, ...data.items.map((row: any) => Number(row.value))) : 1;
  const uncosted = data ? data.items.filter((row: any) => row.unit_cost === null && Number(row.quantity) > 0).length : 0;

  const q = search.trim().toLowerCase();
  const rows: any[] = (data?.items || []).filter((row: any) => (show === 'all' || (row.unit_cost === null && Number(row.quantity) > 0))
    && (!q || `${row.name} ${row.sku} ${row.category || ''}`.toLowerCase().includes(q)));
  const byCategory: Record<string, number> = {};
  (data?.items || []).forEach((row: any) => { byCategory[row.category || 'No category'] = (byCategory[row.category || 'No category'] || 0) + Number(row.value || 0); });
  const cats = Object.entries(byCategory).sort((a, b) => b[1] - a[1]);
  const catTones = ['accent', 'good', 'warn'] as const;
  const catParts = cats.slice(0, 3).map(([label, amount], i) => ({ label, amount, tone: catTones[i] as any }));
  if (cats.length > 3) catParts.push({ label: 'Other', amount: cats.slice(3).reduce((sum, c) => sum + c[1], 0), tone: 'neutral' });
  const apart = data && data.ledger !== null && Math.round(difference * 100) !== 0;

  const download = () => downloadCsv(`stock-value-${date}${placeName ? `-${placeName}` : ''}.csv`, [
    ['SKU', 'Item', 'Category', 'Quantity', 'Unit', 'Cost each', 'Value'],
    ...data.items.map((row: any) => [row.sku, row.name, row.category, row.quantity, row.unit,
      row.unit_cost === null ? '' : Number(row.unit_cost), Number(row.value)])
  ]);

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <div>
          <h1>Stock value</h1>
          <p className="muted">What you held on a day, and what it was worth at cost.</p>
        </div>
        {data && data.items.length > 0 && <button type="button" onClick={download}>Download CSV</button>}
      </div>
      <InventoryNav />
      <StockCostDrift />
      <NegativeStockWatch />

      <div className={styles.toolbar}>
        <label>At the end of<input type="date" value={date} max={today()} onChange={(e) => setDate(e.target.value)} /></label>
        {places.length > 1 && (
          <label>Place
            <select value={place} onChange={(e) => setPlace(e.target.value)}>
              <option value="">All places</option>
              {places.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
        )}
      </div>

      <p className="muted small">
        Worked out from every stock change up to that day.
        {placeName && ` For ${placeName}, value is its share of each item's value.`}
      </p>
      <ErrorNotice title="Could not work out the stock value" message={error} onRetry={() => setTries((n) => n + 1)} />
      <p className="sr-only" role="status" aria-live="polite">{loading ? 'Working out the stock value' : data ? `Stock value ${money(data.value)}, ${rows.length} items shown` : ''}</p>

      {!data && loading && <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={5} /></>}
      {data && (
        <>
          <Attention clear="Every item has a cost and the stock value matches the books." points={[
            uncosted > 0 && { label: `${uncosted} ${uncosted === 1 ? 'item has' : 'items have'} stock but no cost, so the value is understated`, action: 'Show', onClick: () => setShow('nocost') },
            apart && { label: `Stock and the Inventory account are ${money(Math.abs(difference))} apart. Stock moves when an invoice or bill is posted, and the books use its date.` }
          ]} />
          <div className={styles.statRow} aria-busy={loading || undefined} style={{ opacity: loading ? 0.6 : 1, transition: 'opacity var(--dur-2)' }}>
            <Stat label="Stock value" value={money(data.value)} note={`${count(data.items.length)} items held`} />
            <Stat label="Units" value={count(Number(data.quantity))} tone={uncosted ? 'warn' : undefined} note={uncosted ? `${uncosted} without a cost` : 'All costed'} />
            {data.ledger !== null && (
              <Stat label="Inventory account on that day" value={money(data.ledger)} tone={apart ? 'warn' : 'good'}
                note={apart ? `${money(Math.abs(difference))} apart` : 'Matches the stock value'} />
            )}
          </div>
          {Number(data.value) > 0 && <ShareBar title="Value by category" total={Number(data.value)} fmt={(n) => money(n)} parts={catParts} />}
          {data.items.length > 0 && (
            <div className={styles.toolbar}>
              <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name, SKU or category" />
              <Segmented label="Show" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${data.items.length}` },
                { value: 'nocost', label: `No cost ${uncosted}` }
              ]} />
            </div>
          )}

          {data.items.length === 0 ? (
            <div className="card"><EmptyState compact icon="inventory" title="No stock on that day" line="Pick a later date, or add items and stock first." action={{ label: 'Show today', onClick: () => setDate(today()) }} /></div>
          ) : rows.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="No items match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Item</th><th className={styles.hideSm}>SKU</th><th className={styles.hideMd}>Category</th><th className="num">Quantity</th><th className={`num ${styles.hideSm}`}>Cost each</th><th className="num">Value</th></tr></thead>
                <tbody>
                  {rows.map((row: any) => (
                    <tr key={row.item_id}>
                      <td className="wrap"><span className={styles.itemName}>{row.name}</span></td>
                      <td className={styles.hideSm}><span className={styles.sku}>{row.sku}</span></td>
                      <td className={styles.hideMd}>{row.category ? <span className="chip">{row.category}</span> : <span className="muted">—</span>}</td>
                      <td className="num">{row.quantity} <span className="muted">{row.unit}</span></td>
                      <td className={`num ${styles.hideSm}`}>{row.unit_cost === null ? <span className="badge low">no cost</span> : money(row.unit_cost)}</td>
                      <td className="num">
                        <span className={styles.share}>
                          <span className={styles.shareTrack} aria-hidden="true"><span style={{ width: `${Math.max(0, Math.round((Number(row.value) / biggest) * 100))}%` }} /></span>
                          {money(row.value)}
                        </span>
                      </td>
                    </tr>
                  ))}
                </tbody>
                <tfoot>
                  <tr><td><strong>Total</strong></td><td className={styles.hideSm} /><td className={styles.hideMd} /><td /><td className={styles.hideSm} /><td className="num"><strong>{money(data.value)}</strong></td></tr>
                </tfoot>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
