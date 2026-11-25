import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function DropShip() {
  return <AppShell><DropShipApp /></AppShell>;
}

type Source = 'revenue' | 'shop';
type QueueLine = { source: Source; order_id: string; order: string; order_date: string; customer: string; currency: string; order_line: number;
  item_id: string | null; sku: string | null; description: string; ordered: number; open_qty: number; sale_unit: number; stock_taken: boolean;
  vendor_id: string | null; vendor?: string; rule_level?: string; unit_cost: number };
type DsLine = { id: string; order_line: number; description: string; quantity: number; shipped_qty: number; sale_unit: number; unit_cost: number; sku: string | null };
type MatchRow = { description: string; ordered: number; shipped: number; unit_cost: number; shipped_value: number; allowed: number; billed: number; on_this_bill: boolean; over: boolean };
type Bill = { id: string; number: string; status: string; amount: number; released: boolean };
type Ds = { id: string; number: string; source: Source; order_id: string; order: string; order_status: string; vendor_id: string; vendor: string;
  po_id: string | null; po_number: string | null; po_status: string | null; status: string; currency: string;
  ship_to_name: string; ship_to_address: string; ship_to_phone: string | null; ship_to_email: string | null;
  supplier_ref: string | null; promised_on: string | null; late: boolean; confirmed_at: string | null; sent_at: string | null;
  shipped_on: string | null; carrier: string | null; tracking_number: string | null; delivered_on: string | null; received_by: string | null;
  notes: string | null; cancel_reason: string | null; delivery_id: string | null; delivery_number: string | null; invoice_id: string | null;
  created_by: string | null; created_at: string; sale: number; cost: number; margin: number;
  lines: DsLine[]; bills: Bill[]; match: MatchRow[] };
type Rule = { id: string; item_id: string | null; item: string | null; sku: string | null; vendor_id: string; vendor: string; unit_cost: number | null;
  lead_days: number | null; active: boolean; notes: string | null; items_covered: number | null };
type Overview = { role: string; can_manage: boolean; base_currency: string;
  stats: { waiting_lines: number; waiting_value: number; po_to_approve: number; with_supplier: number; in_transit: number; delivered_30d: number; late: number;
    margin_90d: { currency: string; sale: number; cost: number; margin: number; pct: number | null }[] };
  queue: QueueLine[]; drop_ships: Ds[]; rules: Rule[]; vendors: { id: string; name: string }[];
  items: { id: string; name: string; sku: string; avg_cost: number; vendor_id: string | null }[];
  open_orders: { source: Source; order_id: string; order: string; customer: string; currency: string }[] };

type View = 'queue' | 'open' | 'done' | 'settings';
const msg = (err: unknown) => (err instanceof Error ? err.message : String(err));
const num = (v: number | string | null | undefined) => Number(v || 0).toLocaleString(undefined, { maximumFractionDigits: 3 });

const label = (d: Ds): [string, string] => {
  if (d.status === 'draft') return d.po_status === 'approved' ? ['approved', 'PO approved, not sent'] : d.po_status === 'rejected' ? ['overdue', 'PO rejected'] : ['pending', 'PO waiting for approval'];
  return ({ sent: ['new', 'PO sent'], confirmed: ['pending', 'Supplier confirmed'], shipped: ['delivered', 'Shipped'], delivered: ['posted', 'Delivered'],
    cancelled: ['cancelled', 'Cancelled'] } as Record<string, [string, string]>)[d.status] || ['', d.status];
};
const held = (d: Ds) => d.bills.some((b) => b.status === 'draft' && !b.released) && d.match.some((m) => m.on_this_bill && m.over);

function DropShipApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('queue');
  const [search, setSearch] = useState('');
  const [creating, setCreating] = useState<{ source: Source; order_id: string; lines: QueueLine[]; vendor_id: string } | null>(null);
  const [picking, setPicking] = useState(false);
  const [open, setOpen] = useState<Ds | null>(null);
  const [confirming, setConfirming] = useState<Ds | null>(null);
  const [shipping, setShipping] = useState<Ds | null>(null);
  const [delivering, setDelivering] = useState<Ds | null>(null);
  const [rule, setRule] = useState<Partial<Rule> | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('inventory', 'drop_ship_overview')); setError(''); } catch (err) { setError(msg(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { if (open && data) setOpen(data.drop_ships.find((d) => d.id === open.id) || null); }, [data]); // eslint-disable-line react-hooks/exhaustive-deps

  const act = (fn: string, args: Record<string, unknown>, done: string, detail: string, schema = 'inventory') => run(async () => {
    try { await rpc(schema, fn, args); toast.success(done, { detail }); await load(); }
    catch (err) { toast.error('That didn’t work', { detail: msg(err) }); }
  });

  // Queue lines grouped into one PO per sales order and supplier
  const groups = useMemo(() => {
    const q = search.trim().toLowerCase();
    const map = new Map<string, QueueLine[]>();
    (data?.queue || []).filter((l) => !q || `${l.order} ${l.customer} ${l.description} ${l.sku || ''} ${l.vendor || ''}`.toLowerCase().includes(q))
      .forEach((l) => { const k = `${l.source}:${l.order_id}:${l.vendor_id}`; map.set(k, [...(map.get(k) || []), l]); });
    return Array.from(map.values());
  }, [data, search]);
  const filterDs = (rows: Ds[]) => {
    const q = search.trim().toLowerCase();
    return rows.filter((d) => !q || `${d.number} ${d.order} ${d.vendor} ${d.po_number || ''} ${d.ship_to_name} ${d.tracking_number || ''}`.toLowerCase().includes(q));
  };
  const openDs = filterDs((data?.drop_ships || []).filter((d) => !['delivered', 'cancelled'].includes(d.status)));
  const doneDs = filterDs((data?.drop_ships || []).filter((d) => ['delivered', 'cancelled'].includes(d.status)));
  const heldCount = (data?.drop_ships || []).filter(held).length;

  const head = (
    <PageHead title="Drop shipping" line="Sell it, and the supplier ships it straight to your customer. Getly raises the purchase order with the customer's address, tracks the shipment and never touches your stock.">
      {canEdit && <button className="primary" disabled={!data?.open_orders.length} onClick={() => setPicking(true)}>Drop ship an order</button>}
    </PageHead>
  );

  if (error && !data) return <div className={`stack ${styles.screen}`}>{head}<InventoryNav /><ErrorNotice title="Drop shipping didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${styles.screen}`}>{head}<InventoryNav /><SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const s = data.stats;
  return (
    <div className={`stack ${styles.screen}`}>
      {head}
      <InventoryNav />
      <p className="sr-only" role="status" aria-live="polite">{s.waiting_lines} lines waiting, {openDs.length} open drop ships</p>

      <Attention tone={heldCount ? 'bad' : 'warn'} clear="Nothing is waiting on you." points={[
        s.waiting_lines > 0 && { label: `${s.waiting_lines} sales ${s.waiting_lines === 1 ? 'line is' : 'lines are'} waiting for a drop-ship purchase order`, action: 'Show', onClick: () => setView('queue') },
        s.po_to_approve > 0 && { label: `${s.po_to_approve} purchase ${s.po_to_approve === 1 ? 'order needs' : 'orders need'} approval before ${s.po_to_approve === 1 ? 'it goes' : 'they go'} to the supplier`, action: 'Purchase orders', href: '/dashboard/accounting/purchase-orders' },
        s.late > 0 && { label: `${s.late} past the date the supplier promised. Chase them.`, action: 'Show', onClick: () => setView('open') },
        heldCount > 0 && { label: `${heldCount} supplier ${heldCount === 1 ? 'bill is' : 'bills are'} on hold for billing more than was shipped`, action: 'Show', onClick: () => setView('open') }
      ]} />

      <div className={styles.statRow}>
        <Stat label="Waiting for a PO" value={s.waiting_lines} note={`${money(s.waiting_value, data.base_currency)} of sales`} tone={s.waiting_lines ? 'warn' : 'good'} />
        <Stat label="With the supplier" value={s.with_supplier} note={`${s.po_to_approve} waiting for approval`} />
        <Stat label="In transit" value={s.in_transit} note={`${s.delivered_30d} delivered in 30 days`} />
        <Stat label="Margin, last 90 days" value={s.margin_90d.length ? s.margin_90d.map((m) => money(m.margin, m.currency)).join(' + ') : money(0, data.base_currency)}
          note={s.margin_90d.length === 1 && s.margin_90d[0].pct !== null ? `${s.margin_90d[0].pct}% on ${money(s.margin_90d[0].sale, s.margin_90d[0].currency)} shipped` : 'sale minus supplier cost'} tone="good" />
      </div>

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search" placeholder="Order, customer, item, supplier or tracking" />
        <Segmented label="Show" value={view} onChange={setView} options={[
          { value: 'queue', label: `To order ${data.queue.length}` },
          { value: 'open', label: `Open ${data.drop_ships.filter((d) => !['delivered', 'cancelled'].includes(d.status)).length}` },
          { value: 'done', label: 'Done' },
          { value: 'settings', label: 'Settings' }
        ]} />
      </div>

      {view === 'queue' && (groups.length === 0 ? (
        <div className="card"><EmptyState tone={data.queue.length ? 'plain' : 'done'} icon="inventory" title={data.queue.length ? 'No lines match' : 'Nothing waiting for a PO'}
          line={data.rules.length ? 'Open sales lines for drop-ship items show here. Use Drop ship an order for anything else.' : 'Set which items or suppliers drop ship under Settings, and their sales lines will wait here.'}
          action={data.rules.length ? undefined : { label: 'Open settings', onClick: () => setView('settings') }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Sales order</th><th>Lines</th><th className={styles.hideSm}>Supplier</th><th className="num">Sale</th><th className={`num ${styles.hideSm}`}>Cost</th><th className="num">Margin</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {groups.map((g) => {
                const f = g[0];
                const sale = g.reduce((t, l) => t + l.open_qty * l.sale_unit, 0);
                const cost = g.reduce((t, l) => t + l.open_qty * l.unit_cost, 0);
                const blocked = g.some((l) => l.stock_taken);
                return (
                  <tr key={`${f.source}:${f.order_id}:${f.vendor_id}`}>
                    <td><strong>{f.order}</strong><span className="muted small" style={{ display: 'block' }}>{f.customer} · {formatDate(f.order_date)}</span></td>
                    <td className="wrap small">{g.map((l) => `${num(l.open_qty)} × ${l.description}`).join(', ')}
                      {blocked && <span className="muted small" style={{ display: 'block' }}>Stock already left with the shop invoice</span>}</td>
                    <td className={`wrap ${styles.hideSm}`}>{f.vendor}<span className="muted small" style={{ display: 'block' }}>{f.rule_level === 'item' ? 'Item setting' : 'Supplier setting'}</span></td>
                    <td className="num">{money(sale, f.currency)}</td>
                    <td className={`num ${styles.hideSm}`}>{money(cost, f.currency)}</td>
                    <td className="num">{money(sale - cost, f.currency)}</td>
                    <td>{canEdit && <button className="small primary" disabled={busy || blocked} onClick={() => setCreating({ source: f.source, order_id: f.order_id, lines: g, vendor_id: f.vendor_id || '' })}>Raise drop-ship PO</button>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ))}

      {(view === 'open' || view === 'done') && ((view === 'open' ? openDs : doneDs).length === 0 ? (
        <div className="card"><EmptyState compact icon="search" tone={view === 'open' && !search ? 'done' : 'plain'} title={search ? 'Nothing matches' : view === 'open' ? 'No drop ships on the way' : 'No finished drop ships yet'}
          line={view === 'open' ? 'Raise one from the lines waiting for a PO.' : 'Delivered and cancelled drop ships stay here.'} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Drop ship</th><th className={styles.hideSm}>Supplier and PO</th><th className={styles.hideSm}>Ship to</th><th>Tracking</th><th className="num">Margin</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {(view === 'open' ? openDs : doneDs).map((d) => {
                const [cls, text] = label(d);
                return (
                  <tr key={d.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button')) setOpen(d); }} style={{ cursor: 'pointer' }}
                    tabIndex={0} aria-label={`Open ${d.number} details`} onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setOpen(d); } }}>
                    <td><strong>{d.number}</strong><span className="muted small" style={{ display: 'block' }}>for {d.order}</span></td>
                    <td className={`wrap ${styles.hideSm}`}>{d.vendor}<span className="muted small" style={{ display: 'block' }}>{d.po_number || 'No PO'}{d.supplier_ref ? ` · ref ${d.supplier_ref}` : ''}</span></td>
                    <td className={`wrap small ${styles.hideSm}`}>{d.ship_to_name}<span className="muted" style={{ display: 'block' }}>{d.ship_to_address}</span></td>
                    <td className="wrap">{d.tracking_number ? <>{d.carrier}<span className="muted small" style={{ display: 'block' }}>{d.tracking_number}</span></>
                      : d.promised_on ? <span className="muted small">Promised {formatDate(d.promised_on)}</span> : <span className="muted">Not yet</span>}
                      {d.late && <span className="badge overdue" style={{ marginLeft: 6 }}>Late</span>}</td>
                    <td className="num">{d.status === 'cancelled' ? '-' : money(d.margin, d.currency)}</td>
                    <td><span className={`badge ${cls}`}>{text}</span>{held(d) && <span className="badge overdue" style={{ marginLeft: 6 }}>Bill on hold</span>}</td>
                    <td>{canEdit && <Actions d={d} manager={data.can_manage} busy={busy} act={act} onConfirm={() => setConfirming(d)} onShip={() => setShipping(d)} onDeliver={() => setDelivering(d)} />}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ))}

      {view === 'settings' && (
        <div className="card stack">
          <div className="page-head" style={{ margin: 0 }}>
            <div><h2 style={{ margin: 0 }}>Drop ship from supplier</h2>
              <p className="muted small" style={{ margin: 0 }}>Set it on an item, or on a supplier to cover every item whose preferred supplier they are. An item setting wins over a supplier setting. Sales of these items never take stock off your shelf.</p></div>
            {data.can_manage && <button className="primary" onClick={() => setRule({ active: true })}>Add setting</button>}
          </div>
          {data.rules.length === 0 ? (
            <EmptyState compact icon="inventory" title="No drop-ship settings yet" line="You can still drop ship any order line with Drop ship an order." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Covers</th><th>Supplier</th><th className="num">Supplier price</th><th className={`num ${styles.hideSm}`}>Lead time</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.rules.map((r) => (
                    <tr key={r.id}>
                      <td className="wrap">{r.item_id ? <>{r.item}<span className="muted small" style={{ display: 'block' }}>{r.sku}</span></> : <>Every item from this supplier<span className="muted small" style={{ display: 'block' }}>{r.items_covered} {r.items_covered === 1 ? 'item' : 'items'}</span></>}</td>
                      <td className="wrap">{r.vendor}</td>
                      <td className="num">{r.unit_cost === null ? <span className="muted">Average cost</span> : money(r.unit_cost)}</td>
                      <td className={`num ${styles.hideSm}`}>{r.lead_days === null ? '-' : `${r.lead_days} days`}</td>
                      <td><span className={`badge ${r.active ? 'approved' : 'cancelled'}`}>{r.active ? 'On' : 'Off'}</span></td>
                      <td>{data.can_manage && <div className="row-actions">
                        <button className="small" onClick={() => setRule(r)}>Edit</button>
                        <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog('Remove this drop-ship setting? Open drop ships are not affected.'))) act('drop_ship_delete_rule', { p_id: r.id }, 'Setting removed', r.item || r.vendor); }}>Remove</button>
                      </div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small">The purchase order lines go to 5000 Cost of goods sold, not Inventory, so goods in and stock counts never see them. The supplier bill is matched against what the supplier shipped.</p>
        </div>
      )}

      <Drawer open={!!open} title={open?.number || ''} subtitle={open ? `${open.order} · ${open.vendor}` : undefined} onClose={() => setOpen(null)}>
        {open && <Detail d={open} manager={data.can_manage} canEdit={canEdit} busy={busy} act={act}
          onConfirm={() => setConfirming(open)} onShip={() => setShipping(open)} onDeliver={() => setDelivering(open)} />}
      </Drawer>

      {picking && <PickOrderModal orders={data.open_orders} onClose={() => setPicking(false)}
        onPick={(source, order_id, lines) => { setPicking(false); setCreating({ source, order_id, lines, vendor_id: lines.find((l) => l.vendor_id)?.vendor_id || '' }); }} />}
      {creating && <CreateModal start={creating} vendors={data.vendors} onClose={() => setCreating(null)}
        onDone={async (res) => { setCreating(null); toast.success(`${res.number} raised`, { detail: `${res.po_number} is waiting for approval` }); setView('open'); await load(); }} />}
      {confirming && <ConfirmModal d={confirming} onClose={() => setConfirming(null)} onDone={async () => { const n = confirming.number; setConfirming(null); toast.success('Supplier confirmed', { detail: n }); await load(); }} />}
      {shipping && <ShipModal d={shipping} onClose={() => setShipping(null)} onDone={async () => { const n = shipping; setShipping(null); toast.success('Marked shipped', { detail: n.source === 'revenue' ? `${n.order} is fulfilled and ready to invoice` : `${n.order} shows as shipped with tracking` }); await load(); }} />}
      {delivering && <DeliverModal d={delivering} onClose={() => setDelivering(null)} onDone={async () => { const n = delivering.number; setDelivering(null); toast.success('Delivered', { detail: n }); await load(); }} />}
      {rule && <RuleModal rule={rule} vendors={data.vendors} items={data.items} onClose={() => setRule(null)} onDone={async () => { setRule(null); toast.success('Setting saved'); await load(); }} />}
    </div>
  );
}

type Act = (fn: string, args: Record<string, unknown>, done: string, detail: string, schema?: string) => void;

function Actions({ d, manager, busy, act, onConfirm, onShip, onDeliver }: { d: Ds; manager: boolean; busy: boolean; act: Act; onConfirm: () => void; onShip: () => void; onDeliver: () => void }) {
  const draftBill = d.bills.find((b) => b.status === 'draft');
  return (
    <div className="row-actions">
      {d.status === 'draft' && (d.po_status === 'approved'
        ? <button className="small primary" disabled={busy} onClick={() => act('drop_ship_mark_sent', { p_id: d.id }, 'PO sent', `${d.po_number} is with ${d.vendor}`)}>Mark PO sent</button>
        : <Link className="button small" href="/dashboard/accounting/purchase-orders">Approve PO</Link>)}
      {d.status === 'sent' && <button className="small" disabled={busy} onClick={onConfirm}>Supplier confirmed</button>}
      {['sent', 'confirmed'].includes(d.status) && <button className="small primary" disabled={busy} onClick={onShip}>Shipped</button>}
      {d.status === 'shipped' && <button className="small primary" disabled={busy} onClick={onDeliver}>Delivered</button>}
      {['shipped', 'delivered'].includes(d.status) && d.po_status === 'approved' &&
        <button className="small" disabled={busy} onClick={() => act('drop_ship_bill', { p_id: d.id }, 'Supplier bill drafted', `Approve it under Accounting, Bills`)}>Bill supplier</button>}
      {['shipped', 'delivered'].includes(d.status) && d.source === 'revenue' && d.delivery_id && !d.invoice_id &&
        <button className="small" disabled={busy} onClick={() => act('invoice_delivery', { p_delivery: d.delivery_id }, 'Invoice drafted', `${d.order} is ready to send from Accounting`, 'revenue')}>Invoice customer</button>}
      {manager && draftBill && held(d) && <button className="small" disabled={busy} onClick={() => {
        const note = window.prompt(`Why is it fine to pay ${draftBill.number} as it is? This is kept with the bill.`);
        if (note) act('drop_ship_release_bill', { p_bill: draftBill.id, p_note: note }, `${draftBill.number} released`, 'It can be approved under Bills now');
      }}>Release bill</button>}
      {['draft', 'sent', 'confirmed'].includes(d.status) && <button className="small danger" disabled={busy} onClick={() => {
        const reason = window.prompt(`Why is ${d.number} cancelled?`);
        if (reason) act('drop_ship_cancel', { p_id: d.id, p_reason: reason }, 'Drop ship cancelled', d.number);
      }}>Cancel</button>}
      {manager && d.status === 'cancelled' && <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Delete ${d.number}? This can't be undone.`))) act('drop_ship_delete', { p_id: d.id }, 'Deleted', d.number); }}>Delete</button>}
    </div>
  );
}

function Detail({ d, manager, canEdit, busy, act, onConfirm, onShip, onDeliver }: { d: Ds; manager: boolean; canEdit: boolean; busy: boolean; act: Act;
  onConfirm: () => void; onShip: () => void; onDeliver: () => void }) {
  const [cls, text] = label(d);
  const shipped = ['shipped', 'delivered'].includes(d.status);
  return (
    <div className="stack">
      <div><span className={`badge ${cls}`}>{text}</span>{held(d) && <span className="badge overdue" style={{ marginLeft: 6 }}>Bill on hold</span>}</div>
      <dl className="stack" style={{ margin: 0 }}>
        <div><dt className="muted small">Ship to</dt><dd style={{ margin: 0 }}>{d.ship_to_name}<br />{d.ship_to_address}{d.ship_to_phone && <><br />{d.ship_to_phone}</>}{d.ship_to_email && <><br />{d.ship_to_email}</>}</dd></div>
        <div><dt className="muted small">Purchase order</dt><dd style={{ margin: 0 }}>{d.po_number ? <Link href="/dashboard/accounting/purchase-orders">{d.po_number}</Link> : 'None'} {d.po_status && <span className="muted small">({d.po_status})</span>}</dd></div>
        <div><dt className="muted small">Sales order</dt><dd style={{ margin: 0 }}>{d.source === 'revenue' ? <Link href="/dashboard/revenue/fulfilment">{d.order}</Link> : <Link href="/dashboard/shop/orders">{d.order}</Link>} <span className="muted small">({d.order_status})</span>
          {d.delivery_number && <span className="muted small"> · delivery note {d.delivery_number}</span>}
          {d.invoice_id && <> · <Link href={`/dashboard/accounting/invoice/${d.invoice_id}`}>Invoice</Link></>}</dd></div>
        {d.supplier_ref && <div><dt className="muted small">Supplier reference</dt><dd style={{ margin: 0 }}>{d.supplier_ref}{d.promised_on && `, promised ${formatDate(d.promised_on)}`}</dd></div>}
        {d.shipped_on && <div><dt className="muted small">Shipped</dt><dd style={{ margin: 0 }}>{formatDate(d.shipped_on)} by {d.carrier}, tracking {d.tracking_number}</dd></div>}
        {d.delivered_on && <div><dt className="muted small">Delivered</dt><dd style={{ margin: 0 }}>{formatDate(d.delivered_on)}{d.received_by && `, signed by ${d.received_by}`}</dd></div>}
        {d.cancel_reason && <div><dt className="muted small">Cancelled because</dt><dd style={{ margin: 0 }}>{d.cancel_reason}</dd></div>}
        {d.notes && <div><dt className="muted small">Notes</dt><dd style={{ margin: 0 }}>{d.notes}</dd></div>}
        <div><dt className="muted small">Raised</dt><dd style={{ margin: 0 }}>{formatDate(d.created_at)}{d.created_by && ` by ${d.created_by}`}</dd></div>
      </dl>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Line</th><th className="num">{shipped ? 'Shipped' : 'Ordered'}</th><th className="num">Sale</th><th className="num">Cost</th><th className="num">Margin</th></tr></thead>
          <tbody>
            {d.lines.map((l) => {
              const q = shipped ? Number(l.shipped_qty) : Number(l.quantity);
              return (
                <tr key={l.id}>
                  <td className="wrap">{l.description}{shipped && Number(l.shipped_qty) < Number(l.quantity) && <span className="muted small" style={{ display: 'block' }}>{num(l.quantity)} ordered</span>}</td>
                  <td className="num">{num(q)}</td>
                  <td className="num">{money(q * l.sale_unit, d.currency)}</td>
                  <td className="num">{money(q * l.unit_cost, d.currency)}</td>
                  <td className="num">{money(q * (l.sale_unit - l.unit_cost), d.currency)}</td>
                </tr>
              );
            })}
          </tbody>
          <tfoot><tr><th>Total</th><th /><th className="num">{money(d.sale, d.currency)}</th><th className="num">{money(d.cost, d.currency)}</th><th className="num">{money(d.margin, d.currency)}</th></tr></tfoot>
        </table>
      </div>
      <h3 style={{ margin: 0 }}>Supplier bill against what shipped</h3>
      {d.bills.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No bill yet. {shipped ? 'Use Bill supplier to draft one for what shipped.' : 'Bill it once the supplier ships.'}</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Line</th><th className="num">Shipped value</th><th className="num">Billed</th><th>Check</th></tr></thead>
            <tbody>{d.match.map((m) => (
              <tr key={m.description}><td className="wrap small">{m.description}</td><td className="num">{money(m.shipped_value, d.currency)}</td><td className="num">{money(m.billed, d.currency)}</td>
                <td>{m.over ? <span className="badge overdue">Over what shipped</span> : <span className="badge approved">Matches</span>}</td></tr>
            ))}</tbody>
          </table>
          <p className="muted small">{d.bills.map((b) => `${b.number} (${b.status}${b.released ? ', released' : ''}) ${money(b.amount, d.currency)}`).join(', ')}</p>
        </div>
      )}
      {canEdit && <Actions d={d} manager={manager} busy={busy} act={act} onConfirm={onConfirm} onShip={onShip} onDeliver={onDeliver} />}
    </div>
  );
}

function PickOrderModal({ orders, onClose, onPick }: { orders: Overview['open_orders']; onClose: () => void; onPick: (s: Source, id: string, lines: QueueLine[]) => void }) {
  const [key, setKey] = useState(orders[0] ? `${orders[0].source}:${orders[0].order_id}` : '');
  const [lines, setLines] = useState<QueueLine[] | null>(null);
  const [error, setError] = useState('');
  const order = orders.find((o) => `${o.source}:${o.order_id}` === key);
  useEffect(() => {
    if (!order) return;
    setLines(null); setError('');
    rpc<QueueLine[]>('inventory', 'drop_ship_order_lines', { p_source: order.source, p_order: order.order_id })
      .then((rows) => setLines((rows || []).map((l) => ({ ...l, source: order.source, order_id: order.order_id, order: order.order, customer: order.customer, currency: order.currency }))))
      .catch((err) => setError(msg(err)));
  }, [key]); // eslint-disable-line react-hooks/exhaustive-deps
  const open = (lines || []).filter((l) => Number(l.open_qty) > 0 && !l.stock_taken);
  return (
    <Modal title="Drop ship an order" onClose={onClose}>
      <div className="form-grid">
        <label>Sales order
          <select value={key} onChange={(e) => setKey(e.target.value)}>
            {orders.map((o) => <option key={`${o.source}:${o.order_id}`} value={`${o.source}:${o.order_id}`}>{o.order} · {o.customer}</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice message={error} />
      {lines && <p className="muted small">{open.length ? `${open.length} ${open.length === 1 ? 'line' : 'lines'} can be drop shipped.` : 'Nothing on this order can be drop shipped now.'}
        {lines.some((l) => l.stock_taken) && ' Lines whose stock already left with the shop invoice are left out.'}</p>}
      <div className="form-actions">
        <button className="primary" disabled={!order || !open.length} onClick={() => order && onPick(order.source, order.order_id, open)}>Choose lines</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

function CreateModal({ start, vendors, onClose, onDone }: { start: { source: Source; order_id: string; lines: QueueLine[]; vendor_id: string }; vendors: Overview['vendors'];
  onClose: () => void; onDone: (res: { number: string; po_number: string }) => void }) {
  const [vendor, setVendor] = useState(start.vendor_id || vendors[0]?.id || '');
  const [want, setWant] = useState<Record<number, { on: boolean; qty: string; cost: string }>>(
    Object.fromEntries(start.lines.map((l) => [l.order_line, { on: true, qty: String(Number(l.open_qty)), cost: String(Number(l.unit_cost || 0)) }])));
  const [expected, setExpected] = useState('');
  const [rate, setRate] = useState('');
  const [notes, setNotes] = useState('');
  const [shipTo, setShipTo] = useState({ name: '', address: '', phone: '', email: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const f = start.lines[0];
  const chosen = start.lines.filter((l) => want[l.order_line]?.on);
  const sale = chosen.reduce((t, l) => t + Number(want[l.order_line].qty || 0) * l.sale_unit, 0);
  const cost = chosen.reduce((t, l) => t + Number(want[l.order_line].qty || 0) * Number(want[l.order_line].cost || 0), 0);
  const set = (line: number, patch: Partial<{ on: boolean; qty: string; cost: string }>) => setWant({ ...want, [line]: { ...want[line], ...patch } });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const res = await rpc<{ number: string; po_number: string }>('inventory', 'drop_ship_create', { p_data: {
          source: start.source, order_id: start.order_id, vendor_id: vendor, expected_date: expected || null, exchange_rate: rate || null, notes,
          ship_to: shipTo, lines: chosen.map((l) => ({ order_line: l.order_line, quantity: Number(want[l.order_line].qty), unit_cost: Number(want[l.order_line].cost) })) } });
        onDone(res);
      } catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={`Drop ship ${f.order} for ${f.customer}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">This raises a purchase order to the supplier with the customer's address, in {f.currency}, and sends it for approval. Nothing comes into stock.</p>
        <div className="form-grid">
          <label>Supplier who ships it
            <select required value={vendor} onChange={(e) => setVendor(e.target.value)}>
              <option value="">Choose a supplier</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label>Expected by<input type="date" min={today()} value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
          <label>Exchange rate<input type="number" min="0" step="any" placeholder="Only if not your base currency" value={rate} onChange={(e) => setRate(e.target.value)} /></label>
        </div>
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          <table>
            <thead><tr><th><span className="sr-only">Include</span></th><th>Line</th><th className="num">Quantity</th><th className="num">Supplier price</th><th className="num">Sale each</th></tr></thead>
            <tbody>
              {start.lines.map((l) => (
                <tr key={l.order_line}>
                  <td><input type="checkbox" aria-label={`Include ${l.description}`} checked={want[l.order_line]?.on} onChange={(e) => set(l.order_line, { on: e.target.checked })} /></td>
                  <td className="wrap">{l.description}<span className="muted small" style={{ display: 'block' }}>{num(l.open_qty)} still to send</span></td>
                  <td className="num"><input aria-label={`Quantity of ${l.description}`} type="number" min="0" step="any" max={l.open_qty} style={{ width: 90 }}
                    value={want[l.order_line]?.qty} onChange={(e) => set(l.order_line, { qty: e.target.value })} /></td>
                  <td className="num"><input aria-label={`Supplier price of ${l.description}`} type="number" min="0" step="any" style={{ width: 100 }}
                    value={want[l.order_line]?.cost} onChange={(e) => set(l.order_line, { cost: e.target.value })} /></td>
                  <td className="num">{money(l.sale_unit, l.currency)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="small">Sale {money(sale, f.currency)}, supplier cost {money(cost, f.currency)}, margin <strong>{money(sale - cost, f.currency)}</strong>{sale > 0 && ` (${Math.round(((sale - cost) / sale) * 1000) / 10}%)`}</p>
        <details>
          <summary className="small">Change the ship-to address</summary>
          <p className="muted small">Leave blank to use the address on the order.</p>
          <div className="form-grid">
            <label>Name<input maxLength={200} value={shipTo.name} onChange={(e) => setShipTo({ ...shipTo, name: e.target.value })} /></label>
            <label>Address<input maxLength={600} value={shipTo.address} onChange={(e) => setShipTo({ ...shipTo, address: e.target.value })} /></label>
            <label>Phone<input maxLength={40} value={shipTo.phone} onChange={(e) => setShipTo({ ...shipTo, phone: e.target.value })} /></label>
            <label>Email<input type="email" maxLength={254} value={shipTo.email} onChange={(e) => setShipTo({ ...shipTo, email: e.target.value })} /></label>
          </div>
        </details>
        <label>Notes<input maxLength={500} placeholder="Optional, kept with the drop ship" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !chosen.length || !vendor} aria-busy={busy || undefined}>{busy ? 'Raising…' : 'Raise purchase order'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ConfirmModal({ d, onClose, onDone }: { d: Ds; onClose: () => void; onDone: () => void }) {
  const [ref, setRef] = useState(d.supplier_ref || '');
  const [promised, setPromised] = useState(d.promised_on || '');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault(); setError('');
    run(async () => {
      try { await rpc('inventory', 'drop_ship_confirm', { p_id: d.id, p_data: { supplier_ref: ref, promised_on: promised || null, note } }); onDone(); }
      catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={`${d.vendor} confirmed ${d.po_number || d.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Their order reference<input maxLength={100} placeholder="Optional" value={ref} onChange={(e) => setRef(e.target.value)} /></label>
          <label>Ship date they promised<input type="date" value={promised} onChange={(e) => setPromised(e.target.value)} /></label>
          <label>Note<input maxLength={500} placeholder="Optional" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save confirmation'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ShipModal({ d, onClose, onDone }: { d: Ds; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(today());
  const [carrier, setCarrier] = useState('');
  const [tracking, setTracking] = useState('');
  const [qty, setQty] = useState<Record<string, string>>(Object.fromEntries(d.lines.map((l) => [l.id, String(Number(l.quantity))])));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault(); setError('');
    run(async () => {
      try {
        await rpc('inventory', 'drop_ship_ship', { p_id: d.id, p_data: { shipped_on: date, carrier, tracking_number: tracking,
          lines: d.lines.map((l) => ({ id: l.id, shipped_qty: Number(qty[l.id] || 0) })) } });
        onDone();
      } catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={`${d.vendor} shipped ${d.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">{d.source === 'revenue' ? `${d.order} is marked fulfilled and can be invoiced. ` : `${d.order} is marked shipped with this tracking. `}No stock moves. Anything short shipped goes back to the lines waiting for a PO.</p>
        <div className="form-grid">
          <label>Shipped on<input type="date" required max={today()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Carrier<input required maxLength={80} placeholder="DHL, Aramex, supplier's own van" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking number<input required maxLength={100} value={tracking} onChange={(e) => setTracking(e.target.value)} /></label>
        </div>
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          <table>
            <thead><tr><th>Line</th><th className="num">Ordered</th><th className="num">Shipped</th></tr></thead>
            <tbody>{d.lines.map((l) => (
              <tr key={l.id}><td className="wrap">{l.description}</td><td className="num">{num(l.quantity)}</td>
                <td className="num"><input aria-label={`Shipped of ${l.description}`} type="number" min="0" step="any" max={l.quantity} style={{ width: 90 }}
                  value={qty[l.id]} onChange={(e) => setQty({ ...qty, [l.id]: e.target.value })} /></td></tr>
            ))}</tbody>
          </table>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Mark shipped'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function DeliverModal({ d, onClose, onDone }: { d: Ds; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(today());
  const [by, setBy] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault(); setError('');
    run(async () => {
      try { await rpc('inventory', 'drop_ship_deliver', { p_id: d.id, p_data: { delivered_on: date, received_by: by } }); onDone(); }
      catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={`${d.number} delivered to ${d.ship_to_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Delivered on<input type="date" required min={d.shipped_on || undefined} max={today()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Signed for by<input maxLength={120} placeholder="Optional" value={by} onChange={(e) => setBy(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Mark delivered'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RuleModal({ rule, vendors, items, onClose, onDone }: { rule: Partial<Rule>; vendors: Overview['vendors']; items: Overview['items']; onClose: () => void; onDone: () => void }) {
  const [scope, setScope] = useState<'item' | 'supplier'>(rule.id && !rule.item_id ? 'supplier' : 'item');
  const [item, setItem] = useState(rule.item_id || '');
  const [vendor, setVendor] = useState(rule.vendor_id || '');
  const [cost, setCost] = useState(rule.unit_cost === null || rule.unit_cost === undefined ? '' : String(rule.unit_cost));
  const [lead, setLead] = useState(rule.lead_days === null || rule.lead_days === undefined ? '' : String(rule.lead_days));
  const [active, setActive] = useState(rule.active !== false);
  const [notes, setNotes] = useState(rule.notes || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault(); setError('');
    run(async () => {
      try {
        await rpc('inventory', 'drop_ship_save_rule', { p_data: { id: rule.id || null, item_id: scope === 'item' ? item : null, vendor_id: vendor,
          unit_cost: cost === '' ? null : Number(cost), lead_days: lead === '' ? null : Number(lead), active, notes } });
        onDone();
      } catch (err) { setError(msg(err)); }
    });
  };
  return (
    <Modal title={rule.id ? 'Edit drop-ship setting' : 'Drop ship from a supplier'} onClose={onClose}>
      <form onSubmit={submit}>
        <Segmented label="Applies to" value={scope} onChange={setScope} options={[{ value: 'item', label: 'One item' }, { value: 'supplier', label: 'Every item from a supplier' }]} />
        <div className="form-grid" style={{ marginTop: 'var(--s-3)' }}>
          {scope === 'item' && <label>Item
            <select required value={item} onChange={(e) => { setItem(e.target.value); const it = items.find((x) => x.id === e.target.value); if (it?.vendor_id && !vendor) setVendor(it.vendor_id); }}>
              <option value="">Choose an item</option>
              {items.map((i) => <option key={i.id} value={i.id}>{i.name} ({i.sku})</option>)}
            </select></label>}
          <label>Supplier who ships it
            <select required value={vendor} onChange={(e) => setVendor(e.target.value)}>
              <option value="">Choose a supplier</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select></label>
          <label>Supplier price<input type="number" min="0" step="any" placeholder="Blank uses average cost" value={cost} onChange={(e) => setCost(e.target.value)} /></label>
          <label>Lead time in days<input type="number" min="0" max="365" step="1" placeholder="Optional" value={lead} onChange={(e) => setLead(e.target.value)} /></label>
          <label>Notes<input maxLength={500} placeholder="Optional" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
          <label className="checkbox"><input type="checkbox" checked={active} onChange={(e) => setActive(e.target.checked)} /> On</label>
        </div>
        {scope === 'supplier' && <p className="muted small">Covers every item whose preferred supplier is this one. An item's own setting wins.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save setting'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
