import { useCallback, useEffect, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import { Category } from '@/components/ItemCategories';
import { useRpc } from '@/components/RetailKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { api, formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { downloadCsv } from '@/lib/csv';
import { count, monthRange } from '@/lib/format';
import styles from '@/styles/inventory.module.css';

// Opening, in, out and closing stock for a period (inventory.movement_summary, migration 8963)
type Row = {
  item_id: string; sku: string; name: string; unit: string; category: string | null; opening: number; came: number; went: number; closing: number;
  opening_value: number | null; in_value: number | null; out_value: number | null; value_change: number | null; closing_value: number | null;
};
type Data = { from: string; to: string; location_id: string | null; items: Row[]; totals: Omit<Row, 'item_id' | 'sku' | 'name' | 'unit' | 'category'> };

export default function MovementSummary() {
  return <AppShell><SummaryApp /></AppShell>;
}

// Figures are kept with the filters they were made for, so old ones never show under new dates
function useSummary(from: string, to: string, place: string, category: string) {
  const key = JSON.stringify({ p_from: from, p_to: to, p_location: place || null, p_category: category || null });
  const [result, setResult] = useState<{ key: string; data: Data | null; error: string } | null>(null);
  const latest = useRef('');
  const reload = useCallback(async () => {
    if (!from || !to) return;
    const keep = (data: Data | null, error: string) => { if (latest.current === key) setResult({ key, data, error }); };
    latest.current = key;
    try { keep(await rpc<Data>('inventory', 'movement_summary', JSON.parse(key)), ''); } catch (err: any) { keep(null, err.message); }
  }, [key]);
  useEffect(() => { reload(); }, [reload]);
  const current = result?.key === key ? result : null;
  return { data: current?.data || null, error: current?.error || '', reload };
}

function SummaryApp() {
  const [[from, to], setDates] = useState<[string, string]>(monthRange());
  const [place, setPlace] = useState('');
  const [category, setCategory] = useState('');
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'moved' | 'all'>('moved');
  const [places, setPlaces] = useState<any[]>([]);
  const { data: categories } = useRpc<Category[]>('inventory', 'categories_overview');
  const { data, error, reload } = useSummary(from, to, place, category);

  useEffect(() => { api.get('/api/inventory/locations').then(setPlaces).catch(() => setPlaces([])); }, []);

  const q = search.trim().toLowerCase();
  const matching = (data?.items || []).filter((row) => !q || `${row.name} ${row.sku}`.toLowerCase().includes(q));
  const moved = matching.filter((row) => Number(row.came) || Number(row.went) || Number(row.value_change));
  const rows = show === 'moved' ? moved : matching;
  const values = !place;
  const corrected = values && rows.some((row) => Number(row.value_change));
  const categoryName = (categories || []).find((row) => row.id === category)?.path;
  const placeName = places.find((row) => row.id === place)?.name || 'All places';
  const t = data?.totals;

  const download = () => downloadCsv(`stock-movement-${from}-to-${to}.csv`, [
    ['SKU', 'Item', 'Category', 'Unit', 'Opening', 'In', 'Out', 'Closing', ...(values ? ['Opening value', 'Value in', 'Value out', 'Cost corrections', 'Closing value'] : [])],
    ...rows.map((row) => [row.sku, row.name, row.category || '', row.unit, row.opening, row.came, row.went, row.closing,
      ...(values ? [row.opening_value || 0, row.in_value || 0, row.out_value || 0, row.value_change || 0, row.closing_value || 0] : [])])
  ]);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Movement summary" line="What you started with, what came in, what went out and what was left, for any period." />
      <div className="no-print"><InventoryNav /></div>
      {/* Ten columns need the wide side of the paper */}
      <style>{'@media print { @page { size: A4 landscape; } }'}</style>
      <p>{from && to ? `${formatDate(from)} to ${formatDate(to)}` : 'Choose both dates'} · {placeName}{categoryName ? ` · ${categoryName}` : ''}{q ? ` · matching “${search.trim()}”` : ''}</p>
      <div className={`${styles.toolbar} no-print`}>
        <label>From<input type="date" max={to || undefined} value={from} onChange={(e) => setDates([e.target.value, to])} /></label>
        <label>To<input type="date" min={from || undefined} value={to} onChange={(e) => setDates([from, e.target.value])} /></label>
        {places.length > 1 && <label>Place
          <select value={place} onChange={(e) => setPlace(e.target.value)}>
            <option value="">All places</option>
            {places.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
          </select>
        </label>}
        {(categories || []).length > 0 && <label>Category
          <select value={category} onChange={(e) => setCategory(e.target.value)}>
            <option value="">All categories</option>
            {(categories || []).map((row) => <option key={row.id} value={row.id}>{row.path}</option>)}
          </select>
        </label>}
        <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name or SKU" />
      </div>
      <div className="row-actions no-print" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <div className="row-actions">
          <button type="button" className="small" onClick={() => setDates(monthRange())}>This month</button>
          <button type="button" className="small" onClick={() => setDates(monthRange(-1))}>Last month</button>
        </div>
        <div className="row-actions">
          <button type="button" disabled={!rows.length} onClick={() => window.print()}>Print or save as PDF</button>
          <button type="button" disabled={!rows.length} onClick={download}>Download CSV</button>
        </div>
      </div>
      <ErrorNotice title="Could not load the summary" message={error} onRetry={reload} />
      {!data || !t ? !error && <><SkeletonStats count={4} /><SkeletonTable rows={8} columns={6} /></> : (
        <>
          <div className={styles.statRow}>
            <Stat label="Opening stock" value={values ? money(t.opening_value || 0) : count(t.opening)} note={values ? `${count(t.opening)} units at cost` : `units at ${placeName}`} />
            <Stat label="Came in" value={values ? money(t.in_value || 0) : count(t.came)} note={values ? `${count(t.came)} units` : 'units, with moves from other places'} />
            <Stat label="Went out" value={values ? money(t.out_value || 0) : count(t.went)} note={values ? `${count(t.went)} units` : 'units, with moves to other places'} />
            <Stat label="Closing stock" value={values ? money(t.closing_value || 0) : count(t.closing)}
              note={values ? `${count(t.closing)} units${Number(t.value_change) ? `, after ${money(t.value_change || 0)} of cost corrections` : ''}` : `units at ${placeName}`} />
          </div>
          <p className="muted">
            {values ? 'Moves between your own places are left out, because they are not stock coming in or going out.' : 'For one place, this shows units only. Stock is valued per item, not per place.'}
          </p>
          <div className="no-print"><Segmented label="Show" value={show} onChange={setShow} options={[
            { value: 'moved', label: `Items that moved ${count(moved.length)}` }, { value: 'all', label: `All ${count(matching.length)}` }]} /></div>
          {rows.length === 0 ? (
            <div className="card"><EmptyState compact icon="inventory" title="No stock moved" line="Nothing came in or went out for these filters. Try other dates." /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Opening</th><th className="num">In</th><th className="num">Out</th><th className="num">Closing</th>
                  {values && <><th className={`num ${styles.screenMd}`}>Opening value</th><th className={`num ${styles.screenSm}`}>Value in</th><th className={`num ${styles.screenSm}`}>Value out</th>{corrected && <th className={`num ${styles.screenMd}`}>Cost corrections</th>}<th className="num">Closing value</th></>}</tr></thead>
                <tbody>
                  {rows.map((row) => (
                    <tr key={row.item_id}>
                      <td className="wrap">{row.name}<div className="muted small">{row.sku} · {row.unit}{row.category ? ` · ${row.category}` : ''}</div></td>
                      <td className="num">{count(row.opening)}</td>
                      <td className="num">{Number(row.came) ? `+${count(row.came)}` : '—'}</td>
                      <td className="num">{Number(row.went) ? `−${count(row.went)}` : '—'}</td>
                      <td className="num"><strong>{count(row.closing)}</strong></td>
                      {values && <><td className={`num ${styles.screenMd}`}>{money(row.opening_value || 0)}</td><td className={`num ${styles.screenSm}`}>{money(row.in_value || 0)}</td>
                        <td className={`num ${styles.screenSm}`}>{money(row.out_value || 0)}</td>{corrected && <td className={`num ${styles.screenMd}`}>{Number(row.value_change) ? money(row.value_change || 0) : '—'}</td>}<td className="num"><strong>{money(row.closing_value || 0)}</strong></td></>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
