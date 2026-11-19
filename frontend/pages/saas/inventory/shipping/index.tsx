import Link from 'next/link';
import { useRouter } from 'next/router';
import { useState } from 'react';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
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
  const { busy, run } = useSubmit();

  const ready: any[] = data?.ready || [];
  const lists: any[] = data?.lists || [];
  const shownLists = lists.filter((row) => filter === 'all' ? row.status !== 'cancelled' : filter === 'shipped' ? row.status === 'shipped' : ['open', 'picked', 'packed'].includes(row.status));
  const weekAgo = new Date(Date.now() - 7 * 86400000).toISOString().slice(0, 10);
  const count = (status: string) => lists.filter((row) => row.status === status).length;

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
    <div className="stack">
      <PageHead title="Pick, pack and ship" line="Turn sent invoices into pick lists, walk the shelves in bin order, pack into cartons and record how each order went out." />
      <InventoryNav />
      <ErrorNotice message={error} />

      {!data ? <SkeletonStats count={4} /> : (
        <div className="stats">
          <div className="card"><div className="stat-label">Ready to pick</div><div className="stat-value">{ready.length + count('open')}</div><div className="muted">{ready.length} not started</div></div>
          <div className="card"><div className="stat-label">To pack</div><div className="stat-value">{count('picked')}</div></div>
          <div className="card"><div className="stat-label">To ship</div><div className="stat-value">{count('packed')}</div></div>
          <div className="card"><div className="stat-label">Shipped this week</div><div className="stat-value">{lists.filter((row) => row.status === 'shipped' && (row.shipped_on || '') >= weekAgo).length}</div></div>
        </div>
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
                  <input type="checkbox" style={{ width: 'auto' }} aria-label="Choose all" checked={chosen.length === ready.length}
                    onChange={(e) => setChosen(e.target.checked ? ready.map((row) => row.source_id) : [])} />
                </th>
                <th>Invoice</th><th>Customer</th><th>Date</th><th className="num">Items</th><th className="num">Units</th>
              </tr>
            </thead>
            <tbody>
              {ready.map((row) => (
                <tr key={row.source_id}>
                  <td><input type="checkbox" style={{ width: 'auto' }} aria-label={`Pick ${row.source_ref}`} checked={chosen.includes(row.source_id)}
                    onChange={(e) => setChosen(e.target.checked ? [...chosen, row.source_id] : chosen.filter((id) => id !== row.source_id))} /></td>
                  <td><span className={ops.ref}>{row.source_ref}</span></td>
                  <td>{row.customer}</td>
                  <td>{formatDate(row.order_date)}</td>
                  <td className="num">{row.lines}</td>
                  <td className="num">{qty(row.units)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {ready.length > 0 && (
        <div className={ops.row}>
          <button className="primary" disabled={busy || chosen.length === 0} onClick={() => make(false)}>
            {chosen.length ? `Make ${chosen.length} pick ${chosen.length === 1 ? 'list' : 'lists'}` : 'Choose orders to pick'}
          </button>
          <button disabled={busy || chosen.length < 2} onClick={() => make(true)}>Pick them together as a wave</button>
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
        <FilterPills<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { id: 'active', label: 'In progress', count: lists.filter((row) => ['open', 'picked', 'packed'].includes(row.status)).length },
          { id: 'shipped', label: 'Shipped' },
          { id: 'all', label: 'All' }
        ]} />
      </div>
      {!data ? <SkeletonTable rows={4} columns={6} /> : shownLists.length === 0 ? (
        <div className="card"><EmptyState compact icon="inventory" title="No pick lists here" line="Choose orders above to start." /></div>
      ) : (
        <div className={`card table-wrap ${ops.clickRow}`}>
          <table>
            <thead><tr><th>List</th><th>Order</th><th>Customer</th><th>Status</th><th className="num">Picked</th><th>Packed</th><th>Shipped</th></tr></thead>
            <tbody>
              {shownLists.map((row) => (
                <tr key={row.id} tabIndex={0} onClick={() => router.push(`/saas/inventory/shipping/${row.id}`)}
                  onKeyDown={(e) => e.key === 'Enter' && router.push(`/saas/inventory/shipping/${row.id}`)}>
                  <td><span className={ops.ref}>{row.number}</span>{row.wave && <span className={ops.sub}>Wave {row.wave}</span>}</td>
                  <td>{row.source_ref}</td>
                  <td>{row.customer}</td>
                  <td><PickPill status={row.status} /></td>
                  <td className="num">{qty(row.picked)} of {qty(row.units)}</td>
                  <td className="small">{Number(row.cartons) > 0 ? `${row.cartons} ${Number(row.cartons) === 1 ? 'carton' : 'cartons'}, ${qty(row.weight_kg)} kg` : <span className="muted">Not yet</span>}</td>
                  <td className="small">{row.status === 'shipped' ? <>{row.carrier}{row.tracking_number && <span className={ops.sub}>{row.tracking_number}</span>}<span className={ops.sub}>{formatDate(row.shipped_on)}</span></> : <span className="muted">Not yet</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
