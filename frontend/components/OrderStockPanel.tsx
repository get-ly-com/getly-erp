import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';

// Stock set aside for one sales order or project at a place (8497). Other sales can't take it;
// delivering the order uses it up, and "Use on project" takes it out for the project.
type Pick = { id: string; name: string; sku?: string | null };
type Reserve = {
  id: string; qty: number; used_qty: number; until_date: string | null; reserved_for: string;
  order_id: string | null; project_id: string | null; item: string; sku: string | null; place: string; value: number; warning: string | null;
};
type Overview = { reserves: Reserve[]; orders: Pick[]; projects: Pick[]; items: Pick[]; places: Pick[] };

const msg = (err: unknown) => (err instanceof Error ? err.message : String(err));

export default function OrderStockPanel({ canManage, onChanged }: { canManage: boolean; onChanged?: () => void }) {
  const { data, error, reload } = useRpc<Overview>('inventory', 'order_stock_overview');
  const [adding, setAdding] = useState(false);
  const [using, setUsing] = useState<Reserve | null>(null);

  async function changed() {
    await reload();
    onChanged?.();
  }

  return (
    <section className="card stack">
      <div className="row between">
        <div>
          <h2>Set aside for orders and projects</h2>
          <p className="muted">Stock held at a place for one sales order or project. Other sales can&rsquo;t take it. Delivering the order uses it up.</p>
        </div>
        {canManage && data && <button type="button" className="primary" onClick={() => setAdding(true)}>Set stock aside</button>}
      </div>
      {error && <p className="error" role="alert">{error}</p>}
      {!data ? <p className="muted">Loading&hellip;</p> : data.reserves.length === 0 ? (
        <p className="muted">Nothing is set aside for an order or project yet.</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>For</th><th>Item</th><th>Place</th><th className="num">Held</th><th className="num">Used</th><th className="num">Value</th><th>Until</th><th /></tr></thead>
            <tbody>
              {data.reserves.map((r) => (
                <tr key={r.id}>
                  <td>{r.reserved_for}{r.warning && <div><span className="badge overdue">{r.warning}</span></div>}</td>
                  <td>{r.item}{r.sku && <span className="muted"> {r.sku}</span>}</td>
                  <td>{r.place}</td>
                  <td className="num">{Number(r.qty)}</td>
                  <td className="num">{Number(r.used_qty)}</td>
                  <td className="num">{money(r.value)}</td>
                  <td>{r.until_date ? formatDate(r.until_date) : <span className="muted">Until used</span>}</td>
                  <td className="actions">{r.project_id && <button type="button" onClick={() => setUsing(r)}>Use on project</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {adding && data && <AddModal data={data} onClose={() => setAdding(false)} onDone={changed} />}
      {using && <UseModal reserve={using} onClose={() => setUsing(null)} onDone={changed} />}
    </section>
  );
}

function AddModal({ data, onClose, onDone }: { data: Overview; onClose: () => void; onDone: () => Promise<void> }) {
  const [kind, setKind] = useState<'order' | 'project'>(data.orders.length ? 'order' : 'project');
  const [target, setTarget] = useState('');
  const [item, setItem] = useState('');
  const [place, setPlace] = useState(data.places[0]?.id || '');
  const [qty, setQty] = useState('');
  const [until, setUntil] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const targets = kind === 'order' ? data.orders : data.projects;

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const res = await inv<{ for: string }>('reserve_link', {
        p_item: item, p_location: place, p_qty: Number(qty),
        p_order: kind === 'order' ? target : null, p_project: kind === 'project' ? target : null, p_until: until || null
      });
      toast.success(`Set aside for ${res.for}`, { detail: 'Other sales can no longer take it.' });
      await onDone();
      onClose();
    } catch (err) {
      setError(msg(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title="Set stock aside" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <fieldset className="row">
          <legend>For</legend>
          <label><input type="radio" name="kind" checked={kind === 'order'} onChange={() => { setKind('order'); setTarget(''); }} /> A sales order</label>
          <label><input type="radio" name="kind" checked={kind === 'project'} onChange={() => { setKind('project'); setTarget(''); }} /> A project</label>
        </fieldset>
        <label>{kind === 'order' ? 'Sales order' : 'Project'}
          <select required value={target} onChange={(e) => setTarget(e.target.value)}>
            <option value="">{targets.length ? `Choose ${kind === 'order' ? 'an open order' : 'a project'}` : `No ${kind === 'order' ? 'open orders' : 'running projects'}`}</option>
            {targets.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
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
          <label>Units <input required type="number" min={1} step={1} inputMode="numeric" value={qty} onChange={(e) => setQty(e.target.value)} /></label>
          <label>Until (optional) <input type="date" value={until} onChange={(e) => setUntil(e.target.value)} /></label>
        </div>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Set aside'}</button>
        </div>
      </form>
    </Modal>
  );
}

function UseModal({ reserve, onClose, onDone }: { reserve: Reserve; onClose: () => void; onDone: () => Promise<void> }) {
  const [qty, setQty] = useState(String(Number(reserve.qty)));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const n = Number(qty) || 0;

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const res = await inv<{ cost: number }>('reserve_use_project', { p_id: reserve.id, p_qty: n });
      toast.success(`${n} used on ${reserve.reserved_for}`, { detail: `${money(res.cost)} booked as cost.` });
      await onDone();
      onClose();
    } catch (err) {
      setError(msg(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title={`Use ${reserve.item} on ${reserve.reserved_for}`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <p className="muted">{Number(reserve.qty)} set aside at {reserve.place}. Using them takes them out of stock and books their cost.</p>
        <label>Units <input required type="number" min={1} max={Number(reserve.qty)} step={1} inputMode="numeric" value={qty} onChange={(e) => setQty(e.target.value)} /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || n < 1 || n > Number(reserve.qty)}>{busy ? 'Saving…' : 'Use on project'}</button>
        </div>
      </form>
    </Modal>
  );
}
