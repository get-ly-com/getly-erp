import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { BarChart } from '@/components/ui/DataViz';
import styles from '@/styles/inventory.module.css';
import { expiryBadge } from '@/components/LotsPanel';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function Expiry() {
  return <AppShell><ExpiryApp /></AppShell>;
}

type Bucket = { count: number; value: number };
type Row = { id: string; lot_number: string; expiry_date: string; quantity: number; item: string; sku: string | null;
  unit: string; value: number; days_left: number; location: string | null };
type Data = { days: number; expired: Bucket; d30: Bucket; d60: Bucket; d90: Bucket; lots: Row[]; tracked_items: number };

const WINDOWS = [30, 60, 90];

function ExpiryApp() {
  const [days, setDays] = useState(90);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('inventory', 'expiring_lots', { p_days: days }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [days]);

  useEffect(() => { load(); }, [load]);

  const q = search.trim().toLowerCase();
  const lots = (data?.lots || []).filter((row) => !q || `${row.item} ${row.sku || ''} ${row.lot_number} ${row.location || ''}`.toLowerCase().includes(q));
  const expired = lots.filter((row) => row.days_left < 0);
  const soon = lots.filter((row) => row.days_left >= 0);

  const table = (rows: Row[]) => (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Item</th><th className={styles.hideSm}>Lot</th><th>Expiry</th><th className={styles.hideMd}>Where</th><th className={`num ${styles.hideSm}`}>On hand</th><th className="num">Value</th></tr></thead>
        <tbody>
          {rows.map((row) => {
            const badge = expiryBadge(row.days_left);
            return (
              <tr key={row.id}>
                <td>{row.item}{row.sku && <span className="muted small" style={{ display: 'block' }}>{row.sku}</span>}</td>
                <td className={styles.hideSm}>{row.lot_number}</td>
                <td>{formatDate(row.expiry_date)} <span className={`badge ${badge.tone}`}>{badge.word}</span></td>
                <td className={styles.hideMd}>{row.location || <span className="muted">Any</span>}</td>
                <td className={`num ${styles.hideSm}`}>{row.quantity} <span className="muted small">{row.unit}</span></td>
                <td className="num">{money(row.value)}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Expiry dates" line="Stock that has expired or will soon, lot by lot, so you can sell it first, mark it down or write it off." />
      <InventoryNav />
      <ErrorNotice title="Could not load expiry dates" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${lots.length} ${lots.length === 1 ? 'lot' : 'lots'} shown` : 'Loading lots'}</p>

      {!data ? <SkeletonStats count={4} /> : (
        <>
          <Attention tone={data.expired.count ? 'bad' : 'warn'} clear="Nothing has expired and nothing expires in the next 30 days." points={[
            data.expired.count > 0 && { label: `${money(data.expired.value)} of expired stock is still on the shelf (${data.expired.count} ${data.expired.count === 1 ? 'lot' : 'lots'}). Write it off or return it.` },
            data.d30.count > 0 && { label: `${money(data.d30.value)} expires in the next 30 days. Sell it first or mark it down.` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Expired, still in stock" value={money(data.expired.value)} tone={data.expired.count ? 'bad' : 'good'} note={`${data.expired.count} lot${data.expired.count === 1 ? '' : 's'}`} />
            <Stat label="Next 30 days" value={money(data.d30.value)} tone={data.d30.count ? 'warn' : undefined} note={`${data.d30.count} lot${data.d30.count === 1 ? '' : 's'}`} />
            <Stat label="31 to 60 days" value={money(data.d60.value)} note={`${data.d60.count} lot${data.d60.count === 1 ? '' : 's'}`} />
            <Stat label="61 to 90 days" value={money(data.d90.value)} note={`${data.d90.count} lot${data.d90.count === 1 ? '' : 's'}`} />
          </div>
          {(data.expired.value + data.d30.value + data.d60.value + data.d90.value) > 0 && (
            <section className="card">
              <BarChart label="Stock value by when it expires" fmt={(n) => money(n)}
                rows={[{ key: 'x', label: 'Expired', value: Number(data.expired.value) }, { key: '30', label: '0–30 days', value: Number(data.d30.value) },
                  { key: '60', label: '31–60 days', value: Number(data.d60.value) }, { key: '90', label: '61–90 days', value: Number(data.d90.value) }]}
                summary={<><b>{money(Number(data.expired.value) + Number(data.d30.value))}</b> expired or due within 30 days</>} />
            </section>
          )}
        </>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search lots" placeholder="Item, SKU, lot or place" />
        <Segmented label="Expires within" value={String(days)} onChange={(v) => setDays(Number(v))}
          options={WINDOWS.map((n) => ({ value: String(n), label: `${n} days` }))} />
      </div>

      {!data ? <SkeletonTable rows={5} columns={6} /> : data.lots.length === 0 ? (
        <div className="card">
          {data.tracked_items === 0 ? (
            <EmptyState icon="inventory" title="No items tracked by lot yet" line="Open an item and choose Track lots. Goods in will then ask for the lot number and expiry date."
              action={{ label: 'Go to items', href: '/dashboard/inventory' }} />
          ) : (
            <EmptyState tone="done" icon="inventory" title="Nothing expiring soon" line={`No lots expire in the next ${data.days} days, and nothing on the shelf has expired.`} />
          )}
        </div>
      ) : lots.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No lots match" line="Try another item, lot or place." action={{ label: 'Clear filters', onClick: () => setSearch('') }} /></div>
      ) : (
        <>
          {expired.length > 0 && <><h2>Expired</h2>{table(expired)}</>}
          {soon.length > 0 && <><h2>Expiring in the next {data.days} days</h2>{table(soon)}</>}
          <p className="muted small">Values use each item&apos;s average cost. To remove expired stock, open the item and use Take out on the lot.</p>
        </>
      )}
    </div>
  );
}
