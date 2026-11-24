import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ShopDelivery() {
  return <AppShell><DeliveryApp /></AppShell>;
}

const PLATFORM: Record<string, string> = { foodpanda: 'Foodpanda', ubereats: 'Uber Eats', talabat: 'Talabat', other: 'Other' };
const STATUS: Record<string, [string, string]> = { received: ['new', 'Received'], in_kitchen: ['pending', 'In the kitchen'], done: ['paid', 'Done'], cancelled: ['cancelled', 'Cancelled'] };

function DeliveryApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState('');
  const [adding, setAdding] = useState<'form' | 'import' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'delivery_data')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (id: string, action: string, ok: string) => run(async () => {
    try { await rpc('commerce', 'delivery_action', { p_id: id, p_action: action }); toast.success(ok); load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Delivery orders</h1>
        <p className="muted">Type in or import orders from Foodpanda, Uber Eats and Talabat, then send them to the kitchen screen. There is no live connection to these apps yet, so orders come in by hand or by file.</p>
      </div>
      {canEdit && <div style={{ display: 'flex', gap: 8 }}><button type="button" onClick={() => setAdding('import')}>Import</button><button type="button" className="primary" onClick={() => setAdding('form')}>Add an order</button></div>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Delivery orders didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={6} /></div>;

  const counts = (k: string) => data.orders.filter((o: any) => !k || o.status === k).length;
  const shown = data.orders.filter((o: any) => !view || o.status === view);
  const waiting = counts('received');
  const unmatchedOrders = data.orders.filter((o: any) => o.status !== 'cancelled' && o.status !== 'done' && (o.items || []).some((i: any) => !i.item_id)).length;
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every delivery order is in the kitchen or done." items={[
        waiting > 0 && { label: `${waiting} ${waiting === 1 ? 'order' : 'orders'} not sent to the kitchen yet`, onClick: () => setView('received'), cta: 'Show', tone: 'danger' },
        unmatchedOrders > 0 && { label: `${unmatchedOrders} open ${unmatchedOrders === 1 ? 'order has' : 'orders have'} items not on your menu`, tone: 'warn' }
      ]} />
      <section className="card">
        {data.orders.length > 0 && (
          <div className={shopCss.filterBar}>
            <Segmented label="Status" value={view} onChange={setView}
              options={[{ value: '', label: `All (${counts('')})` }, ...Object.entries(STATUS).map(([value, [, label]]) => ({ value, label: `${label} (${counts(value)})` }))]} />
          </div>
        )}
        {data.orders.length > 0 && shown.length === 0 && <EmptyState compact icon="search" title="No orders with this status" action={{ label: 'Show all', onClick: () => setView('') }} />}
        {data.orders.length === 0
          ? <EmptyState compact title="No delivery orders yet" line="Add one by hand or import a file from the platform." action={canEdit ? { label: 'Add an order', onClick: () => setAdding('form') } : undefined} />
          : shown.length > 0 && (
            <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide4}`}>
              <table>
                <thead><tr><th>Received</th><th>Platform</th><th>Order</th><th>Items</th><th className="num">Total</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {shown.map((o: any) => {
                    const [tone, label] = STATUS[o.status] || ['', o.status];
                    const unmatched = (o.items || []).filter((i: any) => !i.item_id).length;
                    return (
                      <tr key={o.id}>
                        <td>{new Date(o.received_at).toLocaleString()}</td>
                        <td>{PLATFORM[o.platform] || o.platform}</td>
                        <td>#{o.external_ref}{o.customer_name && <div className="muted small">{o.customer_name}</div>}</td>
                        <td>{(o.items || []).map((i: any) => `${i.quantity} × ${i.name}`).join(', ')}{unmatched > 0 && <div className="muted small">{unmatched} not on your menu</div>}</td>
                        <td className="num">{amount(o.total, o.currency || data.currency)}</td>
                        <td><span className={`badge ${tone}`}>{label}</span></td>
                        <td style={{ whiteSpace: 'nowrap' }}>
                          {canEdit && o.status === 'received' && <button type="button" className="small primary" disabled={busy} onClick={() => act(o.id, 'send_to_kitchen', 'Sent to the kitchen')}>Send to kitchen</button>}
                          {canEdit && o.status === 'in_kitchen' && <button type="button" className="small" disabled={busy} onClick={() => act(o.id, 'done', 'Marked done')}>Done</button>}
                          {canEdit && (o.status === 'received' || o.status === 'in_kitchen') && <button type="button" className="small" disabled={busy} onClick={() => act(o.id, 'cancel', 'Order cancelled')}>Cancel</button>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        <p className="muted small">The platform pays you later, so these orders are not rung into sales here. To take payment at the counter, open the order from Tables and use Take payment.</p>
      </section>
      {adding === 'form' && <AddOrder onClose={() => setAdding(null)} onDone={() => { setAdding(null); load(); }} />}
      {adding === 'import' && <ImportOrders onClose={() => setAdding(null)} onDone={() => { setAdding(null); load(); }} />}
    </div>
  );
}

type Line = { name: string; quantity: string };

function AddOrder({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ platform: 'foodpanda', external_ref: '', customer_name: '', total: '' });
  const [lines, setLines] = useState<Line[]>([{ name: '', quantity: '1' }]);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'add_delivery_order', { p_data: { ...form, total: form.total || 0, items: lines.filter((l) => l.name.trim()).map((l) => ({ name: l.name, quantity: Number(l.quantity) || 1 })) } });
        toast.success('Order added');
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Add a delivery order" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Platform<select value={form.platform} onChange={(e) => setForm({ ...form, platform: e.target.value })}>{Object.entries(PLATFORM).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Order number<input value={form.external_ref} onChange={(e) => setForm({ ...form, external_ref: e.target.value })} required maxLength={80} autoFocus /></label>
          <label>Customer<input value={form.customer_name} onChange={(e) => setForm({ ...form, customer_name: e.target.value })} maxLength={120} placeholder="Optional" /></label>
          <label>Order total<input type="number" step="0.01" min={0} value={form.total} onChange={(e) => setForm({ ...form, total: e.target.value })} /></label>
        </div>
        <h4>Items</h4>
        {lines.map((l, n) => (
          <div key={n} style={{ display: 'flex', gap: 8, marginBottom: 6 }}>
            <input value={l.name} onChange={(e) => setLines(lines.map((x, k) => k === n ? { ...x, name: e.target.value } : x))} placeholder="Dish name, as on your menu" aria-label={`Item ${n + 1}`} />
            <input type="number" min={1} max={99} value={l.quantity} onChange={(e) => setLines(lines.map((x, k) => k === n ? { ...x, quantity: e.target.value } : x))} style={{ maxWidth: 80 }} aria-label={`Quantity ${n + 1}`} />
          </div>
        ))}
        <button type="button" className="small" onClick={() => setLines([...lines, { name: '', quantity: '1' }])}>Add another item</button>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add order'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

// Takes a JSON list: [{ platform, external_ref, customer_name, total, items: [{ name, quantity }] }]
function ImportOrders({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [text, setText] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      let list: any[];
      try { const parsed = JSON.parse(text); list = Array.isArray(parsed) ? parsed : [parsed]; } catch { setProblem('That is not a valid list of orders. Check the example below.'); return; }
      let added = 0; const skipped: string[] = [];
      for (const order of list.slice(0, 200)) {
        try { await rpc('commerce', 'add_delivery_order', { p_data: { ...order, raw: order } }); added += 1; }
        catch (err: any) { skipped.push(`${order?.external_ref || '?'}: ${err.message}`); }
      }
      if (added) toast.success(`${added} ${added === 1 ? 'order' : 'orders'} imported`, skipped.length ? { detail: `${skipped.length} skipped` } : undefined);
      if (skipped.length) setProblem(skipped.slice(0, 5).join(' · ')); else onDone();
    });
  };
  return (
    <Modal title="Import delivery orders" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Orders as JSON<textarea rows={10} value={text} onChange={(e) => setText(e.target.value)} required spellCheck={false}
          placeholder='[{"platform":"talabat","external_ref":"T-1042","customer_name":"Ali","total":18.5,"items":[{"name":"Margherita","quantity":2}]}]' /></label>
        <p className="muted small">Platform is foodpanda, ubereats, talabat or other. An order number already here is skipped, so importing the same file twice is safe.</p>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Importing…' : 'Import'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
