import { useState } from 'react';
import { SECTION_TYPES, ShopSection, SectionType, blanksIn, defaultSection } from '@/components/ShopSections';
import MediaPicker from '@/components/MediaPicker';
import s from '@/styles/shop.module.css';

// Theme page: the shop's home page sections. Add, reorder (drag or arrows), edit and remove.
// Undo and redo live on the Theme page, which owns the history of the whole theme.
export default function SectionsEditor({ sections, products, shopName, tenantId, onChange }: {
  sections: ShopSection[];
  products: { item_id: string; name: string }[];
  shopName: string;
  tenantId: string;
  onChange: (next: ShopSection[]) => void;
}) {
  const [open, setOpen] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [drag, setDrag] = useState<number | null>(null);

  const move = (from: number, to: number) => {
    if (to < 0 || to >= sections.length || from === to) return;
    const next = [...sections];
    const [x] = next.splice(from, 1);
    next.splice(to, 0, x);
    onChange(next);
  };
  const edit = (id: string, patch: Partial<ShopSection>) => onChange(sections.map((x) => (x.id === id ? { ...x, ...patch } : x)));
  const remove = (id: string) => onChange(sections.filter((x) => x.id !== id));
  const add = (type: SectionType) => {
    const sec = defaultSection(type, shopName);
    const at = sections.findIndex((x) => x.type === 'products');
    const next = [...sections];
    next.splice(type === 'faq' || type === 'text' || at < 0 ? next.length : at, 0, sec);
    onChange(next);
    setOpen(sec.id);
    setAdding(false);
  };
  const label = (t: SectionType) => SECTION_TYPES.find((x) => x.type === t)?.label || t;

  return (
    <div className={s.fieldStack}>
      <ol className={s.secList} aria-label="Home page sections">
        {sections.map((sec, i) => (
          <li key={sec.id} draggable onDragStart={() => setDrag(i)} onDragOver={(e) => e.preventDefault()}
            onDrop={() => { if (drag !== null) move(drag, i); setDrag(null); }} className={drag === i ? s.secDragging : ''}>
            <div className={s.secRow}>
              <span className={s.grip} aria-hidden="true">⋮⋮</span>
              <button type="button" className={s.secName} aria-expanded={open === sec.id} onClick={() => setOpen(open === sec.id ? null : sec.id)}>
                <strong>{label(sec.type)}{blanksIn(sec).length > 0 && <span className="badge due" style={{ marginLeft: 6 }}>{blanksIn(sec).length} to fill</span>}</strong>{sec.title && <small>{sec.title}</small>}
              </button>
              <span className={s.secTools}>
                <button type="button" className="small ghost" onClick={() => move(i, i - 1)} disabled={i === 0} aria-label={`Move ${label(sec.type)} up`}>↑</button>
                <button type="button" className="small ghost" onClick={() => move(i, i + 1)} disabled={i === sections.length - 1} aria-label={`Move ${label(sec.type)} down`}>↓</button>
                {sec.type !== 'products' && <button type="button" className="small ghost" onClick={() => remove(sec.id)} aria-label={`Remove ${label(sec.type)}`}>✕</button>}
              </span>
            </div>
            {open === sec.id && <SectionFields sec={sec} products={products} tenantId={tenantId} onEdit={(patch) => edit(sec.id, patch)} />}
          </li>
        ))}
      </ol>
      {adding ? (
        <div className={s.secAdd} role="group" aria-label="Add a section">
          {SECTION_TYPES.filter((t) => t.type !== 'products').map((t) => (
            <button key={t.type} type="button" className={s.choiceCard} onClick={() => add(t.type)}>
              <strong>{t.label}</strong><small>{t.line}</small>
            </button>
          ))}
          <button type="button" className="small" onClick={() => setAdding(false)}>Cancel</button>
        </div>
      ) : (
        <button type="button" className="always" onClick={() => setAdding(true)} disabled={sections.length >= 15}>+ Add a section</button>
      )}
    </div>
  );
}

function SectionFields({ sec, products, tenantId, onEdit }: { sec: ShopSection; products: { item_id: string; name: string }[]; tenantId: string; onEdit: (patch: Partial<ShopSection>) => void }) {
  const hasTitle = sec.type !== 'trust';
  const hasText = ['hero', 'text', 'image_text', 'cta'].includes(sec.type);
  const hasButton = ['hero', 'image_text', 'cta'].includes(sec.type);
  const blanks = blanksIn(sec);
  const hasImage = ['hero', 'image_text'].includes(sec.type);
  return (
    <div className={s.secFields}>
      {blanks.length > 0 && <p className="small" style={{ margin: 0, color: 'var(--warn)' }}>Replace {Array.from(new Set(blanks)).join(', ')} with your own words before you save.</p>}
      {hasTitle && <label>Heading<input maxLength={90} value={sec.title || ''} onChange={(e) => onEdit({ title: e.target.value })} /></label>}
      {hasText && <label>Text<textarea rows={3} maxLength={600} value={sec.text || ''} onChange={(e) => onEdit({ text: e.target.value })} /></label>}
      {hasButton && <label>Button<input maxLength={30} value={sec.button || ''} onChange={(e) => onEdit({ button: e.target.value })} placeholder="Leave empty for no button" /></label>}
      {hasImage && (
        <div>
          <span className="small" style={{ display: 'block', marginBottom: 6, fontWeight: 500 }}>Photo</span>
          <MediaPicker tenantId={tenantId} value={sec.image_url ? [sec.image_url] : []} max={1} onChange={(urls) => onEdit({ image_url: urls[0] || '' })} folder="sections" />
        </div>
      )}
      {sec.type === 'hero' && (
        <label className={s.inlineCheck}><input type="checkbox" checked={sec.align === 'center'} onChange={(e) => onEdit({ align: e.target.checked ? 'center' : 'left' })} /> Centre the text</label>
      )}
      {sec.type === 'trust' && [0, 1, 2, 3].map((i) => (
        <label key={i}>Promise {i + 1}<input maxLength={40} value={(sec.items || [])[i] || ''} onChange={(e) => { const items = [...(sec.items || [])]; items[i] = e.target.value; onEdit({ items }); }} /></label>
      ))}
      {sec.type === 'featured' && (
        <div>
          <span className="small" style={{ display: 'block', marginBottom: 6, fontWeight: 500 }}>Products <span className="muted">(none ticked shows what is in stock)</span></span>
          <div style={{ maxHeight: 180, overflow: 'auto', display: 'grid', gap: 4 }}>
            {products.map((p) => (
              <label key={p.item_id} className={s.inlineCheck}>
                <input type="checkbox" checked={(sec.product_ids || []).includes(p.item_id)}
                  onChange={(e) => onEdit({ product_ids: e.target.checked ? [...(sec.product_ids || []), p.item_id].slice(0, 8) : (sec.product_ids || []).filter((x) => x !== p.item_id) })} />
                {p.name}
              </label>
            ))}
          </div>
        </div>
      )}
      {sec.type === 'faq' && (
        <div className={s.fieldStack}>
          {(sec.faqs || []).map((f, i) => (
            <div key={i} className={s.faqEdit}>
              <input maxLength={120} value={f.q} placeholder="Question" onChange={(e) => onEdit({ faqs: (sec.faqs || []).map((x, n) => (n === i ? { ...x, q: e.target.value } : x)) })} aria-label={`Question ${i + 1}`} />
              <textarea rows={2} maxLength={500} value={f.a} placeholder="Answer" onChange={(e) => onEdit({ faqs: (sec.faqs || []).map((x, n) => (n === i ? { ...x, a: e.target.value } : x)) })} aria-label={`Answer ${i + 1}`} />
              <button type="button" className="small ghost" onClick={() => onEdit({ faqs: (sec.faqs || []).filter((_, n) => n !== i) })}>Remove</button>
            </div>
          ))}
          {(sec.faqs || []).length < 12 && <button type="button" className="small always" onClick={() => onEdit({ faqs: [...(sec.faqs || []), { q: '', a: '' }] })}>+ Add a question</button>}
        </div>
      )}
      {(sec.type === 'features' || sec.type === 'steps') && (
        <div className={s.fieldStack}>
          {(sec.cards || []).map((c, i) => (
            <div key={i} className={s.faqEdit}>
              <input maxLength={80} value={c.title} placeholder={sec.type === 'steps' ? `Step ${i + 1}` : 'Title'} onChange={(e) => onEdit({ cards: (sec.cards || []).map((x, n) => (n === i ? { ...x, title: e.target.value } : x)) })} aria-label={`Title ${i + 1}`} />
              <textarea rows={2} maxLength={300} value={c.text} placeholder="One or two short lines" onChange={(e) => onEdit({ cards: (sec.cards || []).map((x, n) => (n === i ? { ...x, text: e.target.value } : x)) })} aria-label={`Text ${i + 1}`} />
              <button type="button" className="small ghost" onClick={() => onEdit({ cards: (sec.cards || []).filter((_, n) => n !== i) })}>Remove</button>
            </div>
          ))}
          {(sec.cards || []).length < 6 && <button type="button" className="small always" onClick={() => onEdit({ cards: [...(sec.cards || []), { title: '', text: '' }] })}>+ Add {sec.type === 'steps' ? 'a step' : 'a point'}</button>}
        </div>
      )}
      {sec.type === 'products' && <p className="muted small" style={{ margin: 0 }}>Search, collection filters and every product on sale. It is always on the page; move it up or down.</p>}
      {sec.type === 'collections' && <p className="muted small" style={{ margin: 0 }}>Shows each collection that has products, with the first product photo. Make collections under Shop, Collections.</p>}
      {sec.type === 'newsletter' && (
        <div className={s.fieldStack}>
          <label>Heading<input maxLength={90} value={sec.title || ''} onChange={(e) => onEdit({ title: e.target.value })} /></label>
          <label>Description<textarea rows={2} maxLength={300} value={sec.description || ''} onChange={(e) => onEdit({ description: e.target.value })} placeholder="Tell shoppers why they should join your list" /></label>
          <label>Email placeholder<input maxLength={50} value={sec.placeholder || ''} onChange={(e) => onEdit({ placeholder: e.target.value })} placeholder="e.g., Enter your email" /></label>
          <label>Button text<input maxLength={30} value={sec.button_text || ''} onChange={(e) => onEdit({ button_text: e.target.value })} placeholder="e.g., Sign up" /></label>
          <label>Success message<input maxLength={120} value={sec.success_text || ''} onChange={(e) => onEdit({ success_text: e.target.value })} placeholder="e.g., Thanks! Check your inbox." /></label>
        </div>
      )}
    </div>
  );
}
