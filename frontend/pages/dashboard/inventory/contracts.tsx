import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { call, pct, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

// Agreements with suppliers: dates, the most you agreed to spend, and what has been billed against each
export default function Contracts() {
  return <AppShell><ContractsApp /></AppShell>;
}

type Filter = 'live' | 'ended';

const FLAG: Record<string, { label: string; cls: string }> = {
  over_limit: { label: 'Over the limit', cls: 'rejected' },
  ending_soon: { label: 'Ending soon', cls: 'pending' },
  nearly_used: { label: 'Nearly used', cls: 'pending' },
  ok: { label: 'In force', cls: 'approved' },
  ended: { label: 'Ended', cls: 'cancelled' }
};

function ContractsApp() {
  const { data, error, reload } = useProcure<any>('purchase_contracts_list');
  const [filter, setFilter] = useState<Filter>('live');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const all: any[] = data?.contracts || [];
  const cur = data?.currency;
  const q = search.trim().toLowerCase();
  const live = all.filter((c) => c.flag !== 'ended');
  const rows = (filter === 'live' ? live : all.filter((c) => c.flag === 'ended'))
    .filter((c) => !q || `${c.title} ${c.vendor} ${c.reference || ''}`.toLowerCase().includes(q));
  const ending = live.filter((c) => c.flag === 'ending_soon');
  const over = live.filter((c) => c.flag === 'over_limit');

  const end = async (c: any) => {
    if (!(await confirmDialog(`Mark ${c.title} as ended? Bills to ${c.vendor} will no longer count as covered.`))) return;
    try {
      await call('purchase_contract_end', { p_id: c.id });
      await reload();
      toast.success('Contract ended');
    } catch (err: any) {
      toast.error('Could not end the contract', { detail: err.message });
    }
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Purchase contracts" line="Keep each supplier agreement in one place. See what has been billed against it and get warned before it ends or goes over the limit." />
      <InventoryNav />
      <ErrorNotice title="Could not load contracts" message={error} onRetry={reload} />

      {data && all.length > 0 && (
        <>
          <Attention clear="No contract needs you right now." points={[
            ending.length > 0 && { label: `${ending.length} ending inside the notice period`, action: 'Show', onClick: () => { setFilter('live'); setSearch(''); } },
            over.length > 0 && { label: `${over.length} billed above the agreed limit` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="In force" value={live.length} />
            <Stat label="Ending soon" value={ending.length} tone={ending.length ? 'warn' : 'good'} />
            <Stat label="Over the limit" value={over.length} tone={over.length ? 'bad' : 'good'} />
            <Stat label="Billed under contracts" value={money(live.reduce((s, c) => s + Number(c.spent), 0), cur)} />
          </div>
        </>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search contracts" placeholder="Name, supplier or reference" />
        <Segmented<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { value: 'live', label: `In force ${live.length}` },
          { value: 'ended', label: `Ended ${all.length - live.length}` }
        ]} />
        <button type="button" className="primary" onClick={() => setEditing({})}>New contract</button>
      </div>

      {!data ? <SkeletonTable rows={4} columns={6} /> : rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="document" title={all.length === 0 ? 'No contracts yet' : 'Nothing to show'}
            line={all.length === 0 ? 'Add the agreements you have with suppliers: dates, limit and notice period.' : 'Try another filter or search.'}
            action={all.length === 0 ? { label: 'New contract', onClick: () => setEditing({}) } : { label: 'Clear search', onClick: () => setSearch('') }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Contract</th><th>Supplier</th><th>Dates</th><th className="num">Billed</th><th className="num">Limit</th><th>Status</th><th /></tr></thead>
            <tbody>
              {rows.map((c) => (
                <tr key={c.id}>
                  <td><strong>{c.title}</strong>{c.reference && <div className="muted">{c.reference}</div>}</td>
                  <td>{c.vendor}</td>
                  <td>{formatDate(c.start_date)} to {formatDate(c.end_date)}{c.auto_renews && <div className="muted">Renews by itself</div>}</td>
                  <td className="num">{money(c.spent, cur)}<div className="muted">{c.bills} bills</div></td>
                  <td className="num">{c.value_cap ? money(c.value_cap, cur) : 'No limit'}{c.used_pct !== null && <div className="muted">{pct(c.used_pct)} used</div>}</td>
                  <td><span className={`badge ${FLAG[c.flag]?.cls || ''}`}>{FLAG[c.flag]?.label || c.flag}</span><div className="muted" style={{ maxWidth: 260 }}>Why? {c.why}</div></td>
                  <td>
                    <button type="button" className="small ghost" onClick={() => setEditing(c)}>Edit</button>
                    {c.status !== 'ended' && <button type="button" className="small ghost" onClick={() => end(c)}>End</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {editing && <ContractForm contract={editing} onClose={() => setEditing(null)}
        onSaved={async () => { setEditing(null); await reload(); toast.success('Contract saved'); }} />}
    </div>
  );
}

function ContractForm({ contract, onClose, onSaved }: { contract: any; onClose: () => void; onSaved: () => void }) {
  const [vendors, setVendors] = useState<any[]>([]);
  const [form, setForm] = useState({
    vendor_id: contract.vendor_id || '',
    title: contract.title || '',
    reference: contract.reference || '',
    start_date: contract.start_date || today(),
    end_date: contract.end_date || '',
    value_cap: contract.value_cap ?? '',
    notice_days: contract.notice_days ?? 30,
    auto_renews: !!contract.auto_renews,
    terms: contract.terms || ''
  });
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    api.get('/api/accounting/vendors').then((rows) => setVendors(rows.filter((v: any) => v.is_active !== false))).catch(() => setVendors([]));
  }, []);

  const set = (key: string, value: unknown) => setForm((f) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (form.end_date && form.end_date < form.start_date) { setErr('The end date is before the start date.'); return; }
    run(async () => {
      try {
        await call('purchase_contract_save', { p_id: contract.id || null, p_data: form });
        onSaved();
      } catch (ex: any) {
        setErr(ex.message);
      }
    });
  };

  return (
    <Modal title={contract.id ? 'Edit contract' : 'New contract'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        {err && <p className="error" role="alert">{err}</p>}
        <label>Supplier
          <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
            <option value="">Choose a supplier</option>
            {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
          </select>
        </label>
        <label>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Cleaning supplies 2027" /></label>
        <label>Their reference (optional)<input maxLength={100} value={form.reference} onChange={(e) => set('reference', e.target.value)} /></label>
        <div className="row" style={{ gap: 10 }}>
          <label>Starts<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Ends<input type="date" required value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
        </div>
        <div className="row" style={{ gap: 10 }}>
          <label>Most you agreed to spend (optional)<input type="number" min="0" step="0.01" value={form.value_cap} onChange={(e) => set('value_cap', e.target.value)} /></label>
          <label>Notice period in days<input type="number" min="0" max="365" required value={form.notice_days} onChange={(e) => set('notice_days', e.target.value)} /></label>
        </div>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={form.auto_renews} onChange={(e) => set('auto_renews', e.target.checked)} /> Renews by itself unless we give notice</label>
        <label>Key terms (optional)<textarea maxLength={4000} rows={3} value={form.terms} onChange={(e) => set('terms', e.target.value)} placeholder="Prices fixed for 12 months, delivery within 5 days" /></label>
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save contract'}</button>
        </div>
      </form>
    </Modal>
  );
}
