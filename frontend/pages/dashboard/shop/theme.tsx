import Link from 'next/link';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MediaPicker from '@/components/MediaPicker';
import SectionsEditor from '@/components/SectionsEditor';
import ShopSections, { ShopSection, blanksIn, defaultSections } from '@/components/ShopSections';
import ShopKitStart from '@/components/ShopKitStart';
import TradeStart from '@/components/TradeStart';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { BUTTON_MIN, FONTS, ShopTheme, TEXT_MIN, contrast, fixContrast, isHex, onColor, themeAttrs, themeProblems, themeStyle } from '@/lib/shopTheme';
import { LAYOUT_NAMES, LIBRARY, LibraryTheme } from '@/lib/shopThemes';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Theme: the look of the online shop. Controls on the left, a live preview of the real shop on the right.
// Saved to commerce.settings (migration 1503); the public shop reads it through commerce.shop_brand.

export default function ShopThemePage() {
  return <AppShell><ThemeApp /></AppShell>;
}

type Form = Required<Omit<ShopTheme, 'announcement' | 'logo_url' | 'preset'>> & { announcement: string; logo_url: string; preset: string; sections: ShopSection[] };

const toForm = (t: any): Form => ({
  preset: t.preset || 'clean',
  brand_color: t.brand_color || '#1f6feb',
  background: t.background || '#ffffff',
  text: t.text || '#16181d',
  font: t.font || 'system',
  corners: t.corners || 'soft',
  hero: t.hero || 'plain',
  density: t.density || 'roomy',
  cards: t.cards || 'framed',
  photo: t.photo || 'landscape',
  header: t.header || 'left',
  grid: t.grid || '4',
  card: t.card || 'under',
  pdp: t.pdp || 'split',
  type: t.type || 'grotesk',
  btn: t.btn || 'pill',
  announcement: t.announcement || '',
  logo_url: t.logo_url || '',
  sections: Array.isArray(t.sections) && t.sections.length ? t.sections : defaultSections(t.shop_name || 'Our shop', t.about)
});

const same = (a: Form, b: Form) => JSON.stringify(a) === JSON.stringify(b);

function ThemeApp() {
  const account = useAccount();
  const canEdit = !!account?.isManager;
  const [data, setData] = useState<any>(null);
  const [saved, setSaved] = useState<Form | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [products, setProducts] = useState<any[]>([]);
  const [currency, setCurrency] = useState<string | undefined>();
  const [device, setDevice] = useState<'desktop' | 'phone'>('desktop');
  const [browsing, setBrowsing] = useState(false);
  const [allProducts, setAllProducts] = useState<any[]>([]);
  // Undo and redo: snapshots of the whole theme; quick typing in one field counts as one step
  const [past, setPast] = useState<Form[]>([]);
  const [future, setFuture] = useState<Form[]>([]);
  const lastPush = useRef(0);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [theme, items, config] = await Promise.all([
        rpc('commerce', 'get_theme'), rpc('commerce', 'list_products').catch(() => []), rpc('commerce', 'get_settings').catch(() => null)
      ]);
      setData(theme);
      setSaved(toForm(theme));
      setForm(toForm(theme));
      const online = (items || []).filter((i: any) => !i.variant_of && i.online);
      setProducts((online.length ? online : (items || []).filter((i: any) => !i.variant_of)).slice(0, 8));
      setAllProducts((items || []).filter((i: any) => !i.variant_of));
      setPast([]);
      setFuture([]);
      setCurrency(config?.settings?.currency);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const dirty = !!form && !!saved && !same(form, saved);
  // Warn before leaving with unsaved changes
  useEffect(() => {
    if (!dirty) return undefined;
    const warn = (e: BeforeUnloadEvent) => { e.preventDefault(); e.returnValue = ''; };
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [dirty]);

  // Every change goes through here so it can be undone
  const change = (next: (f: Form) => Form, coalesce = false) => setForm((f) => {
    const now = Date.now();
    if (!coalesce || now - lastPush.current > 800) setPast((p) => [...p.slice(-49), f]);
    lastPush.current = now;
    setFuture([]);
    return next(f);
  });
  const undo = () => {
    if (!past.length || !form) return;
    setFuture((x) => [form, ...x].slice(0, 50));
    setForm(past[past.length - 1]);
    setPast((p) => p.slice(0, -1));
  };
  const redo = () => {
    if (!future.length || !form) return;
    setPast((p) => [...p, form].slice(-50));
    setForm(future[0]);
    setFuture((x) => x.slice(1));
  };
  // Ctrl/Cmd+Z and Ctrl/Cmd+Shift+Z (or Ctrl+Y), except while typing in a field
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.isContentEditable)) return;
      if (!(e.ctrlKey || e.metaKey)) return;
      const k = e.key.toLowerCase();
      if (k === 'z' && !e.shiftKey) { e.preventDefault(); undo(); }
      else if ((k === 'z' && e.shiftKey) || k === 'y') { e.preventDefault(); redo(); }
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  });
  const set = <K extends keyof Form>(key: K, value: Form[K]) => change((f) => ({ ...f, [key]: value, preset: key === 'announcement' || key === 'logo_url' || key === 'sections' ? f.preset : 'custom' }), typeof value === 'string');
  const usePreset = (key: string) => {
    const p = LIBRARY.find((x) => x.key === key);
    if (p) change((f) => ({ ...f, ...(p.theme as any), preset: key }));
  };
  const current = LIBRARY.find((x) => x.key === form?.preset);
  const quick = useMemo(() => {
    const picks = ['luxury-quiet-champagne', 'grocery-quick-fresh-green', 'bold-block-berry-block', 'drop-dark-acid-night', 'menu-rows-basket-orange', 'tech-showcase-cobalt-tech'];
    const list = LIBRARY.filter((x) => picks.includes(x.key));
    return current && !picks.includes(current.key) ? [current, ...list.slice(0, 5)] : list;
  }, [current]);

  // Accessibility gate: a theme that fails WCAG 2.2 AA contrast can't go live
  const fixColours = () => change((f) => {
    const text = fixContrast(f.text, f.background, TEXT_MIN);
    const brand = fixContrast(f.brand_color, f.background, BUTTON_MIN);
    return { ...f, text, brand_color: brand, preset: text !== f.text || brand !== f.brand_color ? 'custom' : f.preset };
  });

  const save = () => run(async () => {
    setProblem('');
    if (form && themeProblems(form).length) { setProblem('Fix the colour contrast before saving. Use Fix it for me to adjust the colours.'); return; }
    try {
      const result = await rpc('commerce', 'save_theme', { p_data: form });
      setData(result);
      setSaved(toForm(result));
      setForm(toForm(result));
      setPast([]);
      setFuture([]);
      toast.success('Theme saved', { detail: 'Your online shop shows it now' });
    } catch (err: any) {
      setProblem(err.message);
    }
  });

  const shopPath = data?.slug ? `/shop/${data.slug}` : '';
  const head = (
    <div className="page-head">
      <div>
        <h1>Theme</h1>
        <p className="muted">How your online shop looks. Changes show in the preview straight away and go live when you save.</p>
      </div>
      {shopPath && <a className="button" href={shopPath} target="_blank" rel="noreferrer">View live shop <Icon name="external" size={14} /></a>}
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The theme didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={8} columns={2} /></div>;
  if (!data.saved) {
    return (
      <div className="stack"><ShopNav />{head}
        <div className="card"><EmptyState icon="shop" title="Set up your online shop first" line="Choose a shop name and web address, then come back to style it." action={{ label: 'Shop settings', href: '/dashboard/shop/settings' }} /></div>
      </div>
    );
  }

  const textRatio = contrast(form.text, form.background);
  const buttonRatio = contrast(form.brand_color, form.background);
  const valid = isHex(form.brand_color) && isHex(form.background) && isHex(form.text);
  const failures = valid ? themeProblems(form) : [];

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <div className={s.themeLayout}>
        <fieldset className={s.themeControls} disabled={!canEdit} style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }}>
          {!canEdit && <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change the theme. You can look around the preview.</p>}

          <section className="card" aria-labelledby="th-style">
            <h2 id="th-style" className={s.title}>Theme <span className="muted small">{current ? current.name : 'Your own mix'}</span></h2>
            <div style={{ marginBottom: 12 }}>
              <ShopKitStart shopName={data.shop_name} sections={form.sections} disabled={!canEdit}
                onUse={(key, next) => { const p = LIBRARY.find((x) => x.key === key); change((f) => ({ ...f, ...((p?.theme || {}) as any), preset: p ? key : f.preset, sections: next })); }} />
            </div>
            <div className={s.libGrid} style={{ gridTemplateColumns: 'repeat(3, minmax(0, 1fr))', gap: 8 }}>
              {quick.map((t) => <ThemeCard key={t.key} item={t} chosen={form.preset === t.key} compact onPick={() => usePreset(t.key)} />)}
            </div>
            <button type="button" className="always" style={{ marginTop: 10, width: '100%' }} onClick={() => setBrowsing(true)}>Browse all {LIBRARY.length} themes</button>
          </section>

          <section className="card" aria-labelledby="th-layout">
            <h2 id="th-layout" className={s.title}>Layout</h2>
            <div className={s.fieldStack}>
              <LayoutPick label="Welcome" value={form.hero} onChange={(v) => set('hero', v)}
                options={[{ value: 'plain', label: 'Plain' }, { value: 'banner', label: 'Banner' }, { value: 'bold', label: 'Bold' }, { value: 'center', label: 'Centred' }]} />
              <LayoutPick label="Header" value={form.header} onChange={(v) => set('header', v)}
                options={[{ value: 'left', label: 'Logo left' }, { value: 'centre', label: 'Centred' }, { value: 'minimal', label: 'Minimal' }, { value: 'drawer', label: 'Menu' }]} />
              <LayoutPick label="Products per row" value={form.grid} onChange={(v) => set('grid', v)}
                options={[{ value: '2', label: '2' }, { value: '3', label: '3' }, { value: '4', label: '4' }, { value: '5', label: '5' }]} />
              <LayoutPick label="Product cards" value={form.card} onChange={(v) => set('card', v)}
                options={[{ value: 'under', label: 'Name under' }, { value: 'overlay', label: 'On the photo' }, { value: 'list', label: 'List rows' }]} />
              <LayoutPick label="Spacing" value={form.density} onChange={(v) => set('density', v)}
                options={[{ value: 'compact', label: 'Tight' }, { value: 'roomy', label: 'Roomy' }, { value: 'spacious', label: 'Airy' }]} />
              <LayoutPick label="Cards" value={form.cards} onChange={(v) => set('cards', v)}
                options={[{ value: 'framed', label: 'Framed' }, { value: 'flat', label: 'Flat' }, { value: 'elevated', label: 'Lifted' }]} />
              <LayoutPick label="Photos" value={form.photo} onChange={(v) => set('photo', v)}
                options={[{ value: 'square', label: 'Square' }, { value: 'landscape', label: 'Wide' }, { value: 'portrait', label: 'Tall' }]} />
              <LayoutPick label="Product page" value={form.pdp} onChange={(v) => set('pdp', v)}
                options={[{ value: 'split', label: 'Side by side' }, { value: 'stacked', label: 'Photo on top' }, { value: 'wide', label: 'Big gallery' }]} />
              <LayoutPick label="Headings" value={form.type} onChange={(v) => set('type', v)}
                options={[{ value: 'grotesk', label: 'Clean' }, { value: 'editorial', label: 'Editorial' }, { value: 'soft', label: 'Friendly' }, { value: 'technical', label: 'Technical' }]} />
              <LayoutPick label="Buttons" value={form.btn} onChange={(v) => set('btn', v)}
                options={[{ value: 'pill', label: 'Pill' }, { value: 'soft', label: 'Soft' }, { value: 'square', label: 'Square' }]} />
            </div>
          </section>

          <section className="card" aria-labelledby="th-sections">
            <h2 id="th-sections" className={s.title}>Home page sections <span className="muted small">{form.sections.length}/15 · drag to reorder</span></h2>
            <div style={{ marginBottom: 10 }}>
              <TradeStart shopName={data.shop_name} sections={form.sections} disabled={!canEdit}
                onUse={(next, trade) => { change((f) => ({ ...f, sections: next })); toast.success(`${trade} page added`, { detail: 'Check the words, fill any blanks, then save' }); }} />
            </div>
            <SectionsEditor sections={form.sections} products={allProducts} shopName={data.shop_name} tenantId={data.tenant_id || account?.tenantId}
              onChange={(next) => change((f) => ({ ...f, sections: next }), true)} />
          </section>

          <section className="card" aria-labelledby="th-brand">
            <h2 id="th-brand" className={s.title}>Brand</h2>
            <div className={s.fieldStack}>
              <div>
                <span className="small" style={{ display: 'flex', alignItems: 'center', gap: 8, marginBottom: 6, fontWeight: 500 }}>
                  Logo {!form.logo_url && <span className={s.logoThumb} style={{ width: 24, height: 24, fontSize: 12, background: form.brand_color, color: onColor(form.brand_color) }}>{(data.shop_name || 'S').trim().charAt(0).toUpperCase()}</span>}
                  <span className="muted" style={{ fontWeight: 400 }}>{form.logo_url ? 'A square image works best' : 'None yet, so your first letter shows'}</span>
                </span>
              <MediaPicker tenantId={data.tenant_id || account?.tenantId} value={form.logo_url ? [form.logo_url] : []} max={1} folder="brand" onChange={(urls) => set('logo_url', urls[0] || '')} />
              </div>
              <ColorInput label="Brand colour" hint="Buttons, links and the announcement bar" value={form.brand_color} onChange={(v) => set('brand_color', v)} />
            </div>
          </section>

          <section className="card" aria-labelledby="th-colors">
            <h2 id="th-colors" className={s.title}>Colours</h2>
            <div className={s.fieldStack}>
              <ColorInput label="Background" value={form.background} onChange={(v) => set('background', v)} />
              <ColorInput label="Text" value={form.text} onChange={(v) => set('text', v)} />
              <Contrast label="Text on background" ratio={textRatio} need={TEXT_MIN} />
              <Contrast label="Buttons on background" ratio={buttonRatio} need={BUTTON_MIN} />
              {failures.length > 0 && <ContrastGate failures={failures} onFix={fixColours} />}
            </div>
          </section>

          <section className="card" aria-labelledby="th-type">
            <h2 id="th-type" className={s.title}>Font and shape</h2>
            <div className={s.fieldStack}>
              <div className={s.fontChoices} role="radiogroup" aria-labelledby="th-type">
                {(Object.keys(FONTS) as ShopTheme['font'][]).map((k) => (
                  <label key={k} className={s.choiceCard}>
                    <input type="radio" name="font" value={k} checked={form.font === k} onChange={() => set('font', k)} />
                    <b style={{ fontFamily: FONTS[k].stack }}>Aa</b>
                    <small>{FONTS[k].label}</small>
                  </label>
                ))}
              </div>
              <div>
                <span className="small" style={{ display: 'block', marginBottom: 6, fontWeight: 500 }}>Corners</span>
                <Segmented label="Corners" value={form.corners} onChange={(v) => set('corners', v)}
                  options={[{ value: 'square', label: 'Square' }, { value: 'soft', label: 'Soft' }, { value: 'round', label: 'Round' }]} />
              </div>
            </div>
          </section>

          <section className="card" aria-labelledby="th-note">
            <h2 id="th-note" className={s.title}>Announcement bar <span className="muted small">{form.announcement.length}/120</span></h2>
            <input maxLength={120} placeholder="e.g. Free delivery on orders over $100" value={form.announcement} onChange={(e) => set('announcement', e.target.value)} aria-labelledby="th-note" />
            <span className="muted small">A thin strip across the top of every shop page. Leave empty to hide it.</span>
          </section>

          <ErrorNotice message={problem} />
        </fieldset>

        <div className={s.previewPane}>
          <div className={s.previewBar}>
            <span className="small muted">Preview {products.length ? `with your ${products.some((p) => p.online) ? 'online ' : ''}products` : ''}</span>
            <span className={s.undoBar}>
              <button type="button" className="small" onClick={undo} disabled={!past.length || !canEdit} title="Undo (Ctrl+Z)">↶ Undo</button>
              <button type="button" className="small" onClick={redo} disabled={!future.length || !canEdit} title="Redo (Ctrl+Shift+Z)">↷ Redo</button>
            </span>
            <Segmented label="Preview size" size="sm" value={device} onChange={setDevice}
              options={[{ value: 'desktop', label: 'Desktop' }, { value: 'phone', label: 'Phone' }]} />
          </div>
          <div className={s.frame} style={{ maxWidth: device === 'phone' ? 390 : '100%' }}>
            <div className={s.frameChrome} aria-hidden="true"><i /><i /><i /><span>{data?.slug ? `get-ly.com/store/${data.slug}` : ''}</span></div>
            <div className={s.frameBody}>
              <Preview form={valid ? form : saved} shopName={data.shop_name} about={data.about} products={products} currency={currency} phone={device === 'phone'} />
            </div>
          </div>
        </div>
      </div>

      {browsing && <ThemeLibrary chosen={form.preset} onPick={(key) => { usePreset(key); setBrowsing(false); toast.success('Theme applied to the preview', { detail: 'Save to make it live' }); }} onClose={() => setBrowsing(false)} />}
      {canEdit && dirty && (
        <div className={s.saveBar} role="region" aria-label="Unsaved changes">
          <span>{failures.length ? 'Colours fail the contrast check, so the theme can’t be saved yet' : 'Unsaved changes'}</span>
          <div>
            {failures.length > 0 && <button type="button" onClick={fixColours} disabled={busy}>Fix it for me</button>}
            <button type="button" onClick={undo} disabled={busy || !past.length}>Undo</button>
            <button type="button" onClick={() => { change(() => saved); setProblem(''); }} disabled={busy}>Discard</button>
            <button type="button" className="primary" onClick={save} disabled={busy || !valid || failures.length > 0 || blanksIn(form.sections).length > 0}
              title={failures.length ? 'Fix the colour contrast first' : blanksIn(form.sections).length ? 'Fill in the blanks in square brackets first' : undefined}>
              {busy ? 'Saving…' : blanksIn(form.sections).length ? `Fill ${blanksIn(form.sections).length} blanks to save` : 'Save theme'}</button>
          </div>
        </div>
      )}
    </div>
  );
}

function ColorInput({ label, hint, value, onChange }: { label: string; hint?: string; value: string; onChange: (v: string) => void }) {
  return (
    <label>{label}
      <span className={s.colorField}>
        <input type="color" value={isHex(value) ? value : '#000000'} onChange={(e) => onChange(e.target.value)} aria-label={`Pick ${label.toLowerCase()}`} />
        <input maxLength={7} value={value} onChange={(e) => onChange(e.target.value.trim())} aria-invalid={!isHex(value)} spellCheck={false} />
      </span>
      {!isHex(value) ? <span className="small" style={{ color: 'var(--danger)' }}>Use a colour like #1f6feb</span> : hint && <span className="muted small">{hint}</span>}
    </label>
  );
}

// WCAG contrast check: 4.5:1 for body text, 3:1 for large text and buttons
function Contrast({ label, ratio, need }: { label: string; ratio: number; need: number }) {
  const ok = ratio >= need;
  return (
    <div className={`${s.contrast} ${ok ? '' : s.contrastBad}`} role="status">
      <span>{label}</span>
      <span><b className={s.num}>{ratio.toFixed(1)}:1</b> · {ok ? 'Easy to read' : `Hard to read, aim for ${need}:1`}</span>
    </div>
  );
}

// Shown when the colours fail: what is wrong and a one-click fix that nudges the text and brand colours
function ContrastGate({ failures, onFix }: { failures: string[]; onFix: () => void }) {
  return (
    <div className={`${s.contrast} ${s.contrastBad}`} role="alert" style={{ flexDirection: 'column', alignItems: 'stretch', gap: 6 }}>
      <b>These colours can’t go live yet</b>
      {failures.map((f) => <span key={f}>{f}</span>)}
      <span>Shops must meet the web accessibility standard (WCAG 2.2 AA) so shoppers with low vision can read and buy.</span>
      <button type="button" className="primary small" style={{ alignSelf: 'flex-start' }} onClick={onFix}>Fix it for me</button>
    </div>
  );
}

function Preview({ form, shopName, products, currency, phone }: { form: Form; shopName: string; about?: string; products: any[]; currency?: string; phone: boolean }) {
  const style = useMemo(() => ({ ...themeStyle(form, form.brand_color), minHeight: 0 }), [form]);
  const letter = (shopName || 'S').trim().charAt(0).toUpperCase();
  const list = products.length ? products : [{ item_id: 'a', name: 'Your product' }, { item_id: 'b', name: 'Another product' }, { item_id: 'c', name: 'One more' }];
  return (
    <div className={s.store} style={style} {...themeAttrs(form)} aria-label="Shop preview">
      {form.announcement.trim() && <div className={s.announce}>{form.announcement}</div>}
      <header className={s.storeHead} style={{ position: 'static' }}>
        <div className={s.storeHeadIn}>
          <span className={s.storeName}>
            {form.logo_url && /^https:\/\//.test(form.logo_url)
              ? <img src={form.logo_url} alt="" className={s.logo} style={{ objectFit: 'cover', padding: 0 }} />
              : <span className={s.logo}>{letter}</span>}
            <span>{shopName}</span>
          </span>
          <button type="button" tabIndex={-1} className="primary">Cart (2)</button>
        </div>
      </header>
      <main className={s.storeMain}>
        <ShopSections sections={form.sections} money={(n) => amount(n, currency)} onShop={() => undefined}
          products={list.map((p: any) => ({ id: p.item_id, name: p.name, price: Number(p.price) > 0 ? Number(p.price) : 24, photo: p.photo_url || null, href: '#', available: 1 }))}
          collections={[]}
          productsBlock={
        <div className={s.products} style={phone ? { gridTemplateColumns: 'repeat(2, minmax(0, 1fr))', gap: 10 } : undefined}>
          {list.map((p) => (
            <article key={p.item_id} className={s.product}>
              <div className={s.photo}>{p.photo_url ? <img src={p.photo_url} alt="" /> : <Icon name="item" size={28} />}</div>
              <div className={s.productBody}>
                <h2>{p.name}</h2>
                <div className={s.productFoot}>
                  <strong>{Number(p.price) > 0 ? amount(p.price, currency) : amount(24, currency)}</strong>
                  {!phone && <button type="button" tabIndex={-1} className="primary small">Add</button>}
                </div>
              </div>
            </article>
          ))}
        </div>} />
      </main>
    </div>
  );
}

function LayoutPick<T extends string>({ label, value, onChange, options }: { label: string; value: T; onChange: (v: T) => void; options: { value: T; label: string }[] }) {
  return (
    <div>
      <span className="small" style={{ display: 'block', marginBottom: 6, fontWeight: 500 }}>{label}</span>
      <Segmented label={label} value={value} onChange={onChange} options={options} />
    </div>
  );
}

// A small drawing of the theme: its colours, welcome style, grid and photo shape
function Mini({ t }: { t: ShopTheme }) {
  const cols = t.card === 'list' ? 1 : Math.min(Number(t.grid) || (t.density === 'compact' ? 4 : t.density === 'spacious' ? 2 : 3), 4);
  const h = t.photo === 'portrait' ? 30 : t.photo === 'square' ? 24 : 18;
  const r = t.corners === 'round' ? 8 : t.corners === 'square' ? 1 : 4;
  const soft = `color-mix(in srgb, ${t.brand_color} 16%, ${t.background})`;
  const card = `color-mix(in srgb, ${t.text} 10%, ${t.background})`;
  return (
    <span className={s.mini} style={{ background: t.background }} aria-hidden="true">
      <i className={s.miniHead} style={{ background: t.text, opacity: 0.85, width: t.header === 'minimal' ? '30%' : undefined, marginLeft: t.header === 'centre' || t.header === 'minimal' ? 'auto' : undefined, marginRight: t.header === 'centre' || t.header === 'minimal' ? 'auto' : undefined }} />
      <i className={s.miniHero} style={{ background: t.hero === 'bold' ? t.brand_color : t.hero === 'banner' ? soft : 'transparent', borderRadius: r, border: t.hero === 'plain' || t.hero === 'center' ? `1px dashed ${card}` : 0 }} />
      <span className={s.miniGrid} style={{ gridTemplateColumns: `repeat(${cols}, 1fr)` }}>
        {Array.from({ length: t.card === 'list' ? 2 : cols }, (_, n) => <i key={n} style={{ height: t.card === 'list' ? 10 : h, background: t.card === 'overlay' ? `linear-gradient(to top, ${t.text}, ${card})` : card, borderRadius: t.btn === 'square' ? 1 : r, boxShadow: t.cards === 'elevated' ? '0 2px 4px rgba(0,0,0,.15)' : undefined, outline: t.cards === 'framed' ? `1px solid ${card}` : undefined }} />)}
      </span>
      <i style={{ height: 8, width: 34, borderRadius: t.btn === 'pill' ? 99 : t.btn === 'square' ? 0 : r, background: t.brand_color }} />
    </span>
  );
}

function ThemeCard({ item, chosen, onPick, compact }: { item: LibraryTheme; chosen: boolean; onPick: () => void; compact?: boolean }) {
  return (
    <button type="button" className={s.libCard} aria-pressed={chosen} onClick={onPick} title={item.line}>
      <Mini t={item.theme} />
      <span>
        <strong style={{ fontFamily: FONTS[item.theme.font].stack }}>{item.name}</strong>
        {!compact && <small>{item.line}</small>}
      </span>
    </button>
  );
}

function ThemeLibrary({ chosen, onPick, onClose }: { chosen: string; onPick: (key: string) => void; onClose: () => void }) {
  const [layout, setLayout] = useState('');
  const [tone, setTone] = useState<'' | 'light' | 'dark'>('');
  const layouts = useMemo(() => Array.from(new Set(LIBRARY.map((x) => x.layout))), []);
  const [find, setFind] = useState('');
  const dark = (t: ShopTheme) => contrast(t.background, '#000000') < contrast(t.background, '#ffffff');
  const list = LIBRARY.filter((x) => (!layout || x.layout === layout) && (!tone || (tone === 'dark') === dark(x.theme))
    && (!find.trim() || `${x.name} ${x.line} ${FONTS[x.theme.font].label}`.toLowerCase().includes(find.trim().toLowerCase())));
  return (
    <Drawer open onClose={onClose} width={920} title="Theme library" subtitle={`${LIBRARY.length} themes. Pick one to try it in the preview, then save.`}>
      <div className={s.libFilters}>
        <select value={layout} onChange={(e) => setLayout(e.target.value)} aria-label="Store layout">
          <option value="">All 20 store layouts</option>
          {layouts.map((k) => { const first = LIBRARY.find((x) => x.layout === k)!; return <option key={k} value={k}>{LAYOUT_NAMES[k]}: {first.line.replace(/\.$/, '').toLowerCase()}</option>; })}
        </select>
        <Segmented label="Tone" value={tone} onChange={setTone} options={[{ value: '', label: 'Any' }, { value: 'light', label: 'Light' }, { value: 'dark', label: 'Dark' }]} />
        <input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Find a theme, e.g. serif, bold, calm" aria-label="Find a theme" />
      </div>
      <p className="muted small" role="status" style={{ margin: '0 0 10px' }}>{list.length} {list.length === 1 ? 'theme' : 'themes'}. Each one styles every page: home, shop, product, bag, checkout, confirmation, tracking and returns.</p>
      {list.length === 0 ? <EmptyState compact icon="search" title="No themes match" action={{ label: 'Clear filters', onClick: () => { setLayout(''); setTone(''); setFind(''); } }} /> : (
        <div className={s.libGrid}>{list.map((t) => <ThemeCard key={t.key} item={t} chosen={chosen === t.key} onPick={() => onPick(t.key)} />)}</div>
      )}
    </Drawer>
  );
}
