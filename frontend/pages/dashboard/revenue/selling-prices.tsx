import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { SSP_METHOD, cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import type { Overview } from './index';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SellingPrices() {
  return <AppShell><SspApp /></AppShell>;
}

type Ssp = Overview['ssp'][number];

function SspApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Ssp | 'new' | null>(null);
  const [peek, setPeek] = useState<Ssp | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('revenue', 'revenue_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const { busy, run } = useSubmit();
  const remove = (s: Ssp) => run(async () => {
    if (!(await confirmDialog(`Delete the selling price for ${s.name}? Contracts already using it keep their numbers.`))) return;
    try {
      await rpc('revenue', 'delete_ssp', { p_id: s.id });
      toast.success('Deleted', { detail: s.name });
      await load();
    } catch (err) { toast.error('Could not delete', { detail: errorText(err) }); }
  });

  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | 'over_time' | 'point'>('all');
  const list = useMemo(() => {
    const needle = q.trim().toLowerCase();
    return (data?.ssp || []).filter((s) => (show === 'all' || s.recognition === show) && (!needle || `${s.name} ${s.notes || ''}`.toLowerCase().includes(needle)));
  }, [data, q, show]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Standalone selling prices</h1>
        <p className="muted">What you would charge for each thing on its own. When several are sold for one price, the price is shared out in proportion to these.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setEditing('new')}>New selling price</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Selling prices didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={5} columns={6} /></div>;

  const itemName = (id: string | null) => data.items.find((i) => i.id === id);

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <p className="sr-only" role="status" aria-live="polite">{data.ssp.length} {data.ssp.length === 1 ? 'selling price' : 'selling prices'}</p>
      {data.ssp.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No selling prices yet" line="Add one for each product or service you bundle, using the price you charge when it is sold alone."
          action={canEdit ? { label: 'New selling price', onClick: () => setEditing('new') } : undefined} /></div>
      ) : (
        <>
        {data.ssp.some((s) => s.method === 'residual') && (
          <div className={`card ${r.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul><li><b>{data.ssp.filter((s) => s.method === 'residual').length}</b> {data.ssp.filter((s) => s.method === 'residual').length === 1 ? 'price uses' : 'prices use'} the residual method. Auditors expect it only when a price is highly variable; replace it with an observed or market price when you can.</li></ul>
          </div>
        )}
        <div className="card table-wrap">
          <div className={r.toolbar}>
            <label className={r.search}><span className="sr-only">Search selling prices</span>
              <input type="search" placeholder="Search product or note" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show prices earned" size="sm" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${data.ssp.length}` },
              { value: 'over_time', label: `Over time ${data.ssp.filter((s) => s.recognition === 'over_time').length}` },
              { value: 'point', label: `On delivery ${data.ssp.filter((s) => s.recognition !== 'over_time').length}` },
            ]} />
          </div>
          {list.length === 0 ? (
            <EmptyState icon="search" title="No selling prices match" line="Try another search or show all." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
          <table className={r.collapse}>
            <thead><tr><th>Product or service</th><th className="num">Price</th><th className={r.lo}>How it was set</th><th>Earned</th><th className={r.lo}>From</th><th /></tr></thead>
            <tbody>
              {list.map((s) => (
                <tr key={s.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button,input,select')) setPeek(s); }}
                  onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setPeek(s); } }}
                  tabIndex={0} aria-label={`Open ${s.name} details`} style={{ cursor: 'pointer' }}>
                  <td className="wrap"><strong>{s.name}</strong>{itemName(s.item_id) && <div className="muted small">Stock item {itemName(s.item_id)!.sku}</div>}{s.notes && <div className="muted small">{s.notes}</div>}</td>
                  <td className="num">{cur(s.price, s.currency)}</td>
                  <td className={r.lo}>{SSP_METHOD[s.method]}{s.method === 'residual' && <> <span className="badge warn">Check</span></>}</td>
                  <td>{s.recognition === 'over_time' ? `Evenly over ${s.months} months` : 'When delivered'}</td>
                  <td className={r.lo}>{day(s.effective_from)}</td>
                  <td>{canEdit && <div className="row-actions">
                    <button className="small" onClick={() => setEditing(s)}>Edit</button>
                    <button className="small danger" disabled={busy} onClick={() => remove(s)}>Delete</button>
                  </div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
        </div>
        </>
      )}
      <p className="muted small">The newest price on or before a contract’s start date is used. Residual is only for a price that is highly variable or not yet known; use it sparingly.</p>
      <Drawer open={!!peek} title={peek?.name || ''} subtitle={peek ? cur(peek.price, peek.currency) : undefined} onClose={() => setPeek(null)}
        footer={peek && canEdit ? <button className="primary" onClick={() => { setEditing(peek); setPeek(null); }}>Edit</button> : undefined}>
        {peek && (
          <dl className="stack" style={{ margin: 0 }}>
            <div><dt className="muted small">Price</dt><dd style={{ margin: 0 }}>{cur(peek.price, peek.currency)}</dd></div>
            <div><dt className="muted small">How it was set</dt><dd style={{ margin: 0 }}>{SSP_METHOD[peek.method]}</dd></div>
            <div><dt className="muted small">Earned</dt><dd style={{ margin: 0 }}>{peek.recognition === 'over_time' ? `Evenly over ${peek.months} months` : 'When delivered'}</dd></div>
            <div><dt className="muted small">Applies from</dt><dd style={{ margin: 0 }}>{day(peek.effective_from)}</dd></div>
            {itemName(peek.item_id) && <div><dt className="muted small">Stock item</dt><dd style={{ margin: 0 }}>{itemName(peek.item_id)!.sku} {itemName(peek.item_id)!.name}</dd></div>}
            {peek.notes && <div><dt className="muted small">Notes</dt><dd style={{ margin: 0 }}>{peek.notes}</dd></div>}
          </dl>
        )}
      </Drawer>
      {editing && <SspForm data={data} row={editing === 'new' ? undefined : editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function SspForm({ data, row, onClose, onSaved }: { data: Overview; row?: Ssp; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: row?.name || '', item_id: row?.item_id || '', currency: row?.currency || data.base_currency, price: row?.price ?? '',
    method: row?.method || 'observed', recognition: row?.recognition || 'point', months: row?.months ?? 12, effective_from: row?.effective_from || today(), notes: row?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_ssp', { p_id: row?.id || null, p_data: form });
      toast.success('Selling price saved', { detail: form.name || data.items.find((i) => i.id === form.item_id)?.name });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row ? `Edit ${row.name}` : 'New standalone selling price'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Stock item (optional)
            <select value={form.item_id} onChange={(e) => set('item_id', e.target.value)}>
              <option value="">A service</option>
              {data.items.map((i) => <option key={i.id} value={i.id}>{i.sku} {i.name}</option>)}
            </select>
          </label>
          <label>Name<input maxLength={200} required={!form.item_id} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder={form.item_id ? 'Uses the item name' : 'Installation and training'} /></label>
          <label>Price<input required type="number" min="0.01" step="0.01" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
          <label>How it was set
            <select value={form.method} onChange={(e) => set('method', e.target.value)}>
              {Object.entries(SSP_METHOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label>Earned
            <select value={form.recognition} onChange={(e) => set('recognition', e.target.value)}>
              <option value="point">When delivered</option>
              <option value="over_time">Evenly, month by month</option>
            </select>
          </label>
          {form.recognition === 'over_time' && <label>Usual term (months)<input required type="number" min="1" max="120" value={form.months} onChange={(e) => set('months', e.target.value)} /></label>}
          <label>Applies from<input required type="date" value={form.effective_from} onChange={(e) => set('effective_from', e.target.value)} /></label>
        </div>
        <label>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Where the number came from" /></label>
        <ErrorNotice message={error} />
        <div className={`form-actions ${r.row}`}><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
