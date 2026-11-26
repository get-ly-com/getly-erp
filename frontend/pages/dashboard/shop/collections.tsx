import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shop > Collections: groups of products shown on the web shop, each with its own page at /shop/<shop>/c/<address>.
// A collection holds the products you pick, and can also take every item in an Inventory category.
export default function ShopCollections() {
  return <AppShell><CollectionsApp /></AppShell>;
}

type Data = {
  shop: { slug: string | null; enabled: boolean };
  collections: any[];
  products: { item_id: string; name: string; sku: string | null; category_id: string | null; online: boolean; photo_url: string | null }[];
  categories: { id: string; name: string }[];
};

function CollectionsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'list_collections'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = async (c: any) => {
    if (!(await confirmDialog(`Delete the collection ${c.name}? Its page goes from the web shop. The products stay.`))) return;
    try {
      await rpc('commerce', 'delete_collection', { p_id: c.id });
      toast.success('Collection deleted', { detail: c.name });
      load();
    } catch (err: any) {
      toast.error('That didn’t delete', { detail: err.message });
    }
  };

  const base = data?.shop.slug ? `/shop/${data.shop.slug}` : '';
  const head = (
    <div className="page-head">
      <div>
        <h1>Collections</h1>
        <p className="muted">Group your products for the web shop, like Gift sets or New in. Shoppers can browse each one and search inside it.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setEditing({ online: true, item_ids: [] })}><Icon name="plus" size={16} /> New collection</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Collections didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={4} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {!data.shop.enabled && <p className="notice">Your web shop is switched off. Collections show once you turn it on in Shop settings.</p>}
      {data.collections.length === 0 ? (
        <div className="card"><EmptyState icon="item" title="No collections yet" line="Make one for each kind of thing you sell. Each gets its own page and a button on the shop."
          action={canEdit ? { label: 'New collection', onClick: () => setEditing({ online: true, item_ids: [] }) } : undefined} /></div>
      ) : (
        <div className="card">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Collection</th><th className="num">On the shop</th><th className={s.hidePhone}>Also takes</th><th>Shown</th>{canEdit && <th />}</tr></thead>
              <tbody>
                {data.collections.map((c) => (
                  <tr key={c.id}>
                    <td className="wrap">
                      <strong>{c.name}</strong>
                      <div className="muted small">{base && data.shop.enabled ? <a href={`${base}/c/${c.slug}`} target="_blank" rel="noreferrer">{`${base}/c/${c.slug}`}</a> : `/c/${c.slug}`}</div>
                    </td>
                    <td className="num">{c.online_count}</td>
                    <td className={s.hidePhone}>{c.category ? `Everything in ${c.category}` : <span className="muted">Only picked products</span>}</td>
                    <td>{c.online ? 'Yes' : <span className="muted">Hidden</span>}</td>
                    {canEdit && <td className="row-actions" style={{ whiteSpace: 'nowrap' }}>
                      <button className="small" onClick={() => setEditing(c)} aria-label={`Edit ${c.name}`}>Edit</button>{' '}
                      <button className="small ghost" onClick={() => remove(c)} aria-label={`Delete ${c.name}`}>Delete</button>
                    </td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
      {editing && <CollectionForm collection={editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function CollectionForm({ collection, data, onClose, onSaved }: { collection: any; data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: collection.name || '', slug: collection.slug || '', description: collection.description || '', image_url: collection.image_url || '',
    category_id: collection.category_id || '', seo_title: collection.seo_title || '', seo_description: collection.seo_description || '',
    sort: String(collection.sort ?? 0), online: collection.online ?? true
  });
  const [chosen, setChosen] = useState<string[]>(collection.item_ids || []);
  const [search, setSearch] = useState('');
  const [onlyOnline, setOnlyOnline] = useState(true);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const picked = new Set(chosen);
  const list = useMemo(() => data.products.filter((p) => (!onlyOnline || p.online || picked.has(p.item_id))
    && (!search.trim() || `${p.name} ${p.sku || ''}`.toLowerCase().includes(search.trim().toLowerCase()))).slice(0, 300), [data.products, search, onlyOnline, chosen]);
  const toggle = (id: string) => setChosen((current) => (current.includes(id) ? current.filter((x) => x !== id) : [...current, id]));
  const fromCategory = form.category_id ? data.products.filter((p) => p.category_id === form.category_id && !picked.has(p.item_id)).length : 0;

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'save_collection', { p_data: { id: collection.id || null, ...form, category_id: form.category_id || null, item_ids: chosen } });
        toast.success('Collection saved', { detail: form.name });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={collection.id ? `Edit ${collection.name}` : 'New collection'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Gift sets" /></label>
          <label>Web address<input maxLength={60} value={form.slug} onChange={(e) => set('slug', e.target.value)} placeholder="Made from the name" />
            <span className="muted small">Letters, numbers and dashes, like gift-sets</span>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={2} maxLength={1000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="Shown at the top of the collection page" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Picture link<input type="url" maxLength={500} pattern="https://.*" value={form.image_url} onChange={(e) => set('image_url', e.target.value)} placeholder="https://..." /></label>
          <label>Also take every item in
            <select value={form.category_id} onChange={(e) => set('category_id', e.target.value)}>
              <option value="">No category, only the products picked below</option>
              {data.categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
            {fromCategory > 0 && <span className="muted small">Adds {fromCategory} more {fromCategory === 1 ? 'item' : 'items'} from Inventory, if they are sold online</span>}
          </label>
          <label>Position<input type="number" min={-10000} max={10000} step={1} value={form.sort} onChange={(e) => set('sort', e.target.value)} />
            <span className="muted small">Lower numbers show first</span>
          </label>
          <label>Search title<input maxLength={70} value={form.seo_title} onChange={(e) => set('seo_title', e.target.value)} placeholder="Optional, up to 70 characters" /></label>
          <label>Search description<input maxLength={300} value={form.seo_description} onChange={(e) => set('seo_description', e.target.value)} placeholder="Optional, shown by search engines" /></label>
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.online} onChange={(e) => set('online', e.target.checked)} /> Show on the web shop</label>
        </div>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend><strong>Products</strong> <span className="muted small">{chosen.length} picked</span></legend>
          <div className={s.filterBar} style={{ marginBottom: 0 }}>
            <input type="search" placeholder="Search name or SKU" aria-label="Search products" value={search} onChange={(e) => setSearch(e.target.value)} />
            <label className={s.inlineCheck}><input type="checkbox" checked={onlyOnline} onChange={(e) => setOnlyOnline(e.target.checked)} /> Sold online only</label>
          </div>
          <div style={{ maxHeight: 280, overflow: 'auto', border: '1px solid var(--border)', borderRadius: 'var(--r-md)', padding: 8 }}>
            {list.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No products match.</p> : list.map((p) => (
              <label key={p.item_id} className={s.inlineCheck} style={{ padding: '6px 0', fontWeight: 400 }}>
                <input type="checkbox" checked={picked.has(p.item_id)} onChange={() => toggle(p.item_id)} />
                <span>{p.name}{p.sku ? <span className="muted small"> · {p.sku}</span> : null}{!p.online && <span className="muted small"> · not sold online yet</span>}</span>
              </label>
            ))}
          </div>
          <p className="muted small" style={{ margin: 0 }}>Only products sold online show on the shop. Turn that on in Products.</p>
        </fieldset>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
