import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function NrvReview() {
  return <AppShell><Nrv /></AppShell>;
}

type Item = { id: string; sku: string | null; name: string; quantity: number; unit: string; avg_cost: number;
  stock_value: number; price: number | null; nrv_estimate: number; shortfall: number; reversible: number; original_cost: number | null };
type Writedown = { id: string; item: string; review_date: string; quantity: number; cost_before: number; nrv_per_unit: number; amount: number; reason: string };
type Reversal = { id: string; item: string; review_date: string; quantity: number; value_before: number; nrv_per_unit: number;
  cost_per_unit: number; amount: number; reason: string };

function Nrv() {
  const [pct, setPct] = useState('10');
  const [data, setData] = useState<{ items: Item[]; history: Writedown[]; reversals: Reversal[] } | null>(null);
  const [nrv, setNrv] = useState<Record<string, string>>({});
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const [view, setView] = useState<'below' | 'reversible' | 'all'>('below');
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'nrv_review', { p_cost_to_sell_pct: Number(pct || 0) }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [pct]);

  useEffect(() => { load(); }, [load]);

  const writeDown = async (item: Item) => {
    const value = Number(nrv[item.id] ?? item.nrv_estimate);
    if (!reason.trim()) { setError('Add a reason before writing stock down'); document.getElementById('nrv-reason')?.focus(); return; }
    if (!(await confirmDialog(`Write ${item.name} down to ${money(value)} a unit? This posts to Inventory Write-downs. You can reverse it later if the value recovers.`))) return;
    return run(async () => {
      try {
        const result = await rpc<any>('inventory', 'write_down_to_nrv', { p_item: item.id, p_nrv_per_unit: value, p_date: today(), p_reason: reason });
        if (result.amount > 0) toast.success(`${item.name} written down`, { detail: `${money(result.amount)} charged to Inventory Write-downs` });
        else toast.success(result.message);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const reverse = async (item: Item) => {
    const value = Number(nrv[item.id] ?? item.nrv_estimate);
    if (!reason.trim()) { setError('Add a reason before reversing a write-down'); document.getElementById('nrv-reason')?.focus(); return; }
    if (!(await confirmDialog(`Reverse the write-down on ${item.name}? This posts a credit to Inventory Write-downs.`))) return;
    return run(async () => {
      try {
        const result = await rpc<any>('inventory', 'reverse_nrv_writedown', { p_item: item.id, p_nrv_per_unit: value, p_date: today(), p_reason: reason });
        if (result.amount > 0) toast.success(`${item.name} write-down reversed`, { detail: `${money(result.amount)} credited to Inventory Write-downs` });
        else toast.success(result.message);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className={`stack ${styles.screen}`}><InventoryNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={6} columns={6} />}</div>;
  }

  const below = data.items.filter((i) => i.shortfall > 0);
  const reversible = data.items.filter((i) => Number(i.reversible) > 0);
  const q = search.trim().toLowerCase();
  const shown = data.items.filter((i) => (view === 'all' || (view === 'below' ? i.shortfall > 0 || Number(i.reversible) > 0 : Number(i.reversible) > 0))
    && (!q || `${i.name} ${i.sku || ''}`.toLowerCase().includes(q)));
  const total = below.reduce((s, i) => s + Number(i.shortfall), 0);
  const writtenDown = data.history.reduce((s, w) => s + Number(w.amount || 0), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <InventoryNav />
      <div className="page-head">
        <div>
          <h1>Net realisable value</h1>
          <p className="muted">IAS 2: stock is carried at the lower of cost and net realisable value (what it will sell for, less the costs to sell it).</p>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'item' : 'items'} shown</p>

      <Attention tone="bad" clear="No item is worth less than it cost." points={[
        below.length > 0 && { label: `${below.length} ${below.length === 1 ? 'item is' : 'items are'} worth less than cost, ${money(total)} short. Write ${below.length === 1 ? 'it' : 'them'} down before you close the period.`, action: 'Show', onClick: () => setView('below') },
        reversible.length > 0 && { label: `${reversible.length} earlier write-down${reversible.length === 1 ? '' : 's'} can be reversed`, action: 'Show', onClick: () => setView('reversible') }
      ]} />
      <div className={styles.statRow}>
        <Stat label="Shortfall below cost" value={money(total)} tone={total > 0 ? 'bad' : 'good'} note={`${below.length} items`} />
        <Stat label="Written down so far" value={money(writtenDown)} note={`${data.history.length} write-downs`} />
        <Stat label="Reversible" value={reversible.length} note="Value has recovered" />
      </div>

      <div className="card">
        <div className={styles.toolbar}>
          <label>Costs to sell (% of price)<input type="number" inputMode="decimal" min="0" max="100" step="1" value={pct} onChange={(e) => setPct(e.target.value)} /></label>
          <label>Reason for write-downs<input id="nrv-reason" maxLength={500} placeholder="e.g. Old packaging, selling at clearance prices" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
        </div>
        <div className={styles.toolbar} style={{ marginTop: 'var(--s-3)' }}>
          <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name or SKU" />
          <Segmented label="Show" value={view} onChange={setView} options={[
            { value: 'below', label: `Below cost ${below.length}` },
            { value: 'reversible', label: `Reversible ${reversible.length}` },
            { value: 'all', label: `All ${data.items.length}` }
          ]} />
        </div>
      </div>

      <div className="card table-wrap">
        {shown.length === 0 ? (
          q || view === 'reversible' ? <EmptyState compact icon="search" title="No items match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setView('all'); } }} />
          : <EmptyState compact tone="done" icon="inventory" title="Nothing to write down" line="Show all items to set a value for any item by hand, for example damaged or obsolete stock." action={{ label: 'Show all items', onClick: () => setView('all') }} />
        ) : (
          <table>
            <thead><tr><th>Item</th><th className={`num ${styles.hideSm}`}>On hand</th><th className={`num ${styles.hideSm}`}>Cost / unit</th><th className={`num ${styles.hideMd}`}>Price</th><th className="num">NRV / unit</th><th className="num">Shortfall</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((i) => {
                const value = nrv[i.id] ?? String(i.nrv_estimate);
                const gap = Math.max(Number(i.stock_value) - Number(value || 0) * i.quantity, 0);
                const back = Number(i.reversible) > 0 && i.original_cost !== null
                  ? Math.min(Math.max(Math.min(Number(value || 0), Number(i.original_cost)) * i.quantity - Number(i.stock_value), 0), Number(i.reversible)) : 0;
                return (
                  <tr key={i.id}>
                    <td>{i.name} {i.sku && <span className="muted">{i.sku}</span>}</td>
                    <td className={`num ${styles.hideSm}`}>{i.quantity} {i.unit}</td>
                    <td className={`num ${styles.hideSm}`}>{money(i.avg_cost)}</td>
                    <td className={`num ${styles.hideMd}`}>{i.price === null ? '—' : money(i.price)}</td>
                    <td className="num"><input aria-label={`NRV per unit for ${i.name}`} type="number" inputMode="decimal" min="0" step="any" style={{ width: 96 }} value={value} onChange={(e) => setNrv({ ...nrv, [i.id]: e.target.value })} /></td>
                    <td className="num">{money(gap)}{gap > 0 && <span className="sr-only"> below cost</span>}</td>
                    <td className="num">
                      {back > 0
                        ? <button type="button" className="ghost small" disabled={busy} title={`Up to ${money(i.reversible)}, capped at original cost ${money(i.original_cost ?? 0)} a unit`} onClick={() => reverse(i)}>Reverse {money(back)}</button>
                        : <button type="button" className="small" disabled={busy || gap <= 0} aria-label={`Write down ${i.name}`} onClick={() => writeDown(i)}>Write down</button>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      {data.history.length > 0 && (
        <div className="card table-wrap">
          <h2>Write-downs</h2>
          <table>
            <thead><tr><th>Date</th><th>Item</th><th className={`num ${styles.hideSm}`}>Qty</th><th className={`num ${styles.hideMd}`}>Cost before</th><th className={`num ${styles.hideMd}`}>NRV / unit</th><th className="num">Write-down</th><th className={styles.hideSm}>Reason</th></tr></thead>
            <tbody>
              {data.history.map((w) => (
                <tr key={w.id}>
                  <td>{formatDate(w.review_date)}</td><td>{w.item}</td><td className={`num ${styles.hideSm}`}>{w.quantity}</td>
                  <td className={`num ${styles.hideMd}`}>{money(w.cost_before)}</td><td className={`num ${styles.hideMd}`}>{money(w.nrv_per_unit)}</td>
                  <td className="num">{money(w.amount)}</td><td className={`muted ${styles.hideSm}`}>{w.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {(data.reversals || []).length > 0 && (
        <div className="card table-wrap">
          <h2>Reversals</h2>
          <p className="muted">When net realisable value recovers, earlier write-downs are reversed, never above original cost.</p>
          <table>
            <thead><tr><th>Date</th><th>Item</th><th className={`num ${styles.hideSm}`}>Qty</th><th className={`num ${styles.hideMd}`}>Value before</th><th className={`num ${styles.hideMd}`}>NRV / unit</th><th className={`num ${styles.hideMd}`}>Cost cap / unit</th><th className="num">Reversed</th><th className={styles.hideSm}>Reason</th></tr></thead>
            <tbody>
              {data.reversals.map((r) => (
                <tr key={r.id}>
                  <td>{formatDate(r.review_date)}</td><td>{r.item}</td><td className={`num ${styles.hideSm}`}>{r.quantity}</td>
                  <td className={`num ${styles.hideMd}`}>{money(r.value_before)}</td><td className={`num ${styles.hideMd}`}>{money(r.nrv_per_unit)}</td>
                  <td className={`num ${styles.hideMd}`}>{money(r.cost_per_unit)}</td><td className="num">{money(r.amount)}</td><td className={`muted ${styles.hideSm}`}>{r.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
