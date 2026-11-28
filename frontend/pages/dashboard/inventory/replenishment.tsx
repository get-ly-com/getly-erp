import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { DrawerSection, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { DemandChart, StockMaths } from '@/components/PlanMaths';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SupplyGaps from '@/components/SupplyGaps';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

export default function Replenishment() {
  return <AppShell><PlanApp /></AppShell>;
}

const LEVELS = ['80', '85', '90', '95', '97.5', '98', '99', '99.5'];
type Filter = 'order' | 'below' | 'all';

function PlanApp() {
  const router = useRouter();
  const account = useAccount();
  const { data, error, reload } = useProcure<any>('planning_overview');
  const [vendors, setVendors] = useState<any[]>([]);
  const [rows, setRows] = useState<any[]>([]);
  const [filter, setFilter] = useState<Filter>('order');
  const [openId, setOpenId] = useState<string | null>(null);
  const [settings, setSettings] = useState(false);
  const [needed, setNeeded] = useState('');
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();
  // Order lines left out of "on order" because their quantity isn't a number (migration 1633). Hidden when unavailable.
  const [skipped, setSkipped] = useState<{ lines: number; orders: string[]; bills: string[] } | null>(null);

  useEffect(() => {
    if (!data) return;
    call<{ lines: number; orders: string[]; bills: string[] }>('on_order_skipped').then(setSkipped).catch(() => setSkipped(null));
  }, [data]);

  useEffect(() => {
    api.get('/api/accounting/vendors').then((list) => setVendors(list.filter((v: any) => v.is_active !== false))).catch(() => setVendors([]));
  }, []);

  useEffect(() => {
    if (!data) return;
    setRows(data.items.map((item: any) => ({ ...item, chosen: item.suggested > 0, order: String(item.suggested || ''), price: item.unit_cost ? String(Number(item.unit_cost)) : '', supplier: item.vendor_id || '' })));
  }, [data]);

  useEffect(() => {
    if (typeof router.query.item === 'string') {
      setOpenId(router.query.item);
      setFilter('all');
    }
  }, [router.query.item]);

  const set = (id: string, changes: any) => setRows(rows.map((row) => (row.item_id === id ? { ...row, ...changes } : row)));
  const isBelow = (r: any) => r.status !== 'no_history' && r.on_hand <= r.safety_stock;
  const below = rows.filter(isBelow);
  const toOrder = rows.filter((r) => r.suggested > 0);
  const q = search.trim().toLowerCase();
  const shown = rows.filter((row) => (filter === 'all' || (filter === 'below' ? isBelow(row) : row.suggested > 0 || row.chosen))
    && (!q || `${row.name} ${row.sku || ''}`.toLowerCase().includes(q)));
  const chosen = rows.filter((row) => row.chosen && Number(row.order) > 0);
  const total = chosen.reduce((sum, row) => sum + Number(row.order) * Number(row.price || 0), 0);
  const suppliers = new Set(chosen.map((row) => row.supplier || 'none')).size;
  const open = rows.find((row) => row.item_id === openId);
  const s = data?.settings;

  const create = () => run(async () => {
    try {
      const made = await call<any[]>('requests_from_plan', {
        p_lines: chosen.map((row) => ({ item_id: row.item_id, quantity: row.order, vendor_id: row.supplier, est_price: row.price || '0' })),
        p_needed_by: needed || null
      });
      await reload();
      toast.success(`${made.length} purchase ${made.length === 1 ? 'request' : 'requests'} made`, {
        detail: made.map((r) => `${r.number}${r.vendor ? ` for ${r.vendor}` : ''} (${r.status === 'approved' ? 'approved' : 'waiting for approval'})`).join(', '),
        action: { label: 'Open requests', onClick: () => router.push('/dashboard/inventory/requests') }
      });
    } catch (err: any) {
      toast.error('Could not make the requests', { detail: err.message });
    }
  });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Replenishment plan" line="When to reorder each item and how much, from its forecast, how much it varies and how long the supplier takes.">
        {account?.isManager && <button type="button" onClick={() => setSettings(true)}>Planning settings</button>}
        <Link className="button" href="/dashboard/inventory/forecast">Demand forecast</Link>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load the plan" message={error} onRetry={reload} />
      {skipped && Number(skipped.lines) > 0 && (
        <p className="muted small" role="note">
          {skipped.lines} {Number(skipped.lines) === 1 ? 'order line has a quantity that is' : 'order lines have a quantity that is'} not a number, so{' '}
          {Number(skipped.lines) === 1 ? 'it is' : 'they are'} not counted as on order
          {skipped.orders?.length ? ` (purchase orders ${skipped.orders.slice(0, 5).join(', ')}${skipped.orders.length > 5 ? '…' : ''})` : ''}
          {skipped.bills?.length ? ` (bills ${skipped.bills.slice(0, 5).join(', ')}${skipped.bills.length > 5 ? '…' : ''})` : ''}. Fix the quantity to include {Number(skipped.lines) === 1 ? 'it' : 'them'}.
        </p>
      )}
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} ${shown.length === 1 ? 'item' : 'items'} shown` : 'Loading the plan'}</p>

      {!data ? <SkeletonStats count={4} /> : (
        <>
          <Attention tone={below.length ? 'bad' : 'warn'} clear="Every item is above its reorder point." points={[
            below.length > 0 && { label: `${below.length} below safety stock: a stock-out is likely before new stock lands`, action: 'Show', onClick: () => setFilter('below') },
            toOrder.length > 0 && { label: `${toOrder.length} at or under the reorder point`, action: 'Show', onClick: () => setFilter('order') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="To order now" value={toOrder.length} tone={toOrder.length ? 'warn' : 'good'} note="at or under the reorder point" />
            <Stat label="Below safety stock" value={below.length} tone={below.length ? 'bad' : 'good'} note="on the shelf" />
            <Stat label="Service level" value={`${Number(s.service_level)}%`} note="chance of not running out" />
            <Stat label="Chosen" value={money(total)} note={`${chosen.length} items, ${suppliers} ${suppliers === 1 ? 'supplier' : 'suppliers'}`} />
          </div>
        </>
      )}

      <SupplyGaps onOpenItem={(id) => { setOpenId(id); setFilter('all'); }} />

      <p className="muted small">
        Safety stock covers the swings in demand during the supplier's lead time, at the service level you choose. When stock on hand plus on order and already
        requested falls to the reorder point, the plan suggests an order. Tick what to buy and the plan makes purchase requests, one per supplier, that go
        through the usual approval rules. Open an item to see its maths.
      </p>

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name or SKU" />
        <Segmented<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { value: 'order', label: `Suggested ${toOrder.length}` },
          { value: 'below', label: `Below safety ${below.length}` },
          { value: 'all', label: `All ${rows.length}` }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={6} columns={9} /> : shown.length === 0 ? (
        <div className="card">
          {q || filter === 'below' ? (
            <EmptyState compact icon="search" title="No items match" line="Try another name or filter."
              action={{ label: 'Clear filters', onClick: () => { setSearch(''); setFilter('all'); } }} />
          ) : (
          <EmptyState tone="done" icon="inventory" title="Nothing to order" line="Every item is above its reorder point, counting what's already on order. Time is yours again."
            action={{ label: 'See all items', onClick: () => setFilter('all') }} />
          )}
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th><span className="sr-only">Choose</span></th><th>Item</th><th className="num">On hand</th><th className={`num ${styles.hideSm}`}>Coming</th><th className={`num ${styles.hideMd}`}>Safety</th>
                <th className={`num ${styles.hideMd}`}>Reorder at</th><th className="num">Order</th><th className={`num ${styles.hideSm}`}>Cost each</th><th className={styles.hideSm}>Supplier</th><th><span className="sr-only">Details</span></th>
              </tr>
            </thead>
            <tbody>
              {shown.map((row) => (
                <tr key={row.item_id} className={row.chosen ? styles.chosenRow : ''}>
                  <td><input type="checkbox" style={{ width: 22, height: 22 }} aria-label={`Order ${row.name}`} checked={row.chosen} disabled={row.status === 'no_history' && !row.order}
                    onChange={(e) => set(row.item_id, { chosen: e.target.checked })} /></td>
                  <td className="wrap">
                    <span className={ops.title}>{row.name}</span>
                    <span className={ops.sub}>
                      {row.status === 'no_history' ? 'No sales yet' : `${qty(Math.round(row.next_month))} a month forecast · ${row.lead_days} days lead`}
                    </span>
                  </td>
                  <td className="num">{qty(row.on_hand)} <span className="muted">{row.unit}</span>
                    {row.status !== 'no_history' && row.on_hand <= row.safety_stock && <span className={`${ops.sub} ${ops.bad}`}>Below safety</span>}</td>
                  <td className={`num ${styles.hideSm}`}>{qty(Number(row.on_order) + Number(row.requested))}{Number(row.requested) > 0 && <span className={ops.sub}>{qty(row.requested)} requested</span>}</td>
                  <td className={`num ${styles.hideMd}`}>{row.status === 'no_history' ? '' : qty(row.safety_stock)}</td>
                  <td className={`num ${styles.hideMd}`}>{row.status === 'no_history' ? '' : qty(row.reorder_point)}</td>
                  <td className="num"><input aria-label={`Quantity of ${row.name}`} className={ops.pickInput} type="number" min="0" step="1" value={row.order}
                    onChange={(e) => set(row.item_id, { order: e.target.value, chosen: Number(e.target.value) > 0 })} />
                    {row.suggested > 0 && Number(row.order) !== row.suggested && <span className={ops.sub}>suggested {row.suggested}</span>}
                  </td>
                  <td className={`num ${styles.hideSm}`}><input aria-label={`Cost of ${row.name}`} type="number" min="0" step="0.0001" style={{ width: 90 }} value={row.price} onChange={(e) => set(row.item_id, { price: e.target.value })} /></td>
                  <td className={styles.hideSm}>
                    <select aria-label={`Supplier for ${row.name}`} value={row.supplier} onChange={(e) => set(row.item_id, { supplier: e.target.value })}>
                      <option value="">Choose later</option>
                      {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
                    </select>
                  </td>
                  <td><button type="button" className="small" aria-label={`Why order ${row.name}`} onClick={() => setOpenId(row.item_id)}>Why</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data && (
        <div className={styles.orderBar}>
          <div className={styles.orderTotal}><span className="stat-label">{chosen.length} chosen</span><strong>{money(total)}</strong></div>
          <label>Needed by<input type="date" value={needed} onChange={(e) => setNeeded(e.target.value)} /></label>
          <div className="form-actions" style={{ margin: 0 }}>
            <button className="primary" disabled={busy || chosen.length === 0} onClick={create}>
              {chosen.length === 0 ? 'Choose items to order' : `Make ${suppliers} purchase ${suppliers === 1 ? 'request' : 'requests'}`}
            </button>
          </div>
        </div>
      )}

      <Drawer open={!!open} title={open?.name} subtitle={open && `${open.sku} · ${open.vendor || 'No supplier set'}`} onClose={() => { setOpenId(null); if (router.query.item) router.replace('/dashboard/inventory/replenishment', undefined, { shallow: true }); }} width={640}>
        {open && data && (
          <>
            {open.status !== 'no_history' && <DemandChart plan={open} height={130} />}
            <DrawerSection title="How the numbers come out">
              <StockMaths plan={open} orderCost={Number(s.order_cost)} holdingRate={Number(s.holding_rate_pct)} reviewDays={s.review_days} />
            </DrawerSection>
            <DrawerSection title="Settings for this item">
              <ItemPlanForm key={open.item_id} item={open} vendors={vendors} defaults={s} onSaved={async () => { await reload(); toast.success('Saved', { detail: `The plan for ${open.name} is updated` }); }} />
            </DrawerSection>
          </>
        )}
      </Drawer>

      {settings && s && <SettingsForm settings={s} onClose={() => setSettings(false)} onSaved={async () => { setSettings(false); await reload(); toast.success('Planning settings saved'); }} />}
    </div>
  );
}

function ItemPlanForm({ item, vendors, defaults, onSaved }: { item: any; vendors: any[]; defaults: any; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    service_level: item.plan_service_level ? String(Number(item.plan_service_level)) : '', lead_days: item.plan_lead_days ? String(item.plan_lead_days) : '',
    order_method: item.order_method, min_order_qty: item.min_order_qty ? String(item.min_order_qty) : '', pack_size: item.pack_size ? String(item.pack_size) : '',
    vendor_id: item.plan_vendor_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('save_item_plan', { p_item: item.item_id, p_data: form });
        await onSaved();
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <form onSubmit={submit}>
      <div className="form-grid">
        <label>Service level
          <select value={form.service_level} onChange={(e) => setForm({ ...form, service_level: e.target.value })}>
            <option value="">Company default ({Number(defaults.service_level)}%)</option>
            {LEVELS.map((l) => <option key={l} value={l}>{l}%</option>)}
          </select>
        </label>
        <label>Lead time (days)<input type="number" min="1" max="365" placeholder="From the supplier" value={form.lead_days} onChange={(e) => setForm({ ...form, lead_days: e.target.value })} /></label>
        <label>How much to order
          <select value={form.order_method} onChange={(e) => setForm({ ...form, order_method: e.target.value })}>
            <option value="cover">Enough to cover until the next review</option>
            <option value="eoq">Economic order quantity</option>
          </select>
        </label>
        <label>Supplier
          <select value={form.vendor_id} onChange={(e) => setForm({ ...form, vendor_id: e.target.value })}>
            <option value="">The item's usual supplier</option>
            {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
          </select>
        </label>
        <label>Minimum order<input type="number" min="1" value={form.min_order_qty} onChange={(e) => setForm({ ...form, min_order_qty: e.target.value })} /></label>
        <label>Comes in packs of<input type="number" min="1" value={form.pack_size} onChange={(e) => setForm({ ...form, pack_size: e.target.value })} /></label>
      </div>
      <p className="muted small">The economic order quantity balances the cost of placing an order against the cost of holding stock, so it orders less often in bigger lots.</p>
      <ErrorNotice message={error} />
      <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
    </form>
  );
}

function SettingsForm({ settings, onClose, onSaved }: { settings: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    service_level: String(Number(settings.service_level)), order_cost: String(Number(settings.order_cost)), holding_rate_pct: String(Number(settings.holding_rate_pct)),
    default_lead_days: String(settings.default_lead_days), review_days: String(settings.review_days), pick_days: String(settings.pick_days)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('save_settings', { p_data: form });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Planning settings" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Service level
            <select value={form.service_level} onChange={(e) => setForm({ ...form, service_level: e.target.value })}>
              {LEVELS.map((l) => <option key={l} value={l}>{l}%</option>)}
            </select>
          </label>
          <label>Cost of placing one order<input type="number" min="0" step="0.01" value={form.order_cost} onChange={(e) => setForm({ ...form, order_cost: e.target.value })} /></label>
          <label>Holding cost (% of value a year)<input type="number" min="1" max="100" step="0.1" value={form.holding_rate_pct} onChange={(e) => setForm({ ...form, holding_rate_pct: e.target.value })} /></label>
          <label>Default lead time (days)<input type="number" min="1" max="365" value={form.default_lead_days} onChange={(e) => setForm({ ...form, default_lead_days: e.target.value })} /></label>
          <label>Review stock every (days)<input type="number" min="1" max="90" value={form.review_days} onChange={(e) => setForm({ ...form, review_days: e.target.value })} /></label>
          <label>Pick invoices from the last (days)<input type="number" min="1" max="365" value={form.pick_days} onChange={(e) => setForm({ ...form, pick_days: e.target.value })} /></label>
        </div>
        <p className="muted small">A higher service level keeps more safety stock: 95% means about one month in 20 might run short before the order arrives; 99% about one in 100.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save settings</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
