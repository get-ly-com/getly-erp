import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

// Supplier-owned stock (inbound consignment): it sits at your place, you pay only for what you use.
export default function SupplierStock() {
  return <AppShell><SupplierStockApp /></AppShell>;
}

type Held = { id: string; quantity: number; unit_cost: number; value: number; vendor: string; item: string; sku: string | null; place: string; updated_at: string };
type Move = {
  id: string; kind: 'received' | 'bought' | 'returned'; quantity: number; unit_cost: number; note: string | null; created_at: string;
  bill_id: string | null; bill_number: string | null; bill_status: string | null; vendor: string; item: string; place: string;
};
type Pick = { id: string; name: string; sku?: string | null };
type Overview = { stock: Held[]; moves: Move[]; vendors: Pick[]; items: Pick[]; places: Pick[] };
type Action = { kind: 'buy' | 'return'; row: Held };

const KIND_LABEL: Record<Move['kind'], string> = { received: 'Arrived', bought: 'Used and billed', returned: 'Sent back' };
const msg = (err: unknown) => (err instanceof Error ? err.message : String(err));

function SupplierStockApp() {
  const account = useAccount();
  const canEdit = account ? account.canEdit !== false : false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [receiving, setReceiving] = useState(false);
  const [action, setAction] = useState<Action | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('inventory', 'supplier_stock_overview'));
      setError('');
    } catch (err) {
      setError(msg(err));
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const q = search.trim().toLowerCase();
  const rows = useMemo(() => (data?.stock || []).filter((r) =>
    !q || `${r.vendor} ${r.item} ${r.sku || ''} ${r.place}`.toLowerCase().includes(q)), [data, q]);
  const value = (data?.stock || []).reduce((sum, r) => sum + Number(r.value), 0);
  const units = (data?.stock || []).reduce((sum, r) => sum + r.quantity, 0);
  const suppliers = new Set((data?.stock || []).map((r) => r.vendor)).size;
  const waiting = (data?.moves || []).filter((m) => m.kind === 'bought' && m.bill_status === 'draft').length;

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Supplier-owned stock" line="Stock a supplier leaves with you but still owns. It is not on your books. When you use some, a bill to the supplier is drafted, and the units join your stock once the bill is approved.">
        {canEdit && <button type="button" className="primary" onClick={() => setReceiving(true)}>Record arrival</button>}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load supplier-owned stock" message={error} onRetry={load} />

      {!data ? <SkeletonStats count={3} /> : (
        <div className={styles.statRow}>
          <Stat label="Supplier stock here" value={money(value)} note={`${units} units, not on your books`} />
          <Stat label="Suppliers" value={suppliers} note="With stock at your places" />
          <Stat label="Bills to approve" value={waiting} tone={waiting ? 'warn' : undefined} note="Used stock joins yours when approved" />
        </div>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search supplier stock" placeholder="Supplier, item or place" />
      </div>

      {!data ? <SkeletonTable /> : rows.length === 0 ? (
        <EmptyState title={q ? 'Nothing matches' : 'No supplier-owned stock'}
          line={q ? 'Try another word.' : 'When a supplier leaves stock with you on consignment, record it here. You pay only for what you use.'} />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Supplier</th><th>Item</th><th>Place</th><th className="num">Units</th><th className="num">Price each</th><th className="num">Value</th><th /></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td>{r.vendor}</td>
                  <td>{r.item}{r.sku && <span className="muted"> {r.sku}</span>}</td>
                  <td>{r.place}</td>
                  <td className="num">{r.quantity}</td>
                  <td className="num">{money(r.unit_cost)}</td>
                  <td className="num">{money(r.value)}</td>
                  <td className="actions">
                    {canEdit && <>
                      <button type="button" onClick={() => setAction({ kind: 'buy', row: r })}>Use</button>{' '}
                      <button type="button" onClick={() => setAction({ kind: 'return', row: r })}>Send back</button>
                    </>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data && data.moves.length > 0 && (
        <section className="stack">
          <h2>Recent changes</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>What</th><th>Supplier</th><th>Item</th><th>Place</th><th className="num">Units</th><th>Bill</th></tr></thead>
              <tbody>
                {data.moves.map((m) => (
                  <tr key={m.id}>
                    <td>{formatDate(m.created_at)}</td>
                    <td>{KIND_LABEL[m.kind]}{m.note && <div className="muted">{m.note}</div>}</td>
                    <td>{m.vendor}</td>
                    <td>{m.item}</td>
                    <td>{m.place}</td>
                    <td className="num">{m.quantity}</td>
                    <td>{m.bill_id
                      ? <Link href="/dashboard/accounting/bills">{m.bill_number}</Link>
                      : <span className="muted">None</span>}
                      {m.bill_status === 'draft' && <> <span className="badge pending">To approve</span></>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      )}

      {receiving && data && <ReceiveModal data={data} onClose={() => setReceiving(false)} onDone={load} />}
      {action && <ActionModal action={action} onClose={() => setAction(null)} onDone={load} />}
    </div>
  );
}

function ReceiveModal({ data, onClose, onDone }: { data: Overview; onClose: () => void; onDone: () => Promise<void> }) {
  const [vendor, setVendor] = useState('');
  const [item, setItem] = useState('');
  const [place, setPlace] = useState(data.places[0]?.id || '');
  const [quantity, setQuantity] = useState('');
  const [price, setPrice] = useState('');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      await rpc('inventory', 'supplier_stock_receive', {
        p_vendor: vendor, p_item: item, p_location: place,
        p_quantity: Number(quantity), p_unit_cost: Number(price), p_note: note.trim() || null
      });
      toast.success('Arrival recorded', { detail: 'It is counted as the supplier’s, not yours.' });
      await onDone();
      onClose();
    } catch (err) {
      setError(msg(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title="Record supplier stock arriving" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        {data.vendors.length === 0 && <p className="muted">Add a supplier first in Accounting, then come back.</p>}
        <label>Supplier
          <select required value={vendor} onChange={(e) => setVendor(e.target.value)}>
            <option value="">Choose a supplier</option>
            {data.vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
          </select>
        </label>
        <label>Item
          <select required value={item} onChange={(e) => setItem(e.target.value)}>
            <option value="">Choose an item</option>
            {data.items.map((i) => <option key={i.id} value={i.id}>{i.name}{i.sku ? ` (${i.sku})` : ''}</option>)}
          </select>
        </label>
        <label>Place
          <select required value={place} onChange={(e) => setPlace(e.target.value)}>
            {data.places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </label>
        <div className="form-row">
          <label>Units <input required type="number" min={1} step={1} inputMode="numeric" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
          <label>Agreed price each <input required type="number" min={0} step="0.01" inputMode="decimal" value={price} onChange={(e) => setPrice(e.target.value)} /></label>
        </div>
        <label>Note <input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Delivery note number, terms" /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Record arrival'}</button>
        </div>
      </form>
    </Modal>
  );
}

function ActionModal({ action, onClose, onDone }: { action: Action; onClose: () => void; onDone: () => Promise<void> }) {
  const { kind, row } = action;
  const [quantity, setQuantity] = useState(String(row.quantity));
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const n = Number(quantity) || 0;

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      if (kind === 'buy') {
        const res = await rpc<{ bill_number: string }>('inventory', 'supplier_stock_buy', { p_id: row.id, p_quantity: n, p_note: note.trim() || null });
        toast.success(`Draft bill ${res.bill_number} made`, { detail: 'The units join your stock once someone approves the bill.' });
      } else {
        await rpc('inventory', 'supplier_stock_return', { p_id: row.id, p_quantity: n, p_note: note.trim() || null });
        toast.success('Sent back', { detail: 'Nothing was booked.' });
      }
      await onDone();
      onClose();
    } catch (err) {
      setError(msg(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title={kind === 'buy' ? `Use ${row.item}` : `Send ${row.item} back`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <p className="muted">{row.quantity} of {row.vendor}&rsquo;s units are at {row.place}.</p>
        <label>Units <input required type="number" min={1} max={row.quantity} step={1} inputMode="numeric" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
        {kind === 'buy' && <p>This drafts a bill to {row.vendor} for {money(n * Number(row.unit_cost))}. The units join your stock when the bill is approved.</p>}
        <label>Note <input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || n < 1 || n > row.quantity}>
            {busy ? 'Saving…' : kind === 'buy' ? 'Draft the bill' : 'Send back'}
          </button>
        </div>
      </form>
    </Modal>
  );
}
