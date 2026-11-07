import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopProducts() {
  return <AppShell><ProductsApp /></AppShell>;
}

function ProductsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [rows, setRows] = useState<any[] | null>(null);
  const [settings, setSettings] = useState<any>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<'all' | 'online' | 'offline'>('all');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [items, config] = await Promise.all([rpc('commerce', 'list_products'), rpc('commerce', 'get_settings')]);
      setRows(items);
      setSettings(config);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const shown = useMemo(() => (rows || []).filter((row) =>
    (filter === 'all' || (filter === 'online') === !!row.online)
    && (!search.trim() || `${row.name} ${row.sku || ''} ${row.barcode || ''}`.toLowerCase().includes(search.trim().toLowerCase()))), [rows, filter, search]);

  const cur = settings?.settings?.currency;
  const online = (rows || []).filter((row) => row.online).length;

  const toggle = (row: any) => run(async () => {
    try {
      await rpc('commerce', 'save_product', { p_item: row.item_id, p_data: { ...row, online: !row.online } });
      toast.success(row.online ? 'Taken off the online shop' : 'Now sold online', { detail: row.name });
      await load();
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Products</h1>
        <p className="muted">Everything in Inventory can be sold at the register. Choose which items your online shop shows.</p>
      </div>
      <Link href="/saas/inventory" className="button">Add items in Inventory</Link>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<div className="card"><EmptyState icon="error" title="Products didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!rows) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={8} columns={6} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="inventory" title="No items yet" line="Add the things you sell in Inventory, with a price, and they show up here." action={{ label: 'Go to Inventory', href: '/saas/inventory' }} /></div>
      ) : (
        <div className="card">
          <div className="report-filters">
            <div className="tabs" role="tablist">
              {(['all', 'online', 'offline'] as const).map((key) => (
                <button key={key} type="button" className={`always ${filter === key ? 'active' : ''}`} onClick={() => setFilter(key)}>
                  {key === 'all' ? `All (${rows.length})` : key === 'online' ? `Online (${online})` : `Register only (${rows.length - online})`}
                </button>
              ))}
            </div>
            <input type="search" placeholder="Search name, SKU or barcode" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search products" />
          </div>
          {shown.length === 0 ? <p className="empty">No products match.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Product</th><th className="num">Price</th><th className="num">In stock</th><th>Tax</th><th className="num">Sold, 30 days</th><th>Online</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {shown.map((row) => (
                    <tr key={row.item_id}>
                      <td className="wrap"><strong>{row.name}</strong><div className="muted small">{[row.sku, row.barcode].filter(Boolean).join(' · ') || 'No SKU'}{row.photo_url ? ' · has photo' : ''}</div></td>
                      <td className="num">{Number(row.price) > 0 ? amount(row.price, cur) : <span className="badge due">No price</span>}</td>
                      <td className="num">{Number(row.quantity) <= 0 ? <span className="badge out">Out</span> : `${row.quantity} ${row.unit || ''}`}</td>
                      <td>{row.tax_name ? `${row.tax_name}${Number(row.tax_rate) ? ` ${Number(row.tax_rate)}%` : ''}` : <span className="muted">No tax</span>}</td>
                      <td className="num">{row.sold_30}</td>
                      <td>
                        {canEdit
                          ? <label className={s.inlineCheck}><input type="checkbox" checked={row.online} disabled={busy || (!row.online && Number(row.price) <= 0)} onChange={() => toggle(row)} aria-label={`Sell ${row.name} online`} /> {row.online ? 'Yes' : 'No'}</label>
                          : (row.online ? 'Yes' : 'No')}
                      </td>
                      {canEdit && <td className="row-actions"><button className="small" onClick={() => setEditing(row)}>Edit</button></td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
      {editing && <ProductForm product={editing} taxRates={settings?.tax_rates || []} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function ProductForm({ product, taxRates, onClose, onSaved }: { product: any; taxRates: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    online: !!product.online, photo_url: product.photo_url || '', description: product.description || '',
    tax: product.no_tax ? 'none' : product.tax_rate_id || '', sort: String(product.sort ?? 0)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'save_product', {
          p_item: product.item_id,
          p_data: { online: form.online, photo_url: form.photo_url, description: form.description, sort: form.sort,
            no_tax: form.tax === 'none', tax_rate_id: form.tax === 'none' ? null : form.tax || null }
        });
        toast.success('Product saved', { detail: product.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={product.name} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}>
            <input type="checkbox" checked={form.online} onChange={(e) => set('online', e.target.checked)} /> Sell this online
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Photo link<input type="url" maxLength={500} pattern="https://.*" value={form.photo_url} onChange={(e) => set('photo_url', e.target.value)} placeholder="https://..." />
            <span className="muted small">A link to a photo that starts with https://</span>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={3} maxLength={1000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="What shoppers should know" /></label>
          <label>Tax
            <select value={form.tax} onChange={(e) => set('tax', e.target.value)}>
              <option value="">Shop default</option>
              <option value="none">No tax</option>
              {taxRates.map((t) => <option key={t.id} value={t.id}>{t.name} ({Number(t.rate)}%)</option>)}
            </select>
          </label>
          <label>Position in the shop<input type="number" min="-10000" max="10000" step="1" value={form.sort} onChange={(e) => set('sort', e.target.value)} />
            <span className="muted small">Lower numbers show first</span>
          </label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Price, stock and barcode come from the item in Inventory.</p>
        </div>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
