import { useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

export default function StockAging() {
  return <AppShell><AgingApp /></AppShell>;
}

type Status = 'moving' | 'slow' | 'dead' | 'excess';
type Row = {
  item_id: string; name: string; sku: string | null; unit: string; category: string | null; quantity: number; avg_cost: number; value: number;
  b30: number; b90: number; b180: number; b365: number; bover: number; bunknown: number; avg_age: number;
  last_out: string | null; last_in: string | null; out_window: number; out_year: number; cover_days: number | null; status: Status;
};
type Totals = {
  items: number; units: number; value: number; b30: number; b90: number; b180: number; b365: number; bover: number; bunknown: number;
  slow_value: number; dead_value: number; excess_value: number; slow: number; dead: number; excess: number;
};
type Data = { slow_days: number; places: { id: string; name: string }[]; totals: Totals; items: Row[] };
type Show = 'all' | Status;

const WINDOWS = ['30', '60', '90', '180'];
const STATUS_LABEL: Record<Status, string> = { moving: 'Selling', slow: 'Slow', dead: 'Not sold in a year', excess: 'Over a year of stock' };
const STATUS_BADGE: Record<Status, string> = { moving: 'done', slow: 'pending', dead: 'overdue', excess: 'pending' };
const msg = (err: unknown) => (err instanceof Error ? err.message : 'Something went wrong');

function AgingApp() {
  const [days, setDays] = useState('90');
  const [place, setPlace] = useState('');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<Show>('all');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('inventory', 'stock_aging', { p_location: place || null, p_slow_days: Number(days) }));
      setError('');
    } catch (err) {
      setError(msg(err));
    }
  }, [days, place]);
  useEffect(() => { load(); }, [load]);

  const q = search.trim().toLowerCase();
  const rows = useMemo(() => (data?.items || []).filter((r) => (show === 'all' || r.status === show)
    && (!q || `${r.name} ${r.sku || ''} ${r.category || ''}`.toLowerCase().includes(q))), [data, show, q]);
  const t = data?.totals;
  const old = t ? Number(t.b365) + Number(t.bover) : 0;

  const exportCsv = () => downloadCsv(`stock-aging-${new Date().toISOString().slice(0, 10)}.csv`, [
    ['Item', 'SKU', 'Category', 'On hand', 'Unit', 'Value', '0-30 days', '31-90 days', '91-180 days', '181-365 days', 'Over a year', 'Age unknown',
      'Average age (days)', `Out in last ${data?.slow_days} days`, 'Out in last year', 'Days of cover', 'Last out', 'Last in', 'Status'],
    ...rows.map((r) => [r.name, r.sku || '', r.category || '', r.quantity, r.unit, r.value, r.b30, r.b90, r.b180, r.b365, r.bover, r.bunknown,
      r.avg_age, r.out_window, r.out_year, r.cover_days ?? '', r.last_out ? r.last_out.slice(0, 10) : '', r.last_in ? r.last_in.slice(0, 10) : '', STATUS_LABEL[r.status]])
  ]);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Stock aging" line="How long your stock has been sitting, oldest first in first out, and which items have stopped selling. Use it to mark down, return or stop reordering.">
        {rows.length > 0 && <button type="button" onClick={exportCsv}>Export CSV</button>}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load stock aging" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${rows.length} ${rows.length === 1 ? 'item' : 'items'} shown` : 'Loading stock aging'}</p>

      {!data || !t ? <SkeletonStats count={4} /> : (
        <>
          <Attention tone={t.dead ? 'bad' : 'warn'} clear={`Everything in stock has sold in the last ${data.slow_days} days.`} points={[
            t.dead > 0 && { label: `${money(t.dead_value)} of stock has not sold in a year (${t.dead} ${t.dead === 1 ? 'item' : 'items'}). Think about a markdown, a return to the supplier or a write-down.`, action: 'Show', onClick: () => setShow('dead') },
            t.slow > 0 && { label: `${money(t.slow_value)} has not sold in the last ${data.slow_days} days (${t.slow} ${t.slow === 1 ? 'item' : 'items'}).`, action: 'Show', onClick: () => setShow('slow') },
            t.excess > 0 && { label: `${t.excess} ${t.excess === 1 ? 'item has' : 'items have'} more than a year of stock at the current rate of sale. Hold back reorders.`, action: 'Show', onClick: () => setShow('excess') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Stock at cost" value={money(t.value)} note={`${t.items} ${t.items === 1 ? 'item' : 'items'}, ${t.units} units`} />
            <Stat label="Older than 180 days" value={money(old)} tone={old > 0 ? 'warn' : 'good'} note={t.value > 0 ? `${Math.round((old / Number(t.value)) * 100)}% of the value` : undefined} />
            <Stat label={`Slow (${data.slow_days} days)`} value={money(t.slow_value)} tone={t.slow ? 'warn' : undefined} note={`${t.slow} ${t.slow === 1 ? 'item' : 'items'}`} />
            <Stat label="Not sold in a year" value={money(t.dead_value)} tone={t.dead ? 'bad' : 'good'} note={`${t.dead} ${t.dead === 1 ? 'item' : 'items'}`} />
          </div>
          {Number(t.value) > 0 && (
            <section className="card">
              <BarChart label="Stock value by age" fmt={(n) => money(n)} rows={[
                { key: '30', label: '0–30 days', value: Number(t.b30) },
                { key: '90', label: '31–90 days', value: Number(t.b90) },
                { key: '180', label: '91–180 days', value: Number(t.b180) },
                { key: '365', label: '181–365 days', value: Number(t.b365) },
                { key: 'over', label: 'Over a year', value: Number(t.bover) },
                ...(Number(t.bunknown) > 0 ? [{ key: 'unknown', label: 'No receipt on record', value: Number(t.bunknown) }] : [])
              ]} summary={<><b>{money(old)}</b> has been in stock for more than 180 days</>} />
            </section>
          )}
        </>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name, SKU or category" />
        {data && data.places.length > 1 && (
          <label>Place
            <select value={place} onChange={(e) => setPlace(e.target.value)}>
              <option value="">All places</option>
              {data.places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        )}
        <Segmented label="Slow after" value={days} onChange={setDays} options={WINDOWS.map((n) => ({ value: n, label: `${n} days` }))} />
        <Segmented label="Show" value={show} onChange={setShow} options={[
          { value: 'all', label: 'All' },
          { value: 'slow', label: `Slow ${t?.slow ?? ''}`.trim() },
          { value: 'dead', label: `A year ${t?.dead ?? ''}`.trim() },
          { value: 'excess', label: `Too much ${t?.excess ?? ''}`.trim() }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={6} columns={7} /> : data.items.length === 0 ? (
        <div className="card"><EmptyState icon="inventory" title="No stock on hand" line="Once items are in stock, this shows how long they have been sitting and which ones have stopped selling."
          action={{ label: 'Go to items', href: '/dashboard/inventory' }} /></div>
      ) : rows.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No items match" line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr>
              <th>Item</th><th className="num">On hand</th><th className="num">Value</th>
              <th className={`num ${styles.hideMd}`}>0–90 days</th><th className={`num ${styles.hideMd}`}>91–365 days</th><th className={`num ${styles.hideSm}`}>Over a year</th>
              <th className={`num ${styles.hideSm}`}>Average age</th><th className={styles.hideMd}>Last sold</th><th className={`num ${styles.hideMd}`}>Days of cover</th><th>Status</th>
            </tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.item_id}>
                  <td>{r.name}{(r.sku || r.category) && <span className="muted small" style={{ display: 'block' }}>{[r.sku, r.category].filter(Boolean).join(' · ')}</span>}</td>
                  <td className="num">{r.quantity} <span className="muted small">{r.unit}</span></td>
                  <td className="num">{money(r.value)}</td>
                  <td className={`num ${styles.hideMd}`}>{Number(r.b30) + Number(r.b90) || <span className="muted">0</span>}</td>
                  <td className={`num ${styles.hideMd}`}>{Number(r.b180) + Number(r.b365) || <span className="muted">0</span>}</td>
                  <td className={`num ${styles.hideSm}`}>{Number(r.bover) || <span className="muted">0</span>}{Number(r.bunknown) > 0 && <span className="muted small" style={{ display: 'block' }}>{r.bunknown} not dated</span>}</td>
                  <td className={`num ${styles.hideSm}`}>{r.avg_age} days</td>
                  <td className={styles.hideMd}>{r.last_out ? formatDate(r.last_out) : <span className="muted">Never</span>}</td>
                  <td className={`num ${styles.hideMd}`}>{r.cover_days != null ? r.cover_days : <span className="muted">—</span>}</td>
                  <td><span className={`badge ${STATUS_BADGE[r.status]}`}>{STATUS_LABEL[r.status]}</span></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {data && data.items.length > 0 && (
        <p className="muted small">Age is worked out first in first out: what is on hand is matched to the most recent stock that came in. Moves between places don&apos;t reset the age unless you pick a place. Values use average cost. Days of cover is on hand divided by what went out per day over the last {data.slow_days} days.</p>
      )}
    </div>
  );
}
