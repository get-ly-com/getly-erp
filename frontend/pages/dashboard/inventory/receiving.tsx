import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import ReceivedNotBilled from '@/components/ReceivedNotBilled';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { UnitSelect, unitFactor, useItemUnits } from '@/components/StockUnits';
import { toast } from '@/components/Toast';
import { TraceButton } from '@/components/TraceChain';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { RecordFieldInputs, useRecordFields } from '@/components/RecordCustomFields';
import { useStockControls } from '@/lib/stockControls';
import ScanBar, { ScannedItem } from '@/components/ScanBar';

export default function Receiving() {
  return <AppShell><ReceivingApp /></AppShell>;
}

function ReceivingApp() {
  const { data, error, reload: reloadOrders } = useProcure<any>('receiving_overview');
  // Delivery notices suppliers sent from their portal: what is on the way, with lots and dates
  const { data: noticeData, reload: reloadNotices } = useProcure<any[]>('delivery_notices_open');
  const reload = async () => { await Promise.all([reloadOrders(), reloadNotices()]); };
  const [places, setPlaces] = useState<any[]>([]);
  const [receiving, setReceiving] = useState<{ order: any; notice?: any } | null>(null);
  const [lotItems, setLotItems] = useState<string[]>([]);

  useEffect(() => {
    rpc<string[]>('inventory', 'lot_items').then((ids) => setLotItems(ids || [])).catch(() => setLotItems([]));
  }, []);

  useEffect(() => {
    api.get('/api/inventory/locations').then((rows) => setPlaces(rows.filter((p: any) => p.active))).catch(() => setPlaces([]));
  }, []);

  const orders: any[] = data?.orders || [];
  // Only notices whose order still has something to receive
  const notices: any[] = (noticeData || []).filter((n: any) => orders.some((o) => o.id === n.po_id));
  const noticeFor = (order: any) => notices.find((n) => n.po_id === order.id);
  const late = orders.filter((order) => order.late).length;
  // ?late=1 (from the command palette) shows only orders past their expected date
  const router = useRouter();
  const onlyLate = router.query.late === '1';
  const [show, setShowState] = useState<'all' | 'late' | 'partly'>('all');
  const [search, setSearch] = useState('');
  const view = onlyLate ? 'late' : show;
  const setShow = (v: 'all' | 'late' | 'partly') => {
    setShowState(v);
    if (onlyLate && v !== 'late') router.replace('/dashboard/inventory/receiving', undefined, { shallow: true });
  };
  const q = search.trim().toLowerCase();
  const shown = orders.filter((order) => (view === 'all' || (view === 'late' ? order.late : order.partly))
    && (!q || `${order.po_number} ${order.vendor} ${order.lines.map((l: any) => l.description).join(' ')}`.toLowerCase().includes(q)));
  const partly = orders.filter((o) => o.partly).length;
  const filtered = Boolean(q) || view !== 'all';
  const clear = () => { setSearch(''); setShow('all'); };
  const dropNotice = async (notice: any) => {
    if (!window.confirm(`Drop ${notice.number}? Use this if the supplier's notice was wrong or the goods aren't coming. The order stays open.`)) return;
    try {
      await call('close_delivery_notice', { p_notice: notice.id, p_cancel: true });
      await reloadNotices();
      toast.success(`${notice.number} dropped`);
    } catch (err: any) {
      toast.error('Could not drop it', { detail: err.message });
    }
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Goods in" line="Record what arrives against its purchase order, even a part delivery. Stock goes on the shelf straight away." />
      <InventoryNav />
      <ErrorNotice title="Could not load deliveries" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'order' : 'orders'} shown</p>

      {!data ? <SkeletonStats count={3} /> : (
        <>
          <Attention tone="bad" clear="No delivery is late." points={[
            late > 0 && { label: `${late} ${late === 1 ? 'delivery is' : 'deliveries are'} past the expected date. Chase the supplier.`, action: 'Show late', onClick: () => setShow('late') },
            partly > 0 && { label: `${partly} part delivered, the rest still to come`, action: 'Show', onClick: () => setShow('partly') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Orders to receive" value={orders.length} note={`${partly} part delivered`} />
            <Stat label="Late" value={late} tone={late ? 'bad' : 'good'} note="past the expected date" />
            <Stat label="Received, not billed yet" value={money(data.grni)} note="on account 2150. Open three-way match" href="/dashboard/inventory/matching" />
          </div>
        </>
      )}

      <p className="muted small">
        Goods that arrive are valued at the order price until the bill comes in (account 2150 Goods Received Not Billed). When the bill is approved,
        the stock takes the price on the bill, so it is never counted twice. Rejected units don't go into stock and count against the supplier's quality score.
      </p>

      <ReceivedNotBilled />

      {notices.length > 0 && (
        <>
          <h2>On the way</h2>
          <p className="muted small" style={{ marginTop: 0 }}>Suppliers told you about these in their portal. Receiving one opens with what they said they sent; change anything that's different.</p>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Notice</th><th>Order</th><th className={styles.hideSm}>Supplier</th><th>Arrives</th><th className={styles.hideSm}>Sent</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {notices.map((notice) => {
                  const order = orders.find((o) => o.id === notice.po_id);
                  return (
                    <tr key={notice.id}>
                      <td><span className={ops.ref}>{notice.number}</span>{notice.tracking && <span className={ops.sub}>{notice.carrier ? `${notice.carrier} · ` : ''}{notice.tracking}</span>}</td>
                      <td>{notice.po_number}</td>
                      <td className={styles.hideSm}>{notice.vendor}</td>
                      <td>{formatDate(notice.arrive_date)}{notice.arrive_date < today() && <span className="badge overdue" style={{ marginLeft: 6 }}>Due</span>}</td>
                      <td className={`wrap small ${styles.hideSm}`}>
                        {(notice.lines || []).map((l: any) => {
                          const line = order?.lines.find((x: any) => x.po_line === l.po_line);
                          return `${qty(l.quantity)} × ${line?.description || `line ${l.po_line}`}${l.lot_number ? ` (lot ${l.lot_number})` : ''}`;
                        }).join(', ')}
                        {notice.note && <span className={ops.sub}>{notice.note}</span>}
                      </td>
                      <td><div className="row-actions">
                        <button type="button" className="small" aria-label={`Drop notice ${notice.number}`} onClick={() => dropNotice(notice)}>Drop</button>
                        <button type="button" className="primary small" aria-label={`Receive notice ${notice.number}`} onClick={() => order && setReceiving({ order, notice })}>Receive</button>
                      </div></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </>
      )}

      {data && orders.length > 0 && (
        <div className={styles.toolbar}>
          <SearchBox value={search} onChange={setSearch} label="Search orders" placeholder="Order, supplier or item" />
          <Segmented label="Show" value={view} onChange={setShow} options={[
            { value: 'all', label: `All ${orders.length}` },
            { value: 'late', label: `Late ${late}` },
            { value: 'partly', label: `Part delivered ${partly}` }
          ]} />
        </div>
      )}
      {!data ? <SkeletonTable rows={4} columns={6} /> : orders.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inventory" title="Nothing on its way" line="Every approved order has arrived. New orders show here once they're approved."
            action={{ label: 'See purchase requests', href: '/dashboard/inventory/requests' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="search" tone={view === 'late' && !q ? 'done' : 'plain'} title={view === 'late' && !q ? 'No deliveries are late' : 'No orders match'}
            line="Everything else to receive is still listed under All." action={filtered ? { label: 'Clear filters', onClick: clear } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Order</th><th className={styles.hideSm}>Supplier</th><th>Expected</th><th className={styles.hideSm}>Still to come</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((order) => {
                const left = order.lines.filter((line: any) => Number(line.outstanding) > 0);
                return (
                  <tr key={order.id}>
                    <td><span className={ops.title}>{order.po_number}</span><span className={ops.sub}>ordered {formatDate(order.order_date)}</span></td>
                    <td className={styles.hideSm}>{order.vendor}</td>
                    <td>
                      {order.expected_date ? formatDate(order.expected_date) : <span className="muted">Not set</span>}
                      {order.late && <span className="badge overdue" style={{ marginLeft: 6 }}>Late</span>}
                    </td>
                    <td className={`wrap small ${styles.hideSm}`}>{left.map((line: any) => `${qty(line.outstanding)} × ${line.description}`).join(', ')}
                      {order.partly && <span className={ops.sub}>Part delivered</span>}
                      {noticeFor(order) && <span className={ops.sub}>Supplier sent {noticeFor(order).number}</span>}</td>
                    <td><div className="row-actions"><TraceButton kind="po" id={order.id} label={order.po_number} /><button type="button" className="primary small" aria-label={`Receive ${order.po_number}`} onClick={() => setReceiving({ order, notice: noticeFor(order) })}>Receive</button></div></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <h2>Recent deliveries</h2>
      {!data ? <SkeletonTable rows={3} columns={5} /> : (data.receipts || []).length === 0 ? (
        <div className="card"><EmptyState compact icon="inventory" title="No deliveries recorded yet" line="Press Receive on an order above when goods arrive." /></div>
      ) : (
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Receipt</th><th>Date</th><th className={styles.hideSm}>Order</th><th className={styles.hideMd}>Supplier</th><th className={styles.hideMd}>Where</th><th className={styles.hideSm}>What came</th><th><span className="sr-only">Trace</span></th></tr></thead>
          <tbody>
            {(data?.receipts || []).map((row: any) => (
              <tr key={row.id}>
                <td><span className={ops.ref}>{row.number}</span>{row.delivery_ref && <span className={ops.sub}>Note {row.delivery_ref}</span>}</td>
                <td>{formatDate(row.received_on)}</td>
                <td className={styles.hideSm}>{row.po_number}</td>
                <td className={styles.hideMd}>{row.vendor}</td>
                <td className={styles.hideMd}>{row.location}</td>
                <td className={`wrap small ${styles.hideSm}`}>
                  {row.lines.map((line: any, i: number) => (
                    <div key={i}>
                      {qty(line.quantity)} × {line.description}{line.bin && <> in <span className={ops.bin}>{line.bin}</span></>}
                      {Number(line.rejected) > 0 && <span className={ops.bad}> ({qty(line.rejected)} rejected{line.reason ? `: ${line.reason}` : ''})</span>}
                    </div>
                  ))}
                  {row.notes && <span className={ops.sub}>{row.notes}</span>}
                </td>
                <td><div className="row-actions"><Link className="button small" href={`/dashboard/inventory/print/receipt/${row.id}`} aria-label={`Print ${row.number}`}>Print</Link><TraceButton kind="receipt" id={row.id} label={row.number} /></div></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      )}

      {receiving && (
        <ReceiveForm order={receiving.order} notice={receiving.notice} places={places} lotItems={lotItems} bins={data?.bins || []} onClose={() => setReceiving(null)}
          onDone={async (result) => {
            const notice = receiving.notice;
            setReceiving(null);
            // The delivery is in, so the supplier's notice is done. The receipt is already saved, so a failure here only leaves the notice listed.
            if (notice) await call('close_delivery_notice', { p_notice: notice.id }).catch(() => undefined);
            await reload();
            toast.success(`${result.number} recorded`, { detail: `Goods for ${result.po_number} are in stock` });
          }} />
      )}
    </div>
  );
}

function ReceiveForm({ order, notice, places, bins, lotItems, onClose, onDone }: { order: any; notice?: any; places: any[]; bins: any[]; lotItems: string[]; onClose: () => void; onDone: (result: any) => void }) {
  const main = places.find((p) => p.is_main)?.id || places[0]?.id || '';
  const [place, setPlace] = useState(main);
  const [date, setDate] = useState(today());
  const [ref, setRef] = useState(notice ? [notice.number, notice.tracking].filter(Boolean).join(' ').slice(0, 60) : '');
  const [notes, setNotes] = useState('');
  const custom = useRecordFields('receipt');
  const { controls } = useStockControls();
  // From a supplier's notice: what they said they sent, in base units, with their lot and expiry
  const said = (line: any) => (notice?.lines || []).find((l: any) => l.po_line === line.po_line);
  const [lines, setLines] = useState<any[]>(order.lines.map((line: any) => {
    const sent = said(line);
    return {
      ...line, arriving: sent ? String(Math.min(Number(sent.quantity), Number(line.outstanding))) : '', rejected: '', reason: '', bin_id: line.home_bin || '',
      lot_number: sent?.lot_number || '', expiry_date: sent?.expiry_date || '', entry_unit: sent ? '' : line.uom || ''
    };
  }));
  // Lines can be counted in a case or box; the server turns that into base units (migration 893)
  const units = useItemUnits();
  const ordered = (line: any) => (line.uom ? { name: line.uom, factor: Number(line.uom_factor) } : undefined);
  const factor = (line: any) => unitFactor(units[line.item_id], line.entry_unit, ordered(line));
  const tracks = (line: any) => !!line.item_id && lotItems.includes(line.item_id);
  const anyLots = lines.some(tracks);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const placeBins = bins.filter((bin) => bin.location_id === place);
  const set = (index: number, changes: any) => setLines(lines.map((line, i) => (i === index ? { ...line, ...changes } : line)));

  // Each scan adds one (in the unit shown on the line) to the first line for that item that still has room
  // Read and write through a ref so quick scans in a row each see the last one
  const latest = useRef(lines);
  latest.current = lines;
  const scan = (_code: string, item: ScannedItem) => {
    if (!item) return '';
    const lines = latest.current;
    const room = (line: any) => Number(line.arriving || 0) * factor(line) < Number(line.outstanding);
    const index = lines.findIndex((line) => line.item_id === item.item_id && room(line));
    const any = lines.findIndex((line) => line.item_id === item.item_id);
    if (index < 0 && any < 0) return '';
    const at = index >= 0 ? index : any;
    const line = lines[at];
    const next = Number(line.arriving || 0) + 1;
    const updated = lines.map((row, i) => (i === at ? { ...row, arriving: String(next) } : row));
    latest.current = updated;
    setLines(updated);
    return index >= 0
      ? `${next} × ${line.description}${line.entry_unit ? ` (${line.entry_unit})` : ''}`
      : `${next} × ${line.description}: more than is still to come`;
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const p_data = {
          location_id: place, received_on: date, delivery_ref: ref, notes,
          lines: lines.map((line) => ({ po_line: line.po_line, quantity: line.arriving || '0', rejected: line.rejected || '0', reject_reason: line.reason, bin_id: placeBins.some((b) => b.id === line.bin_id) ? line.bin_id : '',
            ...(tracks(line) ? { lot_number: line.lot_number, expiry_date: line.expiry_date } : {}),
            ...(line.item_id && line.entry_unit ? { unit: line.entry_unit } : {}) }))
        };
        // Items that track lots go through the lot-aware receive; everything else is received exactly as before
        const result: any = anyLots ? await rpc('inventory', 'receive_with_lots', { p_po: order.id, p_data }) : await call('receive', { p_po: order.id, p_data });
        // The goods are in now, so a problem with the custom fields must not look like a failed delivery
        await custom.save(result.id).catch((err: any) => toast.error(`${result.number} is saved, but not its custom fields`, { detail: err.message }));
        onDone(result);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Receive ${order.po_number} from ${order.vendor}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Arrived at
            <select value={place} onChange={(e) => setPlace(e.target.value)}>
              {places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
          <label>Date<input type="date" required max={today()} min={order.order_date} value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Delivery note<input maxLength={60} placeholder="Optional" value={ref} onChange={(e) => setRef(e.target.value)} /></label>
        </div>
        {notice && <p className="muted small" style={{ margin: 'var(--s-3) 0 0' }}>Filled in from {notice.vendor}'s notice {notice.number}. Count what's really there and change anything that's different.</p>}
        <div style={{ margin: 'var(--s-3) 0 0' }}><ScanBar label="Scan what arrived" onScan={scan} /></div>
        <div className={ops.spread} style={{ margin: 'var(--s-3) 0 var(--s-2)' }}>
          <span className="muted small">Enter or scan what arrived. Leave a line blank if none of it came.</span>
          <button type="button" className="small" onClick={() => setLines(lines.map((line) => {
            const whole = Number(line.outstanding) / factor(line);
            return Number.isInteger(whole) ? { ...line, arriving: String(whole) } : { ...line, entry_unit: '', arriving: String(Number(line.outstanding)) };
          }))}>Everything arrived</button>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th className="num">Ordered</th><th className="num">Still to come</th><th className="num">Arrived</th><th className="num">Rejected</th><th>Bin</th>{anyLots && <th>Lot and expiry</th>}</tr></thead>
            <tbody>
              {lines.map((line, index) => (
                <tr key={line.po_line}>
                  <td className="wrap">{line.description}{Number(line.received) > 0 && <span className={ops.sub}>{qty(line.received)} came before</span>}</td>
                  <td className="num">{qty(line.quantity)}{line.uom && Number(line.uom_factor) > 1 && <span className={ops.sub}>{qty(Number(line.quantity) / Number(line.uom_factor))} {line.uom}</span>}</td>
                  <td className="num">{qty(line.outstanding)}</td>
                  <td className="num"><input aria-label={`Arrived of ${line.description}`} className={ops.pickInput} type="number" min="0" step={line.item_id ? '1' : '0.01'}
                    value={line.arriving} onChange={(e) => set(index, { arriving: e.target.value })} />
                    {line.item_id && (units[line.item_id] || line.uom) && (
                      <div style={{ marginTop: 4 }}>
                        <UnitSelect label={`Unit for ${line.description}`} units={units[line.item_id] || { item_id: line.item_id, base: line.unit, units: [] }}
                          extra={ordered(line)} value={line.entry_unit} onChange={(entry_unit) => set(index, { entry_unit })} />
                        {line.entry_unit && Number(line.arriving) > 0 && <span className={ops.sub}>= {qty(Number(line.arriving) * factor(line))} {line.unit}</span>}
                      </div>
                    )}</td>
                  <td className="num">
                    <input aria-label={`Rejected of ${line.description}`} className={ops.pickInput} type="number" min="0" step={line.item_id ? '1' : '0.01'}
                      value={line.rejected} onChange={(e) => set(index, { rejected: e.target.value })} />
                    {Number(line.rejected) > 0 && <input aria-label="Why rejected" placeholder="Why?" maxLength={200} style={{ marginTop: 4, width: 120 }} value={line.reason} onChange={(e) => set(index, { reason: e.target.value })} />}
                  </td>
                  <td>
                    {line.item_id ? (
                      <select aria-label={`Bin for ${line.description}`} value={line.bin_id} onChange={(e) => set(index, { bin_id: e.target.value })}>
                        <option value="">No bin</option>
                        {placeBins.map((bin) => <option key={bin.id} value={bin.id}>{bin.code}</option>)}
                      </select>
                    ) : <span className="muted small">Not stock</span>}
                  </td>
                  {anyLots && (
                    <td>
                      {tracks(line) ? (
                        <div style={{ display: 'grid', gap: 4 }}>
                          <input aria-label={`Lot number for ${line.description}`} placeholder={controls?.auto_lots ? 'Made for you' : 'Lot number'} maxLength={60} style={{ width: 130 }}
                            required={!controls?.auto_lots && Number(line.arriving || 0) - Number(line.rejected || 0) > 0} value={line.lot_number} onChange={(e) => set(index, { lot_number: e.target.value })} />
                          <input aria-label={`Expiry date for ${line.description}`} type="date" title="Expiry date (optional)" style={{ width: 130 }}
                            value={line.expiry_date} onChange={(e) => set(index, { expiry_date: e.target.value })} />
                        </div>
                      ) : <span className="muted small">No lots</span>}
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <label>Notes<input maxLength={500} placeholder="Damage, late driver, anything worth keeping" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        <RecordFieldInputs custom={custom} />
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Recording…' : 'Record delivery'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
