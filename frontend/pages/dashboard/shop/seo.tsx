import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav from '@/components/ShopNav';
import Stat from '@/components/ui/Stat';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { SortTh, useSort } from '@/components/AccountingKit';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';
import { count } from '@/lib/format';
import { publicShopUrl as shopUrl } from '@/lib/shopUrl';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shop > SEO (1550): how each product looks in Google, with a score; the keywords you want to rank for and
// where you rank (logged from Google Search Console or a search); keyword ideas from your own products and
// what shoppers type; and language/country links (hreflang) for shops with more than one site.

export default function ShopSeo() {
  return <AppShell><SeoApp /></AppShell>;
}

type P = { id: string; name: string; key: string; seo_title: string | null; seo_description: string | null; description: string | null; photo: string | null; alts: boolean };
type K = { id: string; keyword: string; target_url: string | null; positions: { on: string; position: number | null }[]; on_page: number };
type Data = { shop: { name: string | null; slug: string | null; about: string | null }; hreflang: { lang: string; url: string }[]; products: P[]; keywords: K[]; ideas: { keyword: string; source: string }[] };
const TABS = [['products', 'Google preview'], ['keywords', 'Keywords'], ['ideas', 'Keyword ideas'], ['countries', 'Countries and languages']] as const;

// Rules a search page title and description should follow
function grade(title: string, desc: string) {
  const notes: string[] = [];
  if (!title) notes.push('No search title: Google uses the product name');
  else if (title.length < 30) notes.push('Title is short; 30 to 60 characters works best');
  else if (title.length > 60) notes.push('Title is long; Google cuts it after about 60 characters');
  if (!desc) notes.push('No description: Google picks text from the page');
  else if (desc.length < 70) notes.push('Description is short; aim for 70 to 160 characters');
  else if (desc.length > 160) notes.push('Description is long; Google cuts it after about 160 characters');
  const score = 100 - notes.length * 25;
  return { score: Math.max(0, score), notes };
}

function SeoApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [tab, setTab] = useState<typeof TABS[number][0]>('products');
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Data>('commerce', 'seo_overview', {})); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>SEO</h1>
        <p className="muted">Help shoppers find your products on Google.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="SEO didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<div role="status" aria-label="Loading SEO"><SkeletonTable rows={5} columns={3} /></div></div>;

  const graded = data.products.map((p) => grade(p.seo_title || '', p.seo_description || ''));
  const avg = graded.length ? Math.round(graded.reduce((s, g) => s + g.score, 0) / graded.length) : 0;
  const tracked = data.keywords.filter((k) => k.positions.length);
  const top10 = tracked.filter((k) => { const last = k.positions[k.positions.length - 1]; return last?.position && last.position <= 10; }).length;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <div className="stats">
        <Stat label="Search score" value={graded.length ? `${avg}/100` : '-'} tone={avg >= 75 ? 'good' : avg ? 'warn' : undefined} note="Average over your online products" />
        <Stat label="Need work" value={count(graded.filter((g) => g.score < 75).length)} note="Products with a missing or badly sized title or description" />
        <Stat label="Keywords tracked" value={count(data.keywords.length)} />
        <Stat label="On Google’s first page" value={tracked.length ? count(top10) : '-'} note="Keywords last seen at 1 to 10" />
      </div>
      <div className="tabs" role="tablist" aria-label="SEO">
        {TABS.map(([key, label]) => <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
      </div>
      {tab === 'products' && <Products data={data} canEdit={canEdit} onSaved={load} />}
      {tab === 'keywords' && <Keywords data={data} canEdit={canEdit} onSaved={load} />}
      {tab === 'ideas' && <Ideas data={data} canEdit={canEdit} onSaved={load} />}
      {tab === 'countries' && <Countries data={data} canEdit={canEdit} onSaved={load} />}
    </div>
  );
}

function Preview({ url, title, desc }: { url: string; title: string; desc: string }) {
  return (
    <div style={{ fontFamily: 'Arial, sans-serif', maxWidth: 600, padding: 12, border: '1px solid var(--border)', borderRadius: 10, background: 'var(--surface)' }} aria-label="Google preview">
      <div style={{ fontSize: 12, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{url}</div>
      <div style={{ fontSize: 19, color: 'var(--accent)', lineHeight: 1.3, margin: '2px 0' }}>{title.length > 60 ? `${title.slice(0, 58)}…` : title}</div>
      <div style={{ fontSize: 13.5, color: 'var(--text)', lineHeight: 1.5 }}>{desc.length > 160 ? `${desc.slice(0, 157)}…` : desc || 'Google will pick text from the page.'}</div>
    </div>
  );
}

function Products({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const [openId, setOpenId] = useState('');
  const [form, setForm] = useState({ title: '', desc: '' });
  const [only, setOnly] = useState(true);
  const [find, setFind] = useState('');
  const { busy, run } = useSubmit();
  const base = data.shop.slug ? shopUrl(data.shop.slug) : '';
  const term = find.trim().toLowerCase();
  const list = data.products
    .filter((p) => !only || grade(p.seo_title || '', p.seo_description || '').score < 75)
    .filter((p) => !term || [p.name, p.seo_title, p.seo_description].some((v) => String(v || '').toLowerCase().includes(term)));
  if (!data.products.length) return <EmptyState icon="item" title="No products on the shop yet" line="Put products online in Shop > Products first." action={{ label: 'Products', href: '/dashboard/shop/products' }} />;
  const save = (e: FormEvent, p: P) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'seo_product_save', { p_item: p.id, p_title: form.title, p_description: form.desc }); toast.success('Saved', { detail: `${p.name} updated for Google.` }); setOpenId(''); onSaved(); }
      catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  return (
    <section className="card stack">
      <div className="form-grid">
        <label>Find a product<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Name, search title or description" /></label>
        <label className="small" style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={only} onChange={(e) => setOnly(e.target.checked)} /> Only show products that need work</label>
      </div>
      {list.length === 0 && (term
        ? <EmptyState compact icon="search" title="No product matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} />
        : <EmptyState compact tone="done" icon="search" title="Every product is ready for Google" line="Each one has a well-sized title and description." />)}
      {list.map((p) => {
        const g = grade(p.seo_title || '', p.seo_description || '');
        const editing = openId === p.id;
        const title = editing ? form.title : p.seo_title || '';
        const desc = editing ? form.desc : p.seo_description || '';
        return (
          <article key={p.id} className="stack" style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
              <strong>{p.name}</strong>
              <span className={`badge ${g.score >= 75 ? 'paid' : g.score >= 50 ? 'due' : 'overdue'}`}>{g.score}/100</span>
            </div>
            <Preview url={`${base}/p/${p.key}`} title={title || `${p.name} | ${data.shop.name || 'Shop'}`} desc={desc || (p.description || '').slice(0, 160)} />
            {g.notes.length > 0 && <ul className="muted small" style={{ margin: 0, paddingLeft: 18 }}>{g.notes.map((n) => <li key={n}>{n}</li>)}</ul>}
            {editing ? (
              <form onSubmit={(e) => save(e, p)} className="form-grid">
                <label style={{ gridColumn: '1 / -1' }}>Search title <span className="muted small" aria-live="polite">{form.title.length}/60</span><input maxLength={70} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Search description <span className="muted small" aria-live="polite">{form.desc.length}/160</span><textarea rows={3} maxLength={320} value={form.desc} onChange={(e) => setForm({ ...form, desc: e.target.value })} /></label>
                <div className="form-actions">
                  <button type="submit" className="primary" disabled={busy}>Save</button>
                  <button type="button" onClick={() => setOpenId('')}>Cancel</button>
                  {!form.desc && p.description && <button type="button" onClick={() => setForm({ ...form, desc: p.description!.replace(/\s+/g, ' ').slice(0, 157) })}>Use product description</button>}
                </div>
              </form>
            ) : canEdit && <div><button type="button" onClick={() => { setOpenId(p.id); setForm({ title: p.seo_title || `${p.name} | ${data.shop.name || ''}`.slice(0, 60), desc: p.seo_description || '' }); }}>Edit for Google</button></div>}
          </article>
        );
      })}
    </section>
  );
}

function Spark({ points }: { points: { on: string; position: number | null }[] }) {
  const pts = points.filter((p) => p.position).slice(-12);
  if (pts.length < 2) return null;
  const max = Math.max(...pts.map((p) => p.position!), 10);
  const path = pts.map((p, i) => `${(i / (pts.length - 1)) * 100},${((p.position! - 1) / (max - 1 || 1)) * 30}`).join(' ');
  return <svg width="100" height="32" viewBox="-2 -2 104 34" aria-hidden="true"><polyline points={path} fill="none" stroke="currentColor" strokeWidth="2" /></svg>;
}

function Keywords({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const [form, setForm] = useState({ keyword: '', target_url: '' });
  const [log, setLog] = useState<Record<string, string>>({});
  const [find, setFind] = useState('');
  const { busy, run } = useSubmit();
  const lastPos = (k: K) => k.positions[k.positions.length - 1]?.position ?? null;
  const term = find.trim().toLowerCase();
  const found = data.keywords.filter((k) => !term || k.keyword.toLowerCase().includes(term) || String(k.target_url || '').toLowerCase().includes(term));
  const { sorted, sort, toggle } = useSort<K>(found, (k, key) => (key === 'position' ? lastPos(k) : key === 'on_page' ? k.on_page : k.keyword));
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'seo_keyword_save', { p_data: form }); toast.success('Keyword added'); setForm({ keyword: '', target_url: '' }); onSaved(); }
      catch (err: any) { toast.error('Not added', { detail: err.message }); }
    });
  };
  const logIt = (k: K) => run(async () => {
    const v = (log[k.id] || '').trim();
    try { await rpc('commerce', 'seo_position_log', { p_id: k.id, p_position: v ? Number(v) : null, p_on: new Date().toISOString().slice(0, 10) }); toast.success('Logged', { detail: v ? `${k.keyword}: position ${v} today.` : `${k.keyword}: not found today.` }); setLog({ ...log, [k.id]: '' }); onSaved(); }
    catch (err: any) { toast.error('Not logged', { detail: err.message }); }
  });
  const remove = (k: K) => run(async () => {
    if (!(await confirmDialog(`Stop tracking “${k.keyword}”? Its history goes too.`))) return;
    try { await rpc('commerce', 'seo_keyword_delete', { p_id: k.id }); toast.success('Stopped tracking', { detail: k.keyword }); onSaved(); } catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });
  return (
    <section className="card stack">
      <p className="muted" style={{ margin: 0 }}>Log where you rank for each keyword, from Google Search Console (Performance, average position) or by searching in a private window. The trend shows how your SEO work is paying off.</p>
      {canEdit && (
        <form onSubmit={add} className="form-grid">
          <label>Keyword<input required maxLength={80} value={form.keyword} onChange={(e) => setForm({ ...form, keyword: e.target.value })} placeholder="handmade leather wallet" /></label>
          <label>Page it should bring people to (optional)<input value={form.target_url} onChange={(e) => setForm({ ...form, target_url: e.target.value })} placeholder="https://..." /></label>
          <div><button type="submit" className="primary" disabled={busy}>Track keyword</button></div>
        </form>
      )}
      {data.keywords.length > 0 && <label>Find a keyword<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Keyword or page" /></label>}
      {data.keywords.length === 0 ? <EmptyState compact icon="search" title="No keywords yet" line="Add the words shoppers would type to find you, or pick from Keyword ideas." /> : sorted.length === 0 ? (
        <EmptyState compact icon="search" title="No keyword matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><SortTh sortKey="keyword" sort={sort} onSort={toggle}>Keyword</SortTh><SortTh sortKey="position" sort={sort} onSort={toggle}>Last position</SortTh><th>Trend</th><SortTh sortKey="on_page" sort={sort} onSort={toggle}>On your products</SortTh><th>Log today</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {sorted.map((k) => {
                const last = k.positions[k.positions.length - 1];
                const prev = k.positions[k.positions.length - 2];
                const move = last?.position && prev?.position ? prev.position - last.position : 0;
                return (
                  <tr key={k.id}>
                    <td><strong>{k.keyword}</strong>{k.target_url && <div className="muted small">{k.target_url}</div>}</td>
                    <td>{last ? (last.position ? `#${last.position}` : 'Not found') : '-'}{move !== 0 && <span className="muted small"> ({move > 0 ? `up ${move}` : `down ${-move}`})</span>}{last && <div className="muted small">{formatDate(last.on)}</div>}</td>
                    <td><Spark points={k.positions} /></td>
                    <td>{k.on_page > 0 ? `${count(k.on_page)} ${k.on_page === 1 ? 'product' : 'products'}` : <span className="muted">Not used yet</span>}</td>
                    <td><span className="row-actions" style={{ justifyContent: 'flex-start' }}><input aria-label={`Position for ${k.keyword}`} type="number" inputMode="numeric" min="1" max="500" style={{ width: 80 }} placeholder="#" value={log[k.id] || ''} onChange={(e) => setLog({ ...log, [k.id]: e.target.value })} /><button type="button" onClick={() => logIt(k)} disabled={busy}>Log</button></span></td>
                    <td>{canEdit && <button type="button" className="danger" aria-label={`Stop tracking ${k.keyword}`} onClick={() => remove(k)} disabled={busy}>Remove</button>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function Ideas({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const track = (k: string) => run(async () => {
    try { await rpc('commerce', 'seo_keyword_save', { p_data: { keyword: k } }); toast.success('Now tracking', { detail: k }); onSaved(); }
    catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });
  return (
    <section className="card stack">
      <p className="muted" style={{ margin: 0 }}>Ideas from what you sell and what shoppers type into your shop’s search box. Words shoppers use are often the words they type into Google too.</p>
      {data.ideas.length === 0 ? <EmptyState compact icon="search" title="No ideas yet" line="Ideas appear once you have products online and shoppers start searching your shop." /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Keyword</th><th>Why</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.ideas.map((i) => <tr key={i.keyword}><td>{i.keyword}</td><td className="muted">{i.source}</td><td>{canEdit && <button type="button" onClick={() => track(i.keyword)} disabled={busy}>Track</button>}</td></tr>)}</tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function Countries({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const [rows, setRows] = useState(data.hreflang.length ? data.hreflang : []);
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'shop_growth_save', { p_data: { seo: { hreflang: rows.filter((r) => r.lang && r.url) } } }); toast.success('Saved', { detail: 'Search engines will see the country links on your shop pages.' }); onSaved(); }
      catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  const example = useMemo(() => data.shop.slug ? shopUrl(data.shop.slug) : 'https://shop.example.com', [data.shop.slug]);
  return (
    <section className="card stack">
      <p className="muted" style={{ margin: 0 }}>Selling through more than one site, like one for the UAE and one for the UK? List each site and its language and country, so Google shows shoppers the right one. Include this shop too. To send visitors to their country’s site automatically, use <Link href="/dashboard/shop/geo">Geo rules</Link>.</p>
      <form onSubmit={save} className="stack">
        {rows.map((r, i) => (
          <div key={i} className="form-grid">
            <label>Language and country<input value={r.lang} onChange={(e) => setRows(rows.map((x, n) => (n === i ? { ...x, lang: e.target.value.trim() } : x)))} placeholder="en-AE" disabled={!canEdit} /></label>
            <label>Site address<input value={r.url} onChange={(e) => setRows(rows.map((x, n) => (n === i ? { ...x, url: e.target.value.trim() } : x)))} placeholder={example} disabled={!canEdit} /></label>
            {canEdit && <div style={{ alignSelf: 'end' }}><button type="button" onClick={() => setRows(rows.filter((_, n) => n !== i))}>Remove</button></div>}
          </div>
        ))}
        <p className="muted small" style={{ margin: 0 }}>Codes look like en (English anywhere), en-GB (English, UK), ar-AE (Arabic, UAE), or x-default (the site for everyone else).</p>
        {canEdit && (
          <div className="form-actions">
            <button type="button" onClick={() => setRows([...rows, { lang: rows.length ? '' : 'x-default', url: rows.length ? '' : example }])}>Add a site</button>
            <button type="submit" className="primary" disabled={busy}>Save</button>
          </div>
        )}
      </form>
    </section>
  );
}
