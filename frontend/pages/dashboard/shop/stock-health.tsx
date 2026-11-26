import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Stock health (commerce.stock_health, migration 1520). Most of the money lost to stock problems is lost to empty
// shelves, so this page shows, for every item sold online or at the till, how fast it sells, how many days of stock
// are left, the supplier lead time and what to order. Items that have not sold in 90 days show the money tied up.
// Purchase orders are drafted with inventory.create_reorder_orders, one per supplier. Rules only.

type Status = 'out' | 'runs_out' | 'order_soon' | 'healthy' | 'not_selling';
type Filter = 'all' | Status;
type SortKey = 'name' | 'quantity' | 'rate' | 'days_left' | 'lead_days' | 'suggested' | 'stock_value' | 'status';

const STATUS_ORDER: Record<Status, number> = { out: 0, runs_out: 1, order_soon: 2, not_selling: 3, healthy: 4 };
const STATUS_CLASS: Record<Status, string> = { out: 'out', runs_out: 'overdue', order_soon: 'due', healthy: 'active', not_selling: 'inactive' };
const LEAD_SOURCE: Record<string, string> = {
  supplier_actual: 'How long this supplier took on past orders',
  supplier_promised: 'What this supplier promised on past orders',
  drop_ship_rule: 'From the drop-ship rule',
  default: 'Default 7 days, no supplier history yet'
};

const statusLabel = (r: any) => {
  if (r.status === 'out') return 'Out of stock';
  if (r.status === 'runs_out') return `Runs out in ${Math.max(0, Math.floor(Number(r.days_left)))} ${Math.floor(Number(r.days_left)) === 1 ? 'day' : 'days'}`;
  if (r.status === 'order_soon') return 'Order soon';
  if (r.status === 'not_selling') return 'Not selling';
  return 'Healthy';
};
const rate = (n: number) => (n >= 10 ? n.toFixed(0) : n >= 1 ? n.toFixed(1) : n > 0 ? n.toFixed(2) : '0');
const days = (n: number | null) => (n === null || n === undefined ? '—' : Number(n) > 999 ? '999+' : String(Math.floor(Number(n))));

export default function ShopStockHealth() {
  return <AppShell><StockHealthApp /></AppShell>;
}

function StockHealthApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [search, setSearch] = useState('');
  const [sort, setSort] = useState<{ key: SortKey; dir: 1 | -1 }>({ key: 'status', dir: 1 });
  const [picked, setPicked] = useState<Record<string, boolean>>({});
  const [made, setMade] = useState<any[]>([]);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const r = await rpc('commerce', 'stock_health');
      setData(r);
      setError('');
      // Pre-choose what needs ordering now and can be ordered (has a supplier and a suggested quantity)
      const next: Record<string, boolean> = {};
      (r.items || []).forEach((i: any) => {
        if ((i.status === 'out' || i.status === 'runs_out') && i.vendor_id && Number(i.suggested) > 0) next[i.item_id] = true;
      });
      setPicked(next);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const items: any[] = data?.items || [];
  const totals = data?.totals || {};
  const q = search.trim().toLowerCase();

  const shown = useMemo(() => items.filter((i) => (filter === 'all' || i.status === filter)
    && (!q || `${i.name} ${i.sku || ''} ${i.vendor_name || ''}`.toLowerCase().includes(q))), [items, filter, q]);

  const sorted = useMemo(() => {
    const val = (r: any): number | string => {
      if (sort.key === 'name') return String(r.name).toLowerCase();
      if (sort.key === 'status') return STATUS_ORDER[r.status as Status] * 100000 + (r.days_left === null ? 99999 : Number(r.days_left));
      if (sort.key === 'days_left') return r.days_left === null ? Number.MAX_SAFE_INTEGER : Number(r.days_left);
      return Number(r[sort.key]) || 0;
    };
    return [...shown].sort((a, b) => (val(a) > val(b) ? 1 : val(a) < val(b) ? -1 : 0) * sort.dir);
  }, [shown, sort]);

  const sortBy = (key: SortKey) => setSort((cur) => ({ key, dir: cur.key === key ? (cur.dir === 1 ? -1 : 1) : key === 'name' || key === 'status' || key === 'days_left' ? 1 : -1 }));
  const Th = ({ k, label, num, cls }: { k: SortKey; label: string; num?: boolean; cls?: string }) => (
    <th className={`${num ? 'num' : ''} ${cls || ''}`} aria-sort={sort.key === k ? (sort.dir === 1 ? 'ascending' : 'descending') : 'none'}>
      <button type="button" className={s.sortBtn} onClick={() => sortBy(k)}>{label}{sort.key === k && <span aria-hidden="true">{sort.dir === 1 ? '↑' : '↓'}</span>}</button>
    </th>
  );

  const orderable = (i: any) => !!i.vendor_id && Number(i.suggested) > 0;
  const chosen = items.filter((i) => picked[i.item_id] && orderable(i));
  const chosenTotal = chosen.reduce((n, i) => n + Number(i.suggested) * Number(i.unit_cost || 0), 0);
  const suppliers = new Set(chosen.map((i) => i.vendor_id)).size;
  const noSupplierNeeds = items.filter((i) => !i.vendor_id && Number(i.suggested) > 0 && (i.status === 'out' || i.status === 'runs_out' || i.status === 'order_soon')).length;

  const createOrders = () => run(async () => {
    try {
      const r: any[] = await rpc('inventory', 'create_reorder_orders', {
        p_lines: chosen.map((i) => ({ item_id: i.item_id, quantity: Math.round(Number(i.suggested)), unit_price: Number(i.unit_cost || 0).toFixed(2), vendor_id: i.vendor_id })),
        p_expected: null
      });
      setMade(r || []);
      toast.success(`${r.length} purchase ${r.length === 1 ? 'order' : 'orders'} drafted`, {
        detail: r.map((o: any) => `${o.po_number} for ${o.vendor}`).join(', '),
        action: { label: 'Open', onClick: () => router.push('/dashboard/accounting/purchase-orders') }
      });
      await load();
    } catch (err: any) { toast.error('Could not draft the orders', { detail: err.message }); }
  });

  const exportCsv = () => downloadCsv(`stock-health-${new Date().toISOString().slice(0, 10)}.csv`, [
    ['Item', 'SKU', 'Status', 'Stock now', 'On order', 'Sold last 30 days', 'Sold last 90 days', 'Units a day', 'Days of stock left',
      'Lead time (days)', 'Lead time from', 'Reorder point', 'Suggested order', 'Supplier', 'Average cost', 'Stock value', 'Last sold'],
    ...sorted.map((i) => [i.name, i.sku, statusLabel(i), i.quantity, Number(i.on_order), i.units_30, i.units_90, Number(i.rate),
      i.days_left === null ? '' : Number(i.days_left), i.lead_days, LEAD_SOURCE[i.lead_source] || i.lead_source, i.reorder_point,
      i.suggested, i.vendor_name || '', Number(i.avg_cost), Number(i.stock_value), i.last_sold ? String(i.last_sold).slice(0, 10) : ''])
  ]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Stock health</h1>
        <p className="muted">What will run out, what to order and how much, and the money stuck in stock that isn’t selling.</p>
      </div>
      {items.length > 0 && <button type="button" onClick={exportCsv}>Export CSV</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Stock health didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={6} columns={7} /></div>;

  const chips: { value: Filter; label: string; count: number }[] = [
    { value: 'all', label: 'All', count: items.length },
    { value: 'out', label: 'Out of stock', count: totals.out || 0 },
    { value: 'runs_out', label: 'Runs out within lead time', count: totals.runs_out || 0 },
    { value: 'order_soon', label: 'Order soon', count: totals.order_soon || 0 },
    { value: 'healthy', label: 'Healthy', count: totals.healthy || 0 },
    { value: 'not_selling', label: 'Not selling', count: totals.not_selling || 0 }
  ];

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {items.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="Nothing to check yet" line="Put products in your shop and make some sales. Each item’s sales rate, days of stock left and what to order show here."
            action={{ label: 'Add products', href: '/dashboard/shop/products' }} />
        </div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Out of stock" value={totals.out || 0} tone={totals.out ? 'bad' : 'good'}
              note={Number(totals.lost_per_day) > 0 ? `About ${amount(totals.lost_per_day)} of sales missed a day` : 'Nothing is out'} />
            <Stat label="Runs out within lead time" value={totals.runs_out || 0} tone={totals.runs_out ? 'warn' : 'good'}
              note="Gone before a new order could arrive" />
            <Stat label="Money tied up in non-sellers" value={amount(totals.tied_up || 0)} tone={Number(totals.tied_up) > 0 ? 'warn' : undefined}
              note={`${totals.not_selling || 0} ${totals.not_selling === 1 ? 'item' : 'items'} with no sales in 90 days`} />
          </div>

          <p className="muted small">
            Units a day weighs the last 30 days at 60% and the last 90 days at 40%, from orders online and at the till that were not
            cancelled, less returns. Lead time comes from how long each supplier took on past orders, then what they promised, then
            7 days. The suggested order covers the lead time plus 30 days, less stock now and what is already on order.
          </p>

          {made.length > 0 && (
            <p className="notice" role="status">
              Drafted {made.map((o) => `${o.po_number} for ${o.vendor}`).join(', ')}.{' '}
              <Link href="/dashboard/accounting/purchase-orders">Open purchase orders</Link> to submit {made.length === 1 ? 'it' : 'them'} for approval.
            </p>
          )}

          <section className="card">
            <div className={s.filterBar} role="group" aria-label="Show">
              {chips.map((c) => (
                <button key={c.value} type="button" className={`small ${filter === c.value ? 'primary' : ''}`} aria-pressed={filter === c.value}
                  onClick={() => setFilter(c.value)}>{c.label} ({c.count})</button>
              ))}
              <input type="search" aria-label="Search items" placeholder="Search name, SKU or supplier" value={search} onChange={(e) => setSearch(e.target.value)} />
            </div>

            {sorted.length === 0 ? (
              <EmptyState compact icon="search" title="No items match" line="Try another filter or search."
                action={{ label: 'Show all', onClick: () => { setFilter('all'); setSearch(''); } }} />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      {canEdit && <th className={s.checkCol}><span className="sr-only">Choose to order</span></th>}
                      <Th k="name" label="Item" />
                      <Th k="status" label="Status" />
                      <Th k="quantity" label="Stock" num />
                      <Th k="rate" label="Units a day" num cls={s.hidePhone} />
                      <Th k="days_left" label="Days left" num />
                      <Th k="lead_days" label="Lead time" num cls={s.hidePhone} />
                      <Th k="suggested" label="Order" num />
                      <th className={s.hidePhone}>Supplier</th>
                      <Th k="stock_value" label="Stock value" num cls={s.hidePhone} />
                    </tr>
                  </thead>
                  <tbody>
                    {sorted.map((i) => (
                      <tr key={i.item_id}>
                        {canEdit && (
                          <td className={s.checkCol}>
                            <input type="checkbox" aria-label={`Order ${i.name}`} disabled={!orderable(i)} checked={!!picked[i.item_id] && orderable(i)}
                              title={!i.vendor_id ? 'Set a supplier on the item to order it' : Number(i.suggested) <= 0 ? 'Nothing to order' : undefined}
                              onChange={(e) => setPicked((p) => ({ ...p, [i.item_id]: e.target.checked }))} />
                          </td>
                        )}
                        <td className="wrap">
                          {i.name}
                          <div className="muted small">{i.sku}{i.last_sold ? ` · last sold ${new Date(i.last_sold).toLocaleDateString()}` : ' · no sales in 90 days'}</div>
                        </td>
                        <td><span className={`badge ${STATUS_CLASS[i.status as Status]}`}>{statusLabel(i)}</span></td>
                        <td className="num">
                          {i.quantity}
                          {Number(i.on_order) > 0 && <div className="muted small">+{Number(i.on_order)} on order</div>}
                        </td>
                        <td className={`num ${s.hidePhone}`}>{rate(Number(i.rate))}</td>
                        <td className="num">{days(i.days_left)}</td>
                        <td className={`num ${s.hidePhone}`} title={LEAD_SOURCE[i.lead_source]}>{i.lead_days} d</td>
                        <td className="num">
                          {Number(i.suggested) > 0 ? i.suggested : '—'}
                          <div className="muted small">reorder at {i.reorder_point}</div>
                        </td>
                        <td className={`wrap small ${s.hidePhone}`}>{i.vendor_name || <span className="muted">No supplier</span>}</td>
                        <td className={`num ${s.hidePhone}`}>{amount(i.stock_value)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {noSupplierNeeds > 0 && (
              <p className="muted small">
                {noSupplierNeeds} {noSupplierNeeds === 1 ? 'item needs' : 'items need'} ordering but {noSupplierNeeds === 1 ? 'has' : 'have'} no supplier.
                Set one on the item in <Link href="/dashboard/inventory">Inventory</Link> to order it from here.
              </p>
            )}
          </section>

          {canEdit && chosen.length > 0 && (
            <div className={s.bulkBar} role="region" aria-label="Purchase order">
              <span>{chosen.length} {chosen.length === 1 ? 'item' : 'items'} from {suppliers} {suppliers === 1 ? 'supplier' : 'suppliers'} · {amount(chosenTotal)} before tax</span>
              <div>
                <button type="button" onClick={() => setPicked({})}>Clear</button>
                <button type="button" className="primary" disabled={busy} onClick={createOrders}>{busy ? 'Drafting…' : 'Create purchase order'}</button>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  );
}
