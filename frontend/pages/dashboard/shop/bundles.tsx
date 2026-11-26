import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ShopNav, { amount, cents } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shop > Bundles: kits made of other Inventory items. A kit has no stock of its own. When one sells (online, at
// the register or on an invoice) the stock is taken from its items, and a refund or cancel puts them back.
export default function ShopBundles() {
  return <AppShell><BundlesApp /></AppShell>;
}

type Item = { id: string; name: string; sku: string | null; price: number; quantity: number; unit: string };
type Data = { currency: string; shop: { slug: string | null; enabled: boolean }; bundles: any[]; items: Item[] };

function BundlesApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'list_bundles'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = async (b: any) => {
    if (!(await confirmDialog(`Stop selling ${b.name} as a kit? It comes off the web shop. Past orders keep what was in them. The item stays in Inventory with no stock.`))) return;
    try {
      await rpc('commerce', 'delete_bundle', { p_item: b.item_id });
      toast.success('Kit removed', { detail: b.name });
      load();
    } catch (err: any) {
      toast.error('That didn’t delete', { detail: err.message });
    }
  };

  const cur = data?.currency;
  const blank = { pricing: 'sum_less', discount_kind: 'percent', discount_value: 10, online: true, components: [] };
  const head = (
    <div className="page-head">
      <div>
        <h1>Bundles and kits</h1>
        <p className="muted">Sell several items together as one product. Stock comes from the items in the kit each time one sells.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setEditing(blank)}><Icon name="plus" size={16} /> New kit</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Kits didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {data.bundles.length === 0 ? (
        <div className="card"><EmptyState icon="item" title="No kits yet" line="For example a gift box of two mugs and a tea tin, priced as a whole or at the items’ prices less a discount."
          action={canEdit ? { label: 'New kit', onClick: () => setEditing(blank) } : undefined} /></div>
      ) : (
        <div className="card">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Kit</th><th className="num">Price</th><th className={`num ${s.hidePhone}`}>Items cost</th><th className="num">Can make</th><th className={`num ${s.hidePhone}`}>Sold, 30 days</th><th>Online</th>{canEdit && <th />}</tr></thead>
              <tbody>
                {data.bundles.map((b) => (
                  <tr key={b.item_id}>
                    <td className="wrap">
                      <strong>{b.name}</strong>
                      <div className="muted small">{b.components.map((c: any) => `${c.quantity} x ${c.name}`).join(', ')}</div>
                      <div className="muted small">{b.sku}{b.pricing === 'sum_less' ? ` · items less ${b.discount_kind === 'percent' ? `${Number(b.discount_value)}%` : amount(b.discount_value, cur)}` : ' · own price'}</div>
                    </td>
                    <td className="num">{amount(b.price, cur)}</td>
                    <td className={`num ${s.hidePhone}`}>{amount(b.value, cur)}</td>
                    <td className="num">{Number(b.available) <= 0 ? <span className="badge out">None</span> : b.available}</td>
                    <td className={`num ${s.hidePhone}`}>{b.sold_30}</td>
                    <td>{b.online ? (data.shop.slug && data.shop.enabled ? <a href={`/shop/${data.shop.slug}/p/${b.key}`} target="_blank" rel="noreferrer">Yes</a> : 'Yes') : <span className="muted">No</span>}</td>
                    {canEdit && <td className="row-actions" style={{ whiteSpace: 'nowrap' }}>
                      <button className="small" onClick={() => setEditing(b)} aria-label={`Edit ${b.name}`}>Edit</button>{' '}
                      <button className="small ghost" onClick={() => remove(b)} aria-label={`Remove kit ${b.name}`}>Delete</button>
                    </td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small" style={{ margin: '8px 0 0' }}>“Can make” is how many kits the items in stock make now. Photos and the product page are set in <Link href="/dashboard/shop/products">Products</Link>.</p>
        </div>
      )}
      {editing && <BundleForm bundle={editing} items={data.items} currency={cur} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

type Row = { item_id: string; quantity: string };

function BundleForm({ bundle, items, currency, onClose, onSaved }: { bundle: any; items: Item[]; currency?: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: bundle.name || '', sku: bundle.sku || '', pricing: bundle.pricing || 'sum_less', price: bundle.price != null ? String(bundle.price) : '',
    discount_kind: bundle.discount_kind || 'percent', discount_value: bundle.discount_value != null ? String(Number(bundle.discount_value)) : '0',
    online: bundle.online ?? true, description: bundle.description || '', photo_url: bundle.photo_url || ''
  });
  const [rows, setRows] = useState<Row[]>(() => (bundle.components?.length ? bundle.components : [{}, {}]).map((c: any) => ({ item_id: c.item_id || '', quantity: String(c.quantity || 1) })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const setRow = (i: number, patch: Partial<Row>) => setRows((all) => all.map((r, n) => (n === i ? { ...r, ...patch } : r)));
  const byId = useMemo(() => new Map(items.map((i) => [i.id, i])), [items]);
  // An item already in this kit stays pickable even though the list leaves out kits
  const options = items.filter((i) => i.id !== bundle.item_id);

  const used = rows.filter((r) => r.item_id);
  const value = cents(used.reduce((sum, r) => sum + Number(byId.get(r.item_id)?.price || 0) * (Number(r.quantity) || 0), 0));
  const can = used.length ? Math.min(...used.map((r) => Math.floor(Math.max(0, Number(byId.get(r.item_id)?.quantity || 0)) / Math.max(1, Number(r.quantity) || 1)))) : 0;
  const off = Number(form.discount_value) || 0;
  const price = form.pricing === 'fixed' ? Number(form.price) || 0 : Math.max(0, cents(form.discount_kind === 'percent' ? value * (1 - off / 100) : value - off));

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'save_bundle', { p_data: {
          item_id: bundle.item_id || null, name: form.name, sku: form.sku, pricing: form.pricing,
          price: form.pricing === 'fixed' ? form.price : null, discount_kind: form.discount_kind, discount_value: form.pricing === 'sum_less' ? form.discount_value : 0,
          online: form.online, description: form.description, photo_url: form.photo_url,
          components: used.map((r) => ({ item_id: r.item_id, quantity: Number(r.quantity) }))
        } });
        toast.success('Kit saved', { detail: form.name });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={bundle.item_id ? `Edit ${bundle.name}` : 'New kit'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Tea lover’s gift box" /></label>
          <label>SKU<input maxLength={64} value={form.sku} disabled={!!bundle.item_id} onChange={(e) => set('sku', e.target.value)} placeholder="We make one" />
            {bundle.item_id && <span className="muted small">Change the SKU in Inventory</span>}
          </label>
        </div>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend><strong>In the kit</strong></legend>
          {rows.map((r, i) => (
            <div key={i} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
              <label style={{ flex: '3 1 200px' }}>Item
                <select value={r.item_id} onChange={(e) => setRow(i, { item_id: e.target.value })}>
                  <option value="">Choose an item</option>
                  {options.map((it) => <option key={it.id} value={it.id}>{it.name}{it.sku ? ` (${it.sku})` : ''} · {it.quantity} in stock</option>)}
                </select>
              </label>
              <label style={{ flex: '1 1 80px' }}>How many<input type="number" min={1} max={999} step={1} value={r.quantity} onChange={(e) => setRow(i, { quantity: e.target.value })} /></label>
              <button type="button" className="ghost small" aria-label={`Remove line ${i + 1}`} onClick={() => setRows((all) => all.filter((_, n) => n !== i))}><Icon name="x" size={14} /></button>
            </div>
          ))}
          {rows.length < 30 && <div><button type="button" className="small" onClick={() => setRows((all) => [...all, { item_id: '', quantity: '1' }])}><Icon name="plus" size={14} /> Add an item</button></div>}
          <p className="muted small" style={{ margin: 0 }}>Bought on their own these cost {amount(value, currency)}. With today’s stock you can make {can} {can === 1 ? 'kit' : 'kits'}.</p>
        </fieldset>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend><strong>Price</strong></legend>
          <div className={s.payChoices}>
            <label className={s.payChoice}>
              <input type="radio" name="pricing" checked={form.pricing === 'sum_less'} onChange={() => set('pricing', 'sum_less')} />
              <span><strong>The items’ prices less a discount</strong><small>Follows the items’ prices when they change</small></span>
            </label>
            <label className={s.payChoice}>
              <input type="radio" name="pricing" checked={form.pricing === 'fixed'} onChange={() => set('pricing', 'fixed')} />
              <span><strong>One price for the kit</strong><small>Stays the same when the items’ prices change</small></span>
            </label>
          </div>
          {form.pricing === 'fixed' ? (
            <label>Kit price ({currency || 'USD'})<input type="number" required min="0.01" step="0.01" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          ) : (
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
              <label style={{ flex: '1 1 120px' }}>Take off<input type="number" min="0" step="0.01" value={form.discount_value} onChange={(e) => set('discount_value', e.target.value)} /></label>
              <label style={{ flex: '1 1 160px' }}>As
                <select value={form.discount_kind} onChange={(e) => set('discount_kind', e.target.value)}>
                  <option value="percent">Percent of the items’ total</option>
                  <option value="amount">Amount ({currency || 'USD'})</option>
                </select>
              </label>
            </div>
          )}
          <p style={{ margin: 0 }}>Kit price: <strong>{amount(price, currency)}</strong>{value > price && price > 0 ? <span className="muted small"> · shoppers save {amount(cents(value - price), currency)}</span> : null}</p>
        </fieldset>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={2} maxLength={1000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="What shoppers should know" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Photo link<input type="url" maxLength={500} pattern="https://.*" value={form.photo_url} onChange={(e) => set('photo_url', e.target.value)} placeholder="https://..." /></label>
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.online} onChange={(e) => set('online', e.target.checked)} /> Sell this kit on the web shop</label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !used.length}>Save kit</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
