import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ManufacturingNav from '@/components/ManufacturingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc, rows } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

type Operation = { sequence: number; work_centre_id: string; setup_hours: number; run_hours_per_unit: number;
  queue_days: number; move_days: number; scrap_pct: number; note: string };
type Routing = { id: string; product_id: string; name: string; status: string; operations: number };
type Product = { id: string; name: string; sku: string };
type WorkCentre = { id: string; name: string; capacity_hours: number };
type Draft = { id: string | null; product_id: string; name: string; is_default: boolean; operations: Operation[] };

export default function RoutingsPage() {
  return <AppShell><Routings /></AppShell>;
}

function Routings() {
  const [routings, setRoutings] = useState<Routing[] | null>(null);
  const [products, setProducts] = useState<Product[]>([]);
  const [centres, setCentres] = useState<WorkCentre[]>([]);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [r, p, c] = await Promise.all([
        rpc('mfg', 'routings_overview', {}),
        rows('inventory', 'items', (q) => q.order('name')),
        rows('mfg', 'work_centres', (q) => q.order('name'))
      ]);
      setRoutings(r?.routings || []);
      setProducts(p.filter((x: any) => x.sku) || []);
      setCentres(c);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft || !draft.name) return;
    return run(async () => {
      try {
        await rpc('mfg', 'routing_save', {
          p_id: draft.id,
          p_product_id: draft.product_id,
          p_data: { name: draft.name, is_default: draft.is_default, operations: draft.operations }
        });
        toast.success('Routing saved');
        setDraft(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (r: Routing) => run(async () => {
    if (!(await confirmDialog(`Delete the routing "${r.name}"?`))) return;
    try {
      await rpc('mfg', 'routing_delete', { p_id: r.id });
      toast.success('Routing deleted');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const addOp = () => {
    if (!draft) return;
    draft.operations.push({ sequence: draft.operations.length + 1, work_centre_id: '', setup_hours: 0, run_hours_per_unit: 0, queue_days: 0, move_days: 0, scrap_pct: 0, note: '' });
    setDraft({ ...draft });
  };

  const removeOp = (i: number) => {
    if (!draft) return;
    draft.operations.splice(i, 1);
    draft.operations.forEach((op, idx) => { op.sequence = idx + 1; });
    setDraft({ ...draft });
  };

  if (!routings) return <div className="stack"><ManufacturingNav /><SkeletonTable rows={4} columns={4} /></div>;

  return (
    <div className="stack">
      <ManufacturingNav />
      <div className="page-head">
        <div><h1>Routings</h1><p className="muted">Define the sequence of work centres (operations) to make each product.</p></div>
        {!draft && <button type="button" className="primary" onClick={() => setDraft({ id: null, product_id: '', name: '', is_default: false, operations: [] })}>New routing</button>}
      </div>
      <ErrorNotice message={error} />

      {draft && (
        <form className="card stack" onSubmit={save}>
          <label>Product
            <select value={draft.product_id} onChange={(e) => setDraft({ ...draft, product_id: e.target.value })} required>
              <option value="">Choose…</option>{products.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.sku})</option>)}
            </select>
          </label>
          <label>Routing name<input required value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} maxLength={100} /></label>
          <label className="check"><input type="checkbox" checked={draft.is_default} onChange={(e) => setDraft({ ...draft, is_default: e.target.checked })} /> Default for this product</label>

          <h3 style={{ margin: '12px 0 0' }}>Operations</h3>
          {draft.operations.length === 0 ? <p className="muted small">No operations yet. Add work centres below.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th className="num">Step</th><th>Work centre</th><th className="num">Setup hrs</th><th className="num">Hrs/unit</th><th className="num">Queue</th><th className="num">Move</th><th className="num">Scrap %</th><th /></tr></thead>
              <tbody>{draft.operations.map((op, i) => (
                <tr key={i}>
                  <td className="num">{op.sequence}</td>
                  <td><select value={op.work_centre_id} onChange={(e) => { op.work_centre_id = e.target.value; setDraft({ ...draft }); }} required>
                    <option value="">Choose…</option>{centres.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                  </select></td>
                  <td className="num"><input type="number" step="0.1" min="0" value={op.setup_hours} onChange={(e) => { op.setup_hours = parseFloat(e.target.value) || 0; setDraft({ ...draft }); }} style={{ width: 60 }} /></td>
                  <td className="num"><input type="number" step="0.1" min="0" value={op.run_hours_per_unit} onChange={(e) => { op.run_hours_per_unit = parseFloat(e.target.value) || 0; setDraft({ ...draft }); }} style={{ width: 60 }} /></td>
                  <td className="num"><input type="number" min="0" value={op.queue_days} onChange={(e) => { op.queue_days = parseInt(e.target.value) || 0; setDraft({ ...draft }); }} style={{ width: 50 }} /></td>
                  <td className="num"><input type="number" min="0" value={op.move_days} onChange={(e) => { op.move_days = parseInt(e.target.value) || 0; setDraft({ ...draft }); }} style={{ width: 50 }} /></td>
                  <td className="num"><input type="number" step="0.1" min="0" max="100" value={op.scrap_pct} onChange={(e) => { op.scrap_pct = parseFloat(e.target.value) || 0; setDraft({ ...draft }); }} style={{ width: 50 }} /></td>
                  <td className="num"><button type="button" className="ghost small" onClick={() => removeOp(i)}>Remove</button></td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
          <button type="button" className="ghost small" onClick={addOp} disabled={!draft.product_id}>Add operation</button>

          <div className="row-actions">
            <button type="submit" className="primary" disabled={busy || !draft.product_id || !draft.name}>{busy ? 'Saving…' : 'Save routing'}</button>
            <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {routings.length === 0 ? <EmptyState compact title="No routings yet" line="Start by defining how to make one product." /> : (
          <table>
            <thead><tr><th>Routing</th><th>Product</th><th className="num">Operations</th><th /></tr></thead>
            <tbody>{routings.map((r) => {
              const p = products.find((x) => x.id === r.product_id);
              return <tr key={r.id}><td>{r.name}{r.status === 'obsolete' && <span className="badge void" style={{ marginLeft: 6 }}>Obsolete</span>}</td>
                <td className="small">{p?.name || '—'}</td><td className="num">{r.operations}</td>
                <td className="num" style={{ whiteSpace: 'nowrap' }}>
                  <button type="button" className="ghost small" onClick={() => setDraft({ id: r.id, product_id: r.product_id, name: r.name, is_default: false, operations: [] })}>Edit</button>
                  <button type="button" className="ghost small" disabled={busy} onClick={() => remove(r)}>Delete</button>
                </td></tr>;
            })}</tbody>
          </table>
        )}
      </div>
    </div>
  );
}
