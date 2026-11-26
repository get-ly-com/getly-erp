import Link from 'next/link';
import { useMemo, useState } from 'react';
import Drawer from '@/components/Drawer';
import { ShopSection, newSectionId } from '@/components/ShopSections';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { KIT_GROUPS, SHOP_KITS, ShopKit } from '@/lib/shopKits';
import { LAYOUT_NAMES, LIBRARY } from '@/lib/shopThemes';
import s from '@/styles/shop.module.css';

// "Start from your industry": 100 ready-made shops for the top industries that sell goods online (lib/shopKits.ts).
// One click sets the theme that suits the industry and writes a full home page; the shop's own products stay.
// Collections can be added empty, ready to fill. Buying options (subscribe, pre-order) are suggested, not switched
// on: they belong to products, which the shop adds first.

const EVERY: Record<string, string> = { 'week:1': 'every week', 'week:2': 'every 2 weeks', 'week:4': 'every 4 weeks', 'month:1': 'every month', 'month:2': 'every 2 months', 'month:3': 'every 3 months' };

export function kitSections(kit: ShopKit, shopName: string, keep: ShopSection[]): ShopSection[] {
  const products = keep.find((x) => x.type === 'products') || ({ id: 'products', type: 'products', title: 'All products' } as ShopSection);
  // The shop's own hero photo and hand-picked best sellers carry over; the words come from the kit
  const photo = keep.find((x) => x.type === 'hero' && x.image_url)?.image_url;
  const picks = keep.find((x) => x.type === 'featured' && x.product_ids?.length)?.product_ids;
  return [
    { id: newSectionId(), type: 'hero', title: kit.hero.title, text: kit.hero.text, button: kit.hero.button, align: 'left', ...(photo ? { image_url: photo } : {}) },
    { id: newSectionId(), type: 'trust', items: kit.trust },
    { id: newSectionId(), type: 'collections', title: 'Shop by collection' },
    { id: newSectionId(), type: 'featured', title: 'Best sellers', ...(picks ? { product_ids: picks } : {}) },
    { id: newSectionId(), type: 'features', title: `Why shop with ${shopName || 'us'}`, cards: kit.features },
    products,
    { id: newSectionId(), type: 'faq', title: 'Questions', faqs: kit.faq },
    { id: newSectionId(), type: 'cta', title: kit.cta.title, text: kit.cta.text, button: kit.cta.button }
  ];
}

export default function ShopKitStart({ shopName, sections, disabled, onUse }: {
  shopName: string; sections: ShopSection[]; disabled?: boolean;
  onUse: (themeKey: string, next: ShopSection[], kit: ShopKit) => void;
}) {
  const [open, setOpen] = useState(false);
  const [group, setGroup] = useState('');
  const [find, setFind] = useState('');
  const [picked, setPicked] = useState<ShopKit | null>(null);
  const [addCollections, setAddCollections] = useState(true);
  const [busy, setBusy] = useState(false);

  const list = useMemo(() => {
    const q = find.trim().toLowerCase();
    return SHOP_KITS.filter((k) => (!group || k.group === group) && (!q || `${k.name} ${k.group} ${k.collections.join(' ')}`.toLowerCase().includes(q)));
  }, [group, find]);
  const theme = picked ? LIBRARY.find((t) => t.key === picked.theme) : null;
  const close = () => { setOpen(false); setPicked(null); };

  const use = async () => {
    if (!picked) return;
    setBusy(true);
    let made = 0;
    if (addCollections) {
      try {
        const have: any = await rpc('commerce', 'list_collections');
        const names = new Set(((have?.collections || have || []) as any[]).map((c: any) => String(c.name || '').toLowerCase()));
        for (const name of picked.collections) {
          if (names.has(name.toLowerCase())) continue;
          await rpc('commerce', 'save_collection', { p_data: { id: null, name, slug: '', description: '', image_url: '', category_id: null, seo_title: '', seo_description: '', sort: String(made), online: true, item_ids: [] } });
          made += 1;
        }
      } catch (err: any) {
        toast.error('The collections weren’t all added', { detail: err.message });
      }
    }
    onUse(picked.theme, kitSections(picked, shopName, sections), picked);
    toast.success(`${picked.name} shop ready to check`, { detail: `${made ? `${made} collections added. ` : ''}Look over the words, then press Save to put it live.` });
    setBusy(false);
    close();
  };

  return (
    <>
      <button type="button" className="primary" style={{ width: '100%' }} disabled={disabled} onClick={() => setOpen(true)}>Start from your industry (100 ready-made shops)</button>
      {open && (
        <Drawer open onClose={close} width={820} title="Start from your industry"
          subtitle="Ready-made shops for the 100 biggest online industries. Each sets a matching theme and writes your whole home page. Your products stay."
          footer={picked ? (
            <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
              <button className="primary" disabled={busy} onClick={use}>{busy ? 'Setting up…' : 'Use this shop'}</button>
              <button type="button" onClick={() => setPicked(null)}>Pick another industry</button>
              <label className="small" style={{ flexDirection: 'row', alignItems: 'center', gap: 6, marginLeft: 'auto' }}>
                <input type="checkbox" checked={addCollections} onChange={(e) => setAddCollections(e.target.checked)} style={{ width: 'auto' }} /> Also add the {picked.collections.length} collections, empty
              </label>
            </div>
          ) : undefined}>
          {picked ? (
            <div className="stack">
              <div style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
                <h3 style={{ margin: 0 }}>{picked.name}</h3>
                {theme && (
                  <span className="small" style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}>
                    <span aria-hidden="true" style={{ width: 18, height: 18, borderRadius: 4, background: theme.theme.background, border: '1px solid var(--border)', boxShadow: `inset -8px 0 0 ${theme.theme.brand_color}` }} />
                    Theme: {theme.name} ({LAYOUT_NAMES[theme.layout]})
                  </span>
                )}
              </div>
              <section className="card" style={{ background: 'var(--surface-2)' }}>
                <strong>{picked.hero.title}</strong>
                <p className="muted small" style={{ margin: '4px 0 0' }}>{picked.hero.text}</p>
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 10 }}>{picked.trust.map((t) => <span key={t} className="badge">{t}</span>)}</div>
              </section>
              <div>
                <span className="small" style={{ fontWeight: 600 }}>Your home page</span>
                <ol className={s.secList}>
                  {kitSections(picked, shopName, sections).map((x) => (
                    <li key={x.id} style={{ padding: '6px 12px' }}>
                      <strong className="small">{x.type === 'products' ? 'All products' : x.type === 'trust' ? 'Reasons to buy' : x.title}</strong>
                      {x.cards && <div className="muted small">{x.cards.map((c) => c.title).join(' · ')}</div>}
                      {x.faqs && <div className="muted small">{x.faqs.map((f) => f.q).join(' · ')}</div>}
                    </li>
                  ))}
                </ol>
              </div>
              <div className="form-grid">
                <div>
                  <span className="small" style={{ fontWeight: 600 }}>Collections</span>
                  <p className="small" style={{ margin: '4px 0 0' }}>{picked.collections.join(', ')}</p>
                </div>
                <div>
                  <span className="small" style={{ fontWeight: 600 }}>How shoppers like to buy</span>
                  <p className="small" style={{ margin: '4px 0 0' }}>
                    {picked.buy.subscribe ? <>Subscribe and save {picked.buy.subscribe.discount}%, {picked.buy.subscribe.every.map((e) => EVERY[e]).join(' or ')}. </> : null}
                    {picked.buy.preorder ? 'Pre-orders for new arrivals. ' : null}
                    {picked.buy.tip}
                  </p>
                  {(picked.buy.subscribe || picked.buy.preorder) && <Link href="/dashboard/shop/offers" className="small">Turn these on per product in Sales, pre-orders, subscribe</Link>}
                </div>
              </div>
              <p className="muted small" style={{ margin: 0 }}><strong>Photo tip:</strong> {picked.photo_tip}</p>
            </div>
          ) : (
            <div className="stack">
              <div className={s.libFilters}>
                <select value={group} onChange={(e) => setGroup(e.target.value)} aria-label="Industry group">
                  <option value="">All industries</option>
                  {KIT_GROUPS.map((g) => <option key={g} value={g}>{g}</option>)}
                </select>
                <input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Find your industry, e.g. makeup, shoes, coffee" aria-label="Find your industry" autoFocus />
              </div>
              <p className="muted small" role="status" style={{ margin: 0 }}>{list.length} {list.length === 1 ? 'industry' : 'industries'}</p>
              <div className={s.libGrid} style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))', gap: 8 }}>
                {list.map((k) => {
                  const t = LIBRARY.find((x) => x.key === k.theme)?.theme;
                  return (
                    <button key={k.key} type="button" className={s.libCard} onClick={() => setPicked(k)} title={k.hero.title}>
                      <span aria-hidden="true" style={{ display: 'block', height: 34, borderRadius: 6, background: t?.background, border: '1px solid var(--border)', boxShadow: `inset -34px 0 0 ${t?.brand_color}` }} />
                      <span><strong>{k.name}</strong><small>{k.group}{k.buy.subscribe ? ' · subscribe' : ''}{k.buy.preorder ? ' · pre-order' : ''}</small></span>
                    </button>
                  );
                })}
              </div>
              {list.length === 0 && <p className="muted small">No industry matches. Try a shorter word, or start from your trade below.</p>}
            </div>
          )}
        </Drawer>
      )}
    </>
  );
}
