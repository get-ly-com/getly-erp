import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { Facts, PageHead } from '@/components/AccountingKit';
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
import SignatureModal from '@/components/SignatureModal';
import { docRef, useStockControls } from '@/lib/stockControls';
import TransferGaps from '@/components/TransferGaps';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

export default function Transfers() {
  return <AppShell><TransfersApp /></AppShell>;
}

type Place = { id: string; name: string; is_main: boolean; active: boolean };
type Row = {
  id: string; number: number; status: Status; note: string | null; created_at: string; expected_on: string | null;
  carrier: string | null; tracking_ref: string | null; shipped_at: string | null; received_at: string | null;
  from_location: string; to_location: string; from_name: string; to_name: string; overdue: boolean;
  lines: number; units: number; outstanding: number; received: number; summary: string | null; staged: boolean;
};
type Overview = {
  places: Place[]; transit: { units: number; value: number }; transfers: Row[];
  counts: { draft: number; in_transit: number; overdue: number; done: number; cancelled: number };
};
type Line = {
  item_id: string; name: string; sku: string | null; unit: string; barcode: string | null; quantity: number; received: number;
  returned: number; lost: number; outstanding: number; at_source: number | null; unit_cost: number;
};
type Detail = Omit<Row, 'lines' | 'units' | 'outstanding' | 'received' | 'summary'> & {
  shipped_by: string | null; received_by: string | null; created_by: string | null; lines: Line[];
  events: { kind: string; note: string | null; lines: { name: string; quantity: number }[] | null; at: string; by: string | null }[];
};
type Status = 'draft' | 'requested' | 'approved' | 'in_transit' | 'done' | 'cancelled';
type Show = 'open' | Status | 'all';

const STATUS_LABEL: Record<Status, string> = { draft: 'Draft', requested: 'Requested', approved: 'Approved', in_transit: 'In transit', done: 'Received', cancelled: 'Cancelled' };
const STATUS_BADGE: Record<Status, string> = { draft: 'new', requested: 'low', approved: 'active', in_transit: 'pending', done: 'done', cancelled: 'cancelled' };
const EVENT_LABEL: Record<string, string> = {
  created: 'Draft started', updated: 'Draft changed', dispatched: 'Sent', received: 'Received',
  returned: 'Sent back to the source', lost: 'Written off as lost in transit', cancelled: 'Cancelled',
  requested: 'Requested', approved: 'Approved, stock held', rejected: 'Sent back to draft'
};
const OPEN: Status[] = ['draft', 'requested', 'approved', 'in_transit'];
const msg = (err: unknown) => (err instanceof Error ? err.message : 'Something went wrong');
const today = () => new Date().toISOString().slice(0, 10);

function StatusPill({ row }: { row: { status: Status; overdue: boolean } }) {
  return (
    <>
      <span className={`badge ${STATUS_BADGE[row.status]}`}>{STATUS_LABEL[row.status]}</span>
      {row.overdue && <> <span className="badge overdue">Late</span></>}
    </>
  );
}

function TransfersApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account ? account.canEdit !== false : false;
  const manager = Boolean(account?.isManager);
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<Show>('open');
  const [editing, setEditing] = useState<Partial<Detail> | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('inventory', 'transfer_overview'));
      setError('');
    } catch (err) {
      setError(msg(err));
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // Deep link: /dashboard/inventory/transfers?id=<transfer>
  useEffect(() => {
    const id = typeof router.query.id === 'string' ? router.query.id : null;
    if (id) setOpenId(id);
  }, [router.query.id]);

  const q = search.trim().toLowerCase();
  const rows = useMemo(() => (data?.transfers || []).filter((row) => {
    if (show === 'open' && !OPEN.includes(row.status)) return false;
    if (show !== 'open' && show !== 'all' && row.status !== show) return false;
    return !q || `${row.number} ${row.from_name} ${row.to_name} ${row.summary || ''} ${row.note || ''} ${row.carrier || ''} ${row.tracking_ref || ''}`.toLowerCase().includes(q);
  }), [data, show, q]);
  const sites = (data?.places || []).filter((p) => p.active);
  const overdue = (data?.transfers || []).filter((r) => r.overdue);
  const drafts = (data?.transfers || []).filter((r) => r.status === 'draft');
  const waiting = (data?.transfers || []).filter((r) => r.status === 'requested').length;
  const openCount = (data?.transfers || []).filter((r) => OPEN.includes(r.status)).length;

  const head = (
    <PageHead title="Transfers" line="Move stock between warehouses, shops and vans with a stage for goods on the road. Stock leaves the source when you send it and lands at the destination when it is received.">
      {canEdit && sites.length > 1 && <button type="button" className="primary" onClick={() => setEditing({})}>New transfer</button>}
    </PageHead>
  );

  return (
    <div className={`stack ${styles.screen}`}>
      {head}
      <InventoryNav />
      <ErrorNotice title="Could not load transfers" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${rows.length} ${rows.length === 1 ? 'transfer' : 'transfers'} shown` : 'Loading transfers'}</p>

      {!data ? <SkeletonStats count={4} /> : (
        <>
          <Attention tone={overdue.length ? 'bad' : 'warn'} clear="Nothing is late and no drafts are waiting to be sent." points={[
            overdue.length > 0 && { label: `${overdue.length} ${overdue.length === 1 ? 'transfer is' : 'transfers are'} past the expected date and not fully received. Check with the carrier or receive what arrived.`, action: 'Open', onClick: () => setOpenId(overdue[0].id) },
            drafts.length > 0 && { label: `${drafts.length} ${drafts.length === 1 ? 'draft is' : 'drafts are'} not sent yet, so the stock is still at the source.`, action: 'Show drafts', onClick: () => setShow('draft') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="In transit" value={money(data.transit.value)} note={`${data.transit.units} units on ${data.counts.in_transit} ${data.counts.in_transit === 1 ? 'transfer' : 'transfers'}`} />
            <Stat label="Late" value={data.counts.overdue} tone={data.counts.overdue ? 'bad' : 'good'} note="Past the expected date" />
            <Stat label="Drafts" value={data.counts.draft} tone={data.counts.draft ? 'warn' : undefined} note={waiting ? `${waiting} waiting for approval` : "Not sent yet"} />
            <Stat label="Received" value={data.counts.done} note={`${data.counts.cancelled} cancelled`} />
          </div>
          {account?.tenantId && <TransferGaps tenant={account.tenantId} />}
        </>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search transfers" placeholder="Number, place, item or tracking" />
        <Segmented label="Show" value={show} onChange={setShow} options={[
          { value: 'open', label: `Open ${openCount}` },
          { value: 'requested', label: `Requests${waiting ? ` ${waiting}` : ''}` },
          { value: 'approved', label: 'Approved' },
          { value: 'in_transit', label: 'In transit' },
          { value: 'draft', label: 'Drafts' },
          { value: 'done', label: 'Received' },
          { value: 'cancelled', label: 'Cancelled' },
          { value: 'all', label: 'All' }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={5} columns={6} /> : data.transfers.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="No transfers yet"
            line={sites.length > 1 ? 'Start a transfer when one place needs stock from another. Send it when it leaves and receive it when it lands.' : 'Add a second warehouse, shop or van first, then move stock between them here.'}
            action={sites.length > 1 && canEdit ? { label: 'New transfer', onClick: () => setEditing({}) } : { label: 'Go to warehouses', href: '/dashboard/inventory/locations' }} />
        </div>
      ) : rows.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No transfers match" line="Try another search or filter."
          action={{ label: 'Show all', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>#</th><th>From and to</th><th className={styles.hideSm}>Items</th><th>Status</th><th className={styles.hideMd}>Expected</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id} onClick={() => setOpenId(row.id)} style={{ cursor: 'pointer' }}>
                  <td><button type="button" className="link" onClick={(e) => { e.stopPropagation(); setOpenId(row.id); }}>{row.number}</button></td>
                  <td>{row.from_name} <span aria-hidden="true">→</span><span className="sr-only">to</span> {row.to_name}
                    <span className="muted small" style={{ display: 'block' }}>{formatDate(row.shipped_at || row.created_at)}{row.carrier ? ` · ${row.carrier}` : ''}</span></td>
                  <td className={`wrap ${styles.hideSm}`}>{row.summary || <span className="muted">No items</span>}
                    {row.status === 'in_transit' && row.received > 0 && <span className="muted small" style={{ display: 'block' }}>{row.outstanding} of {row.units} still on the way</span>}</td>
                  <td><StatusPill row={row} /></td>
                  <td className={styles.hideMd}>{row.expected_on ? formatDate(row.expected_on) : <span className="muted">—</span>}</td>
                  <td onClick={(e) => e.stopPropagation()}>
                    <div className="row-actions">
                      {canEdit && row.status === 'in_transit' && <button type="button" className="small" onClick={() => setOpenId(row.id)}>Receive</button>}
                      {canEdit && (row.status === 'draft' || row.status === 'approved') && <button type="button" className="small" onClick={() => setOpenId(row.id)}>Send</button>}
                      {manager && row.status === 'requested' && <button type="button" className="small" onClick={() => setOpenId(row.id)}>Review</button>}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {data && <p className="muted small">Moves made on the Warehouses page and by put-away arrive at once and show here as received. Stock in transit keeps its value in the books and can&apos;t be sold until it lands.</p>}

      {editing && data && (
        <TransferForm places={data.places} initial={editing} onClose={() => setEditing(null)}
          onSaved={async (id, sent) => { setEditing(null); await load(); setOpenId(id); toast.success(sent ? 'Transfer sent' : 'Draft saved', { detail: sent ? 'The stock has left the source and is in transit.' : 'Send it when the stock leaves.' }); }} />
      )}
      {openId && (
        <TransferDrawer id={openId} canEdit={canEdit} manager={manager} onClose={() => {
          setOpenId(null);
          if (router.query.id) router.replace('/dashboard/inventory/transfers', undefined, { shallow: true });
        }}
          onEdit={(d) => { setOpenId(null); setEditing(d); }} onChanged={load} />
      )}
    </div>
  );
}

// New transfer or a draft being changed
function TransferForm({ places, initial, onClose, onSaved }: {
  places: Place[]; initial: Partial<Detail>; onClose: () => void; onSaved: (id: string, sent: boolean) => void;
}) {
  const sites = places.filter((p) => p.active);
  const main = places.find((p) => p.is_main)?.id || sites[0]?.id || '';
  const [source, setSource] = useState(initial.from_location || main);
  const [target, setTarget] = useState(initial.to_location || sites.find((p) => p.id !== (initial.from_location || main))?.id || '');
  const [stock, setStock] = useState<{ item_id: string; name: string; sku: string | null; unit: string; quantity: number }[] | null>(null);
  const [lines, setLines] = useState<{ item_id: string; quantity: string }[]>(
    initial.lines?.length ? initial.lines.map((l) => ({ item_id: l.item_id, quantity: String(l.quantity) })) : [{ item_id: '', quantity: '' }]);
  const [expected, setExpected] = useState(initial.expected_on || '');
  const [carrier, setCarrier] = useState(initial.carrier || '');
  const [tracking, setTracking] = useState(initial.tracking_ref || '');
  const [note, setNote] = useState(initial.note || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!source) return;
    setStock(null);
    rpc('inventory', 'transfer_stock_at', { p_location: source }).then(setStock).catch((err) => { setStock([]); setError(msg(err)); });
  }, [source]);

  const held = (id: string) => stock?.find((s) => s.item_id === id)?.quantity || 0;
  const setLine = (i: number, field: 'item_id' | 'quantity', value: string) => setLines(lines.map((l, k) => (k === i ? { ...l, [field]: value } : l)));
  const short = lines.filter((l) => l.item_id && Number(l.quantity) > held(l.item_id));

  const submit = (send: boolean) => (event?: FormEvent) => {
    event?.preventDefault();
    return run(async () => {
      try {
        const chosen = lines.filter((l) => l.item_id && Number(l.quantity) > 0).map((l) => ({ item_id: l.item_id, quantity: Math.round(Number(l.quantity)) }));
        if (!chosen.length) throw new Error('Add at least one item with a quantity');
        const saved = await rpc<{ id: string }>('inventory', 'transfer_save', {
          p_id: initial.id || null,
          p_data: { from_location: source, to_location: target, lines: chosen, expected_on: expected || null, carrier, tracking_ref: tracking, note }
        });
        if (send) await rpc('inventory', 'transfer_dispatch', { p_id: saved.id, p_data: {} });
        onSaved(saved.id, send);
      } catch (err) {
        setError(msg(err));
      }
    });
  };

  return (
    <Modal title={initial.id ? `Change transfer ${initial.number}` : 'New transfer'} onClose={onClose}>
      <form onSubmit={submit(true)}>
        <div className="form-grid">
          <label>From
            <select required value={source} onChange={(e) => { setSource(e.target.value); setLines([{ item_id: '', quantity: '' }]); }}>
              {places.map((p) => <option key={p.id} value={p.id}>{p.name}{p.active ? '' : ' (archived)'}</option>)}
            </select>
          </label>
          <label>To
            <select required value={target} onChange={(e) => setTarget(e.target.value)}>
              <option value="">Choose…</option>
              {sites.filter((p) => p.id !== source).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        </div>
        <fieldset className="lines" style={{ border: 0, padding: 0, margin: '12px 0' }}>
          <legend className="small">Items</legend>
          {stock === null ? <p className="muted small">Loading what is at this place…</p> : stock.length === 0 ? (
            <p className="muted small">Nothing is in stock here yet.</p>
          ) : lines.map((line, i) => (
            <div key={i} className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
              <select aria-label={`Item ${i + 1}`} value={line.item_id} onChange={(e) => setLine(i, 'item_id', e.target.value)} style={{ minWidth: 0, flex: '1 1 220px' }}>
                <option value="">Choose an item…</option>
                {stock.map((s) => <option key={s.item_id} value={s.item_id} disabled={lines.some((l, k) => k !== i && l.item_id === s.item_id)}>{s.name}{s.sku ? ` (${s.sku})` : ''} · {s.quantity} here</option>)}
              </select>
              <input aria-label={`Quantity ${i + 1}`} type="number" inputMode="numeric" min="1" step="1" placeholder="Qty" value={line.quantity}
                onChange={(e) => setLine(i, 'quantity', e.target.value)} style={{ width: 90 }} />
              {lines.length > 1 && <button type="button" aria-label={`Remove item ${i + 1}`} onClick={() => setLines(lines.filter((_, k) => k !== i))}>×</button>}
            </div>
          ))}
          {stock && stock.length > 0 && <div><button type="button" className="link" onClick={() => setLines([...lines, { item_id: '', quantity: '' }])}>+ Add another item</button></div>}
          {short.length > 0 && <p className="small" role="alert">Only {held(short[0].item_id)} of {stock?.find((s) => s.item_id === short[0].item_id)?.name} here. You can save a draft, but it can&apos;t be sent until the stock is there.</p>}
        </fieldset>
        <div className="form-grid">
          <label>Expected to arrive<input type="date" min={today()} value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
          <label>Carrier or driver<input maxLength={80} placeholder="e.g. Own van, DHL" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking reference<input maxLength={120} value={tracking} onChange={(e) => setTracking(e.target.value)} /></label>
          <label>Note<input maxLength={500} placeholder="Optional" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || short.length > 0} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Send now'}</button>
          <button type="button" disabled={busy} onClick={() => submit(false)()}>Save draft</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TransferDrawer({ id, canEdit, manager, onClose, onEdit, onChanged }: {
  id: string; canEdit: boolean; manager: boolean; onClose: () => void; onEdit: (d: Detail) => void; onChanged: () => Promise<void>;
}) {
  const [d, setD] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [receive, setReceive] = useState<Record<string, string>>({});
  const [note, setNote] = useState('');
  const [ask, setAsk] = useState<null | 'return' | 'lost' | 'cancel' | 'delete'>(null);
  const [signing, setSigning] = useState(false);
  const { controls } = useStockControls();
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const got = await rpc<Detail>('inventory', 'transfer_get', { p_id: id });
      setD(got);
      setReceive(Object.fromEntries(got.lines.map((l) => [l.item_id, String(l.outstanding)])));
      setError('');
    } catch (err) {
      setError(msg(err));
    }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const act = (fn: () => Promise<unknown>, done: string, detail?: string) => run(async () => {
    try {
      await fn();
      toast.success(done, detail ? { detail } : undefined);
      setAsk(null); setNote('');
      await Promise.all([load(), onChanged()]);
    } catch (err) {
      setError(msg(err));
    }
  });

  const approve = () => {
    if (!d) return;
    if (controls?.sign_approvals) { setSigning(true); return; }
    act(() => rpc('inventory', 'transfer_approve', { p_id: d.id, p_note: note || null }), `Transfer ${d.number} approved`, `The stock at ${d.from_name} is held for it.`);
  };

  const outstanding = d?.lines.reduce((n, l) => n + l.outstanding, 0) || 0;
  const missingValue = d?.lines.reduce((n, l) => n + l.outstanding * Number(l.unit_cost || 0), 0) || 0;
  const receiving = d ? d.lines.map((l) => ({ item_id: l.item_id, quantity: Math.max(0, Math.round(Number(receive[l.item_id] || 0))) })).filter((l) => l.quantity > 0) : [];
  const shortAtSource = d?.status === 'draft' ? d.lines.filter((l) => (l.at_source ?? 0) < l.quantity) : [];
  const labelHref = d ? `/dashboard/inventory/labels?items=${d.lines.map((l) => `${l.item_id}:${Math.min(99, l.quantity)}`).join(',')}` : '';

  const footer = d && canEdit && (
    <div className="form-actions">
      {d.status === 'draft' && <>
        <button type="button" className="primary" disabled={busy || shortAtSource.length > 0}
          onClick={() => act(() => rpc('inventory', 'transfer_dispatch', { p_id: d.id, p_data: {} }), `Transfer ${d.number} sent`, 'The stock is now in transit.')}>Send now</button>
        <button type="button" disabled={busy} onClick={() => onEdit(d)}>Change</button>
        {manager
          ? <button type="button" disabled={busy} onClick={approve}>Approve and hold stock</button>
          : <button type="button" disabled={busy} onClick={() => act(() => rpc('inventory', 'transfer_request', { p_id: d.id, p_note: null }), `Transfer ${d.number} requested`, 'A manager can now approve it.')}>Ask for approval</button>}
        <button type="button" disabled={busy} onClick={() => setAsk('cancel')}>Cancel transfer</button>
        <button type="button" className="danger" disabled={busy} onClick={() => setAsk('delete')}>Delete</button>
      </>}
      {d.status === 'requested' && <>
        {manager
          ? <>
            <button type="button" className="primary" disabled={busy}
              onClick={approve}>Approve and hold stock</button>
            <button type="button" disabled={busy} onClick={() => act(() => rpc('inventory', 'transfer_reject', { p_id: d.id, p_note: note || null }), `Transfer ${d.number} sent back to draft`)}>Send back</button>
          </>
          : <span className="muted small">Waiting for a manager to approve.</span>}
        <button type="button" disabled={busy} onClick={() => setAsk('cancel')}>Cancel transfer</button>
      </>}
      {d.status === 'approved' && <>
        <button type="button" className="primary" disabled={busy}
          onClick={() => act(() => rpc('inventory', 'transfer_dispatch', { p_id: d.id, p_data: {} }), `Transfer ${d.number} sent`, 'The stock is now in transit.')}>Send now</button>
        {manager && <button type="button" disabled={busy} onClick={() => act(() => rpc('inventory', 'transfer_reject', { p_id: d.id, p_note: note || null }), `Transfer ${d.number} back to draft`, 'The stock is no longer held.')}>Undo approval</button>}
        <button type="button" disabled={busy} onClick={() => setAsk('cancel')}>Cancel transfer</button>
      </>}
      {d.status === 'in_transit' && <>
        <button type="button" className="primary" disabled={busy || receiving.length === 0}
          onClick={() => act(() => rpc('inventory', 'transfer_receive', { p_id: d.id, p_lines: receiving, p_note: note || null }), 'Stock received', `It is now at ${d.to_name}.`)}>
          Receive {receiving.reduce((n, l) => n + l.quantity, 0)} {receiving.reduce((n, l) => n + l.quantity, 0) === 1 ? 'unit' : 'units'}</button>
        {d.lines.some((l) => l.received > 0)
          ? <button type="button" disabled={busy} onClick={() => setAsk('return')}>Close the rest</button>
          : <button type="button" disabled={busy} onClick={() => setAsk('cancel')}>Cancel and send back</button>}
      </>}
      {d.status === 'cancelled' && !d.shipped_at && <button type="button" className="danger" disabled={busy} onClick={() => setAsk('delete')}>Delete</button>}
    </div>
  );

  return (
    <Drawer open title={d ? `Transfer ${docRef(controls?.prefix_transfer, d.number)}` : 'Transfer'} subtitle={d ? <>{d.from_name} → {d.to_name} · <StatusPill row={d} /></> : undefined} onClose={onClose} footer={footer || undefined} width={600}>
      <ErrorNotice message={error} />
      {!d ? <SkeletonTable rows={4} columns={3} /> : (
        <div className="stack">
          <Facts items={[
            ['From', d.from_name],
            ['To', d.to_name],
            ['Expected', d.expected_on ? formatDate(d.expected_on) : null],
            ['Carrier', d.carrier],
            ['Tracking', d.tracking_ref],
            ['Sent', d.shipped_at ? `${formatDate(d.shipped_at)}${d.shipped_by ? ` by ${d.shipped_by}` : ''}` : 'Not yet'],
            ['Last received', d.received_at ? `${formatDate(d.received_at)}${d.received_by ? ` by ${d.received_by}` : ''}` : null],
            ['Started by', d.created_by],
            ['Note', d.note]
          ]} />
          {shortAtSource.length > 0 && <p className="small" role="alert">{shortAtSource[0].name}: only {shortAtSource[0].at_source} at {d.from_name}, {shortAtSource[0].quantity} on this transfer. Change the quantity or wait for stock.</p>}
          {d.overdue && <p className="small" role="alert">This transfer is past its expected date. Receive what arrived and close the rest if something is missing.</p>}

          <div className="table-wrap">
            <table>
              <thead><tr><th>Item</th><th className="num">Sent</th><th className="num">Received</th>{d.status === 'in_transit' && <th className="num">Arrived now</th>}{d.lines.some((l) => l.returned || l.lost) && <th className="num">Back or lost</th>}</tr></thead>
              <tbody>
                {d.lines.map((l) => (
                  <tr key={l.item_id}>
                    <td>{l.name}{l.sku && <span className="muted small" style={{ display: 'block' }}>{l.sku}</span>}</td>
                    <td className="num">{l.quantity} <span className="muted small">{l.unit}</span></td>
                    <td className="num">{l.received}</td>
                    {d.status === 'in_transit' && (
                      <td className="num">{l.outstanding > 0 && canEdit ? (
                        <input type="number" inputMode="numeric" min={0} max={l.outstanding} step={1} style={{ width: 80 }} aria-label={`Arrived now: ${l.name}`}
                          value={receive[l.item_id] ?? ''} onChange={(e) => setReceive({ ...receive, [l.item_id]: e.target.value })} />
                      ) : <span className="muted">{l.outstanding > 0 ? l.outstanding : 'All in'}</span>}</td>
                    )}
                    {d.lines.some((x) => x.returned || x.lost) && <td className="num">{l.returned ? `${l.returned} back` : ''}{l.returned && l.lost ? ', ' : ''}{l.lost ? `${l.lost} lost` : ''}</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {d.status === 'in_transit' && canEdit && (
            <label>Note on this delivery<input maxLength={500} placeholder="Optional, e.g. one box dented" value={note} onChange={(e) => setNote(e.target.value)} /></label>
          )}
          {d.lines.length > 0 && <p className="small"><Link href={labelHref}>Print barcode labels for these items</Link> · <Link href={`/dashboard/inventory/print/transfer/${d.id}`}>Print this transfer</Link></p>}

          {d.events.length > 0 && (
            <section>
              <h3>History</h3>
              <ol className="plain" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                {d.events.map((e, i) => (
                  <li key={i} style={{ padding: '6px 0', borderBottom: '1px solid var(--border)' }}>
                    <strong>{EVENT_LABEL[e.kind] || e.kind}</strong> <span className="muted small">{formatDate(e.at)}{e.by ? ` · ${e.by}` : ''}</span>
                    {e.lines && e.lines.length > 0 && <div className="small">{e.lines.map((l) => `${l.quantity} × ${l.name}`).join(', ')}</div>}
                    {e.note && <div className="small muted">{e.note}</div>}
                  </li>
                ))}
              </ol>
            </section>
          )}
        </div>
      )}

      {signing && d && (
        <SignatureModal title={`Approve transfer ${docRef(controls?.prefix_transfer, d.number)}`} action="Sign and approve" onClose={() => setSigning(false)}
          line={`${d.from_name} to ${d.to_name}. The stock is held for this transfer, and your signature prints on it.`}
          onSign={async (name, signature) => {
            await rpc('inventory', 'transfer_approve_signed', { p_id: d.id, p_note: note || null, p_name: name, p_signature: signature });
            setSigning(false);
            toast.success(`Transfer ${d.number} approved`, { detail: `The stock at ${d.from_name} is held for it.` });
            await Promise.all([load(), onChanged()]);
          }} />
      )}

      {ask && d && (
        <Modal title={ask === 'delete' ? `Delete transfer ${d.number}?` : ask === 'cancel' ? `Cancel transfer ${d.number}?` : `Close transfer ${d.number}`} onClose={() => setAsk(null)}>
          {ask === 'delete' && <p>The draft goes for good. No stock has moved on it.</p>}
          {ask === 'cancel' && <p>{d.status !== 'in_transit' ? 'The draft is kept as cancelled. No stock moves.' : `Everything on the road goes back to ${d.from_name}.`}</p>}
          {(ask === 'return' || ask === 'lost') && (
            <>
              <p>{outstanding} {outstanding === 1 ? 'unit has' : 'units have'} not arrived. What happened to {outstanding === 1 ? 'it' : 'them'}?</p>
              <Segmented label="Missing stock" value={ask} onChange={(v) => setAsk(v as 'return' | 'lost')} options={[
                { value: 'return', label: `Back at ${d.from_name}` },
                { value: 'lost', label: 'Lost or damaged' }
              ]} />
              {ask === 'lost' && <p className="small">{manager ? `This writes off ${money(missingValue)} at cost (stock adjustment in the books).` : 'Only owners and admins can write stock off. Ask one of them to close it.'}</p>}
            </>
          )}
          {ask !== 'delete' && <label>{ask === 'lost' ? 'What happened' : 'Note'}<input maxLength={500} required={ask === 'lost'} value={note} onChange={(e) => setNote(e.target.value)} /></label>}
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button type="button" className={ask === 'delete' || ask === 'lost' ? 'danger' : 'primary'} disabled={busy || (ask === 'lost' && (!manager || !note.trim()))} aria-busy={busy || undefined}
              onClick={() => {
                if (ask === 'delete') return run(async () => {
                  try { await rpc('inventory', 'transfer_delete', { p_id: d.id }); toast.success(`Transfer ${d.number} deleted`); await onChanged(); onClose(); }
                  catch (err) { setError(msg(err)); }
                });
                if (ask === 'cancel') return act(() => rpc('inventory', 'transfer_cancel', { p_id: d.id, p_note: note || null }), `Transfer ${d.number} cancelled`);
                return act(() => rpc('inventory', 'transfer_close_short', { p_id: d.id, p_action: ask, p_note: note || null }),
                  ask === 'lost' ? 'Missing stock written off' : `Missing stock is back at ${d.from_name}`);
              }}>
              {ask === 'delete' ? 'Delete' : ask === 'cancel' ? 'Cancel transfer' : ask === 'lost' ? 'Write off' : 'Send back'}
            </button>
            <button type="button" onClick={() => setAsk(null)}>Keep it</button>
          </div>
        </Modal>
      )}
    </Drawer>
  );
}
