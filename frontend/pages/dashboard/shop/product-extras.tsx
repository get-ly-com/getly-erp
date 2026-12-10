import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { SortTh, useSort } from '@/components/AccountingKit';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Shop > Product extras (1550): colour or picture swatches for options, a picture per variant, and
// personalisation fields (name on a mug, a gift message, a colour) with a live preview on the product page.

export default function ShopProductExtras() {
  return <AppShell><ExtrasApp /></AppShell>;
}

type Field = { label: string; kind: 'text' | 'choice' | 'colour'; max?: number; required?: boolean; choices?: string[]; preview?: boolean };
type Product = {
  id: string; name: string; photo: string | null; images: string[];
  swatches: Record<string, Record<string, string>> | null; fields: Field[] | null;
  options: { name: string; values: string[] }[] | null; variants: { id: string; title: string; image_url: string | null }[] | null;
};
// Starting swatch colours for common option values. These are product data saved on the shop
// (the colour picker needs hex), not interface colours, so they are not theme variables.
const COLOURS: Record<string, string> = { black: '#111111', white: '#ffffff', red: '#d32f2f', blue: '#1e63d6', navy: '#1b2a4a', green: '#2e7d32', yellow: '#f5c518', orange: '#ef6c00', pink: '#e91e63', purple: '#7b1fa2', grey: '#8a8a8a', gray: '#8a8a8a', brown: '#6d4c41', beige: '#d8c8a8', gold: '#c9a227', silver: '#c0c0c0' };
const guess = (v: string) => COLOURS[v.trim().toLowerCase()] || '#cccccc';

function ExtrasApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [list, setList] = useState<Product[] | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState('');
  const [find, setFind] = useState('');
  const shown = useMemo(() => {
    const q = find.trim().toLowerCase();
    return q ? (list || []).filter((p) => p.name.toLowerCase().includes(q)) : list || [];
  }, [list, find]);
  const { sorted, sort, toggle } = useSort<Product>(shown, (p, key) => (key === 'fields' ? (p.fields || []).length : key === 'pictures' ? (p.variants || []).filter((v) => v.image_url).length : p.name));
  const load = useCallback(async () => {
    try { setList(await rpc<Product[]>('commerce', 'product_extras', {})); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Product extras</h1>
        <p className="muted">Swatches, a picture for each variant, and personalisation for products on your web shop.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Products didn’t load" message={error} onRetry={load} /></div>;
  if (!list) return <div className="stack"><ShopNav />{head}<div role="status" aria-label="Loading products"><SkeletonTable rows={5} columns={3} /></div></div>;
  if (!list.length) return <div className="stack"><ShopNav />{head}<EmptyState icon="item" title="No products on the shop yet" line="Put products online first." action={{ label: 'Products', href: '/dashboard/shop/products' }} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <section className="card stack">
        <label>Find a product<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Product name" /></label>
        {sorted.length === 0 ? <EmptyState compact icon="search" title="No product matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><SortTh sortKey="name" sort={sort} onSort={toggle}>Product</SortTh><th>Swatches</th><SortTh sortKey="pictures" sort={sort} onSort={toggle}>Variant pictures</SortTh><SortTh sortKey="fields" sort={sort} onSort={toggle}>Personalisation</SortTh><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{sorted.map((p) => (
              <tr key={p.id}>
                <td><strong>{p.name}</strong></td>
                <td>{p.options?.length ? (p.swatches ? Object.keys(p.swatches).join(', ') : <span className="muted">None</span>) : <span className="muted">No options</span>}</td>
                <td>{p.variants?.length ? `${count(p.variants.filter((v) => v.image_url).length)} of ${count(p.variants.length)}` : <span className="muted">-</span>}</td>
                <td>{p.fields?.length ? `${count(p.fields.length)} ${p.fields.length === 1 ? 'field' : 'fields'}` : <span className="muted">None</span>}</td>
                <td>{canEdit && <button type="button" aria-expanded={openId === p.id} onClick={() => setOpenId(openId === p.id ? '' : p.id)}>{openId === p.id ? 'Close' : 'Set up'}</button>}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
        )}
      </section>
      {openId && <Editor key={openId} product={list.find((p) => p.id === openId)!} onSaved={() => { setOpenId(''); load(); }} />}
      <p className="muted small" style={{ margin: 0 }}>Options and variants themselves (sizes, colours, prices) are set in <Link href="/dashboard/shop/products">Products</Link>.</p>
    </div>
  );
}

function Editor({ product, onSaved }: { product: Product; onSaved: () => void }) {
  const [sw, setSw] = useState<Record<string, Record<string, string>>>(product.swatches || {});
  const [fields, setFields] = useState<Field[]>(product.fields || []);
  const [vimg, setVimg] = useState<Record<string, string>>(Object.fromEntries((product.variants || []).map((v) => [v.id, v.image_url || ''])));
  const { busy, run } = useSubmit();
  const pictures = [product.photo, ...(product.images || [])].filter((x, n, all): x is string => !!x && all.indexOf(x) === n);

  const save = () => run(async () => {
    try {
      await rpc('commerce', 'product_extras_save', { p_item: product.id, p_data: { swatches: sw, fields: fields.map((f) => ({ ...f, choices: f.kind === 'choice' ? (f.choices || []).filter(Boolean) : undefined })), variant_images: vimg } });
      toast.success('Saved', { detail: `${product.name} updated on the shop.` });
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const setField = (i: number, patch: Partial<Field>) => setFields(fields.map((f, n) => (n === i ? { ...f, ...patch } : f)));

  return (
    <section className="card stack" aria-label={`Extras for ${product.name}`}>
      <h2 style={{ margin: 0 }}>{product.name}</h2>

      {(product.options || []).length > 0 && (
        <div className="stack">
          <h3 style={{ margin: 0 }}>Swatches</h3>
          <p className="muted small" style={{ margin: 0 }}>Show round colour buttons instead of a dropdown. Pick a colour, or paste a picture address for patterns and fabrics.</p>
          {(product.options || []).map((o) => {
            const onFor = !!sw[o.name];
            return (
              <div key={o.name} className="stack" style={{ gap: 8 }}>
                <label className={s.inlineCheck}><input type="checkbox" checked={onFor} onChange={(e) => {
                  const next = { ...sw };
                  if (e.target.checked) next[o.name] = Object.fromEntries(o.values.map((v) => [v, guess(v)])); else delete next[o.name];
                  setSw(next);
                }} /> Swatches for {o.name}</label>
                {onFor && (
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12 }}>
                    {o.values.map((v) => {
                      const val = sw[o.name]?.[v] || '';
                      const isColour = val.startsWith('#') || !val;
                      return (
                        <label key={v} className="small" style={{ display: 'grid', gap: 4, minWidth: 140 }}>{v}
                          <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                            <input type="color" aria-label={`${v} colour`} value={isColour && /^#[0-9a-f]{6}$/i.test(val) ? val : '#cccccc'} onChange={(e) => setSw({ ...sw, [o.name]: { ...sw[o.name], [v]: e.target.value } })} />
                            <input aria-label={`${v} picture address`} placeholder="or https://picture" value={isColour ? '' : val} onChange={(e) => setSw({ ...sw, [o.name]: { ...sw[o.name], [v]: e.target.value.trim() || guess(v) } })} style={{ minWidth: 0 }} />
                          </span>
                        </label>
                      );
                    })}
                  </div>
                )}
              </div>
            );
          })}
        </div>
      )}

      {(product.variants || []).length > 0 && (
        <div className="stack">
          <h3 style={{ margin: 0 }}>A picture for each variant</h3>
          <p className="muted small" style={{ margin: 0 }}>When a shopper picks this variant, its picture shows first. Pick one of the product’s photos or paste an address.</p>
          <div className="form-grid">
            {(product.variants || []).map((v) => (
              <label key={v.id}>{v.title}
                {pictures.length > 0 ? (
                  <select value={pictures.includes(vimg[v.id]) || !vimg[v.id] ? vimg[v.id] : '__other'} onChange={(e) => setVimg({ ...vimg, [v.id]: e.target.value === '__other' ? 'https://' : e.target.value })}>
                    <option value="">No picture of its own</option>
                    {pictures.map((src, n) => <option key={src} value={src}>Photo {n + 1}</option>)}
                    <option value="__other">Another address</option>
                  </select>
                ) : null}
                {(pictures.length === 0 || (vimg[v.id] && !pictures.includes(vimg[v.id]))) && (
                  <input value={vimg[v.id] || ''} placeholder="https://..." onChange={(e) => setVimg({ ...vimg, [v.id]: e.target.value.trim() })} />
                )}
                {vimg[v.id]?.startsWith('https://') && vimg[v.id].length > 10 && <img src={vimg[v.id]} alt="" style={{ width: 64, height: 64, objectFit: 'cover', borderRadius: 8 }} referrerPolicy="no-referrer" />}
              </label>
            ))}
          </div>
        </div>
      )}

      <div className="stack">
        <h3 style={{ margin: 0 }}>Personalisation</h3>
        <p className="muted small" style={{ margin: 0 }}>Fields the shopper fills in on the product page, like a name to print or a gift message. Text shows on the product photo as a preview. What they type is saved on the order.</p>
        {fields.map((f, i) => (
          <div key={i} className="form-grid" style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
            <label>Label<input maxLength={60} value={f.label} onChange={(e) => setField(i, { label: e.target.value })} placeholder="Name to print" /></label>
            <label>Type<select value={f.kind} onChange={(e) => setField(i, { kind: e.target.value as Field['kind'] })}>
              <option value="text">Text</option><option value="choice">Choice from a list</option><option value="colour">Colour</option>
            </select></label>
            {f.kind === 'text' && <label>Most characters<input type="number" inputMode="numeric" min="1" max="500" value={f.max ?? 20} onChange={(e) => setField(i, { max: Number(e.target.value) || 20 })} /></label>}
            {f.kind === 'choice' && <label style={{ gridColumn: '1 / -1' }}>Choices, with commas<input value={(f.choices || []).join(', ')} onChange={(e) => setField(i, { choices: e.target.value.split(',').map((x) => x.trim()) })} placeholder="Gold foil, Silver foil, Blind emboss" /></label>}
            <label className={s.inlineCheck}><input type="checkbox" checked={!!f.required} onChange={(e) => setField(i, { required: e.target.checked })} /> Must be filled in</label>
            {f.kind === 'text' && <label className={s.inlineCheck}><input type="checkbox" checked={f.preview !== false} onChange={(e) => setField(i, { preview: e.target.checked })} /> Show on the photo preview</label>}
            <div><button type="button" className="danger" aria-label={`Remove the field ${f.label || i + 1}`} onClick={() => setFields(fields.filter((_, n) => n !== i))}>Remove</button></div>
          </div>
        ))}
        {fields.length < 8 && <div><button type="button" onClick={() => setFields([...fields, { label: '', kind: 'text', max: 20, required: false, preview: true }])}>Add a field</button></div>}
      </div>

      <div><button type="button" className="primary" onClick={save} disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
    </section>
  );
}
