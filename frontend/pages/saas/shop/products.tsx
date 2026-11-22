import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import Segmented from '@/components/ui/Segmented';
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
  const [filter, setFilter] = useState<'all' | 'online' | 'offline' | 'fix'>('all');
  const [search, setSearch] = useState('');
  const [season, setSeason] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [options, setOptions] = useState<any>(null);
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

  // Variants are their own Inventory items; here they show under their product, not as rows of their own
  const products = useMemo(() => (rows || []).filter((row) => !row.variant_of), [rows]);
  const seasons = useMemo(() => products.map((row) => row.season as string | null).filter((v, n, all): v is string => !!v && all.indexOf(v) === n).sort(), [products]);
  // A product needs a fix when it has no price or nothing in stock: it cannot sell
  const needsFix = (row: any) => (row.variant_count > 0 ? Number(row.variant_stock) <= 0 : Number(row.price) <= 0 || Number(row.quantity) <= 0);
  const shown = useMemo(() => products.filter((row) =>
    (filter === 'all' || (filter === 'fix' ? needsFix(row) : (filter === 'online') === !!row.online))
    && (!season || !seasons.includes(season) || row.season === season)
    && (!search.trim() || `${row.name} ${row.sku || ''} ${row.barcode || ''}`.toLowerCase().includes(search.trim().toLowerCase()))), [products, filter, season, seasons, search]);

  const cur = settings?.settings?.currency;
  const online = products.filter((row) => row.online).length;
  const fixCount = products.filter(needsFix).length;
  const filtered = filter !== 'all' || !!season || !!search.trim();
  const clear = () => { setFilter('all'); setSeason(''); setSearch(''); };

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
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Products didn’t load" message={error} onRetry={load} /></div>;
  if (!rows) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={8} columns={6} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'product' : 'products'} shown</p>
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="inventory" title="No items yet" line="Add the things you sell in Inventory, with a price, and they show up here." action={{ label: 'Go to Inventory', href: '/saas/inventory' }} /></div>
      ) : (
        <div className="card">
          <div className={s.filterBar}>
            <div className={s.segScroll}>
              <Segmented label="Show" value={filter} onChange={setFilter}
                options={[
                  { value: 'all', label: `All (${products.length})` },
                  { value: 'online', label: `Online (${online})` },
                  { value: 'offline', label: `Register only (${products.length - online})` },
                  { value: 'fix', label: `Needs a fix (${fixCount})` }
                ]} />
            </div>
            {seasons.length > 0 && (
              <select value={seasons.includes(season) ? season : ''} onChange={(e) => setSeason(e.target.value)} aria-label="Season">
                <option value="">All seasons</option>
                {seasons.map((name) => <option key={name} value={name}>{name}</option>)}
              </select>
            )}
            <input type="search" placeholder="Search name, SKU or barcode" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search products" />
          </div>
          {fixCount > 0 && filter !== 'fix' && (
            <p className={s.resultLine} role="note">
              <span><b className={s.num}>{fixCount}</b> {fixCount === 1 ? 'product can’t' : 'products can’t'} sell right now: no price or out of stock.</span>
              <button type="button" className="small always" onClick={() => setFilter('fix')}>Show them</button>
            </p>
          )}
          {shown.length === 0 ? (filter === 'fix' && !search.trim() && !season
            ? <EmptyState compact tone="done" icon="check" title="Every product can sell" line="All have a price and stock." action={{ label: 'Show all', onClick: clear }} />
            : <EmptyState compact icon="search" title="No products match" line="Try another search or clear the filters." action={{ label: 'Clear filters', onClick: clear }} />) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Product</th><th className="num">Price</th><th className="num">In stock</th><th className={s.hidePhone}>Tax</th><th className={`num ${s.hidePhone}`}>Sold, 30 days</th><th>Online</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {shown.map((row) => (
                    <tr key={row.item_id}>
                      <td className="wrap"><strong>{row.name}</strong>{row.season && <> <span className="badge">{row.season}</span></>}<div className="muted small">{[row.sku, row.barcode].filter(Boolean).join(' · ') || 'No SKU'}{row.photo_url ? ' · has photo' : ''}{row.variant_count > 0 ? ` · ${row.variant_count} variants` : ''}</div></td>
                      <td className="num">{row.variant_count > 0
                        ? (Number(row.variant_min_price) === Number(row.variant_max_price) ? amount(row.variant_min_price, cur) : `${amount(row.variant_min_price, cur)} to ${amount(row.variant_max_price, cur)}`)
                        : Number(row.price) > 0 ? amount(row.price, cur) : <span className="badge due">No price</span>}</td>
                      <td className="num">{row.variant_count > 0
                        ? (Number(row.variant_stock) <= 0 ? <span className="badge out">Out of stock</span> : `${row.variant_stock} ${row.unit || ''}`)
                        : Number(row.quantity) <= 0 ? <span className="badge out">Out of stock</span> : `${row.quantity} ${row.unit || ''}`}</td>
                      <td className={s.hidePhone}>{row.tax_name ? `${row.tax_name}${Number(row.tax_rate) ? ` ${Number(row.tax_rate)}%` : ''}` : <span className="muted">No tax</span>}</td>
                      <td className={`num ${s.hidePhone}`}>{row.sold_30}</td>
                      <td>
                        {canEdit
                          ? <label className={s.inlineCheck}><input type="checkbox" checked={row.online} disabled={busy || (!row.online && Number(row.price) <= 0 && !(row.variant_count > 0))} onChange={() => toggle(row)} aria-label={`Sell ${row.name} online`} /> {row.online ? 'Yes' : 'No'}</label>
                          : (row.online ? 'Yes' : 'No')}
                      </td>
                      {canEdit && <td className="row-actions"><button className="small" onClick={() => setOptions(row)} aria-label={`${row.variant_count > 0 ? 'Variants' : 'Add variants'} for ${row.name}`}>{row.variant_count > 0 ? 'Variants' : 'Add variants'}</button> <button className="small" onClick={() => setEditing(row)} aria-label={`Edit ${row.name}`}>Edit</button></td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
      {options && <VariantEditor product={options} currency={cur} onClose={() => setOptions(null)} onSaved={load} />}
      {editing && <ProductForm product={editing} taxRates={settings?.tax_rates || []} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function ProductForm({ product, taxRates, onClose, onSaved }: { product: any; taxRates: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    online: !!product.online, photo_url: product.photo_url || '', description: product.description || '',
    tax: product.no_tax ? 'none' : product.tax_rate_id || '', sort: String(product.sort ?? 0), season: product.season || ''
  });
  // The product's own page on the web shop (migration 873): web address, search text and more photos
  const [page, setPage] = useState({ slug: '', seo_title: '', seo_description: '', images: '' });
  const [shopSlug, setShopSlug] = useState('');
  useEffect(() => {
    rpc('commerce', 'get_product_page', { p_item: product.item_id }).then((d: any) => {
      if (!d) return;
      setPage({ slug: d.slug || '', seo_title: d.seo_title || '', seo_description: d.seo_description || '', images: (d.images || []).join('\n') });
      setShopSlug(d.shop_slug || '');
    }).catch(() => undefined);
  }, [product.item_id]);
  const setP = (key: string, value: string) => setPage((current) => ({ ...current, [key]: value }));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'save_product', {
          p_item: product.item_id,
          p_data: { online: form.online, photo_url: form.photo_url, description: form.description, sort: form.sort, season: form.season,
            no_tax: form.tax === 'none', tax_rate_id: form.tax === 'none' ? null : form.tax || null }
        });
        await rpc('commerce', 'save_product_page', {
          p_item: product.item_id,
          p_data: { slug: page.slug, seo_title: page.seo_title, seo_description: page.seo_description,
            images: page.images.split('\n').map((x) => x.trim()).filter(Boolean) }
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
          <label>Season<input type="text" maxLength={40} value={form.season} onChange={(e) => set('season', e.target.value)} placeholder="e.g. SS26 or Winter 2026" />
            <span className="muted small">Leave empty for all-year items</span>
          </label>
          <label>Position in the shop<input type="number" min="-10000" max="10000" step="1" value={form.sort} onChange={(e) => set('sort', e.target.value)} />
            <span className="muted small">Lower numbers show first</span>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>More photos<textarea rows={2} value={page.images} onChange={(e) => setP('images', e.target.value)} placeholder="One https:// link per line, up to 8" />
            <span className="muted small">Shown on the product page after the main photo</span>
          </label>
          <label>Web address<input maxLength={60} value={page.slug} onChange={(e) => setP('slug', e.target.value)} placeholder="e.g. blue-linen-shirt" />
            <span className="muted small">{shopSlug ? `/shop/${shopSlug}/p/${page.slug.trim().toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || '...'}` : 'Letters, numbers and dashes'}</span>
          </label>
          <label>Search title<input maxLength={70} value={page.seo_title} onChange={(e) => setP('seo_title', e.target.value)} placeholder="Optional, up to 70 characters" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Search description<textarea rows={2} maxLength={300} value={page.seo_description} onChange={(e) => setP('seo_description', e.target.value)} placeholder="Optional. Shown by search engines and link previews." /></label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Price, stock and barcode come from the item in Inventory. Group products for the shop in <Link href="/saas/shop/collections">Collections</Link>.</p>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

type OptionRow = { name: string; values: string };
type Combo = { option1: string | null; option2: string | null; option3: string | null; title: string };
type VariantRow = Combo & { sku: string; barcode: string; price: string; active: boolean; quantity?: number; saved?: boolean };

const splitValues = (text: string) => text.split(',').map((v) => v.trim()).filter(Boolean);
const keyOf = (v: { option1: string | null; option2: string | null; option3: string | null }) => [v.option1 || '', v.option2 || '', v.option3 || ''].join('\u0000');

// Same rules as the database: up to 3 options, odometer order, at most 100 combinations
function combine(options: OptionRow[]): { combos: Combo[]; problem: string } {
  const named = options.map((o) => ({ name: o.name.trim(), values: splitValues(o.values) })).filter((o) => o.name || o.values.length);
  if (!named.length) return { combos: [], problem: '' };
  const seen = new Set<string>();
  for (const o of named) {
    if (!o.name) return { combos: [], problem: 'Give each option a name, like Size or Colour' };
    if (seen.has(o.name.toLowerCase())) return { combos: [], problem: `You have two options called ${o.name}` };
    seen.add(o.name.toLowerCase());
    if (!o.values.length) return { combos: [], problem: `Add at least one value for ${o.name}` };
    const vals = new Set<string>();
    for (const v of o.values) {
      if (vals.has(v.toLowerCase())) return { combos: [], problem: `${v} is listed twice in ${o.name}` };
      vals.add(v.toLowerCase());
    }
  }
  const total = named.reduce((n, o) => n * o.values.length, 1);
  if (total > 100) return { combos: [], problem: `These options make ${total} variants. The most is 100.` };
  let combos: string[][] = [[]];
  for (const o of named) combos = combos.flatMap((prefix) => o.values.map((v) => [...prefix, v]));
  return { combos: combos.map((vals) => ({ option1: vals[0] ?? null, option2: vals[1] ?? null, option3: vals[2] ?? null, title: vals.join(' / ') })), problem: '' };
}

function VariantEditor({ product, currency, onClose, onSaved }: { product: any; currency?: string; onClose: () => void; onSaved: () => void }) {
  const [loading, setLoading] = useState(true);
  const [options, setOptions] = useState<OptionRow[]>([]);
  const [known, setKnown] = useState<Map<string, VariantRow>>(new Map());
  const [edits, setEdits] = useState<Record<string, Partial<VariantRow>>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('commerce', 'get_variants', { p_item: product.item_id }).then((data: any) => {
      setOptions(data.options.length ? data.options.map((o: any) => ({ name: o.name, values: o.values.join(', ') })) : [{ name: 'Size', values: '' }]);
      setKnown(new Map(data.variants.map((v: any) => [keyOf(v), { ...v, sku: v.sku || '', barcode: v.barcode || '', price: String(v.price), saved: true }])));
      setLoading(false);
    }).catch((err: any) => { setError(err.message); setLoading(false); });
  }, [product.item_id]);

  const { combos, problem } = useMemo(() => combine(options), [options]);
  const rows: VariantRow[] = combos.map((c) => {
    const k = keyOf(c);
    const base = known.get(k);
    return {
      ...c, sku: base?.sku || '', barcode: base?.barcode || '', price: base?.price ?? String(Number(product.price) > 0 ? product.price : ''),
      active: base ? base.active : true, quantity: base?.quantity, saved: !!base, ...edits[k]
    };
  });
  const dropped = Array.from(known.values()).filter((v) => v.active && !combos.some((c) => keyOf(c) === keyOf(v)));

  const setOption = (i: number, key: keyof OptionRow, value: string) => setOptions((current) => current.map((o, n) => (n === i ? { ...o, [key]: value } : o)));
  const edit = (row: VariantRow, key: keyof VariantRow, value: any) => setEdits((current) => ({ ...current, [keyOf(row)]: { ...current[keyOf(row)], [key]: value } }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (problem) { setError(problem); return; }
    return run(async () => {
      try {
        const clean = options.map((o) => ({ name: o.name.trim(), values: splitValues(o.values) })).filter((o) => o.name || o.values.length);
        await rpc('commerce', 'save_variants', {
          p_item: product.item_id,
          p_data: {
            options: clean,
            variants: rows.map((r) => ({ option1: r.option1, option2: r.option2, option3: r.option3, sku: r.sku, barcode: r.barcode, price: r.price === '' ? null : r.price, active: r.active }))
          }
        });
        toast.success(clean.length ? 'Variants saved' : 'Variants removed', { detail: product.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Variants of ${product.name}`} onClose={onClose}>
      {loading ? <SkeletonTable rows={3} columns={4} /> : (
        <form onSubmit={save} className="stack">
          <p className="muted small" style={{ margin: 0 }}>Add options like Size or Colour. Each mix becomes its own item in Inventory with its own SKU, price, barcode and stock. Shoppers pick one before they add it to their cart.</p>
          <div className="stack" style={{ gap: 8 }}>
            {options.map((o, i) => (
              <div key={i} className="form-grid" style={{ alignItems: 'end' }}>
                <label>Option {i + 1}<input maxLength={40} value={o.name} onChange={(e) => setOption(i, 'name', e.target.value)} placeholder="Size" /></label>
                <label>Values<input value={o.values} onChange={(e) => setOption(i, 'values', e.target.value)} placeholder="S, M, L" />
                  <span className="muted small">Separate them with commas</span>
                </label>
                <div><button type="button" className="small" onClick={() => setOptions((current) => current.filter((_, n) => n !== i))}>Remove</button></div>
              </div>
            ))}
            {options.length < 3 && <div><button type="button" className="small" onClick={() => setOptions((current) => [...current, { name: '', values: '' }])}>Add another option</button></div>}
          </div>
          {problem ? <ErrorNotice message={problem} /> : rows.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Variant</th><th>SKU</th><th>Barcode</th><th className="num">Price ({currency || 'USD'})</th><th className="num">In stock</th><th>On sale</th></tr></thead>
                <tbody>
                  {rows.map((r) => (
                    <tr key={keyOf(r)}>
                      <td>{r.title}{!r.saved && <div className="muted small">New</div>}</td>
                      <td><input aria-label={`SKU for ${r.title}`} maxLength={64} value={r.sku} onChange={(e) => edit(r, 'sku', e.target.value)} placeholder="We make one" /></td>
                      <td><input aria-label={`Barcode for ${r.title}`} maxLength={64} value={r.barcode} onChange={(e) => edit(r, 'barcode', e.target.value)} placeholder="Optional" /></td>
                      <td className="num"><input aria-label={`Price for ${r.title}`} type="number" min="0" step="0.01" value={r.price} onChange={(e) => edit(r, 'price', e.target.value)} style={{ width: 96 }} /></td>
                      <td className="num">{r.saved ? r.quantity : <span className="muted">0</span>}</td>
                      <td><label className={s.inlineCheck}><input type="checkbox" checked={r.active} onChange={(e) => edit(r, 'active', e.target.checked)} aria-label={`Sell ${r.title}`} /></label></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {dropped.length > 0 && <p className="muted small" style={{ margin: 0 }}>{dropped.map((d) => d.title).join(', ')} will stop being sold. Their items and stock stay in Inventory.</p>}
          {!rows.length && known.size > 0 && !problem && <p className="muted small" style={{ margin: 0 }}>With no options, this sells as one product again.</p>}
          <p className="muted small" style={{ margin: 0 }}>Add stock for each variant in <Link href="/saas/inventory">Inventory</Link>. Tax, photo and description come from this product.</p>
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button className="primary" disabled={busy || !!problem}>Save variants</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}
