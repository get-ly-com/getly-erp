import { FormEvent, useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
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

// Wholesale: trade prices for a customer group. Each price list is a percent off the shop price for everyone in
// the group (CRM > Pricing groups). Checkout only accepts it from those customers' emails, and it is applied for them
// when they are signed in to their shop account.
export default function ShopWholesale() {
  return <AppShell><WholesaleApp /></AppShell>;
}

type Price = { item_id: string; name: string; sku: string | null; price: number; shop_price: number | null };
type List = { id: string; name: string; group_id: string; group: string; percent: number; min_subtotal: number | null; active: boolean; members: number; with_email: number; orders: number; saved: number; prices: Price[] };
type Product = { item_id: string; name: string; sku: string | null; price: number; online: boolean; variant_count: number };
type Group = { id: string; name: string; members: number };

function WholesaleApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<{ lists: List[]; groups: Group[] } | null>(null);
  const [currency, setCurrency] = useState('USD');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<List | 'new' | null>(null);
  const [pricing, setPricing] = useState<List | null>(null);
  const [products, setProducts] = useState<Product[]>([]);

  const load = useCallback(async () => {
    try {
      const [d, settings, items] = await Promise.all([rpc('commerce', 'list_wholesale'), rpc('commerce', 'get_settings').catch(() => null), rpc('commerce', 'list_products').catch(() => [])]);
      setData(d);
      setProducts(items || []);
      if (settings?.currency) setCurrency(settings.currency);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Wholesale</h1>
        <p className="muted">Give trade customers their own prices. Pick a customer group, then set a trade price per product, a percent off everything else, or both. Trade customers sign in to their shop account and get their prices at checkout.</p>
      </div>
      {canEdit && data && data.groups.length > 0 && <button type="button" className="primary" onClick={() => setEditing('new')}>New price list</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Wholesale didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={3} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <section className="card">
        {data.groups.length === 0 ? (
          <EmptyState compact title="Make a customer group first" line="Put your trade customers in a group, for example Trade or Resellers, then come back to give it a price list." />
        ) : data.lists.length === 0 ? (
          <EmptyState compact title="No price lists yet" line={canEdit ? 'Choose New price list to give a group trade prices.' : 'Price lists your team sets up show here.'} />
        ) : (
          <div className={`table-wrap ${s.hide3}`}>
            <table>
              <thead><tr><th>Price list</th><th className="num">Off everything else</th><th className="num">Product prices</th><th>Who</th><th className="num">Orders</th><th className="num">Given</th><th /></tr></thead>
              <tbody>
                {data.lists.map((w) => (
                  <tr key={w.id}>
                    <td><strong>{w.name}</strong>{!w.active && <> <span className="badge">Off</span></>}{w.min_subtotal ? <div className="muted small">Orders of {amount(w.min_subtotal, currency)} or more</div> : null}</td>
                    <td className="num">{Number(w.percent) > 0 ? `${Number(w.percent)}%` : '—'}</td>
                    <td className="num">{canEdit ? <button type="button" className="small" onClick={() => setPricing(w)}>{w.prices.length ? `${w.prices.length} products` : 'Set prices'}</button> : w.prices.length}</td>
                    <td>{w.group}<div className="muted small">{w.members} customers{w.with_email < w.members ? `, ${w.members - w.with_email} with no email (can’t use it)` : ''}</div>
                      {w.active && w.with_email === 0 && <div className="small"><span className="badge due">Not working yet</span> no one in the group has an email</div>}</td>
                    <td className="num">{w.orders}</td>
                    <td className="num">{amount(w.saved, currency)}</td>
                    <td>{canEdit && <button type="button" className="small" onClick={() => setEditing(w)}>Edit</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small" style={{ marginBottom: 0 }}>Make groups and add trade customers in <Link href="/dashboard/crm/pricing">CRM pricing</Link>. Price lists update by themselves.</p>
      </section>
      {editing && <WholesaleForm list={editing === 'new' ? null : editing} groups={data.groups} currency={currency}
        onClose={() => setEditing(null)} onSaved={(d) => { setData(d); setEditing(null); }} />}
      {pricing && <PriceEditor list={pricing} products={products} currency={currency}
        onClose={() => setPricing(null)} onSaved={(d) => { setData(d); setPricing(null); }} />}
    </div>
  );
}

function WholesaleForm({ list, groups, currency, onClose, onSaved }: {
  list: List | null; groups: Group[]; currency: string; onClose: () => void; onSaved: (d: { lists: List[]; groups: Group[] }) => void;
}) {
  const [form, setForm] = useState({
    name: list?.name || 'Trade', group_id: list?.group_id || groups[0]?.id || '', percent: list ? String(list.percent) : '15',
    min_subtotal: list?.min_subtotal == null ? '' : String(list.min_subtotal), active: list?.active ?? true,
  });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const d = await rpc('commerce', 'save_wholesale', { p_id: list?.id || null, p_data: { ...form, percent: Number(form.percent) } });
        toast.success(list ? 'Price list saved' : 'Price list made', { detail: `${form.percent}% off for ${groups.find((g) => g.id === form.group_id)?.name || 'the group'}` });
        onSaved(d);
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!list) return;
    try {
      const d = await rpc('commerce', 'delete_wholesale', { p_id: list.id });
      toast.success('Price list removed');
      onSaved(d);
    } catch (err: any) {
      setProblem(err.message);
    }
  });

  return (
    <Modal title={list ? `Edit ${list.name}` : 'New price list'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Customer group
            <select value={form.group_id} onChange={(e) => setForm({ ...form, group_id: e.target.value })}>
              {groups.map((g) => <option key={g.id} value={g.id}>{g.name} ({g.members})</option>)}
            </select>
          </label>
           <label>Off everything else (%)<input required type="number" min="0" max="90" step="0.01" value={form.percent} onChange={(e) => setForm({ ...form, percent: e.target.value })} /></label>
          <label>Minimum order ({currency})<input type="number" min="0" step="0.01" value={form.min_subtotal} onChange={(e) => setForm({ ...form, min_subtotal: e.target.value })} placeholder="No minimum" /></label>
          <label className="check" style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On</label>
        </div>
        <p className="muted small">This comes off every product at the shop price, except products with their own trade price (set those with Product prices). Use 0% for product prices only. It does not add to other discount codes.</p>
        {problem && <ErrorNotice message={problem} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          {list && <button type="button" className="danger" disabled={busy} onClick={remove}>Remove</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PriceEditor({ list, products, currency, onClose, onSaved }: {
  list: List; products: Product[]; currency: string; onClose: () => void; onSaved: (d: { lists: List[]; groups: Group[] }) => void;
}) {
  const [rows, setRows] = useState(list.prices.map((p) => ({ item_id: p.item_id, name: p.name, shop: p.shop_price, price: String(p.price) })));
  const [pick, setPick] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const choices = products.filter((p) => p.online && !p.variant_count && !rows.some((r) => r.item_id === p.item_id));
  const add = () => {
    const p = products.find((x) => x.item_id === pick);
    if (!p) return;
    setRows([...rows, { item_id: p.item_id, name: p.name, shop: Number(p.price), price: '' }]);
    setPick('');
  };
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const d = await rpc('commerce', 'save_wholesale_prices', { p_list: list.id, p_prices: rows.map((r) => ({ item_id: r.item_id, price: Number(r.price) })) });
        toast.success('Trade prices saved', { detail: `${rows.length} products on ${list.name}` });
        onSaved(d);
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  return (
    <Modal title={`Product prices: ${list.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small" style={{ marginTop: 0 }}>{list.group} pays these prices instead of the shop price. A trade price above the shop price is ignored, so a sale never costs them more.</p>
        {rows.length === 0 ? <p className="muted">No product prices yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Product</th><th className="num">Shop price</th><th className="num">Trade price ({currency})</th><th /></tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.item_id}>
                    <td>{r.name}</td>
                    <td className="num">{r.shop == null ? '—' : amount(r.shop, currency)}</td>
                    <td className="num"><input required type="number" min="0" step="0.01" style={{ width: 110 }} aria-label={`Trade price for ${r.name}`} value={r.price}
                      onChange={(e) => setRows(rows.map((x) => (x.item_id === r.item_id ? { ...x, price: e.target.value } : x)))} />
                      {r.shop != null && r.price !== '' && Number(r.price) < r.shop && <div className="muted small">{Math.round((1 - Number(r.price) / r.shop) * 100)}% off</div>}</td>
                    <td><button type="button" className="small" onClick={() => setRows(rows.filter((x) => x.item_id !== r.item_id))}>Remove</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <div className="row-actions" style={{ margin: '8px 0' }}>
          <select value={pick} onChange={(e) => setPick(e.target.value)} aria-label="Product to add">
            <option value="">Choose a product…</option>
            {choices.map((p) => <option key={p.item_id} value={p.item_id}>{p.name}{p.sku ? ` (${p.sku})` : ''} · {amount(p.price, currency)}</option>)}
          </select>
          <button type="button" onClick={add} disabled={!pick}>Add</button>
        </div>
        {problem && <ErrorNotice message={problem} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Save prices</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
