import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Draft orders: build an order for a customer (phone, email, trade order), then send it.
// Sending makes the real order, invoice and pay link, and emails the customer.
export default function ShopDrafts() {
  return <AppShell><DraftsApp /></AppShell>;
}

type Line = { item_id: string; quantity: number; name?: string; sku?: string };
type Draft = {
  id: string; status: 'draft' | 'sent' | 'cancelled'; customer_name: string; email: string; phone: string | null;
  address_line1: string | null; address_line2: string | null; city: string | null; postcode: string | null; country: string | null;
  note: string | null; discount_code: string | null; shipping: number | null; payment_method: string; lines: Line[];
  totals: { subtotal: number; discount: number; tax: number; shipping: number; total: number } | null; problem: string | null;
  order: { id: string; number: number; total: number; paid: boolean; status: string } | null;
  replaces: { id: string; number: number } | null; created_at: string; sent_at: string | null;
};
type Product = { item_id: string; name: string; sku: string | null; price: number; online: boolean; quantity: number; variant_count: number };

const PAY: Record<string, string> = { card_online: 'Card (pay link)', bank_transfer: 'Bank transfer', pay_on_delivery: 'Pay on delivery' };
const STATUS: Record<string, string> = { draft: 'Draft', sent: 'Sent', cancelled: 'Cancelled' };

function DraftsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [list, setList] = useState<Draft[] | null>(null);
  const [products, setProducts] = useState<Product[]>([]);
  const [currency, setCurrency] = useState('USD');
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<'draft' | 'all'>('draft');
  const [editing, setEditing] = useState<Draft | 'new' | null>(null);

  const load = useCallback(async () => {
    try {
      const [drafts, items, settings] = await Promise.all([
        rpc('commerce', 'list_drafts', { p_status: null }),
        rpc('commerce', 'list_products').catch(() => []),
        rpc('commerce', 'get_settings').catch(() => null),
      ]);
      setList(drafts || []);
      setProducts(items || []);
      if (settings?.currency) setCurrency(settings.currency);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  // ?id= opens one draft (from "Change order" on an order)
  const router = useRouter();
  const wanted = typeof router.query.id === 'string' ? router.query.id : '';
  useEffect(() => {
    if (!wanted || !list) return;
    const hit = list.find((d) => d.id === wanted);
    if (hit) setEditing(hit);
    router.replace({ pathname: router.pathname }, undefined, { shallow: true });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [wanted, !!list]);

  const shown = useMemo(() => (list || []).filter((d) => filter === 'all' || d.status === 'draft'), [list, filter]);
  const open = (list || []).filter((d) => d.status === 'draft');

  const head = (
    <div className="page-head">
      <div>
        <h1>Draft orders</h1>
        <p className="muted">Take an order by phone, email or chat. Build it here, then send it. The customer gets an email with a link to pay, and it becomes a normal order.</p>
      </div>
      {canEdit && <button type="button" className="primary" onClick={() => setEditing('new')}>New draft</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Draft orders didn’t load" message={error} onRetry={load} /></div>;
  if (!list) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <section className="card">
        <div className={s.title} style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'center' }}>
          <h3 style={{ margin: 0 }}>{filter === 'draft' ? `Open drafts (${open.length})` : 'All drafts'}</h3>
          <div className="row-actions">
            <button type="button" className={filter === 'draft' ? 'primary small' : 'small'} onClick={() => setFilter('draft')}>Open</button>
            <button type="button" className={filter === 'all' ? 'primary small' : 'small'} onClick={() => setFilter('all')}>All</button>
          </div>
        </div>
        {shown.length === 0 ? (
          <EmptyState compact title={filter === 'draft' ? 'No open drafts' : 'No drafts yet'}
            line={canEdit ? 'Choose New draft to build an order for a customer.' : 'Drafts your team builds show here.'} />
        ) : (
          <div className={`table-wrap ${s.hide3}`}>
            <table>
              <thead><tr><th>Customer</th><th>Items</th><th>Payment</th><th className="num">Total</th><th>Status</th></tr></thead>
              <tbody>
                {shown.map((d) => (
                  <tr key={d.id} onClick={() => setEditing(d)} style={{ cursor: 'pointer' }}>
                    <td><strong>{d.customer_name}</strong><div className="muted small">{d.email}</div></td>
                    <td className="wrap">{d.lines.map((l) => `${l.quantity} × ${l.name || 'Item'}`).join(', ')}</td>
                    <td>{PAY[d.payment_method] || d.payment_method}</td>
                    <td className="num">{d.order ? amount(d.order.total, currency) : d.totals ? amount(d.totals.total, currency) : '—'}</td>
                    <td>
                      <span className={`badge${d.status === 'draft' && d.problem ? ' due' : ''}`}>{d.status === 'draft' && d.problem ? 'Needs a fix' : STATUS[d.status]}</span>
                      {d.order && <div className="muted small">Order #{d.order.number}{d.order.paid ? ' · paid' : ''}</div>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      {editing && (
        <DraftEditor draft={editing === 'new' ? null : editing} products={products} currency={currency} canEdit={canEdit}
          onClose={() => setEditing(null)} onSaved={(d) => { setEditing(d.status === 'draft' ? d : null); load(); }} />
      )}
    </div>
  );
}

const blank = { customer_name: '', email: '', phone: '', address_line1: '', address_line2: '', city: '', postcode: '', country: '', note: '', discount_code: '', shipping: '', payment_method: 'card_online' };

function DraftEditor({ draft, products, currency, canEdit, onClose, onSaved }: {
  draft: Draft | null; products: Product[]; currency: string; canEdit: boolean; onClose: () => void; onSaved: (d: Draft) => void;
}) {
  const locked = !canEdit || (!!draft && draft.status !== 'draft');
  const [form, setForm] = useState(() => draft ? {
    customer_name: draft.customer_name, email: draft.email, phone: draft.phone || '', address_line1: draft.address_line1 || '',
    address_line2: draft.address_line2 || '', city: draft.city || '', postcode: draft.postcode || '', country: draft.country || '',
    note: draft.note || '', discount_code: draft.discount_code || '', shipping: draft.shipping == null ? '' : String(draft.shipping),
    payment_method: draft.payment_method,
  } : blank);
  const [lines, setLines] = useState<Line[]>(draft?.lines || []);
  const [pick, setPick] = useState('');
  const [problem, setProblem] = useState(draft?.status === 'draft' ? draft.problem || '' : '');
  const [current, setCurrent] = useState<Draft | null>(draft);
  const { busy, run } = useSubmit();

  const sellable = useMemo(() => products.filter((p) => p.online && !p.variant_count && Number(p.price) > 0), [products]);
  const byId = useMemo(() => new Map(products.map((p) => [p.item_id, p])), [products]);
  const set = (k: keyof typeof blank) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });
  const addLine = () => {
    if (!pick) return;
    const have = lines.find((l) => l.item_id === pick);
    setLines(have ? lines.map((l) => (l.item_id === pick ? { ...l, quantity: Math.min(l.quantity + 1, 999) } : l))
      : [...lines, { item_id: pick, quantity: 1, name: byId.get(pick)?.name }]);
    setPick('');
  };
  const estimate = lines.reduce((sum, l) => sum + l.quantity * Number(byId.get(l.item_id)?.price || 0), 0);

  const save = () => run(async () => {
    setProblem('');
    try {
      const saved: Draft = await rpc('commerce', 'save_draft', { p_id: current?.id || null, p_data: { ...form, lines: lines.map(({ item_id, quantity }) => ({ item_id, quantity })) } });
      setCurrent(saved);
      setProblem(saved.problem || '');
      toast.success(current ? 'Draft saved' : 'Draft created');
      return saved;
    } catch (err: any) {
      setProblem(err.message);
      return undefined;
    }
  });
  const submit = async (event: FormEvent) => { event.preventDefault(); const saved = await save(); if (saved) onSaved(saved); };
  const send = () => run(async () => {
    setProblem('');
    try {
      const saved: Draft = await rpc('commerce', 'save_draft', { p_id: current?.id || null, p_data: { ...form, lines: lines.map(({ item_id, quantity }) => ({ item_id, quantity })) } });
      if (saved.problem) { setCurrent(saved); setProblem(saved.problem); return; }
      const sent: any = await rpc('commerce', 'send_draft', { p_id: saved.id });
      toast.success(`Order #${sent.order?.number} sent to ${sent.email}`, { detail: sent.pay_link ? 'They got a link to pay by card.' : 'They got an email with the order.' });
      onSaved(sent);
    } catch (err: any) {
      setProblem(err.message);
    }
  });
  const cancel = () => run(async () => {
    if (!current) { onClose(); return; }
    try {
      const done: Draft = await rpc('commerce', 'cancel_draft', { p_id: current.id });
      toast.success('Draft cancelled');
      onSaved(done);
    } catch (err: any) {
      setProblem(err.message);
    }
  });

  const t = current?.status === 'draft' ? current.totals : null;
  return (
    <Modal title={draft ? (draft.status === 'draft' ? `Draft for ${draft.customer_name}` : `${STATUS[draft.status]} draft`) : 'New draft order'} onClose={onClose}>
      <form onSubmit={submit}>
        {current?.replaces && current.status === 'draft' && (
          <p className="card" style={{ marginTop: 0 }}>This changes <Link href={`/dashboard/shop/orders?id=${current.replaces.id}`}>order #{current.replaces.number}</Link>. Sending it cancels that order and sends the customer the changed one.</p>
        )}
        {draft?.order && (
          <p className="card" style={{ marginTop: 0 }}>
            Became <Link href={`/dashboard/shop/orders?id=${draft.order.id}`}>order #{draft.order.number}</Link>
            {' · '}{amount(draft.order.total, currency)}{draft.order.paid ? ' · paid' : ' · waiting for payment'}
          </p>
        )}
        <fieldset disabled={locked} style={{ border: 0, padding: 0, margin: 0 }}>
          <h4 style={{ margin: '0 0 8px' }}>Items</h4>
          {lines.length === 0 ? <p className="muted small">No items yet.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Price</th><th className="num">Qty</th><th /></tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={l.item_id}>
                      <td>{l.name || byId.get(l.item_id)?.name || 'Item'}</td>
                      <td className="num">{byId.get(l.item_id) ? amount(byId.get(l.item_id)!.price, currency) : '—'}</td>
                      <td className="num"><input type="number" min={1} max={999} value={l.quantity} aria-label={`Quantity of ${l.name || 'item'}`} style={{ width: 72 }}
                        onChange={(e) => setLines(lines.map((x) => (x.item_id === l.item_id ? { ...x, quantity: Math.max(1, Math.min(999, Number(e.target.value) || 1)) } : x)))} /></td>
                      <td><button type="button" className="small" onClick={() => setLines(lines.filter((x) => x.item_id !== l.item_id))}>Remove</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {!locked && (
            <div className="row-actions" style={{ margin: '8px 0 16px' }}>
              <select value={pick} onChange={(e) => setPick(e.target.value)} aria-label="Product to add">
                <option value="">Choose a product…</option>
                {sellable.map((p) => <option key={p.item_id} value={p.item_id}>{p.name}{p.sku ? ` (${p.sku})` : ''} · {amount(p.price, currency)}</option>)}
              </select>
              <button type="button" onClick={addLine} disabled={!pick}>Add</button>
            </div>
          )}
          {!locked && sellable.length === 0 && <p className="muted small">Only products sold online with a price can go on a draft. Set them up in <Link href="/dashboard/shop/products">Products</Link>.</p>}

          <h4 style={{ margin: '0 0 8px' }}>Customer</h4>
          <div className="form-grid">
            <label>Name<input required maxLength={120} value={form.customer_name} onChange={set('customer_name')} /></label>
            <label>Email<input required type="email" maxLength={254} value={form.email} onChange={set('email')} /></label>
            <label>Phone<input maxLength={40} value={form.phone} onChange={set('phone')} /></label>
            <label>Street address<input maxLength={200} value={form.address_line1} onChange={set('address_line1')} /></label>
            <label>Address line 2<input maxLength={200} value={form.address_line2} onChange={set('address_line2')} /></label>
            <label>Town or city<input maxLength={100} value={form.city} onChange={set('city')} /></label>
            <label>Postcode<input maxLength={20} value={form.postcode} onChange={set('postcode')} /></label>
            <label>Country<input maxLength={60} value={form.country} onChange={set('country')} /></label>
          </div>

          <h4 style={{ margin: '16px 0 8px' }}>Payment and extras</h4>
          <div className="form-grid">
            <label>How they pay
              <select value={form.payment_method} onChange={set('payment_method')}>
                {Object.entries(PAY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Shipping ({currency})<input type="number" min="0" step="0.01" value={form.shipping} onChange={set('shipping')} placeholder="Blank uses your shop's rate" /></label>
            <label>Discount code<input maxLength={32} value={form.discount_code} onChange={set('discount_code')} placeholder="Optional" /></label>
            <label style={{ gridColumn: '1 / -1' }}>Note for the customer<textarea maxLength={500} rows={2} value={form.note} onChange={set('note')} placeholder="Shown in their email and on the order" /></label>
          </div>
        </fieldset>

        <div className="card" style={{ margin: '12px 0' }}>
          {t ? (
            <>
              <div>Items {amount(t.subtotal, currency)}{Number(t.discount) > 0 && <> · discount −{amount(t.discount, currency)}</>}{Number(t.tax) > 0 && <> · tax {amount(t.tax, currency)}</>} · shipping {amount(t.shipping, currency)}</div>
              <strong>Total {amount(t.total, currency)}</strong>
            </>
          ) : !locked ? <span className="muted">About {amount(estimate, currency)} before tax and shipping. Save to see the exact total.</span> : null}
        </div>
        <ErrorNotice message={problem} />
        <div className="form-actions">
          {!locked && <button type="button" className="primary" disabled={busy || lines.length === 0} onClick={send}>Send to customer</button>}
          {!locked && <button disabled={busy || lines.length === 0}>Save draft</button>}
          {!locked && current && <button type="button" disabled={busy} onClick={cancel}>Cancel draft</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
        {!locked && <p className="muted small">Sending takes the stock, makes the invoice and emails {form.email || 'the customer'}. Prices are today’s shop prices.</p>}
      </form>
    </Modal>
  );
}
