import Link from 'next/link';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import SignatureModal from '@/components/SignatureModal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

// Every manual stock change: who asked, who approved, and what is still waiting (migration 8960)
type Status = 'pending' | 'applied' | 'approved' | 'rejected' | 'withdrawn';
type Row = {
  id: string; number: number; ref: string; change: number; unit_cost: number | null; value: number; reason: string | null; status: Status; created_at: string;
  decided_at: string | null; decision_note: string | null; item: string; sku: string; unit: string; on_hand: number; place: string | null; lot: string | null;
  requested_by: string; decided_by: string | null; mine: boolean; signed: boolean;
};
type Data = { can_approve: boolean; sign: boolean; mode: 'off' | 'all' | 'over'; limit: number; counts: { pending: number; all: number }; rows: Row[] };

const LABEL: Record<Status, string> = { pending: 'Waiting', applied: 'Done', approved: 'Approved', rejected: 'Turned down', withdrawn: 'Withdrawn' };
const BADGE: Record<Status, string> = { pending: 'pending', applied: 'done', approved: 'active', rejected: 'cancelled', withdrawn: 'inactive' };

export default function Adjustments() {
  return <AppShell><AdjustmentsApp /></AppShell>;
}

function AdjustmentsApp() {
  const { data, error, reload } = useRpc<Data>('inventory', 'stock_changes_overview');
  const [picked, setPicked] = useState<'pending' | 'all' | ''>('');
  const [search, setSearch] = useState('');
  const [signing, setSigning] = useState<Row | null>(null);
  const [rejecting, setRejecting] = useState<Row | null>(null);
  const { busy, run } = useSubmit();
  const show = picked || (data?.counts.pending ? 'pending' : 'all');
  const q = search.trim().toLowerCase();
  const rows = (data?.rows || []).filter((row) => (show === 'all' || row.status === 'pending')
    && (!q || `${row.ref} ${row.item} ${row.sku} ${row.reason || ''} ${row.requested_by}`.toLowerCase().includes(q)));

  const approve = async (row: Row, name?: string, signature?: string) => {
    await inv('stock_change_approve', { p_id: row.id, p_note: null, p_name: name || null, p_signature: signature || null });
    setSigning(null);
    toast.success(`${row.ref} approved`, { detail: `${row.item} is now ${row.on_hand + row.change} ${row.unit}` });
    await reload();
  };
  const press = (row: Row) => (data?.sign ? setSigning(row) : run(async () => {
    try { await approve(row); } catch (err: any) { toast.error('Could not approve', { detail: err.message }); }
  }));
  const withdraw = (row: Row) => run(async () => {
    if (!(await confirmDialog(`Withdraw ${row.ref}? Stock stays as it is.`))) return;
    try { await inv('stock_change_withdraw', { p_id: row.id }); toast.success(`${row.ref} withdrawn`); await reload(); }
    catch (err: any) { toast.error('Could not withdraw', { detail: err.message }); }
  });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Stock changes" line="Every change made with Adjust stock, who made it, and anything waiting for approval." />
      <InventoryNav />
      <ErrorNotice title="Could not load stock changes" message={error} onRetry={reload} />
      {data && (
        <p className="muted">
          {data.mode === 'off' ? 'Stock changes go through without approval.' : data.mode === 'all' ? 'Every stock change needs approval.' : `Changes worth ${money(data.limit)} or more, and items with no cost, need approval.`}{' '}
          <Link href="/dashboard/inventory/rules">Stock rules</Link>
        </p>
      )}
      {data && data.counts.all > 0 && (
        <div className={styles.toolbar}>
          <SearchBox value={search} onChange={setSearch} label="Search stock changes" placeholder="Item, number, reason or person" />
          <Segmented label="Show" value={show} onChange={setPicked} options={[
            { value: 'pending', label: `Waiting ${count(data.counts.pending)}` }, { value: 'all', label: `All ${count(data.counts.all)}` }]} />
        </div>
      )}
      {!data ? !error && <SkeletonTable rows={6} columns={6} /> : rows.length === 0 ? (
        <div className="card">
          {data.counts.all === 0
            ? <EmptyState icon="inventory" title="No stock changes yet" line="Use Adjust on an item for damage, losses and one-off fixes. Each one is listed here." action={{ label: 'Go to items', href: '/dashboard/inventory' }} />
            : <EmptyState compact icon="check" tone={show === 'pending' && !q ? 'done' : 'plain'} title={show === 'pending' && !q ? 'Nothing waiting for approval' : 'No stock changes match'} line="Earlier changes are listed under All."
                action={{ label: 'Show all', onClick: () => { setSearch(''); setPicked('all'); } }} />}
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Number</th><th>Item</th><th className="num">Change</th><th className={`num ${styles.hideSm}`}>Value at cost</th><th className={styles.hideMd}>Reason</th><th className={styles.hideSm}>Asked by</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td><Link href={`/dashboard/inventory/print/stock_change/${row.id}`}>{row.ref}</Link></td>
                  <td className="wrap">{row.item}<div className="muted small">{[row.sku, row.place, row.lot && `lot ${row.lot}`].filter(Boolean).join(' · ')}</div></td>
                  <td className="num">{row.change > 0 ? '+' : ''}{count(row.change)} <span className="muted small">{row.unit}</span></td>
                  <td className={`num ${styles.hideSm}`}>{Number(row.value) ? money(row.value) : '—'}</td>
                  <td className={`wrap ${styles.hideMd}`}>{row.reason || '—'}</td>
                  <td className={styles.hideSm}>{row.requested_by}<div className="muted small">{formatDate(row.created_at)}</div></td>
                  <td>
                    <span className={`badge ${BADGE[row.status]}`}>{LABEL[row.status]}</span>
                    {row.decided_by && row.status !== 'withdrawn' && <div className="muted small">{row.decided_by}{row.signed ? ', signed' : ''}</div>}
                    {row.decision_note && <div className="muted small">{row.decision_note}</div>}
                  </td>
                  <td>
                    {row.status === 'pending' && (
                      <div className="row-actions">
                        {data.can_approve && <button type="button" className="primary small" disabled={busy} aria-label={`Approve ${row.ref}`} onClick={() => press(row)}>Approve</button>}
                        {data.can_approve && <button type="button" className="small" disabled={busy} aria-label={`Turn down ${row.ref}`} onClick={() => setRejecting(row)}>Turn down</button>}
                        {row.mine && <button type="button" className="small" disabled={busy} aria-label={`Withdraw ${row.ref}`} onClick={() => withdraw(row)}>Withdraw</button>}
                      </div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {signing && <SignatureModal title={`Approve ${signing.ref}`} action="Sign and approve" onClose={() => setSigning(null)}
        line={`${signing.change > 0 ? 'Add' : 'Take out'} ${Math.abs(signing.change)} ${signing.unit} of ${signing.item}. Your signature prints on the document.`}
        onSign={(name, signature) => approve(signing, name, signature)} />}
      {rejecting && <TurnDown row={rejecting} onClose={() => setRejecting(null)} onDone={reload} />}
    </div>
  );
}

function TurnDown({ row, onClose, onDone }: { row: Row; onClose: () => void; onDone: () => Promise<void> }) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = () => run(async () => {
    try {
      await inv('stock_change_reject', { p_id: row.id, p_note: note || null });
      toast.success(`${row.ref} turned down`, { detail: 'Stock stays as it is.' });
      await onDone();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title={`Turn down ${row.ref}`} onClose={onClose}>
      <label>Why<input autoFocus maxLength={500} placeholder={`Optional. ${row.requested_by} sees this`} value={note} onChange={(e) => setNote(e.target.value)} /></label>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" className="danger" disabled={busy} onClick={submit}>{busy ? 'Saving…' : 'Turn down'}</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}
