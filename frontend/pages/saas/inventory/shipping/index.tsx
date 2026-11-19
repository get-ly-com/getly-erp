import Link from 'next/link';
import { useRouter } from 'next/router';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { PickPill, call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Shipping() {
  return <AppShell><ShippingApp /></AppShell>;
}

type Filter = 'active' | 'shipped' | 'all';

function ShippingApp() {
  const router = useRouter();
  const { data, error, reload } = useProcure<any>('pick_overview');
  const [chosen, setChosen] = useState<string[]>([]);
  const [filter, setFilter] = useState<Filter>('active');
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();

  const ready: any[] = data?.ready || [];
  const lists: any[] = data?.lists || [];
  const q = search.trim().toLowerCase();
  const shownLists = lists.filter((row) => (filter === 'all' ? row.status !== 'cancelled' : filter === 'shipped' ? row.status === 'shipped' : ['open', 'picked', 'packed'].includes(row.status))
    && (!q || `${row.number} ${row.source_ref} ${row.customer} ${row.tracking_number || ''}`.toLowerCase().includes(q)));
  const activeCount = lists.filter((row) => ['open', 'picked', 'packed'].includes(row.status)).length;
  const weekAgo = new Date(Date.now() - 7 * 86400000).toISOString().slice(0, 10);
  const count = (status: string) => lists.filter((row) => row.status === status).length;
  const shippedWeek = lists.filter((row) => row.status === 'shipped' && (row.shipped_on || '') >= weekAgo).length;

  const make = (wave: boolean) => run(async () => {
    try {
      const result = await call('create_pick_lists', { p_sources: chosen.map((id) => ({ type: 'invoice', id })), p_wave: wave, p_note: null });
      setChosen([]);
      await reload();
      if (result.wave) {
        toast.success(`Wave ${result.wave.number} ready`, { detail: `${result.lists.length} orders in one walk`, action: { label: 'Open pick sheet', onClick: () => router.push(`/saas/inventory/shipping/wave/${result.wave.id}`) } });
      } else {
        toast.success(`${result.lists.length} pick ${result.lists.length === 1 ? 'list' : 'lists'} made`, { detail: result.lists.map((l: any) => `${l.number} for ${l.source_ref}`).join(', ') });
      }
    } catch (err: any) {
      toast.error('Could not make the pick lists', { detail: err.message });
    }
  });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Pick, pack and ship" line="Turn sent invoices into pick lists, walk the shelves in bin order, pack into cartons and record how each order went out." />
      <InventoryNav />
      <ErrorNotice title="Could not load shipping" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shownLists.length} pick ${shownLists.length === 1 ? 'list' : 'lists'} shown` : 'Loading'}</p>

      {!data ? <SkeletonStats count={4} /> : (
        <>
          <Attention clear="Nothing waiting: every order is picked, packed and shipped." points={[
            ready.length > 0 && { label: `${ready.length} ${ready.length === 1 ? 'order has' : 'orders have'} no pick list yet`, action: 'Choose them', onClick: () => setChosen(ready.map((row) => row.source_id)) },
            count('picked') > 0 && { label: `${count('picked')} picked, waiting to be packed`, action: 'Show', onClick: () => setFilter('active') },
            count('packed') > 0 && { label: `${count('packed')} packed, waiting to ship`, action: 'Show', onClick: () => setFilter('active') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Ready to pick" value={ready.length + count('open')} tone={ready.length + count('open') ? 'warn' : 'good'} note={`${ready.length} not started`} />
            <Stat label="To pack" value={count('picked')} />
            <Stat label="To ship" value={count('packed')} />
            <Stat label="Shipped this week" value={shippedWeek} tone="good" />
          </div>
        </>
      )}

      <div className={ops.slot}>
        <span><strong>Carrier labels: not connected.</strong> Print labels from your carrier's site for now, then type the tracking number in when you ship.</span>
        <span className="badge inactive">Coming later</span>
      </div>

      <h2>Waiting to be picked</h2>
      <p className="muted small">Sent invoices from the last {data?.days ?? 30} days with stock on them. The invoice already took the stock, so picking only moves stock if you pick from a different place.</p>
      {!data ? <SkeletonTable rows={3} columns={5} /> : ready.length === 0 ? (
        <div className="card"><EmptyState compact tone="done" icon="inventory" title="Nothing waiting" line="Every recent order is on a pick list." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th aria-label="Choose">
                  <input type="checkbox" style={{ width: 22, height: 22 }} aria-label="Choose all" checked={chosen.length === ready.length}
                    onChange={(e) => setChosen(e.target.checked ? ready.map((row) => row.source_id) : [])} />
                </th>
                <th>Invoice</th><th>Customer</th><th className={styles.hideSm}>Date</th><th className={`num ${styles.hideSm}`}>Items</th><th className="num">Units</th>
              </tr>
            </thead>
            <tbody>
              {ready.map((row) => (
                <tr key={row.source_id}>
                  <td><input type="checkbox" style={{ width: 22, height: 22 }} aria-label={`Pick ${row.source_ref}`} checked={chosen.includes(row.source_id)}
                    onChange={(e) => setChosen(e.target.checked ? [...chosen, row.source_id] : chosen.filter((id) => id !== row.source_id))} /></td>
                  <td><span className={ops.ref}>{row.source_ref}</span></td>
                  <td>{row.customer}</td>
                  <td className={styles.hideSm}>{formatDate(row.order_date)}</td>
                  <td className={`num ${styles.hideSm}`}>{row.lines}</td>
                  <td className="num">{qty(row.units)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {ready.length > 0 && (
        <div className={ops.row}>
          <button type="button" className="primary" aria-busy={busy || undefined} disabled={busy || chosen.length === 0} onClick={() => make(false)}>
            {busy ? 'Making…' : chosen.length ? `Make ${chosen.length} pick ${chosen.length === 1 ? 'list' : 'lists'}` : 'Choose orders to pick'}
          </button>
          <button type="button" disabled={busy || chosen.length < 2} onClick={() => make(true)}>Pick them together as a wave</button>
          <span className="muted small">A wave puts several orders on one walk through the shelves, then you sort them at the packing bench.</span>
        </div>
      )}

      {(data?.waves || []).filter((w: any) => w.status === 'open').length > 0 && (
        <>
          <h2>Open waves</h2>
          <div className={ops.grid3}>
            {data.waves.filter((w: any) => w.status === 'open').map((wave: any) => (
              <Link key={wave.id} className="card stat-link" href={`/saas/inventory/shipping/wave/${wave.id}`}>
                <div className="stat-label">{wave.number}{wave.note ? `: ${wave.note}` : ''}</div>
                <div className="stat-value">{wave.lists} orders</div>
                <div className="muted">{wave.open ? `${wave.open} still to pick` : 'All picked'}</div>
              </Link>
            ))}
          </div>
        </>
      )}

      <div className={ops.spread}>
        <h2 style={{ margin: 0 }}>Pick lists</h2>
      </div>
      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search pick lists" placeholder="List, order, customer or tracking" />
        <Segmented<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { value: 'active', label: `In progress ${activeCount}` },
          { value: 'shipped', label: `Shipped ${count('shipped')}` },
          { value: 'all', label: `All ${lists.filter((row) => row.status !== 'cancelled').length}` }
        ]} />
      </div>
      {!data ? <SkeletonTable rows={4} columns={6} /> : shownLists.length === 0 ? (
        <div className="card"><EmptyState compact icon="inventory" title={q ? 'No pick lists match' : 'No pick lists here'} line={q ? 'Try another word.' : 'Choose orders above to start.'}
          action={q || filter !== 'active' ? { label: 'Clear filters', onClick: () => { setSearch(''); setFilter('all'); } } : undefined} /></div>
      ) : (
        <div className={`card table-wrap ${ops.clickRow}`}>
          <table>
            <thead><tr><th>List</th><th className={styles.hideSm}>Order</th><th className={styles.hideMd}>Customer</th><th>Status</th><th className="num">Picked</th><th className={styles.hideSm}>Packed</th><th className={styles.hideSm}>Shipped</th></tr></thead>
            <tbody>
              {shownLists.map((row) => (
                <tr key={row.id} tabIndex={0} onClick={() => router.push(`/saas/inventory/shipping/${row.id}`)}
                  aria-label={`Open pick list ${row.number} for ${row.customer}`}
                  onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); router.push(`/saas/inventory/shipping/${row.id}`); } }}>
                  <td><span className={ops.ref}>{row.number}</span>{row.wave && <span className={ops.sub}>Wave {row.wave}</span>}</td>
                  <td className={styles.hideSm}>{row.source_ref}</td>
                  <td className={styles.hideMd}>{row.customer}</td>
                  <td><PickPill status={row.status} /></td>
                  <td className="num">{qty(row.picked)} of {qty(row.units)}</td>
                  <td className={`small ${styles.hideSm}`}>{Number(row.cartons) > 0 ? `${row.cartons} ${Number(row.cartons) === 1 ? 'carton' : 'cartons'}, ${qty(row.weight_kg)} kg` : <span className="muted">Not yet</span>}</td>
                  <td className={`small ${styles.hideSm}`}>{row.status === 'shipped' ? <>{row.carrier}{row.tracking_number && <span className={ops.sub}>{row.tracking_number}</span>}<span className={ops.sub}>{formatDate(row.shipped_on)}</span></> : <span className="muted">Not yet</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
