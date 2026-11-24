import { useEffect, useMemo, useState } from 'react';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { ShopSection, blanksIn, newSectionId } from '@/components/ShopSections';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

// "Start from your trade": the 1,339 Marketing landing page templates (marketing.landing_templates, one per trade)
// turned into shop home sections. Hero, problem text, features, steps, call to action and questions carry over;
// the contact form and the proof placeholder don't belong on a shop. "[Your company]" becomes the shop name;
// other blanks stay highlighted and the shop can't be saved until they are filled (commerce.clean_sections, 1522).

type Block = { type: string; heading?: string; text?: string; button?: string; items?: { title?: string; text?: string }[] };
type Template = { key: string; goal?: string; title?: string; blocks: Block[] };

export function tradeToSections(t: Template, shopName: string, keep: ShopSection[]): ShopSection[] {
  const fill = (v?: string) => (v || '').replace(/\[your company\]/gi, shopName).replace(/\s*\|\s*$/, '').trim();
  const out: ShopSection[] = [];
  for (const b of t.blocks || []) {
    const id = newSectionId();
    if (b.type === 'hero') out.push({ id, type: 'hero', title: fill(b.heading), text: fill(b.text), button: 'Shop now', align: 'left' });
    else if (b.type === 'text') out.push({ id, type: 'text', title: fill(b.heading), text: fill(b.text) });
    else if (b.type === 'features') out.push({ id, type: 'features', title: fill(b.heading), cards: (b.items || []).slice(0, 6).map((x) => ({ title: fill(x.title), text: fill(x.text) })) });
    else if (b.type === 'steps') out.push({ id, type: 'steps', title: fill(b.heading), cards: (b.items || []).slice(0, 6).map((x) => ({ title: fill(x.title), text: fill(x.text) })) });
    else if (b.type === 'cta') out.push({ id, type: 'cta', title: fill(b.heading), text: fill(b.text), button: 'Shop now' });
    else if (b.type === 'faq') out.push({ id, type: 'faq', title: fill(b.heading), faqs: (b.items || []).slice(0, 12).map((x) => ({ q: fill(x.title), a: fill(x.text) })) });
  }
  // Keep the shop's product list (and any featured rail) where shoppers expect it: right after the first two blocks
  const products = keep.find((x) => x.type === 'products') || { id: 'products', type: 'products', title: 'All products' } as ShopSection;
  const featured = keep.filter((x) => x.type === 'featured' || x.type === 'trust' || x.type === 'collections');
  const at = Math.min(2, out.length);
  return [...out.slice(0, at), ...featured, products, ...out.slice(at)].slice(0, 15);
}

export default function TradeStart({ shopName, sections, onUse, disabled }: { shopName: string; sections: ShopSection[]; onUse: (next: ShopSection[], trade: string) => void; disabled?: boolean }) {
  const [open, setOpen] = useState(false);
  const [list, setList] = useState<{ mine: any[]; all: { code: string; name: string }[] } | null>(null);
  const [find, setFind] = useState('');
  const [picked, setPicked] = useState<{ code: string; name: string; templates?: Template[] } | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!open || list) return;
    rpc('marketing', 'landing_template_list', { p_code: null }).then(setList).catch((err: any) => setError(err.message));
  }, [open, list]);

  const choose = async (code: string, name: string) => {
    const mine = list?.mine.find((m) => m.code === code);
    if (mine) { setPicked(mine); return; }
    try {
      const r: any = await rpc('marketing', 'landing_template_list', { p_code: code });
      setPicked(r.mine.find((m: any) => m.code === code) || { code, name, templates: [] });
    } catch (err: any) { setError(err.message); }
  };
  const shown = useMemo(() => {
    const q = find.trim().toLowerCase();
    return (list?.all || []).filter((t) => !q || t.name.toLowerCase().includes(q)).slice(0, 60);
  }, [list, find]);
  const preview = picked?.templates?.[0] ? tradeToSections(picked.templates[0], shopName, sections) : [];
  const blanks = Array.from(new Set(blanksIn(preview)));

  return (
    <>
      <button type="button" className="always" style={{ width: '100%' }} disabled={disabled} onClick={() => setOpen(true)}>Start from your trade (1,339 ready pages)</button>
      {open && (
        <Drawer open onClose={() => { setOpen(false); setPicked(null); }} width={760} title="Start from your trade"
          subtitle="Ready-written home pages from Marketing, one for each trade. Pick yours, check the words, then save."
          footer={picked && preview.length ? (
            <div style={{ display: 'flex', gap: 8 }}>
              <button className="primary" onClick={() => { onUse(preview, picked.name); setOpen(false); setPicked(null); }}>Use this page</button>
              <button type="button" onClick={() => setPicked(null)}>Pick another trade</button>
            </div>
          ) : undefined}>
          {error && <p className="error">{error}</p>}
          {!list ? <p className="muted">Loading trades…</p> : picked ? (
            <div className="stack">
              <h3 style={{ margin: 0 }}>{picked.name}</h3>
              {!preview.length ? <EmptyState compact icon="search" title="No page for this trade yet" /> : (
                <>
                  <p className="muted small" style={{ margin: 0 }}>Your home page becomes these sections. Your products stay. Undo brings back your current page.</p>
                  <ol className={s.secList}>
                    {preview.map((p) => (
                      <li key={p.id} style={{ padding: '8px 12px' }}>
                        <strong className="small">{p.type === 'products' ? 'All products' : p.title || p.type}</strong>
                        {p.text && <div className="muted small">{p.text.slice(0, 140)}{p.text.length > 140 ? '…' : ''}</div>}
                        {(p.cards || p.faqs) && <div className="muted small">{(p.cards || []).map((c) => c.title).concat((p.faqs || []).map((f) => f.q)).join(' · ')}</div>}
                      </li>
                    ))}
                  </ol>
                  {blanks.length > 0 && <p className="small" style={{ margin: 0, color: 'var(--warn)' }}>{blanks.length} {blanks.length === 1 ? 'blank' : 'blanks'} to fill before you can save: {blanks.join(', ')}</p>}
                </>
              )}
            </div>
          ) : (
            <div className="stack">
              {list.mine.length > 0 && (
                <div>
                  <span className="small" style={{ fontWeight: 600 }}>Your trade</span>
                  <div className={s.libFilters} style={{ marginTop: 6 }}>
                    {list.mine.map((m) => <button key={m.code} type="button" className="primary small" onClick={() => setPicked(m)}>{m.name}</button>)}
                  </div>
                </div>
              )}
              <input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder={`Search ${list.all.length.toLocaleString()} trades, e.g. bakery, florist, coffee`} aria-label="Search trades" autoFocus />
              <div className={s.libGrid} style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gap: 6 }}>
                {shown.map((t) => <button key={t.code} type="button" className="small" style={{ justifyContent: 'flex-start', textAlign: 'left' }} onClick={() => choose(t.code, t.name)}>{t.name}</button>)}
              </div>
              {shown.length === 0 && <p className="muted small">No trade matches. Try a shorter word.</p>}
              {shown.length === 60 && <p className="muted small">Showing the first 60. Type to narrow it down.</p>}
            </div>
          )}
        </Drawer>
      )}
    </>
  );
}
